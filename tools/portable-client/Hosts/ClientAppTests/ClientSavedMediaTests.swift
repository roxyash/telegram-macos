@testable import ClientApp
import LoomCore
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest

final class ClientSavedMediaTests: XCTestCase {
    private func open(_ peer: PeerId) throws -> SampleApp {
        let sample = try SampleApp(self)
        try sample.tap("settings-close")
        try show(peer, sample)
        return sample
    }

    private func show(_ peer: PeerId, _ sample: SampleApp) throws {
        let keys = messages(peer, sample).map { Int($0.stableId) }
        XCTAssertEqual(sample.app.screens["chats"]?.send("open", [.string("chat-\(peer.toInt64())")]), true)
        try sample.settle("messages") { sample.app.screens["history"]?.value("rows").asList?.contains { $0.fields?["k"]?.asInt.map(keys.contains) == true } == true }
    }

    private func messages(_ peer: PeerId, _ sample: SampleApp) -> [Message] {
        first(sample.account.postbox.transaction { transaction in
            var found: [Message] = []
            transaction.withAllMessages(peerId: peer, namespace: Namespaces.Message.Cloud) { found.append($0); return true }
            return found
        }) ?? []
    }

    private func press(_ message: Message, _ sample: SampleApp) {
        XCTAssertEqual(sample.app.screens["history"]?.emitted?("drawnRow", [.int(Int(message.stableId)), "menu"]), true)
    }

    private func menu(_ message: Message, _ sample: SampleApp) throws -> [String] {
        press(message, sample)
        try sample.settle("menu") { sample.app.window?.value("menu").asList != nil }
        let titles = sample.app.window?.value("menu").asList?.compactMap { $0.fields?["title"]?.asString } ?? []
        _ = sample.app.window?.emitted?("menuClosed", [])
        return titles
    }

    private func choose(_ key: String, _ message: Message, toast: String, _ sample: SampleApp) throws {
        press(message, sample)
        try sample.pick(sample.app.strings.localized(key))
        try sample.settle(toast) { sample.app.window?.value("toast").asString == sample.app.strings.localized(toast) }
    }

    private func saved(_ list: Int32, _ sample: SampleApp) -> [Int64] {
        first(sample.account.postbox.transaction { $0.getOrderedListItemIds(collectionId: list).map { RecentMediaItemId($0).mediaId.id } }) ?? []
    }

    private func sounds(_ sample: SampleApp) -> [Int64] {
        (first(TelegramEngine(account: sample.account).peers.notificationSoundList()) ?? nil)?.sounds.map(\.file.fileId.id) ?? []
    }

    private func configure(_ data: JSON, _ sample: SampleApp) {
        var configuration = AppConfiguration.defaultValue
        configuration.data = data
        _ = first(sample.account.postbox.transaction { [configuration] in $0.updatePreferencesEntry(key: PreferencesKeys.appConfiguration) { _ in PreferencesEntry(configuration) } })
    }

    private func file(_ message: Message) -> TelegramMediaFile? { message.media.lazy.compactMap { $0 as? TelegramMediaFile }.first }

    func testGifIsAddedAndRemoved() throws {
        let peer = ClientSample.people[1].peer.id, sample = try open(peer), strings = sample.app.strings
        let gif = try XCTUnwrap(messages(peer, sample).first { file($0)?.isAnimated == true && file($0)?.isVideo == true }), id = try XCTUnwrap(file(gif)).fileId.id
        XCTAssertFalse(try menu(gif, sample).contains(strings.localized("Message.Context.RemoveGif")))
        try choose("Message.Context.SaveGif", gif, toast: "Chat.Context.Gif.Added", sample)
        XCTAssertEqual(saved(Namespaces.OrderedItemList.CloudRecentGifs, sample), [id])
        XCTAssertFalse(try menu(gif, sample).contains(strings.localized("Message.Context.SaveGif")))
        try choose("Message.Context.RemoveGif", gif, toast: "Chat.Context.Gif.Removed", sample)
        XCTAssertEqual(saved(Namespaces.OrderedItemList.CloudRecentGifs, sample), [])
        let picture = try XCTUnwrap(messages(peer, sample).first { file($0)?.mimeType == "image/gif" })
        XCTAssertFalse(try menu(picture, sample).contains(strings.localized("Message.Context.SaveGif")))
    }

    func testStickerIsAddedToFavoritesAndRemoved() throws {
        let peer = ClientSample.people[0].peer.id, sample = try open(peer), strings = sample.app.strings
        let sticker = try XCTUnwrap(messages(peer, sample).first { file($0)?.isSticker == true }), id = try XCTUnwrap(file(sticker)).fileId.id
        XCTAssertFalse(try menu(sticker, sample).contains(strings.localized("Chat.Context.RemoveFavoriteSticker")))
        try choose("Chat.Context.AddFavoriteSticker", sticker, toast: "Chat.Context.Sticker.AddedToFavorites", sample)
        XCTAssertEqual(saved(Namespaces.OrderedItemList.CloudSavedStickers, sample), [id])
        XCTAssertFalse(try menu(sticker, sample).contains(strings.localized("Chat.Context.AddFavoriteSticker")))
        try choose("Chat.Context.RemoveFavoriteSticker", sticker, toast: "Chat.Context.Sticker.RemovedFromFavorites", sample)
        XCTAssertEqual(saved(Namespaces.OrderedItemList.CloudSavedStickers, sample), [])
    }

