import XCTest

@testable import KCompression

/// Byte-exact parity of the yzip image codec against the platform's private
/// `yzip_*` exports, reached with dlopen/dlsym.
final class YZipParityTests: XCTestCase {
    typealias CreateFn = @convention(c) (UInt32, UInt32, UInt32, UInt32) -> UnsafeMutableRawPointer?
    typealias CodecCreateFn = @convention(c) (UInt32) -> UnsafeMutableRawPointer?
    typealias SetDataFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int) -> Int32
    typealias CodeFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int) -> Int
    typealias DescriptorFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Int32
    typealias PlaneDescriptorFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UnsafeMutableRawPointer) -> Int32
    typealias SizeFn = @convention(c) (UnsafeMutableRawPointer) -> Int
    typealias DestroyFn = @convention(c) (UnsafeMutableRawPointer) -> Void

    struct Platform {
        let create: CreateFn
        let codecCreate: CodecCreateFn
        let setData: SetDataFn
        let encode: CodeFn
        let decode: CodeFn
        let descriptor: DescriptorFn
        let planeDescriptor: PlaneDescriptorFn
        let maxPayload: SizeFn
        let destroy: DestroyFn
        let codecDestroy: DestroyFn
    }

    var platform: Platform!

    override func setUpWithError() throws {
        guard let handle = dlopen("/usr/lib/libcompression.dylib", RTLD_NOW) else {
            throw XCTSkip("libcompression unavailable")
        }
        func symbol<T>(_ name: String, _: T.Type) throws -> T {
            guard let pointer = dlsym(handle, name) else { throw XCTSkip("\(name) unavailable") }
            return unsafeBitCast(pointer, to: T.self)
        }
        platform = Platform(
            create: try symbol("yzip_image_create", CreateFn.self),
            codecCreate: try symbol("yzip_codec_create", CodecCreateFn.self),
            setData: try symbol("yzip_image_set_data", SetDataFn.self),
            encode: try symbol("yzip_image_encode", CodeFn.self),
            decode: try symbol("yzip_image_decode", CodeFn.self),
            descriptor: try symbol("yzip_image_get_descriptor", DescriptorFn.self),
            planeDescriptor: try symbol("yzip_image_get_plane_descriptor", PlaneDescriptorFn.self),
            maxPayload: try symbol("yzip_image_get_max_payload_size", SizeFn.self),
            destroy: try symbol("yzip_image_destroy", DestroyFn.self),
            codecDestroy: try symbol("yzip_codec_destroy", DestroyFn.self))
    }

    enum Pattern: CaseIterable { case noise, flat, gradient, mixed }

    /// Deterministic sample data for an image of `byteCount` bytes.
    func samples(byteCount: Int, width: Int, bits: Int, pattern: Pattern, seed: UInt64) -> [UInt8] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func random() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
        let wide = bits > 8
        let count = wide ? byteCount / 2 : byteCount
        let mask = UInt64((1 << bits) - 1)
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let rowLength = max(count / max(width, 1), 1)
        for i in 0..<count {
            let x = i % max(width, 1), y = i / max(width, 1)
            var value: UInt64
            switch pattern {
            case .noise: value = random() & mask
            case .flat: value = mask / 3
            case .gradient: value = UInt64(x * 7 + y * 3 + rowLength) & mask
            case .mixed: value = (x / 8 + y / 8) % 2 == 0 ? random() & mask : mask / 2
            }
            if wide {
                bytes[2 * i] = UInt8(truncatingIfNeeded: value)
                bytes[2 * i + 1] = UInt8(truncatingIfNeeded: value >> 8)
            } else {
                bytes[i] = UInt8(truncatingIfNeeded: value)
            }
        }
        return bytes
    }

    /// Encodes with both implementations and decodes each payload with the
    /// other; returns false when the platform rejects the geometry.
    @discardableResult
    func checkParity(width: Int, height: Int, bits: Int, format: Int, pattern: Pattern, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let label = "\(width)x\(height) bits \(bits) format \(format) \(pattern)"
        let appleImage = platform.create(UInt32(width), UInt32(height), UInt32(bits), UInt32(format))
        let ourImage = yzip_image_create(UInt32(width), UInt32(height), UInt32(bits), UInt32(format))
        XCTAssertEqual(appleImage != nil, ourImage != nil, "\(label): create acceptance", file: file, line: line)
        guard let appleImage, let ourImage else { return false }
        defer { platform.destroy(appleImage) }

        var appleDescriptor = [UInt8](repeating: 0, count: 32)
        var ourDescriptor = [UInt8](repeating: 0, count: 32)
        _ = platform.descriptor(appleImage, &appleDescriptor)
        yzip_image_get_descriptor(ourImage, &ourDescriptor)
        XCTAssertEqual(ourDescriptor, appleDescriptor, "\(label): descriptor", file: file, line: line)
        XCTAssertEqual(yzip_image_get_max_payload_size(ourImage), platform.maxPayload(appleImage), "\(label): max payload", file: file, line: line)

        let total = Int(appleDescriptor.withUnsafeBytes { $0.load(as: UInt64.self) })
        var source = samples(byteCount: total, width: width, bits: bits, pattern: pattern, seed: UInt64(width * 31 + height * 7 + bits + format))
        let capacity = platform.maxPayload(appleImage) + 4096
        var applePayload = [UInt8](repeating: 0, count: capacity)
        var ourPayload = [UInt8](repeating: 0, count: capacity)
        let codec = platform.codecCreate(0)!
        defer { platform.codecDestroy(codec) }
        let appleCount = source.withUnsafeMutableBytes { sourceBytes in
            _ = platform.setData(appleImage, sourceBytes.baseAddress!, total)
            return applePayload.withUnsafeMutableBytes { platform.encode(appleImage, codec, $0.baseAddress!, capacity) }
        }
        let ourCount = source.withUnsafeMutableBytes { sourceBytes in
            _ = yzip_image_set_data(ourImage, sourceBytes.baseAddress!, total)
            return ourPayload.withUnsafeMutableBytes { yzip_image_encode(ourImage, yzip_codec_create(0), $0.baseAddress!, capacity) }
        }
        XCTAssertGreaterThan(appleCount, 0, "\(label): platform encode", file: file, line: line)
        XCTAssertEqual(ourCount, appleCount, "\(label): encoded size", file: file, line: line)
        if ourCount == appleCount, appleCount > 0 {
            let firstDifference = (0..<appleCount).first { ourPayload[$0] != applePayload[$0] }
            XCTAssertNil(firstDifference, "\(label): payload differs at \(firstDifference ?? -1)", file: file, line: line)
        }

        // Our decoder on the platform payload.
        var decoded = [UInt8](repeating: 0, count: total)
        let decodedCount = decoded.withUnsafeMutableBytes { output in
            let image = yzip_image_create(UInt32(width), UInt32(height), UInt32(bits), UInt32(format))!
            _ = yzip_image_set_data(image, output.baseAddress!, total)
            return applePayload.withUnsafeMutableBytes { yzip_image_decode(image, nil, $0.baseAddress!, appleCount) }
        }
        var platformDecoded = [UInt8](repeating: 0, count: total)
        let platformCount = platformDecoded.withUnsafeMutableBytes { output in
            let image = platform.create(UInt32(width), UInt32(height), UInt32(bits), UInt32(format))!
            defer { platform.destroy(image) }
            _ = platform.setData(image, output.baseAddress!, total)
            return applePayload.withUnsafeMutableBytes { platform.decode(image, codec, $0.baseAddress!, appleCount) }
        }
        XCTAssertEqual(decodedCount, platformCount, "\(label): decoded byte count", file: file, line: line)
        XCTAssertTrue(decoded == platformDecoded, "\(label): decoded samples", file: file, line: line)
        return true
    }

    func testSingleComponentGray() {
        for bits in [8, 10, 12, 14, 15, 16] {
            for (width, height) in [(64, 32), (17, 5), (300, 200)] {
                for pattern in Pattern.allCases {
                    checkParity(width: width, height: height, bits: bits, format: 0, pattern: pattern)
                }
            }
        }
    }

    func testEveryFormat() {
        for format in 0..<17 {
            for bits in [8, 10, 12, 16] {
                for (width, height) in [(64, 64), (128, 96), (200, 120)] {
                    for pattern in [Pattern.noise, .mixed] {
                        checkParity(width: width, height: height, bits: bits, format: format, pattern: pattern)
                    }
                }
            }
        }
    }

    func testMultiSliceImage() {
        checkParity(width: 1000, height: 700, bits: 8, format: 0, pattern: .mixed)
        checkParity(width: 640, height: 480, bits: 8, format: 13, pattern: .gradient)
    }

    func testTiledPayloadForLargeImages() {
        XCTAssertTrue(checkParity(width: 2600, height: 2400, bits: 8, format: 0, pattern: .mixed))
    }

    func testRejectedGeometry() {
        for (width, height, bits, format) in [(0, 8, 8, 0), (63, 8, 8, 1), (64, 8, 8, 6), (64, 8, 16, 13), (66, 8, 8, 16), (64, 7, 8, 15), (64, 8, 7, 0), (64, 8, 8, 17)] {
            let apple = platform.create(UInt32(width), UInt32(height), UInt32(bits), UInt32(format))
            XCTAssertEqual(apple != nil, yzip_image_create(UInt32(width), UInt32(height), UInt32(bits), UInt32(format)) != nil,
                           "\(width)x\(height) bits \(bits) format \(format)")
            if let apple { platform.destroy(apple) }
        }
    }

    func testPlaneDescriptorsMatch() {
        for format in [1, 5, 7, 13] {
            guard let apple = platform.create(64, 32, 8, UInt32(format)),
                  let ours = yzip_image_create(64, 32, 8, UInt32(format)) else { continue }
            defer { platform.destroy(apple) }
            for plane in 0..<UInt32(YZipPixelFormat.planeCount(format)) {
                var appleDescriptor = [UInt8](repeating: 0, count: 32)
                var ourDescriptor = [UInt8](repeating: 0, count: 32)
                _ = platform.planeDescriptor(apple, plane, &appleDescriptor)
                yzip_image_get_plane_descriptor(ours, plane, &ourDescriptor)
                XCTAssertEqual(ourDescriptor, appleDescriptor, "format \(format) plane \(plane)")
            }
        }
    }

    func testCapacityTooSmallFails() {
        let width = 64, height = 64
        guard let apple = platform.create(UInt32(width), UInt32(height), 8, 0),
              let ours = yzip_image_create(UInt32(width), UInt32(height), 8, 0) else { return XCTFail("create") }
        defer { platform.destroy(apple) }
        var source = samples(byteCount: width * height, width: width, bits: 8, pattern: .noise, seed: 9)
        let codec = platform.codecCreate(0)!
        defer { platform.codecDestroy(codec) }
        for capacity in [10, 28, 200, 2000, 4200, 5000] {
            var a = [UInt8](repeating: 0, count: capacity + 64)
            var o = [UInt8](repeating: 0, count: capacity + 64)
            let appleCount = source.withUnsafeMutableBytes { s in
                _ = platform.setData(apple, s.baseAddress!, width * height)
                return a.withUnsafeMutableBytes { platform.encode(apple, codec, $0.baseAddress!, capacity) }
            }
            let ourCount = source.withUnsafeMutableBytes { s in
                _ = yzip_image_set_data(ours, s.baseAddress!, width * height)
                return o.withUnsafeMutableBytes { yzip_image_encode(ours, nil, $0.baseAddress!, capacity) }
            }
            XCTAssertEqual(ourCount, appleCount, "capacity \(capacity)")
        }
    }
}
