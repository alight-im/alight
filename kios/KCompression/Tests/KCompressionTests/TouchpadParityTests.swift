import Foundation
import XCTest

@testable import KCompression

#if canImport(Darwin)

/// The platform's touchpad codec, reached through libcompression's private
/// exports with dlopen/dlsym.
struct PlatformTouchpadCodec: Sendable {
    typealias Create = @convention(c) (UInt32, UInt32, UInt32, UInt32, UnsafeRawPointer?) -> UnsafeMutableRawPointer?
    typealias Destroy = @convention(c) (UnsafeMutableRawPointer?) -> Void
    typealias Encode = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int, UInt32) -> Int
    typealias Decode = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int
    typealias Info = @convention(c) (UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int

    let create: Create
    let destroy: Destroy
    let encode: Encode
    let decode: Decode
    let info: Info

    static let shared: PlatformTouchpadCodec? = {
        guard let handle = dlopen("/usr/lib/libcompression.dylib", RTLD_NOW),
              let create = dlsym(handle, "touchpadCodecCreate"),
              let destroy = dlsym(handle, "touchpadCodecDestroy"),
              let encode = dlsym(handle, "touchpadCodecEncodeImage"),
              let decode = dlsym(handle, "touchpadCodecDecodeImage"),
              let info = dlsym(handle, "touchpadGetInfoWithCompressedBuffer") else { return nil }
        return PlatformTouchpadCodec(
            create: unsafeBitCast(create, to: Create.self),
            destroy: unsafeBitCast(destroy, to: Destroy.self),
            encode: unsafeBitCast(encode, to: Encode.self),
            decode: unsafeBitCast(decode, to: Decode.self),
            info: unsafeBitCast(info, to: Info.self))
    }()

    /// Platform object layout: 63 ten-byte contexts at 0, work buffer
    /// pointer at 0x278, its byte size at 0x280, frame counter at 0x290.
    static func state(of object: UnsafeMutableRawPointer) -> (contexts: [UInt8], frame: UInt64, work: [UInt8]) {
        let contexts = Array(UnsafeRawBufferPointer(start: object, count: 630))
        let work = object.load(fromByteOffset: 0x278, as: UnsafeRawPointer.self)
        let bytes = object.load(fromByteOffset: 0x280, as: Int.self)
        let frame = object.load(fromByteOffset: 0x290, as: UInt64.self)
        return (contexts, frame, Array(UnsafeRawBufferPointer(start: work, count: bytes)))
    }
}

/// Deterministic xorshift generator so failures reproduce.
struct TouchpadTestRandom {
    var state: UInt64

    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }

    mutating func below(_ bound: Int) -> Int {
        bound > 0 ? Int(next() % UInt64(bound)) : 0
    }
}

/// A platform codec and a KCompression codec of the same geometry, driven
/// in lockstep; every call compares results, output bytes and state.
final class TouchpadCodecPair {
    let platform: PlatformTouchpadCodec
    let platformCodec: UnsafeMutableRawPointer
    let codec: TouchpadCodec
    let width: Int
    let height: Int
    let label: String

    init?(_ platform: PlatformTouchpadCodec, width: Int, height: Int, label: String) {
        guard let platformCodec = platform.create(UInt32(width), UInt32(height), 0x10, 0, nil) else {
            XCTFail("\(label): platform create failed")
            return nil
        }
        guard let codec = touchpadCodecCreate(UInt32(width), UInt32(height), 0x10, 0, nil) else {
            platform.destroy(platformCodec)
            XCTFail("\(label): KCompression create failed")
            return nil
        }
        self.platform = platform
        self.platformCodec = platformCodec
        self.codec = codec
        self.width = width
        self.height = height
        self.label = label
    }

    deinit {
        platform.destroy(platformCodec)
    }

