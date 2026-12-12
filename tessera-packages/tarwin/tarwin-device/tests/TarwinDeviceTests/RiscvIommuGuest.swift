import TarwinDevice
import XCTest

// Noncopyable evidence cannot be boxed into the autoclosure assertions;
// these consume the optional exactly once.
private func present<T: ~Copyable>(_ value: consuming T?) -> Bool {
  switch value {
  case .some: return true
  case .none: return false
  }
}
private func vacant<T: ~Copyable>(_ value: consuming T?) -> Bool {
  switch value {
  case .some: return false
  case .none: return true
  }
}

/// An independent model of the unit as a guest-assigned device sees it:
/// registers, command processing and the architectural device directory →
/// device context → G-stage table walk of second-stage translation. The
/// model walks what the kernel wrote rather than trusting the kernel's
/// own reading of it.
private final class GuestMachine {
  var words: [UInt64: UInt64] = [:], owned: Set<UInt64> = [], next: UInt64 = 0x10_0000
  // Version 1, Sv39/48 first stage, Sv39x4/48x4/57x4 second stage, ATS,
  // T2GPA completions, 46-bit physical addresses, every process-directory
  // depth; extended (MSI-capable) device contexts.
  var cap: UInt64 =
    0x10 | 1 << 9 | 1 << 10 | 0xf << 16 | 1 << 22 | 1 << 25 | 1 << 26 | 46 << 32 | 7 << 38
  var features: UInt32 = 0
  var r32: [UInt32: UInt32] = [:], r64: [UInt32: UInt64] = [:]
  var head: UInt32 = 0, commandControl: UInt32 = 0, faultControl: UInt32 = 0
  var pageControl: UInt32 = 0
  var stuck = false, acknowledges = true
  var order: [String] = []
  /// The exact GVMA operands the unit consumed, as (gscid, page or nil).
  var guestInvalidations: [(UInt32, UInt64?)] = []
  /// The exact ATS invalidation requests consumed, as (requester, payload).
  var deviceInvalidations: [(UInt32, UInt64)] = []
  func process() {
    guard !stuck, commandControl & 1 != 0, commandControl & 0x700 == 0 else { return }
    let queue = ((r64[0x18, default: 0] >> 10) & 0xfff_ffff_ffff) << 12
    let tail = r32[0x24, default: 0]
    while head != tail {
      let low = words[queue + UInt64(head) * 16, default: 0]
      let op = low & 0x7f
      guard [1, 2, 3, 4].contains(op) else {
        commandControl |= 1 << 10
        return
      }
      if op == 1, (low >> 7) & 7 == 1 {
        // IOTINVAL.GVMA: machine in bits 44...59, address operand when AV.
        let machine = UInt32((low >> 44) & 0xffff)
        let payload = words[queue + UInt64(head) * 16 + 8, default: 0]
        guestInvalidations.append(
          (machine, low & (1 << 10) != 0 ? ((payload >> 10) << 12) : nil))
      }
      if op == 4, (low >> 7) & 7 == 0 {
        // ATS.INVAL: requester in RID/DSEG and the exact payload body.
        deviceInvalidations.append(
          (UInt32((low >> 40) & 0xffff), words[queue + UInt64(head) * 16 + 8, default: 0]))
      }
      order.append("c\(op)")
      head = (head + 1) % 256
    }
  }
  /// What `device` reaches at guest-physical `address`, if anything. The
  /// first stage is Bare in every binding these tests make, so the input
  /// address is the guest-physical address directly.
  func reach(_ device: UInt32, _ address: UInt64, write: Bool) -> UInt64? {
    let pointer = r64[0x10, default: 0]
    let mode = pointer & 15
    guard mode >= 2 else { return nil }
    // These units always select the extended (64-byte) context format.
    let levels = UInt32(mode) - 1
    guard UInt64(device) >> UInt64(6 + 9 * (levels - 1)) == 0 else { return nil }
    var table = ((pointer >> 10) & 0xfff_ffff_ffff) << 12
    var level = levels
    while level > 1 {
      let entry = words[table + UInt64((device >> (6 + 9 * (level - 2))) & 511) * 8, default: 0]
      guard entry & 1 == 1 else { return nil }
      table = ((entry >> 10) & 0xfff_ffff_ffff) << 12
      level -= 1
    }
    let dc = table + UInt64(device & 63) * 64
    let tc = words[dc, default: 0], hgatp = words[dc + 8, default: 0]
    let stage = words[dc + 24, default: 0]
    guard tc & 1 == 1, stage == 0 else { return nil }
    // MSI recognition precedes translation: the architectural flat-table
    // path replaces the G-stage walk for accesses it recognizes.
    let iptp = words[dc + 32, default: 0]
    if iptp >> 60 == 1 {
      let mask = words[dc + 40, default: 0], pattern = words[dc + 48, default: 0]
      if (address >> 12) & ~mask == pattern & ~mask {
        // The index is the address bits under the mask, packed in order.
        var file: UInt64 = 0, shiftOut: UInt64 = 0, positions = mask
        while positions != 0 {
          let lowest = positions & (0 &- positions)
          if (address >> 12) & lowest != 0 { file |= 1 << shiftOut }
          shiftOut += 1
          positions &= positions - 1
        }
        let table = (iptp & 0xfff_ffff_ffff) << 12
        let entry = words[table + file * 16, default: 0]
        guard entry & 1 == 1, entry & 6 == 6 else { return nil }
        return (((entry >> 10) & 0xfff_ffff_ffff) << 12) | (address & 4095)
      }
    }
    let levelsOfTable: UInt64, inputBits: UInt64
    switch hgatp >> 60 {
    case 8: levelsOfTable = 3; inputBits = 41
    case 9: levelsOfTable = 4; inputBits = 50
    case 10: levelsOfTable = 5; inputBits = 59
    default: return nil
    }
    // The root is 16 KiB aligned, the architectural constraint.
    let root = (hgatp & 0xfff_ffff_ffff) << 12
    guard root & 16383 == 0, address >> inputBits == 0 else { return nil }
    var page = root
    var shift = UInt32(12 + 9 * (levelsOfTable - 1))
    var width: UInt64 = 2047
    while true {
      let entry = words[page + ((address >> shift) & width) * 8, default: 0]
      guard entry & 1 == 1 else { return nil }
      page = ((entry >> 10) & 0xfff_ffff_ffff) << 12
      if entry & 0xe != 0 {
        guard shift == 12, entry & 2 != 0, entry & (1 << 4) != 0, entry & (1 << 6) != 0,
          !write || (entry & 4 != 0 && entry & (1 << 7) != 0)
        else { return nil }
        return page
      }
      guard shift > 12 else { return nil }
      shift -= 9
      width = 511
    }
  }
}
private struct GuestMemory: RiscvIommuMemory {
  let m: GuestMachine
  func allocatePage() -> UInt64? {
    defer { m.next += 4096 }
    m.owned.insert(m.next)
    return m.next
  }
  func word(_ p: UInt64) -> UInt64? { m.words[p, default: 0] }
  func publish(_ p: UInt64, _ v: UInt64) -> Bool {
    XCTAssertTrue(m.owned.contains(p & ~4095), "store outside structure memory")
    XCTAssertEqual(p & 7, 0)
    m.words[p] = v
    return true
  }
}
private struct GuestRegisters: RiscvIommuRegisters {
  let m: GuestMachine
  func read32(_ o: UInt32) -> UInt32 {
    m.process()
    switch o {
    case 0x08: return m.features
    case 0x20: return m.head
    case 0x48: return m.commandControl | (m.acknowledges && m.commandControl & 1 != 0 ? 1 << 16 : 0)
    case 0x4c: return m.faultControl | (m.acknowledges && m.faultControl & 1 != 0 ? 1 << 16 : 0)
    case 0x50: return m.pageControl | (m.acknowledges && m.pageControl & 1 != 0 ? 1 << 16 : 0)
    default: return m.r32[o, default: 0]
    }
  }
  func read64(_ o: UInt32) -> UInt64 {
    m.process()
    return o == 0 ? m.cap : m.r64[o, default: 0]
  }
  func write32(_ o: UInt32, _ v: UInt32) {
    m.order.append("w\(String(o, radix: 16))")
    switch o {
    case 0x48: m.commandControl = (m.commandControl & 0x700 & ~v) | (v & 1)
    case 0x4c: m.faultControl = (m.faultControl & 0x300 & ~v) | (v & 1)
    case 0x50:
      let old = m.pageControl
      var errors = old & 0x300 & ~v
      let enable = v & 3
      if old & 1 == 0, enable & 1 != 0 {
        m.r32[0x44] = 0
        errors = 0
      }
      m.pageControl = enable | errors
    default: m.r32[o] = v
    }
    m.process()
  }
  func write64(_ o: UInt32, _ v: UInt64) {
    m.order.append("w\(String(o, radix: 16))")
    if o == 0x10 { m.order.append("translating") }
    m.r64[o] = v
  }
  func expired() -> Bool { true }
}

