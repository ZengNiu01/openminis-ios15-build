// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin
import ApelinProtocol

/// The socket is drained because sequenced ptyAttach events are the displayed source of truth.
/// This prevents an unread interactive socket from back-pressuring the native PTY pump.
final class DevelopmentTerminalChannel: @unchecked Sendable {
    let descriptor: OwnedDescriptor
    private let queue = DispatchQueue(label: "minis.native-terminal.input")
    private let reader: DispatchSourceRead
    init(descriptor: OwnedDescriptor) {
        self.descriptor = descriptor
        let fd = descriptor.rawValue
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        reader.setEventHandler { [weak self] in
            guard let self else { return }
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = Darwin.read(self.descriptor.rawValue, &buffer, buffer.count)
                if count > 0 { continue }
                if count == 0 { self.reader.cancel(); break }
                if errno == EINTR { continue }
                if errno != EAGAIN && errno != EWOULDBLOCK { self.reader.cancel() }
                break
            }
        }
        reader.resume()
    }
    deinit { reader.cancel() }
    func write(_ data: Data) throws -> Int {
        try queue.sync {
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let sent = Darwin.write(descriptor.rawValue, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                    if sent < 0 {
                        if errno == EINTR { continue }
                        throw MinisDevFailure(code: "terminal_write", message: "终端输入中断，已发送 \(offset) 字节；请先查看输出，避免重复发送。", details: ["bytesWritten": offset, "errno": errno])
                    }
                    guard sent > 0 else { throw MinisDevFailure(code: "terminal_closed", message: "原生终端连接已结束。") }
                    offset += sent
                }
                return offset
            }
        }
    }
}
