import Foundation
import LoomTelegramAPI
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCore

final class ClientDeviceNotifications {
    let settings: Signal<InAppNotificationSettings, NoError>
    private let manager: AccountManager<TelegramAccountManagerTypes>

    init(_ manager: AccountManager<TelegramAccountManagerTypes>) {
        self.manager = manager
        settings = appNotificationSettings(accountManager: manager)
    }

    var tone: Signal<PeerMessageSound, NoError> { settings |> map(\.tone) |> distinctUntilChanged }

    var authorization: Signal<String, NoError> {
        Signal { subscriber in
            Platform.current.notifications.authorizationStatus { status in
                subscriber.putNext("\(status)")
                subscriber.putCompletion()
            }
            return EmptyDisposable
        }
    }

    func perform(_ action: LoomActionRequest.Fields) -> Bool {
        switch action {
        case let .toggleNotification(key):
            guard let change = Self.toggles[key] else { return false }
            update(change)
        case let .setNotificationTone(target, id):
            guard target["kind"]?.asString == "app", let sound = ClientTone.sound(id) else { return false }
            update { $0.withUpdatedTone(sound) }
        default: return false
        }
        return true
    }

    private func update(_ change: @escaping (InAppNotificationSettings) -> InAppNotificationSettings) {
        let _ = updateInAppNotificationSettingsInteractively(accountManager: manager, change).start()
    }

    private static let toggles: [String: (InAppNotificationSettings) -> InAppNotificationSettings] = [
        "allAccounts": { $0.withUpdatedNotifyAllAccounts(!$0.notifyAllAccounts) },
        "enabled": { $0.withUpdatedEnables(!$0.enabled) },
        "previews": { $0.withUpdatedDisplayPreviews(!$0.displayPreviews) },
        "attention": { $0.withUpdatedRequestUserAttention(!$0.requestUserAttention) },
        "inFocus": { $0.withUpdatedSnoof(!$0.showNotificationsOutOfFocus) },
    ]
}
