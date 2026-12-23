import CoreMedia
import MediaDecodeXPC
import PlatformMac
import PlatformServices
import XCTest
@testable import MediaPlayerAudio
@testable import MediaPlayerCore

private final class OfflineAudio: PlatformAudio {
    private let base = MacAudio(offline: true)
    var output: MacPCMOutput?

    func makeOutput(_ format: PlatformPCMFormat, speed: Double, gain: Float, source: PlatformPCMSource) -> PlatformPCMOutput? {
        let output = base.makeOutput(format, speed: speed, gain: gain, source: source)
        self.output = output as? MacPCMOutput
        return output
    }

    func makeOutputClock() -> PlatformMediaClock { base.makeOutputClock() }
    func makeHostClock() -> PlatformMediaClock { base.makeHostClock() }
    func observeDefaultOutput(_ changed: @escaping () -> Void) -> PlatformObservation? { nil }
}

final class ComparisonSubject {
    private let audio = OfflineAudio()
    private let renderer: MediaPlayerAudioRenderer
    private let queue = DispatchQueue(label: "compare")

    init(rate: Double) {
        renderer = MediaPlayerAudioRenderer(playAndRecord: false, forceAudioToSpeaker: false, baseRate: rate, volume: 1, audio: audio, updatedRate: {}, audioPaused: {})
        renderer.start()
        renderer.setRate(0)
    }

    var clockSeconds: Double { renderer.clock.seconds }
    var clockRate: Double { renderer.clock.rate }

    func settle() {
        queue.sync {}
        let done = DispatchSemaphore(value: 0)
        renderer.isOutputRunning { _ in done.signal() }
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
    }

    func request(_ next: @escaping () -> MediaDecodeAudioFrame?) {
        renderer.beginRequestingFrames(queue: queue) {
            guard let value = next(), let chunk = isolatedMediaAudioChunk(value) else { return .noFrames }
            return .frame(chunk)
        }
    }

    func endRequesting() {
        renderer.endRequestingFrames()
        settle()
    }

    func flush(at seconds: Double) {
        renderer.flushBuffers(at: seconds) {}
        settle()
    }

    func play(_ rate: Double) {
        renderer.setRate(rate)
        settle()
    }

    func stop() {
        renderer.endRequestingFrames()
        renderer.stop()
        settle()
    }

    func render(_ frames: Int) -> [Float] {
        settle()
        return audio.output?.render(frames: frames) ?? []
    }
}
