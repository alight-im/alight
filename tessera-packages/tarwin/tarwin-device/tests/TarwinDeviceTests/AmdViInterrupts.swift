import Foundation
import TarwinDevice
import XCTest

/// An independent model of an AMD-Vi unit's interrupt side: registers, the
/// command buffer, the event log, the unit's cached device entries and
/// interrupt table entries, and the architectural handling of one interrupt
/// request (AMD I/O Virtualization Technology specification, section 2.2.5).
private final class Machine {
  var words: [UInt64: UInt64] = [:], owned: Set<UInt64> = [], next: UInt64 = 0x10_0000
  var features: UInt64 = 1 << 6 | 1 << 7 | 1 << 2
  var reg: [UInt32: UInt64] = [:]
  var control: UInt64 = 0, status: UInt64 = 0
  var stuck = false
  var cachedControl: [UInt16: UInt64] = [:]
  var cachedEntries: [UInt16: [UInt32: (UInt64, UInt64)]] = [:]
  var pairStores = 0

  func log(_ low: UInt64, _ high: UInt64) {
    guard control & 4 != 0, status & 1 == 0 else { return }
    let base = reg[0x10, default: 0] & 0x000f_ffff_ffff_f000
    let tail = reg[0x2018, default: 0]
    let after = (tail + 16) % 4096
    if after == reg[0x2010, default: 0] {
      status |= 1
      status &= ~8
      return
    }
    words[base + tail] = low
    words[base + tail + 8] = high
    reg[0x2018] = after
  }
  func process() {
    guard !stuck, control & (1 << 12) != 0, status & 16 != 0 else { return }
    let queue = reg[0x08, default: 0] & 0x000f_ffff_ffff_f000
    while reg[0x2000, default: 0] != reg[0x2008, default: 0] {
      let head = reg[0x2000, default: 0]
      let low = words[queue + head, default: 0], high = words[queue + head + 8, default: 0]
      switch low >> 60 {
      case 1: if low & 1 != 0 { words[low & 0x000f_ffff_ffff_fff8] = high }
      case 2: cachedControl[UInt16(truncatingIfNeeded: low)] = nil
      case 5: cachedEntries[UInt16(truncatingIfNeeded: low)] = nil
      case 8:
        cachedControl = [:]
        cachedEntries = [:]
      default:
        status &= ~16
        log(5 << 60, queue + head)
        return
      }
      reg[0x2000] = (head + 16) % 4096
    }
  }

