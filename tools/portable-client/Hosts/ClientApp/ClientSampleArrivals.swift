import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore

enum ClientSampleArrivals {
    struct Arrival {
        let chat: PeerId
        let author: PeerId
        let text: String
        var entities: [MessageTextEntity] = []
        var thread: Int64?
        var attributes: [MessageAttribute] = []
        var media: [Media] = []
        var album: Int64?
        var flags: StoreMessageFlags = [.Incoming]
        var space = Namespaces.Message.Cloud
    }

    static let service = PeerId(namespace: Namespaces.Peer.CloudUser, id: PeerId.Id._internalFromInt64Value(777_000))

    static let script: [Arrival] = {
        let people = ClientSample.people.map(\.peer.id), group = PeerId(namespace: Namespaces.Peer.CloudGroup, id: PeerId.Id._internalFromInt64Value(7))
        return [
            Arrival(chat: people[0], author: people[0], text: "The new build is up, can you take a look?"),
            Arrival(chat: people[0], author: people[0], text: "I left the colours as they were"),
            Arrival(chat: people[0], author: people[0], text: "The surprise is a blue kite", entities: [MessageTextEntity(range: 16 ..< 27, type: .Spoiler)]),
            Arrival(chat: ClientSample.forum.id, author: people[3], text: "Tagged and uploaded", thread: 3),
            Arrival(chat: service, author: service, text: "Login code: 48213. Do not give this code to anyone."),
            Arrival(chat: group, author: people[2], text: "This chat is muted, so nobody hears about it"),
        ]
    }()

    static func store(_ arrival: Arrival, _ transaction: Transaction) -> MessageId {
        if transaction.getPeer(arrival.chat) == nil, arrival.chat == service { transaction.updatePeersInternal([ClientSample.user(777_000, "Telegram Notifications").peer]) { $1 } }
        let last = transaction.getTopPeerMessageIndex(peerId: arrival.chat, namespace: arrival.space)?.id.id ?? 0
        let id = MessageId(peerId: arrival.chat, namespace: arrival.space, id: last + 1)
        if last == 0 {
            transaction.updatePeerChatListInclusion(arrival.chat, inclusion: .ifHasMessagesOrOneOf(groupId: .root, pinningIndex: nil, minTimestamp: nil))
            transaction.resetIncomingReadStates([arrival.chat: [arrival.space: .idBased(maxIncomingReadId: 0, maxOutgoingReadId: 0, maxKnownId: 0, count: 0, markedUnread: false)]])
        }
        let entities: [MessageAttribute] = arrival.entities.isEmpty ? [] : [TextEntitiesMessageAttribute(entities: arrival.entities)]
        let _ = transaction.addMessages([StoreMessage(id: id, customStableId: nil, globallyUniqueId: nil, groupingKey: arrival.album, threadId: arrival.thread, timestamp: Int32(Date().timeIntervalSince1970), flags: arrival.flags,
                                                      tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: arrival.author, text: arrival.text, attributes: arrival.attributes + entities, media: arrival.media)], location: .UpperHistoryBlock)
        for thread in Set([nil, arrival.thread]) { transaction.closeHistoryRange(peerId: arrival.chat, threadId: thread, namespace: arrival.space, space: .everywhere, range: 1 ... Int32.max - 1) }
        return id
    }

    static func batch(_ ids: [MessageId], _ transaction: Transaction) -> [ClientNotificationFeed.Batch] {
        ids.map { id in
            if let message = transaction.getMessage(id), message.wasScheduled { return ([message], .root, true, nil) }
            let (messages, notify, _, _, thread) = messagesForNotification(transaction: transaction, id: id, alwaysReturnMessage: false)
            return (messages, .root, notify, thread)
        }.filter { !$0.0.isEmpty }
    }
}

extension ClientNotifications {
    func rehearse(every seconds: Double) {
        var script = ClientSampleArrivals.script[...]
        rehearsal = ClientTimer(seconds, repeats: true) { [weak self] in
            guard let self, let account = current?.primary.flatMap(feed)?.account else { return }
            guard let arrival = script.popFirst() else { return rehearsal = nil }
            let stored = account.postbox.transaction { transaction in ClientSampleArrivals.batch([ClientSampleArrivals.store(arrival, transaction)], transaction) }
            let _ = (stored |> deliverOnMainQueue).start(next: { [weak self] in self?.feed(account.id)?.receive($0) })
        }
    }
}
