import CoreMedia
import MediaDecodeXPC
import XCTest

final class PlaybackComparisonTests: XCTestCase {
    private final class Feed {
        private let lock = NSLock()
        private let data: Data
        private var frame: Int
        private var count = 0

        init(_ data: Data, from frame: Int) {
            self.data = data
            self.frame = frame
        }

        var taken: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }

        func next() -> MediaDecodeAudioFrame? {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            let total = data.count / 4
            guard frame < total else { return nil }
            let samples = min(1024, total - frame)
            let chunk = data.subdata(in: frame * 4 ..< (frame + samples) * 4)
            let pts = CMTime(value: Int64(frame), timescale: 44100)
            frame += samples
            return MediaDecodeAudioFrame(data: chunk, sampleCount: samples, sampleRate: 44100, channels: 2, pts: pts, duration: CMTime(value: Int64(samples), timescale: 44100))
        }
    }

    private func fill(_ subject: ComparisonSubject, _ feed: Feed) {
        var taken = -1
        var unchanged = 0
        while unchanged < 3 {
            subject.settle()
            unchanged = feed.taken == taken ? unchanged + 1 : 0
            taken = feed.taken
        }
    }

    func testRendersTheDecodedFiles() throws {
        let environment = ProcessInfo.processInfo.environment
        let input = try XCTUnwrap(environment["COMPARE_IN"])
        let output = try XCTUnwrap(environment["COMPARE_OUT"])
        for name in ["voice", "music"] {
            let data = try Data(contentsOf: URL(fileURLWithPath: "\(input)/\(name).pcm"))
            for rate in [1.0, 1.5, 2.0] {
                var samples: [Float] = []
                var clocks: [String] = []
                let subject = ComparisonSubject(rate: rate)
                defer { subject.stop() }
                var feed = Feed(data, from: 0)

                func render(_ slices: Int, _ label: String) throws {
                    for index in 0 ..< slices {
                        fill(subject, feed)
                        let slice = subject.render(512)
                        XCTAssertEqual(slice.count, 1024, "\(name) \(rate) \(label) \(index)")
                        samples += slice
                        if index == 0 {
                            clocks.append("\(label) anchor \(subject.clockSeconds) rate \(subject.clockRate)")
                        }
                    }
                }

                func seek(to seconds: Double, _ label: String) {
                    subject.endRequesting()
                    subject.flush(at: seconds)
                    clocks.append("\(label) flushed \(subject.clockSeconds)")
                    feed = Feed(data, from: Int(seconds * 44100))
                    subject.request(feed.next)
                    fill(subject, feed)
                }

                subject.request(feed.next)
                fill(subject, feed)
                subject.play(rate)
                try render(90, "start")
                seek(to: 4, "forward")
                try render(90, "forward")
                seek(to: 1, "back")
                try render(90, "back")
                subject.play(0)
                clocks.append("paused rate \(subject.clockRate)")
                subject.play(rate)
                try render(90, "resumed")
                seek(to: Double(data.count / 4) / 44100 - 1.5, "tail")
                try render(220, "tail")
                clocks.append("drained \(subject.clockSeconds) rate \(subject.clockRate)")

                XCTAssertGreaterThan(samples.filter { abs($0) > 0.001 }.count, samples.count / 4, "\(name) \(rate) is mostly silent")
                try samples.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: URL(fileURLWithPath: "\(output)/\(name)-\(rate).f32"))
                try clocks.joined(separator: "\n").write(toFile: "\(output)/\(name)-\(rate).clock", atomically: true, encoding: .utf8)
            }
        }
    }
}
