import XCTest
@testable import TarwinLoader

/// A two-segment x64 image whose executable segment holds `sites` trap
/// instructions, eight bytes apart from image offset 0x10, with a
/// `.tirtrap` table at file offset `tableFile` naming site `i` with code
/// `firstCode + i`. Only the cursor reads it, so it has no section headers.
func trapSiteFixture(sites: Int, firstCode: UInt16 = 0x100) -> (file: [UInt8], table: Range<Int>) {
  let textBytes = 0x10 + sites * 8
  let tableFile = (0x1000 + textBytes + 0xfff) & ~0xfff
  let tableBytes = 4 + sites * 8
  var file = [UInt8](repeating: 0, count: tableFile + tableBytes)
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    for i in 0..<bytes { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
  }
  put(0x464c_457f, 0, 4)
  file[4...6] = [2, 1, 1]
  put(3, 16, 2)
  put(UInt64(ElfMachine.x64), 18, 2)
  put(64, 32, 8)
  put(64, 52, 2)
  put(56, 54, 2)
  put(2, 56, 2)
  func program(_ index: Int, _ flags: UInt64, _ offset: Int, _ address: Int, _ bytes: Int) {
    let at = 64 + index * 56
    put(1, at, 4)
    put(flags, at + 4, 4)
    put(UInt64(offset), at + 8, 8)
    put(UInt64(address), at + 16, 8)
    put(UInt64(bytes), at + 32, 8)
    put(UInt64(bytes), at + 40, 8)
    put(0x1000, at + 48, 8)
  }
  program(0, 5, 0x1000, 0, textBytes)
  program(1, 4, tableFile, tableFile - 0x1000, tableBytes)
  put(UInt64(sites), tableFile, 4)
  for site in 0..<sites {
    let offset = 0x10 + site * 8
    let code = (UInt64(firstCode) + UInt64(site)) & 0xffff
    file[0x1000 + offset] = 0x0f
    file[0x1000 + offset + 1] = 0xb9
    file[0x1000 + offset + 2] = 0x80
    put(code, 0x1000 + offset + 3, 4)
    put(UInt64(offset), tableFile + 4 + site * 8, 4)
    put(code, tableFile + 8 + site * 8, 2)
  }
  return (file, tableFile..<tableFile + tableBytes)
}

