import Foundation
import LoomCore
import PlatformServices
import Postbox
import TelegramCore

let appName = "Telegram"

enum L {
    struct Texts {
        fileprivate let strings: Environment?

        var lockedPreview: String { text("Notification.LockedPreview") }
        var reactionHidden: String { text("Notification.Reaction.Hidden") }
        var reminder: String { text("Notification.Reminder") }
        var reply: String { text("Notification.Reply") }
        var titleReply: String { text("Notification.Title.Reply") }
        var inputReply: String { text("Notification.Input.Reply") }
        var markAsRead: String { text("Notification.MarkAsRead") }

        private func text(_ key: String) -> String { strings?.localized(key) ?? key }
    }

    private(set) static var notification = Texts(strings: nil)

    static func use(_ strings: Environment) { notification = Texts(strings: strings) }
}

struct ClientNotice {
    struct Line {
        var id: MessageId
        var album: Int64?
        var author = ""
        let text: String
        var hasCaption = false
        var isHidden = false
    }

    static let limit = 5
    private static let single = 1000, several = 200

    let id: String
    var source: MessageId?
    var title = ""
    var topic = ""
    var account = ""
    var isLocked = false
    var isSilent = false
    var isScheduled = false
    var canReply = false
    var photo: PlatformImage?
    var photoKey = ""
    private(set) var lines: [Line] = []
    private(set) var earlier = 0

    init(id: String) { self.id = id }

    var count: Int { earlier + lines.count }

    mutating func add(_ line: Line) {
        if let album = line.album, var last = lines.last, last.album == album {
            if line.hasCaption || !last.hasCaption { last = line } else { last.id = line.id }
            lines[lines.count - 1] = last
            return
        }
        lines.append(line)
        if lines.count > Self.limit {
            lines.removeFirst()
            earlier += 1
        }
    }

    mutating func skip(_ count: Int) { earlier += count }

    mutating func inherit(_ previous: ClientNotice) {
        let added = lines, skipped = earlier
        (lines, earlier) = (previous.lines, previous.earlier + skipped)
        added.forEach { add($0) }
    }

    mutating func keep(_ valid: Set<MessageId>) {
        let left = lines.filter { valid.contains($0.id) }
        if left.count < lines.count { earlier = 0 }
        lines = left
    }

    func request(account record: AccountRecordId, now: Int32 = Int32(Date().timeIntervalSince1970)) -> PlatformNotificationRequest? {
        guard let message = lines.last?.id else { return nil }
        var heading = title
        if !isLocked {
            if isScheduled, title != L.notification.reminder { heading = "📆 " + heading }
            if count > 1 { heading += " (\(count))" }
            if isSilent { heading += " 🔕" }
            if !account.isEmpty { heading += " → " + account }
        }
        var info: [String: Any] = ["accountId": record.int64, "timestamp": now]
        setNotificationMessageId(message, for: "reply", in: &info)
        if let source { setNotificationMessageId(source, for: "source", in: &info) }
        let (body, subtitle) = content
        return PlatformNotificationRequest(identifier: id, title: heading, subtitle: subtitle, body: body, categoryIdentifier: canReply ? ClientNotifications.reply : nil, userInfo: info, image: photo,
                                           hasActionButton: !isScheduled, dismissButtonTitle: isScheduled || isLocked ? nil : L.notification.markAsRead)
    }

    private var content: (body: String, subtitle: String?) {
        guard let last = lines.last, !last.isHidden else { return (L.notification.lockedPreview, nil) }
        if count == 1 {
            let subtitle = [last.author, topic].filter { !$0.isEmpty }.joined(separator: " → ")
            return (Self.cut(last.text, Self.single), subtitle.isEmpty ? nil : subtitle)
        }
        let body = lines.map { line in
            let text = Self.cut(line.text.replacingOccurrences(of: "\n", with: " "), Self.several)
            return line.author.isEmpty ? text : line.author + ": " + text
        }
        return (body.joined(separator: "\n"), topic.isEmpty ? nil : topic)
    }

    private static func cut(_ text: String, _ limit: Int) -> String { text.count > limit ? text.prefix(limit) + "…" : text }

    static func veiled(_ text: String, in chat: PeerId) -> String {
        let shown = chat.isTelegramNotifications || chat.isVerificationCodes ? loginCodeRanges(in: text).reduce(text) { $0.spoiler($1) } : text
        return String(String.UnicodeScalarView(shown.unicodeScalars.map { (0x2801 ... 0x28FF).contains($0.value) ? "⠿" : $0 }))
    }
}
