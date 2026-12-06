import TarwinArchAarch64
import TarwinPanic
import Testing
import XCTest

@testable import TarwinPanicFaults

/// A pinned image extent for table tests. The table deliberately reads raw
/// memory, as it does in the kernel, rather than a copy made for the test.
final class TrapImage {
  let bytes: UnsafeMutableRawBufferPointer

  init(count: Int) {
    bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 16)
    for index in 0..<count { bytes[index] = 0 }
  }
  deinit { bytes.deallocate() }

  var base: UInt64 { UInt64(UInt(bitPattern: bytes.baseAddress!)) }

  func write16(_ at: Int, _ value: UInt16) {
    bytes[at] = UInt8(truncatingIfNeeded: value)
    bytes[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
  }
  func write32(_ at: Int, _ value: UInt32) {
    for index in 0..<4 {
      bytes[at + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
    }
  }
  func writeTable(_ at: Int, entries: [(offset: UInt32, code: UInt16)]) {
    write32(at, UInt32(entries.count))
    for (index, entry) in entries.enumerated() {
      write32(at + 4 + index * 8, entry.offset)
      write16(at + 8 + index * 8, entry.code)
      write16(at + 10 + index * 8, 0)
    }
  }
  func aarch64Trap(_ at: Int, code: UInt16) {
    write32(at, 0xd420_0000 | UInt32(code) << 5)
  }
  func x64Trap(_ at: Int, code: UInt16) {
    bytes[at] = 0x0f
    bytes[at + 1] = 0xb9
    bytes[at + 2] = 0x80
    write32(at + 3, UInt32(code))
    bytes[at + 7] = 0
  }
  func rv64Trap(_ at: Int, code: UInt16) {
    let value = UInt32(code)
    if value < 2048 {
      write32(at - 4, value << 20 | 0x293)
    } else {
      let high = (value + 0x800) >> 12
      let low = value &- (high << 12)
      write32(at - 8, high << 12 | 0x2b7)
      write32(at - 4, (low & 0xfff) << 20 | 5 << 15 | 0x29b)
    }
    write32(at, 0x0010_0073)
  }
  func construct(
    _ architecture: KernelTrapArchitecture, at tableAt: Int, entries: [(offset: UInt32, code: UInt16)]
  ) -> KernelTrapTable? {
    KernelTrapTable(
      architecture: architecture, imageBase: base, imageBytes: UInt64(bytes.count),
      tableOffset: UInt64(tableAt), tableBytes: UInt64(4 + entries.count * 8))
  }

  func table(
    _ architecture: KernelTrapArchitecture, at tableAt: Int, entries: [(offset: UInt32, code: UInt16)]
  ) -> KernelTrapTable? {
    writeTable(tableAt, entries: entries)
    return construct(architecture, at: tableAt, entries: entries)
  }
}

@Suite struct KernelTrapTableTests {
  @Test func exactProgramCountersFindTheirCodesAndNeighboursFindNone() throws {
    let image = TrapImage(count: 0x400)
    image.aarch64Trap(0x40, code: 2)
    image.aarch64Trap(0x80, code: 6)
    image.aarch64Trap(0xc0, code: 3)
    let table = try #require(
      image.table(.aarch64, at: 0x300, entries: [(0x40, 2), (0x80, 6), (0xc0, 3)]))

    #expect(table.entryCount == 3)
    #expect(table.code(at: image.base + 0x40) == 2)
    #expect(table.code(at: image.base + 0x80) == 6)
    #expect(table.code(at: image.base + 0xc0) == 3)
    #expect(table.code(at: image.base + 0x41) == nil)
    #expect(table.code(at: image.base + 0x7f) == nil)
    #expect(table.code(at: image.base - 4) == nil)
    #expect(table.code(at: image.base + 0x1_0000_0000) == nil)
  }

  @Test func x64EntriesUseTheExactTvisaInstructionEncoding() throws {
    let image = TrapImage(count: 0x300)
    image.x64Trap(0x50, code: 4)
    let table = try #require(image.table(.x64, at: 0x200, entries: [(0x50, 4)]))
    #expect(table.code(at: image.base + 0x50) == 4)

    image.bytes[0x51] = 0xb8
    #expect(image.table(.x64, at: 0x200, entries: [(0x50, 4)]) == nil)
  }

  @Test func rv64SmallAndLargeImmediateTrapEncodingsAreAcceptedExactly() throws {
    let image = TrapImage(count: 0x300)
    image.rv64Trap(0x60, code: 1)
    image.rv64Trap(0x90, code: 4_000)
    let table = try #require(image.table(.rv64, at: 0x200, entries: [(0x60, 1), (0x90, 4_000)]))
    #expect(table.code(at: image.base + 0x60) == 1)
    #expect(table.code(at: image.base + 0x90) == 4_000)

    image.write32(0x8c, 0x293)
    #expect(image.table(.rv64, at: 0x200, entries: [(0x60, 1), (0x90, 4_000)]) == nil)
  }


  @Test func aValidatedTableSuppliesTheTrapFrameCause() throws {
    let image = TrapImage(count: 0x400)
    let code = PanicCode.assertionFailed.rawValue
    image.aarch64Trap(0x40, code: code)
    let table = try #require(image.table(.aarch64, at: 0x300, entries: [(0x40, code)]))
    let pc = image.base + 0x40
    var frame = Frame(bytes: ArmTrapLayout.allocationSize)
    frame[ArmTrapLayout.esr] = 0x3c << 26 | 1
    frame[ArmTrapLayout.elr] = pc

    let cause = ArmKernelFaultFrame.cause(
      cpu: 2, word: { frame[$0] }, trapSite: { table.code(at: $0) })
    #expect(cause.code == .assertionFailed)
    #expect(cause.subject == UInt64(code))
  }

  @Test func malformedShapeOrderingPaddingOrInstructionRefusesTheWholeTable() {
    let image = TrapImage(count: 0x400)
    image.aarch64Trap(0x40, code: 2)
    image.aarch64Trap(0x80, code: 6)
    let entries: [(offset: UInt32, code: UInt16)] = [(0x40, 2), (0x80, 6)]
    #expect(image.table(.aarch64, at: 0x300, entries: entries) != nil)

    // Wrong byte length: one byte missing from the second entry.
    image.writeTable(0x300, entries: entries)
    #expect(
      KernelTrapTable(
        architecture: .aarch64, imageBase: image.base, imageBytes: UInt64(image.bytes.count),
        tableOffset: 0x300, tableBytes: UInt64(4 + entries.count * 8 - 1)) == nil)

    // Padding is evidence and must remain zero.
    image.writeTable(0x300, entries: entries)
    image.write16(0x312, 1)
    #expect(image.construct(.aarch64, at: 0x300, entries: entries) == nil)

    // Entries must strictly increase.
    image.writeTable(0x300, entries: [(0x40, 2), (0x40, 6)])
    #expect(image.construct(.aarch64, at: 0x300, entries: entries) == nil)

    // The instruction must carry the same code as the table entry.
    image.aarch64Trap(0x80, code: 5)
    #expect(image.table(.aarch64, at: 0x300, entries: entries) == nil)
  }

  @Test func anEmptyExactTableIsValidAndMatchesNothing() throws {
    let image = TrapImage(count: 0x100)
    let empty: [(offset: UInt32, code: UInt16)] = []
    let table = try #require(image.table(.aarch64, at: 0x80, entries: empty))
    #expect(table.entryCount == 0)
    #expect(table.code(at: image.base) == nil)
  }

  @Test func tableOutsideTheImageOrAtAnOverflowingEndIsRefused() {
    let image = TrapImage(count: 0x400)
    image.aarch64Trap(0x40, code: 2)
    image.writeTable(0x300, entries: [(0x40, 2)])
    #expect(
      KernelTrapTable(
        architecture: .aarch64, imageBase: image.base, imageBytes: 0x300,
        tableOffset: 0x300, tableBytes: 12) == nil)
  }

  @Test func lookupRemainsCorrectAtTheKernelScale() throws {
    let count = 16_384
    let instructionBytes = (count + 1) * 4
    let tableAt = instructionBytes
    let image = TrapImage(count: tableAt + 4 + count * 8)
    var entries: [(offset: UInt32, code: UInt16)] = []
    entries.reserveCapacity(count)
    for index in 0..<count {
      let at = (index + 1) * 4
      // Trap numbers repeat through the valid panic-code space; lookup is
      // positional, so repetition does not make the table ambiguous.
      let code = UInt16(index % 7 + 1)
      image.aarch64Trap(at, code: code)
      entries.append((UInt32(at), code))
    }
    let table = try #require(image.table(.aarch64, at: tableAt, entries: entries))
    #expect(table.entryCount == count)
    #expect(table.code(at: image.base + 4) == 1)
    #expect(table.code(at: image.base + UInt64((count / 2 + 1) * 4)) == UInt16(count / 2 % 7 + 1))
    #expect(table.code(at: image.base + UInt64(count * 4)) == UInt16((count - 1) % 7 + 1))
    #expect(table.code(at: image.base + UInt64((count + 1) * 4)) == nil)
  }
}

final class KernelTrapTableBenchmark: XCTestCase {
  /// Random-order exact lookups in a 16,384-site table. The binary search is
  /// the operation a panic performs once; it must not scan the table.
  func testLookupBenchmarkAtKernelScale() throws {
    let count = 16_384
    let instructionBytes = (count + 1) * 4
    let image = TrapImage(count: instructionBytes + 4 + count * 8)
    var entries: [(offset: UInt32, code: UInt16)] = []
    entries.reserveCapacity(count)
    for index in 0..<count {
      let at = (index + 1) * 4
      let code = UInt16(index % 7 + 1)
      image.aarch64Trap(at, code: code)
      entries.append((UInt32(at), code))
    }
    let table = try XCTUnwrap(image.table(.aarch64, at: instructionBytes, entries: entries))
    var checked = 0
    measure {
      checked = 0
      for iteration in 0..<2_000 {
        // 8,191 is coprime with the table population, so lookups cover all
        // halves of the table rather than a cache-friendly ascending walk.
        let index = (iteration * 8_191) % count
        let pc = image.base + UInt64((index + 1) * 4)
        if table.code(at: pc) == UInt16(index % 7 + 1) { checked += 1 }
      }
    }
    XCTAssertEqual(checked, 2_000)
  }
}
