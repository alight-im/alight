import TarwinDevice
import XCTest

/// An independent model of a VT-d unit's interrupt side: registers, the
/// invalidation queue, the interrupt entry cache and the architectural
/// handling of one interrupt request (VT-d specification, chapter 5).
private final class Machine {
  var words: [UInt64: UInt64] = [:], owned: Set<UInt64> = [], next: UInt64 = 0x10_0000
  var cap: UInt64 =
    6 | 1 << 9 | 38 << 16 | (0x200 / 16) << 24 | 1 << 39 | 3 << 40 | 3 << 54 | 1 << 60
  var ecap: UInt64 = 2 | 4 | 1 << 3 | 1 << 4 | 7 << 20 | 1 << 43 | 1 << 46
  var r32: [UInt32: UInt32] = [:], r64: [UInt32: UInt64] = [:]
  var state: UInt32 = 0, latched: UInt32 = 0, head: UInt64 = 0
  var stuck = false, acknowledges = true
  /// The table pointer the unit latched, and its cached entries.
  var pointer: UInt64 = 0, cache: [UInt32: (UInt64, UInt64)] = [:]
  var commands: [UInt32] = [], invalidations = 0

  func process() {
    guard !stuck, state & (1 << 26) != 0, latched & 0x70 == 0 else { return }
    let queue = r64[0x90, default: 0] & ~UInt64(4095)
    let tail = r64[0x88, default: 0] >> 5
    while head != tail {
      let slot = queue + head * 32
      let low = words[slot, default: 0], high = words[slot + 8, default: 0]
      let kind = low & 15
      guard words[slot + 16, default: 0] == 0, words[slot + 24, default: 0] == 0,
        (1...8).contains(kind)
      else {
        latched |= 1 << 4
        return
      }
      head = (head + 1) % 128
      switch kind {
      case 4:
        invalidations += 1
        if low & 16 == 0 {
          cache = [:]
        } else {
          let index = UInt32((low >> 32) & 0xffff), mask = UInt32((low >> 27) & 31)
          cache = cache.filter { $0.key >> mask != index >> mask }
        }
      case 5: if low & 32 != 0 { words[high] = low >> 32 }
      default: break
      }
    }
  }