    func assertSameState(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
        let expected = PlatformTouchpadCodec.state(of: platformCodec)
        var contexts = [UInt8](repeating: 0, count: 630)
        for (index, context) in codec.contexts.enumerated() {
            withUnsafeBytes(of: context.accumulator.littleEndian) { contexts.replaceSubrange(10 * index..<10 * index + 4, with: $0) }
            withUnsafeBytes(of: context.run.littleEndian) { contexts.replaceSubrange(10 * index + 4..<10 * index + 8, with: $0) }
            contexts[10 * index + 8] = context.k
            contexts[10 * index + 9] = context.count
        }
        let work = Array(UnsafeRawBufferPointer(start: codec.work, count: codec.sampleCount * 2))
        XCTAssertEqual(contexts, expected.contexts, "\(label) \(step): contexts", file: file, line: line)
        XCTAssertEqual(UInt64(codec.frame), expected.frame, "\(label) \(step): frame counter", file: file, line: line)
        XCTAssertEqual(work, expected.work, "\(label) \(step): work buffer", file: file, line: line)
    }

    /// Encodes `image` with both codecs; returns the platform stream when it
    /// succeeded.
    @discardableResult
    func encode(_ image: [UInt16], stride: Int, capacity: Int, flags: UInt32, step: String) -> [UInt8]? {
        let rows = max(height - 1, 0)
        var source = [UInt8](repeating: 0xcd, count: stride * rows + width * 2 + 8)
        if stride >= width * 2 {
            for y in 0..<height {
                for x in 0..<width {
                    let sample = image[y * width + x]
                    source[y * stride + 2 * x] = UInt8(truncatingIfNeeded: sample)
                    source[y * stride + 2 * x + 1] = UInt8(truncatingIfNeeded: sample >> 8)
                }
            }
        }
        var expected = [UInt8](repeating: 0xa5, count: capacity + 16)
        var actual = expected
        let expectedCount = source.withUnsafeBytes { src in
            expected.withUnsafeMutableBytes { dst in
                platform.encode(platformCodec, dst.baseAddress!, capacity, src.baseAddress!, stride, flags)
            }
        }
        let actualCount = source.withUnsafeBytes { src in
            actual.withUnsafeMutableBytes { dst in
                touchpadCodecEncodeImage(codec, dst.baseAddress!, capacity, src.baseAddress!, stride, flags)
            }
        }
        XCTAssertEqual(actualCount, expectedCount, "\(label) \(step): encode result")
        XCTAssertEqual(actual, expected, "\(label) \(step): encode output bytes")
        assertSameState(step)
        return expectedCount > 0 ? Array(expected[0..<expectedCount]) : nil
    }

    /// Decodes `stream` with both codecs into identically prefilled
    /// buffers.
    func decode(_ stream: [UInt8], stride: Int, step: String) {
        let rows = max(height - 1, 0)
        let count = stride * rows + width * 2 + 16
        var expected = [UInt8](repeating: 0x3c, count: count)
        var actual = expected
        let expectedCount = stream.withUnsafeBytes { src in
            expected.withUnsafeMutableBytes { dst in
                platform.decode(platformCodec, dst.baseAddress!, stride, src.baseAddress ?? UnsafeRawPointer(dst.baseAddress!), src.count)
            }
        }
        let actualCount = stream.withUnsafeBytes { src in
            actual.withUnsafeMutableBytes { dst in
                touchpadCodecDecodeImage(codec, dst.baseAddress!, stride, src.baseAddress ?? UnsafeRawPointer(dst.baseAddress!), src.count)
            }
        }
        XCTAssertEqual(actualCount, expectedCount, "\(label) \(step): decode result")
        XCTAssertEqual(actual, expected, "\(label) \(step): decoded bytes")
        assertSameState(step)
    }
}

/// Parity tests for the touchpad codec against the platform implementation:
/// results, every output byte and the full codec state after every call.
final class TouchpadParityTests: XCTestCase {
    private var platform: PlatformTouchpadCodec!

    override func setUpWithError() throws {
        super.setUp()
        guard let platform = PlatformTouchpadCodec.shared else {
            throw XCTSkip("touchpad exports unavailable")
        }
        self.platform = platform
    }

    private static let dimensions = [1, 2, 3, 4, 5, 7, 8, 13, 16, 17, 31, 32, 33, 64, 100, 128]

