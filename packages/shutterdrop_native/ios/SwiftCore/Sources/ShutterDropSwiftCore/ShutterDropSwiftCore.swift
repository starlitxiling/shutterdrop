import Foundation

/// Pure-Swift multi-brand PTP format inference and Nikon BLE GATT helpers.
public enum ShutterDropSwiftCodec {
    public static let nikonServiceUuid = "0000de00-3dd4-4255-8d62-6dc7b9bd5561"
    public static let timeCharacteristicUuid = "00002006-3dd4-4255-8d62-6dc7b9bd5561"
    public static let geoCharacteristicUuid = "00002007-3dd4-4255-8d62-6dc7b9bd5561"

    public static func inferPtpFormatCode(filename: String) -> UInt16 {
        let lower = filename.lowercased()
        if lower.hasSuffix(".3fr") || lower.hasSuffix(".fff") ||
            lower.hasSuffix(".arw") || lower.hasSuffix(".nef") || lower.hasSuffix(".nrw") {
            return 0x3800
        }
        if lower.hasSuffix(".cr3") { return 0xB108 }
        if lower.hasSuffix(".raf") { return 0xB101 }
        if lower.hasSuffix(".mov") { return 0x300D }
        if lower.hasSuffix(".mp4") { return 0xB982 }
        return 0x3801
    }

    public static func encodeTimePayload(
        year: UInt16,
        month: UInt8,
        day: UInt8,
        hour: UInt8,
        minute: UInt8,
        second: UInt8,
        utcOffsetMinutes: Int,
        dst: Bool
    ) -> Data {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let localAsUtc = cal.date(from: DateComponents(
            year: Int(year),
            month: Int(month),
            day: Int(day),
            hour: Int(hour),
            minute: Int(minute),
            second: Int(second)
        )) ?? Date(timeIntervalSince1970: 0)
        let utcDate = localAsUtc.addingTimeInterval(TimeInterval(-utcOffsetMinutes * 60))
        let utcComps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: utcDate)
        let utcYear = UInt16(utcComps.year ?? Int(year))

        let clampedMinutes = max(-720, min(840, utcOffsetMinutes))
        let dstCode: UInt8 = dst ? 0x04 : 0x00
        let standardMinutes = dst ? (clampedMinutes - 60) : clampedMinutes

        var bytes = [UInt8](repeating: 0, count: 10)
        bytes[0] = UInt8(utcYear & 0xFF)
        bytes[1] = UInt8((utcYear >> 8) & 0xFF)
        bytes[2] = UInt8(utcComps.month ?? Int(month))
        bytes[3] = UInt8(utcComps.day ?? Int(day))
        bytes[4] = UInt8(utcComps.hour ?? Int(hour))
        bytes[5] = UInt8(utcComps.minute ?? Int(minute))
        bytes[6] = UInt8(utcComps.second ?? Int(second))
        bytes[7] = dstCode
        bytes[8] = UInt8(bitPattern: Int8(max(-12, min(14, standardMinutes / 60))))
        bytes[9] = UInt8(abs(standardMinutes) % 60)
        return Data(bytes)
    }

    public static func encodeGeoPayload(
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double,
        utcDate: Date,
        validFix: Bool = true
    ) -> Data {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: utcDate)

        let latAbs = abs(latitude)
        let latDeg = UInt8(min(90, Int(floor(latAbs))))
        let latMinTotal = (latAbs - Double(latDeg)) * 60.0
        let latMin = UInt8(min(59, Int(floor(latMinTotal))))
        let latFrac = UInt16(min(9999, max(0, Int(((latMinTotal - Double(latMin)) * 10000.0).rounded()))))

        let lonAbs = abs(longitude)
        let lonDeg = UInt8(min(180, Int(floor(lonAbs))))
        let lonMinTotal = (lonAbs - Double(lonDeg)) * 60.0
        let lonMin = UInt8(min(59, Int(floor(lonMinTotal))))
        let lonFrac = UInt16(min(9999, max(0, Int(((lonMinTotal - Double(lonMin)) * 10000.0).rounded()))))

        let altDeci = Int32((altitudeMeters * 10.0).rounded())
        let year = UInt16(comps.year ?? 2026)

        var bytes = [UInt8](repeating: 0, count: 26)
        bytes[0] = validFix ? 1 : 0
        bytes[1] = latitude >= 0 ? UInt8(ascii: "N") : UInt8(ascii: "S")
        bytes[2] = latDeg
        bytes[3] = latMin
        bytes[4] = UInt8(latFrac & 0xFF)
        bytes[5] = UInt8((latFrac >> 8) & 0xFF)
        bytes[6] = longitude >= 0 ? UInt8(ascii: "E") : UInt8(ascii: "W")
        bytes[7] = lonDeg
        bytes[8] = lonMin
        bytes[9] = UInt8(lonFrac & 0xFF)
        bytes[10] = UInt8((lonFrac >> 8) & 0xFF)

        let altBits = UInt32(bitPattern: altDeci)
        bytes[11] = UInt8(altBits & 0xFF)
        bytes[12] = UInt8((altBits >> 8) & 0xFF)
        bytes[13] = UInt8((altBits >> 16) & 0xFF)
        bytes[14] = UInt8((altBits >> 24) & 0xFF)

        bytes[15] = UInt8(year & 0xFF)
        bytes[16] = UInt8((year >> 8) & 0xFF)
        bytes[17] = UInt8(comps.month ?? 1)
        bytes[18] = UInt8(comps.day ?? 1)
        bytes[19] = UInt8(comps.hour ?? 0)
        bytes[20] = UInt8(comps.minute ?? 0)
        bytes[21] = UInt8(comps.second ?? 0)
        bytes[22] = 1
        return Data(bytes)
    }
}
