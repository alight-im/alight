import Foundation
import XCTest

@testable import KCompression

/// Argument acceptance and return-value parity of the private yzip, cosl,
/// cosmix and zero_coder exports against the platform's libcompression,
/// reached with dlopen/dlsym. Every rule the platform checks — NULL and
/// zero arguments, capacities, geometry, depths, codec files, truncated and
/// corrupted payloads — is exercised with the same arguments on both sides.
///
/// Cases where the platform stops the process (a bounds-check trap) are not
/// called: `cosl_codec_get_decoded_size` with a zero-length source,
/// `cosl_codec_encode` into a zero-byte destination, `cosl_codec_map` of a
/// cosl file cut inside its tables, and the yzip coders with a NULL codec
/// or image. KCompression returns 0 or nil there.
final class PrivateExportAcceptanceParityTests: XCTestCase {
    // MARK: Platform functions

    typealias ZeroCoderFn = @convention(c) (UnsafeMutablePointer<UInt8>, Int, UnsafePointer<UInt8>, Int) -> Int

    typealias ModelCreateFn = @convention(c) (Int32) -> OpaquePointer?
    typealias ModelDestroyFn = @convention(c) (OpaquePointer?) -> Void
    typealias ModelUpdateFn = @convention(c) (OpaquePointer, UnsafeRawPointer?, Int) -> Void
    typealias ModelSaveFn = @convention(c) (OpaquePointer, UnsafePointer<CChar>, UInt32) -> Int32
    typealias CodecMapFn = @convention(c) (UnsafePointer<CChar>) -> OpaquePointer?
    typealias CodecUnmapFn = @convention(c) (OpaquePointer?) -> Void
    typealias CodecIdFn = @convention(c) (OpaquePointer) -> UInt32
    typealias CodecSizeFn = @convention(c) (OpaquePointer, UnsafeRawPointer, Int) -> Int
    typealias CodecCodeFn = @convention(c) (OpaquePointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int

    typealias ImageCreateFn = @convention(c) (UInt32, UInt32, UInt32, UInt32) -> UnsafeMutableRawPointer?
    typealias ImageCreateWithPayloadFn = @convention(c) (UnsafeRawPointer, Int) -> UnsafeMutableRawPointer?
    typealias DestroyFn = @convention(c) (UnsafeMutableRawPointer?) -> Void
    typealias ImageCodeFn = @convention(c) (
        UnsafeMutableRawPointer, UnsafeMutableRawPointer?, UnsafeMutableRawPointer, Int
    ) -> Int
    typealias DescriptorFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer) -> Int32
    typealias PlaneDescriptorFn = @convention(c) (UnsafeMutableRawPointer?, UInt32, UnsafeMutableRawPointer) -> Int32
    typealias MaxPayloadFn = @convention(c) (UnsafeMutableRawPointer?) -> Int
    typealias SetDataFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int) -> Int32
    typealias SetPlaneDataFn = @convention(c) (UnsafeMutableRawPointer?, UInt32, UnsafeMutableRawPointer?, Int, Int) -> Int32
    typealias SetIdentifierFn = @convention(c) (UnsafeMutableRawPointer?, UInt32) -> Void
    typealias CodecCreateFn = @convention(c) (UInt32) -> UnsafeMutableRawPointer?

    struct PlatformFamily {
        let create: ModelCreateFn
        let destroy: ModelDestroyFn
        let update: ModelUpdateFn
        let save: ModelSaveFn
        let map: CodecMapFn
        let unmap: CodecUnmapFn
        let id: CodecIdFn
        let size: CodecSizeFn
        let encode: CodecCodeFn
        let decode: CodecCodeFn
    }

    struct PlatformYZip {
        let create: ImageCreateFn
        let createWithPayload: ImageCreateWithPayloadFn
        let destroy: DestroyFn
        let encode: ImageCodeFn
        let decode: ImageCodeFn
        let descriptor: DescriptorFn
        let planeDescriptor: PlaneDescriptorFn
        let maxPayload: MaxPayloadFn
        let setData: SetDataFn
        let setPlaneData: SetPlaneDataFn
        let setIdentifier: SetIdentifierFn
        let codecCreate: CodecCreateFn
        let codecDestroy: DestroyFn
    }

    /// The KCompression counterparts of one context-model family.
    struct KFamily {
        let name: String
        let create: (Int32) -> OpaquePointer?
        let destroy: (OpaquePointer?) -> Void
        let update: (OpaquePointer, UnsafeRawPointer, Int) -> Void
        let save: (OpaquePointer, UnsafePointer<CChar>, UInt32) -> Int32
        let map: (UnsafePointer<CChar>) -> OpaquePointer?
        let unmap: (OpaquePointer?) -> Void
        let id: (OpaquePointer) -> UInt32
        let size: (OpaquePointer, UnsafeRawPointer, Int) -> Int
        let encode: (OpaquePointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int
        let decode: (OpaquePointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int
    }

    let kFamilies = [
        KFamily(
            name: "cosl", create: cosl_model_create, destroy: cosl_model_destroy, update: cosl_model_update,
            save: cosl_model_save_codec, map: cosl_codec_map, unmap: cosl_codec_unmap, id: cosl_codec_get_id,
            size: cosl_codec_get_decoded_size, encode: cosl_codec_encode, decode: cosl_codec_decode),
        KFamily(
            name: "cosmix", create: cosmix_model_create, destroy: cosmix_model_destroy, update: cosmix_model_update,
            save: cosmix_model_save_codec, map: cosmix_codec_map, unmap: cosmix_codec_unmap, id: cosmix_codec_get_id,
            size: cosmix_codec_get_decoded_size, encode: cosmix_codec_encode, decode: cosmix_codec_decode),
    ]

    var zeroEncode: ZeroCoderFn!
    var zeroDecode: ZeroCoderFn!
    var families: [String: PlatformFamily] = [:]
    var yzip: PlatformYZip!
    var directory: String!

    override func setUpWithError() throws {
        guard let handle = dlopen("/usr/lib/libcompression.dylib", RTLD_NOW) else {
            throw XCTSkip("libcompression unavailable")
        }
        func symbol<T>(_ name: String, _: T.Type) throws -> T {
            guard let pointer = dlsym(handle, name) else { throw XCTSkip("\(name) unavailable") }
            return unsafeBitCast(pointer, to: T.self)
        }
        zeroEncode = try symbol("zero_coder_encode", ZeroCoderFn.self)
        zeroDecode = try symbol("zero_coder_decode", ZeroCoderFn.self)
        for name in ["cosl", "cosmix"] {
            families[name] = PlatformFamily(
                create: try symbol("\(name)_model_create", ModelCreateFn.self),
                destroy: try symbol("\(name)_model_destroy", ModelDestroyFn.self),
                update: try symbol("\(name)_model_update", ModelUpdateFn.self),
                save: try symbol("\(name)_model_save_codec", ModelSaveFn.self),
                map: try symbol("\(name)_codec_map", CodecMapFn.self),
                unmap: try symbol("\(name)_codec_unmap", CodecUnmapFn.self),
                id: try symbol("\(name)_codec_get_id", CodecIdFn.self),
                size: try symbol("\(name)_codec_get_decoded_size", CodecSizeFn.self),
                encode: try symbol("\(name)_codec_encode", CodecCodeFn.self),
                decode: try symbol("\(name)_codec_decode", CodecCodeFn.self))
        }
        yzip = PlatformYZip(
            create: try symbol("yzip_image_create", ImageCreateFn.self),
            createWithPayload: try symbol("yzip_image_create_with_payload", ImageCreateWithPayloadFn.self),
            destroy: try symbol("yzip_image_destroy", DestroyFn.self),
            encode: try symbol("yzip_image_encode", ImageCodeFn.self),
            decode: try symbol("yzip_image_decode", ImageCodeFn.self),
            descriptor: try symbol("yzip_image_get_descriptor", DescriptorFn.self),
            planeDescriptor: try symbol("yzip_image_get_plane_descriptor", PlaneDescriptorFn.self),
            maxPayload: try symbol("yzip_image_get_max_payload_size", MaxPayloadFn.self),
            setData: try symbol("yzip_image_set_data", SetDataFn.self),
            setPlaneData: try symbol("yzip_image_set_plane_data", SetPlaneDataFn.self),
            setIdentifier: try symbol("yzip_image_set_identifier", SetIdentifierFn.self),
            codecCreate: try symbol("yzip_codec_create", CodecCreateFn.self),
            codecDestroy: try symbol("yzip_codec_destroy", DestroyFn.self))
        directory = NSTemporaryDirectory() + "private-export-parity-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(atPath: directory) }
    }

    // MARK: Helpers

    /// Deterministic xorshift bytes.
    struct Generator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return state
        }
        mutating func byte() -> UInt8 { UInt8(truncatingIfNeeded: next() >> 24) }
    }

    func prose(_ count: Int) -> [UInt8] {
        let text = Array("Context models predict each bit from the bytes before it; Mixing weighs SEVERAL orders. ".utf8)
        return (0..<count).map { text[$0 % text.count] ^ UInt8(($0 / text.count) & 1) }
    }

    // MARK: zero_coder

    func zeroCoderInputs() -> [(String, [UInt8])] {
        var inputs: [(String, [UInt8])] = []
        for n in 0...40 {
            var generator = Generator(state: 0x9E37_79B9_7F4A_7C15 ^ UInt64(n * 131))
            inputs.append(("zeros\(n)", [UInt8](repeating: 0, count: n)))
            inputs.append(("dense\(n)", (0..<n).map { _ in generator.byte() | 1 }))
            inputs.append(("sparse\(n)", (0..<n).map { _ in let b = generator.byte(); return b & 3 == 0 ? b : 0 }))
        }
        return inputs
    }

    /// Capacity below 9 fails; fewer than 9 bytes left after any full group
    /// (including the last) fails; the partial tail never needs a check.
    func testZeroCoderEncodeCapacityRules() {
        for (name, input) in zeroCoderInputs() {
            for capacity in 0...(input.count + input.count / 8 + 12) {
                var apple = [UInt8](repeating: 0xEE, count: 96)
                var kcomp = [UInt8](repeating: 0xEE, count: 96)
                let appleCount = input.withUnsafeBufferPointer { source in
                    apple.withUnsafeMutableBufferPointer { zeroEncode($0.baseAddress!, capacity, source.baseAddress!, input.count) }
                }
                let kCount = input.withUnsafeBufferPointer { source in
                    kcomp.withUnsafeMutableBufferPointer {
                        KCompression.zero_coder_encode($0.baseAddress!, capacity, source.baseAddress!, input.count)
                    }
                }
                XCTAssertEqual(kCount, appleCount, "encode \(name) capacity \(capacity)")
                XCTAssertEqual(kcomp.prefix(kCount), apple.prefix(appleCount), "encode bytes \(name) capacity \(capacity)")
            }
        }
    }

    /// Decoding stops when either the source or the destination runs out,
    /// including inside a group whose bitmap promises missing bytes.
    func testZeroCoderDecodeTruncationRules() {
        var streams: [(String, [UInt8], Int)] = []
        for (name, input) in zeroCoderInputs() {
            var encoded = [UInt8](repeating: 0, count: 96)
            let count = input.withUnsafeBufferPointer { source in
                encoded.withUnsafeMutableBufferPointer { zeroEncode($0.baseAddress!, 96, source.baseAddress!, input.count) }
            }
            for sourceSize in 0...count { streams.append((name, Array(encoded.prefix(sourceSize)), input.count + 3)) }
        }
        var generator = Generator(state: 0x1234567)
        for index in 0..<64 {
            let size = Int(generator.next() % 40)
            streams.append(("garbage\(index)", (0..<size).map { _ in generator.byte() }, Int(generator.next() % 90)))
        }
        for (name, stream, maximum) in streams {
            for capacity in 0...maximum {
                var apple = [UInt8](repeating: 0xEE, count: 96)
                var kcomp = [UInt8](repeating: 0xEE, count: 96)
                let padded = stream + [0]
                let appleCount = padded.withUnsafeBufferPointer { source in
                    apple.withUnsafeMutableBufferPointer { zeroDecode($0.baseAddress!, capacity, source.baseAddress!, stream.count) }
                }
                let kCount = padded.withUnsafeBufferPointer { source in
                    kcomp.withUnsafeMutableBufferPointer {
                        KCompression.zero_coder_decode($0.baseAddress!, capacity, source.baseAddress!, stream.count)
                    }
                }
                XCTAssertEqual(kCount, appleCount, "decode \(name) source \(stream.count) capacity \(capacity)")
                XCTAssertEqual(kcomp.prefix(kCount), apple.prefix(appleCount), "decode bytes \(name)")
            }
        }
    }

    // MARK: cosl / cosmix

    /// Levels 0-5 create a model; every other level, negative included, is refused.
    func testContextModelCreateLevels() {
        for k in kFamilies {
            let platform = families[k.name]!
            for level: Int32 in [.min, -1, 0, 1, 2, 3, 4, 5, 6, 7, 255, 256, .max] {
                let apple = platform.create(level)
                let kcomp = k.create(level)
                XCTAssertEqual(kcomp != nil, apple != nil, "\(k.name) level \(level)")
                platform.destroy(apple)
                k.destroy(kcomp)
            }
            platform.destroy(nil)
            k.destroy(nil)
            platform.unmap(nil)
            k.unmap(nil)
        }
    }

    /// Trains a level-0 model on both sides and returns (apple, kcompression) handles.
    func trainedModels(_ k: KFamily) -> (OpaquePointer, OpaquePointer) {
        let platform = families[k.name]!
        let training = prose(20000)
        let apple = platform.create(0)!
        let kcomp = k.create(0)!
        training.withUnsafeBytes {
            platform.update(apple, $0.baseAddress!, 0)
            platform.update(apple, nil, 0)
            k.update(kcomp, $0.baseAddress!, 0)
            platform.update(apple, $0.baseAddress!, $0.count)
            k.update(kcomp, $0.baseAddress!, $0.count)
        }
        return (apple, kcomp)
    }

    /// Saving writes the file in place with fopen("wb"): 0 on success
    /// (devices included), -1 when the path cannot be opened for writing.
    func testContextModelSaveCodecPaths() throws {
        for k in kFamilies {
            let platform = families[k.name]!
            let (apple, kcomp) = trainedModels(k)
            defer {
                platform.destroy(apple)
                k.destroy(kcomp)
            }
            for id: UInt32 in [0, 1, 0xDEAD_BEEF, 0xFFFF_FFFF] {
                let applePath = "\(directory!)/\(k.name)-apple-\(id).codec"
                let kPath = "\(directory!)/\(k.name)-k-\(id).codec"
                XCTAssertEqual(k.save(kcomp, kPath, id), platform.save(apple, applePath, id), "\(k.name) save id \(id)")
                XCTAssertEqual(FileManager.default.contents(atPath: kPath), FileManager.default.contents(atPath: applePath))
                try? FileManager.default.removeItem(atPath: applePath)
                try? FileManager.default.removeItem(atPath: kPath)
            }
            for path in ["\(directory!)/missing-directory/x.codec", directory!, "/dev/null"] {
                XCTAssertEqual(k.save(kcomp, path, 7), platform.save(apple, path, 7), "\(k.name) save \(path)")
            }
            // An existing read-only file is refused and left alone.
            for side in ["apple", "k"] {
                let path = "\(directory!)/\(k.name)-\(side)-readonly.codec"
                FileManager.default.createFile(atPath: path, contents: Data([0x78]), attributes: [.posixPermissions: 0o444])
            }
            XCTAssertEqual(
                k.save(kcomp, "\(directory!)/\(k.name)-k-readonly.codec", 7),
                platform.save(apple, "\(directory!)/\(k.name)-apple-readonly.codec", 7), "\(k.name) read-only")
            XCTAssertEqual(
                FileManager.default.contents(atPath: "\(directory!)/\(k.name)-k-readonly.codec"),
                FileManager.default.contents(atPath: "\(directory!)/\(k.name)-apple-readonly.codec"))
            // An existing longer file is truncated and rewritten.
            for side in ["apple", "k"] {
                FileManager.default.createFile(
                    atPath: "\(directory!)/\(k.name)-\(side)-existing.codec", contents: Data(repeating: 0x41, count: 3_000_000))
            }
            XCTAssertEqual(
                k.save(kcomp, "\(directory!)/\(k.name)-k-existing.codec", 9),
                platform.save(apple, "\(directory!)/\(k.name)-apple-existing.codec", 9), "\(k.name) overwrite")
            XCTAssertEqual(
                FileManager.default.contents(atPath: "\(directory!)/\(k.name)-k-existing.codec"),
                FileManager.default.contents(atPath: "\(directory!)/\(k.name)-apple-existing.codec"))
        }
    }

    /// Writes the platform-trained codec file for `k` and returns its path and bytes.
    func codecFile(_ k: KFamily, id: UInt32 = 0) -> (String, [UInt8]) {
        let platform = families[k.name]!
        let (apple, kcomp) = trainedModels(k)
        let path = "\(directory!)/\(k.name)-\(id).codec"
        _ = platform.save(apple, path, id)
        platform.destroy(apple)
        k.destroy(kcomp)
        return (path, [UInt8](FileManager.default.contents(atPath: path)!))
    }

    /// A codec file needs the family's magic, a level of at most 5 and
    /// exactly the size that level implies; the id is the first word.
    func testContextModelMapFileRules() {
        for k in kFamilies {
            let platform = families[k.name]!
            let (_, file) = codecFile(k)
            let n = file.count
            var variants: [(String, Int, Int, UInt8)] = [
                ("valid", n, -1, 0), ("empty", 0, -1, 0), ("seven", 7, -1, 0), ("minus1", n - 1, -1, 0),
                ("plus1", n + 1, -1, 0), ("plus16", n + 16, -1, 0), ("magic-lo", n, 4, 0x02), ("magic-hi", n, 5, 0x7F),
                ("level6", n, 6, 6), ("level1-for-level0-size", n, 6, 1), ("level-high-byte", n, 7, 1),
                ("id-byte", n, 0, 0x55), ("table-byte", n, 100, 0xAB), ("half", n / 2, -1, 0),
                ("minus-mixer-plus1", n - 0xFFFF, -1, 0),
            ]
            // A cosl file cut inside its order-1 table (or shorter, past the
            // header) traps in the platform's bounds checks.
            if k.name == "cosmix" {
                variants += [
                    ("header-only", 8, -1, 0), ("minus-mixer", n - 0x10000, -1, 0),
                    ("minus-tables", n - 0x18000, -1, 0), ("minus-tables-plus1", n - 0x17FFF, -1, 0),
                ]
            }
            let path = "\(directory!)/\(k.name)-variant.codec"
            for (label, length, offset, value) in variants {
                var bytes = file + [UInt8](repeating: 0, count: 16)
                if offset >= 0 { bytes[offset] = value }
                FileManager.default.createFile(atPath: path, contents: Data(bytes.prefix(length)))
                let apple = platform.map(path)
                let kcomp = k.map(path)
                XCTAssertEqual(kcomp != nil, apple != nil, "\(k.name) map \(label)")
                if let apple, let kcomp { XCTAssertEqual(k.id(kcomp), platform.id(apple), "\(k.name) id \(label)") }
                platform.unmap(apple)
                k.unmap(kcomp)
            }
            for path in ["\(directory!)/does-not-exist.codec", directory!] {
                let apple = platform.map(path)
                let kcomp = k.map(path)
                XCTAssertEqual(kcomp != nil, apple != nil, "\(k.name) map \(path)")
                platform.unmap(apple)
                k.unmap(kcomp)
            }
        }
        // Each family refuses the other's file.
        let (coslPath, _) = codecFile(kFamilies[0])
        let (cosmixPath, _) = codecFile(kFamilies[1])
        XCTAssertEqual(kFamilies[1].map(coslPath) != nil, families["cosmix"]!.map(coslPath) != nil)
        XCTAssertEqual(kFamilies[0].map(cosmixPath) != nil, families["cosl"]!.map(cosmixPath) != nil)
    }

    /// Encoding: a zero-length source gives 0; a stream that does not fit
    /// the destination gives 0 (cosl falls back to raw bytes first).
    func testContextModelEncodeCapacityRules() {
        for k in kFamilies {
            let platform = families[k.name]!
            let (path, _) = codecFile(k)
            let apple = platform.map(path)!
            let kcomp = k.map(path)!
            defer {
                platform.unmap(apple)
                k.unmap(kcomp)
            }
            for (name, input) in contextModelInputs() {
                let full = encoded(platform, apple, input, capacity: 8192).count
                var capacity = k.name == "cosl" ? 1 : 0  // cosl traps on a zero-byte destination
                while capacity <= full + 2 {
                    var appleOut = [UInt8](repeating: 0xEE, count: max(capacity, 1))
                    var kOut = [UInt8](repeating: 0xEE, count: max(capacity, 1))
                    let appleCount = input.withUnsafeBytes { source in
                        appleOut.withUnsafeMutableBytes {
                            platform.encode(apple, $0.baseAddress!, capacity, source.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!, input.count)
                        }
                    }
                    let kCount = input.withUnsafeBytes { source in
                        kOut.withUnsafeMutableBytes {
                            k.encode(kcomp, $0.baseAddress!, capacity, source.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!, input.count)
                        }
                    }
                    XCTAssertEqual(kCount, appleCount, "\(k.name) encode \(name) capacity \(capacity)")
                    XCTAssertEqual(kOut.prefix(kCount), appleOut.prefix(appleCount), "\(k.name) encode bytes \(name)")
                    capacity += capacity > 64 && capacity + 64 < full ? 38 : 1
                }
            }
        }
    }

    func contextModelInputs() -> [(String, [UInt8])] {
        var inputs: [(String, [UInt8])] = []
        for length in [0, 1, 2, 3, 7, 16, 100, 1000, 4096] {
            var generator = Generator(state: 0xC0FFEE + UInt64(length))
            inputs.append(("prose\(length)", prose(length)))
            inputs.append(("random\(length)", (0..<length).map { _ in UInt8(truncatingIfNeeded: generator.next() >> 20) }))
            inputs.append(("ramp\(length)", (0..<length).map { UInt8(truncatingIfNeeded: $0 * 7) }))
        }
        return inputs
    }

    func encoded(_ platform: PlatformFamily, _ codec: OpaquePointer, _ input: [UInt8], capacity: Int) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: capacity)
        let count = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes {
                platform.encode(codec, $0.baseAddress!, capacity, source.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!, input.count)
            }
        }
        return Array(output.prefix(count))
    }

    /// Decoding returns the announced size clipped to the destination; a
    /// truncated source reads its first byte again; a zero-length source
    /// gives 0 for cosl and decodes from the first byte for cosmix.
    func testContextModelDecodeRules() {
        for k in kFamilies {
            let platform = families[k.name]!
            let (path, _) = codecFile(k)
            let apple = platform.map(path)!
            let kcomp = k.map(path)!
            defer {
                platform.unmap(apple)
                k.unmap(kcomp)
            }
            func check(_ label: String, _ stream: [UInt8], sourceSize: Int, capacities: [Int]) {
                // The buffer always holds at least one byte: cosmix reads byte 0 of an empty source.
                let padded = stream + [0]
                if sourceSize > 0 || k.name == "cosmix" {
                    let sizes = padded.withUnsafeBytes {
                        (platform.size(apple, $0.baseAddress!, sourceSize), k.size(kcomp, $0.baseAddress!, sourceSize))
                    }
                    XCTAssertEqual(sizes.1, sizes.0, "\(k.name) size \(label)")
                }
                for capacity in capacities {
                    var appleOut = [UInt8](repeating: 0xEE, count: capacity + 1)
                    var kOut = [UInt8](repeating: 0xEE, count: capacity + 1)
                    let appleCount = padded.withUnsafeBytes { source in
                        appleOut.withUnsafeMutableBytes { platform.decode(apple, $0.baseAddress!, capacity, source.baseAddress!, sourceSize) }
                    }
                    let kCount = padded.withUnsafeBytes { source in
                        kOut.withUnsafeMutableBytes { k.decode(kcomp, $0.baseAddress!, capacity, source.baseAddress!, sourceSize) }
                    }
                    XCTAssertEqual(kCount, appleCount, "\(k.name) decode \(label) capacity \(capacity)")
                    XCTAssertEqual(kOut.prefix(kCount), appleOut.prefix(appleCount), "\(k.name) decode bytes \(label)")
                }
            }
            for (name, input) in contextModelInputs() {
                var stream = encoded(platform, apple, input, capacity: 8192)
                let capacities = [0, 1, input.count / 2, input.count, input.count + 1]
                var sourceSize = k.name == "cosl" ? 1 : 0
                while sourceSize <= stream.count + 1 {
                    check("\(name) source \(sourceSize)", stream, sourceSize: sourceSize, capacities: capacities)
                    sourceSize += sourceSize > 32 && sourceSize + 32 < stream.count ? 30 : 1
                }
                for position in 0..<min(stream.count, 40) {
                    stream[position] ^= 0x5A
                    check("\(name) corrupt \(position)", stream, sourceSize: stream.count, capacities: [input.count])
                    stream[position] ^= 0x5A
                }
            }
            for byte in stride(from: 0, to: 256, by: 17) where k.name == "cosmix" {
                check("empty source byte \(byte)", [UInt8(byte)], sourceSize: 0, capacities: [64])
            }
            if k.name == "cosl" {
                check("empty source", [0x55], sourceSize: 0, capacities: [0, 64])
            }
            var generator = Generator(state: 0xBADC0DE)
            for index in 0..<48 {
                let size = 1 + Int(generator.next() % 64)
                let garbage = (0..<size).map { _ in UInt8(truncatingIfNeeded: generator.next() >> 12) }
                check("garbage \(index)", garbage, sourceSize: size, capacities: [Int(generator.next() % 300)])
            }
        }
    }

    func testContextModelCodecIds() {
        for k in kFamilies {
            let platform = families[k.name]!
            for id: UInt32 in [0, 1, 0xDEAD_BEEF, 0xFFFF_FFFF] {
                let (path, _) = codecFile(k, id: id)
                let apple = platform.map(path)!
                let kcomp = k.map(path)!
                XCTAssertEqual(k.id(kcomp), platform.id(apple), "\(k.name) id \(id)")
                platform.unmap(apple)
                k.unmap(kcomp)
            }
        }
    }

    // MARK: yzip

    struct Descriptor: Equatable {
        var result: Int32
        var bytes: [UInt8]
    }

    struct PlaneDescriptor: Equatable {
        var result: Int32
        var dataOffset: Int?  // relative to the bound buffer
        var rest: [UInt8]
    }

    func appleDescriptor(_ image: UnsafeMutableRawPointer?) -> Descriptor {
        var bytes = [UInt8](repeating: 0xEE, count: 32)
        let result = bytes.withUnsafeMutableBytes { yzip.descriptor(image, $0.baseAddress!) }
        return Descriptor(result: result, bytes: bytes)
    }

    func kDescriptor(_ image: YZipImage?) -> Descriptor {
        var bytes = [UInt8](repeating: 0xEE, count: 32)
        let result = bytes.withUnsafeMutableBytes { yzip_image_get_descriptor(image, $0.baseAddress!) }
        return Descriptor(result: result, bytes: bytes)
    }

    func planeDescriptor(_ result: Int32, _ bytes: [UInt8], base: UnsafeRawPointer?) -> PlaneDescriptor {
        let data = bytes.withUnsafeBytes { $0.load(as: UInt.self) }
        let offset = data == 0 ? nil : Int(bitPattern: data &- UInt(bitPattern: base))
        return PlaneDescriptor(result: result, dataOffset: offset, rest: Array(bytes[8...]))
    }

    func applePlanes(_ image: UnsafeMutableRawPointer?, base: UnsafeRawPointer? = nil) -> [PlaneDescriptor] {
        (UInt32(0)..<5).map { plane in
            var bytes = [UInt8](repeating: 0xEE, count: 32)
            let result = bytes.withUnsafeMutableBytes { yzip.planeDescriptor(image, plane, $0.baseAddress!) }
            return planeDescriptor(result, bytes, base: base)
        }
    }

    func kPlanes(_ image: YZipImage?, base: UnsafeRawPointer? = nil) -> [PlaneDescriptor] {
        (UInt32(0)..<5).map { plane in
            var bytes = [UInt8](repeating: 0xEE, count: 32)
            let result = bytes.withUnsafeMutableBytes { yzip_image_get_plane_descriptor(image, plane, $0.baseAddress!) }
            return planeDescriptor(result, bytes, base: base)
        }
    }

    func assertSameImage(
        _ apple: UnsafeMutableRawPointer?, _ kcomp: YZipImage?, _ label: String,
        appleBase: UnsafeRawPointer? = nil, kBase: UnsafeRawPointer? = nil
    ) {
        XCTAssertEqual(kcomp != nil, apple != nil, "\(label) created")
        XCTAssertEqual(kDescriptor(kcomp), appleDescriptor(apple), "\(label) descriptor")
        XCTAssertEqual(kPlanes(kcomp, base: kBase), applePlanes(apple, base: appleBase), "\(label) planes")
        XCTAssertEqual(yzip_image_get_max_payload_size(kcomp), apple.map { yzip.maxPayload($0) } ?? 0, "\(label) max payload")
    }

    /// Creation: formats 0-16; width and height 1-65535; even widths (and
    /// heights) for subsampled formats, multiples of 2 or 4 for the mosaics;
    /// depth 8-16 by format, validated on its low byte but kept whole.
    func testImageCreateRules() {
        let dims: [UInt32] = [0, 1, 2, 3, 4, 6, 8, 65535, 65536]
        let depths: [UInt32] = [0, 7, 8, 9, 10, 12, 15, 16, 17, 0x108, 0x10C, 0xFFFF_FF10]
        for format in UInt32(0)...18 {
            for width in dims {
                for height in dims {
                    for bits in depths {
                        let apple = yzip.create(width, height, bits, format)
                        let kcomp = yzip_image_create(width, height, bits, format)
                        assertSameImage(apple, kcomp, "create f\(format) w\(width) h\(height) b\(bits)")
                        yzip.destroy(apple)
                    }
                }
            }
        }
        assertSameImage(nil, nil, "null image")
        yzip.destroy(nil)
        yzip.setIdentifier(nil, 5)
        yzip_image_set_identifier(nil, 5)
        for flags: UInt32 in [0, 1, 2, .max] {
            let apple = yzip.codecCreate(flags)
            XCTAssertEqual(yzip_codec_create(flags) != nil, apple != nil, "codec flags \(flags)")
            yzip.codecDestroy(apple)
        }
        yzip.codecDestroy(nil)
    }

    struct Geometry { var format: UInt32, width: UInt32, height: UInt32, bits: UInt32 }

    /// One small image per format and accepted depth.
    func geometries() -> [Geometry] {
        var list: [Geometry] = []
        for format in UInt32(0)...16 {
            for index in 0..<3 {
                var bits = UInt32([8, 10, 16][index])
                if format == 6 || (10...12).contains(format) { bits = [9, 12, 15][index] }
                if [13, 14, 16].contains(format), index > 0 { continue }
                list.append(Geometry(format: format, width: 24, height: 12, bits: bits))
            }
        }
        return list
    }

    func imageBytes(_ image: YZipImage?) -> Int {
        kDescriptor(image).bytes.withUnsafeBytes { Int($0.load(as: UInt64.self)) }
    }

    /// set_data needs an image, a buffer and a nonzero size covering every
    /// plane; a short buffer unbinds every plane. set_plane_data needs a
    /// plane in range, a buffer, a nonzero size, a row stride of at least
    /// the packed row (0 selects it) and size for every row.
    func testImageSetDataRules() {
        let appleBuffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 16, alignment: 16)
        let kBuffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 16, alignment: 16)
        defer {
            appleBuffer.deallocate()
            kBuffer.deallocate()
        }
        for g in geometries() {
            let label = "f\(g.format) b\(g.bits)"
            var apple = yzip.create(g.width, g.height, g.bits, g.format)
            var kcomp = yzip_image_create(g.width, g.height, g.bits, g.format)
            let total = imageBytes(kcomp)
            for size in [0, 1, total - 1, total, total + 1] {
                XCTAssertEqual(
                    yzip_image_set_data(kcomp, kBuffer, size), yzip.setData(apple, appleBuffer, size), "set_data \(label) \(size)")
                assertSameImage(apple, kcomp, "set_data \(label) \(size)", appleBase: appleBuffer, kBase: kBuffer)
            }
            XCTAssertEqual(yzip_image_set_data(kcomp, nil, total), yzip.setData(apple, nil, total), "set_data null data")
            XCTAssertEqual(yzip_image_set_data(nil, kBuffer, total), yzip.setData(nil, appleBuffer, total), "set_data null image")
            yzip.destroy(apple)

            apple = yzip.create(g.width, g.height, g.bits, g.format)
            kcomp = yzip_image_create(g.width, g.height, g.bits, g.format)
            for plane in UInt32(0)..<5 {
                let rest = kPlanes(kcomp)[Int(plane)].rest
                let bytesPerRow = rest.withUnsafeBytes { Int($0.load(fromByteOffset: 8, as: UInt64.self)) }
                let height = rest.withUnsafeBytes { Int($0.load(fromByteOffset: 20, as: UInt32.self)) }
                for rowBytes in [0, bytesPerRow &- 1, bytesPerRow, bytesPerRow + 3, 1 << 20] {
                    let effective = rowBytes != 0 ? rowBytes : bytesPerRow
                    for size in [0, effective &* height &- 1, effective &* height, effective &* height &+ 1] {
                        XCTAssertEqual(
                            yzip_image_set_plane_data(kcomp, plane, kBuffer + 64 * Int(plane), size, rowBytes),
                            yzip.setPlaneData(apple, plane, appleBuffer + 64 * Int(plane), size, rowBytes),
                            "set_plane_data \(label) plane \(plane) stride \(rowBytes) size \(size)")
                    }
                }
                XCTAssertEqual(
                    yzip_image_set_plane_data(kcomp, plane, nil, 100, 0), yzip.setPlaneData(apple, plane, nil, 100, 0),
                    "set_plane_data null data")
            }
            assertSameImage(apple, kcomp, "after set_plane_data \(label)", appleBase: appleBuffer, kBase: kBuffer)
            yzip.setIdentifier(apple, 0xA5A5_F00D)
            yzip_image_set_identifier(kcomp, 0xA5A5_F00D)
            assertSameImage(apple, kcomp, "after set_identifier \(label)", appleBase: appleBuffer, kBase: kBuffer)
            yzip.destroy(apple)
        }
        XCTAssertEqual(yzip_image_set_plane_data(nil, 0, kBuffer, 100, 0), yzip.setPlaneData(nil, 0, appleBuffer, 100, 0))
    }

    func sampleData(_ count: Int, bits: UInt32, seed: UInt64) -> [UInt8] {
        var generator = Generator(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1)
        let mask = bits >= 16 ? UInt64(0xFFFF) : (UInt64(1) << UInt64(bits)) - 1
        var bytes = [UInt8](repeating: 0, count: count)
        if bits <= 8 {
            for index in 0..<count { bytes[index] = UInt8(truncatingIfNeeded: generator.next() & mask) }
        } else {
            for index in stride(from: 0, to: count - 1, by: 2) {
                let value = UInt16(truncatingIfNeeded: generator.next() & mask)
                bytes[index] = UInt8(truncatingIfNeeded: value)
                bytes[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
            }
        }
        return bytes
    }

    /// Encoding needs every plane bound and a capacity covering the header,
    /// each plane's worst-case tables and the coded slices; anything less is 0.
    func testImageEncodeRules() {
        let appleCodec = yzip.codecCreate(0)
        let kCodec = yzip_codec_create(0)
        defer { yzip.codecDestroy(appleCodec) }
        for (index, g) in geometries().enumerated() {
            let label = "f\(g.format) b\(g.bits)"
            let apple = yzip.create(g.width, g.height, g.bits, g.format)!
            let kcomp = yzip_image_create(g.width, g.height, g.bits, g.format)
            defer { yzip.destroy(apple) }
            let total = imageBytes(kcomp)
            var data = sampleData(total, bits: g.bits, seed: UInt64(index + 1))
            let maximum = yzip.maxPayload(apple)
            var appleOut = [UInt8](repeating: 0, count: maximum + 3)
            var kOut = [UInt8](repeating: 0, count: maximum + 3)
            func encode(_ capacity: Int) -> (Int, Int) {
                let a = appleOut.withUnsafeMutableBytes { yzip.encode(apple, appleCodec, $0.baseAddress!, capacity) }
                let k = kOut.withUnsafeMutableBytes { yzip_image_encode(kcomp, kCodec, $0.baseAddress!, capacity) }
                return (a, k)
            }
            var result = encode(maximum)
            XCTAssertEqual(result.1, result.0, "encode unbound \(label)")
            data.withUnsafeMutableBytes {
                _ = yzip.setPlaneData(apple, 0, $0.baseAddress!, total, 0)
                _ = yzip_image_set_plane_data(kcomp, 0, $0.baseAddress!, total, 0)
            }
            result = encode(maximum)
            XCTAssertEqual(result.1, result.0, "encode first plane only \(label)")
            data.withUnsafeMutableBytes {
                _ = yzip.setData(apple, $0.baseAddress!, total)
                _ = yzip_image_set_data(kcomp, $0.baseAddress!, total)
                for capacity in 0...(maximum + 2) {
                    let (a, k) = encode(capacity)
                    XCTAssertEqual(k, a, "encode \(label) capacity \(capacity)")
                    if k != a { break }
                    XCTAssertEqual(kOut.prefix(k), appleOut.prefix(a), "encode bytes \(label) capacity \(capacity)")
                }
            }
        }
    }

    /// Decoding needs a valid payload header whose format, plane count and
    /// per-plane width, height and depth (all 32 bits) match the image, and
    /// every plane bound; truncated or corrupted payloads give 0.
    func testImageDecodeRules() {
        let appleCodecs = [yzip.codecCreate(0), yzip.codecCreate(1)]
        let kCodecs = [yzip_codec_create(0), yzip_codec_create(1)]
        defer { appleCodecs.forEach { yzip.codecDestroy($0) } }
        for (index, g) in geometries().enumerated() {
            let label = "f\(g.format) b\(g.bits)"
            let source = yzip.create(g.width, g.height, g.bits, g.format)!
            let total = imageBytes(yzip_image_create(g.width, g.height, g.bits, g.format))
            var data = sampleData(total, bits: g.bits, seed: UInt64(index + 1))
            var payload = [UInt8](repeating: 0, count: yzip.maxPayload(source))
            let full = data.withUnsafeMutableBytes { samples in
                _ = yzip.setData(source, samples.baseAddress!, total)
                return payload.withUnsafeMutableBytes { yzip.encode(source, appleCodecs[0], $0.baseAddress!, $0.count) }
            }
            yzip.destroy(source)
            payload = Array(payload.prefix(full)) + [0]

            func decode(_ geometry: Geometry, _ bytes: [UInt8], size: Int, codec: Int = 0, bind: Bool = true) -> (Int, Int, Bool) {
                guard let apple = yzip.create(geometry.width, geometry.height, geometry.bits, geometry.format) else {
                    XCTAssertNil(yzip_image_create(geometry.width, geometry.height, geometry.bits, geometry.format))
                    return (-1, -1, true)
                }
                defer { yzip.destroy(apple) }
                let kcomp = yzip_image_create(geometry.width, geometry.height, geometry.bits, geometry.format)
                var appleOut = [UInt8](repeating: 0xEE, count: 1 << 16)
                var kOut = [UInt8](repeating: 0xEE, count: 1 << 16)
                return appleOut.withUnsafeMutableBytes { a in
                    kOut.withUnsafeMutableBytes { k in
                        if bind {
                            _ = yzip.setData(apple, a.baseAddress!, a.count)
                            _ = yzip_image_set_data(kcomp, k.baseAddress!, k.count)
                        }
                        var input = bytes
                        let results = input.withUnsafeMutableBytes { p in
                            (yzip.decode(apple, appleCodecs[codec], p.baseAddress!, size),
                             yzip_image_decode(kcomp, kCodecs[codec], p.baseAddress!, size))
                        }
                        return (results.0, results.1, results.0 == 0 || Array(a) == Array(k))
                    }
                }
            }
            var result = decode(g, payload, size: full, bind: false)
            XCTAssertEqual(result.1, result.0, "decode unbound \(label)")
            for codec in 0..<2 {
                result = decode(g, payload, size: full, codec: codec)
                XCTAssertEqual(result.1, result.0, "decode \(label) codec \(codec)")
                XCTAssertTrue(result.2, "decoded samples \(label)")
            }
            for size in 0...(full + 1) {
                result = decode(g, payload, size: size)
                XCTAssertEqual(result.1, result.0, "decode \(label) truncated to \(size)")
            }
            var position = 0
            while position < full {
                var corrupt = payload
                corrupt[position] ^= 0x5A
                result = decode(g, corrupt, size: full, codec: 1)
                XCTAssertEqual(result.1, result.0, "decode \(label) corrupt \(position)")
                XCTAssertTrue(result.2, "decoded samples \(label) corrupt \(position)")
                position += position >= 64 && position + 16 < full ? 14 : 1
            }
            let mismatches = [
                Geometry(format: g.format, width: g.width + 8, height: g.height, bits: g.bits),
                Geometry(format: g.format, width: g.width, height: g.height + 4, bits: g.bits),
                Geometry(format: g.format, width: g.width, height: g.height, bits: g.bits == 8 ? 12 : 8),
                Geometry(format: g.format == 0 ? 3 : 0, width: g.width, height: g.height, bits: g.bits),
                Geometry(format: g.format == 4 ? 2 : 4, width: g.width, height: g.height, bits: g.bits),
                Geometry(format: g.format, width: g.width, height: g.height, bits: g.bits | 0x100),
            ]
            for (mismatchIndex, mismatch) in mismatches.enumerated() {
                result = decode(mismatch, payload, size: full)
                XCTAssertEqual(result.1, result.0, "decode \(label) mismatch \(mismatchIndex)")
            }
            // Every header byte changed, against both the decoder and create_with_payload.
            let headerSize = 18 + 10 * Int(payload[0x11])
            for headerPosition in 0..<headerSize {
                for value in [0x00, 0xFF, payload[headerPosition] &+ 1, payload[headerPosition] &- 1] as [UInt8] {
                    var mutated = payload
                    mutated[headerPosition] = value
                    result = decode(g, mutated, size: full, codec: 1)
                    XCTAssertEqual(result.1, result.0, "decode \(label) header \(headerPosition)=\(value)")
                    let apple = mutated.withUnsafeBytes { yzip.createWithPayload($0.baseAddress!, full) }
                    let kcomp = mutated.withUnsafeBytes { yzip_image_create_with_payload($0.baseAddress!, full) }
                    assertSameImage(apple, kcomp, "create_with_payload \(label) header \(headerPosition)=\(value)")
                    yzip.destroy(apple)
                }
            }
            for size in 0...min(18 + 10 * 4 + 2, full) {
                let apple = payload.withUnsafeBytes { yzip.createWithPayload($0.baseAddress!, size) }
                let kcomp = payload.withUnsafeBytes { yzip_image_create_with_payload($0.baseAddress!, size) }
                XCTAssertEqual(kcomp != nil, apple != nil, "create_with_payload \(label) size \(size)")
                yzip.destroy(apple)
            }
        }
    }

    /// A depth with bits above the low byte is accepted on its low byte,
    /// reported and used whole by the descriptor and payload bound, and
    /// never matches a payload's 8-bit depth when decoding.
    func testImageWideDepthRules() {
        let appleCodec = yzip.codecCreate(0)
        defer { yzip.codecDestroy(appleCodec) }
        let kCodec = yzip_codec_create(0)
        let apple = yzip.create(24, 12, 0x108, 0)!
        let kcomp = yzip_image_create(24, 12, 0x108, 0)
        defer { yzip.destroy(apple) }
        assertSameImage(apple, kcomp, "depth 0x108")
        var data = sampleData(24 * 12, bits: 8, seed: 7)
        var appleOut = [UInt8](repeating: 0, count: 1 << 16)
        var kOut = [UInt8](repeating: 0, count: 1 << 16)
        data.withUnsafeMutableBytes { samples in
            _ = yzip.setData(apple, samples.baseAddress!, samples.count)
            _ = yzip_image_set_data(kcomp, samples.baseAddress!, samples.count)
            let a = appleOut.withUnsafeMutableBytes { yzip.encode(apple, appleCodec, $0.baseAddress!, $0.count) }
            let k = kOut.withUnsafeMutableBytes { yzip_image_encode(kcomp, kCodec, $0.baseAddress!, $0.count) }
            XCTAssertEqual(k, a, "encode depth 0x108")
            XCTAssertEqual(kOut.prefix(k), appleOut.prefix(a), "encode bytes depth 0x108")
            let decodedApple = appleOut.withUnsafeMutableBytes { yzip.decode(apple, appleCodec, $0.baseAddress!, a) }
            let decodedK = kOut.withUnsafeMutableBytes { yzip_image_decode(kcomp, kCodec, $0.baseAddress!, k) }
            XCTAssertEqual(decodedK, decodedApple, "decode depth 0x108")
        }
    }
}
