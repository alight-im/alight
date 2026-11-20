import Foundation

@testable import KCompression

/// Builds LZMA-family streams libcompression's own encoder never writes, through the system
/// liblzma: .xz with each integrity check and each filter, .lzma (LZMA_Alone) with and without a
/// known size and end marker, and lzip members. The platform's `COMPRESSION_LZMA` stream decoder
/// is liblzma's auto decoder, so it accepts all of them.
enum SystemLZMAStreamFixtures {
    private typealias PresetFunction = @convention(c) (UnsafeMutableRawPointer, UInt32) -> UInt8
    private typealias StreamBufferEncode = @convention(c) (
        UnsafeRawPointer, Int32, UnsafeRawPointer?, UnsafePointer<UInt8>?, Int,
        UnsafeMutablePointer<UInt8>, UnsafeMutablePointer<Int>, Int
    ) -> Int32
    private typealias RawBufferEncode = @convention(c) (
        UnsafeRawPointer, UnsafeRawPointer?, UnsafePointer<UInt8>?, Int,
        UnsafeMutablePointer<UInt8>, UnsafeMutablePointer<Int>, Int
    ) -> Int32

    private struct Library {
        let preset: PresetFunction
        let streamBufferEncode: StreamBufferEncode
        let rawBufferEncode: RawBufferEncode
    }

    private static let library: Library? = {
        guard let handle = dlopen("/usr/lib/liblzma.5.dylib", RTLD_NOW),
            let preset = dlsym(handle, "lzma_lzma_preset"),
            let stream = dlsym(handle, "lzma_stream_buffer_encode"),
            let raw = dlsym(handle, "lzma_raw_buffer_encode")
        else { return nil }
        return Library(
            preset: unsafeBitCast(preset, to: PresetFunction.self),
            streamBufferEncode: unsafeBitCast(stream, to: StreamBufferEncode.self),
            rawBufferEncode: unsafeBitCast(raw, to: RawBufferEncode.self))
    }()

    private static let lzma1 = UInt64(0x4000_0000_0000_0001)
    private static let lzma1Extended = UInt64(0x4000_0000_0000_0002)
    private static let lzma2 = UInt64(0x21)
    private static let delta = UInt64(0x03)
    private static let unknownID = UInt64.max

    /// The branch filters by name and xz filter ID.
    static let branchFilters: [(String, UInt64)] = [
        ("x86", 0x04), ("powerpc", 0x05), ("ia64", 0x06), ("arm", 0x07), ("armthumb", 0x08), ("sparc", 0x09),
        ("arm64", 0x0A),
    ]

    /// Every fixture for `input`, by name; empty when the system liblzma cannot be loaded.
    static func variants(of input: [UInt8], includingFilters: Bool) -> [(String, [UInt8])] {
        guard library != nil else { return [] }
        var variants: [(String, [UInt8])] = []
        for (name, check) in [("check-none", Int32(0)), ("check-crc32", 1), ("check-crc64", 4), ("check-sha256", 10)] {
            if let encoded = xz(input, check: check, filter: nil) { variants.append(("xz-\(name)", encoded)) }
        }
        if includingFilters {
            for (name, id) in branchFilters {
                if let encoded = xz(input, check: 4, filter: (id, nil)) { variants.append(("xz-\(name)", encoded)) }
            }
            var deltaOptions = [UInt32](repeating: 0, count: 8)
            deltaOptions[1] = 4
            if let encoded = deltaOptions.withUnsafeMutableBytes({ xz(input, check: 1, filter: (delta, $0.baseAddress)) }) {
                variants.append(("xz-delta", encoded))
            }
        }
        if let encoded = alone(input, sizeInHeader: false, endMarker: true) {
            variants.append(("alone-unknown-size", encoded))
        }
        if let encoded = alone(input, sizeInHeader: true, endMarker: true) {
            variants.append(("alone-known-size-end-marker", encoded))
        }
        if let encoded = alone(input, sizeInHeader: true, endMarker: false) {
            variants.append(("alone-known-size", encoded))
        }
        if let encoded = lzip(input) { variants.append(("lzip", encoded)) }
        return variants
    }

