import Foundation
import ImageDecodeIsolated
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCore

final class ClientNotificationFeed {
    typealias Batch = ([Message], PeerGroupId, Bool, MessageHistoryThreadData?)

    private struct Arrival {
        let source: NotificationSource
        let message: Message
    }

    private struct Waiting {
        var arrivals: [Arrival] = []
        var skipped = 0
    }

    private struct Checked {
        let source: NotificationSource
        let message: Message
        let presentation: NotificationPresentation
    }

    private struct Found {
        let checked: [String: [Checked]]
        let unread: Set<MessageId>
        let own: Peer?
    }

    private static let photoLimit = 16

    let account: Account
    private unowned let owner: ClientNotifications
    private let engine: TelegramEngine
    private let labels: ClientLabels
    private let decoder = ImageDecodeIsolatedClient()
    private var history = NotificationHistory()
    private var waiting: [String: Waiting] = [:]
    private var order: [String] = []
    private var notices: [String: ClientNotice] = [:]
    private var isBusy = false
    private var isStale = false
    private var reading: ClientThread?
    private let listening = MetaDisposable()
    private let working = MetaDisposable()
    private let disposables = DisposableSet()

    init(_ account: Account, owner: ClientNotifications) {
        (self.account, self.owner) = (account, owner)
        engine = TelegramEngine(account: account)
        labels = ClientLabels(owner.strings, events: owner.events, account: account.peerId)
        let restricted = engine.accountData.simBindState() |> map { $0?.restricted == true } |> distinctUntilChanged
        disposables.add((restricted |> deliverOnMainQueue).start(next: { [weak self] restricted in
            guard let self, !restricted else { self?.listening.set(nil); return }
            listening.set((self.account.stateManager.notificationMessages |> deliverOnMainQueue).start(next: { [weak self] in self?.receive($0) }))
        }))
        let counts = account.postbox.combinedView(keys: [.unreadCounts(items: [.total(nil), .totalInGroup(Namespaces.PeerGroup.archive)])]) |> map { _ in () }
        disposables.add((counts |> deliverOnMainQueue).start(next: { [weak self] in self?.refresh() }))
        disposables.add((account.stateManager.deletedMessages |> deliverOnMainQueue).start(next: { [weak self] _ in self?.refresh() }))
    }

    deinit {
        listening.dispose()
        working.dispose()
        disposables.dispose()
    }

    func receive(_ batches: [Batch]) {
        guard owner.service.isSupported else { return }
        for (messages, group, notify, thread) in batches where shouldReportMessages(messages, notify: notify) {
            let source = NotificationSource.messages(messages, group, thread)
            for message in messages.sorted(by: { $0.index < $1.index }) {
                let key = source.key(for: message)
                guard !history.contains(key) else { continue }
                history.record(key)
                let chat = chat(of: message, source)
                if waiting[chat] == nil { order.append(chat) }
                waiting[chat, default: Waiting()].arrivals.append(Arrival(source: source, message: message))
                if (waiting[chat]?.arrivals.count ?? 0) > ClientNotice.limit {
                    waiting[chat]?.arrivals.removeFirst()
                    waiting[chat]?.skipped += 1
                }
            }
        }
        advance()
    }

    func refresh() {
        guard !notices.isEmpty || isBusy else { return }
        isStale = true
        advance()
    }

    var isQuiet: Bool { !isBusy && !isStale && order.isEmpty }

    func clear() { remove(Array(notices.keys)) }

