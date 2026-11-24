import Compression
import Foundation
import XCTest

@testable import KCompression

/// Parity of encoding and of the stream entry points with the platform, across every 16-bit
/// algorithm value: which values each entry point accepts, buffer encoding at generous and tight
/// capacities, and stream encoding call by call under different input and output chunkings.
final class EncodingParityTests: XCTestCase {
    private typealias StreamSizeFunction = @convention(c) (UInt32) -> Int
    private typealias InitWithStateBufferFunction = @convention(c) (
        UnsafeMutablePointer<Compression.compression_stream>, UInt32, UInt32, UnsafeMutableRawPointer, Int
    ) -> Int32
    private typealias ReinitFunction = @convention(c) (UnsafeMutablePointer<Compression.compression_stream>, UInt32, UInt32) -> Int32
    private typealias StateSizeFunction = @convention(c) (UnsafeMutablePointer<Compression.compression_stream>) -> Int

    /// The platform's private stream exports, which the Compression module does not declare.
    private static func platformSymbol<T>(_ name: String, as type: T.Type) -> T {
        let handle = dlopen("/usr/lib/libcompression.dylib", RTLD_LAZY)!
        return unsafeBitCast(dlsym(handle, name)!, to: type)
    }

    /// Buffer-encode values by family (LZRAVEN accepts every value 0xD00-0xDFF; three stand for the
    /// range, as do four LZ24 levels for 0xA01-0xA1F).
    static let allAlgorithms: [(family: String, value: UInt32)] = {
        func family(_ name: String, _ values: [UInt32]) -> [(family: String, value: UInt32)] {
            values.map { (name, $0) }
        }
        let parts: [[(family: String, value: UInt32)]] = [
            family("lz4", [0x100, 0x101]), family("zlib", Array(0x200...0x209)),
            family("zlibwrapped", Array(0x500...0x509)), family("lzma", [0x306]),
            family("lzbitmapfast", Array(0x600...0x602)), family("lzbitmap", Array(0x700...0x702)),
            family("lzfse", [0x801, 0x802, 0x891, 0x8A1]), family("lzvn", [0x900, 0x901]),
            family("lz24", [0xA01, 0xA02, 0xA10, 0xA1F]), family("brotli", Array(0xB00...0xB09)),
            family("lznt1", [0xC00]), family("lz77", [0xC10]), family("lz77huffman", [0xC20]),
            family("lzraven", [0xD00, 0xD01, 0xDFF]), family("lzmesh", [0xE00, 0xE01, 0xE05, 0xE09]),
        ]
        return parts.flatMap { $0 }
    }()

    /// `ENCODE_PARITY_FAMILIES` (comma-separated) narrows a run to those families.
    static let algorithms: [(family: String, value: UInt32)] = {
        guard let selected = ProcessInfo.processInfo.environment["ENCODE_PARITY_FAMILIES"]?.split(separator: ",")
        else { return allAlgorithms }
        return allAlgorithms.filter { selected.contains(Substring($0.family)) }
    }()

    /// Families whose encoders must match on every input and capacity.
    static let verifiedFamilies: Set<String> = Set(allAlgorithms.map(\.family))

