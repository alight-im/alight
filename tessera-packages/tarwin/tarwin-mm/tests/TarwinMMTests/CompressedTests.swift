import KCore
import TarwinMM
import Testing

#if canImport(Glibc)
import Glibc
#endif

// Host fixture only. No heap access or scratch allocation in the codec.
struct TestBytes: ByteBuffer {
  var data: [UInt8]
  var size: UInt64
  func byteCount() -> UInt64 { size }
  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < size)
    return data[Int(offset)]
  }
  mutating func putByte(_ offset: UInt64, value: UInt8) {
    precondition(offset < size)
    data[Int(offset)] = value
  }
}

func buffer(_ size: UInt64) -> TestBytes {
  TestBytes(data: Array(repeating: 0, count: Int(size)), size: size)
}

struct TestTable: MatchTable {
  var slots = [UInt16](repeating: 0, count: 4096)
  mutating func clear() { slots = Array(repeating: 0, count: 4096) }
  func previous(_ bucket: UInt16) -> UInt16 { slots[Int(bucket)] }
  mutating func record(_ bucket: UInt16, positionPlusOne: UInt16) {
    slots[Int(bucket)] = positionPlusOne
  }
}

func pageRoundTrip() -> Bool {
  var original = buffer(16384 + 512)
  var packed = buffer(17000)
  var restored = buffer(original.size)
  var table = TestTable()
  var i: UInt64 = 0
  while i < original.size {
    let byte = i < 16384 ? UInt8(i % 37) : UInt8(i & 255)
    original.putByte(i, value: byte)
    i += 1
  }
  let result = compressPage(original, output: &packed, table: &table)
  var ok =
    result.ok && result.count < original.size
    && decompressPage(packed, stored: result.count, output: &restored, logical: original.size)
  i = 0
  while i < original.size {
    if original.byteAt(i) != restored.byteAt(i) { ok = false }
    i += 1
  }
  if decompressPage(packed, stored: result.count - 1, output: &restored, logical: original.size) {
    ok = false
  }
  packed.size = 1
  if compressPage(original, output: &packed, table: &table).ok { ok = false }
  packed.size = 17000
  packed.putByte(0, value: 0)
  packed.putByte(1, value: 0)
  packed.putByte(2, value: 0)
  if decompressPage(packed, stored: 3, output: &restored, logical: 4) { ok = false }
  // liblz4 LZ4_compress_default on 4096 zero bytes (raw block).
  original.size = 4096
  original = buffer(4096)
  let zero = compressPage(original, output: &packed, table: &table)
  if !zero.ok || zero.count != 26 { ok = false }
  i = 0
  while i < 26 {
    var expected: UInt8 = 0
    if i == 0 { expected = 31 }
    if i == 2 { expected = 1 }
    if i >= 4 && i < 19 { expected = 255 }
    if i == 19 { expected = 246 }
    if i == 20 { expected = 80 }
    if packed.byteAt(i) != expected { ok = false }
    i += 1
  }
  return ok
}

private func lz4Fixture(size: Int, shape: Int) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: size)
  var state = UInt64(size &* 77 &+ shape &+ 1)
  for index in bytes.indices {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    switch shape {
    case 0:
      bytes[index] = UInt8((index / 19 + index / 7) & 3)
    case 1:
      bytes[index] = UInt8(truncatingIfNeeded: state >> 24)
    default:
      bytes[index] = index % 97 < 61 ? UInt8((index / 61) & 7) : UInt8(truncatingIfNeeded: state)
    }
  }
  return bytes
}

private func decompressWithTarwinLZ4(_ block: [UInt8], logical: Int) -> [UInt8]? {
  let input = TestBytes(data: block, size: UInt64(block.count))
  var output = buffer(UInt64(logical))
  guard decompressPage(input, stored: UInt64(block.count), output: &output, logical: UInt64(logical))
  else { return nil }
  return output.data
}

