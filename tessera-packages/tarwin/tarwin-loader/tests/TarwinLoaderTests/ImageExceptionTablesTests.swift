import XCTest
@testable import TarwinLoader

func loaderExceptionFixture() -> [UInt8] {
  var file = [UInt8](repeating: 0, count: 0x4000)
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(0x464c_457f, 0, 4)
  file[4...6] = [2, 1, 1]
  put(3, 16, 2)
  put(UInt64(ElfMachine.x64), 18, 2)
  put(1, 20, 4)
  put(64, 32, 8)
  put(0x3000, 40, 8)
  put(64, 52, 2)
  put(56, 54, 2)
  put(2, 56, 2)
  put(64, 58, 2)
  put(6, 60, 2)
  put(5, 62, 2)
  func program(_ index: Int, _ flags: UInt64, _ offset: UInt64, _ address: UInt64) {
    let at = 64 + index * 56
    put(1, at, 4)
    put(flags, at + 4, 4)
    put(offset, at + 8, 8)
    put(address, at + 16, 8)
    put(0x100, at + 32, 8)
    put(0x100, at + 40, 8)
    put(0x1000, at + 48, 8)
  }
  program(0, 5, 0x1000, 0)
  program(1, 4, 0x2000, 0x1000)
  file[0x1010..<0x1017] = [0x0f, 0xb9, 0x80, 0x21, 0x43, 0, 0]
  put(1, 0x2000, 4)
  put(0x10, 0x2004, 4)
  put(0x4321, 0x2008, 2)
  file[0x2040..<0x2049] = [1, 3, 1, 0xff, 0x80, 0x10, 0, 0, 0]
  file[0x2080..<0x208d] = [9, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 1, 0]
  file[0x208d..<0x20a5] = [20, 0, 0, 0, 17, 0, 0, 0] + [UInt8](repeating: 0, count: 16)

  var names: [UInt8] = [0]
  func name(_ text: String) -> UInt64 {
    let at = names.count
    names += Array(text.utf8) + [0]
    return UInt64(at)
  }
  let textName = name(".text")
  let trapName = name(".tirtrap")
  let indexName = name(".eh_frame_hdr")
  let frameName = name(".eh_frame")
  let stringsName = name(".shstrtab")
  file[0x2800..<(0x2800 + names.count)] = names[...]
  func section(_ index: Int, _ name: UInt64, _ type: UInt64, _ flags: UInt64,
    _ address: UInt64, _ offset: UInt64, _ size: UInt64)
  {
    let at = 0x3000 + index * 64
    put(name, at, 4)
    put(type, at + 4, 4)
    put(flags, at + 8, 8)
    put(address, at + 16, 8)
    put(offset, at + 24, 8)
    put(size, at + 32, 8)
  }
  section(1, textName, 1, 6, 0, 0x1000, 0x100)
  section(2, trapName, 1, 2, 0x1000, 0x2000, 12)
  section(3, indexName, 1, 2, 0x1040, 0x2040, 9)
  section(4, frameName, 1, 2, 0x1080, 0x2080, 37)
  section(5, stringsName, 3, 0, 0, 0x2800, UInt64(names.count))
  return file
}

private func aarch64SignedFixture() -> [UInt8] {
  var file = loaderExceptionFixture()
  let trap = UInt32(0xd420_0000) | (UInt32(0x4321) << 5)
  for i in 0..<4 { file[0x1010 + i] = UInt8(truncatingIfNeeded: trap >> (8 * i)) }
  file[0x2080..<0x208e] = [10, 0, 0, 0, 0, 0, 0, 0, 1, 0x42, 0, 1, 1, 0]
  file[0x208e..<0x20a6] = [20, 0, 0, 0, 18, 0, 0, 0] + [UInt8](repeating: 0, count: 16)
  file[0x3120] = 38
  return file
}

private func zAugmentedFixture() -> [UInt8] {
  var file = loaderExceptionFixture()
  file[0x2080..<0x208f] = [11, 0, 0, 0, 0, 0, 0, 0, 1, 0x7a, 0, 1, 1, 0, 0]
  file[0x208f..<0x20a8] = [21, 0, 0, 0, 19, 0, 0, 0] + [UInt8](repeating: 0, count: 16) + [0]
  file[0x3120] = 40
  return file
}

