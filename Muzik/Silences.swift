import AVFoundation

/// A quiet part of a book or episode, in seconds.
struct Silence: Equatable, Sendable {
    var start: Double
    var end: Double
}

/// Finds pauses between words, a few minutes at a time, a little ahead of what's playing.
enum SilenceFinder {
    /// How much is measured at once, in seconds.
    static let window = 300.0
    /// The length of one measurement, in seconds.
    static let step = 0.02
    /// Changing speed leaves a small gap, so hurrying through shorter pauses would win nothing.
    static let shortest = 1.2

    /// Pauses in a list of loudness measurements, in decibels.
    static func pauses(in levels: [Double], from origin: Double) -> [Silence] {
        guard !levels.isEmpty else { return [] }
        // How loud the talking is decides what counts as quiet, so soft recordings work too.
        let talking = levels.sorted()[min(levels.count - 1, levels.count * 9 / 10)]
        let limit = min(-36, max(-60, talking - 28))
        var found: [Silence] = []
        var start: Int?
        for place in 0...levels.count {
            let isQuiet = place < levels.count && levels[place] < limit
            if isQuiet {
                if start == nil { start = place }
            } else if let first = start {
                if Double(place - first) * step >= shortest {
                    found.append(Silence(start: origin + Double(first) * step, end: origin + Double(place) * step))
                }
                start = nil
            }
        }
        return found
    }

    /// Joins new pauses to the ones already known. Pauses that touch become one.
    static func merge(_ old: [Silence], _ new: [Silence]) -> [Silence] {
        var result: [Silence] = []
        for pause in (old + new).sorted(by: { $0.start < $1.start }) {
            if let last = result.last, pause.start <= last.end + step {
                result[result.count - 1].end = max(last.end, pause.end)
            } else {
                result.append(pause)
            }
        }
        return result
    }

    /// Measures part of a file. Nil if it can't be read.
    static func find(in asset: AVAsset, from start: Double, length: Double) async -> [Silence]? {
        let size = Int(SoundReader.rate * step)
        var levels: [Double] = []
        var energy = 0.0
        var count = 0
        let origin = await SoundReader.read(asset, from: start, length: length) { samples in
            for sample in samples {
                let value = Double(sample) / 32768
                energy += value * value
                count += 1
                if count == size {
                    levels.append(10 * log10(energy / Double(size) + 1e-10))
                    energy = 0
                    count = 0
                }
            }
        }
        guard let origin else { return nil }
        return pauses(in: levels, from: origin)
    }
}

/// Reads the sound of a file as plain numbers: one channel, 8000 a second. That's enough to measure it.
enum SoundReader {
    static let rate = 8000.0

    /// Gives the time of the first sample, or nil if the file can't be read.
    static func read(_ asset: AVAsset, from start: Double, length: Double,
                     use: ([Int16]) -> Void) async -> Double? {
        guard let track = (try? await asset.loadTracks(withMediaType: .audio))?.first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 1000),
                                       duration: CMTime(seconds: length, preferredTimescale: 1000))
        guard reader.startReading() else { return nil }

        var origin: Double?
        while let buffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                return nil
            }
            if origin == nil {
                let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                origin = time.isFinite ? time : start
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            guard bytes >= 2 else { continue }
            var samples = [Int16](repeating: 0, count: bytes / 2)
            let status = samples.withUnsafeMutableBytes { target -> OSStatus in
                guard let base = target.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: target.count, destination: base)
            }
            guard status == noErr else { return nil }
            use(samples)
        }
        guard reader.status == .completed else { return nil }
        return origin ?? start
    }

    /// Finds the beat, and where the music is, in part of a song.
    static func edge(_ asset: AVAsset, from start: Double, length: Double) async -> SongEdge? {
        var all: [Int16] = []
        guard let origin = await read(asset, from: start, length: length, use: { all += $0 }) else { return nil }
        return BeatFinder.edge(all, from: origin)
    }
}
