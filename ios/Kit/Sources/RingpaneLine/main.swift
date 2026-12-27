import AudioLink
import AVFoundation
import Foundation

/// RingpaneLine: the sound of a call between the iPhone app and the Mac. `mac/ringpane` starts and stops this program.
///
///     RingpaneLine <line.json> <state.json>
///     RingpaneLine permission                 only asks whether it may use the microphone, and stops
///
/// The first file holds the key of this line, the Tailscale address and the two audio devices. Only your own account can read it. `ringpane` creates it and removes it when you
/// hang up. In the second file this program writes every second whether the iPhone is there. Nothing is recorded or stored.
struct Order: Decodable { let key, ip: String; let port: UInt16; let hears, plays: String }
struct State: Encodable { let pid: Int32, phone: Bool, time: Double, error: String? }

if CommandLine.arguments.dropFirst() == ["permission"] { exit(await AVCaptureDevice.requestAccess(for: .audio) ? 0 : 1) }
guard CommandLine.arguments.count == 3 else {
    FileHandle.standardError.write(Data("usage: RingpaneLine <line.json> <state.json>\n".utf8))
    exit(64)
}
let (order, state) = (URL(filePath: CommandLine.arguments[1]), URL(filePath: CommandLine.arguments[2]))

func report(_ phone: Bool, _ error: String? = nil) {
    try? JSONEncoder().encode(State(pid: getpid(), phone: phone, time: Date().timeIntervalSince1970, error: error)).write(to: state, options: .atomic)
}

func stop(_ reason: String) -> Never {
    report(false, reason)
    exit(1)
}

do {
    let o = try JSONDecoder().decode(Order.self, from: Data(contentsOf: order))
    guard await AVCaptureDevice.requestAccess(for: .audio) else { stop("RingpaneLine may not use the microphone. Allow it in System Settings, Privacy & Security, Microphone") }
    guard let key = Data(base64Encoded: o.key) else { stop("the key is not readable") }
    let link = try Link(.mac, key: key, here: Address(ip: o.ip, port: o.port))
    let (hears, plays) = (try Device(o.hears), try Device(o.plays))
    let bridge = Bridge(link)
    try hears.hear { bridge.hear($0) }
    try plays.play { bridge.give($0) }
    signal(SIGTERM, SIG_IGN)
    let end = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    end.setEventHandler {
        hears.stop()
        plays.stop()
        link.close(end: true)
        try? FileManager.default.removeItem(at: state)
        exit(0)
    }
    end.resume()
    // `ringpane` hangs up when the iPhone is gone for three minutes. If `ringpane` itself is gone, this program stops after ten minutes.
    var seen = Date()
    while true {
        let now = Date()
        if let last = link.lastHeard { seen = max(seen, last) }
        report(link.lastHeard.map { now.timeIntervalSince($0) < 10 } ?? false)
        if now.timeIntervalSince(seen) > 600 { stop("the iPhone was gone for ten minutes") }
        try await Task.sleep(for: .seconds(1))
    }
} catch {
    stop("\(error)")
}
