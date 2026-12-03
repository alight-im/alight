import Foundation
import TarwinLoader
import TarwinMMHosted
import XCTest

/// A finalized aarch64 image whose build identifier is the BLAKE3 root of
/// its bytes: two pages of code (the second holds eight bytes of the
/// segment and then bytes of the file that are not part of it), one page of
/// writable data and the Tessera notes. `variant` changes a byte of the
/// code, so two variants are two images.
struct SignedImageFixture {
  static let page = Int(hostedPageSize)
  static let codeBytes = page + 8
  var file: Data
  let buildIdentifier: Range<Int>

  init(variant: UInt16 = 0) throws {
    let page = Self.page
    var file = [UInt8](repeating: 0, count: 5 * page)
    func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
      for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(0x464c_457f, 0, 4)
    file[4...6] = [2, 1, 1]
    put(3, 16, 2)
    put(UInt64(ElfMachine.aarch64), 18, 2)
    put(1, 20, 4)
    put(UInt64(page), 24, 8)
    put(64, 32, 8)
    put(64, 52, 2)
    put(56, 54, 2)
    put(3, 56, 2)
    func program(
      _ index: Int, _ type: UInt64, _ flags: UInt64, _ offset: Int, _ address: Int,
      _ bytes: Int, _ size: Int
    ) {
      let at = 64 + index * 56
      put(type, at, 4)
      put(flags, at + 4, 4)
      put(UInt64(offset), at + 8, 8)
      put(UInt64(address), at + 16, 8)
      put(UInt64(bytes), at + 32, 8)
      put(UInt64(size), at + 40, 8)
      put(type == 1 ? UInt64(page) : 4, at + 48, 8)
    }
    program(0, 1, 5, page, page, Self.codeBytes, Self.codeBytes)
    program(1, 1, 6, 3 * page, 3 * page, 16, page)
    var notePosition = 4 * page
    var buildIDAt = 0
    func note(_ type: UInt64, _ desc: [UInt8]) {
      let at = notePosition
      put(8, at, 4)
      put(UInt64(desc.count), at + 4, 4)
      put(type, at + 8, 4)
      file[at + 12..<at + 20] = Array("Tessera\0".utf8)[...]
      file[at + 20..<at + 20 + desc.count] = desc[...]
      if type == 1 { buildIDAt = at + 20 }
      notePosition += 20 + ((desc.count + 3) & ~3)
    }
    note(1, [UInt8](repeating: 0, count: 32))
    let chain = Array(#"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]}"#.utf8)
    var signature = [UInt8](repeating: 0, count: 8 + chain.count + 64 + 3309)
    signature[0] = 0x54; signature[1] = 0x53; signature[2] = 0x47; signature[3] = 0x31
    for i in 0..<4 { signature[4 + i] = UInt8(truncatingIfNeeded: chain.count >> (8 * i)) }
    signature[8..<8 + chain.count] = chain[...]
    note(2, signature)
    note(3, Array("[]".utf8))
    note(4, [26, 11, 1, 26, 11, 1, 26, 11, 1])
    note(5, [0])
    note(6, [UInt8](repeating: 0, count: 64))
    note(7, [0, 0])
    program(2, 4, 4, 4 * page, 0, notePosition - 4 * page, notePosition - 4 * page)
    file.removeSubrange(notePosition...)
    // mov w0, #42; ret, then code that differs per variant.
    put(0x5280_0540, page, 4)
    put(0xd65f_03c0, page + 4, 4)
    put(UInt64(variant), page + 8, 2)
    put(0xd503_201f, 2 * page, 4)
    put(0xd503_201f, 2 * page + 4, 4)
    for i in Self.codeBytes..<2 * page { file[page + i] = UInt8(truncatingIfNeeded: i | 1) }
    file[3 * page] = 12

    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    let root = try file.withUnsafeBytes { bytes in
      let image = try XCTUnwrap(inspectELF(
        bytes, target: ElfMachine.aarch64, addressLimit: hostedImageWindowSizeForTests,
        finalized: true, requiresEntry: true))
      var stack = [BlakeCv](repeating: zero, count: 54)
      return try stack.withUnsafeMutableBufferPointer {
        try XCTUnwrap(nativeSigningID(bytes, image: image, scratch: $0))
      }
    }
    let words = [root.w0, root.w1, root.w2, root.w3, root.w4, root.w5, root.w6, root.w7]
    for word in 0..<8 {
      for byte in 0..<4 {
        file[buildIDAt + word * 4 + byte] = UInt8(truncatingIfNeeded: words[word] >> (byte * 8))
      }
    }
    self.file = Data(file)
    self.buildIdentifier = buildIDAt..<buildIDAt + 32
  }

  /// The bytes of the code segment as the file holds them.
  var code: Data { file.subdata(in: Self.page..<Self.page + Self.codeBytes) }
}

let hostedImageWindowSizeForTests: UInt64 = 64 << 30
