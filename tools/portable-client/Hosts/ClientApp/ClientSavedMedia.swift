import Foundation
import LoomCore
import Postbox
import SwiftSignalKit
import TelegramCore

struct ClientSavedMedia {
    enum Kind: String {
        case gif, sticker, ringtone
    }

    static let actions: Set<String> = ["saveGif", "removeGif", "faveSticker", "ringtone"]

    let kind: Kind
    let file: TelegramMediaFile
    let isSaved: Bool
    let state: Value

    var facts: [String: Value] { ["media": ["kind": "file", kind.rawValue: state]] }

    var feedback: [String: Value] {
        kind == .ringtone ? ["kind": "ringtoneFeedback", "removed": .bool(isSaved)]
            : ["kind": "mediaFavoriteFeedback", "media": .string(kind.rawValue), "removed": .bool(isSaved), "premiumBlocked": true]
    }
}

extension ClientMain {
    func history(_ history: ClientHistory, menu message: Message, asGroup: Bool) {
        guard let saved = savedMedia(in: message) else {
            facts.set(nil)
            return menu(history, message, asGroup: asGroup)
        }
        facts.set((saved |> deliverOnMainQueue).start(next: { [weak self, weak history] saved in
            guard let self, let history, self.history === history else { return }
            self.menu(history, message, asGroup: asGroup, saved: saved)
        }))
    }

    private func savedMedia(in message: Message) -> Signal<ClientSavedMedia?, NoError>? {
        guard let item = media.item(message), !item.isGuarded, let file = message.media.lazy.compactMap({ $0 as? TelegramMediaFile }).first, file.resource is CloudDocumentMediaResource else { return nil }
        if file.isVideo && file.isAnimated {
            return engine.stickers.isGifSaved(id: file.fileId) |> map { ClientSavedMedia(kind: .gif, file: file, isSaved: $0, state: $0 ? "saved" : "unsaved") }
        }
        if file.isSticker {
            let set = Value.bool(file.stickerReference != nil)
            return engine.stickers.isStickerSaved(id: file.fileId) |> map { ClientSavedMedia(kind: .sticker, file: file, isSaved: $0, state: ["set": set, "saved": .bool($0)]) }
        }
        guard file.isMusic || file.isVoice, case .local = media.downloads.state(file.resource) else { return nil }
        let sounds = engine.peers.notificationSoundList() |> take(1), configuration = engine.data.get(TelegramEngine.EngineData.Item.Configuration.App())
        return combineLatest(sounds, configuration) |> deliverOnMainQueue |> map { [menus] sounds, configuration in
            guard let sounds = sounds?.sounds else { return nil }
            let settings = NotificationSoundSettings.extract(from: configuration), isSaved = sounds.contains { $0.file.fileId.id == file.fileId.id }
            let action = menus.presentation(["kind": "ringtone", "saved": .bool(isSaved), "size": .int(Int(file.size ?? 0)), "maxSize": .int(settings.maxSize), "duration": .int(Int(item.duration)), "maxDuration": .int(settings.maxDuration),
                                             "count": .int(sounds.count), "maxCount": .int(settings.maxSavedCount)])
            return ClientSavedMedia(kind: .ringtone, file: file, isSaved: isSaved, state: action)
        }
    }

    func toggle(_ saved: ClientSavedMedia, in message: Message) {
        let postbox = account.postbox, file = saved.file, reference = FileMediaReference.message(message: MessageReference(message), media: file)
        let change: Signal<Void, ClientFailure>
        switch (saved.kind, saved.isSaved) {
        case (.gif, true): change = removeSavedGif(postbox: postbox, mediaId: file.fileId) |> castError(ClientFailure.self)
        case (.gif, false): change = addSavedGif(postbox: postbox, fileReference: reference, limit: Int(limits.maxSavedGifCount)) |> castError(ClientFailure.self)
        case (.sticker, true): change = removeSavedSticker(postbox: postbox, mediaId: file.fileId) |> castError(ClientFailure.self)
        case (.sticker, false): change = addSavedSticker(postbox: postbox, network: account.network, file: file, limit: Int(limits.maxFavedStickerCount)) |> mapError { _ in .text("UnknownError") }
        case (.ringtone, let isSaved) where app.sample: change = ClientSample.keep(postbox, tone: file, removing: isSaved) |> castError(ClientFailure.self)
        case (.ringtone, let isSaved):
            let sounds = engine.peers
            change = (isSaved ? sounds.removeNotificationSound(file: reference) : sounds.saveNotificationSound(file: reference)) |> map { _ in } |> mapError { _ in .text("UnknownError") }
        }
        let _ = (change |> deliverOnMainQueue).start(error: { [weak self] _ in self?.failed() }, completed: { [weak self] in
            guard let self else { return }
            let feedback = self.menus.presentation(saved.feedback)
            if let text = feedback.asString ?? feedback.fields?["text"]?.asString { self.app.toast(text) }
        })
    }
}