    func testFavoritesKeepTheLimitOfTheAccount() throws {
        let peer = ClientSample.people[0].peer.id, sample = try open(peer)
        configure(["stickers_faved_limit_default": 2.0], sample)
        try sample.settle("limit") { sample.app.main?.limits.maxFavedStickerCount == 2 }
        let stickers = messages(peer, sample).filter { file($0)?.isSticker == true }, ids = stickers.compactMap { file($0)?.fileId.id }
        XCTAssertEqual(ids.count, 3)
        for (count, sticker) in stickers.enumerated() {
            press(sticker, sample)
            try sample.pick(sample.app.strings.localized("Chat.Context.AddFavoriteSticker"))
            try sample.settle("sticker \(count)") { saved(Namespaces.OrderedItemList.CloudSavedStickers, sample).first == ids[count] }
        }
        XCTAssertEqual(saved(Namespaces.OrderedItemList.CloudSavedStickers, sample), [ids[2], ids[1]])
    }

    func testVoiceMessageAndMusicBecomeNotificationSounds() throws {
        let peer = ClientSample.people[2].peer.id, sample = try open(peer), title = sample.app.strings.localized("Chat.Context.SaveRingtone.Add")
        let voice = try XCTUnwrap(messages(peer, sample).first { file($0)?.isVoice == true }), music = try XCTUnwrap(messages(peer, sample).first { file($0)?.isMusic == true })
        for sound in [voice, music] {
            let id = try XCTUnwrap(file(sound)).fileId.id
            try choose("Chat.Context.SaveRingtone.Add", sound, toast: "Chat.Context.SaveRingtone.AddSuccess", sample)
            XCTAssertEqual(sounds(sample), [id])
            XCTAssertFalse(try menu(sound, sample).contains(title))
            try choose("Chat.Context.SaveRingtone.Remove", sound, toast: "Chat.Context.SaveRingtone.RemoveSuccess", sample)
            XCTAssertEqual(sounds(sample), [])
        }
        configure(["ringtone_duration_max": 2.0], sample)
        XCTAssertFalse(try menu(voice, sample).contains(title))
        XCTAssertTrue(try menu(music, sample).contains(title))
    }

    func testProtectedAndUnsentMediaCannotBeSaved() throws {
        let sample = try SampleApp(self), peer = ClientSample.user(42, "Robin Fisher").peer, strings = sample.app.strings
        let sticker = try XCTUnwrap(messages(ClientSample.people[0].peer.id, sample).lazy.compactMap(file).first { $0.isSticker })
        let local = TelegramMediaFile(fileId: sticker.fileId, partialReference: nil, resource: LocalFileMediaResource(fileId: 1), previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil,
                                      mimeType: sticker.mimeType, size: nil, attributes: sticker.attributes, alternativeRepresentations: [])
        _ = first(sample.account.postbox.transaction { transaction in
            transaction.updatePeersInternal([peer]) { $1 }
            let stored = [(sticker, false), (sticker, true), (local, false)].enumerated().map { index, entry in
                StoreMessage(id: MessageId(peerId: peer.id, namespace: Namespaces.Message.Cloud, id: Int32(index + 1)), customStableId: nil, globallyUniqueId: nil, groupingKey: nil, threadId: nil, timestamp: 1_700_000_000 + Int32(index),
                             flags: entry.1 ? [.Incoming, .CopyProtected] : [.Incoming], tags: [], globalTags: [], localTags: [], forwardInfo: nil, authorId: peer.id, text: "", attributes: [], media: [entry.0])
            }
            ClientSample.keep(stored, in: peer.id, last: 3, transaction)
        })
        try sample.tap("settings-close")
        try show(peer.id, sample)
        let rows = try messages(peer.id, sample).sorted { $0.id < $1.id }.map { try menu($0, sample).contains(strings.localized("Chat.Context.AddFavoriteSticker")) }
        XCTAssertEqual(rows, [true, false, false])
    }

    func testTheNewestMenuWins() throws {
        let peer = ClientSample.people[0].peer.id, sample = try open(peer), all = messages(peer, sample)
        press(try XCTUnwrap(all.first { file($0)?.isSticker == true }), sample)
        press(try XCTUnwrap(all.first { !$0.text.isEmpty && $0.media.isEmpty }), sample)
        let shown = sample.app.window?.value("menu")
        XCTAssertNotNil(shown?.asList)
        sample.draw(10)
        XCTAssertEqual(sample.app.window?.value("menu"), shown)
    }
}
