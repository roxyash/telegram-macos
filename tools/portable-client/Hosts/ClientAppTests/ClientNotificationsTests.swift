@testable import ClientApp
import Foundation
import ImageDecodeIsolated
import LoomCore
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest

final class ClientNotificationsTests: XCTestCase {
    private typealias Arrival = ClientSampleArrivals.Arrival
    private let mira = SamplePeers.id(2), tomas = SamplePeers.id(3), ada = SamplePeers.id(4), noor = SamplePeers.id(5), lena = SamplePeers.id(12)
    private let group = SamplePeers.id(7, Namespaces.Peer.CloudGroup), club = SamplePeers.id(9, Namespaces.Peer.CloudChannel), diary = SamplePeers.id(10, Namespaces.Peer.CloudChannel)
    private let forum = ClientSample.forum.id, hidden = "You have a new message"

    override func tearDown() { Platform.install(Platform.headless()) }

    private func from(_ peer: PeerId, _ text: String, _ entities: [MessageTextEntity] = [], media: [Media] = [], attributes: [MessageAttribute] = []) -> Arrival {
        Arrival(chat: peer, author: peer, text: text, entities: entities, attributes: attributes, media: media)
    }

    private func todo(_ text: String, _ entities: [MessageTextEntity]) -> Media { TelegramMediaTodo(flags: [], text: text, textEntities: entities, items: []) }

    func testAPrivateMessageShowsTheSenderAndTheText() throws {
        let sample = try SampleNotifications(self)
        let ids = try sample.arrive(from(noor, "Two\nlines"))
        let request = try XCTUnwrap(sample.shown.first)
        XCTAssertEqual([request.title, request.subtitle, request.body, request.soundName, request.categoryIdentifier, request.dismissButtonTitle], ["Noor Haddad", nil, "Two\nlines", "default", "reply", "Mark as Read"])
        XCTAssertEqual(getNotificationMessageId(userInfo: request.userInfo, for: "reply"), ids[0])
        XCTAssertEqual(request.userInfo["accountId"] as? Int64, sample.account.id.int64)
        XCTAssertEqual(sample.service.categories.first?.reply?.placeholder, "Type a message...")
        XCTAssertEqual(sample.service.posts.count, 1)
    }

