import Foundation

public enum PLYFormat: String, Sendable, Equatable {
    case ascii
    case binaryLittleEndian
}

public enum PointCloudPLYError: Error, Equatable, Sendable {
    case missingHeader
    case unsupportedFormat(String)
    case missingPosition
    case truncated
    case malformed
}

/// Coloured point cloud as a Stanford PLY with `x y z red green blue`.
public enum PointCloudPLY {
    public static func encode(
        _ cloud: ColoredPointCloud,
        format: PLYFormat = .binaryLittleEndian
    ) -> Data {
        switch format {
        case .ascii:
            return encodeASCII(cloud)
        case .binaryLittleEndian:
            return encodeBinary(cloud)
        }
    }

    public static func decode(_ data: Data) throws -> ColoredPointCloud {
        guard let headerEnd = headerTerminator(in: data) else {
            throw PointCloudPLYError.missingHeader
        }
        let headerBytes = data.prefix(headerEnd.headerLength)
        guard let headerText = String(data: headerBytes, encoding: .ascii) ?? String(data: headerBytes, encoding: .utf8) else {
            throw PointCloudPLYError.malformed
        }
        let header = try parseHeader(headerText)
        let body = data.dropFirst(headerEnd.bodyStart)
        switch header.format {
        case .ascii:
            return try decodeASCII(Data(body), header: header)
        case .binaryLittleEndian:
            return try decodeBinary(Data(body), header: header)
        }
    }

    private struct Header {
        var format: PLYFormat
        var count: Int
        var properties: [Property]
        var stride: Int
    }

    private struct Property {
        var name: String
        var kind: ScalarKind
    }

    private enum ScalarKind {
        case int8
        case uint8
        case int16
        case uint16
        case int32
        case uint32
        case float32
        case float64

        var size: Int {
            switch self {
            case .int8, .uint8: return 1
            case .int16, .uint16: return 2
            case .int32, .uint32, .float32: return 4
            case .float64: return 8
            }
        }
    }

    private static func encodeASCII(_ cloud: ColoredPointCloud) -> Data {
        var text = headerText(count: cloud.points.count, format: .ascii)
        for point in cloud.points {
            text += String(
                format: "%.6f %.6f %.6f %d %d %d\n",
                point.position.x,
                point.position.y,
                point.position.z,
                Int(point.color.red),
                Int(point.color.green),
                Int(point.color.blue)
            )
        }
        return Data(text.utf8)
    }

    private static func encodeBinary(_ cloud: ColoredPointCloud) -> Data {
        var data = Data(headerText(count: cloud.points.count, format: .binaryLittleEndian).utf8)
        data.reserveCapacity(data.count + cloud.points.count * 15)
        for point in cloud.points {
            appendFloat32(point.position.x, to: &data)
            appendFloat32(point.position.y, to: &data)
            appendFloat32(point.position.z, to: &data)
            data.append(point.color.red)
            data.append(point.color.green)
            data.append(point.color.blue)
        }
        return data
    }

    private static func headerText(count: Int, format: PLYFormat) -> String {
        let formatLine = format == .ascii ? "format ascii 1.0" : "format binary_little_endian 1.0"
        return """
        ply
        \(formatLine)
        comment Home Scanner coloured LiDAR point cloud
        element vertex \(count)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header

        """
    }

    private static func appendFloat32(_ value: Double, to data: inout Data) {
        var bits = Float(value).bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    private struct HeaderCut {
        var headerLength: Int
        var bodyStart: Int
    }

    private static func headerTerminator(in data: Data) -> HeaderCut? {
        let token = Data("end_header".utf8)
        guard let range = data.range(of: token) else { return nil }
        var index = range.upperBound
        if index < data.count, data[index] == 13 { index += 1 }
        if index < data.count, data[index] == 10 { index += 1 }
        return HeaderCut(headerLength: range.lowerBound, bodyStart: index)
    }

    private static func parseHeader(_ text: String) throws -> Header {
        let lines = text.split(whereSeparator: \.isNewline).map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let comment = trimmed.range(of: "comment") {
                if trimmed[..<comment.lowerBound].trimmingCharacters(in: .whitespaces).isEmpty {
                    return ""
                }
            }
            return trimmed
        }.filter { !$0.isEmpty && !$0.hasPrefix("comment") && !$0.hasPrefix("obj_info") }

        guard lines.first?.lowercased() == "ply" else {
            throw PointCloudPLYError.malformed
        }
        var format: PLYFormat?
        var count: Int?
        var properties: [Property] = []
        var inVertex = false
        for line in lines.dropFirst() {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let keyword = parts.first?.lowercased() else { continue }
            if keyword == "format", parts.count >= 2 {
                switch parts[1].lowercased() {
                case "ascii":
                    format = .ascii
                case "binary_little_endian":
                    format = .binaryLittleEndian
                default:
                    throw PointCloudPLYError.unsupportedFormat(parts[1])
                }
            } else if keyword == "element" {
                inVertex = parts.count >= 2 && parts[1].lowercased() == "vertex"
                if inVertex {
                    count = parts.count >= 3 ? Int(parts[2]) : nil
                    properties = []
                }
            } else if keyword == "property", inVertex {
                if parts.count >= 2, parts[1].lowercased() == "list" {
                    throw PointCloudPLYError.unsupportedFormat("list")
                }
                guard parts.count >= 3, let kind = scalarKind(parts[parts.count - 2]) else {
                    throw PointCloudPLYError.malformed
                }
                properties.append(Property(name: parts[parts.count - 1].lowercased(), kind: kind))
            }
        }
        guard let format, let count, count >= 0 else {
            throw PointCloudPLYError.malformed
        }
        let names = Set(properties.map(\.name))
        guard names.contains("x"), names.contains("y"), names.contains("z") else {
            throw PointCloudPLYError.missingPosition
        }
        let stride = properties.reduce(0) { $0 + $1.kind.size }
        guard stride > 0 || count == 0 else {
            throw PointCloudPLYError.malformed
        }
        return Header(format: format, count: count, properties: properties, stride: stride)
    }