private func lsdaFixture() -> [UInt8] {
  var file = loaderExceptionFixture()
  file[0x2080..<0x2091] = [13, 0, 0, 0, 0, 0, 0, 0, 1, 0x7a, 0x4c, 0, 1, 1, 0, 1, 3]
  file[0x2091..<0x20ae] = [25, 0, 0, 0, 21, 0, 0, 0] + [UInt8](repeating: 0, count: 16)
    + [4, 0xc0, 0x10, 0, 0]
  file[0x3120] = 46
  file[60] = 7
  let lsdaName: [UInt8] = [0x2e, 0x74, 0x69, 0x72, 0x6c, 0x73, 0x64, 0x61, 0]
  let namesEnd = 0x2800 + 1 + 6 + 9 + 14 + 10 + 10
  file[namesEnd..<namesEnd + 9] = lsdaName[...]
  let at = 0x3000 + 6 * 64
  func put(_ value: UInt64, _ offset: Int, _ bytes: Int) {
    for i in 0..<bytes { file[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(UInt64(namesEnd - 0x2800), at, 4)
  put(1, at + 4, 4)
  put(2, at + 8, 8)
  put(0x10c0, at + 16, 8)
  put(0x20c0, at + 24, 8)
  put(16, at + 32, 8)
  file[0x3160] = 59
  file[0x20c0] = 1
  return file
}

final class ImageExceptionTablesTests: XCTestCase {
  private func inspect(_ file: [UInt8], machine: UInt16 = ElfMachine.x64) -> ImageExceptionTables? {
    file.withUnsafeBytes { bytes in
      let image = InspectedImage(
        entry: 0x10, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
      guard let scratchBytes = imageExceptionFrameScratchByteCount(image, file: bytes)
      else { return nil }
      var storage = [UInt8](repeating: 0, count: scratchBytes)
      return storage.withUnsafeMutableBytes { scratch in
        inspectImageExceptionTables(image, file: bytes, machine: machine, scratch: scratch)
      }
    }
  }

  private func rv64TrapFixture(code: UInt16) -> [UInt8] {
    var file = loaderExceptionFixture()
    file[18] = UInt8(ElfMachine.rv64)
    file[19] = 0
    func put32(_ value: UInt32, _ at: Int) {
      for i in 0..<4 { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    for i in 0x1008..<0x1018 { file[i] = 0 }
    if code < 2048 {
      put32(UInt32(code) << 20 | 0x293, 0x100c)
    } else {
      let c = UInt32(code)
      let high = (c + 0x800) >> 12
      let low = c &- (high << 12)
      put32(high << 12 | 0x2b7, 0x1008)
      put32((low & 0xfff) << 20 | 5 << 15 | 0x29b, 0x100c)
    }
    put32(0x0010_0073, 0x1010)
    file[0x2008] = UInt8(truncatingIfNeeded: code)
    file[0x2009] = UInt8(truncatingIfNeeded: code >> 8)
    return file
  }

  func testRequiresSufficientDisjointCallerScratch() throws {
    let file = loaderExceptionFixture()
    try file.withUnsafeBytes { bytes in
      let image = InspectedImage(
        entry: 0x10, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
      let required = try XCTUnwrap(imageExceptionFrameScratchByteCount(image, file: bytes))
      XCTAssertGreaterThan(required, 0)
      var short = [UInt8](repeating: 0, count: required - 1)
      XCTAssertNil(short.withUnsafeMutableBytes { scratch in
        inspectImageExceptionTables(image, file: bytes, machine: ElfMachine.x64, scratch: scratch)
      })
      var exact = [UInt8](repeating: 0, count: required)
      XCTAssertNotNil(exact.withUnsafeMutableBytes { scratch in
        inspectImageExceptionTables(image, file: bytes, machine: ElfMachine.x64, scratch: scratch)
      })
    }

    var overlapping = loaderExceptionFixture()
    try overlapping.withUnsafeMutableBytes { storage in
      let bytes = UnsafeRawBufferPointer(storage)
      let image = InspectedImage(
        entry: 0x10, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
      let required = try XCTUnwrap(imageExceptionFrameScratchByteCount(image, file: bytes))
      let scratch = UnsafeMutableRawBufferPointer(
        start: storage.baseAddress, count: min(required, storage.count))
      XCTAssertNil(inspectImageExceptionTables(
        image, file: bytes, machine: ElfMachine.x64, scratch: scratch))
    }
  }

  func testDiscoversValidatedTrapAndPairedUnwindTables() throws {
    let tables = try XCTUnwrap(inspect(loaderExceptionFixture()))
    XCTAssertEqual(tables.unwindIndex?.fileRange, 0x2040..<0x2049)
    XCTAssertEqual(tables.unwindIndex?.imageAddress, 0x1040)
    XCTAssertEqual(tables.unwindFrame?.fileRange, 0x2080..<0x20a5)
    XCTAssertEqual(tables.unwindFrame?.imageAddress, 0x1080)
    var cursor = try XCTUnwrap(tables.trap)
    XCTAssertEqual(cursor.count, 1)
    let entry = try XCTUnwrap(cursor.next())
    XCTAssertEqual(entry.offset, 0x10)
    XCTAssertEqual(entry.code, 0x4321)
    XCTAssertNil(cursor.next())
  }

  func testRequiresAarch64ReturnAddressSigningMarker() throws {
    let tables = try XCTUnwrap(inspect(aarch64SignedFixture(), machine: ElfMachine.aarch64))
    XCTAssertEqual(tables.unwindFrame?.fileRange, 0x2080..<0x20a6)
    var unsigned = aarch64SignedFixture()
    unsigned[0x2089] = 0
    XCTAssertNil(inspect(unsigned, machine: ElfMachine.aarch64))
  }

  func testRejectsTruncatedFDEContent() {
    var truncated = loaderExceptionFixture()
    truncated[0x208d] = 4
    XCTAssertNil(inspect(truncated))
  }

  func testValidatesFDEAugmentationDataLength() throws {
    XCTAssertNotNil(inspect(zAugmentedFixture()))
    var overflowing = zAugmentedFixture()
    overflowing[0x20a7] = 8
    XCTAssertNil(inspect(overflowing))
    var missing = zAugmentedFixture()
    missing[0x208f] = 19
    XCTAssertNil(inspect(missing))
  }

  func testRejectsFDELocationOutsideExecutableLoad() {
    var outside = loaderExceptionFixture()
    outside[0x2096] = 2
    XCTAssertNil(inspect(outside))
    var inside = loaderExceptionFixture()
    inside[0x2095] = 0x20
    XCTAssertNotNil(inspect(inside))
  }

  func testValidatesFDEAugmentationLSDAPointer() throws {
    XCTAssertNotNil(inspect(lsdaFixture()))
    var outside = lsdaFixture()
    outside[0x20aa] = 0
    outside[0x20ab] = 0x20
    XCTAssertNil(inspect(outside))
    var empty = lsdaFixture()
    empty[0x20a9] = 0
    XCTAssertNil(inspect(empty))
    var badVersion = lsdaFixture()
    badVersion[0x20c0] = 2
    XCTAssertNil(inspect(badVersion))
    var badKind = lsdaFixture()
    badKind[0x20c1] = 3
    XCTAssertNil(inspect(badKind))
    var badReserved = lsdaFixture()
    badReserved[0x20c2] = 1
    XCTAssertNil(inspect(badReserved))
    var sited = lsdaFixture()
    sited[0x20a1] = 0x30
    sited[0x20c4] = 1
    sited[0x20c7] = 0x10
    sited[0x20c8] = 8
    sited[0x20c9] = 0x20
    XCTAssertNotNil(inspect(sited))
    var overlapping = sited
    overlapping[0x20c4] = 2
    overlapping[0x20ca] = 0x14
    overlapping[0x20cb] = 8
    overlapping[0x20cc] = 0x28
    XCTAssertNil(inspect(overlapping))
    var beyondFunction = sited
    beyondFunction[0x20c7] = 0x40
    XCTAssertNil(inspect(beyondFunction))
    var padBeyond = sited
    padBeyond[0x20c9] = 0x30
    XCTAssertNil(inspect(padBeyond))
    var actionBeyond = sited
    actionBeyond[0x20ca] = 1
    XCTAssertNil(inspect(actionBeyond))
    var typed = sited
    typed[0x31a0] = 32
    typed[0x20c5] = 1
    typed[0x20c6] = 1
    typed[0x20cb] = 1
    typed[0x20cc] = 0
    XCTAssertNotNil(inspect(typed))
    var typeBeyond = typed
    typeBeyond[0x20cb] = 2
    XCTAssertNil(inspect(typeBeyond))
    var filtered = typed
    filtered[0x20cb] = 0x7f
    filtered[0x20d5] = 0x20
    XCTAssertNotNil(inspect(filtered))
    var filterOutside = filtered
    filterOutside[0x20d6] = 0x40
    XCTAssertNil(inspect(filterOutside))
  }

  func testValidatesRV64TrapCodeSequence() throws {
    for code: UInt16 in [0x321, 0x4321, 0x4800] {
      let tables = try XCTUnwrap(inspect(rv64TrapFixture(code: code), machine: ElfMachine.rv64))
      var cursor = try XCTUnwrap(tables.trap)
      XCTAssertEqual(cursor.next()?.code, code)
    }
    var small = rv64TrapFixture(code: 0x321)
    small[0x100e] ^= 1
    XCTAssertNil(inspect(small, machine: ElfMachine.rv64))
    var large = rv64TrapFixture(code: 0x4321)
    large[0x100c] ^= 1
    XCTAssertNil(inspect(large, machine: ElfMachine.rv64))
  }

  func testRejectsMalformedUnwindFrameRecords() {
    var shortID = loaderExceptionFixture()
    shortID[0x2080] = 2
    XCTAssertNil(inspect(shortID))
    var midTerminator = loaderExceptionFixture()
    midTerminator[0x2080..<0x2088] = [0, 0, 0, 0, 4, 0, 0, 0]
    XCTAssertNil(inspect(midTerminator))
    var overhang = loaderExceptionFixture()
    overhang[0x2080..<0x2084] = [12, 0, 0, 0]
    XCTAssertNil(inspect(overhang))
  }

  func testRejectsFDENotLinkedToCIE() {
    for id: UInt8 in [16, 18, 32] {
      var bad = loaderExceptionFixture()
      bad[0x2091] = id
      XCTAssertNil(inspect(bad), "id \(id)")
    }
  }

  private func indexTableFixture(_ first: UInt32, _ second: UInt32) -> [UInt8] {
    var file = loaderExceptionFixture()
    func put32(_ value: UInt32, _ at: Int) {
      for i in 0..<4 { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    file[0x2043] = 0x03
    file[0x2048] = 2
    put32(first, 0x2049)
    put32(0x108d, 0x204d)
    put32(second, 0x2051)
    put32(0x108d, 0x2055)
    for i in 0..<8 { file[0x30e0 + i] = UInt8(truncatingIfNeeded: UInt64(25) >> (8 * i)) }
    return file
  }

  func testRejectsInvalidUnwindIndexEncodings() {
    for (at, value): (Int, UInt8) in [(0x2042, 0x05), (0x2041, 0x63), (0x2041, 0xff)] {
      var bad = loaderExceptionFixture()
      bad[at] = value
      XCTAssertNil(inspect(bad), "offset \(at)")
    }
  }

  func testRejectsUnwindIndexPointerOutsideFrame() {
    var bad = loaderExceptionFixture()
    bad[0x2044] = 0
    bad[0x2045] = 0x20
    XCTAssertNil(inspect(bad))
  }

  func testValidatesSortedBinarySearchTable() {
    XCTAssertNotNil(inspect(indexTableFixture(0x10, 0x20)))
    XCTAssertNil(inspect(indexTableFixture(0x20, 0x10)))
  }

  func testValidatesCFIInstructionStreams() {
    var valid = loaderExceptionFixture()
    valid[0x208d] = 24
    valid[0x20a5..<0x20a9] = [0x0c, 0x07, 0x08, 0x00]
    valid[0x3120] = 41
    XCTAssertNotNil(inspect(valid))
    var unknownOp = valid
    unknownOp[0x20a5] = 0x34
    XCTAssertNil(inspect(unknownOp))
    var truncated = loaderExceptionFixture()
    truncated[0x208d] = 22
    truncated[0x20a5..<0x20a7] = [0x0c, 0x07]
    truncated[0x3120] = 39
    XCTAssertNil(inspect(truncated))
  }

  func testRejectsTableLocationOutsideExecutableLoad() {
    var bad = indexTableFixture(0x10, 0x20)
    bad[0x2049] = 0
    bad[0x204a] = 0x40
    XCTAssertNil(inspect(bad))
  }

  func testValidatesPersonalityPointerTarget() {
    var file = zAugmentedFixture()
    file[0x2080..<0x2095] = [17, 0, 0, 0, 0, 0, 0, 0, 1, 0x7a, 0x50, 0, 1, 1, 0, 5, 3]
      + [0x20, 0, 0, 0]
    file[0x2095..<0x20ae] = [21, 0, 0, 0, 25, 0, 0, 0] + [UInt8](repeating: 0, count: 16) + [0]
    file[0x3120] = 46
    XCTAssertNotNil(inspect(file))
    var outside = file
    outside[0x2092] = 0x10
    XCTAssertNil(inspect(outside))
  }

  func testValidatesCFIAdvanceWithinFunctionExtent() {
    var within = loaderExceptionFixture()
    within[0x209d] = 0x30
    within[0x208d] = 21
    within[0x20a5] = 0x42
    within[0x3120] = 38
    XCTAssertNotNil(inspect(within))
    var beyond = within
    beyond[0x20a5] = 0x7f
    XCTAssertNil(inspect(beyond))
    var bigStep = within
    bigStep[0x208d] = 26
    bigStep[0x20a5..<0x20ab] = [0x04, 0x31, 0, 0, 0, 0x00]
    bigStep[0x3120] = 43
    XCTAssertNil(inspect(bigStep))
  }

  func testValidatesCFASetLocWithinFunctionExtent() {
    var within = loaderExceptionFixture()
    within[0x2095] = 0x10
    within[0x209d] = 0x40
    within[0x208d] = 30
    within[0x20a5] = 0x01
    within[0x20a6] = 0x30
    within[0x20ae] = 0x60
    within[0x3120] = 47
    XCTAssertNotNil(inspect(within))
    var beyond = within
    beyond[0x20a6] = 0x51
    XCTAssertNil(inspect(beyond))
    var advancedBeyond = within
    advancedBeyond[0x20ae] = 0x61
    XCTAssertNil(inspect(advancedBeyond))
  }

  func testRejectsTableTargetNotAtFDEStart() {
    var bad = indexTableFixture(0x10, 0x20)
    bad[0x204d] = 0x8e
    bad[0x204e] = 0x10
    XCTAssertNil(inspect(bad))
  }

  func testRejectsCIEWithoutDecodableOperands() {
    var truncated = loaderExceptionFixture()
    truncated[0x2080] = 6
    XCTAssertNil(inspect(truncated))
    var unterminated = loaderExceptionFixture()
    unterminated[0x2089] = 0x78
    XCTAssertNil(inspect(unterminated))
  }

  func testRejectsWrongCIEVersion() {
    var wrongVersion = loaderExceptionFixture()
    wrongVersion[0x2088] = 2
    XCTAssertNil(inspect(wrongVersion))
  }

  func testRejectsMalformedUnwindIndexVersion() {
    var wrongVersion = loaderExceptionFixture()
    wrongVersion[0x2040] = 2
    XCTAssertNil(inspect(wrongVersion))
  }

  func testRejectsWrongTrapBytesAndMalformedEntryPadding() {
    var wrongCode = loaderExceptionFixture()
    wrongCode[0x1014] ^= 1
    XCTAssertNil(inspect(wrongCode))
    var wrongPadding = loaderExceptionFixture()
    wrongPadding[0x200a] = 1
    XCTAssertNil(inspect(wrongPadding))
  }

  func testRejectsTablesOutsideMatchingReadOnlyLoad() {
    var wrongAddress = loaderExceptionFixture()
    for i in 0..<8 { wrongAddress[0x3090 + i] = 0 }
    XCTAssertNil(inspect(wrongAddress))
    var wrongOffset = loaderExceptionFixture()
    for i in 0..<8 { wrongOffset[0x3098 + i] = UInt8(truncatingIfNeeded: UInt64(0x2100) >> (8 * i)) }
    XCTAssertNil(inspect(wrongOffset))
  }
}
