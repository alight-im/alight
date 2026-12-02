import Foundation
import XCTest

@testable import TRFS

// Test-only fixed keys. Production resolves a retained key object instead.
// Pure-Swift AES-256 block cipher for the test cipher only. Production uses
// the CPU's AES instructions through the kernel cipher binding.
private enum TestAES256 {
  static func xtime(_ x: UInt8) -> UInt8 { (x << 1) ^ (x & 0x80 != 0 ? 0x1b : 0) }
  static func mul(_ a: UInt8, _ b: UInt8) -> UInt8 {
    var r = UInt8(0), x = a, y = b
    for _ in 0..<8 {
      if y & 1 != 0 { r ^= x }
      x = xtime(x)
      y >>= 1
    }
    return r
  }
  static func inverse(_ x: UInt8) -> UInt8 {
    if x == 0 { return 0 }
    var i = UInt8(1)
    while true {
      if mul(x, i) == 1 { return i }
      if i == UInt8.max { return 0 }
      i += 1
    }
  }
  static func rotate(_ x: UInt8, _ n: UInt8) -> UInt8 { (x << n) | (x >> (8 - n)) }
  static let sbox: [UInt8] = (0...255).map { i in
    let x = inverse(UInt8(i))
    return x ^ rotate(x, 1) ^ rotate(x, 2) ^ rotate(x, 3) ^ rotate(x, 4) ^ 0x63
  }
  static let invsbox: [UInt8] = {
    var t = [UInt8](repeating: 0, count: 256)
    for i in 0...255 { t[Int(sbox[i])] = UInt8(i) }
    return t
  }()
  static func expand(_ key: [UInt8]) -> [[UInt8]] {
    var w = [[UInt8]](repeating: [0, 0, 0, 0], count: 60)
    for i in 0..<8 { w[i] = [key[4 * i], key[4 * i + 1], key[4 * i + 2], key[4 * i + 3]] }
    let rcon: [UInt8] = [1, 2, 4, 8, 16, 32, 64]
    for i in 8..<60 {
      var t = w[i - 1]
      if i % 8 == 0 {
        t = [t[1], t[2], t[3], t[0]].map { sbox[Int($0)] }
        t[0] ^= rcon[i / 8 - 1]
      } else if i % 8 == 4 {
        t = t.map { sbox[Int($0)] }
      }
      w[i] = (0..<4).map { w[i - 8][$0] ^ t[$0] }
    }
    return w
  }
  static func addRound(_ s: inout [UInt8], _ w: [[UInt8]], _ r: Int) {
    for c in 0..<4 { for i in 0..<4 { s[4 * c + i] ^= w[4 * r + c][i] } }
  }
  static func shiftRows(_ s: inout [UInt8], inv: Bool) {
    var t = s
    for r in 1..<4 {
      for c in 0..<4 {
        t[4 * c + r] = s[4 * ((c + (inv ? 4 - r : r)) % 4) + r]
      }
    }
    s = t
  }
  static func mixColumns(_ s: inout [UInt8], inv: Bool) {
    for c in 0..<4 {
      let col = (0..<4).map { s[4 * c + $0] }
      let k: [UInt8] = inv ? [14, 11, 13, 9] : [2, 3, 1, 1]
      for r in 0..<4 {
        s[4 * c + r] = mul(k[(0 - r + 4) % 4], col[0]) ^ mul(k[(1 - r + 4) % 4], col[1])
          ^ mul(k[(2 - r + 4) % 4], col[2]) ^ mul(k[(3 - r + 4) % 4], col[3])
      }
    }
  }
  static func crypt(_ input: [UInt8], key: [UInt8], decrypt: Bool) -> [UInt8] {
    let w = expand(key)
    var s = input
    if decrypt {
      addRound(&s, w, 14)
      for r in stride(from: 13, through: 1, by: -1) {
        shiftRows(&s, inv: true)
        for i in 0..<16 { s[i] = invsbox[Int(s[i])] }
        addRound(&s, w, r)
        mixColumns(&s, inv: true)
      }
      shiftRows(&s, inv: true)
      for i in 0..<16 { s[i] = invsbox[Int(s[i])] }
      addRound(&s, w, 0)
    } else {
      addRound(&s, w, 0)
      for r in 1..<14 {
        for i in 0..<16 { s[i] = sbox[Int(s[i])] }
        shiftRows(&s, inv: false)
        mixColumns(&s, inv: false)
        addRound(&s, w, r)
      }
      for i in 0..<16 { s[i] = sbox[Int(s[i])] }
      shiftRows(&s, inv: false)
      addRound(&s, w, 14)
    }
    return s
  }
}
private struct HostAES: XtsCipher {
  let keyObject: UInt64 = 123
  func aes(_ b: CipherBlock, keyByte: UInt8, decrypt: Bool) -> CipherBlock? {
    var source = (b.low.littleEndian, b.high.littleEndian)
    var result = (UInt64(0), UInt64(0))
    let key = [UInt8](repeating: keyByte, count: 32)
    withUnsafeBytes(of: &source) { s in
      withUnsafeMutableBytes(of: &result) { d in
        let out = TestAES256.crypt(Array(s), key: key, decrypt: decrypt)
        out.withUnsafeBytes { d.copyMemory(from: $0) }
      }
    }
    return CipherBlock(low: .init(littleEndian: result.0), high: .init(littleEndian: result.1))
  }
  func data(_ b: CipherBlock, decrypt: Bool) -> CipherBlock? {
    aes(b, keyByte: 17, decrypt: decrypt)
  }
  func encryptTweak(_ b: CipherBlock) -> CipherBlock? { aes(b, keyByte: 34, decrypt: false) }
}
private final class CipherDisk: TrfsRetiredBlockIO {
  let blocks: UInt64 = 16, stage: SectorPin
  let partition = TrfsPartitionIdentity(low: 0x7005, high: 0x1111)!
  var disk = [Data](repeating: Data(repeating: 0, count: 4096), count: 16), short = false
  init(_ pin: SectorPin) { stage = pin }
  func transfer(_ block: UInt64, physical: UInt64, count: Int, read: Bool) -> Int? {
    XCTAssertEqual(physical, stage.physical)
    XCTAssertEqual(count, 4096)
    guard block < blocks else { return nil }
    if read {
      disk[Int(block)].copyBytes(to: stage.bytes)
    } else {
      disk[Int(block)] = Data(stage.bytes)
    }
    return short ? 4095 : 4096
  }
  func flush() -> Bool { true }
  func erase(_ b: UnsafeMutableRawBufferPointer) {
    b.initializeMemory(as: UInt8.self, repeating: 0)
  }
}
final class EncryptedVolumeTests: XCTestCase {
  func testEncryptedAnchorsAndPayloadThroughRemountAndShortRead() throws {
    let pages = (0..<4).map { _ in
      UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    }
    defer { for p in pages { p.deallocate() } }
    let cache = SectorPin(physical: 0x1000, bytes: pages[0])!
    let stage = SectorPin(physical: 0x2000, bytes: pages[1])!
    let d = CipherDisk(stage)
    var key = HostAES()
    let keyObject = key.keyObject
    try withUnsafeMutablePointer(to: &key) { k in
      let binding = try XCTUnwrap(
        TrfsVolumeCryptoBinding(
          partition: d.partition, keyEpoch: 9, keyObject: keyObject, blocks: d.blocks))
      let media = try XCTUnwrap(
        TrfsEncryptedMedia(
          io: d, cipher: k, privatePage: cache, ciphertext: stage, binding: binding))
      pages[3].initializeMemory(as: UInt8.self, repeating: 0)
      // Explicit privileged provisioning of the *plaintext* blank anchors.
      XCTAssertTrue(media.write(0, from: .init(pages[3])))
      XCTAssertTrue(media.write(1, from: .init(pages[3])))
      XCTAssertNotEqual(d.disk[0], d.disk[1])  // same plaintext, distinct tweaks
      XCTAssertFalse(media.write(2, from: .init(stage.bytes)))
      var v = TrfsVolume(media: media, scratch: pages[2])!
      XCTAssertTrue(v.formatBlank())
      let name = Array("private-name".utf8)
      let content = Data(repeating: 0xa7, count: 4096)
      let id = try XCTUnwrap(v.create(1, name: name, kind: .file))
      XCTAssertTrue(content.withUnsafeBytes { v.writePage(id, index: 0, bytes: $0) })
      let root = try XCTUnwrap(v.snapshot)
      for page in d.disk {
        XCTAssertNotEqual(page, content)
        XCTAssertNil(page.range(of: Data(name)))
        XCTAssertNil(page.range(of: Data("TRFS".utf8)))
      }
      var reader = TrfsVolume(media: media, scratch: pages[2])!
      XCTAssertTrue(reader.mount(expected: root.digest))
      XCTAssertEqual(reader.lookup(1, name: name, in: root), .file(id))
      XCTAssertEqual(reader.readPage(id, index: 0, in: root, into: pages[3]), 4096)
      XCTAssertEqual(Data(pages[3]), content)
      d.short = true
      pages[3].initializeMemory(as: UInt8.self, repeating: 0xce)
      XCTAssertNil(reader.readPage(id, index: 0, in: root, into: pages[3]))
      XCTAssertTrue(pages[3].allSatisfy { $0 == 0xce })
      XCTAssertTrue(cache.bytes.allSatisfy { $0 == 0 })
      XCTAssertTrue(stage.bytes.allSatisfy { $0 == 0 })
    }
  }

