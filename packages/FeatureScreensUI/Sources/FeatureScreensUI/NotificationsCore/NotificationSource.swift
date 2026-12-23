import ChatModeTypes
import Foundation
import Postbox
import TelegramCore
import TelegramUtils

func shouldPrepareNotifications(primary: Bool, notifyAllAccounts: Bool, enabled: Bool, muteUntil: Int32,
                                now: @autoclosure () -> Int32 = Int32(Date().timeIntervalSince1970)) -> Bool {
    enabled && (primary || notifyAllAccounts) && muteUntil < now()
}

func shouldReportMessages(_ messages: [Message], notify: Bool) -> Bool {
    notify || messages.first.map(\.wasScheduled) ?? true
}

func shouldPresentNotification(isKeyWindow: Bool, onlyOutOfFocus: Bool, wasScheduled: Bool) -> Bool {
    !onlyOutOfFocus || !isKeyWindow || wasScheduled
}

enum NotificationSource {
    case messages([Message], PeerGroupId, MessageHistoryThreadData?)
    case reaction(Message, Peer, MessageReaction.Reaction, Int32, TelegramMediaFile?, MessageHistoryThreadData?)
    var messages:[Message] {
        switch self {
        case let .messages(messages, _, _): return messages
        case let .reaction(message, _, _, _, _, _): return [message]
        }
    }
    var threadData: MessageHistoryThreadData? {
        switch self {
        case let .messages(_, _, threadData): return threadData
        case let .reaction(_, _, _, _, _, threadData): return threadData
        }
    }
    var groupId: PeerGroupId? {
        switch self {
        case let .messages(_, groupId, _): return groupId
        case .reaction: return nil
        }
    }
    func sender(of message: Message) -> Peer? {
        switch self {
        case let .reaction(_, peer, _, _, _, _): return peer
        case .messages: return message.author
        }
    }
    func shouldNotify(_ message: Message, accountPeerId: PeerId) -> Bool {
        return sender(of: message)?.id != accountPeerId || isScheduledDelivery(message)
    }
    func isScheduledDelivery(_ message: Message) -> Bool {
        guard case .messages = self else { return false }
        return message.wasScheduled
    }
    func key(for message: Message) -> String {
        switch self {
        case let .reaction(_, peer, value, timestamp, _, _):
            return NotificationKey.reaction(message.id, author: peer.id, value: value, timestamp: timestamp)
        case .messages: return NotificationKey.message(message.id)
        }
    }
    func shouldNotify(_ message: Message, accountPeerId: PeerId, presentation: NotificationPresentation) -> Bool {
        if message.isImported { return false }
        if presentation.muted || threadData?.notificationSettings.isMuted == true, message.consumableMention == nil { return false }
        return shouldNotify(message, accountPeerId: accountPeerId)
    }
}
