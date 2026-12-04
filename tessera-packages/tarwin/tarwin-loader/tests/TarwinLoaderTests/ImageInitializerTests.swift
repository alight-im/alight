import XCTest
@testable import TarwinLoader

private struct FixtureInitializer {
  let entry: UInt64
  let tag: UInt32
  let priority: UInt16
  let index: UInt32
}

private func initializerFixture(
  records: [FixtureInitializer],
  renameInitSection: Bool = false,
  corruptCount: UInt32? = nil,
  corruptMagic: Bool = false,
  corruptReserved: Bool = false,
  truncate: Bool = false
) -> [UInt8] {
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
  put(1, 56, 2)
  put(64, 58, 2)
  put(4, 60, 2)
  put(3, 62, 2)

  put(1, 64, 4)
  put(5, 68, 4)
  put(0x1000, 72, 8)
  put(0, 80, 8)
  put(0x100, 96, 8)
  put(0x100, 104, 8)
  put(0x1000, 112, 8)

  // x64 validLocalEntry layout: mov eax, tag immediately before the aligned
  // entry, then ENDBR64 at the entry. The tag comparison reads the mov's
  // immediate bytes at entry - 4.
  func entry(_ rva: UInt64, _ tag: UInt32) {
    let at = 0x1000 + Int(rva)
    file[at - 5] = 0xb8
    put(UInt64(tag), at - 4, 4)
    put(0xfa1e_0ff3, at, 4)
  }
  entry(0x10, 0x1111_2222)
  entry(0x20, 0x3333_4444)

  var initBytes = [UInt8](repeating: 0, count: 16 + records.count * 20)
  func putInit(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { initBytes[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  putInit(0x494e_4954, 0, 4)
  putInit(1, 4, 2)
  putInit(UInt64(corruptCount ?? UInt32(records.count)), 8, 4)
  if corruptMagic { initBytes[0] = UInt8(ascii: "X") }
  if corruptReserved { initBytes[14] = 1 }
  for (index, record) in records.enumerated() {
    let at = 16 + index * 20
    putInit(record.entry, at, 8)
    putInit(UInt64(record.tag), at + 8, 4)
    putInit(UInt64(record.priority), at + 12, 2)
    putInit(UInt64(record.index), at + 16, 4)
  }
  let initSize = truncate ? initBytes.count - 1 : initBytes.count
  file[0x2000..<(0x2000 + initSize)] = initBytes[..<initSize]

  var names: [UInt8] = [0]
  func name(_ text: String) -> UInt64 {
    let at = names.count
    names += Array(text.utf8) + [0]
    return UInt64(at)
  }
  let textName = name(".text")
  let initName = name(renameInitSection ? ".xirinit" : ".tirinit")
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
  section(2, initName, 1, 0, 0, 0x2000, UInt64(initSize))
  section(3, stringsName, 3, 0, 0, 0x2800, UInt64(names.count))
  return file
}

// A borrowing initializer plan may be used only while its authenticated image
// backing is pinned. Keep every use inside this scope so the tests exercise
// the same lifetime contract the loader imposes on production callers.
private func withInspectedInitializers<Result>(
  _ file: [UInt8], context: ImageInitializerContext = .loadingThread,
  _ body: (ImageInitializerPlan?) throws -> Result
) rethrows -> Result {
  try file.withUnsafeBytes { bytes in
    let image = InspectedImage(entry: 0, notes: ImageNotes(), programHeaders: 64..<120, loaderRecords: nil)
    let plan = inspectImageInitializers(image, file: bytes, machine: ElfMachine.x64, context: context)
    return try body(plan)
  }
}

private func initializersAccepted(
  _ file: [UInt8], context: ImageInitializerContext = .loadingThread
) -> Bool {
  withInspectedInitializers(file, context: context) { $0 != nil }
}

final class ImageInitializerTests: XCTestCase {
  private let ordered = [
    FixtureInitializer(entry: 0x10, tag: 0x1111_2222, priority: 3, index: 9),
    FixtureInitializer(entry: 0x20, tag: 0x3333_4444, priority: 4, index: 2),
  ]

  func testValidatedPlanRunsOnlyAfterSealInCanonicalOrder() throws {
    try withInspectedInitializers(initializerFixture(records: ordered)) { maybePlan in
      var plan = try XCTUnwrap(maybePlan)
      XCTAssertEqual(plan.context, .loadingThread)
      XCTAssertEqual(plan.count, 2)
      XCTAssertNil(plan.next(), "initializers must not run before final load protection")
      XCTAssertTrue(plan.sealForExecution())
      XCTAssertEqual(
        plan.next(),
        ImageInitializerRecord(
          imageOffset: 0x10, typeTag: 0x1111_2222, priority: 3, functionIndex: 9))
      XCTAssertEqual(
        plan.next(),
        ImageInitializerRecord(
          imageOffset: 0x20, typeTag: 0x3333_4444, priority: 4, functionIndex: 2))
      XCTAssertNil(plan.next())
      XCTAssertTrue(plan.complete)
      XCTAssertFalse(plan.sealForExecution(), "sealing is a one-way state edge")
    }
  }

  func testProcessStartAndLateLoadUseTheSpecifiedThreads() throws {
    try withInspectedInitializers(
      initializerFixture(records: ordered), context: .processMainThread
    ) { maybePlan in
      XCTAssertEqual(try XCTUnwrap(maybePlan).context, .processMainThread)
    }
    try withInspectedInitializers(initializerFixture(records: ordered)) { maybePlan in
      XCTAssertEqual(try XCTUnwrap(maybePlan).context, .loadingThread)
    }
  }

  func testRejectsNoncanonicalPriorityAndFunctionIndexOrder() {
    let reversedPriority = [ordered[1], ordered[0]]
    XCTAssertFalse(initializersAccepted(initializerFixture(records: reversedPriority)))

    let equalPriorityOrdered = [
      FixtureInitializer(entry: 0x10, tag: 0x1111_2222, priority: 7, index: 2),
      FixtureInitializer(entry: 0x20, tag: 0x3333_4444, priority: 7, index: 9),
    ]
    XCTAssertTrue(initializersAccepted(initializerFixture(records: equalPriorityOrdered)))
    XCTAssertFalse(
      initializersAccepted(initializerFixture(records: [equalPriorityOrdered[1], equalPriorityOrdered[0]])))

    let duplicateIndex = [
      FixtureInitializer(entry: 0x10, tag: 0x1111_2222, priority: 7, index: 2),
      FixtureInitializer(entry: 0x20, tag: 0x3333_4444, priority: 7, index: 2),
    ]
    XCTAssertFalse(initializersAccepted(initializerFixture(records: duplicateIndex)))
  }

  func testRejectsEntriesThatAreNotValidatedTypedLocalFunctions() {
    var file = initializerFixture(records: ordered)
    // Destroy the second entry's ENDBR64.
    file[0x1020] = 0
    XCTAssertFalse(initializersAccepted(file))

    let badTag = [
      FixtureInitializer(entry: 0x10, tag: 0x1111_2222, priority: 3, index: 9),
      FixtureInitializer(entry: 0x20, tag: 0x1111_2222, priority: 4, index: 2),
    ]
    XCTAssertFalse(initializersAccepted(initializerFixture(records: badTag)))

    let outsideCode = [
      FixtureInitializer(entry: 0x10, tag: 0x1111_2222, priority: 3, index: 9),
      FixtureInitializer(entry: 0x200, tag: 0x3333_4444, priority: 4, index: 2),
    ]
    XCTAssertFalse(initializersAccepted(initializerFixture(records: outsideCode)))
  }

  func testRejectsMalformedHeaderAndRejectsAnEmptyTableSection() {
    XCTAssertFalse(initializersAccepted(initializerFixture(records: ordered, corruptCount: 3)))
    XCTAssertFalse(initializersAccepted(initializerFixture(records: ordered, corruptMagic: true)))
    XCTAssertFalse(initializersAccepted(initializerFixture(records: ordered, corruptReserved: true)))
    XCTAssertFalse(initializersAccepted(initializerFixture(records: ordered, truncate: true)))
    XCTAssertFalse(initializersAccepted(initializerFixture(records: [])))
  }

  func testAbsentInitializerSectionMeansAnEmptyPlan() throws {
    try withInspectedInitializers(initializerFixture(records: ordered, renameInitSection: true)) { maybePlan in
      XCTAssertEqual(try XCTUnwrap(maybePlan).count, 0)
    }
  }

  func testTirinitIsPartOfTheAcceptedNativeSectionInventory() {
    let file = initializerFixture(records: ordered)
    file.withUnsafeBytes { bytes in
      XCTAssertTrue(ELFReader(bytes: bytes).validSectionInventory(programs: 64..<120))
    }
  }

  func testNativeSectionInventoryEnforcesTvisaSectionOrder() {
    var file = initializerFixture(records: ordered)
    let tirinit = Array(".tirinit".utf8)
    let tirdeps = Array(".tirdeps".utf8)
    XCTAssertEqual(tirinit.count, tirdeps.count)
    var nameOffset: Int?
    for start in 0x2800..<(0x3000 - tirinit.count)
    where file[start..<(start + tirinit.count)].elementsEqual(tirinit) {
      nameOffset = start
      break
    }
    guard let at = nameOffset else {
      XCTFail("fixture string table is malformed")
      return
    }
    for index in 0..<tirdeps.count { file[at + index] = tirdeps[index] }

    func inventory() -> Bool {
      file.withUnsafeBytes { ELFReader(bytes: $0).validSectionInventory(programs: 64..<120) }
    }
    XCTAssertTrue(inventory())

    // The fixture's sections are .text then .tirdeps, which is TVISA order.
    // Exchange their section-table entries and the same bytes must be refused:
    // a non-loaded metadata section cannot move .text after the end of TVISA's
    // final layout order.
    let first = 0x3000 + 64
    let second = 0x3000 + 2 * 64
    let firstBytes = file[first..<(first + 64)]
    file[first..<(first + 64)] = file[second..<(second + 64)]
    file[second..<(second + 64)] = firstBytes
    XCTAssertFalse(inventory())
  }
}
