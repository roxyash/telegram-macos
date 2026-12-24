import XCTest
@testable import RemoteAnimationFiles

final class RemoteAnimationManifestTests: XCTestCase {
    private func manifest(channelId: Int64 = 1, username: String = "channel", _ changes: [String: Any?] = [:]) throws -> RemoteAnimationManifest {
        var entry: [String: Any?] = ["name": "duck", "sha256": String(repeating: "a1", count: 32), "size": 10, "remote": true, "messageId": 7]
        entry.merge(changes) { $1 }
        let object: [String: Any] = ["version": 1, "channelId": channelId, "username": username, "entries": [entry.compactMapValues { $0 }]]
        return try JSONDecoder().decode(RemoteAnimationManifest.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func isEnabled(_ changes: [String: Any?]) throws -> Bool {
        return RemoteAnimations(manifest: try self.manifest(changes)).isEnabled
    }

    func testTheBundledManifestIsReadAndWrittenBackUnchanged() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "remote_animations", withExtension: "json"))
        let manifest = try XCTUnwrap(RemoteAnimationManifest.bundled)
        XCTAssertEqual(manifest.formatted, try Data(contentsOf: url))
        XCTAssertNotNil(manifest.channelPeerId)
        XCTAssertEqual(Set(manifest.entries.map { $0.fileName }).count, manifest.entries.count)
        XCTAssertTrue(RemoteAnimations(manifest: manifest).isEnabled)
    }

    func testTheExtensionIsWrittenOnlyWhenItIsNotTgs() throws {
        let animation = try self.manifest()
        XCTAssertEqual(animation.entries[0].fileName, "duck.tgs")
        XCTAssertFalse(String(decoding: animation.formatted, as: UTF8.self).contains("\"ext\""))
        let picture = try self.manifest(["ext": "png"])
        XCTAssertEqual(picture.entries[0].fileName, "duck.png")
        XCTAssertEqual(try JSONDecoder().decode(RemoteAnimationManifest.self, from: picture.formatted), picture)
    }

    func testQuotesAndOtherLettersSurviveTheManifest() throws {
        let manifest = try self.manifest(["name": "a \"b\" \\ ж\n"])
        XCTAssertEqual(try JSONDecoder().decode(RemoteAnimationManifest.self, from: manifest.formatted), manifest)
    }

    func testOnlyCheckedEntriesAreDownloaded() throws {
        XCTAssertTrue(try self.isEnabled([:]))
        XCTAssertTrue(try self.isEnabled(["size": RemoteAnimations.maximumSize]))
        let refused: [[String: Any?]] = [
            ["remote": false], ["messageId": 0], ["size": 0], ["size": RemoteAnimations.maximumSize + 1],
            ["sha256": String(repeating: "a", count: 63)], ["sha256": String(repeating: "A", count: 64)],
            ["ext": ""], ["ext": "../x"], ["ext": "toolongext"],
        ]
        for changes in refused {
            XCTAssertFalse(try self.isEnabled(changes), "\(changes)")
        }
    }

    func testNothingIsDownloadedWithoutAChannel() throws {
        XCTAssertFalse(RemoteAnimations(manifest: nil).isEnabled)
        XCTAssertFalse(RemoteAnimations(manifest: try self.manifest(channelId: 0)).isEnabled)
        XCTAssertFalse(RemoteAnimations(manifest: try self.manifest(username: "")).isEnabled)
    }

    func testTheVersionOfAnEmojiOrderingComesFromItsFileName() {
        XCTAssertEqual(RemoteAnimations.emojiOrderingVersion(fileName: "emoji-ordering-12.json"), 12)
        for name in [nil, "emoji-ordering-.json", "emoji-ordering-1234567.json", "emoji-ordering-1a.json", "emoji-ordering-٣.json", "ordering-1.json", "emoji-ordering-1.txt"] {
            XCTAssertNil(RemoteAnimations.emojiOrderingVersion(fileName: name), name ?? "no name")
        }
    }

    func testTheCaptionCarriesTheSignatureOfAnEmojiOrdering() {
        let signature = Data((0 ..< 64).map { UInt8($0) })
        let caption = RemoteAnimations.emojiOrderingCaption(version: 3, signature: signature)
        XCTAssertTrue(caption.hasPrefix(RemoteAnimations.emojiOrderingTag))
        XCTAssertEqual(RemoteAnimations.emojiOrderingSignature(caption: caption), signature)
        XCTAssertNil(RemoteAnimations.emojiOrderingSignature(caption: RemoteAnimations.emojiOrderingCaption(version: 3, signature: signature.dropLast())))
        XCTAssertNil(RemoteAnimations.emojiOrderingSignature(caption: ""))
    }
}