/// The registration an installer would return for the fixture, with the
/// unwind sections at the image addresses given.
func trapSiteRegistration(
  file: UnsafeRawBufferPointer, table: Range<Int>, unwind: Bool = true,
  systemCalls: Range<UInt64>? = nil, gpu: UInt32 = 0
) -> ImageLoadRegistration? {
  let image = InspectedImage(
    entry: 0x10, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
  guard
    let trap = ImageTrapCursor(section: table, image: image, file: file, machine: ElfMachine.x64),
    let initializers = inspectImageInitializers(
      image, file: file, machine: ElfMachine.x64, context: .processMainThread)
  else { return nil }
  let tables = ImageExceptionTables(
    trap: trap,
    unwindIndex: unwind ? ImageSectionExtent(fileRange: 0x40..<0x60, imageAddress: 0x40) : nil,
    unwindFrame: unwind ? ImageSectionExtent(fileRange: 0x60..<0xa0, imageAddress: 0x60) : nil,
    lsda: nil)
  return ImageLoadRegistration(
    exceptionTables: tables, initializers: initializers, systemCallRange: systemCalls,
    gpuEntryCount: gpu)
}

func placed(_ base: UInt64, span: UInt64 = 0x10000) -> ImagePlacementReservation {
  ImagePlacementReservation(
    range: base..<base + span, machine: ElfMachine.x64, span: span, alignment: 0x1000)
}

final class ProcessImageTablesTests: XCTestCase {
  private func withTables(
    capacity: Int, sites: Int = 7,
    _ body: (inout ProcessImageTables, UnsafeRawBufferPointer, Range<Int>) -> Void
  ) {
    let fixture = trapSiteFixture(sites: sites)
    let records = UnsafeMutableBufferPointer<ProcessImageRecord>.allocate(capacity: capacity)
    records.initialize(repeating: ProcessImageRecord())
    defer { records.deallocate() }
    fixture.file.withUnsafeBytes { file in
      var tables = ProcessImageTables(records: records)
      body(&tables, file, fixture.table)
    }
  }

  func testTrapAtRegisteredSiteReportsTheTableCodeAtTheLoadAddress() {
    withTables(capacity: 4) { tables, file, table in
      let base: UInt64 = 0x1_2340_0000
      XCTAssertNil(tables.trapCode(at: base + 0x10))
      guard let registration = trapSiteRegistration(file: file, table: table),
        case .registered = tables.register(registration, placement: placed(base))
      else { return XCTFail("not registered") }
      for site in 0..<7 {
        XCTAssertEqual(tables.trapCode(at: base + 0x10 + UInt64(site) * 8), 0x100 + UInt16(site))
      }
      // Not a site of the table: the byte after one, and the image's ends.
      XCTAssertNil(tables.trapCode(at: base + 0x11))
      XCTAssertNil(tables.trapCode(at: base))
      XCTAssertNil(tables.trapCode(at: base + 0x10000))
      XCTAssertNil(tables.trapCode(at: base - 1))
      // The image offset alone is not a site: it is one only at the base.
      XCTAssertNil(tables.trapCode(at: 0x10))
    }
  }

  func testEachImageAnswersForItsOwnAddressesInAnyRegistrationOrder() {
    let low = trapSiteFixture(sites: 3, firstCode: 0x200)
    let high = trapSiteFixture(sites: 5, firstCode: 0x300)
    let records = UnsafeMutableBufferPointer<ProcessImageRecord>.allocate(capacity: 3)
    records.initialize(repeating: ProcessImageRecord())
    defer { records.deallocate() }
    low.file.withUnsafeBytes { lowFile in
      high.file.withUnsafeBytes { highFile in
        var tables = ProcessImageTables(records: records)
        let lowBase: UInt64 = 0x1_0000_0000
        let highBase: UInt64 = 0x7_0000_0000
        // The higher image first: order of registration is not order of address.
        guard
          let highRegistration = trapSiteRegistration(file: highFile, table: high.table),
          let lowRegistration = trapSiteRegistration(file: lowFile, table: low.table, unwind: false),
          case .registered = tables.register(highRegistration, placement: placed(highBase)),
          case .registered = tables.register(lowRegistration, placement: placed(lowBase))
        else { return XCTFail("not registered") }
        XCTAssertEqual(tables.count, 2)
        XCTAssertEqual(tables.trapCode(at: lowBase + 0x10), 0x200)
        XCTAssertEqual(tables.trapCode(at: highBase + 0x10), 0x300)
        // Site 4 exists in the higher image only.
        XCTAssertEqual(tables.trapCode(at: highBase + 0x30), 0x304)
        XCTAssertNil(tables.trapCode(at: lowBase + 0x30))
        // Between the two images there is no image.
        XCTAssertNil(tables.trapCode(at: lowBase + 0x10000 + 0x10))
        XCTAssertNil(tables.unwindTables(containing: lowBase + 0x10000))

        let highUnwind = tables.unwindTables(containing: highBase + 0x9000)
        XCTAssertEqual(highUnwind?.image, highBase..<highBase + 0x10000)
        XCTAssertEqual(highUnwind?.index, ProcessImageSection(address: highBase + 0x40, bytes: 0x20))
        XCTAssertEqual(highUnwind?.frame, ProcessImageSection(address: highBase + 0x60, bytes: 0x40))
        XCTAssertNil(highUnwind?.lsda)
        let lowUnwind = tables.unwindTables(containing: lowBase)
        XCTAssertEqual(lowUnwind?.image, lowBase..<lowBase + 0x10000)
        XCTAssertNil(lowUnwind?.index)
      }
    }
  }

  func testWithdrawnImageNoLongerAnswersAndItsAddressesCanBeRegisteredAgain() {
    withTables(capacity: 2) { tables, file, table in
      let base: UInt64 = 0x2_0000_0000
      guard let registration = trapSiteRegistration(file: file, table: table, gpu: 9),
        case .registered(let first) = tables.register(registration, placement: placed(base)),
        case .registered(let other) = tables.register(
          registration, placement: placed(base + 0x10000))
      else { return XCTFail("not registered") }
      XCTAssertEqual(tables.gpuEntryCount(first), 9)
      XCTAssertTrue(tables.withdraw(first))
      XCTAssertNil(tables.trapCode(at: base + 0x10))
      XCTAssertNil(tables.unwindTables(containing: base + 0x10))
      XCTAssertNil(tables.gpuEntryCount(first))
      XCTAssertEqual(tables.trapCode(at: base + 0x10010), 0x100)
      // A handle is good once.
      XCTAssertFalse(tables.withdraw(first))
      XCTAssertEqual(tables.count, 1)

      // The same addresses, registered again, are another registration:
      // the old handle does not withdraw it.
      guard case .registered(let again) = tables.register(registration, placement: placed(base))
      else { return XCTFail("not registered again") }
      XCTAssertFalse(tables.withdraw(first))
      XCTAssertEqual(tables.trapCode(at: base + 0x10), 0x100)
      XCTAssertTrue(tables.withdraw(again))
      XCTAssertTrue(tables.withdraw(other))
      XCTAssertEqual(tables.count, 0)
    }
  }

  func testRefusedRegistrationsChangeNothing() {
    withTables(capacity: 2) { tables, file, table in
      let base: UInt64 = 0x3_0000_0000
      guard let registration = trapSiteRegistration(file: file, table: table),
        case .registered = tables.register(registration, placement: placed(base))
      else { return XCTFail("not registered") }

      // Sharing any address with a registered image, from either side.
      XCTAssertEqual(tables.register(registration, placement: placed(base)), .overlaps)
      XCTAssertEqual(tables.register(registration, placement: placed(base + 0xf000)), .overlaps)
      XCTAssertEqual(tables.register(registration, placement: placed(base - 0x1000)), .overlaps)
      XCTAssertEqual(
        tables.register(registration, placement: placed(base - 0x1000, span: 0x20000)), .overlaps)
      // An unwind section the reservation does not hold.
      XCTAssertEqual(
        tables.register(registration, placement: placed(base + 0x10000, span: 0x80)),
        .outsideImage)
      XCTAssertEqual(tables.count, 1)
      XCTAssertNil(tables.trapCode(at: base + 0x10010))

      // Adjacent is not overlapping; then the storage is full.
      guard case .registered = tables.register(registration, placement: placed(base + 0x10000))
      else { return XCTFail("adjacent image refused") }
      XCTAssertEqual(tables.register(registration, placement: placed(base + 0x40000)), .full)
      XCTAssertEqual(tables.count, 2)
      XCTAssertNil(tables.trapCode(at: base + 0x40010))
    }
  }

  func testAProcessHasOneSystemCallIntervalFromTheImageThatHoldsIt() {
    withTables(capacity: 3) { tables, file, table in
      let base: UInt64 = 0x4_0000_0000
      let calls = base + 0x1000..<base + 0x2000
      XCTAssertNil(tables.systemCallRange)
      guard
        let library = trapSiteRegistration(file: file, table: table, systemCalls: calls),
        let ordinary = trapSiteRegistration(file: file, table: table)
      else { return XCTFail("no registration") }

      // The interval must be the registering image's own.
      XCTAssertEqual(
        tables.register(library, placement: placed(base + 0x100000)), .systemCallRange)
      XCTAssertNil(tables.systemCallRange)
      XCTAssertEqual(tables.count, 0)

      guard case .registered(let handle) = tables.register(library, placement: placed(base)),
        case .registered(let plain) = tables.register(ordinary, placement: placed(base + 0x20000))
      else { return XCTFail("not registered") }
      XCTAssertEqual(tables.systemCallRange, calls)

      // A second image cannot bring a second interval.
      let second = base + 0x41000..<base + 0x42000
      guard let other = trapSiteRegistration(file: file, table: table, systemCalls: second)
      else { return XCTFail("no registration") }
      XCTAssertEqual(tables.register(other, placement: placed(base + 0x40000)), .systemCallRange)
      XCTAssertEqual(tables.systemCallRange, calls)

      // It goes with its image and not with another's.
      XCTAssertTrue(tables.withdraw(plain))
      XCTAssertEqual(tables.systemCallRange, calls)
      XCTAssertTrue(tables.withdraw(handle))
      XCTAssertNil(tables.systemCallRange)
      guard case .registered = tables.register(other, placement: placed(base + 0x40000))
      else { return XCTFail("interval not free again") }
      XCTAssertEqual(tables.systemCallRange, second)
    }
  }

  func testRegistrationBytesOverlappingTableStorageAreRefusedBeforeRegistration() {
    let fixture = trapSiteFixture(sites: 2)
    let records = UnsafeMutableBufferPointer<ProcessImageRecord>.allocate(capacity: 200)
    records.initialize(repeating: ProcessImageRecord())
    defer { records.deallocate() }
    let byteCount = records.count * MemoryLayout<ProcessImageRecord>.stride
    precondition(byteCount >= fixture.file.count)
    let storage = UnsafeMutableRawBufferPointer(start: records.baseAddress, count: byteCount)
    storage.copyBytes(from: fixture.file)
    let overlappingFile = UnsafeRawBufferPointer(
      start: storage.baseAddress, count: fixture.file.count)
    var tables = ProcessImageTables(records: records)
    guard let registration = trapSiteRegistration(file: overlappingFile, table: fixture.table)
    else { return XCTFail("overlapping fixture was not a valid registration") }
    XCTAssertEqual(
      tables.register(registration, placement: placed(0x5_0000_0000)), .imageMemoryOverlaps)
    XCTAssertEqual(tables.count, 0)
  }

  func testTrapLookupAgreesWithTheTableReadInOrder() {
    // Parity: every entry the cursor yields in order is what the lookup
    // answers, and offsets between entries answer nothing.
    let fixture = trapSiteFixture(sites: 257, firstCode: 0x1000)
    fixture.file.withUnsafeBytes { file in
      let image = InspectedImage(
        entry: 0x10, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
      guard var cursor = ImageTrapCursor(
        section: fixture.table, image: image, file: file, machine: ElfMachine.x64)
      else { return XCTFail("table refused") }
      var seen = 0
      while let entry = cursor.next() {
        XCTAssertEqual(cursor.code(at: entry.offset), entry.code)
        XCTAssertNil(cursor.code(at: entry.offset + 1))
        XCTAssertNil(cursor.code(at: entry.offset - 1))
        seen += 1
      }
      XCTAssertEqual(seen, 257)
      // Exhausting the cursor does not change what a lookup finds.
      XCTAssertEqual(cursor.code(at: 0x10), 0x1000)
      XCTAssertNil(cursor.code(at: 0))
      XCTAssertNil(cursor.code(at: UInt32.max))
    }
  }
}
