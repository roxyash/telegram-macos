import Foundation
import LoomCore
import Postbox
import TelegramCore

final class ClientSeen {
    struct Span: Equatable { let shown, nearby: Range<Int> }

    private let canRead: () -> Bool
    private let request: (ChatMessageNeed, Set<MessageId>) -> Void
    private var span: Span?
    private var shown = Set<MessageId>()
    private var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            for need in [ChatMessageNeed.reactions, .factCheck] { managers[need]?.setActive(isActive) }
        }
    }
    private lazy var managers = ChatMessageNeed.managers { [weak self] in self?.process($0, $1) }

    init(canRead: @escaping () -> Bool, request: @escaping (ChatMessageNeed, Set<MessageId>) -> Void) { (self.canRead, self.request) = (canRead, request) }

    func look(_ span: Span, _ messages: (Range<Int>) -> [Message]) {
        guard canRead() else { return rest() }
        guard span != self.span else { return }
        let found = messages(span.shown), needs = ChatMessageNeed.collect(shown: found, nearby: messages(span.nearby), at: Int32(Date().timeIntervalSince1970))
        (self.span, shown, isActive) = (span, Set(found.map(\.id)), true)
        for (need, manager) in managers { manager.add(needs[need] ?? []) }
    }

    func forget() { span = nil }

    private func rest() { (span, shown, isActive) = (nil, [], false) }

    private func process(_ need: ChatMessageNeed, _ ids: Set<MessageId>) {
        var ids = ids
        switch need {
        case .reactions, .factCheck:
            guard canRead() else { return rest() }
        case .seenMention, .seenReaction:
            guard canRead() else { return rest() }
            ids = ids.filter { $0.namespace == Namespaces.Message.Cloud && shown.contains($0) }
        default: break
        }
        if !ids.isEmpty { request(need, ids) }
    }
}

final class ClientCounters {
    private let tracker: AccountViewTracker
    private(set) var places = Set<PeerAndThreadId>()
    private var context: Int { ObjectIdentifier(self).hashValue }

    init(_ account: Account) { tracker = account.viewTracker }

    deinit { tracker.endMessageCounterContext(context: context) }

    func show(_ shown: [PeerAndThreadId]) {
        let open = shown.filter { $0.peerId.namespace != Namespaces.Peer.SecretChat }
        let places = Set(open + open.map { PeerAndThreadId(peerId: $0.peerId, threadId: nil) })
        guard places != self.places else { return }
        self.places = places
        tracker.updateVisibleMessageCounters(context: context, threads: places.map { ($0.peerId, $0.threadId) })
        tracker.updateMessageCounterContextShown(context: context, isShown: !places.isEmpty)
    }
}

extension ClientLabels {
    func marks(_ counters: [MessageCounterKind: MessageCounterStats], unread: Int, isMarked: Bool) -> [String: Value] {
        func has(_ kind: MessageCounterKind) -> Bool { counters[kind].map { $0.count > 0 } ?? false }
        return ["badge": .string(events.unreadBadge(unread, isMarked: isMarked, hasMention: has(.mention))), "mention": .bool(has(.mention)), "reaction": .bool(has(.reaction)), "poll": .bool(has(.pollVote))]
    }
}