    func testAGroupShowsItsTitleAndTheSender() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(Arrival(chat: club, author: noor, text: "Gloves are packed"))
        XCTAssertEqual(sample.shown.map { [$0.title, $0.subtitle, $0.body] }, [["Kite Club", "Noor Haddad", "Gloves are packed"]])
        try sample.arrive(Arrival(chat: diary, author: diary, text: "Fog at last"))
        XCTAssertEqual(sample.shown.last.map { [$0.title, $0.subtitle, $0.body, $0.categoryIdentifier] }, ["Cloud Diary", nil, "Fog at last", nil])
    }

    func testAMutedChatStaysSilentUntilSomeoneMentionsTheUser() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(from(tomas, "Nobody hears this"), Arrival(chat: group, author: noor, text: "Nor this"))
        XCTAssertTrue(sample.service.posts.isEmpty)
        try sample.arrive(Arrival(chat: group, author: noor, text: "Alex, look", attributes: [NotificationInfoMessageAttribute(flags: .personal), ConsumablePersonalMentionMessageAttribute(consumed: false, pending: false)]))
        XCTAssertEqual(sample.shown.map(\.body), ["Alex, look"])
    }

    func testACategoryThatIsOffStaysSilentExceptForItsExceptions() throws {
        let sample = try SampleNotifications(self)
        sample.set { $0.privateChats.enabled = false }
        try sample.arrive(from(noor, "Off"))
        XCTAssertTrue(sample.service.posts.isEmpty)
        try sample.arrive(from(ada, "On"), Arrival(chat: club, author: noor, text: "Groups are on"))
        XCTAssertEqual(sample.shown.map(\.title), ["Ada Park", "Kite Club"])
        sample.set { $0.groupChats.enabled = false }
        sample.set { $0.channels.enabled = false }
        try sample.arrive(Arrival(chat: club, author: noor, text: "Off"), Arrival(chat: diary, author: diary, text: "Off"))
        XCTAssertEqual(sample.service.posts.count, 2)
    }

    func testASilentMessageMakesNoSound() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(from(noor, "Shh", attributes: [NotificationInfoMessageAttribute(flags: .muted)]))
        XCTAssertEqual(sample.shown.map { [$0.title, $0.soundName] }, [["Noor Haddad 🔕", nil]])
    }

    func testTheChosenToneCanBeNone() throws {
        let sample = try SampleNotifications(self)
        sample.set { $0.privateChats.sound = PeerMessageSound.none }
        try sample.arrive(from(noor, "No sound"), Arrival(chat: club, author: noor, text: "Sound"))
        XCTAssertEqual(sample.shown.map(\.soundName), [nil, "default"])
        try sample.set { $0.withUpdatedTone(PeerMessageSound.none) }
        try sample.arrive(Arrival(chat: club, author: noor, text: "No sound either"))
        XCTAssertEqual(sample.shown.last?.soundName, nil)
    }

    func testNothingIsShownWhileTheWindowIsActiveUnlessItIsWanted() throws {
        let sample = try SampleNotifications(self)
        sample.activate()
        try sample.arrive(from(noor, "Seen in the list"))
        XCTAssertTrue(sample.service.posts.isEmpty)
        try sample.set { $0.withUpdatedSnoof(false) }
        try sample.arrive(from(noor, "Wanted"))
        XCTAssertEqual(sample.shown.map(\.body), ["Wanted"])
    }

    func testTheOpenChatNotifiesAndStaysUnreadOnlyInTheBackground() throws {
        let sample = try SampleNotifications(self)
        try sample.set { $0.withUpdatedSnoof(false) }
        sample.activate()
        sample.sample.app.main?.open(noor)
        try sample.sample.settle("chat") { sample.sample.history?.isLoading == false }
        try sample.arrive(from(noor, "Read at once"))
        XCTAssertTrue(sample.service.posts.isEmpty)
        sample.activate(false)
        let ids = try sample.arrive(from(noor, "In the background"))
        for _ in 0 ..< 40 { sample.sample.draw() }
        XCTAssertEqual(sample.shown.map(\.body), ["In the background"])
        let isUnread = { try sample.change { $0.getCombinedPeerReadState(self.noor)?.isIncomingMessageIndexRead(MessageIndex(id: ids[0], timestamp: 0)) == false } }
        XCTAssertTrue(try isUnread())
        sample.activate()
        try sample.sample.settle("read chat") { sample.shown.isEmpty }
        XCTAssertFalse(try isUnread())
    }

    func testAnArchivedChatNotifiesLikeOnTheMacUntilItIsMuted() throws {
        let sample = try SampleNotifications(self), lena = lena
        try sample.arrive(from(lena, "It is still at the post office"))
        XCTAssertEqual(sample.shown.map(\.title), ["Lena Voss"])
        try sample.change { $0.updateCurrentPeerNotificationSettings([lena: TelegramPeerNotificationSettings(muteState: .muted(until: .max), messageSound: .default, displayPreviews: .default, storySettings: .default)]) }
        try sample.arrive(from(lena, "Muted"))
        XCTAssertEqual(sample.service.posts.count, 1)
    }

    func testEveryPreviewSwitchHidesTheText() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(from(ada, "secret one"))
        XCTAssertEqual(sample.shown.map { [$0.title, $0.subtitle, $0.body] }, [["Ada Park", nil, hidden]])
        sample.set { $0.groupChats.displayPreviews = false }
        try sample.arrive(Arrival(chat: club, author: noor, text: "secret two"))
        XCTAssertEqual(sample.shown.last.map { [$0.title, $0.subtitle, $0.body] }, ["Kite Club", nil, hidden])
        try sample.set { $0.withUpdatedDisplayPreviews(false) }
        try sample.arrive(from(noor, "secret three"), from(noor, "secret four"))
        XCTAssertEqual(sample.shown.last.map { [$0.title, $0.body] }, ["Noor Haddad (2)", hidden])
        XCTAssertFalse(sample.texts.contains { $0.contains("secret") }, "\(sample.texts)")
    }

    func testAHiddenMessageHidesTheOnesBeforeIt() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(from(noor, "visible words"))
        sample.set { $0.privateChats.displayPreviews = false }
        try sample.arrive(from(noor, "hidden words"))
        XCTAssertEqual(sample.shown.map(\.body), [hidden])
    }

    func testTurningPreviewsOffRemovesWhatIsShown() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(from(noor, "Visible"))
        try sample.set { $0.withUpdatedDisplayPreviews(false) }
        XCTAssertTrue(sample.shown.isEmpty)
    }

    func testSpoilersAndLoginCodesAreCovered() throws {
        let sample = try SampleNotifications(self), service = ClientSampleArrivals.service
        try sample.arrive(from(noor, "It is a kite", [MessageTextEntity(range: 8 ..< 12, type: .Spoiler)]))
        XCTAssertEqual(sample.shown.last?.body, "It is a ⠿⠿⠿⠿")
        try sample.arrive(from(club, "", media: [todo("Buy a ring", [MessageTextEntity(range: 6 ..< 10, type: .Spoiler)])]))
        XCTAssertEqual(sample.shown.last?.body.hasSuffix("Buy a ⠿⠿⠿⠿"), true)
        try sample.arrive(from(service, "Login code: 48213. Do not give this code to anyone."))
        XCTAssertEqual(sample.shown.last?.body, "Login code: ⠿⠿⠿⠿⠿. Do not give this code to anyone.")
        try sample.arrive(from(service, "", media: [TelegramMediaAction(action: .customText(text: "Code 71993", entities: [], additionalAttributes: nil))]))
        try sample.arrive(from(SamplePeers.id(489_000), "Your code is 55-010"))
        for code in ["kite", "ring", "48213", "71993", "55-010"] { XCTAssertFalse(sample.texts.contains { $0.contains(code) }, code) }
    }

    func testASecretChatShowsNoText() throws {
        let sample = try SampleNotifications(self), secret = SamplePeers.id(77, Namespaces.Peer.SecretChat), noor = noor
        try sample.change { transaction in
            transaction.updatePeersInternal([TelegramSecretChat(id: secret, creationDate: 0, regularPeerId: noor, accessHash: 0, role: .participant, embeddedState: .active, messageAutoremoveTimeout: nil)]) { $1 }
        }
        try sample.arrive(Arrival(chat: secret, author: noor, text: "Between us", space: Namespaces.Message.SecretIncoming))
        XCTAssertEqual(sample.shown.map { [$0.title, $0.subtitle, $0.body] }, [["Noor Haddad", nil, hidden]])
    }

    func testAPasscodeHidesEverything() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(from(noor, "Before"))
        try sample.lock()
        XCTAssertTrue(sample.shown.isEmpty)
        try sample.arrive(from(noor, "One"), from(noor, "Two"))
        XCTAssertEqual(sample.shown.map { [$0.title, $0.subtitle, $0.body, $0.soundName, $0.categoryIdentifier, $0.dismissButtonTitle] }, [["Telegram", nil, hidden, nil, nil, nil]])
        XCTAssertNil(sample.shown.first?.image)
        try sample.lock(false)
        try sample.arrive(from(noor, "After"))
        XCTAssertEqual(sample.shown.first?.body.hasSuffix("After"), true)
    }

    func testMessagesOfAChatShareOneNotification() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(Arrival(chat: club, author: noor, text: "One"))
        try sample.arrive(Arrival(chat: club, author: ada, text: "Two\nlines"), from(noor, "Elsewhere"))
        XCTAssertEqual(sample.shown.map(\.title), ["Kite Club (2)", "Noor Haddad"])
        XCTAssertEqual(sample.shown.first?.body, "Noor Haddad: One\nAda Park: Two lines")
        for number in 3 ... 9 { try sample.arrive(Arrival(chat: club, author: noor, text: "\(number)")) }
        XCTAssertEqual(sample.shown.last?.title, "Kite Club (9)")
        XCTAssertEqual(sample.shown.last?.body, (5 ... 9).map { "Noor Haddad: \($0)" }.joined(separator: "\n"))
        XCTAssertEqual(sample.shown.count, 2)
    }

    func testMessagesThatArriveTogetherAreCounted() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(from(noor, "1"), from(noor, "2"), from(noor, "3"), from(noor, "4"), from(noor, "5"), from(noor, "6"), from(noor, "7"))
        XCTAssertEqual(sample.service.posts.map(\.title), ["Noor Haddad (7)"])
        XCTAssertEqual(sample.shown.first?.body, "3\n4\n5\n6\n7")
    }

    func testADismissedNotificationStartsAgainWithTheNextMessage() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(from(noor, "Dismissed"))
        let batches = try sample.change { ClientSampleArrivals.batch([ClientSampleArrivals.store(self.from(self.noor, "New"), $0)], $0) }
        let feed = try XCTUnwrap(sample.notifications.feed(sample.account.id))
        try sample.settle("quiet feed") { feed.isQuiet }
        sample.service.dismiss()
        feed.receive(batches)
        try sample.settle("quiet feed") { feed.isQuiet }
        XCTAssertEqual(sample.shown.map { [$0.title, $0.body] }, [["Noor Haddad", "New"]])
    }

    func testAMessageThatArrivesBeforeTheDaemonAnswersIsAdded() throws {
        let sample = try SampleNotifications(self)
        sample.service.holds = true
        try sample.arrive(from(noor, "One"))
        try sample.arrive(from(noor, "Two"))
        sample.service.release()
        XCTAssertEqual(sample.shown.map(\.body), ["One\nTwo"])
    }

    func testAnAlbumIsOneMessage() throws {
        let sample = try SampleNotifications(self)
        func photo(_ id: Int64, _ text: String) -> Arrival {
            Arrival(chat: noor, author: noor, text: text, media: [TelegramMediaImage(imageId: MediaId(namespace: Namespaces.Media.LocalImage, id: id), representations: [], immediateThumbnailData: nil, reference: nil, partialReference: nil, flags: [])], album: 5)
        }
        try sample.arrive(photo(1, "Three of them"), photo(2, ""), photo(3, ""))
        XCTAssertEqual(sample.shown.map { [$0.title, $0.body] }, [["Noor Haddad", "Photo, Three of them"]])
    }

    func testReadingAChatAnywhereRemovesItsNotification() throws {
        let sample = try SampleNotifications(self), noor = noor
        let ids = try sample.arrive(from(noor, "One"), from(noor, "Two"))
        try sample.arrive(from(ada, "Stays"))
        try sample.change { $0.applyIncomingReadMaxId(ids[0]) }
        try sample.arrive(from(noor, "Three"))
        XCTAssertEqual(sample.shown.first { $0.title.hasPrefix("Noor") }?.body, "Two\nThree")
        let _ = sample.account.postbox.transaction { transaction in
            let last = transaction.getTopPeerMessageIndex(peerId: noor, namespace: Namespaces.Message.Cloud)
            if let last { transaction.applyIncomingReadMaxId(last.id) }
        }.start()
        try sample.settle("read") { sample.shown.count == 1 }
        XCTAssertEqual(sample.shown.map(\.title), ["Ada Park"])
    }

    func testAMessageReadBeforeItIsShownRemovesItAfterwards() throws {
        let sample = try SampleNotifications(self)
        sample.service.holds = true
        let ids = try sample.arrive(from(noor, "One"))
        try sample.change { $0.applyIncomingReadMaxId(ids[0]) }
        sample.service.release()
        try sample.settle("read") { sample.shown.isEmpty }
    }

    func testAMessageThatIsAlreadyReadOrGoneIsNotShown() throws {
        let sample = try SampleNotifications(self), noor = noor
        let batches = try sample.change { transaction -> [ClientNotificationFeed.Batch] in
            let ids = [ClientSampleArrivals.store(self.from(noor, "Read"), transaction), ClientSampleArrivals.store(self.from(noor, "Deleted"), transaction)]
            let batches = ClientSampleArrivals.batch(ids, transaction)
            transaction.applyIncomingReadMaxId(ids[0])
            transaction.deleteMessages([ids[1]], forEachMedia: nil)
            return batches
        }
        XCTAssertEqual(batches.count, 2)
        let feed = try XCTUnwrap(sample.notifications.feed(sample.account.id))
        feed.receive(batches)
        try sample.settle("quiet feed") { feed.isQuiet }
        XCTAssertTrue(sample.service.posts.isEmpty)
    }

    func testADeletedMessageLeavesTheNotification() throws {
        let sample = try SampleNotifications(self)
        let ids = try sample.arrive(from(noor, "Stays"), from(noor, "Goes"))
        try sample.change { $0.deleteMessages([ids[1]], forEachMedia: nil) }
        sample.notifications.feed(sample.account.id)?.refresh()
        try sample.settle("shorter notification") { sample.shown.first?.body == "Stays" }
        XCTAssertNil(sample.shown.first?.soundName)
        XCTAssertEqual(sample.shown.first.flatMap { getNotificationMessageId(userInfo: $0.userInfo, for: "reply") }, ids[0])
        try sample.change { $0.deleteMessages([ids[0]], forEachMedia: nil) }
        sample.notifications.feed(sample.account.id)?.refresh()
        try sample.settle("no notification") { sample.shown.isEmpty }
    }

    func testATopicHasItsOwnNotificationMuteAndReadMark() throws {
        let sample = try SampleNotifications(self), forum = forum
        try sample.arrive(Arrival(chat: forum, author: noor, text: "In releases", thread: 3), Arrival(chat: forum, author: ada, text: "In ideas", thread: 5), Arrival(chat: forum, author: ada, text: "In bugs", thread: 4))
        XCTAssertEqual(sample.shown.map { [$0.title, $0.subtitle, $0.body] }, [["Layout Forum", "Noor Haddad → Releases", "In releases"], ["Layout Forum", "Ada Park → Ideas", "In ideas"]])
        let last = try XCTUnwrap(getNotificationMessageId(userInfo: sample.shown[0].userInfo, for: "reply"))
        ClientThread(sample.account, peerId: forum, id: 3).read(MessageIndex(id: last, timestamp: Int32(Date().timeIntervalSince1970)))
        try sample.settle("read topic") { sample.shown.count == 1 }
        XCTAssertEqual(sample.shown.first?.body, "In ideas")
    }

    func testAClickOpensTheChatAtTheMessage() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(Arrival(chat: forum, author: noor, text: "In releases", thread: 3))
        sample.service.respond(.opened)
        try sample.sample.settle("topic") { sample.sample.history?.place == PeerAndThreadId(peerId: self.forum, threadId: 3) }
        XCTAssertEqual(sample.activations.count, 1)
    }

    func testAReplyIsSentToTheChatOrTheTopic() throws {
        let sample = try SampleNotifications(self), ada = ada, forum = forum
        try sample.arrive(from(ada, "Coming?"))
        sample.service.respond(.replied("On my way"))
        try sample.arrive(Arrival(chat: forum, author: noor, text: "Ready?", thread: 3))
        sample.service.respond(.replied("Yes"))
        func sent(_ peer: PeerId) throws -> Message? { try sample.change { transaction in transaction.getTopPeerMessageId(peerId: peer, namespace: Namespaces.Message.Local).flatMap(transaction.getMessage) } }
        try sample.settle("sent messages") { ((try? sent(ada)) ?? nil)?.text == "On my way" && ((try? sent(forum)) ?? nil) != nil }
        XCTAssertEqual(try sent(ada)?.text, "On my way")
        XCTAssertEqual(try sent(forum)?.text, "Yes")
        XCTAssertEqual(try sent(forum)?.threadId, 3)
        XCTAssertNil(sample.sample.history)
    }

    func testAChatWithoutTheRightToWriteOffersNoReply() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(Arrival(chat: forum, author: noor, text: "Closed topic", thread: 2))
        XCTAssertEqual(sample.shown.map(\.categoryIdentifier), [nil])
    }

    func testMarkAsReadReadsTheChatAndTheTopic() throws {
        let sample = try SampleNotifications(self), noor = noor, forum = forum
        try sample.arrive(from(noor, "One"))
        sample.service.respond(.dismissedWithButton)
        try sample.arrive(Arrival(chat: forum, author: noor, text: "Two", thread: 3))
        sample.service.respond(.dismissedWithButton)
        func unread() throws -> (Int32, Int32) {
            try sample.change { transaction in
                (transaction.getCombinedPeerReadState(noor)?.count ?? -1, transaction.getMessageHistoryThreadInfo(peerId: forum, threadId: 3)?.data.get(MessageHistoryThreadData.self)?.incomingUnreadCount ?? -1)
            }
        }
        try sample.settle("read chats") { (try? unread()).map { $0 == (0, 0) } == true }
    }

    func testAScheduledMessageRemindsTheUserEvenInTheActiveWindow() throws {
        let sample = try SampleNotifications(self), own = sample.account.peerId
        sample.activate()
        sample.sample.app.main?.open(noor)
        try sample.sample.settle("chat") { sample.sample.history?.isLoading == false }
        try sample.arrive(Arrival(chat: own, author: own, text: "Water the plants", attributes: [OutgoingScheduleInfoMessageAttribute(scheduleTime: 1, repeatPeriod: nil)], flags: []),
                          Arrival(chat: noor, author: own, text: "Happy birthday", attributes: [OutgoingScheduleInfoMessageAttribute(scheduleTime: 1, repeatPeriod: nil)], flags: []))
        XCTAssertEqual(sample.shown.map { [$0.title, $0.body, $0.categoryIdentifier] }, [["📆 Reminder", "Water the plants", nil], ["📆 Noor Haddad", "Happy birthday", nil]])
    }

    func testOwnMessagesAreSkipped() throws {
        let sample = try SampleNotifications(self), own = sample.account.peerId
        try sample.arrive(Arrival(chat: noor, author: own, text: "Sent from the phone"))
        XCTAssertTrue(sample.service.posts.isEmpty)
    }

    func testAnotherAccountIsNamedOpenedAndSilencedByItsSwitch() throws {
        let sample = try SampleNotifications(self, opensSettings: true), first = sample.account, noor = noor
        try sample.sample.tap("addAccount")
        try sample.sample.settle("new account") { sample.notifications.current?.accounts == 2 && sample.sample.app.main.map { $0.account.id != first.id } == true }
        try sample.sample.settle("feed") { sample.notifications.current?.primary == sample.sample.app.main?.account.id }
        sample.activate()
        try sample.arrive(from(noor, "To the first account"), on: first)
        XCTAssertEqual(sample.shown.map(\.title), ["Noor Haddad → alexsample"])
        sample.service.respond(.opened)
        try sample.sample.settle("switched account") { sample.sample.app.main?.account.id == first.id && sample.sample.history?.peerId == noor }
        let other = try XCTUnwrap(self.first(sample.sample.app.session.activeAccounts)?.accounts.first { $0.0 != first.id }?.1)
        try sample.set { $0.withUpdatedNotifyAllAccounts(false) }
        try sample.arrive(from(noor, "To the second account"), on: other)
        XCTAssertEqual(sample.service.posts.count, 1)
    }

    func testRemovingAnAccountRemovesItsNotifications() throws {
        let sample = try SampleNotifications(self)
        try sample.arrive(from(noor, "One"))
        sample.sample.app.session.logout(sample.account.id)
        try sample.settle("no notification") { sample.shown.isEmpty }
        XCTAssertNil(sample.notifications.feed(sample.account.id))
        try sample.settle("next account") { sample.sample.app.main.map { $0.account.id != sample.account.id } == true && sample.notifications.current?.accounts == 1 }
    }

    func testTheSwitchForThisDeviceStopsEverything() throws {
        let sample = try SampleNotifications(self)
        try sample.set { $0.withUpdatedEnables(false) }
        try sample.arrive(from(noor, "Off"))
        XCTAssertTrue(sample.service.posts.isEmpty)
        try sample.set { $0.withUpdatedEnables(true).withUpdatedMuteUntil(.max) }
        try sample.arrive(from(noor, "Muted"))
        XCTAssertTrue(sample.service.posts.isEmpty)
    }

    func testASystemWithoutNotificationsIsLeftAlone() throws {
        let sample = try SampleNotifications(self)
        sample.service.isSupported = false
        try sample.arrive(from(noor, "One"))
        XCTAssertTrue(sample.service.posts.isEmpty)
    }

    func testThePhotoOfTheChatIsDecodedByTheHelper() throws {
        let helpers = HeadlessIsolatedHelpers(), pixels = [UInt8](repeating: 200, count: 2 * 2 * 4)
        helpers.handle(IsolatedHelper.imageDecode.name) { _, answer in answer(DecodedImage(width: 2, height: 2, pixels: pixels).map { .reply(ImageDecodeReply.encode($0)) } ?? .crash) }
        Platform.install(Platform.headless(isolatedHelpers: helpers))
        let sample = try SampleNotifications(self)
        try sample.arrive(from(mira, "With a photo"), from(noor, "Without"))
        XCTAssertEqual(sample.shown.map(\.image?.width), [2, nil])
        try sample.arrive(from(mira, "Again"))
        XCTAssertEqual(sample.shown.last?.image?.width, 2)
        try sample.lock()
        try sample.arrive(from(mira, "Locked"))
        XCTAssertEqual(sample.shown.map(\.image?.width), [nil])
    }

    func testTheSwitchesOfThisDeviceAreSavedAndShown() throws {
        let sample = try SampleNotifications(self, opensSettings: true), window = sample.sample
        func value(_ key: String) -> Value? { window.page?.value("prefs").fields?[key] }
        try window.open("notifications", "Notifications")
        try window.settle("preferences") { value("enabled") == true }
        XCTAssertEqual(["previews", "attention", "showNotificationsOutOfFocus"].map(value), [true, false, true])
        for (id, key, on) in [("messagePreviews", "previews", false), ("bounce", "attention", true), ("snoof", "showNotificationsOutOfFocus", false), ("enabled", "enabled", false)] {
            try window.tap(id)
            try window.settle(id) { value(key) == .bool(on) }
        }
        try window.open("tone", "Notification Sound")
        try window.tap("none")
        try window.back("Notifications")
        try window.settle("tone") { window.page?.value("prefs").fields?["tone"]?.asString == "none" }
        let saved = try XCTUnwrap(first(appNotificationSettings(accountManager: window.app.session.manager)))
        XCTAssertEqual([saved.displayPreviews, saved.requestUserAttention, saved.showNotificationsOutOfFocus, saved.enabled, saved.tone == PeerMessageSound.none], [false, true, false, false, true])
        try window.leave()
        try window.open("notifications", "Notifications")
        try window.settle("saved preferences") { value("enabled") == false && value("previews") == false }
    }
}