    private func makeImage(_ random: inout TouchpadTestRandom, width: Int, height: Int, previous: [UInt16]?) -> [UInt16] {
        let count = width * height
        let base = UInt16(truncatingIfNeeded: random.next())
        switch random.below(7) {
        case 0:
            return (0..<count).map { _ in UInt16(truncatingIfNeeded: random.next()) }
        case 1:
            return [UInt16](repeating: base, count: count)
        case 2:
            let dx = random.below(200) - 100, dy = random.below(200) - 100
            return (0..<count).map { UInt16(truncatingIfNeeded: Int(base) + dx * ($0 % width) + dy * ($0 / width)) }
        case 3:
            return (0..<count).map { _ in random.below(2) == 0 ? 0x7fff : 0x8000 }
        case 4:
            if let previous {
                return previous.map { random.below(4) == 0 ? $0 &+ UInt16(truncatingIfNeeded: random.below(41) - 20) : $0 }
            }
            return (0..<count).map { _ in UInt16(truncatingIfNeeded: random.below(7) - 3) }
        case 5:
            return (0..<count).map { _ in UInt16(truncatingIfNeeded: random.below(201) - 100) }
        default:
            return (0..<count).map { random.below(16) == 0 ? UInt16(truncatingIfNeeded: random.next()) : base &+ UInt16($0 % 7) }
        }
    }

    /// Encodes `frames` images with mixed flags; returns the streams.
    private func encodeSequence(
        _ pair: TouchpadCodecPair, frames: Int, random: inout TouchpadTestRandom
    ) -> [[UInt8]] {
        var streams = [[UInt8]]()
        var previous: [UInt16]?
        for frame in 0..<frames {
            let image = makeImage(&random, width: pair.width, height: pair.height, previous: previous)
            let flags: UInt32 = random.below(3) == 0 ? 1 : 0
            let stride = pair.width * 2 + (random.below(3) == 0 ? random.below(7) : 0)
            if let stream = pair.encode(image, stride: stride, capacity: 64 + image.count * 5, flags: flags, step: "frame \(frame)") {
                streams.append(stream)
            }
            previous = image
        }
        return streams
    }

    func testCreateValidatesArguments() {
        var option = 0
        for width: UInt32 in [0, 1, 9] {
            for height: UInt32 in [0, 1, 9] {
                for format: UInt32 in [0, 1, 0x0f, 0x10, 0x11, 0xffff_ffff] {
                    for reserved: UInt32 in [0, 1] {
                        for useOptions in [false, true] {
                            withUnsafePointer(to: &option) { pointer in
                                let options = useOptions ? UnsafeRawPointer(pointer) : nil
                                let expected = platform.create(width, height, format, reserved, options)
                                let actual = touchpadCodecCreate(width, height, format, reserved, options)
                                XCTAssertEqual(actual != nil, expected != nil, "create(\(width), \(height), \(format), \(reserved), \(useOptions))")
                                platform.destroy(expected)
                                touchpadCodecDestroy(actual)
                            }
                        }
                    }
                }
            }
        }
        platform.destroy(nil)
        touchpadCodecDestroy(nil)
        XCTAssertNotNil(touchpadCodecCreate(4, 4, 0x10))
    }

    func testMultiFrameSequencesRoundTrip() {
        var random = TouchpadTestRandom(state: 0x5eed_0001)
        for scenario in 0..<120 {
            let width = Self.dimensions[random.below(Self.dimensions.count)]
            let height = Self.dimensions[random.below(Self.dimensions.count)]
            let label = "sequence \(scenario) \(width)x\(height)"
            guard let encoder = TouchpadCodecPair(platform, width: width, height: height, label: label + " encode"),
                  let decoder = TouchpadCodecPair(platform, width: width, height: height, label: label + " decode") else { return }
            let streams = encodeSequence(encoder, frames: 1 + random.below(20), random: &random)
            for (index, stream) in streams.enumerated() {
                decoder.decode(stream, stride: width * 2 + random.below(5), step: "frame \(index)")
            }
        }
    }

