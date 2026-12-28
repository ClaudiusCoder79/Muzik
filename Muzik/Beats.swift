import Foundation

/// A steady beat, in seconds.
struct BeatGrid: Equatable, Sendable {
    /// From one beat to the next.
    var period: Double
    /// The first beat of a bar, as well as can be told. The other bars follow every four beats.
    var bar: Double

    var perMinute: Double { 60 / period }

    /// The last bar that starts at or before this time.
    func barBefore(_ time: Double) -> Double {
        bar + ((time - bar) / (4 * period)).rounded(.down) * 4 * period
    }

    func barAfter(_ time: Double) -> Double {
        bar + ((time - bar) / (4 * period)).rounded(.up) * 4 * period
    }
}

/// The start or the end of a song.
struct SongEdge: Equatable, Sendable {
    /// Where the music can really be heard, without silence or a long fade.
    var from: Double
    var to: Double
    /// Nil if there's no clear, steady beat.
    var beat: BeatGrid?
}

/// How to get from one song into the next.
struct MixPlan: Equatable, Sendable {
    /// Where in the old song the new one comes in.
    var outAt: Double
    /// Where the new song starts.
    var inAt: Double
    /// How long both play together, in seconds.
    var length: Double
    /// How fast the new song plays until it's alone, so the beats stay together.
    var rate: Double
    /// Nil if the beats can't be matched. Then it's a plain, short fade.
    var beat: Double?

    /// How much a song's speed may change.
    static let most = 0.06

    static func make(ending: SongEdge, opening: SongEdge) -> MixPlan {
        if let old = ending.beat, let new = opening.beat {
            // 70 and 140 beats a minute fit together too.
            for fold in [1.0, 2, 0.5] {
                let rate = new.period * fold / old.period
                guard abs(rate - 1) <= most else { continue }
                let beats = old.period * 16 <= 10 ? 16.0 : 8.0
                let length = beats * old.period
                let outAt = old.barBefore(ending.to - length + 0.1)
                let inAt = new.barAfter(max(0, opening.from - 0.08))
                guard outAt >= ending.from, inAt < opening.from + 12 else { break }
                return MixPlan(outAt: outAt, inAt: inAt, length: length, rate: rate, beat: old.period)
            }
        }
        let length = min(5, max(1, (ending.to - ending.from) / 2))
        return MixPlan(outAt: ending.to - length, inAt: max(0, opening.from - 0.1), length: length, rate: 1, beat: nil)
    }
}

/// Finds the beat in a piece of sound.
enum BeatFinder {
    static let rate = 8000.0
    /// One measurement every hundredth of a second.
    static let step = 0.01
    private static let hop = 80

    static func edge(_ samples: [Int16], from origin: Double) -> SongEdge? {
        let count = samples.count / hop
        guard count > 200 else { return nil }
        // The loudness of everything, and of the bass and drums below about 150 Hz.
        var all = [Double](repeating: 0, count: count)
        var bass = all
        var one = 0.0, two = 0.0
        let share = 1 - exp(-2 * Double.pi * 150 / rate)
        for place in 0..<count {
            var energy = 0.0, low = 0.0
            for sample in samples[(place * hop)..<((place + 1) * hop)] {
                let value = Double(sample) / 32768
                one += share * (value - one)
                two += share * (one - two)
                energy += value * value
                low += two * two
            }
            all[place] = energy / Double(hop)
            bass[place] = low / Double(hop)
        }

        // Where the music is, judged half a second at a time.
        var half: [Double] = []
        for start in stride(from: 0, to: count, by: 50) {
            let part = all[start..<min(start + 50, count)]
            half.append(10 * log10(part.reduce(0, +) / Double(part.count) + 1e-10))
        }
        let loud = half.sorted()[half.count * 9 / 10]
        guard loud > -60, let first = half.firstIndex(where: { $0 > loud - 20 }),
              let last = half.lastIndex(where: { $0 > loud - 20 }) else { return nil }
        // To the hundredth: the first sound in that half second.
        let edgeLevel = pow(10, (loud - 26) / 10)
        let begins = (first * 50..<min(first * 50 + 50, count)).first { all[$0] > edgeLevel } ?? first * 50
        let ends = min((last + 1) * 50, count)
        let from = origin + Double(begins) * step
        let to = origin + Double(ends) * step
        guard ends - begins > 800 else { return SongEdge(from: from, to: to, beat: nil) }

        let bassHits = hits(Array(bass[begins..<ends]))
        let allHits = hits(Array(all[begins..<ends]))
        let mixed = zip(bassHits, allHits).map { $0 + $1 }
        var beat = findBeat(mixed, bassEnergy: Array(bass[begins..<ends]))
        beat?.bar += from
        return SongEdge(from: from, to: to, beat: beat)
    }