  enum Outcome: Equatable {
    /// Remapping is off: the device chose the vector and the CPU itself.
    case unchecked(vector: UInt8, destination: UInt32)
    case delivered(vector: UInt8, destination: UInt32, level: Bool)
    case blocked(reason: UInt8)
  }
  private func fault(_ reason: UInt8, _ source: UInt16, _ index: UInt32) -> Outcome {
    for n in 0..<UInt32(4) where r32[0x200 + n * 16 + 12, default: 0] >> 31 == 0 {
      r64[0x200 + n * 16] = UInt64(index) << 48
      r32[0x200 + n * 16 + 8] = UInt32(source)
      r32[0x200 + n * 16 + 12] = 1 << 31 | UInt32(reason)
      break
    }
    return .blocked(reason: reason)
  }
  /// One interrupt request: a 32-bit write of `data` to `address` by `source`.
  func raise(_ source: UInt16, _ address: UInt64, _ data: UInt32) -> Outcome {
    precondition(address >> 20 == 0xfee)
    guard state & (1 << 25) != 0 else {
      return .unchecked(
        vector: UInt8(truncatingIfNeeded: data), destination: UInt32((address >> 12) & 255))
    }
    guard address & 16 != 0 else {
      if state & (1 << 23) != 0 {
        return .unchecked(
          vector: UInt8(truncatingIfNeeded: data), destination: UInt32((address >> 12) & 255))
      }
      return fault(0x25, source, 0)
    }
    var index = UInt32((address >> 5) & 0x7fff) | UInt32((address >> 2) & 1) << 15
    if address & 8 != 0 { index += data & 0xffff }
    guard index < UInt32(2) << UInt32(pointer & 15) else { return fault(0x21, source, index) }
    let at = (pointer & ~UInt64(4095)) + UInt64(index) * 16
    let (low, high) = cache[index] ?? (words[at, default: 0], words[at + 8, default: 0])
    guard low & 1 != 0 else { return fault(0x22, source, index) }
    guard low & 0xff00_7000 == 0, high >> 20 == 0, low & (1 << 15) == 0 else {
      return fault(0x24, source, index)
    }
    cache[index] = (low, high)
    let sid = UInt16(truncatingIfNeeded: high)
    switch (high >> 18) & 3 {
    case 0: break
    case 1:
      let ignored: UInt16 = [0, 4, 6, 7][Int((high >> 16) & 3)]
      guard source & ~ignored == sid & ~ignored else { return fault(0x26, source, index) }
    case 2:
      guard (sid >> 8...sid & 255).contains(source >> 8) else { return fault(0x26, source, index) }
    default: return fault(0x24, source, index)
    }
    guard (low >> 5) & 7 == 0, low & 4 == 0 else { fatalError("model: fixed physical delivery only") }
    let wide = pointer & (1 << 11) != 0
    return .delivered(
      vector: UInt8(truncatingIfNeeded: low >> 16),
      destination: wide ? UInt32(low >> 32) : UInt32((low >> 40) & 255), level: low & 16 != 0)
  }
  func raise(_ source: UInt16, _ message: VtdInterruptMessage, number: UInt32 = 0) -> Outcome {
    raise(source, message.address, message.data | number)
  }
}
private struct Memory: VtdTableMemory {
  let m: Machine
  func allocateTable() -> UInt64? {
    defer { m.next += 4096 }
    m.owned.insert(m.next)
    return m.next
  }
  func run(pages: UInt64) -> UInt64 {
    let base = m.next
    for i in 0..<pages { m.owned.insert(base + i * 4096) }
    m.next += pages * 4096
    return base
  }
  func word(_ p: UInt64) -> UInt64? { m.words[p, default: 0] }
  func publish(_ p: UInt64, _ v: UInt64) -> Bool {
    XCTAssertTrue(m.owned.contains(p & ~4095), "store outside table memory")
    XCTAssertEqual(p & 7, 0)
    m.words[p] = v
    return true
  }
}
private struct Registers: VtdRegisters {
  let m: Machine
  func read32(_ o: UInt32) -> UInt32 {
    m.process()
    switch o {
    case 0x1c: return m.state
    case 0x34:
      let recording = (0..<4).contains { m.r32[0x200 + UInt32($0) * 16 + 12, default: 0] >> 31 != 0 }
      return m.latched | (recording ? 2 : 0)
    default: return m.r32[o, default: 0]
    }
  }
  func read64(_ o: UInt32) -> UInt64 {
    m.process()
    switch o {
    case 0x08: return m.cap
    case 0x10: return m.ecap
    case 0x80: return m.head << 5
    default: return m.r64[o, default: 0]
    }
  }
  func write32(_ o: UInt32, _ v: UInt32) {
    switch o {
    case 0x18:
      m.commands.append(v)
      guard m.acknowledges else { break }
      // Bits 31, 26, 25 and 23 are states the command sets or clears.
      let held: UInt32 = 1 << 31 | 1 << 26 | 1 << 25 | 1 << 23
      m.state = m.state & ~held | v & held
      if v & (1 << 30) != 0 { m.state |= 1 << 30 }
      if v & (1 << 24) != 0 {
        m.pointer = m.r64[0xb8, default: 0]
        m.state |= 1 << 24
      }
    case 0x34: m.latched &= ~v
    default:
      if v >> 31 != 0, o >= 0x200 { m.r32[o, default: 0] &= ~(1 << 31) } else { m.r32[o] = v }
    }
    m.process()
  }
  func write64(_ o: UInt32, _ v: UInt64) {
    m.r64[o] = v
    m.process()
  }
  func expired() -> Bool { true }
}

