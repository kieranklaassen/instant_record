extension StreamClient {
    /// Normalizes SSE line endings (`\r\n`, `\r`, `\n`), strips at most one
    /// leading UTF-8 BOM at the start of the stream per the EventSource spec,
    /// and emits each non-empty event once its blank-line delimiter arrives.
    ///
    /// Enforces `maxFrameBytes` on the normalized frame buffer so malformed,
    /// stalled, or oversized frames throw `StreamError.frameTooLarge` instead
    /// of growing unboundedly, and releases excess backing storage after frames
    /// whose buffer exceeded `retainedCapacityLimit`. Trailing bytes without a
    /// closing blank line are dropped when the stream ends.
    struct FrameDecoder: Sendable {
        private enum BOMState: Sendable {
            case start
            case matchedEF
            case matchedEFBB
            case done
        }

        let maxFrameBytes: Int
        let retainedCapacityLimit: Int
        private var buffer: [UInt8] = []
        private var sawCR = false
        private var bomState: BOMState = .start

        init(
            maxFrameBytes: Int = StreamClient.defaultMaxFrameBytes,
            retainedCapacityLimit: Int = StreamClient.retainedBufferCapacityLimit
        ) {
            self.maxFrameBytes = maxFrameBytes > 0 ? maxFrameBytes : StreamClient.defaultMaxFrameBytes
            self.retainedCapacityLimit = max(0, retainedCapacityLimit)
        }

        var bufferCapacity: Int {
            buffer.capacity
        }

        mutating func append(_ byte: UInt8) throws -> String? {
            switch bomState {
            case .done:
                return try appendByte(byte)
            case .start:
                if byte == 0xEF {
                    bomState = .matchedEF
                    return nil
                }
                bomState = .done
                return try appendByte(byte)
            case .matchedEF:
                if byte == 0xBB {
                    bomState = .matchedEFBB
                    return nil
                }
                bomState = .done
                _ = try appendByte(0xEF)
                return try appendByte(byte)
            case .matchedEFBB:
                bomState = .done
                if byte == 0xBF {
                    return nil
                }
                _ = try appendByte(0xEF)
                _ = try appendByte(0xBB)
                return try appendByte(byte)
            }
        }

        private mutating func appendByte(_ byte: UInt8) throws -> String? {
            if byte == 10 {
                if sawCR {
                    sawCR = false
                    return nil
                }
                return try appendNewline()
            }
            if byte == 13 {
                sawCR = true
                return try appendNewline()
            }
            sawCR = false
            try appendBounded(byte)
            return nil
        }

        private mutating func appendNewline() throws -> String? {
            guard !buffer.isEmpty else { return nil }
            try appendBounded(10)
            guard buffer.count >= 2, buffer[buffer.count - 2] == 10 else { return nil }
            let frame = String(decoding: buffer, as: UTF8.self)
            let keepCapacity = buffer.capacity <= retainedCapacityLimit
            buffer.removeAll(keepingCapacity: keepCapacity)
            return frame
        }

        private mutating func appendBounded(_ byte: UInt8) throws {
            guard buffer.count < maxFrameBytes else {
                resetReleasingStorage()
                throw StreamError.frameTooLarge(limit: maxFrameBytes)
            }
            buffer.append(byte)
        }

        private mutating func resetReleasingStorage() {
            buffer.removeAll(keepingCapacity: false)
            sawCR = false
        }
    }
}
