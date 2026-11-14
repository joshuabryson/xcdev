import Darwin
import Foundation

/// One request to the sim agent, written as one JSON line: the engine's path and its request body. The body is base64
/// in the JSON, so the line holds no newline.
struct AgentEnvelope: Codable, Sendable, Equatable {
    let path: String
    let body: Data
}

/// The sim agent's Unix socket, over POSIX calls with a `sockaddr_un`, one line each way.
///
/// A path may be longer than `sun_path`'s 104 bytes: `~/Library/Application Support/xcdev/devices/<udid>/driver.sock`
/// is 110 for a 12-letter user name. macOS takes an address of up to 255 bytes, so the address is built in a buffer of
/// its own length instead of a `sockaddr_un`.
enum AgentSocket {
    /// SOCK_MAXADDRLEN: the longest address macOS takes.
    static let addressLimit = 255
    /// Where the path starts in the address, after its length and family bytes.
    static let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) ?? 2
    /// The longest path that fits, with its closing NUL.
    static let pathLimit = addressLimit - pathOffset - 1
    /// The longest request line read.
    static let lineLimit = 1 << 20
    static let backlog: Int32 = 16

    /// The address of `path`. Throws `SimDriverError(step: "socket", …)` for a path macOS cannot take.
    static func address(_ path: String) throws -> [UInt8] {
        let bytes = Array(path.utf8)
        guard bytes.count <= pathLimit, !bytes.contains(0) else {
            throw SimDriverError(step: "socket", detail: "\(path) is \(bytes.count) bytes; a socket's path can have "
                                    + "\(pathLimit)")
        }
        var address = [UInt8](repeating: 0, count: pathOffset + bytes.count + 1)
        address[0] = UInt8(address.count)
        address[1] = UInt8(AF_UNIX)
        address.replaceSubrange(pathOffset..<(pathOffset + bytes.count), with: bytes)
        return address
    }

    /// A socket listening at `path`, for its owner only. A file left there by an agent that was killed is removed
    /// first. It does not block, so the thread that waits for connections never sticks in `accept`.
    static func listen(at path: String) throws -> Int32 {
        let address = try address(path)
        let listener = try made()
        var bound = false
        do {
            unlink(path)
            try check(call(listener, address, bind), "bind \(path)")
            bound = true
            try check(chmod(path, 0o600), "chmod \(path)")
            try check(Darwin.listen(listener, backlog), "listen")
            try check(fcntl(listener, F_SETFL, fcntl(listener, F_GETFL) | O_NONBLOCK), "fcntl")
        } catch {
            close(listener)
            if bound { unlink(path) }
            throw error
        }
        return listener
    }

    /// A connection to the socket at `path`. Throws `SimDriverError(step: "socket", …)` when nothing takes it within
    /// `limit` seconds.
    static func connect(to path: String, within limit: Double) throws -> Int32 {
        let address = try address(path)
        let connection = try made()
        do {
            let flags = fcntl(connection, F_GETFL)
            _ = fcntl(connection, F_SETFL, flags | O_NONBLOCK)
            if call(connection, address, Darwin.connect) != 0 {
                guard errno == EINPROGRESS else { throw failure("connect to \(path)") }
                try awaitConnection(connection, path: path, limit: limit)
            }
            _ = fcntl(connection, F_SETFL, flags)
        } catch {
            close(connection)
            throw error
        }
        return connection
    }

    /// Waits for a connection that is under way, and throws when it fails or `limit` seconds pass.
    private static func awaitConnection(_ connection: Int32, path: String, limit: Double) throws {
        var watched = pollfd(fd: connection, events: Int16(POLLOUT), revents: 0)
        guard poll(&watched, 1, Int32(limit * 1_000)) == 1 else {
            throw SimDriverError(step: "socket", detail: "nothing took a connection to \(path) within \(limit) s")
        }
        var problem: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(connection, SOL_SOCKET, SO_ERROR, &problem, &size)
        guard problem == 0 else {
            throw SimDriverError(step: "socket", detail: "connect to \(path): \(String(cString: strerror(problem)))")
        }
    }

    /// A connection made ready, an accepted one or a client's: blocking (macOS gives an accepted one the listener's
    /// mode), closed on exec, with no SIGPIPE, and with limits on how long a read or a write waits.
    static func prepare(_ connection: Int32, readLimit: Double, writeLimit: Double) -> Int32 {
        _ = fcntl(connection, F_SETFL, fcntl(connection, F_GETFL) & ~O_NONBLOCK)
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        setOption(connection, SO_NOSIGPIPE, 1)
        setLimit(connection, SO_RCVTIMEO, seconds: readLimit)
        setLimit(connection, SO_SNDTIMEO, seconds: writeLimit)
        return connection
    }

    /// One line, without its newline. Nil when the peer closes first, a read waits past its limit, or the line is
    /// longer than `limit`.
    static func readLine(_ connection: Int32, limit: Int = lineLimit) -> Data? {
        var line = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1_024)
        while line.count <= limit {
            let count = read(connection, &chunk, chunk.count)
            if count > 0 {
                if let end = chunk[..<count].firstIndex(of: 0x0A) { return line + chunk[..<end] }
                line.append(contentsOf: chunk[..<count])
            } else if count == 0 || errno != EINTR {
                return nil
            }
        }
        return nil
    }

    /// Writes all of `data`; false when the peer has gone or a write waits past its limit.
    @discardableResult
    static func write(_ data: Data, to connection: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count, let base = bytes.baseAddress {
                let count = Darwin.write(connection, base + written, bytes.count - written)
                if count > 0 {
                    written += count
                } else if count == 0 || errno != EINTR {
                    return false
                }
            }
            return true
        }
    }

    // MARK: - Helpers

    /// A new stream socket that no program the agent runs inherits, and that gives an error instead of SIGPIPE when
    /// its peer has gone.
    private static func made() throws -> Int32 {
        let made = socket(AF_UNIX, SOCK_STREAM, 0)
        guard made >= 0 else { throw failure("socket") }
        _ = fcntl(made, F_SETFD, FD_CLOEXEC)
        setOption(made, SO_NOSIGPIPE, 1)
        return made
    }

    private static func call(_ descriptor: Int32, _ address: [UInt8],
                             _ body: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        address.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return body(descriptor, base.assumingMemoryBound(to: sockaddr.self), socklen_t(raw.count))
        }
    }

    private static func check(_ result: Int32, _ call: String) throws {
        if result != 0 { throw failure(call) }
    }

    static func failure(_ call: String) -> SimDriverError {
        SimDriverError(step: "socket", detail: "\(call): \(String(cString: strerror(errno)))")
    }

    private static func setOption(_ descriptor: Int32, _ option: Int32, _ value: Int32) {
        var value = value
        setsockopt(descriptor, SOL_SOCKET, option, &value, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func setLimit(_ descriptor: Int32, _ option: Int32, seconds: Double) {
        var limit = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
        setsockopt(descriptor, SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size))
    }
}

