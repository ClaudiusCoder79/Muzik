import AVFoundation
import MediaToolbox

/// Lets a BassCut work on the sound of one song while it plays.
enum BassTap {
    /// Nil if this file can't be changed on the way. Then it plays as usual.
    /// Call it before the song starts: adding it later could make a gap.
    static func add(to item: AVPlayerItem) -> BassCut? {
        guard let track = item.tracks.lazy.compactMap(\.assetTrack).first(where: { $0.mediaType == .audio }) else { return nil }
        let cut = BassCut()
        // The tap keeps the filter alive until it's finished with it.
        let kept = Unmanaged.passRetained(cut)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: kept.toOpaque(),
            init: { _, info, storage in storage.pointee = info },
            finalize: { tap in
                Unmanaged<BassCut>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                Unmanaged<BassCut>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .prepare(format: format.pointee)
            },
            unprepare: nil,
            process: { tap, frames, _, sound, framesOut, flagsOut in
                var place = CMTimeRange.invalid
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, sound, flagsOut, &place, framesOut) == noErr else { return }
                Unmanaged<BassCut>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .process(sound, frames: framesOut.pointee, place: place,
                             isStart: flagsOut.pointee & kMTAudioProcessingTapFlag_StartOfStream != 0)
            }
        )
        guard let tap = make({
            MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, $0)
        }) else {
            kept.release()
            return nil
        }
        let settings = AVMutableAudioMixInputParameters(track: track)
        settings.audioTapProcessor = plain(tap)
        let mix = AVMutableAudioMix()
        mix.inputParameters = [settings]
        item.audioMix = mix
        return cut
    }

    // Different versions of Xcode hand the tap over in different ways. This works with each.
    private static func make<Tap>(_ create: (UnsafeMutablePointer<Tap?>) -> OSStatus) -> Tap? {
        var tap: Tap?
        return create(&tap) == noErr ? tap : nil
    }

    private static func plain(_ tap: Unmanaged<MTAudioProcessingTap>) -> MTAudioProcessingTap { tap.takeRetainedValue() }
    private static func plain(_ tap: MTAudioProcessingTap) -> MTAudioProcessingTap { tap }
}

private extension BassCut {
    func prepare(format: AudioStreamBasicDescription) {
        prepare(rate: format.mSampleRate)
        // Only plain decimal numbers are understood. iOS normally uses nothing else here.
        canRead = format.mFormatID == kAudioFormatLinearPCM && format.mBitsPerChannel == 32
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
    }

    func process(_ sound: UnsafeMutablePointer<AudioBufferList>, frames: Int, place: CMTimeRange, isStart: Bool) {
        if isStart { reset() }
        let buffers = UnsafeMutableAudioBufferListPointer(sound)
        guard canRead, frames > 0, let first = buffers.first else { return }
        let time = place.start.isNumeric ? place.start.seconds : nil
        let length = place.duration.isNumeric ? place.duration.seconds : 0
        let each = length > 0 ? length / Double(frames) : 1 / rate
        // Either one buffer for each channel, or one with the channels taking turns.
        let turns = max(1, Int(first.mNumberChannels))
        process({ channel in
            if turns > 1 { return first.mData?.assumingMemoryBound(to: Float.self).advanced(by: channel) }
            return buffers[channel].mData?.assumingMemoryBound(to: Float.self)
        }, channels: turns > 1 ? turns : buffers.count, stride: turns, frames: frames, time: time, secondsPerFrame: each)
    }
}