final class VtdInterruptTests: XCTestCase {
  private let nic = VtdInterruptSource.requester(0x0300)
  private func unit(_ change: (Machine) -> Void = { _ in }) -> (
    Machine, VtdScalableUnit, Memory, Registers
  ) {
    let machine = Machine()
    change(machine)
    var m = Memory(m: machine)
    var r = Registers(m: machine)
    let unit = VtdScalableUnit(registerBytes: 0x1000, physicalBits: 46, registers: &r, memory: &m)!
    XCTAssertTrue(unit.start(allRequestersBlocked: true, registers: &r, memory: &m))
    return (machine, unit, m, r)
  }
  private func started(indexBits: UInt8 = 8) -> (
    Machine, VtdScalableUnit, VtdInterruptRemapping, Memory, Registers
  ) {
    var (machine, unit, m, r) = unit()
    let table = m.run(pages: max(1, (16 << UInt64(indexBits)) / 4096))
    let remapping = VtdInterruptRemapping(
      registerBytes: 0x1000, table: table, indexBits: indexBits, unit: unit, registers: &r)!
    XCTAssertTrue(remapping.start(unit: unit, registers: &r, memory: &m))
    return (machine, unit, remapping, m, r)
  }
  private func target(_ vector: UInt8, _ cpu: UInt32, level: Bool = false) -> VtdInterruptTarget {
    VtdInterruptTarget(vector: vector, destination: cpu, levelTriggered: level)!
  }

  func testRefusesAUnitThatCannotRemapForTheKernelsInterruptController() {
    func probe(
      bytes: UInt32 = 0x1000, bits: UInt8 = 8, table: UInt64? = nil, _ change: (Machine) -> Void
    ) -> Bool {
      var (machine, unit, m, r) = unit()
      change(machine)
      return VtdInterruptRemapping(
        registerBytes: bytes, table: table ?? m.run(pages: 1), indexBits: bits, unit: unit,
        registers: &r) != nil
    }
    XCTAssertTrue(probe { _ in })
    XCTAssertFalse(probe { $0.ecap &= ~(1 << 3) }, "no interrupt remapping")
    XCTAssertFalse(probe { $0.ecap &= ~(1 << 4) }, "no x2APIC destinations")
    XCTAssertFalse(probe { $0.ecap = .max }, "absent unit")
    XCTAssertFalse(probe(bytes: 0xb8) { _ in }, "the table register is outside the registers")
    XCTAssertFalse(probe(bits: 0) { _ in })
    XCTAssertFalse(probe(bits: 17) { _ in }, "more entries than a request can name")
    XCTAssertFalse(probe(table: 0x10_0800) { _ in }, "table not page aligned")
    XCTAssertFalse(probe(table: 0) { _ in })
    XCTAssertFalse(probe(table: 1 << 46) { _ in }, "table above the machine's memory")
    XCTAssertFalse(probe(bits: 16, table: (1 << 46) - 4096) { _ in }, "table ends above memory")
  }

  func testTargetsNeverNameAnExceptionVector() {
    XCTAssertNil(VtdInterruptTarget(vector: 31, destination: 0))
    XCTAssertNotNil(VtdInterruptTarget(vector: 32, destination: 0))
  }

  func testStartNeverTakesOverAnEnabledTable() {
    let cases: [(String, (Machine) -> Void)] = [
      ("remapping already on", { machine in machine.state |= 1 << 25 }),
      ("compatibility format allowed", { machine in machine.state |= 1 << 23 }),
      ("no invalidation queue", { machine in machine.state &= ~(1 << 26) }),
      ("absent unit", { machine in machine.state = .max }),
    ]
    for (name, change) in cases {
      var (machine, unit, m, r) = unit()
      let table = m.run(pages: 1)
      let remapping = VtdInterruptRemapping(
        registerBytes: 0x1000, table: table, indexBits: 8, unit: unit, registers: &r)!
      change(machine)
      machine.commands = []
      XCTAssertFalse(remapping.start(unit: unit, registers: &r, memory: &m), name)
      XCTAssertTrue(machine.commands.isEmpty, "\(name): the unit was commanded")
      XCTAssertNil(machine.r64[0xb8], "\(name): the table register was written")
    }
  }

  func testStartFailsWhenTheUnitDoesNotAnswer() {
    var (machine, unit, m, r) = unit()
    let remapping = VtdInterruptRemapping(
      registerBytes: 0x1000, table: m.run(pages: 1), indexBits: 8, unit: unit, registers: &r)!
    machine.acknowledges = false
    XCTAssertFalse(remapping.start(unit: unit, registers: &r, memory: &m))
    XCTAssertEqual(machine.state & (1 << 25), 0)
    machine.acknowledges = true
    machine.stuck = true
    XCTAssertFalse(
      remapping.start(unit: unit, registers: &r, memory: &m), "the cache was not invalidated")
    XCTAssertEqual(machine.state & (1 << 25), 0, "enabled over an unknown cache")
  }