    /// How suddenly the sound gets louder at each moment, with an average of 0 and a usual size of 1.
    private static func hits(_ energy: [Double]) -> [Double] {
        let floor = (energy.max() ?? 0) * 1e-4 + 1e-10
        let levels = energy.map { log($0 + floor) }
        var rise = [Double](repeating: 0, count: levels.count)
        for place in 2..<levels.count { rise[place] = max(0, levels[place] - levels[place - 2]) }
        let mean = rise.reduce(0, +) / Double(rise.count)
        let spread = sqrt(rise.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(rise.count))
        // Held notes only waver a little. That isn't a beat.
        guard spread > 0.1 else { return [Double](repeating: 0, count: rise.count) }
        return rise.map { min(4, ($0 - mean) / spread) }
    }

    private static func findBeat(_ hits: [Double], bassEnergy: [Double]) -> BeatGrid? {
        let count = hits.count
        let power = hits.reduce(0) { $0 + $1 * $1 }
        guard power > 0 else { return nil }
        // How well the sound repeats after each gap, from 180 down to 65 beats a minute.
        var gaps: [(gap: Int, score: Double)] = []
        for gap in 33...92 {
            var sum = 0.0
            for multiple in [1, 2, 4] where gap * multiple < count {
                var part = 0.0
                for place in 0..<(count - gap * multiple) { part += hits[place] * hits[place + gap * multiple] }
                sum += part / power * Double(count) / Double(count - gap * multiple)
            }
            // People mostly tap along at about 120.
            let away = log2(Double(gap) * step / 0.5)
            gaps.append((gap, sum * exp(-0.5 * away * away)))
        }
        // The best few that aren't next to each other.
        var starts: [Int] = []
        for item in gaps.sorted(by: { $0.score > $1.score }) where starts.count < 3 {
            if !starts.contains(where: { abs($0 - item.gap) < 3 }) { starts.append(item.gap) }
        }

        func value(_ list: [Double], _ place: Double) -> Double {
            let low = Int(place)
            guard low >= 0, low + 1 < list.count else { return 0 }
            let part = place - Double(low)
            return list[low] * (1 - part) + list[low + 1] * part
        }
        /// The average hit on every beat, if beats start here and come this often.
        func score(_ list: [Double], _ period: Double, _ start: Double) -> Double {
            var sum = 0.0, beats = 0.0, place = start
            while place < Double(count - 1) {
                sum += value(list, place)
                beats += 1
                place += period
            }
            return beats > 0 ? sum / beats : 0
        }
        var best = (score: -Double.infinity, period: 0.0, start: 0.0)
        for gap in starts {
            let away = log2(Double(gap) * step / 0.5)
            let liking = exp(-0.25 * away * away)
            var period = Double(gap) * 0.975
            // Fine enough to stay together for the whole piece.
            let finest = max(0.005, 0.5 / (Double(count) / Double(gap)))
            while period <= Double(gap) * 1.025 {
                for start in 0..<Int(period.rounded(.up)) {
                    let found = score(hits, period, Double(start)) * liking
                    if found > best.score { best = (found, period, Double(start)) }
                }
                period += finest
            }
        }
        guard best.period > 0 else { return nil }
        // Closer still.
        let near = best
        for change in stride(from: -0.3, through: 0.3, by: 0.02) {
            let period = near.period + change * 60 * near.period / Double(count)
            for shift in stride(from: -2.0, through: 2.0, by: 0.2) where near.start + shift >= 0 {
                let found = score(hits, period, near.start + shift)
                if found > best.score || best == near { best = (found, period, near.start + shift) }
            }
        }
        // Speech, or music without drums, lands on a beat no more often than anywhere else.
        guard score(hits, best.period, best.start) > 1.2 else { return nil }
        // The first beat of a bar usually has the most bass: the bass drum and a bass note together.
        var totals = [Double](repeating: 0, count: 4)
        var beatNumber = 0
        while true {
            let start = Int(best.start + Double(beatNumber) * best.period)
            let end = start + Int(best.period * 0.6)
            guard end < count else { break }
            totals[beatNumber % 4] += sqrt(bassEnergy[start..<end].reduce(0, +))
            beatNumber += 1
        }
        let bar = (0..<4).max { totals[$0] < totals[$1] } ?? 0
        return BeatGrid(period: best.period * step, bar: (best.start + Double(bar) * best.period) * step)
    }
}