  enum Outcome: Equatable {
    /// The unit did not check the request: the device chose the vector and
    /// the CPU itself.
    case unchecked
    case delivered(vector: UInt8, destination: UInt32)
    case blocked
  }
  /// One interrupt request of `device`: a write of `data` to the interrupt
  /// address range.
  func raise(_ device: UInt16, _ data: UInt32) -> Outcome {
    guard control & 1 != 0 else { return .unchecked }
    let base = reg[0x00, default: 0]
    let table = base & 0x000f_ffff_ffff_f000, bytes = ((base & 0x1ff) + 1) * 4096
    guard UInt64(device) * 32 < bytes else { return .blocked }
    let word = cachedControl[device] ?? words[table + UInt64(device) * 32 + 16, default: 0]
    cachedControl[device] = word
    func blocked(_ flags: UInt64 = 0) -> Outcome {
      log(2 << 60 | 1 << 51 | flags | UInt64(device), 0xfee0_0000)
      return .blocked
    }
    guard word & 1 != 0 else { return .unchecked }
    // The kind of interrupt is the message's, the answer the entry's.
    switch (data >> 8) & 7 {
    case 0, 1:
      switch (word >> 60) & 3 {
      case 0: return blocked()
      case 1: return .unchecked
      case 2: break
      default: return blocked(1 << 55)
      }
    case 4: return word & (1 << 58) != 0 ? .unchecked : blocked()
    case 5: return word & (1 << 56) != 0 ? .unchecked : blocked()
    case 7: return word & (1 << 57) != 0 ? .unchecked : blocked()
    default: return blocked()
    }
    let index = data & 0x7ff
    guard index < UInt32(1) << ((word >> 1) & 15) else { return blocked() }
    // Without 128-bit entries the table would be read in another format.
    guard control & (1 << 17) != 0 else { return blocked(1 << 55) }
    let root = word & 0x000f_ffff_ffff_ffc0
    let entry =
      cachedEntries[device]?[index]
      ?? (words[root + UInt64(index) * 16, default: 0], words[root + UInt64(index) * 16 + 8, default: 0])
    cachedEntries[device, default: [:]][index] = entry
    let (low, high) = entry
    guard low & 1 != 0 else { return blocked() }
    // Fixed delivery to a physical destination, not a guest's.
    guard low & 0xfc == 0, low >> 32 == 0, high & 0x00ff_ffff_ffff_ff00 == 0 else {
      return blocked(1 << 55)
    }
    let wide = control & (1 << 50) != 0
    return .delivered(
      vector: UInt8(truncatingIfNeeded: high),
      destination: UInt32((low >> 8) & 0xff_ffff) | (wide ? UInt32(high >> 56) << 24 : 0))
  }
  func raise(_ device: UInt16, _ message: AmdViInterruptMessage, number: UInt32 = 0) -> Outcome {
    XCTAssertEqual(message.address >> 20, 0xfee, "not an interrupt request")
    return raise(device, message.data | number)
  }
}
private struct Memory: AmdViInterruptMemory {
  let m: Machine
  func allocatePage() -> UInt64? { allocateContiguous(pages: 1) }
  func allocateContiguous(pages: UInt32) -> UInt64? {
    let base = m.next
    for page in 0..<UInt64(pages) { m.owned.insert(base + page * 4096) }
    m.next += UInt64(pages) * 4096
    return base
  }
  func word(_ p: UInt64) -> UInt64? { m.words[p, default: 0] }
  func publish(_ p: UInt64, _ v: UInt64) -> Bool {
    XCTAssertTrue(m.owned.contains(p & ~4095), "store outside structure memory")
    XCTAssertEqual(p & 7, 0)
    m.words[p] = v
    return true
  }
  func publishEntry(_ p: UInt64, _ low: UInt64, _ high: UInt64) -> Bool {
    XCTAssertTrue(m.owned.contains(p & ~4095), "store outside structure memory")
    XCTAssertEqual(p & 15, 0)
    m.words[p] = low
    m.words[p + 8] = high
    m.pairStores += 1
    return true
  }
}
private struct Registers: AmdViRegisters {
  let m: Machine
  func read64(_ o: UInt32) -> UInt64 {
    m.process()
    switch o {
    case 0x18: return m.control
    case 0x30: return m.features
    case 0x2020: return m.status
    default: return m.reg[o, default: 0]
    }
  }
  func write64(_ o: UInt32, _ v: UInt64) {
    switch o {
    case 0x18:
      m.control = v
      m.status = m.status & ~(8 | 16) | (v & 4 != 0 && m.status & 1 == 0 ? 8 : 0)
        | (v & (1 << 12) != 0 ? 16 : 0)
    case 0x2020: m.status &= ~(v & 7)
    default: m.reg[o] = v
    }
    m.process()
  }
  func expired() -> Bool { true }
}

final class AmdViInterruptTests: XCTestCase {
  private let nic: UInt16 = 0x0300, disk: UInt16 = 0x0400

  private func started(_ change: (Machine) -> Void = { _ in })
    -> (Machine, AmdViUnit, Memory, Registers)
  {
    let m = Machine()
    change(m)
    var memory = Memory(m: m), registers = Registers(m: m)
    let unit = AmdViUnit(
      registerBytes: 0x4000, deviceBits: 16, ats: false, registers: &registers, memory: &memory)!
    XCTAssertTrue(unit.start(allDevicesBlocked: true, registers: &registers, memory: &memory))
    return (m, unit, memory, registers)
  }
  /// A table for `device` over fresh memory that an earlier owner left full
  /// of entries.
  private func table(_ device: UInt16, bits: UInt8 = 8, _ unit: AmdViUnit, _ m: Machine)
    -> AmdViInterruptTable
  {
    let pages = max(1, (UInt32(16) << bits) / 4096)
    let base = Memory(m: m).allocateContiguous(pages: pages)!
    for index in 0..<(UInt64(1) << bits) {
      m.words[base + index * 16] = 1 | 9 << 8
      m.words[base + index * 16 + 8] = 0x99
    }
    return AmdViInterruptTable(device: device, table: base, indexBits: bits, unit: unit)!
  }
  private func attached(bits: UInt8 = 8)
    -> (Machine, AmdViUnit, AmdViInterruptTable, Memory, Registers)
  {
    var (machine, unit, m, r) = started()
    let table = table(nic, bits: bits, unit, machine)
    XCTAssertTrue(table.attach(unit: unit, memory: &m, registers: &r))
    return (machine, unit, table, m, r)
  }
  private func target(_ vector: UInt8, _ cpu: UInt32) -> AmdViInterruptTarget {
    AmdViInterruptTarget(vector: vector, destination: cpu)!
  }