    static let samples: [(String, [UInt8])] = {
        let structured = StreamDecodingChunkingParityTests.samples.first { $0.0 == "structured300000" }!.1
        let binary = FileManager.default.contents(atPath: "/bin/ls").map { [UInt8]($0.prefix(100_000)) } ?? []
        var state: UInt64 = 0xC0FF_EE00_1234_5678
        func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state >> 33
        }
        let zeros = [UInt8](repeating: 0, count: 70_000)
        let runs = (0..<20_000).map { UInt8(truncatingIfNeeded: ($0 / (Int(next() % 7) + 1)) % 5) }
        return StreamDecodingChunkingParityTests.samples.filter {
            ["empty", "one", "words100", "words5000", "random20000"].contains($0.0)
        } + [
            ("zeros70000", zeros), ("runs20000", runs), ("structured100000", Array(structured.prefix(100_000))),
            ("binary", binary),
        ]
    }()

    struct Outcome: Equatable {
        let result: Int
        let output: [UInt8]
    }

    static func encode(_ input: [UInt8], capacity: Int, algorithm: UInt32, apple: Bool) -> Outcome {
        var destination = [UInt8](repeating: 0xA5, count: Swift.max(capacity, 1))
        let result = (input + [0]).withUnsafeBufferPointer { source in
            destination.withUnsafeMutableBufferPointer { buffer in
                apple
                    ? Compression.compression_encode_buffer(
                        buffer.baseAddress!, capacity, source.baseAddress!, input.count, nil,
                        Compression.compression_algorithm(rawValue: algorithm))
                    : KCompression.compression_encode_buffer(
                        buffer.baseAddress!, capacity, source.baseAddress!, input.count, nil,
                        KCompression.compression_algorithm(rawValue: algorithm))
            }
        }
        return Outcome(result: result, output: Array(destination.prefix(result)))
    }

    /// Capacities around the platform's encoded size: generous, exact, one short, half, tiny.
    static func capacities(encodedCount: Int, inputCount: Int) -> [Int] {
        Array(Set([inputCount * 2 + 65_536, encodedCount, encodedCount - 1, encodedCount / 2, encodedCount + 1, 1, 16, 64]))
            .filter { $0 > 0 }.sorted()
    }

    /// A host before 27 has no LZRAVEN encoder: the platform returns 0 for every value
    /// 0xD00-0xDFF whatever the input, so there is nothing to compare against there.
    static let hostEncodesLZRaven = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27

    /// Every value 0...0x10000: the buffer encoder accepts the same values.
    func testBufferEncodeAcceptanceMatchesPlatform() {
        let input = Array(StreamDecodingChunkingParityTests.samples.first { $0.0 == "words5000" }!.1.prefix(1_000))
        var differences = [String]()
        for value in UInt32(0)...0x10000 {
            if (0xD00...0xDFF).contains(value), !Self.hostEncodesLZRaven { continue }
            let theirs = Self.encode(input, capacity: 8_192, algorithm: value, apple: true).result != 0
            let ours = Self.encode(input, capacity: 8_192, algorithm: value, apple: false).result != 0
            if theirs != ours { differences.append("\(String(value, radix: 16)) platform \(theirs) ours \(ours)") }
        }
        XCTAssert(differences.isEmpty, "buffer encode acceptance differs: \(differences.prefix(40).joined(separator: ", "))")
    }

    /// Byte-exact buffer encoding at generous and tight capacities.
    func testBufferEncodingMatchesPlatformAtEveryCapacity() {
        var failures = [String]()
        for (family, algorithm) in Self.algorithms {
            if family == "lzraven", !Self.hostEncodesLZRaven { continue }
            var exact = 0
            var total = 0
            var differences = [String]()
            for (name, sample) in Self.samples {
                let reference = Self.encode(sample, capacity: sample.count * 2 + 65_536, algorithm: algorithm, apple: true)
                for capacity in Self.capacities(encodedCount: reference.result, inputCount: sample.count) {
                    total += 1
                    let theirs = Self.encode(sample, capacity: capacity, algorithm: algorithm, apple: true)
                    let ours = Self.encode(sample, capacity: capacity, algorithm: algorithm, apple: false)
                    if ours == theirs {
                        exact += 1
                    } else {
                        let first = zip(ours.output, theirs.output).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? -1
                        differences.append("\(name) capacity \(capacity): platform \(theirs.result), ours \(ours.result), first byte difference \(first)")
                    }
                }
            }
            let summary = "BUFFER ENCODE \(family)-\(String(algorithm, radix: 16)): \(exact)/\(total) exact"
            print("\(summary); \(differences.prefix(4).joined(separator: "; "))")
            if Self.verifiedFamilies.contains(family), exact != total {
                failures.append("\(summary)\n" + differences.prefix(20).joined(separator: "\n"))
            }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// Every value 0...0x10000 in both directions: `compression_stream_init`, `_init_with_state_buffer`
    /// (with a 4 MiB buffer) and the resulting `_get_state_size`, `_reinit` on an initialized stream, and the
    /// three state-size queries agree with the platform.
    func testStreamEntryPointAcceptanceMatchesPlatform() {
        let platformEncodeStateSize = Self.platformSymbol("compression_stream_get_encode_state_size", as: StreamSizeFunction.self)
        let platformDecodeStateSize = Self.platformSymbol("compression_stream_get_decode_state_size", as: StreamSizeFunction.self)
        let platformInitWithStateBuffer = Self.platformSymbol(
            "compression_stream_init_with_state_buffer", as: InitWithStateBufferFunction.self)
        let platformReinit = Self.platformSymbol("compression_stream_reinit", as: ReinitFunction.self)
        let platformStateSize = Self.platformSymbol("compression_stream_get_state_size", as: StateSizeFunction.self)
        var differences = [String]()
        let one = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { one.deallocate() }
        // A buffer smaller than a family's state is overrun by the platform (undefined behavior),
        // so every value gets 4 MiB, more than any family needs.
        let size = 4 << 20
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        let ourBuffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer {
            buffer.deallocate()
            ourBuffer.deallocate()
        }
        for value in UInt32(0)...0x10000 {
            let label = String(value, radix: 16)
            for operation: UInt32 in [0, 1] {
                var theirs = Compression.compression_stream(dst_ptr: one, dst_size: 0, src_ptr: one, src_size: 0, state: nil)
                let appleInit = Compression.compression_stream_init(
                    &theirs, Compression.compression_stream_operation(rawValue: operation),
                    Compression.compression_algorithm(rawValue: value))
                if appleInit == COMPRESSION_STATUS_OK { Compression.compression_stream_destroy(&theirs) }
                var ours = KCompression.compression_stream(dst_ptr: one, dst_size: 0, src_ptr: one, src_size: 0, state: nil)
                let ourInit = KCompression.compression_stream_init(
                    &ours, KCompression.compression_stream_operation(rawValue: operation),
                    KCompression.compression_algorithm(rawValue: value))
                if ourInit == KCompression.COMPRESSION_STATUS_OK { _ = KCompression.compression_stream_destroy(&ours) }
                if appleInit.rawValue != ourInit.rawValue {
                    differences.append("init \(label)/\(operation): platform \(appleInit.rawValue) ours \(ourInit.rawValue)")
                }
            }
            let appleEncodeSize = platformEncodeStateSize(value)
            let ourEncodeSize = KCompression.compression_stream_get_encode_state_size(KCompression.compression_algorithm(rawValue: value))
            let appleDecodeSize = platformDecodeStateSize(value)
            let ourDecodeSize = KCompression.compression_stream_get_decode_state_size(KCompression.compression_algorithm(rawValue: value))
            if appleEncodeSize != ourEncodeSize { differences.append("encode state size \(label): \(appleEncodeSize) vs \(ourEncodeSize)") }
            if appleDecodeSize != ourDecodeSize { differences.append("decode state size \(label): \(appleDecodeSize) vs \(ourDecodeSize)") }
            for operation: UInt32 in [0, 1] {
                memset(buffer, 0, 4_096)
                var theirs = Compression.compression_stream(dst_ptr: one, dst_size: 0, src_ptr: one, src_size: 0, state: nil)
                let appleStatus = platformInitWithStateBuffer(&theirs, operation, value, buffer, size)
                // The platform's destroy frees the state memory, so a caller-provided buffer is left alone.
                let appleStateSize = appleStatus == 0 ? platformStateSize(&theirs) : -1
                memset(ourBuffer, 0, 4_096)
                var ours = KCompression.compression_stream(dst_ptr: one, dst_size: 0, src_ptr: one, src_size: 0, state: nil)
                let ourStatus = KCompression.compression_stream_init_with_state_buffer(
                    &ours, KCompression.compression_stream_operation(rawValue: operation),
                    KCompression.compression_algorithm(rawValue: value), ourBuffer, size)
                let ourStateSize = ourStatus == KCompression.COMPRESSION_STATUS_OK ? KCompression.compression_stream_get_state_size(&ours) : -1
                if ourStatus == KCompression.COMPRESSION_STATUS_OK { _ = KCompression.compression_stream_destroy(&ours) }
                if appleStatus != ourStatus.rawValue || appleStateSize != ourStateSize {
                    differences.append(
                        "init_with_state_buffer \(label)/\(operation): platform \(appleStatus)/\(appleStateSize) ours \(ourStatus.rawValue)/\(ourStateSize)")
                }
            }
            for operation: UInt32 in [0, 1] {
                // Reinitialize a working LZFSE decode stream as `value`.
                var theirs = Compression.compression_stream(dst_ptr: one, dst_size: 0, src_ptr: one, src_size: 0, state: nil)
                _ = Compression.compression_stream_init(&theirs, COMPRESSION_STREAM_DECODE, Compression.COMPRESSION_LZFSE)
                let appleStatus = platformReinit(&theirs, operation, value)
                Compression.compression_stream_destroy(&theirs)
                var ours = KCompression.compression_stream(dst_ptr: one, dst_size: 0, src_ptr: one, src_size: 0, state: nil)
                _ = KCompression.compression_stream_init(&ours, KCompression.COMPRESSION_STREAM_DECODE, KCompression.COMPRESSION_LZFSE)
                let ourStatus = KCompression.compression_stream_reinit(
                    &ours, KCompression.compression_stream_operation(rawValue: operation),
                    KCompression.compression_algorithm(rawValue: value))
                _ = KCompression.compression_stream_destroy(&ours)
                if appleStatus != ourStatus.rawValue {
                    differences.append("reinit \(label)/\(operation): platform \(appleStatus) ours \(ourStatus.rawValue)")
                }
            }
        }
        XCTAssert(differences.isEmpty, "\(differences.count) differences: \(differences.prefix(60).joined(separator: "\n"))")
    }

    /// The stream-encode values the platform accepts.
    static let streamAlgorithms: [(family: String, value: UInt32)] = {
        let all: [(family: String, value: UInt32)] = [
            ("lz4", 0x100), ("zlib", 0x205), ("lzma", 0x306), ("lzfse", 0x801), ("lzfse", 0x802), ("lzfse", 0x891),
            ("lzvn", 0x900), ("lzvn", 0x901), ("brotli", 0xB02),
        ]
        guard let selected = ProcessInfo.processInfo.environment["ENCODE_PARITY_FAMILIES"]?.split(separator: ",")
        else { return all }
        return all.filter { selected.contains(Substring($0.family)) }
    }()

    /// Stream families whose encoders must match call for call.
    static let verifiedStreamFamilies: Set<String> = ["brotli", "lz4", "lzfse", "lzma", "lzvn", "zlib"]

    struct Call: Equatable, CustomStringConvertible {
        let consumed: Int
        let produced: Int
        let status: Int32
        var description: String { "\(consumed)/\(produced)/\(status)" }
    }

    /// Encodes `input` in `inputChunk`-byte pieces into `outputChunk`-byte buffers, finalizing from
    /// the call that hands over the last piece, until the stream ends, fails or stalls.
    static func trace(_ input: [UInt8], algorithm: UInt32, inputChunk: Int, outputChunk: Int, apple: Bool)
        -> (calls: [Call], output: [UInt8])
    {
        var calls = [Call]()
        var output = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: outputChunk)
        (input + [0]).withUnsafeBufferPointer { source in
            buffer.withUnsafeMutableBufferPointer { destination in
                let base = source.baseAddress!
                var offset = 0
                var idle = 0
                func step(_ process: (UnsafePointer<UInt8>, Int, Int32) -> (Int, Int, Int32)) -> Bool {
                    let take = Swift.min(inputChunk, input.count - offset)
                    let last = offset + take == input.count
                    let flags = last ? Int32(bitPattern: Compression.COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    let (remainingIn, remainingOut, status) = process(base + offset, take, flags)
                    let call = Call(consumed: take - remainingIn, produced: outputChunk - remainingOut, status: status)
                    calls.append(call)
                    offset += call.consumed
                    output.append(contentsOf: destination.prefix(call.produced))
                    if call.consumed == 0 && call.produced == 0 { idle += 1 } else { idle = 0 }
                    return status == 0 && idle < 3 && calls.count < 2_000_000
                }
                if apple {
                    var stream = Compression.compression_stream(
                        dst_ptr: destination.baseAddress!, dst_size: 0, src_ptr: base, src_size: 0, state: nil)
                    guard Compression.compression_stream_init(
                        &stream, COMPRESSION_STREAM_ENCODE, Compression.compression_algorithm(rawValue: algorithm))
                        == COMPRESSION_STATUS_OK
                    else { return }
                    defer { Compression.compression_stream_destroy(&stream) }
                    while step({ pointer, count, flags in
                        stream.src_ptr = pointer
                        stream.src_size = count
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = outputChunk
                        let status = Compression.compression_stream_process(&stream, flags)
                        return (stream.src_size, stream.dst_size, status.rawValue)
                    }) {}
                } else {
                    var stream = KCompression.compression_stream(
                        dst_ptr: destination.baseAddress!, dst_size: 0, src_ptr: base, src_size: 0, state: nil)
                    guard KCompression.compression_stream_init(
                        &stream, KCompression.COMPRESSION_STREAM_ENCODE,
                        KCompression.compression_algorithm(rawValue: algorithm))
                        == KCompression.COMPRESSION_STATUS_OK
                    else { return }
                    defer { _ = KCompression.compression_stream_destroy(&stream) }
                    while step({ pointer, count, flags in
                        stream.src_ptr = pointer
                        stream.src_size = count
                        stream.dst_ptr = destination.baseAddress!
                        stream.dst_size = outputChunk
                        let status = KCompression.compression_stream_process(&stream, flags)
                        return (stream.src_size, stream.dst_size, status.rawValue)
                    }) {}
                }
            }
        }
        return (calls, output)
    }

    static let streamChunkings: [(input: Int, output: Int)] = [
        (1 << 22, 1 << 22), (1, 1 << 20), (1 << 20, 1), (3, 7), (64, 100), (4_096, 65_536), (65_536, 4_096),
        (1_000, 1 << 20),
    ]

    func testStreamEncodingMatchesPlatformCallForCall() {
        var failures = [String]()
        for (family, algorithm) in Self.streamAlgorithms {
            var exact = 0
            var total = 0
            var differences = [String]()
            for (name, sample) in Self.samples {
                for chunking in Self.streamChunkings {
                    if sample.count > 20_000 && (chunking.input < 64 || chunking.output < 100) { continue }
                    total += 1
                    let theirs = Self.trace(sample, algorithm: algorithm, inputChunk: chunking.input, outputChunk: chunking.output, apple: true)
                    let ours = Self.trace(sample, algorithm: algorithm, inputChunk: chunking.input, outputChunk: chunking.output, apple: false)
                    if ours.calls == theirs.calls && ours.output == theirs.output {
                        exact += 1
                    } else {
                        let index = zip(ours.calls, theirs.calls).enumerated().first { $0.element.0 != $0.element.1 }?.offset
                            ?? Swift.min(ours.calls.count, theirs.calls.count)
                        let theirsCall = index < theirs.calls.count ? theirs.calls[index].description : "-"
                        let oursCall = index < ours.calls.count ? ours.calls[index].description : "-"
                        differences.append("\(name) \(chunking.input)/\(chunking.output) call \(index): platform \(theirsCall), ours \(oursCall)")
                    }
                }
            }
            let summary = "STREAM ENCODE \(family)-\(String(algorithm, radix: 16)): \(exact)/\(total) exact"
            print("\(summary); \(differences.prefix(4).joined(separator: "; "))")
            if Self.verifiedStreamFamilies.contains(family), exact != total {
                failures.append("\(summary)\n" + differences.prefix(20).joined(separator: "\n"))
            }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }
}