    private static func scalarKind(_ name: String) -> ScalarKind? {
        switch name.lowercased() {
        case "char", "int8": return .int8
        case "uchar", "uint8": return .uint8
        case "short", "int16": return .int16
        case "ushort", "uint16": return .uint16
        case "int", "int32": return .int32
        case "uint", "uint32": return .uint32
        case "float", "float32": return .float32
        case "double", "float64": return .float64
        default: return nil
        }
    }

    private static func decodeASCII(_ data: Data, header: Header) throws -> ColoredPointCloud {
        guard header.count > 0 else { return .empty }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw PointCloudPLYError.malformed
        }
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.isEmpty }
        guard lines.count >= header.count else { throw PointCloudPLYError.truncated }
        var points: [ColoredPoint] = []
        points.reserveCapacity(header.count)
        for line in lines.prefix(header.count) {
            let columns = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard columns.count >= header.properties.count else { throw PointCloudPLYError.malformed }
            points.append(try point(from: columns, properties: header.properties))
        }
        return ColoredPointCloud(points: points)
    }

    private static func point(from columns: [String], properties: [Property]) throws -> ColoredPoint {
        var x: Double?
        var y: Double?
        var z: Double?
        var red: UInt8 = 180
        var green: UInt8 = 180
        var blue: UInt8 = 180
        for (index, property) in properties.enumerated() {
            guard let value = Double(columns[index]) else { throw PointCloudPLYError.malformed }
            switch property.name {
            case "x": x = value
            case "y": y = value
            case "z": z = value
            case "red", "r": red = byte(value)
            case "green", "g": green = byte(value)
            case "blue", "b": blue = byte(value)
            default: break
            }
        }
        guard let x, let y, let z else { throw PointCloudPLYError.missingPosition }
        return ColoredPoint(
            position: Vec3(x: x, y: y, z: z),
            color: PointColor(red: red, green: green, blue: blue)
        )
    }

    private static func decodeBinary(_ data: Data, header: Header) throws -> ColoredPointCloud {
        guard header.count > 0 else { return .empty }
        let needed = header.count * header.stride
        guard data.count >= needed else { throw PointCloudPLYError.truncated }
        var points: [ColoredPoint] = []
        points.reserveCapacity(header.count)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { throw PointCloudPLYError.truncated }
            for index in 0..<header.count {
                let start = base.advanced(by: index * header.stride)
                points.append(try binaryPoint(at: start, properties: header.properties))
            }
        }
        return ColoredPointCloud(points: points)
    }

    private static func binaryPoint(
        at start: UnsafeRawPointer,
        properties: [Property]
    ) throws -> ColoredPoint {
        var cursor = start
        var x: Double?
        var y: Double?
        var z: Double?
        var red: UInt8 = 180
        var green: UInt8 = 180
        var blue: UInt8 = 180
        for property in properties {
            let value = readScalar(at: cursor, kind: property.kind)
            cursor = cursor.advanced(by: property.kind.size)
            switch property.name {
            case "x": x = value
            case "y": y = value
            case "z": z = value
            case "red", "r": red = byte(value)
            case "green", "g": green = byte(value)
            case "blue", "b": blue = byte(value)
            default: break
            }
        }
        guard let x, let y, let z else { throw PointCloudPLYError.missingPosition }
        return ColoredPoint(
            position: Vec3(x: x, y: y, z: z),
            color: PointColor(red: red, green: green, blue: blue)
        )
    }

    /// PLY records are packed, so a 15-byte vertex is not 4-byte aligned.
    private static func readScalar(at pointer: UnsafeRawPointer, kind: ScalarKind) -> Double {
        let bytes = UnsafeBufferPointer(start: pointer.assumingMemoryBound(to: UInt8.self), count: kind.size)
        switch kind {
        case .int8:
            return Double(Int8(bitPattern: bytes[0]))
        case .uint8:
            return Double(bytes[0])
        case .int16:
            return Double(Int16(bitPattern: UInt16(bytes[0]) | UInt16(bytes[1]) << 8))
        case .uint16:
            return Double(UInt16(bytes[0]) | UInt16(bytes[1]) << 8)
        case .int32:
            return Double(Int32(bitPattern: littleEndian32(bytes)))
        case .uint32:
            return Double(littleEndian32(bytes))
        case .float32:
            return Double(Float(bitPattern: littleEndian32(bytes)))
        case .float64:
            var bits: UInt64 = 0
            for index in 0..<8 {
                bits |= UInt64(bytes[index]) << (8 * index)
            }
            return Double(bitPattern: bits)
        }
    }

    private static func littleEndian32(_ bytes: UnsafeBufferPointer<UInt8>) -> UInt32 {
        UInt32(bytes[0])
            | UInt32(bytes[1]) << 8
            | UInt32(bytes[2]) << 16
            | UInt32(bytes[3]) << 24
    }

    private static func byte(_ value: Double) -> UInt8 {
        let rounded = value.rounded()
        if rounded <= 0 { return 0 }
        if rounded >= 255 { return 255 }
        return UInt8(rounded)
    }
}
