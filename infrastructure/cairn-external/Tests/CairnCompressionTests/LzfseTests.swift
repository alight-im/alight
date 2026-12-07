@testable import CairnCompression
import Foundation
import Testing

/// Deterministic bytes: compressible structure with some noise, so a stream
/// spans several output chunks.
private func sample(count: Int, seed: UInt64 = 0x9E37_79B9_7F4A_7C15) -> Data {
  var state = seed
  var bytes = [UInt8]()
  bytes.reserveCapacity(count)
  for index in 0..<count {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    bytes.append(index % 7 == 0 ? UInt8(truncatingIfNeeded: state >> 56) : UInt8(index % 251))
  }
  return Data(bytes)
}

@Suite struct LzfseTests {
  /// Unpacking file to file, a stretch at a time, gives what unpacking in
  /// memory gives, for packs joined from several streams too, and stops at
  /// its limit.
  @Test func fileToFileUnpackingMatchesUnpackingInMemory() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lzfse-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
      do { try FileManager.default.removeItem(at: directory) } catch { Issue.record("remove: \(error)") }
    }
    let original = sample(count: 9 << 20)
    // Two streams joined as the streamed pack writes them.
    let half = original.count / 2
    var packed = try Lzfse.compress(original.prefix(half)).dropLast(Lzfse.endOfStreamBlock.count)
    packed.append(try Lzfse.compress(original.suffix(from: half)))
    let input = directory.appendingPathComponent("packed")
    let output = directory.appendingPathComponent("raw")
    try Data(packed).write(to: input)
    let written = try Lzfse.decompress(file: input, into: output, upTo: 16 << 20, stride: 1 << 20)
    #expect(written == original.count)
    #expect(try Data(contentsOf: output) == original)
    #expect(try Lzfse.decompress(Data(packed), upTo: Int.max) == original)
    #expect(throws: PackCompressionError.self) {
      try Lzfse.decompress(file: input, into: output, upTo: 1 << 20, stride: 1 << 18)
    }
  }

  @Test func testPortableCodecInteroperatesAndHonorsTheOutputLimit() throws {
    let data = Data(repeating: 0x41, count: 160 * 1024)
    let native = try Lzfse.compress(data)
    #expect(try PortableLzfse.decompress(native, upTo: data.count) == data)

    let portable = try PortableLzfse.compress(data)
    #expect(try Lzfse.decompress(portable, upTo: data.count) == data)
    #expect(throws: PackCompressionError.overLimit(data.count - 1)) {
      try PortableLzfse.decompress(native, upTo: data.count - 1)
    }
    #expect(try PortableLzfse.decompress(PortableLzfse.compress(Data()), upTo: 0).isEmpty)
  }
  @Test func testRoundTripsEmptySmallAndMultiChunkData() throws {
    for original in [Data(), Data("cairn".utf8), sample(count: 5 << 20)] {
      let packed = try Lzfse.compress(original)
      #expect(PackEncoding.of(packed) == .lzfse)
      #expect(try Lzfse.decompress(packed, upTo: Int.max) == original)
    }
  }

  @Test func testCompressesRepetitiveData() throws {
    let original = Data(repeating: 0x61, count: 1 << 20)
    #expect(try Lzfse.compress(original).count < original.count / 100)
  }

  @Test func testMagicTellsZstdFromLzfse() throws {
    #expect(PackEncoding.of(Data([0x28, 0xB5, 0x2F, 0xFD, 0x00])) == .zstd)
    #expect(PackEncoding.of(try Lzfse.compress(Data("x".utf8))) == .lzfse)
    #expect(PackEncoding.of(Data("not packed".utf8)) == nil)
    #expect(PackEncoding.of(Data([0x62, 0x76])) == nil)
  }

  @Test func testZstdIsRefusedAsOlderCairn() {
    #expect(throws: PackCompressionError.notLzfse(found: .zstd)) {
      try Lzfse.decompress(Data([0x28, 0xB5, 0x2F, 0xFD, 0x00, 0x00]), upTo: Int.max)
    }
    #expect(PackCompressionError.notLzfse(found: .zstd).description.contains("older Cairn"))
  }

  @Test func testGarbageIsNotLzfse() {
    #expect(throws: PackCompressionError.notLzfse(found: nil)) {
      try Lzfse.decompress(Data("garbage bytes".utf8), upTo: Int.max)
    }
  }

  @Test func testUnpackingStopsAtTheLimit() throws {
    let packed = try Lzfse.compress(Data(repeating: 0, count: 4 << 20))
    #expect(throws: PackCompressionError.overLimit(1 << 20)) {
      try Lzfse.decompress(packed, upTo: 1 << 20)
    }
    #expect(try Lzfse.decompress(packed, upTo: 4 << 20).count == 4 << 20)
  }

  @Test func testCutShortStreamFails() throws {
    let packed = try Lzfse.compress(sample(count: 200_000))
    #expect(throws: PackCompressionError.self) {
      try Lzfse.decompress(packed.prefix(packed.count / 2), upTo: Int.max)
    }
  }

  @Test func testTrailingBytesFail() throws {
    var packed = try Lzfse.compress(Data("payload".utf8))
    packed.append(contentsOf: [1, 2, 3, 4])
    #expect(throws: PackCompressionError.trailingData) {
      try Lzfse.decompress(packed, upTo: Int.max)
    }
  }

  @Test func testAcceptHeaderParsing() {
    #expect(PackEncoding.asksForLzfse("lzfse"))
    #expect(PackEncoding.asksForLzfse("zstd, LZFSE"))
    #expect(!PackEncoding.asksForLzfse("zstd"))
    #expect(!PackEncoding.asksForLzfse(nil))
    #expect(!PackEncoding.asksForLzfse("lzfse2"))
  }
}

/// Bytes that do not compress, so the encoder stores them raw.
private func noise(count: Int, seed: UInt64) -> Data {
  var state = seed
  return Data((0..<count).map { _ in
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return UInt8(truncatingIfNeeded: state >> 33)
  })
}

/// A pack streamed as the Linux server writes it — each piece packed by the
/// portable codec, its end block dropped, one end block after the last —
/// unpacks whole with both decoders, whatever kind of block each piece is.
@Test func testPortablePiecesJoinedAsTheServerStreamsThemUnpackWithEveryDecoder() throws {
  let pieces = [
    Data("cairn".utf8), sample(count: 3000), noise(count: 100_000, seed: 1),
    sample(count: 5 << 20), noise(count: 7, seed: 2), sample(count: 70_000, seed: 3),
  ]
  var packed = Data()
  for piece in pieces {
    packed.append(try PortableLzfse.compress(piece).dropLast(Lzfse.endOfStreamBlock.count))
  }
  packed.append(contentsOf: Lzfse.endOfStreamBlock)
  let original = pieces.reduce(Data(), +)
  #expect(try PortableLzfse.decompress(packed, upTo: Int.max) == original)
  #expect(try Lzfse.decompress(packed, upTo: Int.max) == original)
}