  func testEncryptedMediaRequiresTheExactTrustedPartitionGeometryAndKeyObject() throws {
    let pages = (0..<3).map { _ in
      UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    }
    defer { for p in pages { p.deallocate() } }
    let cache = SectorPin(physical: 0x1000, bytes: pages[0])!
    let stage = SectorPin(physical: 0x2000, bytes: pages[1])!
    let disk = CipherDisk(stage)
    var key = HostAES()
    let partition = try XCTUnwrap(TrfsPartitionIdentity(low: 0x7005, high: 0x1111))
    let wrongPartition = try XCTUnwrap(TrfsPartitionIdentity(low: 0x7005, high: 0x2222))
    let keyObject = key.keyObject
    let good = try XCTUnwrap(
      TrfsVolumeCryptoBinding(partition: partition, keyEpoch: 4, keyObject: keyObject, blocks: 16))
    try withUnsafeMutablePointer(to: &key) { cipher in
      XCTAssertNotNil(
        TrfsEncryptedMedia(
          io: disk, cipher: cipher, privatePage: cache, ciphertext: stage, binding: good))
      for binding in [
        TrfsVolumeCryptoBinding(
          partition: wrongPartition, keyEpoch: 4, keyObject: keyObject, blocks: 16),
        TrfsVolumeCryptoBinding(
          partition: partition, keyEpoch: 4, keyObject: keyObject, blocks: 15),
        TrfsVolumeCryptoBinding(
          partition: partition, keyEpoch: 4, keyObject: keyObject + 1, blocks: 16),
      ] {
        let bound = try XCTUnwrap(binding)
        XCTAssertNil(
          TrfsEncryptedMedia(
            io: disk, cipher: cipher, privatePage: cache, ciphertext: stage, binding: bound))
      }
      XCTAssertNil(TrfsVolumeCryptoBinding(partition: partition, keyEpoch: 0, keyObject: 1, blocks: 16))
      XCTAssertNil(TrfsVolumeCryptoBinding(partition: partition, keyEpoch: 1, keyObject: 0, blocks: 16))
      XCTAssertNil(TrfsVolumeCryptoBinding(partition: partition, keyEpoch: 1, keyObject: 1, blocks: 3))
    }
  }

