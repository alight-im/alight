import XCTest

@testable import KCompression

/// `KCompressionCodec`'s decoders take whole, well-formed streams through the buffer API's
/// decoders and everything else through the careful ones. Both must give callers one answer.
final class CodecDecodingTests: XCTestCase {
    private enum Outcome: Equatable {
        case decoded([UInt8])
        case failed(String)
    }

    private func outcome(_ body: () throws -> [UInt8]) -> Outcome {
        do {
            return .decoded(try body())
        } catch {
            return .failed("\(error)")
        }
    }

    private static let inputs: [(String, [UInt8])] = {
        let wanted: Set<String> = ["one", "words5000", "structured300000", "structured1300000"]
        var inputs = StreamDecodingChunkingParityTests.samples.filter { wanted.contains($0.0) }
        var records = [UInt8]()
        var record = 0
        while records.count < 150_000 {
            records.append(contentsOf: "record-\(record % 31):alpha,beta,gamma;\(record &* 2_654_435_761 % 977)\n".utf8)
            record += 1
        }
        inputs.append(("records150000", records))
        inputs.append(("records300", Array(records.prefix(300))))
        return inputs
    }()

    /// The inputs small enough to decode many times over with the careful decoders.
    private static let comparedInputs = inputs.filter { $0.1.count <= 300_000 }

