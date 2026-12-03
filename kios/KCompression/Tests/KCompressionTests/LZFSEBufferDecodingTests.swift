import XCTest

@testable import KCompression

/// The LZFSE buffer decoder writes the bytes that were encoded, whatever the distance and length
/// of the matches its block copies meet, with the destination exactly as large as the output,
/// larger, and cut short; the incremental decoder agrees with it.
final class LZFSEBufferDecodingTests: XCTestCase {
    private struct Generator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var mixed = state
            mixed = (mixed ^ (mixed >> 30)) &* 0xbf58_476d_1ce4_e5b9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94d0_49bb_1331_11eb
            return mixed ^ (mixed >> 31)
        }

        mutating func next(below bound: Int) -> Int { Int(next() % UInt64(bound)) }

        mutating func bytes(_ count: Int) -> [UInt8] {
            (0..<count).map { _ in UInt8(truncatingIfNeeded: next()) }
        }
    }

    private func encoded(_ input: [UInt8]) -> [UInt8] {
        let capacity = input.count * 2 + 65_536
        var output = [UInt8](repeating: 0, count: capacity)
        let count = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer {
                KCompression.compression_encode_buffer(
                    $0.baseAddress!, capacity, source.baseAddress!, source.count, nil, KCompression.COMPRESSION_LZFSE)
            }
        }
        return Array(output.prefix(count))
    }

    /// The buffer API's result and the destination's first `result` bytes.
    private func bufferDecoded(_ stream: [UInt8], capacity: Int) -> [UInt8] {
        var output = [UInt8](repeating: 0xA5, count: capacity)
        let written = output.withUnsafeMutableBufferPointer { destination in
            stream.withUnsafeBufferPointer { source in
                KCompression.compression_decode_buffer(
                    destination.baseAddress!, capacity, source.baseAddress!, source.count, nil, KCompression.COMPRESSION_LZFSE)
            }
        }
        return Array(output.prefix(written))
    }

    /// What the incremental decoder produces from `stream` fed and drained in `chunk`-byte pieces.
    private func streamDecoded(_ stream: [UInt8], chunk: Int) -> [UInt8] {
        var output = [UInt8]()
        var buffer = [UInt8](repeating: 0, count: chunk)
        stream.withUnsafeBufferPointer { source in
            buffer.withUnsafeMutableBufferPointer { destination in
                var state = KCompression.compression_stream(
                    dst_ptr: destination.baseAddress!, dst_size: 0, src_ptr: source.baseAddress!, src_size: 0, state: nil)
                guard
                    KCompression.compression_stream_init(&state, KCompression.COMPRESSION_STREAM_DECODE, KCompression.COMPRESSION_LZFSE)
                        == KCompression.COMPRESSION_STATUS_OK
                else { return XCTFail("the stream decoder did not start") }
                defer { _ = KCompression.compression_stream_destroy(&state) }
                var offset = 0
                while true {
                    let take = min(chunk, stream.count - offset)
                    state.src_ptr = source.baseAddress! + offset
                    state.src_size = take
                    state.dst_ptr = destination.baseAddress!
                    state.dst_size = chunk
                    let flags = offset + take == stream.count ? Int32(bitPattern: KCompression.COMPRESSION_STREAM_FINALIZE.rawValue) : 0
                    let status = KCompression.compression_stream_process(&state, flags)
                    offset += take - state.src_size
                    output.append(contentsOf: destination.prefix(chunk - state.dst_size))
                    if status != KCompression.COMPRESSION_STATUS_OK { break }
                }
            }
        }
        return output
    }

    /// Checks every way of decoding `input`'s stream against `input`.
    private func check(_ input: [UInt8], _ label: String, streamChunks: [Int] = []) {
        let stream = encoded(input)
        XCTAssertFalse(stream.isEmpty, "\(label): nothing encoded")
        for capacity in [input.count, input.count + 1, input.count + 31, input.count + 32, input.count + 4_096] {
            XCTAssertTrue(bufferDecoded(stream, capacity: capacity) == input, "\(label), capacity \(capacity)")
        }
        // A destination cut short is filled to its last byte with the start of the output.
        for capacity in [input.count - 1, input.count - 17, input.count - 33, input.count / 2, 1] where capacity > 0 {
            XCTAssertTrue(bufferDecoded(stream, capacity: capacity) == Array(input.prefix(capacity)), "\(label), capacity \(capacity)")
        }
        for chunk in streamChunks {
            XCTAssertTrue(streamDecoded(stream, chunk: chunk) == input, "\(label), stream chunk \(chunk)")
        }
    }

    /// Runs of every period from 1 to 40 bytes and of many lengths, between stretches that do not
    /// compress, so matches of every near and far distance are copied at every length class.
    func testRunsOfEveryPeriodDecode() {
        var generator = Generator(state: 0x4C5A_4653_4500_0001)
        for period in 1...40 {
            var input = generator.bytes(5_000)
            for length in Array(1...70) + [95, 96, 97, 127, 128, 129, 255, 300, 1_000, 4_097] {
                let pattern = generator.bytes(period)
                input += (0..<(period + length)).map { pattern[$0 % period] }
                input += generator.bytes(1 + generator.next(below: 40))
            }
            check(input, "period \(period)", streamChunks: period % 8 == 1 ? [4_096] : [])
        }
    }

    /// Matches reaching far back, long literal runs and long matches over several blocks.
    func testLargeMixedInputDecodes() {
        var generator = Generator(state: 0x4C5A_4653_4500_0002)
        var input = [UInt8]()
        while input.count < 1_500_000 {
            switch generator.next(below: 4) {
            case 0:
                input += generator.bytes(1 + generator.next(below: 600))
            case 1 where input.count > 64:
                let distance = 1 + generator.next(below: min(input.count, 200_000))
                let length = 3 + generator.next(below: 400)
                for _ in 0..<length { input.append(input[input.count - distance]) }
            case 2:
                input += [UInt8](repeating: UInt8(truncatingIfNeeded: generator.next()), count: generator.next(below: 5_000))
            default:
                input += "record-\(generator.next(below: 97)):alpha,beta,gamma;\n".utf8
            }
        }
        check(input, "mixed", streamChunks: [65_536, 1 << 21])
    }

    /// A stream holding an LZVN block decodes like any other.
    func testSmallInputsDecode() {
        var generator = Generator(state: 0x4C5A_4653_4500_0003)
        for count in [1, 7, 8, 64, 300, 2_000, 4_095, 4_096, 4_097] {
            var input = [UInt8]()
            while input.count < count { input += "item \(generator.next(below: 50)), ".utf8 }
            check(Array(input.prefix(count)), "small \(count)", streamChunks: [100])
        }
    }
}