  func testStartKeepsTheUnitsTranslationAndBlocksEveryRequest() {
    var (machine, unit, m, r) = unit()
    let table = m.run(pages: 1)
    // What an earlier owner of the memory left there: an entry that lets
    // anyone raise vector 0x40 on CPU 0.
    machine.words[table + 5 * 16] = 1 | 0x40 << 16
    let free = machine.raise(0x0300, 0xfee0_1000, 0x30)
    XCTAssertEqual(free, .unchecked(vector: 0x30, destination: 1), "the model's unremapped unit")
    let remapping = VtdInterruptRemapping(
      registerBytes: 0x1000, table: table, indexBits: 8, unit: unit, registers: &r)!
    machine.commands = []
    XCTAssertTrue(remapping.start(unit: unit, registers: &r, memory: &m))
    XCTAssertEqual(
      machine.state & (1 << 31 | 1 << 30 | 1 << 26), 1 << 31 | 1 << 30 | 1 << 26,
      "DMA translation or the queue was turned off")
    XCTAssertTrue(machine.commands.allSatisfy { $0 & (1 << 30) == 0 }, "the root table was set again")
    XCTAssertEqual(machine.raise(0x0300, 0xfee0_1000, 0x30), .blocked(reason: 0x25))
    for index: UInt32 in [0, 5, 255] {
      XCTAssertEqual(remapping.slot(index, memory: &m), .vacant)
      XCTAssertEqual(
        machine.raise(0x0300, remapping.message(index: index)!), .blocked(reason: 0x22))
    }
    XCTAssertEqual(remapping.entries, 256)
  }

  func testAnEntryServesOnlyTheRequesterItWasInstalledFor() {
    var (machine, _, remapping, m, _) = started()
    XCTAssertTrue(remapping.install(index: 7, source: nic, target: target(0x51, 0x1_0003), memory: &m))
    let message = remapping.message(index: 7)!
    XCTAssertEqual(
      machine.raise(0x0300, message), .delivered(vector: 0x51, destination: 0x1_0003, level: false))
    XCTAssertEqual(remapping.slot(7, memory: &m), .live(target(0x51, 0x1_0003)))
    // Another function forging the same message, and the owner naming
    // entries it was not given.
    XCTAssertEqual(machine.raise(0x0301, message), .blocked(reason: 0x26))
    XCTAssertEqual(machine.raise(0x0300, remapping.message(index: 8)!), .blocked(reason: 0x22))
    XCTAssertEqual(machine.raise(0x0300, message.address, 1), .blocked(reason: 0x22))
    XCTAssertEqual(machine.raise(0x0300, message.address | 0xf_ffe0, 0), .blocked(reason: 0x21))
    XCTAssertEqual(machine.raise(0x0300, 0xfee0_0000, 0x51), .blocked(reason: 0x25))
  }

  func testAnOccupiedPositionIsNotGivenAgain() {
    var (machine, _, remapping, m, _) = started()
    XCTAssertTrue(remapping.install(index: 7, source: nic, target: target(0x51, 3), memory: &m))
    XCTAssertTrue(
      remapping.install(index: 7, source: nic, target: target(0x51, 3), memory: &m),
      "repeating an installation")
    XCTAssertFalse(remapping.install(index: 7, source: nic, target: target(0x52, 3), memory: &m))
    XCTAssertFalse(
      remapping.install(index: 7, source: .requester(0x0400), target: target(0x51, 3), memory: &m))
    XCTAssertFalse(remapping.install(index: 256, source: nic, target: target(0x51, 3), memory: &m))
    XCTAssertEqual(remapping.slot(256, memory: &m), .damaged)
    XCTAssertEqual(
      machine.raise(0x0300, remapping.message(index: 7)!),
      .delivered(vector: 0x51, destination: 3, level: false))
    XCTAssertEqual(machine.raise(0x0400, remapping.message(index: 7)!), .blocked(reason: 0x26))
  }

