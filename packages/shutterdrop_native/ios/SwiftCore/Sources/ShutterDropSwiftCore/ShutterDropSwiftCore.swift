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
        validFix: Bool = true,
        satellites: UInt8 = 4
    ) -> Data {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: utcDate)

        let safeLat = latitude.isFinite ? max(-90.0, min(90.0, latitude)) : 0.0
        let safeLon = longitude.isFinite ? max(-180.0, min(180.0, longitude)) : 0.0
        let safeAlt = altitudeMeters.isFinite ? max(-65535.0, min(65535.0, altitudeMeters)) : 0.0

        // Total ten-thousandths of a minute (1 deg = 600,000 units) avoids submin == 100 overflow.
        let latUnits = max(0, min(90 * 600_000, Int((abs(safeLat) * 600_000.0).rounded())))
        let latDeg = UInt8(latUnits / 600_000)
        let latRem = latUnits % 600_000
        let latMin = UInt8(latRem / 10_000)
        let latFrac = latRem % 10_000
        let latSub1 = UInt8(latFrac / 100)
        let latSub2 = UInt8(latFrac % 100)

        let lonUnits = max(0, min(180 * 600_000, Int((abs(safeLon) * 600_000.0).rounded())))
        let lonDeg = UInt8(lonUnits / 600_000)
        let lonRem = lonUnits % 600_000
        let lonMin = UInt8(lonRem / 10_000)
        let lonFrac = lonRem % 10_000
        let lonSub1 = UInt8(lonFrac / 100)
        let lonSub2 = UInt8(lonFrac % 100)

        let absAlt = UInt16(max(0, min(65535, Int(abs(safeAlt).rounded()))))
        let year = UInt16(comps.year ?? 2026)
        let centisec = UInt8(max(0, min(99, (comps.nanosecond ?? 0) / 10_000_000)))

        var bytes = [UInt8](repeating: 0, count: 41)
        // [0..1] Header flags 0x007F LE
        bytes[0] = 0x7F
        bytes[1] = 0x00
        // [2..6] Latitude
        bytes[2] = safeLat >= 0 ? UInt8(ascii: "N") : UInt8(ascii: "S")
        bytes[3] = latDeg
        bytes[4] = latMin
        bytes[5] = latSub1
        bytes[6] = latSub2
        // [7..11] Longitude
        bytes[7] = safeLon >= 0 ? UInt8(ascii: "E") : UInt8(ascii: "W")
        bytes[8] = lonDeg
        bytes[9] = lonMin
        bytes[10] = lonSub1
        bytes[11] = lonSub2
        // [12] Satellites
        bytes[12] = min(100, satellites)
        // [13..15] Altitude ref ('P'/'M') + uint16 LE absolute meters
        bytes[13] = safeAlt >= 0 ? UInt8(ascii: "P") : UInt8(ascii: "M")
        bytes[14] = UInt8(absAlt & 0xFF)
        bytes[15] = UInt8((absAlt >> 8) & 0xFF)
        // [16..22] Embedded 7-byte UTC time
        bytes[16] = UInt8(year & 0xFF)
        bytes[17] = UInt8((year >> 8) & 0xFF)
        bytes[18] = UInt8(comps.month ?? 1)
        bytes[19] = UInt8(comps.day ?? 1)
        bytes[20] = UInt8(comps.hour ?? 0)
        bytes[21] = UInt8(comps.minute ?? 0)
        bytes[22] = UInt8(comps.second ?? 0)
        // [23] Centiseconds
        bytes[23] = centisec
        // [24] Valid flag
        bytes[24] = validFix ? 0x01 : 0x00
        // [25..30] ASCII "WGS-84"
        let datum = Array("WGS-84".utf8)
        for i in 0..<datum.count {
            bytes[25 + i] = datum[i]
        }
        return Data(bytes)
    }
}
