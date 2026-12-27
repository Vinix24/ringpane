import CoreAudio
import Foundation

struct Failure: Error, CustomStringConvertible { let description: String }

/// An audio device of the Mac. Used directly, because the usual way picks the default device, and that one belongs to Claude Code.
final class Device {
    private let id: AudioObjectID
    private var process: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "device", qos: .userInteractive)

    init(_ name: String) throws {
        guard let found = Self.all().first(where: { Self.name($0) == name }) else { throw Failure(description: "there is no audio device called \(name)") }
        id = found
        var rate = 0.0, size = UInt32(8), place = Self.address(kAudioDevicePropertyNominalSampleRate)
        AudioObjectGetPropertyData(id, &place, 0, nil, &size, &rate)
        guard rate == 48_000 else { throw Failure(description: "\(name) runs at \(Int(rate)) instead of 48000. Change that in Audio MIDI Setup") }
    }

    /// Gives what sounds on this device, as one channel.
    ///
    /// `do` runs on the audio thread. Without `@Sendable`, code in main.swift belongs to the main thread, and macOS stops the program at the first sound.
    func hear(_ do: @escaping @Sendable ([Float]) -> Void) throws {
        try start { input, _ in
            let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            guard let box = buffers.first, let data = box.mData?.assumingMemoryBound(to: Float.self), box.mNumberChannels > 0 else { return }
            let n = Int(box.mNumberChannels), frames = Int(box.mDataByteSize) / 4 / n
            // The first two channels: a voice is on those, also on a device with sixteen.
            let used = min(n, 2)
            `do`((0 ..< frames).map { i in (0 ..< used).reduce(Float(0)) { $0 + data[i * n + $1] } / Float(used) })
        }
    }

    /// Plays on this device, the same on every channel. `give` hears how much is needed.
    func play(_ give: @escaping @Sendable (Int) -> [Float]) throws {
        try start { _, output in
            for box in UnsafeMutableAudioBufferListPointer(output) {
                guard let data = box.mData?.assumingMemoryBound(to: Float.self), box.mNumberChannels > 0 else { continue }
                let n = Int(box.mNumberChannels), frames = Int(box.mDataByteSize) / 4 / n, sound = give(frames)
                for i in 0 ..< frames { for k in 0 ..< n { data[i * n + k] = i < sound.count ? sound[i] : 0 } }
            }
        }
    }

    private func start(_ block: @escaping (UnsafePointer<AudioBufferList>, UnsafeMutablePointer<AudioBufferList>) -> Void) throws {
        let error = AudioDeviceCreateIOProcIDWithBlock(&process, id, queue) { _, input, _, output, _ in block(input, output) }
        guard error == noErr, AudioDeviceStart(id, process) == noErr else { throw Failure(description: "the audio device does not start") }
    }

    func stop() {
        guard let process else { return }
        AudioDeviceStop(id, process)
        AudioDeviceDestroyIOProcID(id, process)
        self.process = nil
    }

    deinit { stop() }

    private static func address(_ what: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: what, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func all() -> [AudioObjectID] {
        var place = address(kAudioHardwarePropertyDevices), size = UInt32(0)
        AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &place, 0, nil, &size)
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &place, 0, nil, &size, &ids) == noErr ? ids : []
    }

    private static func name(_ id: AudioObjectID) -> String? {
        var place = address(kAudioObjectPropertyName), size = UInt32(MemoryLayout<CFString?>.size), out: Unmanaged<CFString>?
        return AudioObjectGetPropertyData(id, &place, 0, nil, &size, &out) == noErr ? out?.takeRetainedValue() as String? : nil
    }
}
