@testable import TarwinLoader
import TarwinSecurity
import XCTest

final class NativeExecutableSegmentTests: XCTestCase {
  private func fixture() throws -> [UInt8] { try Self.signedFixture() }

  /// A signed-shape image with one executable segment, for tests that need
  /// a page index.
  static func signedFixture(target: [UInt8] = [0]) throws -> [UInt8] {
    var file = [UInt8](repeating: 0, count: 0x9000)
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
    put(2, 56, 2)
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
    var notePosition = 0x8000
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
    note(5, target)
    note(7, [0, 0])
    let noteBytes = notePosition - 0x8000
    program(1, 4, 4, 0x8000, 0, UInt64(noteBytes))
    // Canonical non-segment bytes on the first code page prove that prepare
    // verifies the signed file page before erasing bytes outside p_filesz.
    for i in 0x100..<0x180 { file[0x4000 + i] = UInt8(truncatingIfNeeded: i) }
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
    return file
  }

  private func segment(_ file: [UInt8]) throws -> (NativeExecutableSegment, [BlakeCv], InspectedImage) {
    try file.withUnsafeBytes { fileBytes in
      let image = try XCTUnwrap(inspectELF(
        fileBytes, target: ElfMachine.aarch64, addressLimit: 1 << 32,
        finalized: false, requiresEntry: true))
      let zero = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
      var nodes = [BlakeCv](repeating: zero,
        count: try XCTUnwrap(NativePageIndex.capacity(fileBytes: file.count)))
      let index = try nodes.withUnsafeMutableBufferPointer {
        try XCTUnwrap(NativePageIndex(file: fileBytes, image: image, storage: $0))
      }
      let segment = try XCTUnwrap(NativeExecutableSegment(
        file: fileBytes, image: image, programHeader: 64, index: index))
      return (segment, nodes, image)
    }
  }

  func testDescriptorEmitsWitnessesForExactFaultPage() throws {
    let file = try fixture()
    let (segment, nodes, _) = try segment(file)
    try file.withUnsafeBytes { fileBytes in
      let offset = try XCTUnwrap(segment.fileOffset(pageRVA: segment.rva))
      var witnessBytes = [UInt8](repeating: 0xa5, count: 4096)
      let witnessCount = try nodes.withUnsafeBufferPointer { nodeBytes in
        try witnessBytes.withUnsafeMutableBytes { output in
          try XCTUnwrap(segment.witnesses(pageRVA: segment.rva, nodes: nodeBytes, into: output))
        }
      }
      XCTAssertGreaterThan(witnessCount, 0)
      var frame = [UInt8](repeating: 0, count: Int(segment.pageSize))
      for i in 0..<frame.count { frame[i] = fileBytes[Int(offset) + i] }
      frame.withUnsafeMutableBufferPointer { mutableFrame in
        witnessBytes.withUnsafeBufferPointer { allWitnesses in
          let witnesses = UnsafeBufferPointer(start: allWitnesses.baseAddress, count: witnessCount)
          XCTAssertTrue(segment.prepare(pageRVA: segment.rva, frame: mutableFrame,
            witnesses: witnesses))
        }
      }
      XCTAssertEqual(Array(frame[Int(segment.fileBytes)...]), [UInt8](repeating: 0,
        count: frame.count - Int(segment.fileBytes)))
    }
  }

  func testFaultStateInvalidatesPermanentlyAndReportsOnce() throws {
    let file = try fixture()
    let (segment, nodes, _) = try segment(file)
    try file.withUnsafeBytes { fileBytes in
      let offset = try XCTUnwrap(segment.fileOffset(pageRVA: segment.rva))
      var witnessBytes = [UInt8](repeating: 0, count: 4096)
      let witnessCount = try nodes.withUnsafeBufferPointer { nodeBytes in
        try witnessBytes.withUnsafeMutableBytes { output in
          try XCTUnwrap(segment.witnesses(pageRVA: segment.rva, nodes: nodeBytes, into: output))
        }
      }
      var frame = [UInt8](repeating: 0, count: Int(segment.pageSize))
      for i in 0..<frame.count { frame[i] = fileBytes[Int(offset) + i] }
      var state = NativeCodeFaultState()
      frame.withUnsafeMutableBufferPointer { mutableFrame in
        witnessBytes.withUnsafeBufferPointer { allWitnesses in
          let witnesses = UnsafeBufferPointer(start: allWitnesses.baseAddress, count: witnessCount)
          XCTAssertEqual(state.prepare(
            segment: segment, pageRVA: segment.rva, frame: mutableFrame,
            witnesses: witnesses), .prepared)
          mutableFrame[0] ^= 1
          XCTAssertEqual(state.prepare(
            segment: segment, pageRVA: segment.rva, frame: mutableFrame,
            witnesses: witnesses), .invalidated(.codeSignatureInvalid))
          mutableFrame[0] ^= 1
          XCTAssertEqual(state.prepare(
            segment: segment, pageRVA: segment.rva, frame: mutableFrame,
            witnesses: witnesses), .alreadyInvalid)
        }
      }
      XCTAssertTrue(state.invalid)
    }
  }