  func testTargetsNeverNameAnExceptionVector() {
    XCTAssertNil(AmdViInterruptTarget(vector: 31, destination: 0))
    XCTAssertNotNil(AmdViInterruptTarget(vector: 32, destination: 0))
  }

  func testEveryInterruptIsBlockedFromTheColdStart() {
    let before = Machine()
    XCTAssertEqual(before.raise(nic, 0x41), .unchecked, "the model's unit is off")
    let (machine, _, _, _) = started()
    for device in [nic, disk, 0, 0xffff] {
      // Fixed, arbitrated, SMI, NMI, INIT and external interrupt requests.
      for kind: UInt32 in [0, 1, 2, 4, 5, 7] {
        XCTAssertEqual(machine.raise(device, kind << 8 | 0x41), .blocked)
      }
    }
  }

  func testAUnitThatCannotReachTheKernelsInterruptControllerGetsNoTable() {
    for missing: UInt64 in [1 << 7, 1 << 2] {
      let (machine, unit, _, _) = started { $0.features &= ~missing }
      XCTAssertFalse(unit.interruptRemapping)
      let memory = Memory(m: machine).allocatePage()!
      XCTAssertNil(AmdViInterruptTable(device: nic, table: memory, indexBits: 8, unit: unit))
      XCTAssertEqual(machine.raise(nic, 0x41), .blocked, "its devices stay blocked")
    }
  }

  func testATableIsRefusedOutsideWhatTheUnitCanIndex() {
    let (machine, unit, _, _) = started()
    let memory = Memory(m: machine).allocateContiguous(pages: 4)!
    XCTAssertNotNil(AmdViInterruptTable(device: nic, table: memory, indexBits: 9, unit: unit))
    XCTAssertNil(
      AmdViInterruptTable(device: nic, table: memory, indexBits: 10, unit: unit),
      "positions the unit would read as another kind of interrupt")
    XCTAssertNil(AmdViInterruptTable(device: nic, table: memory + 64, indexBits: 2, unit: unit))
    XCTAssertNil(AmdViInterruptTable(device: nic, table: 0, indexBits: 2, unit: unit))
    XCTAssertNil(AmdViInterruptTable(device: nic, table: 1 << 52, indexBits: 2, unit: unit))
  }

