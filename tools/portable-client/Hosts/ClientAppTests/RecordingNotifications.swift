@testable import ClientApp
import ClientPlatform
import Foundation
import LoomCore
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest

final class RecordingNotifications: PlatformNotifications {
    var isSupported = true
    weak var delegate: PlatformNotificationsDelegate?
    var holds = false
    private(set) var categories: [PlatformNotificationCategory] = []
    private(set) var posts: [PlatformNotificationRequest] = []
    private(set) var shown: [PlatformNotificationRequest] = []
    private var held: [(PlatformNotificationRequest, ((Error?) -> Void)?)] = []

    func setCategories(_ categories: [PlatformNotificationCategory]) { self.categories = categories }
    func requestAuthorization(_ completion: @escaping (Bool) -> Void) { completion(true) }
    func authorizationStatus(_ completion: @escaping (PlatformNotificationAuthorization) -> Void) { completion(.authorized) }
    func soundsEnabled(_ completion: @escaping (Bool) -> Void) { completion(true) }

    func post(_ request: PlatformNotificationRequest, completion: ((Error?) -> Void)?) {
        posts.append(request)
        if holds { return held.append((request, completion)) }
        show(request)
        completion?(nil)
    }

    func release() {
        holds = false
        let requests = held
        held = []
        for (request, completion) in requests {
            show(request)
            completion?(nil)
        }
    }

    private func show(_ request: PlatformNotificationRequest) {
        shown.removeAll { $0.identifier == request.identifier }
        shown.append(request)
    }

    private static func delivered(_ request: PlatformNotificationRequest) -> PlatformDeliveredNotification { PlatformDeliveredNotification(identifier: request.identifier, userInfo: request.userInfo) }

    func delivered(_ completion: @escaping ([PlatformDeliveredNotification]) -> Void) { completion(shown.map(Self.delivered)) }
    func pending(_ completion: @escaping ([PlatformDeliveredNotification]) -> Void) { completion(held.map { Self.delivered($0.0) }) }
    func removeDelivered(identifiers: [String]) { shown.removeAll { identifiers.contains($0.identifier) } }
    func removePending(identifiers: [String]) { held.removeAll { identifiers.contains($0.0.identifier) } }

    func dismiss() { shown = [] }

    func respond(_ response: PlatformNotificationResponse) {
        guard let request = shown.popLast() else { return XCTFail("nothing is shown") }
        delegate?.platformNotification(Self.delivered(request), didReceive: response)
    }
}

final class SampleNotifications {
    typealias Arrival = ClientSampleArrivals.Arrival

    final class Activations { var count = 0 }

    let sample: SampleApp
    let service = RecordingNotifications()
    let notifications: ClientNotifications
    let activations = Activations()
    private let passcode = ValuePromise(false)
    private let test: XCTestCase

    init(_ test: XCTestCase, opensSettings: Bool = false) throws {
        self.test = test
        sample = try SampleApp(test, opensSettings: opensSettings, presence: ClientPresence(ask: { $0(0) }))
        notifications = ClientNotifications(sample.app, service: service, passcode: passcode.get()) { [activations] in activations.count += 1 }
        try settle("rules") { notifications.current?.accounts == 1 && notifications.feed(sample.account.id) != nil }
    }

    func activate(_ isActive: Bool = true) { sample.app.presence.activate(isActive) }

    var account: Account { sample.account }
    var shown: [PlatformNotificationRequest] { service.shown }
    var texts: [String] { service.posts.flatMap { [$0.title, $0.subtitle ?? "", $0.body] } }

    func settle(_ what: String, _ done: () -> Bool) throws {
        let end = Date().addingTimeInterval(20)
        while !done() {
            guard Date() < end else { throw Failure("no \(what)") }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            client_main_queue_drain()
        }
    }

    @discardableResult
    func change<T>(_ body: @escaping (Transaction) -> T) throws -> T { try XCTUnwrap(test.first(account.postbox.transaction(body))) }

    @discardableResult
    func arrive(_ arrivals: Arrival..., on other: Account? = nil) throws -> [MessageId] {
        let account = other ?? account
        let (ids, batches) = try XCTUnwrap(test.first(account.postbox.transaction { transaction -> ([MessageId], [ClientNotificationFeed.Batch]) in
            let ids = arrivals.map { ClientSampleArrivals.store($0, transaction) }
            return (ids, ClientSampleArrivals.batch(ids, transaction))
        }))
        let feed = try XCTUnwrap(notifications.feed(account.id))
        feed.receive(batches)
        try settle("quiet feed") { feed.isQuiet }
        return ids
    }

    func set(_ change: @escaping (InAppNotificationSettings) -> InAppNotificationSettings) throws {
        let manager = sample.app.session.manager
        let expected = change(notifications.current?.settings ?? .defaultSettings)
        _ = test.first(updateInAppNotificationSettingsInteractively(accountManager: manager, change))
        try settle("device settings") { notifications.current?.settings == expected }
    }

    func set(_ change: @escaping (inout GlobalNotificationSettingsSet) -> Void) {
        _ = test.first(updateGlobalNotificationSettingsInteractively(postbox: account.postbox) {
            var settings = $0
            change(&settings)
            return settings
        })
    }

    func lock(_ isLocked: Bool = true) throws {
        passcode.set(isLocked)
        try settle("passcode") { notifications.current?.isLocked == isLocked }
    }
}
