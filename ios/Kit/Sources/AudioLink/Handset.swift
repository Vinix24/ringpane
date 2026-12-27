import AudioToolbox
import Foundation

/// The microphone and the speaker, with the echo cancellation Apple also uses for phone calls. What comes out of the speaker is removed again at the microphone.
///
/// This unit converts to the shape of `Sound` by itself, whatever headphones or speaker are connected.
public final class Handset: @unchecked Sendable {       // `unit` does not change after `init`
    private let unit: AudioUnit
    private let link: Link
    private var box = [Float](repeating: 0, count: 8192)        // only on the audio thread

    public init(_ link: Link) throws {
        var what = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_VoiceProcessingIO,
                                             componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        var new: AudioUnit?
        guard let part = AudioComponentFindNext(nil, &what), AudioComponentInstanceNew(part, &new) == noErr, let new else { throw LinkError.audio }
        (unit, self.link) = (new, link)
        do { try setUp() } catch {
            AudioComponentInstanceDispose(unit)
            throw error
        }
    }

    deinit {
        stop()
        AudioComponentInstanceDispose(unit)
    }

    /// Bus 0 is the speaker, bus 1 the microphone.
    private func setUp() throws {
        var on = UInt32(1), shape = AudioStreamBasicDescription(
            mSampleRate: Sound.rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        let me = Unmanaged.passUnretained(self).toOpaque()
        var hear = AURenderCallbackStruct(inputProc: { me, flags, time, _, n, _ in Unmanaged<Handset>.fromOpaque(me).takeUnretainedValue().microphone(flags, time, n) }, inputProcRefCon: me)
        var play = AURenderCallbackStruct(inputProc: { me, _, _, _, _, out in Unmanaged<Handset>.fromOpaque(me).takeUnretainedValue().speaker(out) }, inputProcRefCon: me)
        func set<T: BitwiseCopyable>(_ what: AudioUnitPropertyID, _ scope: AudioUnitScope, _ bus: UInt32, _ value: inout T) throws {
            guard AudioUnitSetProperty(unit, what, scope, bus, &value, UInt32(MemoryLayout<T>.size)) == noErr else { throw LinkError.audio }
        }
        try set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on)
        try set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &shape)
        try set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &shape)
        try set(kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &hear)
        try set(kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &play)
    }

    /// Also after other headphones or an interruption: it starts again with whatever is connected now.
    public func start() throws {
        stop()
        guard AudioUnitInitialize(unit) == noErr, AudioOutputUnitStart(unit) == noErr else { throw LinkError.audio }
    }

    public func stop() {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
    }

    private func microphone(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, _ time: UnsafePointer<AudioTimeStamp>, _ n: UInt32) -> OSStatus {
        guard Int(n) <= box.count else { return kAudioUnitErr_TooManyFramesToProcess }
        return box.withUnsafeMutableBufferPointer { box in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: n * 4, mData: box.baseAddress))
            let error = AudioUnitRender(unit, flags, time, 1, n, &list)
            if error == noErr { link.say(UnsafeBufferPointer(rebasing: box[..<Int(n)])) }
            return error
        }
    }

    private func speaker(_ out: UnsafeMutablePointer<AudioBufferList>?) -> OSStatus {
        guard let box = out?.pointee.mBuffers else { return noErr }      // one channel, so one buffer
        link.listen(UnsafeMutableBufferPointer(start: box.mData?.assumingMemoryBound(to: Float.self), count: Int(box.mDataByteSize) / 4))
        return noErr
    }
}