#if canImport(Glibc)
private typealias ReferenceLZ4Compress = @convention(c) (
  UnsafeRawPointer?, UnsafeMutableRawPointer?, Int32, Int32
) -> Int32
private typealias ReferenceLZ4Decompress = @convention(c) (
  UnsafeRawPointer?, UnsafeMutableRawPointer?, Int32, Int32
) -> Int32

private func withReferenceLZ4(_ body: (ReferenceLZ4Compress, ReferenceLZ4Decompress) -> Void) {
  var handle: UnsafeMutableRawPointer?
  for name in ["liblz4.so.1", "liblz4.so"] where handle == nil {
    handle = dlopen(name, RTLD_LAZY)
  }
  guard let handle, let compressSymbol = dlsym(handle, "LZ4_compress_default"),
    let decompressSymbol = dlsym(handle, "LZ4_decompress_safe")
  else {
    Issue.record("reference LZ4 library unavailable")
    return
  }
  defer { dlclose(handle) }
  // The symbols are the C functions of these exact signatures in liblz4.
  let compress = unsafeBitCast(compressSymbol, to: ReferenceLZ4Compress.self)
  let decompress = unsafeBitCast(decompressSymbol, to: ReferenceLZ4Decompress.self)
  body(compress, decompress)
}

private func referenceLZ4Compress(
  _ plain: [UInt8], compress: ReferenceLZ4Compress
) -> [UInt8]? {
  let capacity = plain.count + plain.count / 255 + 16
  var packed = [UInt8](repeating: 0, count: capacity)
  let produced = plain.withUnsafeBytes { source in
    packed.withUnsafeMutableBytes { output in
      compress(source.baseAddress, output.baseAddress, Int32(plain.count), Int32(capacity))
    }
  }
  guard produced > 0 else { return nil }
  return Array(packed.prefix(Int(produced)))
}

private func referenceLZ4Decompress(
  _ block: [UInt8], logical: Int, decompress: ReferenceLZ4Decompress
) -> [UInt8]? {
  var plain = [UInt8](repeating: 0, count: logical)
  let produced = block.withUnsafeBytes { source in
    plain.withUnsafeMutableBytes { output in
      decompress(source.baseAddress, output.baseAddress, Int32(block.count), Int32(logical))
    }
  }
  guard produced == logical else { return nil }
  return plain
}
#endif

private func lz4HexBytes(_ hex: String) -> [UInt8] {
  var bytes: [UInt8] = []
  var high: UInt8? = nil
  for scalar in hex.unicodeScalars {
    let nibble: UInt8?
    switch scalar.value {
    case 48...57: nibble = UInt8(scalar.value - 48)
    case 97...102: nibble = UInt8(scalar.value - 87)
    case 65...70: nibble = UInt8(scalar.value - 55)
    case 9, 10, 13, 32: nibble = nil
    default: preconditionFailure("fixture is not hexadecimal")
    }
    guard let nibble else { continue }
    if let highBits = high {
      bytes.append(highBits * 16 + nibble)
      high = nil
    } else {
      high = nibble
    }
  }
  precondition(high == nil)
  return bytes
}