/// The agent's listening socket, and a pipe that wakes the thread waiting for its next connection. It holds plain
/// descriptors, so the agent's threads share it.
struct AgentListener: Sendable {
    let socket: Int32
    private let wakeRead: Int32
    private let wakeWrite: Int32

    /// Listens at `path`. Throws a `SimDriverError`.
    static func open(at path: String) throws -> AgentListener {
        let socket = try AgentSocket.listen(at: path)
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else {
            let failure = AgentSocket.failure("pipe")
            close(socket)
            unlink(path)
            throw failure
        }
        ends.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        return AgentListener(socket: socket, wakeRead: ends[0], wakeWrite: ends[1])
    }

    /// The next connection, prepared with these limits; nil once woken, or when the socket fails.
    func next(readLimit: Double, writeLimit: Double) -> Int32? {
        var watched = [
            pollfd(fd: socket, events: Int16(POLLIN), revents: 0),
            pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0),
        ]
        while true {
            if poll(&watched, 2, -1) < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if watched[1].revents != 0 || watched[0].revents & Int16(POLLIN) == 0 { return nil }
            let connection = accept(socket, nil, nil)
            if connection >= 0 {
                return AgentSocket.prepare(connection, readLimit: readLimit, writeLimit: writeLimit)
            }
            // The client may have gone between the poll and the accept.
            guard [EAGAIN, EWOULDBLOCK, EINTR, ECONNABORTED].contains(errno) else { return nil }
        }
    }

    /// Makes `next` return nil.
    func wake() {
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWrite, &byte, 1)
    }

    func closeSocket() { close(socket) }

    func closePipe() {
        close(wakeRead)
        close(wakeWrite)
    }
}
