//
//  Transport.swift
//  SorterKit
//

import Foundation
import Darwin

/// A byte pipe to the sorter board (real serial port or simulator).
public protocol SorterTransport: AnyObject, Sendable {
    /// Opens the connection. Bytes from the board arrive on the returned stream;
    /// the stream finishes when the device goes away.
    func open() async throws -> AsyncThrowingStream<[UInt8], any Error>
    func write(_ bytes: [UInt8]) async throws
    func close() async
}

// MARK: - POSIX serial

/// USB serial via termios: 9600 8N1 raw, exclusive access. Opening the port
/// toggles DTR, which resets the board (it then prints `Ready`).
public final class POSIXSerialTransport: SorterTransport, @unchecked Sendable {
    public let path: String
    public let baud: speed_t

    private let lock = NSLock()
    private var fd: Int32 = -1
    private var source: (any DispatchSourceRead)?
    private let queue = DispatchQueue(label: "sorter.serial.read")

    public init(path: String, baud: speed_t = speed_t(B9600)) {
        self.path = path
        self.baud = baud
    }

    public func open() async throws -> AsyncThrowingStream<[UInt8], any Error> {
        let fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw Self.posixError("open \(path)") }
        // Exclusive access: a second app (e.g. Arduino IDE) can't open it behind our back.
        if ioctl(fd, TIOCEXCL) == -1 {
            let err = Self.posixError("lock \(path)")
            Darwin.close(fd)
            throw err
        }
        var options = termios()
        tcgetattr(fd, &options)
        cfmakeraw(&options)
        cfsetispeed(&options, baud)
        cfsetospeed(&options, baud)
        options.c_cflag |= tcflag_t(CS8 | CREAD | CLOCAL)
        options.c_cflag &= ~tcflag_t(PARENB | CSTOPB | CRTSCTS)
        guard tcsetattr(fd, TCSANOW, &options) == 0 else {
            let err = Self.posixError("configure \(path)")
            Darwin.close(fd)
            throw err
        }
        tcflush(fd, TCIOFLUSH)

        let (stream, continuation) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 512)
            while true {
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n > 0 {
                    continuation.yield(Array(buffer[0..<n]))
                } else if n == 0 {
                    continuation.finish(throwing: SorterError.disconnected)
                    source.cancel()
                    return
                } else {
                    if errno == EAGAIN || errno == EINTR { return }
                    continuation.finish(throwing: SorterError.disconnected)
                    source.cancel()
                    return
                }
            }
        }
        // The fd is closed only once the read source is fully cancelled.
        source.setCancelHandler { [weak self] in
            // Invalidate before closing so no write can reach a reused fd number.
            self?.lock.withLock { if self?.fd == fd { self?.fd = -1 } }
            Darwin.close(fd)
            continuation.finish()
        }
        lock.withLock {
            self.fd = fd
            self.source = source
        }
        source.resume()
        return stream
    }

    public func write(_ bytes: [UInt8]) async throws {
        var offset = 0
        var attempts = 0
        while offset < bytes.count {
            // Write under the lock so the fd can't be closed (and its number reused) mid-write.
            let n: Int = try lock.withLock {
                guard self.fd >= 0 else { throw SorterError.disconnected }
                return bytes[offset...].withUnsafeBytes { Darwin.write(self.fd, $0.baseAddress!, $0.count) }
            }
            if n > 0 {
                offset += n
            } else if n < 0, errno == EAGAIN || errno == EINTR, attempts < 100 {
                attempts += 1
                try await Task.sleep(for: .milliseconds(5))
            } else {
                throw SorterError.disconnected
            }
        }
    }

    public func close() async {
        let source = lock.withLock { () -> (any DispatchSourceRead)? in
            let s = self.source
            self.source = nil
            self.fd = -1
            return s
        }
        source?.cancel()
    }

    private static func posixError(_ what: String) -> NSError {
        let code = errno
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                       userInfo: [NSLocalizedDescriptionKey: "\(what): \(String(cString: strerror(code)))"])
    }
}