final class RiscvIommuGuestTests: XCTestCase {
  private func started(deviceBits: UInt8 = 16, _ change: (GuestMachine) -> Void = { _ in }) -> (
    GuestMachine, RiscvIommuUnit, GuestMemory, GuestRegisters
  ) {
    let machine = GuestMachine()
    change(machine)
    var m = GuestMemory(m: machine)
    var r = GuestRegisters(m: machine)
    let unit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: deviceBits, registers: &r, memory: &m)!
    XCTAssertTrue(unit.start(allDevicesBlocked: true, registers: &r, memory: &m))
    return (machine, unit, m, r)
  }
  /// Pin four contiguous aligned zeroed pages as one root table.
  private func rootTable(_ memory: borrowing GuestMemory) -> UInt64 {
    let base = (memory.m.next + 16383) & ~UInt64(16383)
    for page: UInt64 in 0..<4 {
      memory.m.owned.insert(base + page * 4096)
    }
    memory.m.next = base + 16384
    return base
  }

  func testDomainConstructionIsExact() {
    var (_, unit, m, _) = started()
    let root = rootTable(m)
    XCTAssertTrue(present(RiscvIommuGuestDomain(machine: 1, mode: .sv39x4, root: root, unit: unit)))
    XCTAssertTrue(present(RiscvIommuGuestDomain(machine: 0xffff, mode: .sv57x4, root: root, unit: unit)))
    XCTAssertTrue(vacant(RiscvIommuGuestDomain(machine: 0, mode: .sv39x4, root: root, unit: unit)))
    XCTAssertTrue(vacant(RiscvIommuGuestDomain(machine: 1 << 16, mode: .sv39x4, root: root, unit: unit)))
    XCTAssertTrue(
      vacant(RiscvIommuGuestDomain(machine: 1, mode: .sv39x4, root: root + 4096, unit: unit)),
      "the 16 KiB root alignment is architectural")
    XCTAssertTrue(vacant(RiscvIommuGuestDomain(machine: 1, mode: .sv39x4, root: 0, unit: unit)))
    XCTAssertTrue(
      vacant(RiscvIommuGuestDomain(machine: 1, mode: .sv39x4, root: 1 << 46, unit: unit)),
      "the root must be walker-visible memory")
    var unsupported = GuestMachine()
    unsupported.cap &= ~(1 << 18)  // no Sv48x4
    var um = GuestMemory(m: unsupported)
    var ur = GuestRegisters(m: unsupported)
    let weakUnit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: 16, registers: &ur, memory: &um)!
    let weakRoot = rootTable(um)
    XCTAssertTrue(
      vacant(RiscvIommuGuestDomain(machine: 1, mode: .sv48x4, root: weakRoot, unit: weakUnit)),
      "the unit must implement the scheme")
    XCTAssertTrue(present(RiscvIommuGuestDomain(machine: 1, mode: .sv39x4, root: weakRoot, unit: weakUnit)))
  }

  func testAssignedDeviceReachesOnlyWhatTheMachineOwns() {
    for mode: RiscvIommuGuestMode in [.sv39x4, .sv48x4, .sv57x4] {
      var (machine, unit, m, r) = started()
      let first = RiscvIommuGuestDomain(machine: 1, mode: mode, root: rootTable(m), unit: unit)!
      let second = RiscvIommuGuestDomain(machine: 2, mode: mode, root: rootTable(m), unit: unit)!
      var binding = first.bind(device: 5, ats: true, unit: unit, memory: &m)!
      var other = second.bind(device: 6, ats: false, unit: unit, memory: &m)!
      XCTAssertTrue(binding.activate(unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(other.activate(unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(
        first.mapPage(gpa: 0x4000, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertTrue(
        first.mapPage(gpa: 0x5000, frame: 0x9000_1000, access: .deviceRead, memoryReadable: false, memory: &m))
      XCTAssertTrue(
        second.mapPage(gpa: 0x4000, frame: 0xa000_0000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertEqual(machine.reach(5, 0x4000, write: true), 0x9000_0000)
      XCTAssertEqual(machine.reach(5, 0x5000, write: false), 0x9000_1000)
      XCTAssertNil(machine.reach(5, 0x5000, write: true), "a read-only frame takes no writes")
      XCTAssertEqual(machine.reach(6, 0x4000, write: false), 0xa000_0000)
      XCTAssertNil(machine.reach(6, 0x5000, write: false), "the other machine's memory is not shared")
      for address: UInt64 in [0, 0x6000, 0x9000_0000, UInt64(1) << mode.inputBits | 0x4000, 1 << 62] {
        XCTAssertNil(machine.reach(5, address, write: false))
      }
      XCTAssertNil(machine.reach(4, 0x4000, write: false), "an unassigned device reaches nothing")
      XCTAssertNil(machine.reach(7, 0x4000, write: false), "a never-bound device reaches nothing")
      // Deep addresses exercise every level of the wider schemes.
      if mode != .sv39x4 {
        let deep: UInt64 = 1 << 40
        XCTAssertTrue(
          first.mapPage(gpa: deep, frame: 0x9000_8000, access: .both, memoryReadable: true, memory: &m))
        XCTAssertEqual(machine.reach(5, deep, write: true), 0x9000_8000)
        XCTAssertNil(machine.reach(6, deep, write: true))
      }
      // Nothing is widened, replaced or mapped at an unusable address.
      XCTAssertFalse(
        first.mapPage(gpa: 0x5000, frame: 0x9000_1000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertFalse(
        first.mapPage(gpa: 0, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertFalse(
        first.mapPage(
          gpa: UInt64(1) << mode.inputBits, frame: 0x9000_0000, access: .both,
          memoryReadable: true, memory: &m))
      XCTAssertFalse(
        first.mapPage(gpa: 0x8000, frame: 1 << 46, access: .both, memoryReadable: true, memory: &m))
      // Write-only cannot be expressed; device-write needs read authority.
      XCTAssertFalse(
        first.mapPage(gpa: 0x7000, frame: 0x9000_2000, access: .deviceWrite, memoryReadable: false, memory: &m))
      XCTAssertNil(machine.reach(5, 0x7000, write: true))
      XCTAssertTrue(
        first.mapPage(gpa: 0x7000, frame: 0x9000_2000, access: .deviceWrite, memoryReadable: true, memory: &m))
      XCTAssertEqual(machine.reach(5, 0x7000, write: true), 0x9000_2000)
      // Retirement: the device loses everything, in the architectural order.
      XCTAssertTrue(first.detach(gpa: 0x4000, frame: 0x9000_0000, memory: &m))
      let invalidationStart = machine.order.count
      XCTAssertTrue(
        first.drainDetached(gpa: 0x4000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
      XCTAssertFalse(
        first.mapPage(gpa: 0x4000, frame: 0x9000_3000, access: .both, memoryReadable: true, memory: &m),
        "the unit drain alone leaves the slot quarantined for device-cache invalidation")
      XCTAssertTrue(binding.invalidateDeviceCachePage(gpa: 0x4000, unit: unit, memory: &m, registers: &r))
      XCTAssertEqual(
        machine.order[invalidationStart...].filter { $0.hasPrefix("c") }, ["c1", "c2", "c4", "c2"],
        "the unit invalidation completes before the device cache invalidation")
      XCTAssertTrue(
        machine.deviceInvalidations.contains { $0.0 == 5 && $0.1 == 0x4000 },
        "the exact device and guest-physical page were invalidated")
      XCTAssertFalse(
        first.releaseDetached(gpa: 0x4000, frame: 0x9000_3000, memory: &m),
        "release is exact to the quarantined frame")
      XCTAssertTrue(first.releaseDetached(gpa: 0x4000, frame: 0x9000_0000, memory: &m))
      XCTAssertFalse(
        first.releaseDetached(gpa: 0x4000, frame: 0x9000_0000, memory: &m),
        "release is exactly once")
      XCTAssertTrue(
        first.mapPage(gpa: 0x4000, frame: 0x9000_3000, access: .both, memoryReadable: true, memory: &m),
        "release completes the quarantine exactly once")
      XCTAssertEqual(machine.reach(5, 0x4000, write: false), 0x9000_3000)
      XCTAssertTrue(
        machine.guestInvalidations.contains { $0.0 == 1 && $0.1 == 0x4000 },
        "the exact machine and page were invalidated")
      XCTAssertFalse(machine.guestInvalidations.contains { $0.0 == 2 })
      XCTAssertTrue(binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
      XCTAssertNil(machine.reach(5, 0x5000, write: false))
      XCTAssertTrue(
        machine.guestInvalidations.contains { $0.0 == 1 && $0.1 == nil },
        "retirement invalidates every cached translation of the machine")
      XCTAssertTrue(other.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    }
  }

  func testBindRefusesSharedOrMisshapenEvidence() {
    var (_, unit, m, _) = started()
    let domain = RiscvIommuGuestDomain(machine: 3, mode: .sv39x4, root: rootTable(m), unit: unit)!
    XCTAssertTrue(present(domain.bind(device: 5, ats: false, unit: unit, memory: &m)))
    let second = RiscvIommuGuestDomain(machine: 4, mode: .sv39x4, root: rootTable(m), unit: unit)!
    XCTAssertTrue(
      vacant(second.bind(device: 5, ats: false, unit: unit, memory: &m)),
      "one device is in exactly one machine")
    XCTAssertTrue(vacant(domain.bind(device: 1 << 16, ats: false, unit: unit, memory: &m)))
    // ATS is offered only in the containment form.
    var withoutT2gpa = GuestMachine()
    withoutT2gpa.cap &= ~(1 << 26)
    var tm = GuestMemory(m: withoutT2gpa)
    var tr = GuestRegisters(m: withoutT2gpa)
    let weakUnit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: 16, registers: &tr, memory: &tm)!
    let weak = RiscvIommuGuestDomain(machine: 1, mode: .sv39x4, root: rootTable(tm), unit: weakUnit)!
    XCTAssertTrue(
      vacant(weak.bind(device: 3, ats: true, unit: weakUnit, memory: &tm)),
      "a unit that cannot return guest-physical completions gets no ATS binding")
    XCTAssertTrue(present(weak.bind(device: 3, ats: false, unit: weakUnit, memory: &tm)))
  }

  func testGuestBindingProgramsContainmentAtsExactly() {
    var (machine, unit, m, _) = started(deviceBits: 6)
    let domain = RiscvIommuGuestDomain(machine: 9, mode: .sv48x4, root: rootTable(m), unit: unit)!
    let binding = domain.bind(device: 5, ats: true, unit: unit, memory: &m)!
    // The device context carries EN_ATS with T2GPA, never EN_ATS alone.
    let pointer = machine.r64[0x10, default: 0]
    let directory = ((pointer >> 10) & 0xfff_ffff_ffff) << 12
    let tc = machine.words[directory + UInt64(5) * 64, default: 0]
    XCTAssertEqual(tc & 0xf, 1 | 2 | 1 << 3, "valid, EN_ATS and T2GPA together")
    let hgatp = machine.words[directory + UInt64(5) * 64 + 8, default: 0]
    XCTAssertEqual(hgatp >> 60, 9, "Sv48x4")
    XCTAssertEqual((hgatp >> 44) & 0xffff, 9, "the machine's GSCID")
    XCTAssertEqual((hgatp & 0xfff_ffff_ffff) & 3, 0, "16 KiB root alignment in the PPN")
    XCTAssertEqual(machine.words[directory + UInt64(5) * 64 + 24, default: 0], 0, "first stage is Bare")
    XCTAssertEqual(machine.words[directory + UInt64(5) * 64 + 16, default: 0], 0, "no PSCID applies")
    XCTAssertEqual(machine.words[directory + UInt64(5) * 64 + 32, default: 0], 0, "MSI recognition off")
    _ = consume binding
  }

  func testRetireIsResumableAcrossFailedInvalidation() {
    var (machine, unit, m, r) = started()
    let domain = RiscvIommuGuestDomain(machine: 1, mode: .sv39x4, root: rootTable(m), unit: unit)!
    var binding = domain.bind(device: 5, ats: true, unit: unit, memory: &m)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &m, registers: &r))
    machine.stuck = true
    XCTAssertFalse(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r),
      "a stuck unit cannot prove retirement")
    machine.stuck = false
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r),
      "the same idempotent batch resumes")
    XCTAssertNil(machine.reach(5, 0x4000, write: false))
    // Retirement without the device stopped is never attempted.
    var second = domain.bind(device: 6, ats: false, unit: unit, memory: &m)!
    XCTAssertFalse(second.retire(deviceStoppedAndDrained: false, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(second.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
  }

  func testGuestFaultIsDeviceBehaviourWithTheGuestAddress() {
    var (machine, unit, m, r) = started()
    var memory = m
    var registers = r
    // Produce one fault record as the unit would for a write to a GPA the
    // machine does not own: cause 23, device 5, the address in iotval2.
    let faults = ((machine.r64[0x28, default: 0] >> 10) & 0xfff_ffff_ffff) << 12
    machine.words[faults] = 23 | UInt64(5) << 40 | 3 << 34
    machine.words[faults + 16] = 0
    machine.words[faults + 24] = 0x8000_0000 | 2
    machine.r32[0x34] = 1
    guard case .fault(let fault, lost: false) = unit.nextFault(registers: &registers, memory: &memory)
    else {
      XCTFail("the record was not consumed")
      return
    }
    XCTAssertEqual(fault.kind, .outsideDomain)
    XCTAssertEqual(fault.device, 5)
    XCTAssertEqual(fault.cause, 23)
    XCTAssertTrue(fault.write)
    XCTAssertEqual(
      fault.address, 0x8000_0000,
      "the reported address is the guest-physical address without the flag bits")
  }

  /// Pin one zeroed page as the machine's flat MSI table.
  private func msiTable(_ memory: borrowing GuestMemory) -> UInt64 {
    let page = memory.m.next
    memory.m.owned.insert(page)
    memory.m.next += 4096
    return page
  }

  func testMsiConfigurationIsExact() {
    var (_, unit, m, _) = started()
    let root = rootTable(m)
    let table = msiTable(m)
    // popcount(mask) = 2 within the 41-bit width of the widest scheme
    // this unit lacks; the widest implemented x4 scheme is Sv57x4.
    XCTAssertNotNil(RiscvIommuGuestMsi(mask: 3, pattern: 0x40, table: table, unit: unit))
    XCTAssertNotNil(
      RiscvIommuGuestMsi(mask: 0xff, pattern: 0x100, table: table, unit: unit),
      "eight variable bits fill exactly the one pinned table page")
    XCTAssertNil(
      RiscvIommuGuestMsi(mask: 0x1ff, pattern: 0, table: table, unit: unit),
      "nine variable bits cannot fit one page of sixteen-byte entries")
    XCTAssertNil(RiscvIommuGuestMsi(mask: 3, pattern: 1 << 47, table: table, unit: unit),
      "pattern bits at or above the guest width are reserved-zero evidence")
    XCTAssertNil(RiscvIommuGuestMsi(mask: 1 << 47, pattern: 0, table: table, unit: unit))
    XCTAssertNil(RiscvIommuGuestMsi(mask: 3, pattern: 0x40, table: table + 8, unit: unit),
      "the table is one aligned page")
    XCTAssertNil(RiscvIommuGuestMsi(mask: 3, pattern: 0x40, table: 0, unit: unit))
    XCTAssertNil(RiscvIommuGuestMsi(mask: 3, pattern: 0x40, table: 1 << 46, unit: unit))
    // A unit without the extended device context cannot carry MSI tables.
    var narrow = GuestMachine()
    narrow.cap &= ~(1 << 22)
    var nm = GuestMemory(m: narrow)
    var nr = GuestRegisters(m: narrow)
    let narrowUnit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: 16, registers: &nr, memory: &nm)!
    let narrowRoot = rootTable(nm)
    let narrowTable = msiTable(nm)
    let narrowMsi = RiscvIommuGuestMsi(mask: 3, pattern: 0x40, table: narrowTable, unit: narrowUnit)
    XCTAssertNotNil(narrowMsi)
    XCTAssertTrue(
      vacant(
        RiscvIommuGuestDomain(machine: 1, mode: .sv39x4, root: narrowRoot, unit: narrowUnit, msi: narrowMsi)),
      "MSI recognition exists only in the extended device context")
    XCTAssertTrue(present(RiscvIommuGuestDomain(machine: 1, mode: .sv39x4, root: root, unit: unit, msi: nil)))
    // MGPAW follows Sv32x4 when no wider guest scheme exists, even though
    // this composition never binds a 32-bit guest mode.
    var small = GuestMachine()
    small.cap &= ~(7 << 17)
    var sm = GuestMemory(m: small)
    var sr = GuestRegisters(m: small)
    let smallUnit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: 16, registers: &sr, memory: &sm)!
    let smallTable = msiTable(sm)
    XCTAssertNotNil(RiscvIommuGuestMsi(mask: 1 << 21, pattern: 0, table: smallTable, unit: smallUnit))
    XCTAssertNil(
      RiscvIommuGuestMsi(mask: 1 << 22, pattern: 0, table: smallTable, unit: smallUnit),
      "bits above MGPAW are reserved-zero evidence")
  }

  func testInterruptFileWritesReachOnlyTheirBackingPage() {
    var (machine, unit, m, r) = started()
    let root = rootTable(m)
    let table = msiTable(m)
    let msi = RiscvIommuGuestMsi(mask: 3, pattern: 0x40, table: table, unit: unit)!
    let domain = RiscvIommuGuestDomain(machine: 7, mode: .sv39x4, root: root, unit: unit, msi: msi)!
    // Recognition: fixed bits 4...5 set, bits 0...1 variable. File 1 is
    // the page whose low variable bits carry 1.
    let backing = m.allocatePage()!
    XCTAssertTrue(domain.installMsiFile(1, hostPage: backing, memory: &m))
    XCTAssertFalse(domain.installMsiFile(1, hostPage: backing, memory: &m),
      "an occupied entry is never silently replaced")
    XCTAssertFalse(domain.installMsiFile(4, hostPage: backing, memory: &m),
      "the mask admits exactly four files")
    XCTAssertFalse(domain.installMsiFile(0, hostPage: 1 << 46, memory: &m),
      "the backing page must be walker-visible memory")
    var binding = domain.bind(device: 3, ats: true, unit: unit, memory: &m)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &m, registers: &r))
    machine.process()
    // The device context carries the exact MSI half: flat mode, table
    // root, mask, pattern.
    let pointer = machine.r64[0x10]!
    let leafTable = ((pointer >> 10) & 0xfff_ffff_ffff) << 12
    var dc = leafTable
    // Walk the directory exactly: 16-bit devices, three levels of
    // extended contexts.
    for level in stride(from: 3, through: 2, by: -1) {
      let index = UInt64((3 >> (6 + 9 * (level - 2))) & 511)
      dc = ((machine.words[dc + index * 8]! >> 10) & 0xfff_ffff_ffff) << 12
    }
    dc += UInt64(3 & 63) * 64
    XCTAssertEqual(machine.words[dc + 32], 1 << 60 | table >> 12)
    XCTAssertEqual(machine.words[dc + 40], 3)
    XCTAssertEqual(machine.words[dc + 48], 0x40)
    // A write or ordinary read to file 1's page reaches the backing page;
    // files 0, 2 and 3 are absent and reach nothing. The architectural
    // basic-translate permissions include both read and write.
    let file1 = msi.address(of: 1)
    XCTAssertEqual(file1, (0x40 | 1) << 12)
    XCTAssertEqual(machine.reach(3, file1, write: true), backing)
    XCTAssertEqual(machine.reach(3, file1 + 0x2c, write: true), backing + 0x2c,
      "the architectural basic-translate form preserves the write's page offset")
    XCTAssertEqual(machine.reach(3, file1, write: false), backing,
      "the architectural MSI translation carries read permission too")
    XCTAssertNil(machine.reach(3, msi.address(of: 0), write: true))
    XCTAssertNil(machine.reach(3, msi.address(of: 2), write: true))
    // A write outside the recognition page falls through to the ordinary
    // second-stage walk, which owns nothing here.
    XCTAssertNil(machine.reach(3, 0x2000, write: true))
    // Replacing file 1: remove, reinstall, invalidate exactly the file's
    // untranslated address scoped to the machine.
    XCTAssertTrue(domain.removeMsiFile(1, memory: &m))
    XCTAssertFalse(domain.removeMsiFile(1, memory: &m), "a vacant entry was never installed")
    let replacement = m.allocatePage()!
    XCTAssertTrue(domain.installMsiFile(1, hostPage: replacement, memory: &m))
    let msiInvalidationStart = machine.order.count
    XCTAssertTrue(domain.invalidateMsiFile(1, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(binding.invalidateDeviceCachePage(gpa: file1, unit: unit, memory: &m, registers: &r))
    machine.process()
    XCTAssertEqual(
      machine.order[msiInvalidationStart...].filter { $0.hasPrefix("c") }, ["c1", "c2", "c4", "c2"],
      "an ATS device is invalidated only after the unit cannot refill it")
    XCTAssertTrue(machine.guestInvalidations.contains { $0.0 == 7 && $0.1 == file1 })
    XCTAssertTrue(machine.deviceInvalidations.contains { $0.0 == 3 && $0.1 == file1 })
    XCTAssertEqual(machine.reach(3, file1, write: true), replacement)
    // Retirement clears the MSI half with the context.
    XCTAssertTrue(binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.words[dc + 32, default: 1], 0)
    XCTAssertEqual(machine.words[dc + 40, default: 1], 0)
    XCTAssertEqual(machine.words[dc + 48, default: 1], 0)
    XCTAssertNil(machine.reach(3, file1, write: true), "a retired device recognizes nothing")
  }


  func testInterruptFileAddressSpreadsThroughAHoledMask() {
    var (_, unit, m, _) = started()
    let table = msiTable(m)
    // Positions 0 and 2 variable, position 1 fixed by the pattern: file
    // bits pack in order, so file 0b10 carries its high bit at position 2.
    let msi = RiscvIommuGuestMsi(mask: 0b101, pattern: 0x42, table: table, unit: unit)!
    XCTAssertTrue(msi.admits(0))
    XCTAssertTrue(msi.admits(3))
    XCTAssertFalse(msi.admits(4))
    XCTAssertEqual(msi.address(of: 0), 0x42 << 12)
    XCTAssertEqual(msi.address(of: 1), (0x42 | 1) << 12)
    XCTAssertEqual(msi.address(of: 2), (0x42 | 4) << 12)
    XCTAssertEqual(msi.address(of: 3), (0x42 | 5) << 12)
    // Position 1 of the pattern is fixed evidence every file shares.
    for file: UInt32 in 0..<4 {
      XCTAssertEqual(msi.address(of: file) & (2 << 12), 2 << 12)
    }
  }


  func testLeafReportsExactStateEvidence() {
    var (_, unit, m, _) = started()
    let domain = RiscvIommuGuestDomain(machine: 1, mode: .sv39x4, root: rootTable(m), unit: unit)!
    var memory = m
    XCTAssertTrue(
      domain.mapPage(gpa: 0x9000, frame: 0x4000_0000, access: .both, memoryReadable: true, memory: &memory))
    guard case .live(let frame) = domain.leaf(gpa: 0x9000, memory: &memory) else {
      XCTFail("a mapped page is live evidence")
      return
    }
    XCTAssertEqual(frame, 0x4000_0000)
    guard case .vacant = domain.leaf(gpa: 0xa000, memory: &memory) else {
      XCTFail("an unmapped page is vacant evidence")
      return
    }
    guard case .damaged = domain.leaf(gpa: 0, memory: &memory) else {
      XCTFail("address zero is not a guest-physical page the domain serves")
      return
    }
    guard case .damaged = domain.leaf(gpa: 0x9001, memory: &memory) else {
      XCTFail("a misaligned query is malformed evidence")
      return
    }
    XCTAssertTrue(domain.detach(gpa: 0x9000, frame: 0x4000_0000, memory: &memory))
    guard case .detached(let held) = domain.leaf(gpa: 0x9000, memory: &memory) else {
      XCTFail("a detached page is quarantined evidence")
      return
    }
    XCTAssertEqual(held, 0x4000_0000)
    // A write-only mapping is refused without read authority, so the leaf
    // stays vacant rather than carrying a shape the walk cannot express.
    XCTAssertFalse(
      domain.mapPage(gpa: 0xb000, frame: 0x4000_1000, access: .deviceWrite, memoryReadable: false, memory: &memory))
    guard case .vacant = domain.leaf(gpa: 0xb000, memory: &memory) else {
      XCTFail("a refused mapping leaves no evidence behind")
      return
    }
  }

}
