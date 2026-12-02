/// Encodes LZRAVEN streams byte-identically to the platform encoder (the
/// level byte of the algorithm value is ignored).
///
/// The input is first copied and, chunk by 512 KiB chunk, tried with the
/// executable filters: a chunk of at least 64 bytes that is an ARM64 or
/// x86 candidate (see `LZRavenExecutableFilterSelection`) is LZ4-framed
/// filtered and unfiltered, and a filter is kept when it saves more than 64
/// bytes (ARM64 first, then x86 on top). The stream header is the magic and
/// i << 26 for the first i below 63 with (4 + i % 4) << (14 + i / 4) at
/// least the input length (63 when none is).
///
/// Each chunk is then coded as one compressed block
/// (`LZRavenBlockEncoder`) over the filtered copy. A block that fails (it is
/// under 64 bytes or does not fit) or whose payload is not below 99% of the
/// chunk is stored verbatim instead (filtered, flag bit 0), and the model is
/// restored to its state before the block; the match finder keeps the
/// positions it inserted. Four zero bytes end the stream.
enum LZRavenEncoder {
    static func encode(
        _ destination: UnsafeMutablePointer<UInt8>, capacity: Int,
        _ source: UnsafePointer<UInt8>, count: Int
    ) -> Int {
        let capacity = min(capacity, 0xffff_ffff)
        guard capacity >= 8, count <= 0xe000_0000 else { return 0 }
        let original = Array(UnsafeBufferPointer(start: source, count: count))
        var bytes = original
        let chunkSize = LZRavenCodec.blockCapacity
        var chunkFlags = [Int]()
        for start in stride(from: 0, to: count, by: chunkSize) {
            chunkFlags.append(selectFilters(&bytes, original: original, start: start,
                                            count: min(count - start, chunkSize), capacity: capacity))
        }
        var sizeHint = 0
        while sizeHint < 63 && UInt64(4 + sizeHint & 3) << UInt64(14 + sizeHint / 4) < UInt64(count) { sizeHint += 1 }
        var output = [UInt8]()
        func append32(_ value: UInt32) {
            for byte in 0..<4 { output.append(UInt8(truncatingIfNeeded: value >> UInt32(8 * byte))) }
        }
        append32(0xecca_002b)
        append32(UInt32(sizeHint) << 26)

        bytes += [UInt8](repeating: 0, count: 64)
        var model = LZRavenModel()
        var parser = LZRavenOptimalParser(source: bytes, count: count)
        for (chunk, start) in stride(from: 0, to: count, by: chunkSize).enumerated() {
            let length = min(count - start, chunkSize)
            let payloadStart = output.count + 4
            guard capacity >= payloadStart else { return 0 }
            let saved = model
            var flags = chunkFlags[chunk]
            var payload = LZRavenBlockEncoder.encode(
                source: bytes, start: start, count: length, capacity: capacity - payloadStart,
                model: &model, parser: &parser)
            if let compressed = payload, compressed.count * 100 >= length * 99 { payload = nil }
            if payload == nil {
                guard payloadStart + length <= capacity else { return 0 }
                payload = Array(bytes[start..<(start + length)])
                flags |= 1
                model = saved
            }
            guard let payload else { return 0 }
            append32(UInt32(flags + payload.count << 12))
            output += payload
        }
        guard output.count + 4 <= capacity else { return 0 }
        append32(0)
        destination.update(from: output, count: output.count)
        return output.count
    }

    /// Chooses and applies the executable filters for one chunk, returning
    /// its flag bits (bit 1 ARM64 with the phase from bit 10, bit 2 x86).
    private static func selectFilters(
        _ bytes: inout [UInt8], original: [UInt8], start: Int, count: Int, capacity: Int
    ) -> Int {
        guard count >= 64 else { return 0 }
        let end = start + count
        let phase = LZRavenExecutableFilterSelection.arm64Phase(bytes, start: start, count: count)
        var armSize = 0
        if let phase {
            LZRavenExecutableFilterSelection.filterARM64Branches(&bytes, from: start + phase, to: end)
            armSize = lz4FrameSize(bytes[start..<end], capacity: capacity)
            bytes.replaceSubrange(start..<end, with: original[start..<end])
        }
        var x86Size = 0
        if LZRavenExecutableFilterSelection.hasX86Calls(bytes, start: start, count: count) {
            LZRavenExecutableFilterSelection.filterX86Calls(&bytes, from: start, to: end)
            x86Size = lz4FrameSize(bytes[start..<end], capacity: capacity)
            bytes.replaceSubrange(start..<end, with: original[start..<end])
        }
        guard armSize != 0 || x86Size != 0 else { return 0 }
        let plainSize = lz4FrameSize(bytes[start..<end], capacity: capacity)
        var flags = 0
        if let phase, armSize != 0, plainSize > armSize + 64 {
            flags = 2 | phase << 10
            LZRavenExecutableFilterSelection.filterARM64Branches(&bytes, from: start + phase, to: end)
        }
        if x86Size != 0, plainSize > x86Size + 64 {
            flags |= 4
            LZRavenExecutableFilterSelection.filterX86Calls(&bytes, from: start, to: end)
        }
        return flags
    }

    /// Size of the LZ4 frame for `chunk`, or 0 when it exceeds `capacity`.
    private static func lz4FrameSize(_ chunk: ArraySlice<UInt8>, capacity: Int) -> Int {
        let bound = min(capacity, chunk.count + chunk.count / 16 + 64)
        var scratch = [UInt8](repeating: 0, count: bound)
        return chunk.withUnsafeBufferPointer { input in
            scratch.withUnsafeMutableBufferPointer { KCompressionLZ4.encodeFrame(input, into: $0) }
        }
    }
}
