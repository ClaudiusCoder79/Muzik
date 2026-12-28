import Foundation
import os

/// Turns the bass of one song down or up at an exact place in the song.
/// While the bass is fully on, the sound passes through unchanged.
final class BassCut: @unchecked Sendable {
    struct Swap: Equatable, Sendable {
        /// Where in the song the change starts, and how long it takes, in seconds.
        var at: Double
        var over: Double
        /// True for the song coming in: no bass before, bass after. False for the one going out.
        var comesIn: Bool

        /// 1 is all the bass, 0 is none.
        func level(at time: Double) -> Double {
            let part = min(1, max(0, (time - at) / max(over, 0.01)))
            return comesIn ? part : 1 - part
        }
    }

    /// Set by the player, read on the sound thread, which must never be kept waiting.
    private let wanted = OSAllocatedUnfairLock<Swap?>(initialState: nil)

    var swap: Swap? {
        get { wanted.withLock { $0 } }
        set { wanted.withLock { $0 = newValue } }
    }

    // Everything below is used by the sound thread only.
    static let block = 64
    private static let channels = 8
    private let memory = UnsafeMutablePointer<Double>.allocate(capacity: 16)
    private(set) var rate = 44_100.0
    var canRead = true
    private var latest: Swap?
    private var level = 1.0
    private var isFresh = true
    private var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0

    init() { memory.initialize(repeating: 0, count: 16) }

    deinit { memory.deallocate() }

    func prepare(rate: Double) {
        self.rate = rate > 0 ? rate : 44_100
        reset()
    }

    /// Call after a jump, when the sound before has nothing to do with the sound after.
    func reset() {
        memory.update(repeating: 0, count: 16)
        isFresh = true
    }

    /// `time` is the place in the song of the first frame, or nil if it isn't known.
    /// Each channel has its own pointer. `stride` is the distance between two samples of one channel.
    func process(_ sound: (Int) -> UnsafeMutablePointer<Float>?, channels: Int, stride: Int,
                 frames: Int, time: Double?, secondsPerFrame: Double) {
        if let now = wanted.withLockIfAvailable({ $0 }) { latest = now }
        let swap = time == nil ? nil : latest
        let count = min(channels, Self.channels)
        var start = 0
        while start < frames {
            let end = min(start + Self.block, frames)
            let target = swap?.level(at: (time ?? 0) + Double(start) * secondsPerFrame) ?? 1
            if isFresh {
                level = target
                isFresh = false
            } else {
                // Never faster than all the way in 30 thousandths of a second, so nothing clicks.
                let most = Double(end - start) / rate / 0.03
                level += min(most, max(-most, target - level))
            }
            if level < 1 || !isQuiet(count) {
                shape(level)
                for channel in 0..<count {
                    guard let samples = sound(channel) else { continue }
                    var one = memory[channel * 2], two = memory[channel * 2 + 1]
                    for frame in start..<end {
                        let x = Double(samples[frame * stride])
                        let y = b0 * x + one
                        one = b1 * x - a1 * y + two
                        two = b2 * x - a2 * y
                        samples[frame * stride] = Float(y)
                    }
                    memory[channel * 2] = one
                    memory[channel * 2 + 1] = two
                }
            }
            start = end
        }
    }

    /// True once nothing of the filter is left in the sound.
    private func isQuiet(_ count: Int) -> Bool {
        var most = 0.0
        for place in 0..<(count * 2) { most = max(most, abs(memory[place])) }
        guard most < 1e-5 else { return false }
        if most > 0 { memory.update(repeating: 0, count: 16) }
        return true
    }

    /// A low shelf: everything below about 200 Hz goes down by up to 26 decibels.
    private func shape(_ level: Double) {
        let gain = pow(10, -26 * (1 - level) / 40)
        let angle = 2 * Double.pi * 200 / rate
        let cosine = cos(angle)
        let slope = sin(angle) / 2 * 2.0.squareRoot() * 2 * gain.squareRoot()
        let a0 = (gain + 1) + (gain - 1) * cosine + slope
        b0 = gain * ((gain + 1) - (gain - 1) * cosine + slope) / a0
        b1 = 2 * gain * ((gain - 1) - (gain + 1) * cosine) / a0
        b2 = gain * ((gain + 1) - (gain - 1) * cosine - slope) / a0
        a1 = -2 * ((gain - 1) + (gain + 1) * cosine) / a0
        a2 = ((gain + 1) + (gain - 1) * cosine - slope) / a0
    }
}
