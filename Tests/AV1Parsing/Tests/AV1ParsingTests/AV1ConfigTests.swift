import AV1Config
import XCTest

private struct Golden {
    let name: String
    let input: [UInt8]
    // nil when FFmpeg's CBS parser rejected the input (the app then gave up).
    let cbs: (cp: Int, tc: Int, mc: Int, range: Int, csp: Int, bitDepth: Int)?
    // nil when ff_isom_write_av1c rejected the input.
    let av1c: [UInt8]?
}

private func hexBytes(_ s: Substring) -> [UInt8] {
    if s == "-" { return [] }
    var out = [UInt8](), i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

private func loadGolden() throws -> [Golden] {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "ffmpeg-golden", withExtension: "txt"))
    return try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap { line in
        if line.hasPrefix("#") { return nil }
        let f = line.split(separator: " ")
        var i = 2
        var cbsFields: (Int, Int, Int, Int, Int, Int)? = nil
        if f[i] == "cbs=0" {
            let v = f[(i + 1)...(i + 6)].map { Int($0)! }
            cbsFields = (v[0], v[1], v[2], v[3], v[4], v[5])
            i += 7
        } else {
            i += 1
        }
        let av1c: [UInt8]? = f[i] == "av1c=0" ? hexBytes(f[i + 1]) : nil
        return Golden(name: String(f[0]), input: hexBytes(f[1]),
                      cbs: cbsFields.map { (cp: $0.0, tc: $0.1, mc: $0.2, range: $0.3, csp: $0.4, bitDepth: $0.5) },
                      av1c: av1c)
    }
}

private func parse(_ input: [UInt8]) -> (AV1SequenceInfo, [UInt8])? {
    var info = AV1SequenceInfo()
    var out = [UInt8](repeating: 0, count: input.count + 4)
    var outLength = 0
    let rc = input.withUnsafeBufferPointer { inBuf in
        out.withUnsafeMutableBufferPointer { outBuf in
            AV1ParseSequence(inBuf.baseAddress, inBuf.count, &info, outBuf.baseAddress, &outLength)
        }
    }
    return rc == 0 ? (info, Array(out[0..<outLength])) : nil
}

final class AV1ConfigTests: XCTestCase {
    // Every input FFmpeg accepted (as the app used it: CBS first, then av1C)
    // must give the same color fields, bit depth and av1C bytes.
    func testMatchesFFmpeg() throws {
        let golden = try loadGolden()
        XCTAssertGreaterThan(golden.count, 600)
        var compared = 0
        for g in golden {
            guard let cbs = g.cbs, let expectedAv1c = g.av1c else { continue }
            guard let (info, av1c) = parse(g.input) else {
                XCTFail("\(g.name): FFmpeg accepted it, we rejected it")
                continue
            }
            compared += 1
            XCTAssertEqual(Int(info.colorPrimaries), cbs.cp, g.name)
            XCTAssertEqual(Int(info.transferCharacteristics), cbs.tc, g.name)
            XCTAssertEqual(Int(info.matrixCoefficients), cbs.mc, g.name)
            XCTAssertEqual(Int(info.colorRange), cbs.range, g.name)
            XCTAssertEqual(Int(info.chromaSamplePosition), cbs.csp, g.name)
            XCTAssertEqual(Int(info.bitDepth), cbs.bitDepth, g.name)
            XCTAssertEqual(av1c, expectedAv1c, g.name)
        }
        XCTAssertGreaterThan(compared, 400)
    }

    // Inputs whose av1C FFmpeg refused (two sequence headers, bad OBUs, no
    // sequence header) must be refused here too.
    func testRejectsWhatFFmpegCouldNotWrite() throws {
        for g in try loadGolden() where g.av1c == nil {
            XCTAssertNil(parse(g.input), g.name)
        }
    }

    func testKnownStreams() throws {
        let golden = Dictionary(uniqueKeysWithValues: try loadGolden().map { ($0.name, $0) })
        let hdr = try XCTUnwrap(parse(try XCTUnwrap(golden["hdr_pq_meta"]).input))
        XCTAssertEqual(hdr.0.colorPrimaries, 9)          // BT.2020
        XCTAssertEqual(hdr.0.transferCharacteristics, 16) // PQ
        XCTAssertEqual(hdr.0.bitDepth, 10)
        XCTAssertEqual(hdr.0.maxFrameWidth, 1920)
        XCTAssertEqual(hdr.0.maxFrameHeight, 1080)
        let srgb = try XCTUnwrap(parse(try XCTUnwrap(golden["srgb_identity"]).input))
        XCTAssertEqual(srgb.0.colorRange, 1)  // sRGB is always full range
    }

    // Host data is untrusted: random and cut-short input must never crash or
    // write past the av1C buffer.
    func testRandomInputDoesNotCrash() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200_000 {
            let n = Int.random(in: 0...48, using: &rng)
            var bytes = (0..<n).map { _ in UInt8.random(in: 0...255, using: &rng) }
            if n > 0, Bool.random(using: &rng) { bytes[0] = 0x0a }  // often start with a sequence header OBU
            if let (_, av1c) = parse(bytes) {
                XCTAssertLessThanOrEqual(av1c.count, n + 4)
            }
        }
    }
}
