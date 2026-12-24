import ChatCore
import Foundation
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramMediaImages

enum ChatMessageNeed: CaseIterable {
    case views, reactions, supportedMedia, secretMedia, stories, factCheck, liveLocation, extendedMedia, seenMention, seenReaction

    static func managers(_ process: @escaping (Self, Set<MessageId>) -> Void) -> [Self: ChatMessageThrottledProcessingManager] {
        Dictionary(uniqueKeysWithValues: allCases.map { need in
            let manager: ChatMessageThrottledProcessingManager
            switch need {
            case .reactions: manager = .init(submitInterval: 4)
            case .factCheck: manager = .init(submitInterval: 1)
            case .extendedMedia: manager = .init(submitInterval: 0)
            case .seenMention, .seenReaction: manager = .init(delay: 0.2, submitInterval: 0)
            default: manager = .init()
            }
            manager.process = { process(need, $0) }
            return (need, manager)
        })
    }

    static func collect(shown: [Message], nearby: [Message], at now: Int32) -> [Self: [MessageId]] {
        var needs: [Self: [MessageId]] = [:]
        for message in nearby { for need in message.needsNearby { needs[need, default: []].append(message.id) } }
        for message in shown { for need in message.needsWhenVisible(at: now) { needs[need, default: []].append(message.id) } }
        return needs
    }

    func request(_ ids: Set<MessageId>, threadId: Int64?, clientId: Int32, engine: TelegramEngine) {
        let tracker: AccountViewTracker = engine.account.viewTracker
        let cloud = ids.filter { $0.namespace == Namespaces.Message.Cloud }
        switch self {
        case .views: tracker.updateViewCountForMessageIds(messageIds: cloud, clientId: clientId)
        case .reactions: tracker.updateReactionsForMessageIds(messageIds: cloud)
        case .supportedMedia: tracker.updateUnsupportedMediaForMessageIds(messageIds: Set(cloud.map { MessageAndThreadId(messageId: $0, threadId: threadId) }))
        case .secretMedia: tracker.refreshSecretMediaMediaForMessageIds(messageIds: ids)
        case .stories: tracker.refreshStoriesForMessageIds(messageIds: ids)
        case .factCheck: _ = engine.messages.getMessagesFactCheck(messageIds: Array(ids)).startStandalone()
        case .liveLocation: tracker.updateSeenLiveLocationForMessageIds(messageIds: ids)
        case .extendedMedia: tracker.updatedExtendedMediaForMessageIds(messageIds: ids)
        case .seenMention: tracker.updateMarkMentionsSeenForMessageIds(messageIds: ids)
        case .seenReaction: tracker.updateMarkReactionsAndVotesSeenForMessageIds(messageIds: ids)
        }
    }
}

extension Message {
    var needsNearby: Set<ChatMessageNeed> {
        var needs = Set<ChatMessageNeed>()
        if attributes.contains(where: { $0 is ViewCountMessageAttribute }) { needs.insert(.views) }
        if anyMedia is TelegramMediaUnsupported { needs.insert(.supportedMedia) }
        if id.peerId.namespace == Namespaces.Peer.CloudChannel || id.peerId.namespace == Namespaces.Peer.CloudGroup { needs.insert(.reactions) }
        return needs
    }

    func needsWhenVisible(at now: Int32) -> Set<ChatMessageNeed> {
        var needs = Set<ChatMessageNeed>()
        for attribute in attributes {
            switch attribute {
            case is ContentRequiresValidationMessageAttribute:
                needs.insert(.supportedMedia)
            case is ReplyStoryAttribute:
                needs.insert(.stories)
            case let check as FactCheckMessageAttribute:
                if case .Pending = check.content { needs.insert(.factCheck) }
            case let mention as ConsumablePersonalMentionMessageAttribute where !mention.consumed && !mention.pending:
                if !attributes.contains(where: { ($0 as? ConsumableContentMessageAttribute)?.consumed == false }) { needs.insert(.seenMention) }
            case let reactions as ReactionsMessageAttribute where reactions.hasUnseen:
                needs.insert(.seenReaction)
            default:
                break
            }
        }
        for item in media {
            switch item {
            case is TelegramMediaUnsupported:
                needs.insert(.supportedMedia)
            case is TelegramMediaStory:
                needs.insert(.stories)
            case let page as TelegramMediaWebpage:
                if case let .Loaded(content) = page.content, content.story != nil { needs.insert(.stories) }
            case let map as TelegramMediaMap:
                if flags.contains(.Incoming), let period = map.liveBroadcastingTimeout, Int64(timestamp) + Int64(period) > now { needs.insert(.liveLocation) }
            case let file as TelegramMediaFile:
                if id.peerId.namespace == Namespaces.Peer.SecretChat, file.isAnimatedSticker, file.fileId.namespace == Namespaces.Media.CloudFile,
                   let size = file.size, (1 ... 128 * 1024).contains(size), !file.attributes.contains(.hintIsValidated) {
                    needs.insert(.secretMedia)
                }
            case let invoice as TelegramMediaInvoice:
                guard case .preview? = invoice.extendedMedia else { break }
                needs.insert(.extendedMedia)
                if invoice.version != TelegramMediaInvoice.lastVersion { needs.insert(.supportedMedia) }
            case let paid as TelegramMediaPaidContent:
                if case .preview? = paid.extendedMedia.first { needs.insert(.extendedMedia) }
            case let poll as TelegramMediaPoll:
                if poll.results.hasUnseenVotes == true, media.first === poll { needs.insert(.seenReaction) }
            default:
                break
            }
        }
        return needs
    }
}
