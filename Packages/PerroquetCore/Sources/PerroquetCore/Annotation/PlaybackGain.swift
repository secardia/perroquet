import AVFoundation
import MediaToolbox
import Synchronization

/// Linear gain applied to the samples of one playing item, changeable while it plays. `AVPlayer.volume` stops at 1,
/// so a quiet recording can only be made louder on its samples.
final class PlaybackGain: Sendable {
    private let bits = Atomic<UInt32>(Float(1).bitPattern)
    /// Whether the tap's samples are 32-bit floats; any other format plays unchanged.
    private let isFloat = Atomic<Bool>(false)

    /// Factor applied to every sample; the result is clipped to -1…1.
    var value: Float {
        get { Float(bitPattern: bits.load(ordering: .relaxed)) }
        set { bits.store(newValue.bitPattern, ordering: .relaxed) }
    }

    /// An audio mix that applies the gain to `track`; nil when the tap cannot be created.
    func audioMix(for track: AVAssetTrack) -> AVAudioMix? {
        let client = Unmanaged.passRetained(self)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: client.toOpaque(),
            init: { _, clientInfo, storageOut in storageOut.pointee = clientInfo },
            finalize: { tap in
                Unmanaged<PlaybackGain>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                let gain = Unmanaged<PlaybackGain>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let description = format.pointee
                gain.isFloat.store(
                    description.mFormatFlags & kAudioFormatFlagIsFloat != 0 && description.mBitsPerChannel == 32,
                    ordering: .relaxed)
            },
            unprepare: nil,
            process: { tap, frames, _, bufferList, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, bufferList, flagsOut, nil, framesOut) == noErr
                else { return }
                let gain = Unmanaged<PlaybackGain>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let factor = gain.value
                guard factor != 1, gain.isFloat.load(ordering: .relaxed) else { return }
                for buffer in UnsafeMutableAudioBufferListPointer(bufferList) {
                    guard let data = buffer.mData else { continue }
                    let samples = data.assumingMemoryBound(to: Float.self)
                    for index in 0..<Int(buffer.mDataByteSize) / MemoryLayout<Float>.size {
                        samples[index] = min(max(samples[index] * factor, -1), 1)
                    }
                }
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
            == noErr, let tap
        else {
            client.release()
            return nil
        }
        let input = AVMutableAudioMixInputParameters(track: track)
        input.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [input]
        return mix
    }
}