    func testStridesAndFlags() {
        var random = TouchpadTestRandom(state: 0x5eed_0002)
        for scenario in 0..<60 {
            let width = Self.dimensions[random.below(Self.dimensions.count)]
            let height = Self.dimensions[random.below(Self.dimensions.count)]
            guard let pair = TouchpadCodecPair(platform, width: width, height: height, label: "strides \(scenario) \(width)x\(height)") else { return }
            var previous: [UInt16]?
            for step in 0..<12 {
                let image = makeImage(&random, width: width, height: height, previous: previous)
                let stride: Int
                switch random.below(6) {
                case 0: stride = width * 2 - 1 - random.below(width * 2)  // too small: resets
                case 1: stride = width * 2 + 1 + random.below(9)        // odd padding
                default: stride = width * 2
                }
                let flags: UInt32 = random.below(8) == 0 ? [2, 3, 0xffff_ffff][random.below(3)] : UInt32(random.below(2))
                pair.encode(image, stride: stride, capacity: 64 + image.count * 5, flags: flags, step: "step \(step) stride \(stride) flags \(flags)")
                previous = image
            }
        }
    }

    func testCapacities() {
        var random = TouchpadTestRandom(state: 0x5eed_0003)
        for scenario in 0..<60 {
            let width = Self.dimensions[random.below(Self.dimensions.count)]
            let height = Self.dimensions[random.below(Self.dimensions.count)]
            let label = "capacity \(scenario) \(width)x\(height)"
            guard let pair = TouchpadCodecPair(platform, width: width, height: height, label: label),
                  let probe = TouchpadCodecPair(platform, width: width, height: height, label: label + " probe") else { return }
            var previous: [UInt16]?
            for step in 0..<10 {
                let image = makeImage(&random, width: width, height: height, previous: previous)
                let flags = UInt32(random.below(2))
                // The probe pair mirrors `pair`'s state; its generous encode
                // measures the exact size this frame needs.
                let needed = probe.encode(image, stride: width * 2, capacity: 64 + image.count * 5, flags: flags, step: "probe \(step)")?.count ?? 0
                let capacity = [needed, max(needed - 1, 0), 0, random.below(needed + 1), needed + 1][random.below(5)]
                let stream = pair.encode(image, stride: width * 2, capacity: capacity, flags: flags, step: "step \(step) capacity \(capacity) of \(needed)")
                if stream == nil {
                    // keep the probe in step: a failed encode resets the model
                    probe.encode(image, stride: 0, capacity: 0, flags: 0, step: "probe reset \(step)")
                }
                previous = image
            }
        }
    }

    func testDecodeOfDamagedAndMismatchedStreams() {
        var random = TouchpadTestRandom(state: 0x5eed_0004)
        for scenario in 0..<80 {
            let width = Self.dimensions[random.below(Self.dimensions.count)]
            let height = Self.dimensions[random.below(Self.dimensions.count)]
            let label = "damage \(scenario) \(width)x\(height)"
            guard let encoder = TouchpadCodecPair(platform, width: width, height: height, label: label + " encode"),
                  let decoder = TouchpadCodecPair(platform, width: width, height: height, label: label + " decode") else { return }
            let streams = encodeSequence(encoder, frames: 1 + random.below(12), random: &random)
            for (index, original) in streams.enumerated() {
                var stream = original
                switch random.below(7) {
                case 0: stream = Array(stream.prefix(random.below(stream.count)))
                case 1: stream.removeLast()
                case 2: stream[random.below(stream.count)] ^= UInt8(1 << random.below(8))
                case 3: stream = stream.map { _ in UInt8(truncatingIfNeeded: random.next()) }
                case 4: stream += (0..<1 + random.below(20)).map { _ in UInt8(truncatingIfNeeded: random.next()) }
                case 5: if index > 0 { stream = streams[index - 1] }
                default: break
                }
                decoder.decode(stream, stride: width * 2 + random.below(3), step: "frame \(index)")
            }
            // streams of another geometry
            let otherWidth = Self.dimensions[random.below(Self.dimensions.count)]
            guard let other = TouchpadCodecPair(platform, width: otherWidth, height: height, label: label + " other \(otherWidth)") else { return }
            for (index, stream) in streams.prefix(4).enumerated() {
                other.decode(stream, stride: otherWidth * 2, step: "foreign frame \(index)")
            }
        }
    }