    /// LZMA preset 6 options in a zeroed `lzma_options_lzma` (112 bytes in liblzma 5.4.3).
    private static func presetOptions() -> [UInt32] {
        var options = [UInt32](repeating: 0, count: 64)
        _ = options.withUnsafeMutableBytes { library!.preset($0.baseAddress!, 6) }
        return options
    }

    private static func xz(_ input: [UInt8], check: Int32, filter: (UInt64, UnsafeMutableRawPointer?)?) -> [UInt8]? {
        var options = presetOptions()
        return options.withUnsafeMutableBytes { lzmaOptions in
            var chain: [(UInt64, UnsafeMutableRawPointer?)] = []
            if let filter { chain.append(filter) }
            chain.append((lzma2, lzmaOptions.baseAddress))
            chain.append((unknownID, nil))
            return encode(input, chain: chain) { filters, source, count, output, position, capacity in
                library!.streamBufferEncode(filters, check, nil, source, count, output, position, capacity)
            }
        }
    }

    private static func raw(_ input: [UInt8], chain: [(UInt64, UnsafeMutableRawPointer?)]) -> [UInt8]? {
        encode(input, chain: chain) { filters, source, count, output, position, capacity in
            library!.rawBufferEncode(filters, nil, source, count, output, position, capacity)
        }
    }

    private static func encode(
        _ input: [UInt8], chain: [(UInt64, UnsafeMutableRawPointer?)],
        _ call: (UnsafeRawPointer, UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<UInt8>, UnsafeMutablePointer<Int>, Int) -> Int32
    ) -> [UInt8]? {
        // `lzma_filter` is { lzma_vli id; void *options; }.
        var filters = [UInt64](repeating: 0, count: chain.count * 2)
        for (index, (id, options)) in chain.enumerated() {
            filters[index * 2] = id
            filters[index * 2 + 1] = UInt64(UInt(bitPattern: options))
        }
        var output = [UInt8](repeating: 0, count: input.count + input.count / 2 + 65_536)
        var position = 0
        let capacity = output.count
        let status = filters.withUnsafeBytes { filters in
            input.withUnsafeBufferPointer { source in
                output.withUnsafeMutableBufferPointer { destination in
                    call(filters.baseAddress!, source.baseAddress, input.count, destination.baseAddress!, &position, capacity)
                }
            }
        }
        return status == 0 ? Array(output.prefix(position)) : nil
    }

    /// An .lzma file: properties byte, dictionary size, uncompressed size (or all ones), then LZMA1.
    private static func alone(_ input: [UInt8], sizeInHeader: Bool, endMarker: Bool) -> [UInt8]? {
        var options = presetOptions()
        // ext_flags, ext_size_low and ext_size_high follow `depth` at word 11.
        options[12] = endMarker ? 1 : 0
        options[13] = UInt32(truncatingIfNeeded: input.count)
        options[14] = UInt32(truncatingIfNeeded: input.count >> 32)
        let dictionarySize = options[0]
        let (lc, lp, pb) = (options[5], options[6], options[7])
        guard
            let body = options.withUnsafeMutableBytes({ raw(input, chain: [(lzma1Extended, $0.baseAddress), (unknownID, nil)]) })
        else { return nil }
        var header = [UInt8((pb * 5 + lp) * 9 + lc)]
        header += withUnsafeBytes(of: dictionarySize.littleEndian, Array.init)
        let size = sizeInHeader ? UInt64(input.count) : UInt64.max
        header += withUnsafeBytes(of: size.littleEndian, Array.init)
        return header + body
    }

    /// A version 1 lzip member with an 8 MiB dictionary.
    private static func lzip(_ input: [UInt8]) -> [UInt8]? {
        var options = presetOptions()
        options[0] = 1 << 23
        (options[5], options[6], options[7]) = (3, 0, 2)
        guard let body = options.withUnsafeMutableBytes({ raw(input, chain: [(lzma1, $0.baseAddress), (unknownID, nil)]) })
        else { return nil }
        var member: [UInt8] = [0x4C, 0x5A, 0x49, 0x50, 1, 23]
        member += body
        let crc = input.withUnsafeBufferPointer { XZCRC32.checksum($0) }
        member += withUnsafeBytes(of: crc.littleEndian, Array.init)
        member += withUnsafeBytes(of: UInt64(input.count).littleEndian, Array.init)
        member += withUnsafeBytes(of: UInt64(member.count + 8).littleEndian, Array.init)
        return member
    }
}
