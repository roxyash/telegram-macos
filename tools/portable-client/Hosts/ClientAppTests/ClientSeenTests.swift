@testable import ClientApp
import Foundation
import LoomCore
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest

final class ClientSeenTests: XCTestCase {
    private let group = SamplePeers.id(7, Namespaces.Peer.CloudGroup), forum = ClientSample.forum.id
    private let mention = ConsumablePersonalMentionMessageAttribute(consumed: false, pending: false)
    private let presence = ClientPresence(ask: { $0(0) }, wait: { _, _ in NSObject() })
    private var canRead = true

    func testMarksFollowTheRulesOfTheMacList() throws {
        let labels = try SamplePeers.labels()
        func marks(_ kinds: [MessageCounterKind], _ unread: Int, isMarked: Bool = false) -> [String] {
            let counters = Dictionary(uniqueKeysWithValues: MessageCounterKind.all.map { ($0, MessageCounterStats(count: kinds.contains($0) ? 1 : 0, knownMembers: 0, lowest: nil, confirmed: true)) })
            let facts = labels.marks(counters, unread: unread, isMarked: isMarked)
            return [facts["badge"]?.asString ?? "none"] + ["mention", "reaction", "poll"].filter { facts[$0]?.isTruthy == true }
        }
        XCTAssertEqual(marks([], 0), [""])
        XCTAssertEqual(marks([], 0, isMarked: true), [" "])
        XCTAssertEqual(marks([], 1), ["1"])
        XCTAssertEqual(marks([.mention], 1), ["", "mention"])
        XCTAssertEqual(marks([.mention], 2), ["2", "mention"])
        XCTAssertEqual(marks([.reaction, .pollVote], 1), ["1", "reaction", "poll"])
    }

    func testOnlyMessagesInReachAreAsked() throws {
        var asked: [ChatMessageNeed: Set<Int32>] = [:]
        let seen = ClientSeen(canRead: { true }) { need, ids in asked[need, default: []].formUnion(ids.map(\.id)) }
        let posts = (0 ..< 10).map { message(Int32($0), [ViewCountMessageAttribute(count: 1), mention, FactCheckMessageAttribute(content: .Pending, hash: 1)]) }
        seen.look(.init(shown: 4 ..< 6, nearby: 2 ..< 8)) { Array(posts[$0]) }
        try wait { asked.count == 4 }
        XCTAssertEqual(asked, [.views: [2, 3, 4, 5, 6, 7], .reactions: [2, 3, 4, 5, 6, 7], .factCheck: [4, 5], .seenMention: [4, 5]])
    }

    func testAMessageThatLeavesTheScreenAtOnceIsNotSeen() throws {
        var marked: Set<Int32> = []
        let seen = ClientSeen(canRead: { true }) { need, ids in if need == .seenMention { marked.formUnion(ids.map(\.id)) } }
        let posts = (0 ..< 10).map { message(Int32($0), [mention]) }
        for start in [0, 3, 6] { seen.look(.init(shown: start ..< start + 2, nearby: 0 ..< 10)) { Array(posts[$0]) } }
        try wait { !marked.isEmpty }
        XCTAssertEqual(marked, [6, 7])
        seen.look(.init(shown: 0 ..< 1, nearby: 0 ..< 10)) { Array(posts[$0]) }
        try wait { marked.contains(0) }
        XCTAssertEqual(marked, [0, 6, 7])
    }

    func testReactionsAreAskedAgainOnlyWhileTheUserReads() throws {
        var asked: [ChatMessageNeed: Int] = [:], questions = 0
        let seen = ClientSeen(canRead: { [unowned self] in questions += 1; return canRead }) { need, _ in asked[need, default: 0] += 1 }
        let posts = [message(1, [mention, ViewCountMessageAttribute(count: 1)])], look = { seen.look(.init(shown: 0 ..< 1, nearby: 0 ..< 1)) { Array(posts[$0]) } }
        canRead = false
        look()
        pass(1.5)
        XCTAssertEqual(asked, [:])
        canRead = true
        look()
        try wait { asked == [.reactions: 1, .views: 1, .seenMention: 1] }
        try wait { asked[.reactions] == 2 }
        (canRead, questions) = (false, 0)
        try wait { questions > 0 }
        questions = 0
        pass(6)
        XCTAssertEqual(questions, 0)
        XCTAssertEqual(asked[.reactions], 2)
        canRead = true
        look()
        try wait { asked[.reactions] == 3 }
        XCTAssertEqual(asked[.views], 1)
    }

