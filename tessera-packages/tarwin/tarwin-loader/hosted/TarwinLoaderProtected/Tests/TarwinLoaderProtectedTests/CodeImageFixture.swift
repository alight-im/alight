import Foundation
import TarwinArchHostedMachine
import TarwinLoader
import TarwinSecurity
import TarwinSecurityHosted
import XCTest

/// One signed image with one code page: its executable segment, the frame
/// the file holds for that page and the witnesses that prove it. `variant`
/// changes a byte of the code, so two variants are two images. With `data`
/// the image also has a read-only data page (image offset 0x8000) and a
/// writable one (0xc000), each holding bytes of the file.
struct CodeImageFixture: @unchecked Sendable {
  let segment: NativeExecutableSegment
  let inspected: InspectedImage
  let pristine: [UInt8]
  let witnesses: [UInt8]
  /// The chaining values the loader keeps for the image (section 25.3).
  let nodes: [BlakeCv]
  /// The whole signed file.
  let file: [UInt8]

  static let readOnlyDataRVA = 0x8000
  static let writableDataRVA = 0xc000
  static let dataFileBytes = 0x200

  init(variant: UInt8 = 0, data: Bool = false) throws {
    var file = [UInt8](repeating: 0, count: data ? 0x15000 : 0x9000)
    func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
      for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(0x464c_457f, 0, 4)
    file[4...6] = [2, 1, 1]
    put(3, 16, 2)
    put(UInt64(ElfMachine.aarch64), 18, 2)
    put(1, 20, 4)
    put(0x4000, 24, 8)
    put(64, 32, 8)
    put(64, 52, 2)
    put(56, 54, 2)
    put(data ? 4 : 2, 56, 2)
    func program(_ index: Int, _ type: UInt64, _ flags: UInt64, _ offset: UInt64,
      _ address: UInt64, _ bytes: UInt64)
    {
      let at = 64 + index * 56
      put(type, at, 4)
      put(flags, at + 4, 4)
      put(offset, at + 8, 8)
      put(address, at + 16, 8)
      put(bytes, at + 32, 8)
      put(bytes, at + 40, 8)
      put(type == 1 ? 0x4000 : 1, at + 48, 8)
    }
    program(0, 1, 5, 0x4000, 0x4000, 0x100)
    let noteProgram = data ? 3 : 1
    let noteStart = data ? 0x14000 : 0x8000
    if data {
      program(1, 1, 4, 0xc000, UInt64(Self.readOnlyDataRVA), UInt64(Self.dataFileBytes))
      program(2, 1, 6, 0x10000, UInt64(Self.writableDataRVA), UInt64(Self.dataFileBytes))
      for i in 0..<Self.dataFileBytes {
        file[0xc000 + i] = UInt8(truncatingIfNeeded: i &* 7 &+ 1)
        file[0x10000 + i] = UInt8(truncatingIfNeeded: i &* 13 &+ 5)
      }
    }
    var notePosition = noteStart
    func note(_ type: UInt64, _ desc: [UInt8], _ patch: ((Int) -> Void)? = nil) {
      let at = notePosition
      put(8, at, 4)
      put(UInt64(desc.count), at + 4, 4)
      put(type, at + 8, 4)
      file[at + 12..<at + 20] = Array("Tessera\0".utf8)[...]
      file[at + 20..<at + 20 + desc.count] = desc[...]
      patch?(at + 20)
      notePosition += 20 + ((desc.count + 3) & ~3)
    }
    var buildIDAt = 0
    note(1, [UInt8](repeating: 0, count: 32)) { buildIDAt = $0 }
    let chain = Array(#"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]}"#.utf8)
    var signature = [UInt8](repeating: 0, count: 8 + chain.count + 64 + 3309)
    signature[0] = 0x54; signature[1] = 0x53; signature[2] = 0x47; signature[3] = 0x31
    for i in 0..<4 { signature[4 + i] = UInt8(truncatingIfNeeded: chain.count >> (8 * i)) }
    signature[8..<8 + chain.count] = chain[...]
    note(2, signature)
    note(3, Array("[]".utf8))
    note(4, [26, 11, 1, 26, 11, 1, 26, 11, 1])
    note(5, [0])
    note(7, [0, 0])
    let noteBytes = notePosition - noteStart
    program(noteProgram, 4, 4, UInt64(noteStart), 0, UInt64(noteBytes))
    // Canonical non-segment bytes on the first code page prove that prepare
    // verifies the signed file page before erasing bytes outside p_filesz.
    for i in 0x100..<0x180 { file[0x4000 + i] = UInt8(truncatingIfNeeded: i) }
    file[0x4000] = variant
    let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    let root = try file.withUnsafeBytes { bytes in
      let image = try XCTUnwrap(inspectELF(
        bytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true))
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
    let zeroCv = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    var nodes = [BlakeCv](
      repeating: zeroCv, count: try XCTUnwrap(NativePageIndex.capacity(fileBytes: file.count)))
    let pair = try file.withUnsafeBytes { fileBytes in
      let image = try XCTUnwrap(
        inspectELF(
          fileBytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
          finalized: false, requiresEntry: true))
      let index = try nodes.withUnsafeMutableBufferPointer {
        try XCTUnwrap(NativePageIndex(file: fileBytes, image: image, storage: $0))
      }
      return (
        try XCTUnwrap(
          NativeExecutableSegment(file: fileBytes, image: image, programHeader: 64, index: index)),
        image
      )
    }
    let made = pair.0
    segment = made
    inspected = pair.1
    let offset = Int(try XCTUnwrap(made.fileOffset(pageRVA: made.rva)))
    pristine = Array(file[offset..<offset + Int(made.pageSize)])
    var proof = [UInt8](repeating: 0, count: 4096)
    let count = try nodes.withUnsafeBufferPointer { nodeBytes in
      try proof.withUnsafeMutableBytes { output in
        try XCTUnwrap(made.witnesses(pageRVA: made.rva, nodes: nodeBytes, into: output))
      }
    }
    witnesses = Array(proof[..<count])
    self.nodes = nodes
    self.file = file
  }

  /// The code page with one bit changed after signing.
  var tampered: [UInt8] {
    var frame = pristine
    frame[0] ^= 1
    return frame
  }

  /// One page-in of `frame` for the instance `image` names in `data`.
  func pageIn(
    _ frame: [UInt8], _ image: CodeSigningReference, in data: HostedProtectedData
  ) -> ProtectedCodePageResult {
    var frame = frame
    return frame.withUnsafeMutableBufferPointer { bytes in
      witnesses.withUnsafeBufferPointer {
        data.pageIn(segment, image: image, pageRVA: segment.rva, frame: bytes, witnesses: $0)
      }
    }
  }
}
