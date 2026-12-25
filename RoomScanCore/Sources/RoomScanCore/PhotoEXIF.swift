import Foundation

/// GPS and camera fields read from a JPEG's EXIF and, when present, DJI-style XMP.
public struct PhotoMetadata: Equatable, Sendable {
    public var latitude: Double?
    public var longitude: Double?
    public var altitudeMeters: Double?
    /// GPSImgDirection, clockwise from north. Magnetic and true are not distinguished.
    public var headingDegrees: Double?
    /// Gimbal pitch when the file carries it. 0 is the horizon, negative looks down.
    public var pitchDegrees: Double?
    public var relativeAltitudeMeters: Double?
    public var focalLengthMillimeters: Double?
    public var focalLength35mm: Double?
    /// Gimbal yaw, preferred over the GPS direction for a hovering drone.
    public var gimbalYawDegrees: Double?

    public init(
        latitude: Double? = nil,
        longitude: Double? = nil,
        altitudeMeters: Double? = nil,
        headingDegrees: Double? = nil,
        pitchDegrees: Double? = nil,
        relativeAltitudeMeters: Double? = nil,
        focalLengthMillimeters: Double? = nil,
        focalLength35mm: Double? = nil,
        gimbalYawDegrees: Double? = nil
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeMeters = altitudeMeters
        self.headingDegrees = headingDegrees
        self.pitchDegrees = pitchDegrees
        self.relativeAltitudeMeters = relativeAltitudeMeters
        self.focalLengthMillimeters = focalLengthMillimeters
        self.focalLength35mm = focalLength35mm
        self.gimbalYawDegrees = gimbalYawDegrees
    }

    public var hasLocation: Bool {
        if let latitude, let longitude {
            return abs(latitude) <= 90 && abs(longitude) <= 180
        }
        return false
    }

    public var cameraHeading: Double? {
        gimbalYawDegrees ?? headingDegrees
    }

    /// True when the photo looks down enough to use as a ground underlay.
    public var looksDown: Bool {
        if let pitchDegrees { return pitchDegrees < -50 }
        return relativeAltitudeMeters != nil
    }
}

public enum PhotoEXIF {
    public static func read(_ data: Data) -> PhotoMetadata {
        var metadata = PhotoMetadata()
        if let exif = exifTIFF(data) {
            metadata = exif
        }
        if let pitch = firstNumber(in: data, keys: ["GimbalPitchDegree"]) {
            metadata.pitchDegrees = pitch
        }
        if let yaw = firstNumber(in: data, keys: ["GimbalYawDegree", "FlightYawDegree"]) {
            metadata.gimbalYawDegrees = yaw
        }
        if let relative = firstNumber(in: data, keys: ["RelativeAltitude"]) {
            metadata.relativeAltitudeMeters = relative
        }
        return metadata
    }