  func testInlineEncryptionProgramsOnlyTheBoundWrappedKeyAndRetiresPlaintextPin() throws {
    let pages = (0..<3).map { _ in
      UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    }
    defer { for p in pages { p.deallocate() } }
    let plaintext = SectorPin(physical: 0x2000, bytes: pages[0])!
    let output = pages[1]
    let input = pages[2]
    let disk = CipherDisk(plaintext)
    let binding = try XCTUnwrap(
      TrfsVolumeCryptoBinding(
        partition: disk.partition, keyEpoch: 12, keyObject: 77, blocks: disk.blocks))
    var programmed: TrfsVolumeCryptoBinding?
    let media = try XCTUnwrap(
      TrfsInlineEncryptedMedia(io: disk, plaintext: plaintext, binding: binding) {
        programmed = $0
        return $0 == binding
      })
    XCTAssertEqual(programmed, binding)
    input.initializeMemory(as: UInt8.self, repeating: 0x5a)
    XCTAssertTrue(media.write(3, from: .init(input)))
    XCTAssertTrue(plaintext.bytes.allSatisfy { $0 == 0 })
    output.initializeMemory(as: UInt8.self, repeating: 0xaa)
    XCTAssertTrue(media.read(3, into: output))
    XCTAssertTrue(output.allSatisfy { $0 == 0x5a })
    XCTAssertTrue(plaintext.bytes.allSatisfy { $0 == 0 })
    XCTAssertFalse(media.write(disk.blocks, from: .init(input)))
    XCTAssertFalse(media.read(3, into: plaintext.bytes))

    let wrongGeometry = try XCTUnwrap(
      TrfsVolumeCryptoBinding(partition: disk.partition, keyEpoch: 12, keyObject: 77, blocks: 15))
    XCTAssertNil(
      TrfsInlineEncryptedMedia(io: disk, plaintext: plaintext, binding: wrongGeometry) { _ in
        XCTFail("wrong geometry reached key programming")
        return true
      })
  }
}