    private func encoded(_ input: [UInt8], _ algorithm: KCompression.compression_algorithm) -> [UInt8] {
        let capacity = input.count * 2 + 65_536
        var output = [UInt8](repeating: 0, count: capacity)
        let count = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer {
                KCompression.compression_encode_buffer($0.baseAddress!, capacity, source.baseAddress!, source.count, nil, algorithm)
            }
        }
        return Array(output.prefix(count))
    }

    /// The whole stream, the stream cut short at several points, and the stream with one byte changed.
    private func variants(of stream: [UInt8]) -> [(String, [UInt8])] {
        var variants = [("whole", stream)]
        for cut in [1, stream.count / 3, stream.count / 2, stream.count - 5, stream.count - 1] where cut > 0 && cut < stream.count {
            variants.append(("cut at \(cut)", Array(stream.prefix(cut))))
        }
        for position in [0, 3, stream.count / 4, stream.count / 2, stream.count * 7 / 8] where position < stream.count {
            var damaged = stream
            damaged[position] ^= 0x5A
            variants.append(("damaged at \(position)", damaged))
        }
        return variants
    }

    private func capacities(for count: Int) -> [Int] {
        [count, count + 1, count + 4_096, count - 1, count / 2, 1].filter { $0 > 0 }
    }

    func testLZ4FrameOfSeveralBlocksRoundTrips() throws {
        for (name, input) in Self.inputs {
            let frame = try KCompressionCodec.encode(input, algorithm: KCompression.COMPRESSION_LZ4)
            let decoded = try KCompressionCodec.decode(frame[...], decodedCount: input.count, algorithm: KCompression.COMPRESSION_LZ4)
            XCTAssertEqual(decoded, input, name)
            let prefix = try KCompressionCodec.decode(frame[...], decodedCount: input.count / 2 + 1, algorithm: KCompression.COMPRESSION_LZ4)
            XCTAssertEqual(prefix, Array(input.prefix(input.count / 2 + 1)), name)
        }
    }

    func testLZ4FrameRefusesMatchesReachingBeforeTheOutput() throws {
        // One compressed block whose only match has distance 8 after 4 literals.
        let block: [UInt8] = [0x40, 1, 2, 3, 4, 8, 0, 0x50, 5, 6, 7, 8, 9]
        var frame: [UInt8] = Array("bv41".utf8) + [13, 0, 0, 0, UInt8(block.count), 0, 0, 0]
        frame += block + Array("bv4$".utf8)
        XCTAssertThrowsError(try KCompressionCodec.decode(frame[...], decodedCount: 13, algorithm: KCompression.COMPRESSION_LZ4)) {
            XCTAssertEqual($0 as? CompressionCodecError, .invalid)
        }
    }

    func testLZFSEMatchesTheBlockWalker() {
        for (name, input) in Self.comparedInputs {
            for (variant, stream) in variants(of: encoded(input, KCompression.COMPRESSION_LZFSE)) {
                for capacity in capacities(for: input.count) {
                    let codec = outcome { try KCompressionCodec.decode(stream[...], decodedCount: capacity, algorithm: KCompression.COMPRESSION_LZFSE) }
                    let walker = outcome { try KCompressionLZFSE.decode(stream[...], outputCapacity: capacity) }
                    if variant == "whole" { XCTAssertEqual(codec, .decoded(Array(input.prefix(capacity))), "\(name), capacity \(capacity)") }
                    if codec == walker { continue }
                    // The walker needs each block whole; the codec needs only the input its
                    // first `capacity` bytes come from, so a cut past them does not matter.
                    if variant.hasPrefix("cut") {
                        XCTAssertEqual(codec, .decoded(Array(input.prefix(capacity))), "\(name), \(variant), capacity \(capacity)")
                        continue
                    }
                    // The buffer API's decoder follows some damaged streams that the walker
                    // refuses; the codec then returns what the buffer API decodes.
                    XCTAssertTrue(variant.hasPrefix("damaged"), "\(name), \(variant), capacity \(capacity): \(codec) against \(walker)")
                    XCTAssertEqual(
                        codec, .decoded(bufferDecoded(stream, KCompression.COMPRESSION_LZFSE, capacity: capacity)),
                        "\(name), \(variant), capacity \(capacity)")
                }
            }
        }
    }

    /// The first `capacity` bytes the buffer API decodes from `stream`, given room for one more.
    private func bufferDecoded(_ stream: [UInt8], _ algorithm: KCompression.compression_algorithm, capacity: Int) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: capacity + 1)
        let written = output.withUnsafeMutableBufferPointer { destination in
            stream.withUnsafeBufferPointer { source in
                KCompression.compression_decode_buffer(destination.baseAddress!, destination.count, source.baseAddress!, source.count, nil, algorithm)
            }
        }
        return Array(output.prefix(min(written, capacity)))
    }

    /// The in-place dictionary word transformation of the stream decoder writes the same bytes
    /// as the reference decoder's transformation, for every transformation and word length.
    func testBrotliDictionaryTransformsMatchTheReferenceDecoder() {
        var scratch = [UInt8](repeating: 0, count: 64)
        for length in 4...24 {
            let wordCount = 1 << BrotliStaticDictionarySearch.sizeBitsByLength[length]
            let base = BrotliStaticDictionarySearch.offsetsByLength[length]
            for wordIndex in stride(from: 0, to: wordCount, by: 41) {
                let offset = base + wordIndex * length
                let word = BrotliDictionaryData.bytes[offset..<(offset + length)]
                for (index, transform) in BrotliTransforms.all.enumerated() {
                    let written = BrotliDictionaryData.bytes.withUnsafeBufferPointer { dictionary in
                        scratch.withUnsafeMutableBufferPointer { destination in
                            transform.write(dictionary.baseAddress! + offset, count: length, to: destination.baseAddress!)
                        }
                    }
                    let expected = BrotliReferenceDecoder.applyTransform(index, word: word)
                    guard Array(scratch[..<written]) == expected else {
                        XCTFail("transformation \(index) differs for word \(wordIndex) of length \(length)")
                        return
                    }
                }
            }
        }
    }

    func testBrotliMatchesTheReferenceDecoder() {
        for (name, input) in Self.comparedInputs {
            for (variant, stream) in variants(of: encoded(input, KCompression.COMPRESSION_BROTLI)) {
                for capacity in capacities(for: input.count) {
                    let codec = outcome { try KCompressionCodec.decode(stream[...], decodedCount: capacity, algorithm: KCompression.COMPRESSION_BROTLI) }
                    let reference = outcome {
                        do {
                            return Array(try stream.withUnsafeBufferPointer { try BrotliReferenceDecoder.decode($0) }.prefix(capacity))
                        } catch BrotliReferenceDecoder.Failure.truncated {
                            throw CompressionCodecError.truncated
                        } catch {
                            throw CompressionCodecError.invalid
                        }
                    }
                    let label = "\(name), \(variant), capacity \(capacity)"
                    if variant == "whole" { XCTAssertEqual(codec, .decoded(Array(input.prefix(capacity))), label) }
                    // The codec gives what the stream API gives in room for `capacity` bytes,
                    // and stops sooner: it also returns the bytes of a stream the stream API
                    // refuses for something past them.
                    let streamed = streamDecoded(stream, KCompression.COMPRESSION_BROTLI, count: capacity)
                    switch codec {
                    case .decoded(let bytes):
                        if let streamed { XCTAssertEqual(bytes, streamed, label) }
                        // The reference decoder reads the whole stream, so it refuses one that
                        // is cut or damaged past the bytes asked for; where it decodes, it agrees.
                        if case .decoded = reference { XCTAssertEqual(codec, reference, label) }
                    case .failed:
                        XCTAssertNil(streamed, label)
                        // A stream that only lacks its end is truncated, whatever the missing
                        // bytes would have held.
                        if variant.hasPrefix("cut") { XCTAssertEqual(codec, .failed("\(CompressionCodecError.truncated)"), label) }
                    }
                }
            }
        }
    }

    /// What the stream API decodes from all of `stream` in room for `count` bytes: the whole output
    /// of a stream that ends in that room, the first `count` bytes of one that fills it, and nil
    /// for one that fails or runs out of input first.
    private func streamDecoded(_ stream: [UInt8], _ algorithm: KCompression.compression_algorithm, count: Int) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: count)
        let written = output.withUnsafeMutableBufferPointer { destination -> Int? in
            stream.withUnsafeBufferPointer { source -> Int? in
                var state = KCompression.compression_stream(
                    dst_ptr: destination.baseAddress!, dst_size: count, src_ptr: source.baseAddress!, src_size: source.count,
                    state: nil)
                guard KCompression.compression_stream_init(&state, KCompression.COMPRESSION_STREAM_DECODE, algorithm)
                    == KCompression.COMPRESSION_STATUS_OK
                else { return nil }
                defer { _ = KCompression.compression_stream_destroy(&state) }
                state.dst_ptr = destination.baseAddress!
                state.dst_size = count
                state.src_ptr = source.baseAddress!
                state.src_size = source.count
                let finalize = Int32(bitPattern: KCompression.COMPRESSION_STREAM_FINALIZE.rawValue)
                while true {
                    let status = KCompression.compression_stream_process(&state, finalize)
                    if status == KCompression.COMPRESSION_STATUS_END { return count - state.dst_size }
                    if status != KCompression.COMPRESSION_STATUS_OK { return nil }
                    if state.dst_size == 0 { return count }
                }
            }
        }
        return written.map { Array(output.prefix($0)) }
    }

    /// Asking for the start of a stream costs what that start costs: the bytes come back whether
    /// or not the rest of the stream is present.
    func testLeadingBytesDoNotNeedTheRestOfTheStream() throws {
        let input = try XCTUnwrap(Self.inputs.first { $0.0 == "structured1300000" }).1
        for algorithm in [KCompression.COMPRESSION_LZFSE, KCompression.COMPRESSION_BROTLI] {
            let stream = encoded(input, algorithm)
            for count in [1, 300, 70_000] {
                let leading = Array(input.prefix(count))
                let whole = try KCompressionCodec.decode(stream[...], decodedCount: count, algorithm: algorithm)
                XCTAssertEqual(whole, leading, "\(algorithm), \(count) bytes of the whole stream")
                let half = try KCompressionCodec.decode(stream.prefix(stream.count / 2), decodedCount: count, algorithm: algorithm)
                XCTAssertEqual(half, leading, "\(algorithm), \(count) bytes of half the stream")
            }
            // Bytes past the ones asked for are not decoded, so what they hold does not matter.
            var overwritten = stream
            for index in (stream.count / 4)..<stream.count { overwritten[index] = 0xFF }
            for count in [0, 1, 300, 70_000] where algorithm == KCompression.COMPRESSION_BROTLI {
                let decoded = try KCompressionCodec.decode(overwritten[...], decodedCount: count, algorithm: algorithm)
                XCTAssertEqual(decoded, Array(input.prefix(count)), "\(algorithm), \(count) bytes of an overwritten stream")
            }
            XCTAssertThrowsError(
                try KCompressionCodec.decode(stream.prefix(stream.count / 2), decodedCount: input.count, algorithm: algorithm),
                "\(algorithm), all of half the stream"
            ) {
                XCTAssertEqual($0 as? CompressionCodecError, .truncated)
            }
        }
    }

    func testInflateMatchesTheCarefulDecoder() {
        for (name, input) in Self.comparedInputs {
            let raw = encoded(input, KCompression.COMPRESSION_ZLIB)
            let wrapped = encoded(input, KCompression.compression_algorithm(rawValue: 0x505))
            for tolerant in [false, true] {
                for capacity in capacities(for: input.count) {
                    for (variant, stream) in variants(of: raw) {
                        let codec = outcome { try KCompressionCodec.inflateRaw(stream, tolerateTruncation: tolerant, outputCapacity: capacity) }
                        let careful = outcome {
                            do {
                                return try Inflater.inflateRaw(stream, tolerateTruncation: tolerant, outputCapacity: capacity, maxOutputCount: capacity)
                            } catch InflateError.truncated {
                                throw CompressionCodecError.truncated
                            } catch {
                                throw CompressionCodecError.invalid
                            }
                        }
                        XCTAssertEqual(codec, careful, "raw \(name), \(variant), capacity \(capacity), tolerant \(tolerant)")
                        if variant == "whole", capacity >= input.count { XCTAssertEqual(codec, .decoded(input), "raw \(name), capacity \(capacity)") }
                    }
                    for (variant, stream) in variants(of: wrapped) {
                        let codec = outcome { try KCompressionCodec.inflateZlib(stream, tolerateTruncation: tolerant, outputCapacity: capacity) }
                        let careful = outcome {
                            do {
                                return try Inflater.inflateZlib(stream, tolerateTruncation: tolerant, outputCapacity: capacity, maxOutputCount: capacity)
                            } catch InflateError.truncated {
                                throw CompressionCodecError.truncated
                            } catch {
                                throw CompressionCodecError.invalid
                            }
                        }
                        XCTAssertEqual(codec, careful, "zlib \(name), \(variant), capacity \(capacity), tolerant \(tolerant)")
                        if variant == "whole", capacity >= input.count { XCTAssertEqual(codec, .decoded(input), "zlib \(name), capacity \(capacity)") }
                    }
                }
            }
        }
    }
}