    func testDecodeOfRandomBuffers() {
        var random = TouchpadTestRandom(state: 0x5eed_0005)
        for scenario in 0..<400 {
            let width = 1 + random.below(9), height = 1 + random.below(9)
            guard let pair = TouchpadCodecPair(platform, width: width, height: height, label: "random \(scenario)") else { return }
            for step in 0..<4 {
                var bytes = (0..<random.below(80)).map { _ in UInt8(truncatingIfNeeded: random.next()) }
                if !bytes.isEmpty, random.below(2) == 0 { bytes[0] = bytes[0] & 0xe0 | UInt8(random.below(2)) }
                pair.decode(bytes, stride: width * 2, step: "step \(step)")
            }
        }
    }

    func testStreamInfo() {
        var random = TouchpadTestRandom(state: 0x5eed_0006)
        var buffers = [[UInt8]]()
        for _ in 0..<20 {
            let width = Self.dimensions[random.below(Self.dimensions.count)]
            let height = Self.dimensions[random.below(Self.dimensions.count)]
            guard let pair = TouchpadCodecPair(platform, width: width, height: height, label: "info \(width)x\(height)") else { return }
            let streams = encodeSequence(pair, frames: 4, random: &random)
            buffers += streams
            buffers += streams.map { Array($0.prefix(random.below($0.count))) }
            if let first = streams.first, let info = first.withUnsafeBufferPointer({ touchpadGetInfoWithCompressedBuffer($0.baseAddress!, $0.count) }) {
                XCTAssertEqual(info, TouchpadStreamInfo(width: UInt32(width), height: UInt32(height), format: 0x10, flags: 1))
            } else {
                XCTFail("info of a key frame")
            }
        }
        for _ in 0..<5000 {
            buffers.append((0..<random.below(12)).map { _ in UInt8(truncatingIfNeeded: random.next()) })
        }
        for (index, buffer) in buffers.enumerated() {
            for infoSize in [9, 9, 8, 10, 0] {
                var expected = [UInt8](repeating: 0x5a, count: 16)
                var actual = expected
                var source = buffer
                source.append(0)  // a valid base address even for empty input
                let expectedResult = source.withUnsafeBytes { src in
                    expected.withUnsafeMutableBytes { platform.info($0.baseAddress!, infoSize, src.baseAddress!, buffer.count) }
                }
                let actualResult = source.withUnsafeBytes { src in
                    actual.withUnsafeMutableBytes { touchpadGetInfoWithCompressedBuffer($0.baseAddress!, infoSize, src.baseAddress!, buffer.count) }
                }
                XCTAssertEqual(actualResult, expectedResult, "info result, buffer \(index), size \(infoSize)")
                XCTAssertEqual(actual, expected, "info record, buffer \(index), size \(infoSize)")
            }
        }
    }

    func testCodecMethodsMatchFreeFunctions() {
        let width = 8, height = 4
        let samples = (0..<width * height).map { UInt16($0 * 37 % 500) }
        guard let methodCodec = touchpadCodecCreate(UInt32(width), UInt32(height), 0x10),
              let functionCodec = touchpadCodecCreate(UInt32(width), UInt32(height), 0x10, 0, nil) else {
            XCTFail("create failed")
            return
        }
        var methodOutput = [UInt8](repeating: 0, count: 1024)
        var functionOutput = methodOutput
        samples.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: UInt8.self).baseAddress!
            for flags: UInt32 in [0, 0, 1, 0] {
                let methodCount = methodOutput.withUnsafeMutableBufferPointer {
                    methodCodec.encodeImage($0.baseAddress!, $0.count, src, width * 2, flags: flags)
                }
                let functionCount = functionOutput.withUnsafeMutableBytes {
                    touchpadCodecEncodeImage(functionCodec, $0.baseAddress!, $0.count, UnsafeRawPointer(src), width * 2, flags)
                }
                XCTAssertGreaterThan(methodCount, 0)
                XCTAssertEqual(methodCount, functionCount)
                XCTAssertEqual(methodOutput, functionOutput)
            }
        }
        // the key frame (third call) resets the counter: frames 3 and 4 remain
        XCTAssertEqual(methodCodec.frame, 2)
    }
}
#endif
