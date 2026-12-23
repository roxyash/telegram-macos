import ClientPlatform
import Foundation
import LoomCore
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCore

struct ClientNotificationRules {
    var settings = InAppNotificationSettings.defaultSettings
    var isLocked = false
    var primary: AccountRecordId?
    var accounts = 0

    var hidesContent: Bool { isLocked || !settings.enabled || !settings.displayPreviews }

    func prepares(_ account: AccountRecordId) -> Bool {
        shouldPrepareNotifications(primary: account == primary, notifyAllAccounts: settings.notifyAllAccounts, enabled: settings.enabled, muteUntil: settings.muteUntil)
    }

    func presents(_ message: Message, account: AccountRecordId, isActive: Bool, open: PeerAndThreadId?) -> Bool {
        guard account == primary else { return true }
        if isActive, !message.wasScheduled, let open, open.peerId == message.id.peerId, open.threadId == nil || open.threadId == message.threadId { return false }
        return shouldPresentNotification(isKeyWindow: isActive, onlyOutOfFocus: settings.showNotificationsOutOfFocus, wasScheduled: message.wasScheduled)
    }
}

final class ClientNotifications: PlatformNotificationsDelegate {
    static let reply = "reply"

    let service: PlatformNotifications
    let strings: Environment
    let events: ClientEvents
    private unowned let app: ClientApp
    private let activate: () -> Void
    private var feeds: [AccountRecordId: ClientNotificationFeed] = [:]
    private var wanted: (account: AccountRecordId, message: MessageId)?
    private(set) var current: ClientNotificationRules?
    var rehearsal: ClientTimer?
    private let disposables = DisposableSet()

    init(_ app: ClientApp, service: PlatformNotifications = Platform.current.notifications, passcode: Signal<Bool, NoError>? = nil, activate: @escaping () -> Void) {
        (self.app, self.service, self.activate, strings, events) = (app, service, activate, app.strings, app.events)
        L.use(app.strings)
        let manager = app.session.manager, isLocked = passcode ?? (manager.accessChallengeData() |> map { $0.data.isLockable })
        let rules = combineLatest(queue: .mainQueue(), appNotificationSettings(accountManager: manager), isLocked, app.session.activeAccounts) |> map { settings, isLocked, active in
            ClientNotificationRules(settings: settings, isLocked: isLocked, primary: active.primary?.id, accounts: active.accounts.count)
        }
        service.delegate = self
        service.setCategories([PlatformNotificationCategory(identifier: Self.reply, reply: PlatformNotificationReplyAction(
            identifier: Self.reply, title: L.notification.reply, buttonTitle: L.notification.titleReply, placeholder: L.notification.inputReply))])
        disposables.add((app.session.activeAccounts |> deliverOnMainQueue).start(next: { [weak self] in self?.follow($0.accounts) }))
        disposables.add(rules.start(next: { [weak self] in self?.apply($0) }))
        disposables.add((app.session.state.get() |> deliverOnMainQueue).start(next: { [weak self] in
            if case .ready = $0 { DispatchQueue.main.async { self?.open() } }
        }))
    }

    deinit { disposables.dispose() }

    var isActive: Bool { app.presence.isActive }
    var opened: PeerAndThreadId? { app.main?.history?.place }

    func feed(_ id: AccountRecordId) -> ClientNotificationFeed? { feeds[id] }

    func clear() { feeds.values.forEach { $0.clear() } }

    func leave() {
        clear()
        var isDone = false
        service.delivered { _ in isDone = true }
        let end = Date().addingTimeInterval(0.5)
        while !isDone, Date() < end {
            client_main_queue_drain()
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    private func follow(_ accounts: [(AccountRecordId, Account)]) {
        for (id, feed) in feeds where !accounts.contains(where: { $0.0 == id && $0.1 === feed.account }) {
            feed.clear()
            feeds[id] = nil
        }
        for (id, account) in accounts where feeds[id] == nil { feeds[id] = ClientNotificationFeed(account, owner: self) }
    }

    private func apply(_ rules: ClientNotificationRules) {
        let hid = current?.hidesContent ?? true
        current = rules
        if rules.hidesContent, !hid { clear() }
        feeds.values.forEach { $0.advance() }
    }

    private func open() {
        guard let wanted, let main = app.main, main.account.id == wanted.account else { return }
        self.wanted = nil
        main.reveal(wanted.message)
    }

    func platformNotificationDelivered(_ notification: PlatformDeliveredNotification) {}

    func platformNotification(_ notification: PlatformDeliveredNotification, didReceive response: PlatformNotificationResponse) {
        guard let id = (notification.userInfo["accountId"] as? Int64).map(AccountRecordId.init(rawValue:)), let feed = feeds[id],
              let message = getNotificationMessageId(userInfo: notification.userInfo, for: "reply") else { return }
        let target = getNotificationMessageId(userInfo: notification.userInfo, for: "source") ?? message
        switch response {
        case .opened:
            wanted = (id, target)
            if app.main?.account.id == id { open() } else { app.session.switchToAccount(id) }
            activate()
        case let .replied(text): feed.reply(text, to: target)
        case .dismissedWithButton: feed.read(notification.userInfo)
        }
    }
}
