import Foundation

/// An address in Tailscale or on this device itself. IPv4 only: Tailscale always gives you one.
public struct Address: Equatable, Sendable {
    public let ip: String
    public let port: UInt16

    public init(ip: String, port: UInt16) { (self.ip, self.port) = (ip, port) }

    var raw: sockaddr_in? {
        var a = sockaddr_in()
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_port = port.bigEndian
        return inet_pton(AF_INET, ip, &a.sin_addr) == 1 ? a : nil
    }
}

/// Sends and receives packets over UDP. The phone knows the address of the Mac. The Mac answers to wherever the last genuine packet came from, so when the phone moves to
/// another network the call goes on.
final class Mailbox: @unchecked Sendable {      // everything happens on `queue`
    let socketID: Int32
    private let source: any DispatchSourceRead
    private let queue: DispatchQueue
    private var to: sockaddr_in?

    /// `here` is where the Mac listens. The phone leaves that empty and gives `there`.
    init(here: Address?, there: Address?, queue: DispatchQueue, received: @escaping (Data) -> Bool) throws {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        guard s >= 0 else { throw LinkError.noSocket }
        _ = fcntl(s, F_SETFL, O_NONBLOCK)
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))      // iOS may clean up a socket. Then sending may fail, but the app must not stop
        if let here {
            guard var a = here.raw, withUnsafePointer(to: &a, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }) == 0 else {
                close(s)
                throw LinkError.addressInUse
            }
        }
        (socketID, self.queue, to) = (s, queue, there?.raw)
        source = DispatchSource.makeReadSource(fileDescriptor: s, queue: queue)
        source.setCancelHandler { close(s) }
        source.setEventHandler { [weak self] in self?.collect(received) }
        source.resume()
    }

    deinit { source.cancel() }

    private func collect(_ received: (Data) -> Bool) {
        var box = [UInt8](repeating: 0, count: 2048)
        // During a flood of packets from a stranger, sending and stopping still get their turn. It collects the rest afterwards.
        for _ in 0 ..< 64 {
            var from = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(socketID, &box, box.count, 0, $0, &length) } }
            guard n > 0 else { return }
            // Only a genuine packet moves the address. A stranger cannot pull the call towards them.
            if received(Data(box[..<n])) { to = from }
        }
    }

    /// If the network is gone for a moment, this packet is lost and the next one simply tries again.
    func send(_ data: Data) {
        guard var to else { return }
        _ = data.withUnsafeBytes { b in withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(socketID, b.baseAddress, b.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } }
    }
}

public enum LinkError: Error, Equatable { case noSocket, addressInUse, key, audio }