  func testFunctionsBehindAConventionalBridgeAreCheckedByBus() {
    var (machine, _, remapping, m, _) = started()
    XCTAssertFalse(
      remapping.install(
        index: 1, source: .buses(first: 6, last: 5), target: target(0x60, 0), memory: &m))
    XCTAssertTrue(
      remapping.install(
        index: 1, source: .buses(first: 5, last: 6), target: target(0x60, 0, level: true), memory: &m))
    let message = remapping.message(index: 1)!
    for requester: UInt16 in [0x0500, 0x05ff, 0x0610] {
      XCTAssertEqual(
        machine.raise(requester, message), .delivered(vector: 0x60, destination: 0, level: true))
    }
    XCTAssertEqual(machine.raise(0x04ff, message), .blocked(reason: 0x26))
    XCTAssertEqual(machine.raise(0x0700, message), .blocked(reason: 0x26))
  }

  func testAMultipleMessageCapabilityReachesItsOwnBlockOnly() {
    var (machine, _, remapping, m, _) = started()
    for n: UInt32 in 0..<4 {
      XCTAssertTrue(
        remapping.install(
          index: 40 + n, source: nic, target: target(0x70 + UInt8(n), n), memory: &m))
    }
    let message = remapping.message(index: 40, count: 4)!
    for n: UInt32 in 0..<4 {
      XCTAssertEqual(
        machine.raise(0x0300, message, number: n),
        .delivered(vector: 0x70 + UInt8(n), destination: n, level: false))
    }
    XCTAssertEqual(machine.raise(0x0300, message, number: 4), .blocked(reason: 0x22))
    XCTAssertNil(remapping.message(index: 40, count: 3), "a block is a power of two")
    XCTAssertNil(remapping.message(index: 40, count: 0))
    XCTAssertNil(remapping.message(index: 254, count: 4), "a block ends inside the table")
    XCTAssertNil(remapping.message(index: 256))
    XCTAssertNil(remapping.message(index: 0, count: remapping.maxBlock * 2))
  }

  func testAHighIndexIsNamedByTheMessage() {
    var (machine, _, remapping, m, _) = started(indexBits: 16)
    XCTAssertEqual(remapping.entries, 65_536)
    for index: UInt32 in [0x7fff, 0x8000, 0xffff] {
      XCTAssertTrue(
        remapping.install(index: index, source: nic, target: target(0x80, index), memory: &m))
      XCTAssertEqual(
        machine.raise(0x0300, remapping.message(index: index)!),
        .delivered(vector: 0x80, destination: index, level: false))
    }
  }

