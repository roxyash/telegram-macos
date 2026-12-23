import Postbox
import TelegramCore

public extension Message {
    var consumableMention: ConsumablePersonalMentionMessageAttribute? {
        for attr in attributes {
            if let attr = attr as? ConsumablePersonalMentionMessageAttribute {
                return attr
            }
        }
        return nil
    }

    var isImported: Bool {
        if let forwardInfo = self.forwardInfo, forwardInfo.flags.contains(.isImported) {
            return true
        }
        return false
    }

    var wasScheduled: Bool {
        for attr in attributes {
            if attr is OutgoingScheduleInfoMessageAttribute {
                return true
            }
        }
        return self.flags.contains(.WasScheduled)
    }
}
