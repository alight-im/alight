import Foundation
import KCompression

/// Touchpad codec cells: key frames, and sequences of eight frames (a key
/// frame, then delta frames alternating between two images) so that delta
/// coding is measured with the model state it really has.
struct TouchpadBenchmarks {
    let platform: PlatformLibrary
    let measurement: BenchmarkMeasurement
    static let sequenceLength = 8

    enum Pattern: String, CaseIterable { case touch, noise }

    /// 16-bit samples: a flat baseline with a few smooth contact blobs, or noise.
    static func image(width: Int, height: Int, pattern: Pattern, frame: Int) -> [UInt8] {
        var state: UInt64 = 0x70c4 &+ UInt64(frame)
        var bytes = [UInt8](repeating: 0, count: width * height * 2)
        let blobs = (0..<4).map { index in
            (x: (index * 37 + frame * 3) % max(width, 1), y: (index * 23 + frame * 2) % max(height, 1))
        }
        for y in 0..<height {
            for x in 0..<width {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                var value: Int
                switch pattern {
                case .touch:
                    value = 1_000 + Int(state >> 61)
                    for blob in blobs {
                        let distance = abs(x - blob.x) + abs(y - blob.y)
                        if distance < 12 { value += (12 - distance) * 300 }
                    }
                case .noise:
                    value = Int(state >> 48)
                }
                let index = 2 * (y * width + x)
                bytes[index] = UInt8(truncatingIfNeeded: value)
                bytes[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
            }
        }
        return bytes
    }

    func run(pattern: Pattern, size: Int, selection: BenchmarkSelection) -> [BenchmarkResult] {
        let height = Int(Double(size / 4).squareRoot())
        let width = size / 2 / max(height, 1)
        let frameBytes = width * height * 2
        let stride = width * 2
        let inputName = "\(pattern.rawValue)-\(BenchmarkCorpus.label(size: size))"
        let images = [Self.image(width: width, height: height, pattern: pattern, frame: 0),
                      Self.image(width: width, height: height, pattern: pattern, frame: 1)]
        guard let platformCodec = platform.touchpadCreate(UInt32(width), UInt32(height), 0x10, 0, nil),
            let platformDecoder = platform.touchpadCreate(UInt32(width), UInt32(height), 0x10, 0, nil),
            let ourCodec = touchpadCodecCreate(UInt32(width), UInt32(height), 0x10, 0, nil),
            let ourDecoder = touchpadCodecCreate(UInt32(width), UInt32(height), 0x10, 0, nil)
        else { return [] }
        defer {
            platform.touchpadDestroy(platformCodec)
            platform.touchpadDestroy(platformDecoder)
        }
        let capacity = frameBytes * 2 + 4_096
        let platformOutput = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        let ourOutput = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        let decoded = UnsafeMutableRawPointer.allocate(byteCount: frameBytes + 16, alignment: 16)
        defer {
            platformOutput.deallocate()
            ourOutput.deallocate()
            decoded.deallocate()
        }
        var results = [BenchmarkResult]()
        images[0].withUnsafeBytes { first in
            images[1].withUnsafeBytes { second in
                let sources = [first.baseAddress!, second.baseAddress!]
                /// Encodes a key frame (count 1) or a whole sequence, returning the last size.
                func encodeSequence(_ count: Int, platform side: Bool, record: ((UnsafeMutableRawPointer, Int) -> Void)? = nil) -> Int {
                    var size = 0
                    for frame in 0..<count {
                        let flags: UInt32 = frame == 0 ? 1 : 0
                        let output = side ? platformOutput : ourOutput
                        size = side
                            ? self.platform.touchpadEncode(platformCodec, output, capacity, sources[frame & 1], stride, flags)
                            : touchpadCodecEncodeImage(ourCodec, output, capacity, sources[frame & 1], stride, flags)
                        record?(output, size)
                    }
                    return size
                }
                for (label, count) in [("touchpad-key", 1), ("touchpad-sequence8", Self.sequenceLength)] {
                    var platformStreams = [[UInt8]]()
                    var ourStreams = [[UInt8]]()
                    _ = encodeSequence(count, platform: true) { platformStreams.append(Array(UnsafeRawBufferPointer(start: $0, count: $1))) }
                    _ = encodeSequence(count, platform: false) { ourStreams.append(Array(UnsafeRawBufferPointer(start: $0, count: $1))) }
                    guard platformStreams.allSatisfy({ !$0.isEmpty }) else { continue }
                    let bytes = frameBytes * count
                    if selection.includes(operation: "encode") {
                        let timing = measurement.measure(
                            platform: { encodeSequence(count, platform: true) },
                            ours: { encodeSequence(count, platform: false) })
                        results.append(BenchmarkResult(
                            group: "touchpad", algorithm: label, operation: "encode", input: inputName, bytes: bytes,
                            platformSeconds: timing.platform, oursSeconds: timing.ours,
                            exact: platformStreams == ourStreams ? "yes" : "NO"))
                    }
                    if selection.includes(operation: "decode") {
                        var exact = true
                        for (index, stream) in platformStreams.enumerated() {
                            stream.withUnsafeBytes { _ = touchpadCodecDecodeImage(ourDecoder, decoded, stride, $0.baseAddress!, $0.count) }
                            exact = exact && memcmp(decoded, sources[index & 1], frameBytes) == 0
                        }
                        let timing = measurement.measure(
                            platform: {
                                var total = 0
                                for stream in platformStreams {
                                    total &+= stream.withUnsafeBytes {
                                        self.platform.touchpadDecode(platformDecoder, decoded, stride, $0.baseAddress!, $0.count)
                                    }
                                }
                                return total
                            },
                            ours: {
                                var total = 0
                                for stream in platformStreams {
                                    total &+= stream.withUnsafeBytes {
                                        touchpadCodecDecodeImage(ourDecoder, decoded, stride, $0.baseAddress!, $0.count)
                                    }
                                }
                                return total
                            })
                        results.append(BenchmarkResult(
                            group: "touchpad", algorithm: label, operation: "decode", input: inputName, bytes: bytes,
                            platformSeconds: timing.platform, oursSeconds: timing.ours, exact: exact ? "yes" : "NO"))
                    }
                }
            }
        }
        return results
    }
}
