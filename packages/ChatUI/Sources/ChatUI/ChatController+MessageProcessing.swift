import ChatCore
import ChatHistoryModel
import Foundation
import LoomCore; import LoomUI; import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramMediaImages

extension ChatController {
    func process(_ need: ChatMessageNeed, _ ids: Set<MessageId>) {
        var ids = ids
        if need == .seenMention || need == .seenReaction {
            ids = visibleMessageIdsForReading(ids)
            guard !ids.isEmpty else { return }
            if need == .seenReaction { playUnseenReactions(ids, checkUnseen: true) }
        }
        need.request(ids, threadId: chatLocation.threadId, clientId: viewCountClientId, engine: context.engine)
    }

    func handleVisibleMessages() {
        let history = genericView.history, viewport = history.frame.height
        if let row = history.topVisibleRow, let id = (history.item(at: row) as? ChatHistoryMessageRow)?.message?.id {
            historyState = historyState.withRemovingReplies(max: id)
        }
        guard context.window.isKeyWindow else { return }

        let rows = historyMessages().map { (row: $0, rect: history.visibleRect(of: $0)) }
        let messages = rows.flatMap(\.row.messages), nearby = historyMessages(inset: viewport).flatMap(\.messages)
        if let newest = messages.first { newestVisibleMessage.set(newest.id) }

        let needs = ChatMessageNeed.collect(shown: messages, nearby: nearby, at: context.timestamp)
        for (need, manager) in messageManagers { manager.add(needs[need] ?? []) }

        let inputHeight = chatInteraction.bottomInset.with { $0 }
        let shown = rows.filter { $0.rect.height >= $0.row.height - 10 }.compactMap(\.row.lastMessage)
        let partlyShown = rows.first { $0.rect.height > 0 && history.rectOf(item: $0.row).maxY - history.clipBounds.minY > inputHeight }
        if let newest = shown.first ?? partlyShown?.row.lastMessage {
            let local = newest.id.namespace == Namespaces.Message.Local ? shown.filter { $0.id.namespace == newest.id.namespace } : []
            advanceReadMark(to: MessageIndex(local.max { $0.id < $1.id } ?? newest))
        }

        translate(nearby.filter { $0.id.namespace == Namespaces.Message.Cloud })

        for case let ad? in rows.filter({ $0.rect.height == $0.row.height }).flatMap(\.row.messages).map(\.adAttribute) {
            adSeen(ad.opaqueId)
        }
        placeAds()

        readMetricsManager?.surface = feedEventSurface
        readMetricsManager?.updateVisibleMessages(rows.filter { $0.row.view != nil || $0.rect.height > 0 }.flatMap { row, rect in
            row.messages.filter { $0.id.namespace == Namespaces.Message.Cloud }.map { .init(messageId: $0.id, itemHeight: row.height, visibleRect: rect, viewportHeight: viewport) }
        })
        readMetricsManager?.recordUserActivity()
    }

    private func translate(_ messages: [Message]) {
        guard let liveTranslate else { return }
        var written = messages.filter { message in
            !message.text.isEmpty || message.media.first is TelegramMediaPoll || message.attributes.contains { $0 is RichTextMessageAttribute }
        }
        if let pinned = chatInteraction.presentation.pinnedMessageId?.message, !pinned.text.isEmpty { written.append(pinned) }
        let replies = messages.compactMap { message in message.replyAttribute.flatMap { message.associatedMessages[$0.messageId] } }.filter { !$0.text.isEmpty }
        let spoken = messages.filter { message in
            guard let file = message.media.first as? TelegramMediaFile, file.isVoice || file.isInstantVideo, case .revealed(true) = uiState.transribe[message.id] else { return false }
            return true
        }
        if !written.isEmpty || !replies.isEmpty { liveTranslate.translate(written, replies: replies) }
        if !spoken.isEmpty { liveTranslate.translateTranscription(spoken.sorted { $0.id < $1.id }) }
    }
}