  func testRetargetingMovesTheInterruptOnceTheUnitForgotTheOldPlace() {
    var (machine, unit, remapping, m, r) = started()
    XCTAssertTrue(remapping.install(index: 7, source: nic, target: target(0x51, 3), memory: &m))
    let message = remapping.message(index: 7)!
    XCTAssertEqual(machine.raise(0x0300, message), .delivered(vector: 0x51, destination: 3, level: false))
    machine.stuck = true
    XCTAssertFalse(
      remapping.retarget(
        index: 7, source: nic, target: target(0x52, 9), unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(
      machine.raise(0x0300, message), .delivered(vector: 0x51, destination: 3, level: false),
      "the model's unit still holds its cached entry")
    machine.stuck = false
    XCTAssertTrue(
      remapping.retarget(
        index: 7, source: nic, target: target(0x52, 9), unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.raise(0x0300, message), .delivered(vector: 0x52, destination: 9, level: false))
    XCTAssertEqual(remapping.slot(7, memory: &m), .live(target(0x52, 9)))
    XCTAssertEqual(machine.raise(0x0301, message), .blocked(reason: 0x26), "the source check moved")

    XCTAssertFalse(
      remapping.retarget(
        index: 7, source: .requester(0x0400), target: target(0x53, 1), unit: unit, memory: &m,
        registers: &r), "another device's entry")
    XCTAssertFalse(
      remapping.retarget(
        index: 8, source: nic, target: target(0x53, 1), unit: unit, memory: &m, registers: &r),
      "a vacant position")
    XCTAssertEqual(machine.raise(0x0300, message), .delivered(vector: 0x52, destination: 9, level: false))
  }

  func testARetiredEntryIsBlockedBeforeItsPositionIsReused() {
    var (machine, unit, remapping, m, r) = started()
    let other = VtdInterruptSource.requester(0x0400)
    XCTAssertTrue(remapping.install(index: 7, source: nic, target: target(0x51, 3), memory: &m))
    let message = remapping.message(index: 7)!
    XCTAssertEqual(machine.raise(0x0300, message), .delivered(vector: 0x51, destination: 3, level: false))
    XCTAssertFalse(
      remapping.retire(index: 7, source: other, unit: unit, memory: &m, registers: &r),
      "another device's entry")
    XCTAssertEqual(remapping.slot(7, memory: &m), .live(target(0x51, 3)))

    machine.stuck = true
    XCTAssertFalse(remapping.retire(index: 7, source: nic, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(remapping.slot(7, memory: &m), .detached)
    XCTAssertFalse(
      remapping.install(index: 7, source: other, target: target(0x51, 3), memory: &m),
      "reused while the unit may still hold the old entry")
    XCTAssertFalse(
      remapping.retarget(
        index: 7, source: nic, target: target(0x52, 3), unit: unit, memory: &m, registers: &r),
      "a detached entry came back")
    machine.stuck = false
    XCTAssertTrue(remapping.retire(index: 7, source: nic, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(remapping.slot(7, memory: &m), .vacant)
    XCTAssertEqual(machine.raise(0x0300, message), .blocked(reason: 0x22))
    XCTAssertTrue(
      remapping.retire(index: 7, source: nic, unit: unit, memory: &m, registers: &r),
      "retiring a vacant position")

    // The next owner of the position is not reachable by the old one.
    XCTAssertTrue(remapping.install(index: 7, source: other, target: target(0x61, 5), memory: &m))
    XCTAssertEqual(machine.raise(0x0300, message), .blocked(reason: 0x26))
    XCTAssertEqual(machine.raise(0x0400, message), .delivered(vector: 0x61, destination: 5, level: false))
    XCTAssertFalse(remapping.retire(index: 256, source: nic, unit: unit, memory: &m, registers: &r))
  }

  func testABlockedInterruptIsReportedWithItsIndex() {
    var (machine, unit, remapping, m, r) = started()
    XCTAssertTrue(remapping.install(index: 7, source: nic, target: target(0x51, 3), memory: &m))
    XCTAssertEqual(machine.raise(0x0301, remapping.message(index: 7)!), .blocked(reason: 0x26))
    guard case .fault(let fault, lost: false) = unit.nextFault(registers: &r) else {
      return XCTFail("no fault recorded")
    }
    XCTAssertEqual(fault.requester, 0x0301)
    XCTAssertEqual(fault.interruptIndex, 7)
    XCTAssertEqual(unit.nextFault(registers: &r), .empty)
    // A blocked DMA request is not an interrupt's.
    machine.r64[0x200] = 0x7000
    machine.r32[0x208] = 0x0300
    machine.r32[0x20c] = 1 << 31 | 5
    guard case .fault(let dma, lost: false) = unit.nextFault(registers: &r) else {
      return XCTFail("no fault recorded")
    }
    XCTAssertNil(dma.interruptIndex)
  }

  /// Installing, moving and retiring an entry cost one position, not the
  /// number of entries in use.
  func testEntryOperationsStayFlatAsTheTableFills() {
    var (_, unit, remapping, m, r) = started(indexBits: 16)
    func cycle(_ first: UInt32, _ count: UInt32) -> UInt64 {
      let start = Self.nanoseconds()
      for index in first..<first + count {
        XCTAssertTrue(remapping.install(index: index, source: nic, target: target(0x51, 3), memory: &m))
        XCTAssertTrue(
          remapping.retarget(
            index: index, source: nic, target: target(0x52, 4), unit: unit, memory: &m, registers: &r))
        XCTAssertTrue(remapping.retire(index: index, source: nic, unit: unit, memory: &m, registers: &r))
      }
      return Self.nanoseconds() - start
    }
    let empty = cycle(0, 2_000)
    for index: UInt32 in 2_000..<65_536 {
      XCTAssertTrue(remapping.install(index: index, source: nic, target: target(0x51, 3), memory: &m))
    }
    let full = cycle(0, 2_000)
    print("vt-d interrupt benchmark: 2000 install/retarget/retire \(empty) ns empty, \(full) ns with 63536 live")
    XCTAssertLessThanOrEqual(full, empty * 3 + 5_000_000, "cost grew with the entries in use")
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }
}
