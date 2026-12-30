import Foundation
#if canImport(zlib)
import zlib
#endif

public enum ZipReaderError: Error, Equatable, Sendable {
    case notZip
    case truncated
    case unsupportedMethod(UInt16)
    case inflateFailed
}

/// Reads a ZIP of stored or deflated files. Used for an OBJ package with its textures.
public enum ZipReader {
    public static func files(in data: Data) throws -> [(path: String, data: Data)] {
        guard data.count >= 22 else { throw ZipReaderError.notZip }
        guard let end = endOfCentralDirectory(in: data) else { throw ZipReaderError.notZip }
        var items: [(path: String, data: Data)] = []
        var cursor = end.centralOffset
        for _ in 0..<end.entryCount {
            guard cursor + 46 <= data.count else { throw ZipReaderError.truncated }
            guard u32(data, cursor) == 0x02014B50 else { throw ZipReaderError.notZip }
            let method = u16(data, cursor + 10)
            let compressed = Int(u32(data, cursor + 20))
            let uncompressed = Int(u32(data, cursor + 24))
            let nameLength = Int(u16(data, cursor + 28))
            let extraLength = Int(u16(data, cursor + 30))
            let commentLength = Int(u16(data, cursor + 32))
            let localOffset = Int(u32(data, cursor + 42))
            let nameStart = cursor + 46
            guard nameStart + nameLength <= data.count else { throw ZipReaderError.truncated }
            let path = String(decoding: data[nameStart..<(nameStart + nameLength)], as: UTF8.self)
            cursor = nameStart + nameLength + extraLength + commentLength
            if path.hasSuffix("/") { continue }
            let payload = try extract(
                data,
                localOffset: localOffset,
                method: method,
                compressed: compressed,
                uncompressed: uncompressed
            )
            items.append((path.replacingOccurrences(of: "\\", with: "/"), payload))
        }
        return items
    }

    public static func looksLikeZip(_ data: Data) -> Bool {
        data.count >= 4 && data[0] == 0x50 && data[1] == 0x4B
    }

    private static func extract(
        _ data: Data,
        localOffset: Int,
        method: UInt16,
        compressed: Int,
        uncompressed: Int
    ) throws -> Data {
        guard localOffset + 30 <= data.count else { throw ZipReaderError.truncated }
        guard u32(data, localOffset) == 0x04034B50 else { throw ZipReaderError.notZip }
        let nameLength = Int(u16(data, localOffset + 26))
        let extraLength = Int(u16(data, localOffset + 28))
        let start = localOffset + 30 + nameLength + extraLength
        guard start + compressed <= data.count else { throw ZipReaderError.truncated }
        let slice = data.subdata(in: start..<(start + compressed))
        switch method {
        case 0:
            return slice
        case 8:
            return try inflate(slice, expected: uncompressed)
        default:
            throw ZipReaderError.unsupportedMethod(method)
        }
    }

    private static func inflate(_ data: Data, expected: Int) throws -> Data {
        #if canImport(zlib)
        if data.isEmpty { return Data() }
        var stream = z_stream()
        var status = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard status == Z_OK else { throw ZipReaderError.inflateFailed }
        defer { inflateEnd(&stream) }
        var output = Data(count: max(expected, data.count * 2 + 64))
        let produced: Int = try data.withUnsafeBytes { source in
            guard let src = source.bindMemory(to: Bytef.self).baseAddress else {
                throw ZipReaderError.inflateFailed
            }
            stream.next_in = UnsafeMutablePointer(mutating: src)
            stream.avail_in = uInt(data.count)
            var total = 0
            while true {
                if total == output.count {
                    output.count += max(output.count / 2, 64)
                }
                let written: Int = try output.withUnsafeMutableBytes { destination in
                    guard let dst = destination.bindMemory(to: Bytef.self).baseAddress else {
                        throw ZipReaderError.inflateFailed
                    }
                    stream.next_out = dst.advanced(by: total)
                    stream.avail_out = uInt(destination.count - total)
                    status = zlib.inflate(&stream, Z_NO_FLUSH)
                    let made = destination.count - total - Int(stream.avail_out)
                    if status == Z_STREAM_END || status == Z_OK {
                        return made
                    }
                    throw ZipReaderError.inflateFailed
                }
                total += written
                if status == Z_STREAM_END { return total }
                if written == 0 && stream.avail_in == 0 { throw ZipReaderError.inflateFailed }
            }
        }
        output.count = produced
        return output
        #else
        throw ZipReaderError.inflateFailed
        #endif
    }

    private struct EndRecord {
        var entryCount: Int
        var centralOffset: Int
    }

    private static func endOfCentralDirectory(in data: Data) -> EndRecord? {
        let minimum = 22
        let maxComment = min(data.count - minimum, 0xFFFF)
        var index = data.count - minimum
        let stop = data.count - minimum - maxComment
        while index >= stop && index >= 0 {
            if u32(data, index) == 0x06054B50 {
                return EndRecord(
                    entryCount: Int(u16(data, index + 10)),
                    centralOffset: Int(u32(data, index + 16))
                )
            }
            index -= 1
        }
        return nil
    }

    private static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16
            | UInt32(data[offset + 3]) << 24
    }
}