  func testAttachingGivesTheDeviceAnEmptyTable() {
    var (machine, unit, m, r) = started()
    let table = table(nic, unit, machine)
    XCTAssertEqual(machine.raise(nic, 5), .blocked)
    machine.stuck = true
    XCTAssertFalse(table.attach(unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.raise(nic, 5), .blocked, "the model's unit still holds the blocked entry")
    machine.stuck = false
    XCTAssertTrue(table.attach(unit: unit, memory: &m, registers: &r))
    for index: UInt32 in 0..<256 {
      XCTAssertEqual(table.slot(index, memory: &m), .vacant)
      XCTAssertEqual(machine.raise(nic, index), .blocked, "what the memory held before is gone")
    }
    XCTAssertEqual(table.slot(256, memory: &m), .damaged)
    // A second table does not replace an attached one.
    let other = self.table(nic, unit, machine)
    XCTAssertFalse(other.attach(unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(table.attach(unit: unit, memory: &m, registers: &r), "attaching again")
  }

  func testAnEntryServesOnlyTheDeviceWhoseTableHoldsIt() {
    var (machine, unit, table, m, r) = attached()
    XCTAssertTrue(
      table.install(index: 7, target: target(0x51, 3), unit: unit, memory: &m, registers: &r))
    let message = table.message(index: 7)!
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x51, destination: 3))
    XCTAssertEqual(table.slot(7, memory: &m), .live(target(0x51, 3)))
    XCTAssertEqual(machine.raise(disk, message), .blocked, "another device, the same message")
    XCTAssertEqual(machine.raise(nic, table.message(index: 8)!), .blocked)
    XCTAssertEqual(machine.raise(nic, 0x51), .blocked, "the vector itself names nothing")
    // Another kind of interrupt is not turned into the entry's.
    XCTAssertEqual(machine.raise(nic, 4 << 8 | 7), .blocked)

    // The disk's own table uses the same positions for its own targets.
    let second = self.table(disk, unit, machine)
    XCTAssertTrue(second.attach(unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(
      second.install(index: 7, target: target(0x62, 1), unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.raise(disk, message), .delivered(vector: 0x62, destination: 1))
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x51, destination: 3))
  }

  func testAProcessorBeyondTheOldIdentifiersIsReached() {
    var (machine, unit, table, m, r) = attached()
    let far = target(0x51, 0x8123_4567)
    XCTAssertTrue(table.install(index: 1, target: far, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(
      machine.raise(nic, table.message(index: 1)!),
      .delivered(vector: 0x51, destination: 0x8123_4567))
    XCTAssertEqual(table.slot(1, memory: &m), .live(far))
  }

  func testAnInstalledEntryIsInForceEvenWhereTheUnitRememberedNone() {
    var (machine, unit, table, m, r) = attached()
    let message = table.message(index: 7)!
    XCTAssertEqual(machine.raise(nic, message), .blocked)
    machine.stuck = true
    XCTAssertFalse(
      table.install(index: 7, target: target(0x51, 3), unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.raise(nic, message), .blocked, "the model's unit cached the absent entry")
    machine.stuck = false
    XCTAssertTrue(
      table.install(index: 7, target: target(0x51, 3), unit: unit, memory: &m, registers: &r),
      "the same installation repeated")
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x51, destination: 3))
  }

  func testAnOccupiedPositionIsNotGivenAgain() {
    var (machine, unit, table, m, r) = attached()
    XCTAssertTrue(
      table.install(index: 7, target: target(0x51, 3), unit: unit, memory: &m, registers: &r))
    XCTAssertFalse(
      table.install(index: 7, target: target(0x52, 3), unit: unit, memory: &m, registers: &r))
    XCTAssertFalse(
      table.install(index: 256, target: target(0x52, 3), unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(
      machine.raise(nic, table.message(index: 7)!), .delivered(vector: 0x51, destination: 3))
  }

  func testAMultipleMessageCapabilityReachesItsOwnBlockOnly() {
    var (machine, unit, table, m, r) = attached()
    XCTAssertNil(table.message(index: 6, count: 4), "the device replaces the low bits")
    XCTAssertNil(table.message(index: 8, count: 3))
    XCTAssertNil(table.message(index: 0, count: 64))
    XCTAssertNil(table.message(index: 256))
    XCTAssertNil(table.message(index: 8, count: 0))
    let message = table.message(index: 8, count: 4)!
    for n: UInt32 in 0..<4 {
      XCTAssertTrue(
        table.install(
          index: 8 + n, target: target(0x60 + UInt8(n), n), unit: unit, memory: &m, registers: &r))
    }
    for n: UInt32 in 0..<4 {
      XCTAssertEqual(
        machine.raise(nic, message, number: n),
        .delivered(vector: 0x60 + UInt8(n), destination: n))
    }
    // A device that claims more messages than it was given.
    XCTAssertEqual(machine.raise(nic, message, number: 4), .blocked)
    let small = self.table(disk, bits: 2, unit, machine)
    XCTAssertEqual(small.maxBlock, 4)
    XCTAssertNil(small.message(index: 0, count: 8))
  }

  func testRetargetingMovesTheInterruptInOneStore() {
    var (machine, unit, table, m, r) = attached()
    XCTAssertTrue(
      table.install(index: 7, target: target(0x51, 3), unit: unit, memory: &m, registers: &r))
    let message = table.message(index: 7)!
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x51, destination: 3))
    machine.stuck = true
    let stores = machine.pairStores
    XCTAssertFalse(
      table.retarget(index: 7, target: target(0x52, 9), unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.pairStores, stores + 1, "the vector and the CPU changed together")
    XCTAssertEqual(
      machine.raise(nic, message), .delivered(vector: 0x51, destination: 3),
      "the model's unit still holds its cached entry")
    machine.stuck = false
    XCTAssertTrue(
      table.retarget(index: 7, target: target(0x52, 9), unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x52, destination: 9))
    XCTAssertEqual(table.slot(7, memory: &m), .live(target(0x52, 9)))
    XCTAssertFalse(
      table.retarget(index: 8, target: target(0x53, 1), unit: unit, memory: &m, registers: &r),
      "a vacant position")
    XCTAssertEqual(machine.raise(nic, table.message(index: 8)!), .blocked)
  }

  func testARetiredEntryIsBlockedBeforeItsPositionIsReused() {
    var (machine, unit, table, m, r) = attached()
    XCTAssertTrue(
      table.install(index: 7, target: target(0x51, 3), unit: unit, memory: &m, registers: &r))
    let message = table.message(index: 7)!
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x51, destination: 3))

    machine.stuck = true
    XCTAssertFalse(table.retire(index: 7, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(table.slot(7, memory: &m), .detached)
    XCTAssertFalse(
      table.install(index: 7, target: target(0x61, 5), unit: unit, memory: &m, registers: &r),
      "reused while the unit may still hold the old entry")
    XCTAssertFalse(
      table.retarget(index: 7, target: target(0x52, 3), unit: unit, memory: &m, registers: &r),
      "a detached entry came back")
    machine.stuck = false
    XCTAssertTrue(table.retire(index: 7, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(table.slot(7, memory: &m), .vacant)
    XCTAssertEqual(machine.raise(nic, message), .blocked)
    XCTAssertTrue(table.retire(index: 7, unit: unit, memory: &m, registers: &r), "a vacant position")
    XCTAssertFalse(table.retire(index: 256, unit: unit, memory: &m, registers: &r))

    XCTAssertTrue(
      table.install(index: 7, target: target(0x61, 5), unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x61, destination: 5))
  }

  func testDetachingBlocksTheDeviceBeforeTheTableIsReused() {
    var (machine, unit, table, m, r) = attached()
    XCTAssertTrue(
      table.install(index: 7, target: target(0x51, 3), unit: unit, memory: &m, registers: &r))
    let message = table.message(index: 7)!
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x51, destination: 3))
    XCTAssertFalse(
      table.detach(interruptsDisabled: false, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x51, destination: 3))

    machine.stuck = true
    XCTAssertFalse(table.detach(interruptsDisabled: true, unit: unit, memory: &m, registers: &r))
    let next = self.table(nic, unit, machine)
    machine.stuck = false
    XCTAssertTrue(table.detach(interruptsDisabled: true, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.raise(nic, message), .blocked)
    XCTAssertTrue(
      table.detach(interruptsDisabled: true, unit: unit, memory: &m, registers: &r),
      "detaching again")

    // The next table starts empty and is the only one the device reaches.
    XCTAssertTrue(next.attach(unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.raise(nic, message), .blocked)
    XCTAssertTrue(
      next.install(index: 7, target: target(0x71, 2), unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x71, destination: 2))
    XCTAssertFalse(
      table.detach(interruptsDisabled: true, unit: unit, memory: &m, registers: &r),
      "a table that is not the device's")
    XCTAssertEqual(machine.raise(nic, message), .delivered(vector: 0x71, destination: 2))
  }

  func testABlockedInterruptIsReportedAsOne() {
    var (machine, unit, table, m, r) = attached()
    XCTAssertEqual(machine.raise(nic, table.message(index: 7)!), .blocked)
    guard case .fault(let fault, lost: false) = unit.nextFault(registers: &r, memory: &m) else {
      return XCTFail("no fault recorded")
    }
    XCTAssertEqual(fault.device, nic)
    XCTAssertTrue(fault.interrupt)
    XCTAssertNotEqual(fault.kind, .integrity)
    XCTAssertEqual(unit.nextFault(registers: &r, memory: &m), .empty)
    // A blocked DMA request is not an interrupt's.
    machine.log(2 << 60 | 1 << 53 | UInt64(nic), 0x7000)
    guard case .fault(let dma, lost: false) = unit.nextFault(registers: &r, memory: &m) else {
      return XCTFail("no fault recorded")
    }
    XCTAssertFalse(dma.interrupt)
  }

  /// Installing, moving and retiring an entry cost one position, not the
  /// number of entries in use.
  func testEntryOperationsStayFlatAsTheTableFills() {
    var (_, unit, table, m, r) = attached(bits: 9)
    func cycle(_ rounds: Int) -> UInt64 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        for index: UInt32 in 0..<16 {
          XCTAssertTrue(
            table.install(index: index, target: target(0x51, 3), unit: unit, memory: &m, registers: &r))
          XCTAssertTrue(
            table.retarget(index: index, target: target(0x52, 4), unit: unit, memory: &m, registers: &r))
          XCTAssertTrue(table.retire(index: index, unit: unit, memory: &m, registers: &r))
        }
      }
      return Self.nanoseconds() - start
    }
    let empty = cycle(125)
    for index: UInt32 in 16..<512 {
      XCTAssertTrue(
        table.install(index: index, target: target(0x51, 3), unit: unit, memory: &m, registers: &r))
    }
    let full = cycle(125)
    print("amd-vi interrupt benchmark: 2000 install/retarget/retire \(empty) ns empty, \(full) ns with 496 live")
    XCTAssertLessThanOrEqual(full, empty * 3 + 5_000_000, "cost grew with the entries in use")
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }
}
