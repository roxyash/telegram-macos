import AudioToolbox
import CoreMedia
import MediaDecodeXPC
import XCTest
@testable import MediaPlayerCore

final class ComparisonSubject {
    private let renderer: MediaPlayerAudioRenderer
    private let queue = DispatchQueue(label: "compare")
    private var sampleTime = 0.0

    init(rate: Double) {
        renderer = MediaPlayerAudioRenderer(playAndRecord: false, forceAudioToSpeaker: false, baseRate: rate, volume: 1, updatedRate: {}, audioPaused: {})
        renderer.start()
        renderer.setRate(0)
    }

    var clockSeconds: Double { CMTimebaseGetTime(renderer.audioTimebase).seconds }
    var clockRate: Double { CMTimebaseGetRate(renderer.audioTimebase) }

    func settle() {
        queue.sync {}
        let done = DispatchSemaphore(value: 0)
        renderer.isOutputRunning { _ in done.signal() }
        XCTAssertEqual(done.wait(timeout: .now() + 10), .success)
    }

    func request(_ next: @escaping () -> MediaDecodeAudioFrame?) {
        renderer.beginRequestingFrames(queue: queue) {
            guard let value = next(), let frame = isolatedMediaAudioTrackFrame(value, reset: false) else { return .noFrames }
            return .frame(frame)
        }
    }

    func endRequesting() {
        renderer.endRequestingFrames()
        settle()
    }

    func flush(at seconds: Double) {
        renderer.flushBuffers(at: CMTime(seconds: seconds, preferredTimescale: 1_000_000)) {}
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
        guard let unit = comparisonOutputUnit else { return [] }
        let buffers = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(buffers.unsafeMutablePointer) }
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        var flags = AudioUnitRenderActionFlags()
        var time = AudioTimeStamp()
        time.mSampleTime = sampleTime
        time.mFlags = .sampleTimeValid
        let status = left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                buffers[0] = AudioBuffer(l, numberOfChannels: 1)
                buffers[1] = AudioBuffer(r, numberOfChannels: 1)
                return AudioUnitRender(unit, &flags, &time, 0, UInt32(frames), buffers.unsafeMutablePointer)
            }
        }
        guard status == noErr else { return [] }
        sampleTime += Double(frames)
        return (0 ..< frames).flatMap { [left[$0], right[$0]] }
    }
}
