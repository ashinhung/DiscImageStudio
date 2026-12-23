import Foundation

/// Thread-safe bounded ring buffer (default 64 MiB with 32 MiB prefill) bridging the C#
/// binary stream producer and the macOS DiscRecording / IOKit SCSI consumer without writing
/// multi-gigabyte temporary ISO/WAV files to disk.
public final class BoundedRingBuffer: @unchecked Sendable {
    private let condition = NSCondition()
    private var storage: [UInt8]
    private let capacity: Int
    private var readIndex = 0
    private var writeIndex = 0
    private var count = 0
    private var totalWritten: Int64 = 0
    private var totalRead: Int64 = 0
    private var isEOF = false
    private var terminalError: Error?

    public init(capacity: Int = 64 * 1024 * 1024) {
        let safeCapacity = max(65_536, capacity)
        self.capacity = safeCapacity
        self.storage = [UInt8](repeating: 0, count: safeCapacity)
    }

    public var fillFraction: Double {
        condition.lock()
        defer { condition.unlock() }
        return Double(count) / Double(capacity)
    }

    public var metrics: (written: Int64, read: Int64, buffered: Int, capacity: Int) {
        condition.lock()
        defer { condition.unlock() }
        return (totalWritten, totalRead, count, capacity)
    }

    /// Blocks while full; returns `false` if cancelled or failed.
    public func write(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var offset = 0
        let length = bytes.count
        guard length > 0, let base = bytes.baseAddress else { return true }

        condition.lock()
        defer { condition.unlock() }

        while offset < length {
            while count == capacity && terminalError == nil && !isEOF {
                condition.wait()
            }
            if terminalError != nil || isEOF {
                return false
            }

            let writable = min(length - offset, capacity - count)
            let firstChunk = min(writable, capacity - writeIndex)
            storage.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                memcpy(dstBase.advanced(by: writeIndex), base.advanced(by: offset), firstChunk)
                if writable > firstChunk {
                    memcpy(dstBase, base.advanced(by: offset + firstChunk), writable - firstChunk)
                }
            }

            writeIndex = (writeIndex + writable) % capacity
            count += writable
            totalWritten += Int64(writable)
            offset += writable
            condition.broadcast()
        }
        return true
    }

    /// Waits until either `targetBytes` are buffered or the producer hits EOF/error.
    public func waitForPrefill(targetBytes: Int) throws {
        let clamped = min(max(0, targetBytes), capacity)
        condition.lock()
        defer { condition.unlock() }

        while count < clamped && !isEOF && terminalError == nil {
            condition.wait()
        }
        if let err = terminalError {
            throw err
        }
    }

    /// Reads up to `maxLength` bytes into `destination`. Blocks until data is available or EOF.
    /// Returns `0` strictly on clean EOF.
    public func read(into destination: UnsafeMutablePointer<UInt8>, maxLength: Int) throws -> Int {
        guard maxLength > 0 else { return 0 }
        condition.lock()
        defer { condition.unlock() }

        while count == 0 && !isEOF && terminalError == nil {
            condition.wait()
        }
        if count == 0 {
            if let err = terminalError {
                throw err
            }
            return 0
        }

        let readable = min(maxLength, count)
        let firstChunk = min(readable, capacity - readIndex)
        storage.withUnsafeBufferPointer { src in
            guard let srcBase = src.baseAddress else { return }
            memcpy(destination, srcBase.advanced(by: readIndex), firstChunk)
            if readable > firstChunk {
                memcpy(destination.advanced(by: firstChunk), srcBase, readable - firstChunk)
            }
        }

        readIndex = (readIndex + readable) % capacity
        count -= readable
        totalRead += Int64(readable)
        condition.broadcast()
        return readable
    }

    /// Reads an exact count of bytes unless EOF is reached first (used for 2048/2352/65536 sector alignment).
    public func readExactly(into destination: UnsafeMutablePointer<UInt8>, count requested: Int) throws -> Int {
        var received = 0
        while received < requested {
            let n = try read(into: destination.advanced(by: received), maxLength: requested - received)
            if n == 0 { break }
            received += n
        }
        return received
    }

    public func finishWriting() {
        condition.lock()
        isEOF = true
        condition.broadcast()
        condition.unlock()
    }

    public func fail(with error: Error) {
        condition.lock()
        if terminalError == nil {
            terminalError = error
        }
        condition.broadcast()
        condition.unlock()
    }
}
