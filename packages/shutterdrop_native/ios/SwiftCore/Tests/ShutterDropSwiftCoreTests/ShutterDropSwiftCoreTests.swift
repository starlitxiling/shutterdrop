import XCTest
@testable import ShutterDropSwiftCore

final class ShutterDropSwiftCoreTests: XCTestCase {
    func testMultiBrandFormatInference() {
        XCTAssertEqual(ShutterDropSwiftCodec.inferPtpFormatCode(filename: "B000101.3FR"), 0x3800)
        XCTAssertEqual(ShutterDropSwiftCodec.inferPtpFormatCode(filename: "DSC08812.ARW"), 0x3800)
        XCTAssertEqual(ShutterDropSwiftCodec.inferPtpFormatCode(filename: "DSC_0401.NEF"), 0x3800)
        XCTAssertEqual(ShutterDropSwiftCodec.inferPtpFormatCode(filename: "IMG_2091.CR3"), 0xB108)
        XCTAssertEqual(ShutterDropSwiftCodec.inferPtpFormatCode(filename: "DSCF3104.RAF"), 0xB101)
        XCTAssertEqual(ShutterDropSwiftCodec.inferPtpFormatCode(filename: "DSC_0401.JPG"), 0x3801)
        XCTAssertEqual(ShutterDropSwiftCodec.inferPtpFormatCode(filename: "CLIP.MP4"), 0xB982)
    }

    func testTimePayloadLayout() {
        let data = ShutterDropSwiftCodec.encodeTimePayload(
            year: 2026,
            month: 11,
            day: 30,
            hour: 15,
            minute: 30,
            second: 0,
            utcOffsetMinutes: 480,
            dst: false
        )
        XCTAssertEqual(data.count, 10)
        XCTAssertEqual(UInt16(data[0]) | (UInt16(data[1]) << 8), 2026)
        XCTAssertEqual(data[4], 7)
        XCTAssertEqual(data[5], 30)
        XCTAssertEqual(data[7], 0)
        XCTAssertEqual(data[8], 8)
        XCTAssertEqual(data[9], 0)
    }

    func testGeoPayloadLayout() {
        let utc = Date(timeIntervalSince1970: 1795833000)
        let data = ShutterDropSwiftCodec.encodeGeoPayload(
            latitude: 35.6895,
            longitude: 139.6917,
            altitudeMeters: 42.3,
            utcDate: utc
        )
        XCTAssertEqual(data.count, 41)
        XCTAssertEqual(data[0], 0x7F)
        XCTAssertEqual(data[1], 0x00)
        XCTAssertEqual(data[2], UInt8(ascii: "N"))
        XCTAssertEqual(data[3], 35)
        XCTAssertEqual(data[7], UInt8(ascii: "E"))
        XCTAssertEqual(data[8], 139)
        XCTAssertEqual(data[13], UInt8(ascii: "P"))
        XCTAssertEqual(UInt16(data[14]) | (UInt16(data[15]) << 8), 42)
        XCTAssertEqual(data[24], 0x01)
        XCTAssertEqual(String(data: data.subdata(in: 25..<31), encoding: .ascii), "WGS-84")

        // Carry boundary: 35.9999999 must roll cleanly to 36 deg 0 min 00.00 (never submin=100)
        let carry = ShutterDropSwiftCodec.encodeGeoPayload(
            latitude: 35.9999999,
            longitude: -179.9999999,
            altitudeMeters: -15.4,
            utcDate: utc
        )
        XCTAssertEqual(carry[3], 36)
        XCTAssertEqual(carry[4], 0)
        XCTAssertEqual(carry[5], 0)
        XCTAssertEqual(carry[6], 0)
        XCTAssertEqual(carry[7], UInt8(ascii: "W"))
        XCTAssertEqual(carry[8], 180)
        XCTAssertEqual(carry[13], UInt8(ascii: "M"))
        XCTAssertEqual(UInt16(carry[14]) | (UInt16(carry[15]) << 8), 15)
    }
}