  /// Section 25.2/25.3: the image's code-signing state lives in a protected
  /// record; a page that fails verification marks it invalid through the
  /// gated writer, and nothing publishes a page of that image afterwards.
  func testProtectedRecordGatesPageInAndIsInvalidatedThroughTheGate() throws {
    let file = try fixture()
    let (segment, nodes, _) = try segment(file)
    let offset = Int(try XCTUnwrap(segment.fileOffset(pageRVA: segment.rva)))
    var witnessBytes = [UInt8](repeating: 0, count: 4096)
    let witnessCount = try nodes.withUnsafeBufferPointer { nodeBytes in
      try witnessBytes.withUnsafeMutableBytes { output in
        try XCTUnwrap(segment.witnesses(pageRVA: segment.rva, nodes: nodeBytes, into: output))
      }
    }
    let pristine = Array(file[offset..<offset + Int(segment.pageSize)])
    var record = [UInt64](repeating: 0, count: CodeSigningRecord.wordCount)
    var aliasOpen = false
    var gateFails = false
    var writer = GatedWriter()
    func put(_ value: CodeSigningRecord) -> GatedWriteOutcome {
      writer.writeCodeSigningRecord(
        value, load: { record[$0] }, maskInterrupts: {}, openAlias: { true },
        store: { record[$0] = $1; return true }, closeAlias: { true }, unmaskInterrupts: {})
    }
    func pageIn(_ bytes: [UInt8], generation: UInt64) -> ProtectedCodePageResult {
      var frame = bytes
      return frame.withUnsafeMutableBufferPointer { mutableFrame in
        witnessBytes.withUnsafeBufferPointer { all in
          segment.prepareProtected(
            pageRVA: segment.rva, frame: mutableFrame,
            witnesses: UnsafeBufferPointer(start: all.baseAddress, count: witnessCount),
            generation: generation, writer: &writer,
            load: { record[$0] }, maskInterrupts: {},
            openAlias: { aliasOpen = !gateFails; return aliasOpen },
            store: { guard aliasOpen else { return false }; record[$0] = $1; return true },
            closeAlias: { aliasOpen = false; return true }, unmaskInterrupts: {})
        }
      }
    }
    var tampered = pristine
    tampered[0] ^= 1

    // No record, then a record still loading: nothing is published.
    XCTAssertEqual(pageIn(pristine, generation: 1), .notExecutable)
    let loading = try XCTUnwrap(CodeSigningRecord.unused.naming(
      source: .verifiedImage, identity: segment.codeSigningIdentity,
      canonicalByteCount: segment.canonicalByteCount, train: 26))
    XCTAssertEqual(put(loading), .written)
    XCTAssertEqual(pageIn(pristine, generation: loading.generation), .notExecutable)
    XCTAssertEqual(put(loading.inState(.executable)), .written)

    XCTAssertEqual(pageIn(pristine, generation: loading.generation), .prepared)
    XCTAssertEqual(pageIn(pristine, generation: loading.generation + 1), .notExecutable)

    // The gate cannot open: the page is refused all the same, and the
    // failure to record it is reported rather than hidden.
    gateFails = true
    XCTAssertEqual(
      pageIn(tampered, generation: loading.generation),
      .invalidatedUnrecorded(.codeSignatureInvalid, .aliasOpenFailed))
    gateFails = false
    XCTAssertEqual(
      pageIn(tampered, generation: loading.generation), .invalidated(.codeSignatureInvalid))
    XCTAssertEqual(CodeSigningRecord(load: { record[$0] })?.state, .invalid)

    // Permanent: an intact page of the same image is refused from now on,
    // and the record cannot be made executable again.
    XCTAssertEqual(pageIn(pristine, generation: loading.generation), .notExecutable)
    XCTAssertEqual(put(loading.inState(.executable)), .invalid)
    XCTAssertEqual(pageIn(pristine, generation: loading.generation), .notExecutable)

    // A record naming another image does not admit this one's pages.
    XCTAssertEqual(put(loading.emptied), .written)
    let other = try XCTUnwrap(CodeSigningRecord(load: { record[$0] })?.naming(
      source: .verifiedImage, identity: CodeSigningIdentity(1, 2, 3, 4),
      canonicalByteCount: segment.canonicalByteCount, train: 26))
    XCTAssertEqual(put(other), .written)
    XCTAssertEqual(put(other.inState(.executable)), .written)
    XCTAssertEqual(pageIn(pristine, generation: other.generation), .notExecutable)
  }

  private struct NotNamed: Error {}