    func testAMentionIsSeenOnlyWhenTheUserLooksAtIt() throws {
        let sample = try start()
        put([mention], 9000, in: group, sample)
        try sample.settle("the mark") { self.marks(sample, self.group) == ["mention"] }
        XCTAssertTrue(sample.shows("icon.chatListMention"))
        try open(PeerAndThreadId(peerId: group, threadId: nil), sample)
        watch(sample)
        XCTAssertEqual(marks(sample, group), ["mention"])

        sample.app.ask(ClientDialog(text: "Wait", single: true)) { _ in }
        presence.activate(true)
        watch(sample)
        XCTAssertEqual(marks(sample, group), ["mention"])
        XCTAssertNotEqual(unread(sample, group), 0)

        try sample.tap("dialog-ok")
        try sample.settle("no mark") { self.marks(sample, self.group).isEmpty && self.unread(sample, self.group) == 0 }
        XCTAssertFalse(sample.shows("icon.chatListMention"))
    }

    func testAMentionFurtherUpStaysUntilItIsReached() throws {
        let sample = try start()
        sample.size.height = 700
        presence.activate(true)
        try open(PeerAndThreadId(peerId: group, threadId: nil), sample)
        let loaded = Set(sample.app.screens["history"]?.value("rows").asList?.compactMap { $0.fields?["k"]?.asInt } ?? [])
        let id = try XCTUnwrap(first(sample.account.postbox.transaction { [group] transaction in
            var oldest: MessageId?
            transaction.withAllMessages(peerId: group, namespace: Namespaces.Message.Cloud) { message in
                if loaded.contains(Int(message.stableId)) { oldest = min(oldest ?? message.id, message.id) }
                return true
            }
            return oldest
        }) ?? nil)
        change(id, sample) { [mention] in $0 + [mention] }
        try sample.settle("the mark") { self.marks(sample, self.group) == ["mention"] }
        watch(sample)
        XCTAssertEqual(marks(sample, group), ["mention"])
        sample.history?.reveal(id)
        try sample.settle("no mark") { self.marks(sample, self.group).isEmpty }
    }

    func testReactionsAndVotesInATopicAreSeenThere() throws {
        let sample = try start()
        presence.activate(true)
        let reaction = ReactionsMessageAttribute(canViewList: true, isTags: false, reactions: [MessageReaction(value: .builtin("👍"), count: 1, chosenOrder: nil)],
                                                 recentPeers: [.init(value: .builtin("👍"), isLarge: false, isUnseen: true, isMy: false, peerId: SamplePeers.id(3), timestamp: 1)], topPeers: [])
        let poll = TelegramMediaPoll(pollId: MediaId(namespace: Namespaces.Media.CloudPoll, id: 9001), publicity: .anonymous, kind: .poll(multipleAnswers: false), text: "Which one?", textEntities: [], options: [], correctAnswers: nil,
                                     results: TelegramMediaPollResults(voters: nil, totalVoters: 0, recentVoters: [], solution: nil, hasUnseenVotes: true, canViewStats: false), isClosed: false, deadlineTimeout: nil, deadlineDate: nil, pollHash: 0)
        put([reaction], 9000, in: forum, thread: 3, sample)
        put([], media: [poll], 9001, in: forum, thread: 3, sample)
        try sample.settle("the marks of the forum") { self.marks(sample, self.forum) == ["reaction", "poll"] }
        try sample.tap(PeerAndThreadId(peerId: forum, threadId: nil).row)
        try sample.settle("the marks of the topic") { self.marks(sample, self.forum, 3) == ["reaction", "poll"] }
        XCTAssertEqual(marks(sample, forum, 4), [])
        try open(PeerAndThreadId(peerId: forum, threadId: 4), sample)
        watch(sample)
        XCTAssertEqual(marks(sample, forum, 3), ["reaction", "poll"])
        try open(PeerAndThreadId(peerId: forum, threadId: 3), sample)
        try sample.settle("no mark") { self.marks(sample, self.forum, 3).isEmpty }
    }

    func testCountersOfWhatIsOnScreenAreChecked() throws {
        let sample = try start()
        sample.size.height = 500
        let chats = try XCTUnwrap(sample.app.main?.chats), list = try XCTUnwrap(chats.screen.scroller)
        try sample.settle("the first rows") { chats.counters.places.count < sample.chats.count && !chats.counters.places.isEmpty }
        let first = chats.counters.places
        XCTAssertEqual(first, Set(sample.rows.prefix(first.count)))
        list.scrollOffset.y = list.maxScrollOffset
        try sample.settle("the last rows") { chats.counters.places.contains(sample.rows.last!) }
        XCTAssertFalse(chats.counters.places.contains(sample.rows[0]))
        try open(PeerAndThreadId(peerId: forum, threadId: 3), sample)
        XCTAssertEqual(sample.history?.counters.places, [PeerAndThreadId(peerId: forum, threadId: nil), PeerAndThreadId(peerId: forum, threadId: 3)])
    }

