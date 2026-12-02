import Foundation
import XCTest

@testable import KCompression

/// Parity of the cosl and cosmix codecs against the platform library, whose
/// entry points are private and reached through dlsym.
final class ContextModelCodecParityTests: XCTestCase {
    private typealias Create = @convention(c) (Int32) -> OpaquePointer?
    private typealias Update = @convention(c) (OpaquePointer, UnsafeRawPointer, Int) -> Int
    private typealias Save = @convention(c) (OpaquePointer, UnsafePointer<CChar>, UInt32) -> Int
    private typealias Destroy = @convention(c) (OpaquePointer) -> Void
    private typealias Map = @convention(c) (UnsafePointer<CChar>) -> OpaquePointer?
    private typealias Unmap = @convention(c) (OpaquePointer) -> Void
    private typealias Encode = @convention(c) (OpaquePointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int

    private struct Platform {
        let library = dlopen("/usr/lib/libcompression.dylib", RTLD_NOW)
        let family: String

        func function<F>(_ name: String, as type: F.Type) -> F {
            unsafeBitCast(dlsym(library, "\(family)_\(name)")!, to: type)
        }

        /// Trains a model on `training`, saves it to a codec file and returns its path.
        func codecFile(level: Int32, training: [UInt8], id: UInt32, chunks: Int = 1) -> String {
            let path = NSTemporaryDirectory() + "\(family)-\(level)-\(UUID().uuidString).codec"
            let model = function("model_create", as: Create.self)(level)!
            for chunk in trainingChunks(training, chunks) {
                _ = chunk.withUnsafeBytes { function("model_update", as: Update.self)(model, $0.baseAddress!, $0.count) }
            }
            _ = function("model_save_codec", as: Save.self)(model, path, id)
            function("model_destroy", as: Destroy.self)(model)
            return path
        }

        func encode(_ input: [UInt8], codecPath: String, capacity: Int? = nil) -> [UInt8] {
            let codec = function("codec_map", as: Map.self)(codecPath)!
            defer { function("codec_unmap", as: Unmap.self)(codec) }
            var output = [UInt8](repeating: 0, count: capacity ?? input.count * 2 + 1_024)
            let count = output.withUnsafeMutableBytes { destination in
                input.withUnsafeBytes { source in
                    function("codec_encode", as: Encode.self)(
                        codec, destination.baseAddress!, destination.count, source.baseAddress!, source.count)
                }
            }
            return Array(output.prefix(count))
        }
    }

    private struct Family {
        let name: String
        let map: (UnsafePointer<CChar>) -> OpaquePointer?
        let unmap: (OpaquePointer?) -> Void
        let id: (OpaquePointer) -> UInt32
        let size: (OpaquePointer, UnsafeRawPointer, Int) -> Int
        let decode: (OpaquePointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int
        let encode: (OpaquePointer, UnsafeMutableRawPointer, Int, UnsafeRawPointer, Int) -> Int
        let create: (Int32) -> OpaquePointer?
        let update: (OpaquePointer, UnsafeRawPointer, Int) -> Void
        let save: (OpaquePointer, UnsafePointer<CChar>, UInt32) -> Int32
        let destroy: (OpaquePointer?) -> Void
    }

    private let families = [
        Family(
            name: "cosl", map: cosl_codec_map, unmap: cosl_codec_unmap, id: cosl_codec_get_id,
            size: cosl_codec_get_decoded_size, decode: cosl_codec_decode, encode: cosl_codec_encode,
            create: cosl_model_create, update: cosl_model_update, save: cosl_model_save_codec,
            destroy: cosl_model_destroy),
        Family(
            name: "cosmix", map: cosmix_codec_map, unmap: cosmix_codec_unmap, id: cosmix_codec_get_id,
            size: cosmix_codec_get_decoded_size, decode: cosmix_codec_decode, encode: cosmix_codec_encode,
            create: cosmix_model_create, update: cosmix_model_update, save: cosmix_model_save_codec,
            destroy: cosmix_model_destroy),
    ]

    private func inputs() -> [(String, [UInt8])] {
        var generator = SystemRandomNumberGenerator()
        let prose = "Context models predict each bit from the bytes before it; Mixing weighs SEVERAL orders. "
        var cases: [(String, [UInt8])] = [
            ("prose", Array(String(repeating: prose, count: 60).utf8)),
            ("utf8", Array(String(repeating: "Größe état € naïve CAFÉ — ", count: 80).utf8)),
            ("random", (0..<3_000).map { _ in UInt8.random(in: 0...255, using: &generator) }),
            ("one", [0x41]),
        ]
        if let binary = FileManager.default.contents(atPath: "/bin/ls") {
            cases.append(("binary", Array([UInt8](binary)[20_000..<32_000])))
        }
        return cases
    }

    private func training() -> [UInt8] {
        let text = "The platform trains a model on sample data, then saves it as a codec file. "
        return Array(String(repeating: text, count: 200).utf8)
    }

    func testKCompressionDecodesPlatformStreams() {
        for family in families {
            let platform = Platform(family: family.name)
            for level: Int32 in [0, 2] {
                let path = platform.codecFile(level: level, training: training(), id: 0x1234_abcd)
                defer { try? FileManager.default.removeItem(atPath: path) }
                guard let codec = family.map(path) else {
                    XCTFail("\(family.name) level \(level): map failed")
                    continue
                }
                defer { family.unmap(codec) }
                XCTAssertEqual(family.id(codec), 0x1234_abcd)
                for (name, input) in inputs() {
                    let stream = platform.encode(input, codecPath: path)
                    let label = "\(family.name) level \(level) \(name)"
                    XCTAssertEqual(stream.withUnsafeBytes { family.size(codec, $0.baseAddress!, $0.count) }, input.count, label)
                    for capacity in [input.count, input.count / 2, input.count + 10] where capacity > 0 {
                        var output = [UInt8](repeating: 0, count: capacity)
                        let count = output.withUnsafeMutableBytes { destination in
                            stream.withUnsafeBytes { source in
                                family.decode(codec, destination.baseAddress!, capacity, source.baseAddress!, source.count)
                            }
                        }
                        XCTAssertEqual(count, min(capacity, input.count), "\(label) size at \(capacity)")
                        XCTAssertEqual(Array(output.prefix(count)), Array(input.prefix(count)), "\(label) at \(capacity)")
                    }
                }
            }
        }
    }

    func testMalformedCodecFilesAreRejected() {
        for family in families {
            let path = NSTemporaryDirectory() + "\(family.name)-bad-\(UUID().uuidString).codec"
            defer { try? FileManager.default.removeItem(atPath: path) }
            FileManager.default.createFile(atPath: path, contents: Data([1, 2, 3, 4, 0, 0x10, 0, 0]))
            XCTAssertNil(family.map(path), family.name)
            XCTAssertNil(family.map("/nonexistent/\(family.name).codec"), family.name)
        }
    }

    func testEncodeIsByteExactWithPlatform() {
        for family in families {
            let platform = Platform(family: family.name)
            for level: Int32 in [0, 3] {
                let path = platform.codecFile(level: level, training: training(), id: 7)
                defer { try? FileManager.default.removeItem(atPath: path) }
                guard let codec = family.map(path) else {
                    XCTFail("\(family.name) level \(level): map failed")
                    continue
                }
                defer { family.unmap(codec) }
                for (name, input) in inputs() {
                    let full = platform.encode(input, codecPath: path)
                    for capacity in [input.count * 2 + 1_024, full.count, full.count - 1, input.count / 2] where capacity > 0 {
                        let expected = platform.encode(input, codecPath: path, capacity: capacity)
                        var output = [UInt8](repeating: 0, count: capacity)
                        let count = output.withUnsafeMutableBytes { destination in
                            input.withUnsafeBytes { source in
                                family.encode(codec, destination.baseAddress!, capacity, source.baseAddress!, source.count)
                            }
                        }
                        XCTAssertEqual(
                            Array(output.prefix(count)), expected,
                            "\(family.name) level \(level) \(name) at capacity \(capacity)")
                    }
                }
            }
        }
    }

    func testTrainedCodecFilesAreByteExact() {
        var trainingSets = [("text", training())]
        if let binary = FileManager.default.contents(atPath: "/bin/ls") {
            trainingSets.append(("binary", Array([UInt8](binary)[4_000..<16_000])))
        }
        for family in families {
            let platform = Platform(family: family.name)
            for level: Int32 in [0, 2] {
                for (name, data) in trainingSets {
                    let expectedPath = platform.codecFile(level: level, training: data, id: 0xfeed_0001, chunks: 2)
                    defer { try? FileManager.default.removeItem(atPath: expectedPath) }
                    let path = NSTemporaryDirectory() + "k-\(family.name)-\(UUID().uuidString).codec"
                    defer { try? FileManager.default.removeItem(atPath: path) }
                    let model = family.create(level)!
                    for chunk in trainingChunks(data, 2) {
                        chunk.withUnsafeBytes { family.update(model, $0.baseAddress!, $0.count) }
                    }
                    XCTAssertEqual(family.save(model, path, 0xfeed_0001), 0)
                    family.destroy(model)
                    XCTAssertEqual(
                        FileManager.default.contents(atPath: path), FileManager.default.contents(atPath: expectedPath),
                        "\(family.name) level \(level) \(name) codec file")
                }
            }
            XCTAssertNil(family.create(6), family.name)
            XCTAssertNil(family.create(-1), family.name)
        }
    }
}

/// Splits training data into `count` consecutive pieces.
private func trainingChunks(_ data: [UInt8], _ count: Int) -> [[UInt8]] {
    let size = (data.count + count - 1) / count
    return stride(from: 0, to: data.count, by: size).map { Array(data[$0..<min($0 + size, data.count)]) }
}
