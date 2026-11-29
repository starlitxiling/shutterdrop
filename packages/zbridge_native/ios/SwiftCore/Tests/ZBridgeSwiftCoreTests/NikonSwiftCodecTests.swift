import XCTest
@testable import ZBridgeSwiftCore

final class NikonSwiftCodecTests: XCTestCase {
    func testFormatInference() {
        XCTAssertEqual(NikonSwiftCodec.inferPtpFormatCode(filename: "DSC_0401.NEF"), 0x3800)
        XCTAssertEqual(NikonSwiftCodec.inferPtpFormatCode(filename: "DSC_0401.JPG"), 0x3801)
        XCTAssertEqual(NikonSwiftCodec.inferPtpFormatCode(filename: "DSC_0404.MOV"), 0x300D)
        XCTAssertEqual(NikonSwiftCodec.inferPtpFormatCode(filename: "CLIP.MP4"), 0xB982)
    }

    func testTimePayloadLayout() {
        let data = NikonSwiftCodec.encodeTimePayload(
            year: 2026,
            month: 11,
            day: 28,
            hour: 10,
            minute: 30,
            second: 45,
            utcOffsetMinutes: 480,
            dst: false
        )
        XCTAssertEqual(data.count, 10)
        XCTAssertEqual(UInt16(data[0]) | (UInt16(data[1]) << 8), 2026)
        XCTAssertEqual(data[2], 11)
        XCTAssertEqual(data[3], 28)
        XCTAssertEqual(data[7], 32) // +8h = 32 * 15min
    }

    func testGeoPayloadLayout() {
        let utc = Date(timeIntervalSince1970: 1795833000)
        let data = NikonSwiftCodec.encodeGeoPayload(
            latitude: 35.6895,
            longitude: 139.6917,
            altitudeMeters: 42.3,
            utcDate: utc
        )
        XCTAssertEqual(data.count, 26)
        XCTAssertEqual(data[0], 1)
        XCTAssertEqual(data[1], UInt8(ascii: "N"))
        XCTAssertEqual(data[2], 35)
        XCTAssertEqual(data[6], UInt8(ascii: "E"))
        XCTAssertEqual(data[7], 139)
    }
}