    func reply(_ text: String, to target: MessageId) {
        let account = account, parts = ClientFormatting.split(ClientFormattedText(text: text, entities: []))
        let _ = (account.postbox.transaction { transaction in
            notificationReplyDestination(for: target, peer: transaction.getPeer(target.peerId), threadId: transaction.getMessage(target)?.threadId)
        } |> mapToSignal { destination in
            enqueueMessages(account: account, peerId: target.peerId, messages: parts.enumerated().map { index, part in
                .message(text: part.text, attributes: [], inlineStickers: [:], mediaReference: nil, threadId: destination.threadId, replyToMessageId: index == 0 ? destination.replyTo : nil, replyToStoryId: nil,
                         localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])
            })
        }).start()
    }

    func read(_ info: [String: Any]) {
        guard let target = notificationReadTarget(info) else { return }
        let account = account, id = target.index.id
        let _ = (account.postbox.transaction { transaction -> (thread: Int64, index: MessageIndex)? in
            guard let message = transaction.getMessage(id), let thread = message.threadId, ClientTopics.isListed(transaction.getPeer(id.peerId), transaction.getPeerCachedData(peerId: id.peerId)) else { return nil }
            return (thread, message.index)
        } |> deliverOnMainQueue).start(next: { [weak self] topic in
            guard let self else { return }
            if let topic {
                reading = ClientThread(account, peerId: id.peerId, id: topic.thread)
                reading?.read(topic.index)
            } else {
                let _ = engine.messages.applyMaxReadIndexInteractively(index: target.index).start()
            }
        })
    }

    private func chat(of message: Message, _ source: NotificationSource) -> String {
        if source.isScheduledDelivery(message) || message.id.peerId == RepliesPeerIds.current { return NotificationKey.deliveredMessage(message.id, accountId: account.id) }
        return "chat_\(account.id.int64)_\(message.id.peerId.toInt64())" + (source.threadData == nil ? "" : message.threadId.map { "_\($0)" } ?? "")
    }

    func advance() {
        guard !isBusy, let rules = owner.current else { return }
        if !order.isEmpty {
            isBusy = true
            let batch = order.compactMap { chat in waiting[chat].map { (chat, $0) } }
            (waiting, order) = ([:], [])
            guard rules.prepares(account.id) else { return finish() }
            present(batch, rules)
        } else if isStale {
            isStale = false
            guard !notices.isEmpty else { return }
            isBusy = true
            sweep()
        }
    }

    private func finish() {
        isBusy = false
        advance()
    }

    private func present(_ batch: [(chat: String, waiting: Waiting)], _ rules: ClientNotificationRules) {
        let account = account, known = batch.compactMap { notices[$0.chat] }.flatMap { $0.lines.map(\.id) }
        let work = (rules.isLocked ? .single([:]) : photos(batch)) |> mapToSignal { photos in
            account.postbox.transaction { transaction -> ([String: (key: String, image: PlatformImage)], Found) in
                let checked = Dictionary(uniqueKeysWithValues: batch.map { ($0.chat, Self.checked($0.waiting.arrivals, account, transaction)) })
                return (photos, Found(checked: checked, unread: Self.unread(known, account, transaction), own: transaction.getPeer(account.peerId)))
            }
        }
        run(work) { [weak self] photos, found in
            self?.whenShown { feed, shown in
                for (chat, waiting) in batch {
                    guard var (notice, hasSound) = feed.composed(chat, found.checked[chat] ?? [], of: waiting, own: found.own) else { continue }
                    if let photo = photos[chat], !notice.isLocked { (notice.photoKey, notice.photo) = photo }
                    if shown.contains(chat), var previous = feed.notices[chat] {
                        previous.keep(found.unread)
                        notice.inherit(previous)
                    }
                    feed.post(notice, hasSound: hasSound)
                }
                feed.finish()
            }
        }
    }

    private func run<T>(_ work: Signal<T, NoError>, _ done: @escaping (T) -> Void) {
        working.set(work.start(next: { value in DispatchQueue.main.async { done(value) } }))
    }

    private func composed(_ chat: String, _ checked: [Checked], of waiting: Waiting, own: Peer?) -> (ClientNotice, hasSound: Bool)? {
        guard let rules = owner.current, rules.prepares(account.id) else { return nil }
        let isActive = owner.isActive, open = owner.opened
        let shown = checked.filter { rules.presents($0.message, account: account.id, isActive: isActive, open: open) }
        guard let last = shown.last else { return nil }
        let message = last.message, isScheduled = last.source.isScheduledDelivery(message)
        var notice = ClientNotice(id: chat)
        (notice.isLocked, notice.isScheduled) = (rules.isLocked, isScheduled)
        notice.title = rules.isLocked ? appName : title(message, isScheduled: isScheduled)
        notice.topic = isScheduled ? "" : last.source.threadData?.info.title ?? ""
        notice.account = rules.accounts > 1 ? own?.addressName ?? labels.person(own) : ""
        notice.isSilent = shown.allSatisfy(\.message.muted)
        notice.canReply = !rules.isLocked && !isScheduled && Self.canReply(message, last.source.threadData)
        if message.id.peerId == RepliesPeerIds.current { notice.source = message.sourceReference?.messageId }
        for item in shown { notice.add(line(item, rules)) }
        if shown.count == waiting.arrivals.count { notice.skip(waiting.skipped) }
        let hasSound = !rules.isLocked && rules.settings.tone != PeerMessageSound.none && shown.contains { !$0.message.muted && $0.presentation.sound != PeerMessageSound.none }
        return (notice, hasSound)
    }

    private func line(_ item: Checked, _ rules: ClientNotificationRules) -> ClientNotice.Line {
        let message = item.message, peer = message.peers[message.id.peerId]
        var isHidden = true, author = ""
        let (text, _) = item.presentation.preview(.message(secret: peer is TelegramSecretChat), displayPreviews: rules.settings.displayPreviews, screenLocked: rules.isLocked) {
            isHidden = false
            if message.id.peerId == RepliesPeerIds.current {
                author = labels.person(message.forwardInfo?.author)
            } else if !item.source.isScheduledDelivery(message), labels.isGroup(peer) {
                author = labels.person(message.author)
            }
            return (ClientNotice.veiled(labels.preview(message), in: message.id.peerId), nil)
        }
        return ClientNotice.Line(id: message.id, album: message.groupingKey, author: author, text: text, hasCaption: !message.text.isEmpty, isHidden: isHidden)
    }

    private func title(_ message: Message, isScheduled: Bool) -> String {
        if isScheduled, message.id.peerId == account.peerId { return L.notification.reminder }
        guard let peer = Self.mainPeer(message), isScheduled || peer is TelegramGroup || peer is TelegramChannel else { return labels.person(message.author) }
        return labels.title(peer)
    }

    private func post(_ notice: ClientNotice, hasSound: Bool) {
        guard var request = notice.request(account: account.id) else { return }
        request.soundName = hasSound ? PlatformNotificationRequest.defaultSoundName : nil
        notices[notice.id] = notice
        owner.service.post(request, completion: nil)
    }

    private func remove(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        for id in ids { notices[id] = nil }
        owner.service.removePending(identifiers: ids)
        owner.service.removeDelivered(identifiers: ids)
    }

    private func whenShown(_ body: @escaping (ClientNotificationFeed, Set<String>) -> Void) {
        let service = owner.service
        service.pending { [weak self] pending in
            service.delivered { delivered in
                if let self { body(self, Set((pending + delivered).map(\.identifier))) }
            }
        }
    }

    private func sweep() {
        whenShown { feed, shown in
            feed.notices = feed.notices.filter { shown.contains($0.key) }
            let ids = feed.notices.values.flatMap { $0.lines.map(\.id) }, account = feed.account
            guard !ids.isEmpty else { return feed.finish() }
            let state = account.postbox.transaction { transaction in (Self.unread(ids, account, transaction), Set(ids.filter { transaction.getMessage($0) != nil })) }
            feed.run(state) { [weak feed] unread, stored in feed?.settle(unread, stored) }
        }
    }

    private func settle(_ unread: Set<MessageId>, _ stored: Set<MessageId>) {
        for (id, notice) in notices {
            var left = notice
            left.keep(unread)
            if left.lines.isEmpty {
                remove([id])
            } else if notice.lines.contains(where: { !stored.contains($0.id) }) {
                post(left, hasSound: false)
            } else {
                notices[id] = left
            }
        }
        finish()
    }

    private static func unread(_ ids: [MessageId], _ account: Account, _ transaction: Transaction) -> Set<MessageId> {
        let probes = ids.map { id -> PlatformDeliveredNotification in
            var info: [String: Any] = ["accountId": account.id.int64]
            setNotificationMessageId(id, for: "reply", in: &info)
            return PlatformDeliveredNotification(identifier: NotificationKey.message(id), userInfo: info)
        }
        let read = Set(readNotificationIdentifiers(probes, accountId: account.id, transaction: transaction))
        return Set(ids.filter { !read.contains(NotificationKey.message($0)) && transaction.getMessage($0) != nil })
    }

    private static func checked(_ arrivals: [Arrival], _ account: Account, _ transaction: Transaction) -> [Checked] {
        let global = transaction.getPreferencesEntry(key: PreferencesKeys.globalNotifications)?.get(GlobalNotificationSettings.self)?.effective ?? .defaultSettings
        let unread = unread(arrivals.map(\.message.id), account, transaction)
        return arrivals.compactMap { arrival in
            guard unread.contains(arrival.message.id), let message = transaction.getMessage(arrival.message.id) else { return nil }
            let settings = transaction.getPeerNotificationSettings(id: message.id.peerId) as? TelegramPeerNotificationSettings
            let presentation = messageNotificationPresentation(peer: message.peers[message.id.peerId], globalSettings: global, peerSettings: settings)
            guard arrival.source.shouldNotify(message, accountPeerId: account.peerId, presentation: presentation) else { return nil }
            return Checked(source: arrival.source, message: message, presentation: presentation)
        }
    }

    private static func mainPeer(_ message: Message) -> Peer? {
        let peer = message.peers[message.id.peerId]
        return (peer as? TelegramSecretChat).map { message.peers[$0.regularPeerId] } ?? peer
    }

    private static func canReply(_ message: Message, _ thread: MessageHistoryThreadData?) -> Bool {
        if message.id.peerId == RepliesPeerIds.current {
            guard let peer = message.sourceReference.flatMap({ message.peers[$0.messageId.peerId] }) else { return false }
            return canSendMessagesToPeer(EnginePeer(peer))
        }
        guard let peer = message.peers[message.id.peerId] else { return false }
        if let channel = peer as? TelegramChannel {
            guard case .group = channel.info, channel.participationStatus == .member, channel.hasPermission(.sendText) else { return false }
            return thread?.locks(channel) != true
        }
        if let group = peer as? TelegramGroup { return group.membership == .Member && !group.hasBannedPermission(.banSendText) }
        return canSendMessagesToPeer(EnginePeer(peer))
    }

    private func photos(_ batch: [(chat: String, waiting: Waiting)]) -> Signal<[String: (key: String, image: PlatformImage)], NoError> {
        var ready: [String: (key: String, image: PlatformImage)] = [:], loading: [Signal<(String, String, PlatformImage?), NoError>] = []
        for (chat, waiting) in batch {
            guard let arrival = waiting.arrivals.last, let peer = pictured(arrival), let resource = peer.smallProfileImage?.resource, let reference = PeerReference(peer) else { continue }
            let key = resource.id.stringRepresentation
            if let notice = notices[chat], notice.photoKey == key, let photo = notice.photo {
                ready[chat] = (key, photo)
            } else if loading.count < Self.photoLimit {
                loading.append(photo(ClientResource(resource: resource, reference: .avatar(peer: reference, resource: resource), type: .avatar, peerId: nil)) |> map { (chat, key, $0) })
            }
        }
        return combineLatest(loading) |> map { loaded in
            loaded.reduce(into: ready) { result, item in
                if let image = item.2 { result[item.0] = (item.1, image) }
            }
        }
    }

    private func pictured(_ arrival: Arrival) -> Peer? {
        let message = arrival.message, peer = Self.mainPeer(message)
        if peer is TelegramChannel || peer is TelegramGroup || arrival.source.isScheduledDelivery(message) { return peer }
        return message.id.peerId == RepliesPeerIds.current ? message.forwardInfo?.author : message.author
    }

    private func photo(_ source: ClientResource) -> Signal<PlatformImage?, NoError> {
        let box = account.postbox.mediaBox, decoder = decoder
        let file = Signal<Data?, NoError> { subscriber in
            let steps = DisposableSet()
            steps.add((box.resourceData(source.resource) |> filter { $0.complete } |> take(1)).start(next: { file in
                subscriber.putNext(try? Data(contentsOf: URL(fileURLWithPath: file.path)))
                subscriber.putCompletion()
            }))
            steps.add(source.fetch(box).start())
            return steps
        }
        let image = file |> mapToSignal { data -> Signal<PlatformImage?, NoError> in
            guard let data else { return .single(nil) }
            return Signal { subscriber in
                let request = decoder.decode(data, maximumEdge: 96) { result in
                    let picture = try? result.get()
                    subscriber.putNext(picture.flatMap { PlatformImage(width: $0.width, height: $0.height, pixels: PlatformPixels(premultipliedRGBA: Data($0.pixels))) })
                    subscriber.putCompletion()
                }
                return ActionDisposable { request?.cancel() }
            }
        }
        return image |> timeout(2, queue: .concurrentDefaultQueue(), alternate: .single(nil)) |> take(1)
    }
}