  /// The protected pages of a record table: read directly, written only
  /// while the gate holds the alias open.
  private final class TablePages: ProtectedRecordPages {
    var words: [UInt64]
    var aliasOpen = false
    var gateFails = false
    init(_ count: Int) { words = [UInt64](repeating: 0, count: count) }
    func load(_ index: Int) -> UInt64 { words[index] }
    func maskInterrupts() {}
    func openAlias(forWord index: Int) -> Bool {
      aliasOpen = !gateFails
      return aliasOpen
    }
    func store(_ index: Int, _ value: UInt64) -> Bool {
      guard aliasOpen else { return false }
      words[index] = value
      return true
    }
    func closeAlias() -> Bool {
      aliasOpen = false
      return true
    }
    func unmaskInterrupts(_ state: Void) {}
  }

  /// Sections 7.2 and 25.3: an image instance is named in the kernel's
  /// code-signing table when admitted, executes only once marked, is
  /// invalidated for good at the first bad page, and a later image in the
  /// same slot is a different instance.
  func testImageInstanceLifecycleThroughTheCodeSigningTable() throws {
    let file = try fixture()
    let (segment, nodes, _) = try segment(file)
    let offset = Int(try XCTUnwrap(segment.fileOffset(pageRVA: segment.rva)))
    var witnessBytes = [UInt8](repeating: 0, count: 4096)
    let witnessCount = try nodes.withUnsafeBufferPointer { nodeBytes in
      try witnessBytes.withUnsafeMutableBytes { output in
        try XCTUnwrap(segment.witnesses(pageRVA: segment.rva, nodes: nodeBytes, into: output))
      }
    }
    let pristine = Array(file[offset..<offset + Int(segment.pageSize)])
    var tampered = pristine
    tampered[0] ^= 1

    // Slot zero is sacrificial; one live image instance needs two links.
    let links = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 2)
    defer { links.deallocate() }
    guard var table = ProtectedCodeSigningTable(links: links) else { return XCTFail("no table") }
    let pages = TablePages(table.wordCount)
    var writer = GatedWriter()
    func pageIn(_ bytes: [UInt8], _ reference: CodeSigningReference) -> ProtectedCodePageResult {
      var frame = bytes
      return frame.withUnsafeMutableBufferPointer { mutableFrame in
        witnessBytes.withUnsafeBufferPointer { all in
          segment.prepareProtected(
            pageRVA: segment.rva, frame: mutableFrame,
            witnesses: UnsafeBufferPointer(start: all.baseAddress, count: witnessCount),
            reference: reference, table: table, writer: &writer, pages: pages)
        }
      }
    }
    func named() throws -> CodeSigningReference {
      guard case .named(let reference) = table.name(
        image: segment, train: 26, writer: &writer, pages: pages)
      else { throw NotNamed() }
      return reference
    }

    let first = try named()
    // Admitted but still loading: nothing is published.
    XCTAssertEqual(pageIn(pristine, first), .notExecutable)
    XCTAssertEqual(table.markExecutable(first, writer: &writer, pages: pages), .written)
    XCTAssertEqual(pageIn(pristine, first), .prepared)

    // The gate cannot open: the page is refused and the failure reported.
    pages.gateFails = true
    XCTAssertEqual(
      pageIn(tampered, first), .invalidatedUnrecorded(.codeSignatureInvalid, .aliasOpenFailed))
    pages.gateFails = false
    XCTAssertEqual(pageIn(tampered, first), .invalidated(.codeSignatureInvalid))
    // Permanent for this instance, intact pages included.
    XCTAssertEqual(pageIn(pristine, first), .notExecutable)
    XCTAssertEqual(table.markExecutable(first, writer: &writer, pages: pages), .invalid)
    XCTAssertEqual(pageIn(pristine, first), .notExecutable)

    // Unloaded and loaded again: the new instance runs, the old reference
    // still names nothing.
    XCTAssertEqual(table.unload(first, writer: &writer, pages: pages), .written)
    let second = try named()
    XCTAssertEqual(second.slot, first.slot)
    XCTAssertEqual(table.markExecutable(second, writer: &writer, pages: pages), .written)
    XCTAssertEqual(pageIn(pristine, second), .prepared)
    XCTAssertEqual(pageIn(pristine, first), .notExecutable)
    XCTAssertEqual(table.unload(first, writer: &writer, pages: pages), .invalid)
    XCTAssertEqual(pageIn(pristine, second), .prepared)
  }

  func testWitnessesRefuseNonFaultPagesWithoutWritingOutput() throws {
    let file = try fixture()
    let (segment, nodes, _) = try segment(file)
    var witnessBytes = [UInt8](repeating: 0xa5, count: 4096)
    nodes.withUnsafeBufferPointer { nodeBytes in
      witnessBytes.withUnsafeMutableBytes { output in
        XCTAssertNil(segment.witnesses(
          pageRVA: segment.rva + UInt64(segment.fileBytes), nodes: nodeBytes, into: output))
      }
    }
    XCTAssertEqual(witnessBytes, [UInt8](repeating: 0xa5, count: witnessBytes.count))
  }
}