    private func start() throws -> SampleApp {
        let sample = try SampleApp(self, opensSettings: false, presence: presence)
        try sample.settle("chats") { sample.chats.contains(self.group) && sample.chats.contains(self.forum) }
        _ = first(sample.account.postbox.transaction { [group, forum] transaction in
            for (peer, thread) in [(group, nil), (forum, nil), (forum, 3), (forum, 4)] as [(PeerId, Int64?)] {
                for kind in MessageCounterKind.all { transaction.resetMessageCounter(MessageCounterKey(peerId: peer, threadId: thread, kind: kind), holeUpperBound: 0, count: 0, confirmed: true, answerMessageIds: []) }
            }
        })
        return sample
    }

    private func open(_ place: PeerAndThreadId, _ sample: SampleApp) throws {
        sample.app.main?.open(place)
        try sample.settle("chat \(place.row)") { sample.history?.place == place && sample.history?.isLoading == false && sample.history?.count ?? 0 > 1 }
    }

    private func watch(_ sample: SampleApp) {
        let end = Date().addingTimeInterval(1)
        while Date() < end { sample.draw() }
    }

    private func marks(_ sample: SampleApp, _ peer: PeerId, _ thread: Int64? = nil) -> [String] {
        let rows = sample.app.screens["chats"]?.value("rows"), id = PeerAndThreadId(peerId: peer, threadId: thread).row
        let row = ["pinned", "rest"].flatMap { rows?.fields?[$0]?.asList ?? [] }.first { $0.fields?["id"]?.asString == id }
        return ["mention", "reaction", "poll"].filter { row?.fields?[$0]?.isTruthy == true }
    }

    private func unread(_ sample: SampleApp, _ peer: PeerId) -> Int32? { first(sample.account.postbox.transaction { $0.getCombinedPeerReadState(peer)?.count ?? 0 }) }

    private func put(_ attributes: [MessageAttribute], media: [Media] = [], _ id: Int32, in peer: PeerId, thread: Int64? = nil, _ sample: SampleApp) {
        let message = StoreMessage(id: MessageId(peerId: peer, namespace: Namespaces.Message.Cloud, id: id), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: thread, timestamp: Int32(Date().timeIntervalSince1970), flags: [.Incoming],
                                   tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: SamplePeers.id(3), text: "Can you look at this?", attributes: attributes, media: media)
        _ = first(sample.account.postbox.transaction { transaction in
            ClientSample.keep([message], in: peer, last: id, unread: 1, transaction)
            transaction.closeHistoryRange(peerId: peer, threadId: thread, namespace: Namespaces.Message.Cloud, space: .everywhere, range: 1 ... Int32.max - 1)
        })
    }

    private func change(_ id: MessageId, _ sample: SampleApp, _ attributes: @escaping ([MessageAttribute]) -> [MessageAttribute]) {
        _ = first(sample.account.postbox.transaction { transaction in
            transaction.updateMessage(id) { old in
                .update(StoreMessage(id: old.id, customStableId: nil, globallyUniqueId: old.globallyUniqueId, groupingKey: old.groupingKey, threadId: old.threadId, timestamp: old.timestamp, flags: StoreMessageFlags(old.flags), tags: old.tags,
                                     globalTags: old.globalTags, localTags: old.localTags, forwardInfo: nil, authorId: old.author?.id, text: old.text, attributes: attributes(old.attributes), media: old.media))
            }
        })
    }

    private func message(_ id: Int32, _ attributes: [MessageAttribute]) -> Message {
        Message(stableId: UInt32(id), stableVersion: 0, id: MessageId(peerId: group, namespace: Namespaces.Message.Cloud, id: id), globallyUniqueId: nil, groupingKey: nil, groupInfo: nil, threadId: nil, timestamp: 1, flags: [.Incoming], tags: [], globalTags: [],
                localTags: [], customTags: [], forwardInfo: nil, author: nil, text: "", attributes: attributes, media: [], peers: SimpleDictionary(), associatedMessages: SimpleDictionary(), associatedMessageIds: [], associatedMedia: [:], associatedThreadInfo: nil,
                associatedStories: [:])
    }

    private func pass(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func wait(_ done: () -> Bool) throws {
        let end = Date().addingTimeInterval(10)
        while !done(), Date() < end { pass(0.02) }
        if !done() { throw Failure("nothing asked") }
    }
}