    private static func exifTIFF(_ data: Data) -> PhotoMetadata? {
        guard data.count > 4, data[0] == 0xFF, data[1] == 0xD8 else { return nil }
        var cursor = 2
        while cursor + 4 < data.count {
            if data[cursor] != 0xFF {
                cursor += 1
                continue
            }
            while cursor < data.count, data[cursor] == 0xFF { cursor += 1 }
            guard cursor < data.count else { break }
            let marker = data[cursor]
            cursor += 1
            if marker == 0xD9 || marker == 0xDA { break }
            if marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) { continue }
            guard cursor + 2 <= data.count else { break }
            let length = Int(readU16(data, cursor, .big))
            guard length >= 2, cursor + length <= data.count else { break }
            if marker == 0xE1 {
                let payload = cursor + 2
                let header = Data("Exif\0\0".utf8)
                if payload + header.count + 8 <= data.count, data[payload..<(payload + header.count)].elementsEqual(header) {
                    let tiff = payload + header.count
                    if let parsed = parseTIFF(data, tiffBase: tiff) {
                        return parsed
                    }
                }
            }
            cursor += length
        }
        return nil
    }

    private static func parseTIFF(_ data: Data, tiffBase: Int) -> PhotoMetadata? {
        guard tiffBase + 8 <= data.count else { return nil }
        let endian: Endian
        if data[tiffBase] == 0x49, data[tiffBase + 1] == 0x49 {
            endian = .little
        } else if data[tiffBase] == 0x4D, data[tiffBase + 1] == 0x4D {
            endian = .big
        } else {
            return nil
        }
        let first = Int(readU32(data, tiffBase + 4, endian))
        guard let root = readIFD(data, ifdOffset: tiffBase + first, endian: endian, base: tiffBase) else {
            return nil
        }
        var metadata = PhotoMetadata()
        if let gpsOffset = root.int(0x8825),
           let gps = readIFD(data, ifdOffset: tiffBase + gpsOffset, endian: endian, base: tiffBase) {
            metadata.latitude = coordinate(gps, valueTag: 2, refTag: 1, negative: "S")
            metadata.longitude = coordinate(gps, valueTag: 4, refTag: 3, negative: "W")
            if let altitude = gps.doubles(6).first {
                let below = gps.int(5) == 1
                metadata.altitudeMeters = below ? -altitude : altitude
            }
            if let direction = gps.doubles(17).first {
                metadata.headingDegrees = direction
            }
        }
        if let exifOffset = root.int(0x8769),
           let exif = readIFD(data, ifdOffset: tiffBase + exifOffset, endian: endian, base: tiffBase) {
            metadata.focalLengthMillimeters = exif.doubles(0x920A).first
            if let equivalent = exif.int(0xA405) {
                metadata.focalLength35mm = Double(equivalent)
            }
        }
        return metadata
    }

    private static func coordinate(_ directory: IFD, valueTag: Int, refTag: Int, negative: String) -> Double? {
        let parts = directory.doubles(valueTag)
        guard parts.count >= 3 else { return nil }
        let value = parts[0] + parts[1] / 60 + parts[2] / 3600
        let ref = directory.field(refTag)?.ascii ?? ""
        if ref.uppercased().hasPrefix(negative) { return -value }
        return value
    }

    private static func firstNumber(in data: Data, keys: [String]) -> Double? {
        for key in keys {
            guard let range = data.range(of: Data(key.utf8)) else { continue }
            var index = range.upperBound
            while index < data.count, [0x20, 0x3D, 0x22, 0x27, 0x3E].contains(data[index]) {
                index += 1
            }
            let start = index
            if index < data.count, data[index] == 0x2B || data[index] == 0x2D { index += 1 }
            var sawDigit = false
            while index < data.count {
                let byte = data[index]
                if byte >= 0x30 && byte <= 0x39 { sawDigit = true; index += 1; continue }
                if byte == 0x2E { index += 1; continue }
                break
            }
            guard sawDigit, let text = String(data: data[start..<index], encoding: .utf8), let value = Double(text) else {
                continue
            }
            return value
        }
        return nil
    }

    private enum Endian { case little, big }

    private struct IFDField {
        var type: Int
        var count: Int
        var payload: Data
        var ascii: String {
            String(data: payload.prefix { $0 != 0 }, encoding: .ascii) ?? ""
        }
    }

    private struct IFD {
        var fields: [Int: IFDField]
        var endian: Endian
        func field(_ tag: Int) -> IFDField? { fields[tag] }
        func int(_ tag: Int) -> Int? {
            guard let field = fields[tag] else { return nil }
            if field.type == 3, field.payload.count >= 2 {
                if endian == .little {
                    return Int(field.payload[0]) | Int(field.payload[1]) << 8
                }
                return Int(field.payload[1]) | Int(field.payload[0]) << 8
            }
            if field.type == 4, field.payload.count >= 4 {
                if endian == .little {
                    return Int(field.payload[0])
                        | Int(field.payload[1]) << 8
                        | Int(field.payload[2]) << 16
                        | Int(field.payload[3]) << 24
                }
                return Int(field.payload[3])
                    | Int(field.payload[2]) << 8
                    | Int(field.payload[1]) << 16
                    | Int(field.payload[0]) << 24
            }
            if field.type == 1, let first = field.payload.first { return Int(first) }
            return nil
        }

        func doubles(_ tag: Int) -> [Double] {
            guard let field = fields[tag] else { return [] }
            if field.type == 5 {
                var values: [Double] = []
                var cursor = 0
                while cursor + 8 <= field.payload.count {
                    let numerator = u32(field.payload, cursor)
                    let denominator = u32(field.payload, cursor + 4)
                    values.append(denominator == 0 ? 0 : Double(numerator) / Double(denominator))
                    cursor += 8
                }
                return values
            }
            if field.type == 10 {
                var values: [Double] = []
                var cursor = 0
                while cursor + 8 <= field.payload.count {
                    let numerator = Int32(bitPattern: u32(field.payload, cursor))
                    let denominator = Int32(bitPattern: u32(field.payload, cursor + 4))
                    values.append(denominator == 0 ? 0 : Double(numerator) / Double(denominator))
                    cursor += 8
                }
                return values
            }
            return []
        }

        private func u32(_ data: Data, _ offset: Int) -> UInt32 {
            UInt32(data[offset])
                | UInt32(data[offset + 1]) << 8
                | UInt32(data[offset + 2]) << 16
                | UInt32(data[offset + 3]) << 24
        }
    }

    private static func readIFD(_ data: Data, ifdOffset: Int, endian: Endian, base: Int) -> IFD? {
        guard ifdOffset + 2 <= data.count else { return nil }
        let count = Int(readU16(data, ifdOffset, endian))
        var fields: [Int: IFDField] = [:]
        for index in 0..<count {
            let entry = ifdOffset + 2 + index * 12
            guard entry + 12 <= data.count else { return nil }
            let tag = Int(readU16(data, entry, endian))
            let type = Int(readU16(data, entry + 2, endian))
            let valueCount = Int(readU32(data, entry + 4, endian))
            let unit = componentSize(type)
            let byteCount = unit * max(valueCount, 0)
            let payload: Data
            if byteCount <= 4 {
                payload = data.subdata(in: (entry + 8)..<(entry + 8 + min(byteCount, 4)))
            } else {
                let offset = base + Int(readU32(data, entry + 8, endian))
                guard offset >= 0, offset + byteCount <= data.count else { continue }
                payload = data.subdata(in: offset..<(offset + byteCount))
            }
            fields[tag] = IFDField(type: type, count: valueCount, payload: payload)
        }
        return IFD(fields: fields, endian: endian)
    }

    private static func componentSize(_ type: Int) -> Int {
        switch type {
        case 1, 2, 7: return 1
        case 3: return 2
        case 4, 9: return 4
        case 5, 10: return 8
        default: return 1
        }
    }

    private static func readU16(_ data: Data, _ offset: Int, _ endian: Endian) -> UInt16 {
        let a = UInt16(data[offset])
        let b = UInt16(data[offset + 1])
        return endian == .little ? a | b << 8 : b | a << 8
    }

    private static func readU32(_ data: Data, _ offset: Int, _ endian: Endian) -> UInt32 {
        let bytes = (0..<4).map { UInt32(data[offset + $0]) }
        if endian == .little {
            return bytes[0] | bytes[1] << 8 | bytes[2] << 16 | bytes[3] << 24
        }
        return bytes[3] | bytes[2] << 8 | bytes[1] << 16 | bytes[0] << 24
    }
}
