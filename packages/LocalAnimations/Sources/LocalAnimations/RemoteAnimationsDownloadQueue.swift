import Foundation

struct RemoteAnimationsDownloadQueue {
    private(set) var pending: [String] = []
    private var failures: [String: (count: Int, at: Double)] = [:]

    private static func backoff(_ count: Int) -> Double {
        return min(600.0, 15.0 * pow(2.0, Double(max(0, count - 1))))
    }

    mutating func request(_ names: [String], urgent: Bool) {
        if urgent {
            self.pending.removeAll(where: { names.contains($0) })
            self.pending.insert(contentsOf: names, at: 0)
        } else {
            for name in names where !self.pending.contains(name) {
                self.pending.append(name)
            }
        }
    }

    mutating func takeAll(where isReady: (String) -> Bool) -> [String] {
        let ready = self.pending.filter(isReady)
        self.pending.removeAll(where: { ready.contains($0) })
        return ready
    }

    func next(at now: Double) -> String? {
        return self.pending.first(where: { name in
            guard let failure = self.failures[name] else {
                return true
            }
            return now - failure.at >= Self.backoff(failure.count)
        })
    }

    func retryDelay(at now: Double) -> Double? {
        return self.pending.compactMap { name -> Double? in
            guard let failure = self.failures[name] else {
                return nil
            }
            return failure.at + Self.backoff(failure.count) - now
        }.min().map { max(1.0, $0) }
    }

    mutating func start(_ name: String) {
        self.pending.removeAll(where: { $0 == name })
    }

    mutating func succeed(_ name: String) {
        self.failures.removeValue(forKey: name)
    }

    mutating func fail(_ names: [String], at now: Double) {
        for name in names {
            let count = (self.failures[name]?.count ?? 0) + 1
            self.failures[name] = (count, now)
            if !self.pending.contains(name) {
                self.pending.append(name)
            }
        }
    }

    mutating func forgetFailures() {
        self.failures.removeAll()
    }
}