@Test func lz4DecoderReadsReferenceCompressedFixtures() {
  // Raw blocks produced by liblz4's LZ4_compress_default for `lz4Fixture`.
  // Fixture evidence is cross-platform: it does not depend on the host test
  // process being able to resolve a system compression library.
  let cases: [(shape: Int, size: Int, hex: String)] = [
    (
      0, 13,
      #"""
      1200010060010101010101
      """#
    ),
    (
      1, 300,
      #"""
      f0ff1e21ad0293efc9aacbabd8d56df619be569a5e62d99b0e6b5760076ec6a5a71e835c505697dc4be2eb8825011c26bd676a89492920442106fe0e78c4a78ab4abaa90529bc5ea4b124fd5c0386d978e9c5b818796a7f9fe816b48b6a58475b22772004fac3c52efe9f7a288dd66277b1e904acce69552900b12c09e973686ffe89c12b78c06acc0376ca5364b04bb8fe1569f38ebaa076e27a2f72b3d5d80c473cb2f41641adf945e43e802d37522fab729d3eb12b55b669e7c034546f43b4cc41e201bfe44affa2671e15f09fd6f6c95f6330abd33a9e638d8e74eee6c07d79ba293f9cb86061161718acf5e3321450b6be6c6408faa252108b6f0767c473e936ceb21d2bbe63bf350c7f98978ca117125c1af408f183fe0705c038288c6f3a67179e8e0ae43575636770e6577
      """#
    ),
    (
      0, 16_896,
      #"""
      120001001201010010020100220303140012001400110113000d15000013000b1500100212000a1500033c000815000063000b2a00011300026600042a00032800081500008f00001200073f000013000b150007b60000020000520009cb0000020001130002510002e0000002000012000b2a00032800082a00035000000200013d0005f600001200053f000be000012700023c0004e0000015000076000b2a000113000a2a0003280008150003500000020001520005f6000012000554000f0a01ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff4d500202020202
      """#
    ),
  ]
  for entry in cases {
    let block = lz4HexBytes(entry.hex)
    #expect(
      decompressWithTarwinLZ4(block, logical: entry.size) == lz4Fixture(size: entry.size, shape: entry.shape),
      "shape \(entry.shape) size \(entry.size)")
  }
}

@Test func lz4DecoderAcceptsExactEndBoundaryAndRefusesViolations() {
  // A valid boundary block: an eight-literal run, a seven-byte match whose
  // start is exactly twelve bytes before the logical end and whose end is
  // exactly five bytes before it, then the mandatory five final literals.
  let valid: [UInt8] = [
    0x83, 1, 2, 3, 4, 5, 6, 7, 8, 4, 0,
    0x50, 9, 10, 11, 12, 13,
  ]
  #expect(decompressWithTarwinLZ4(valid, logical: 20) != nil)

  // The same shape compressed to only thirteen output bytes has the match
  // start fewer than twelve bytes before the end, so it is not an LZ4 block.
  let lateMatchStart: [UInt8] = [
    0x40, 1, 2, 3, 4, 4, 0,
    0x50, 5, 6, 7, 8, 9,
  ]
  #expect(decompressWithTarwinLZ4(lateMatchStart, logical: 13) == nil)

  // Here the match start satisfies the twelve-byte rule, but the match ends
  // inside the final five output bytes. LZ4 requires those bytes to be
  // literals, so the decoder must refuse the malformed block rather than
  // inventing a private dialect.
  let lateMatchEnd: [UInt8] = [
    0x84, 1, 2, 3, 4, 5, 6, 7, 8, 4, 0,
    0x40, 9, 10, 11, 12,
  ]
  #expect(decompressWithTarwinLZ4(lateMatchEnd, logical: 20) == nil)
}

#if canImport(Glibc)
@Test func lz4BlocksDecodeInBothDirectionsAgainstReferenceLibrary() {
  withReferenceLZ4 { referenceCompress, referenceDecompress in
    for shape in 0..<3 {
      for size in [1, 7, 12, 13, 64, 300, 4_096, 16_896, 32_768] {
        let plain = lz4Fixture(size: size, shape: shape)
        let input = TestBytes(data: plain, size: UInt64(size))
        var packed = buffer(UInt64(size + size / 255 + 16))
        var table = TestTable()
        let compressed = compressPage(input, output: &packed, table: &table)
        #expect(compressed.ok, "shape \(shape) size \(size)")
        guard compressed.ok else { continue }
        let block = Array(packed.data.prefix(Int(compressed.count)))
        #expect(
          referenceLZ4Decompress(block, logical: size, decompress: referenceDecompress) == plain,
          "reference decode shape \(shape) size \(size)")

        guard let referenceBlock = referenceLZ4Compress(plain, compress: referenceCompress)
        else {
          Issue.record("reference compressor failed for shape \(shape) size \(size)")
          continue
        }
        #expect(
          decompressWithTarwinLZ4(referenceBlock, logical: size) == plain,
          "kernel decode shape \(shape) size \(size)")
      }
    }
  }
}
#endif
