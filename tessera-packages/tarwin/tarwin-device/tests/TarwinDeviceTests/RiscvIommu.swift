import TarwinDevice
import XCTest

/// An independent model of the unit: registers, command processing and the
/// architectural device directory → process directory → Sv table walk a
/// device transaction takes.
private final class Machine {
  var words: [UInt64: UInt64] = [:], owned: Set<UInt64> = [], next: UInt64 = 0x10_0000
  var cap: UInt64 = 0x10 | 1 << 9 | 1 << 10 | 1 << 25 | 46 << 32 | 7 << 38
  var features: UInt32 = 0
  var r32: [UInt32: UInt32] = [:], r64: [UInt32: UInt64] = [:]
  var head: UInt32 = 0, commandControl: UInt32 = 0, faultControl: UInt32 = 0
  var pageControl: UInt32 = 0
  var pageResponses: [(UInt64, UInt64)] = []
  /// The exact ATS invalidation requests consumed, as (requester, payload).
  var deviceInvalidations: [(UInt32, UInt64)] = []
  /// The exact low words of consumed IOTINVAL commands.
  var translationInvalidations: [UInt64] = []
  var deepest: UInt64 = 4
  var stuck = false, acknowledges = true, deviceAnswers = true, rejectNext = false
  var order: [String] = []
  private var pendingDevice = false
  func process() {
    guard !stuck, commandControl & 1 != 0, commandControl & 0x700 == 0 else { return }
    let queue = RiscvIommuWalk.physical(r64[0x18, default: 0])
    let tail = r32[0x24, default: 0]
    while head != tail {
      let low = words[queue + UInt64(head) * 16, default: 0]
      let op = low & 0x7f
      if ![1, 2, 3, 4].contains(op) || (rejectNext && op != 2) {
        rejectNext = false
        commandControl |= 1 << 10
        return
      }
      if op == 1 { translationInvalidations.append(low) }
      if op == 4, (low >> 7) & 7 == 0 {
        pendingDevice = !deviceAnswers
        deviceInvalidations.append(
          (UInt32((low >> 40) & 0xffff), words[queue + UInt64(head) * 16 + 8, default: 0]))
      }
      if op == 4, (low >> 7) & 7 == 1 {
        pageResponses.append((low, words[queue + UInt64(head) * 16 + 8, default: 0]))
      }
      if op == 2, pendingDevice {
        pendingDevice = false
        commandControl |= 1 << 9
        return
      }
      order.append("c\(op)")
      head = (head + 1) % 256
    }
  }
  /// Produce one raw page-request record as the IOMMU would after receiving
  /// it from the device. A full ring drops the record and latches `pqof`;
  /// tests use this to reproduce overflow exactly.
  func produceRawPageRequest(_ low: UInt64, _ payload: UInt64) {
    guard pageControl & 1 != 0, pageControl & (1 << 8) == 0 else { return }
    let head = r32[0x40, default: 0]
    let tail = r32[0x44, default: 0]
    guard (tail + 1) % 256 != head else {
      pageControl |= 1 << 9
      return
    }
    let base = RiscvIommuWalk.physical(r64[0x38, default: 0])
    words[base + UInt64(tail) * 16] = low
    words[base + UInt64(tail) * 16 + 8] = payload
    r32[0x44] = (tail + 1) % 256
  }

  /// Produce one architecturally encoded validly formed page request.
  func producePageRequest(
    device: UInt32, pasid: UInt32?, privileged: Bool = false, execute: Bool = false,
    read: Bool = false, write: Bool = false, last: Bool = false, group: UInt16 = 0,
    address: UInt64 = 0
  ) {
    var low = UInt64(device) << 40
    if let pasid { low |= UInt64(pasid) << 12 | 1 << 32 }
    if privileged { low |= 1 << 33 }
    if execute { low |= 1 << 34 }
    let payload =
      (read ? 1 : 0) | (write ? 2 : 0) | (last ? 4 : 0) | UInt64(group) << 3
      | (address & 0xffff_ffff_ffff_f000)
    produceRawPageRequest(low, payload)
  }

  /// What `device` reaches at `address`, if anything.
  func reach(_ device: UInt32, _ address: UInt64, write: Bool, process: UInt32? = nil) -> UInt64? {
    let pointer = r64[0x10, default: 0]
    let mode = pointer & 15
    guard mode >= 2 else { return nil }
    let extended = cap & (1 << 22) != 0
    let leaf: UInt32 = extended ? 6 : 7
    let levels = UInt32(mode) - 1
    guard UInt64(device) >> UInt64(leaf + 9 * (levels - 1)) == 0 else { return nil }
    var table = RiscvIommuWalk.physical(pointer)
    var level = levels
    while level > 1 {
      let entry = words[table + UInt64((device >> (leaf + 9 * (level - 2))) & 511) * 8, default: 0]
      guard entry & 1 == 1 else { return nil }
      table = RiscvIommuWalk.physical(entry)
      level -= 1
    }
    let dc = table + UInt64(device & ((1 << leaf) - 1)) * (extended ? 64 : 32)
    let tc = words[dc, default: 0], hgatp = words[dc + 8, default: 0]
    var stage = words[dc + 24, default: 0]
    guard tc & 1 == 1, hgatp >> 60 == 0 else { return nil }
    if tc & (1 << 5) != 0 {
      var id: UInt32 = 0
      if let process { id = process } else { guard tc & (1 << 9) != 0 else { return nil } }
      let encoding = UInt32(stage >> 60)
      guard (1...3).contains(encoding),
        id >> (encoding == 1 ? 8 : encoding == 2 ? 17 : 20) == 0
      else { return nil }
      // Architectural PD8/PD17/PD20 encodings are 1/2/3, exactly the
      // directory's tree depth in levels.
      let depth = encoding
      var directory = (stage & 0xfff_ffff_ffff) << 12
      var level = depth
      while level > 1 {
        let entry = words[directory + UInt64((id >> (8 + 9 * (level - 2))) & 511) * 8, default: 0]
        guard entry & 1 == 1 else { return nil }
        directory = RiscvIommuWalk.physical(entry)
        level -= 1
      }
      let pc = directory + UInt64(id & 255) * 16
      guard words[pc, default: 0] & 1 == 1 else { return nil }
      stage = words[pc + 8, default: 0]
    } else if process != nil {
      return nil
    }
    let levelsOfTable: UInt64
    switch stage >> 60 {
    case 8: levelsOfTable = 3
    case 9: levelsOfTable = 4
    case 10: levelsOfTable = 5
    default: return nil
    }
    let top = 12 + 9 * levelsOfTable
    guard address >> (top - 1) == 0 else { return nil }
    var page = (stage & 0xfff_ffff_ffff) << 12
    var shift = top - 9
    while true {
      let entry = words[page + ((address >> shift) & 511) * 8, default: 0]
      guard entry & 1 == 1 else { return nil }
      page = RiscvIommuWalk.physical(entry)
      if entry & 0xe != 0 {
        guard shift == 12, entry & 2 != 0, entry & (1 << 4) != 0, entry & (1 << 6) != 0,
          !write || (entry & 4 != 0 && entry & (1 << 7) != 0)
        else { return nil }
        return page
      }
      guard shift > 12 else { return nil }
      shift -= 9
    }
  }
}
private enum RiscvIommuWalk {
  static func physical(_ entry: UInt64) -> UInt64 { ((entry >> 10) & 0xfff_ffff_ffff) << 12 }
}
private struct Memory: RiscvIommuMemory {
  let m: Machine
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
private struct Registers: RiscvIommuRegisters {
  let m: Machine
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
    case 0x08:
      // BE and WSI are WARL. This model is little-endian; a unit advertising
      // one endianness keeps its initial BE value, MSI-only hardware keeps
      // WSI clear, WSI-only hardware keeps it set, and BOTH permits the
      // selection the kernel writes.
      var value = v
      if m.cap & (1 << 27) == 0 { value = (value & ~UInt32(1)) | (m.features & 1) }
      switch (m.cap >> 28) & 3 {
      case 0: value &= ~UInt32(2)
      case 1: value |= 2
      default: break
      }
      m.features = value
    case 0x48: m.commandControl = (m.commandControl & 0x700 & ~v) | (v & 1)
    case 0x4c: m.faultControl = (m.faultControl & 0x300 & ~v) | (v & 1)
    case 0x50:
      let old = m.pageControl
      var errors = old & 0x300 & ~v
      let enable = v & 3
      if old & 1 == 0, enable & 1 != 0 {
        // Enabling resets the producer tail and clears latched queue errors.
        m.r32[0x44] = 0
        errors = 0
      }
      m.pageControl = enable | errors
    case 0x54:
      // Interrupt-pending bits are write-one-to-clear.
      m.r32[0x54, default: 0] &= ~v
    default: m.r32[o] = v
    }
    m.process()
  }
  func write64(_ o: UInt32, _ v: UInt64) {
    m.order.append("w\(String(o, radix: 16))")
    if o == 0x10 {
      guard v & 15 <= m.deepest else { return }
      m.order.append("translating")
    }
    m.r64[o] = v
  }
  func expired() -> Bool { true }
}

private func refused(_ binding: consuming RiscvIommuBinding?) -> Bool {
  switch consume binding {
  case .none: true
  case .some: false
  }
}

final class RiscvIommuTests: XCTestCase {
  private func started(deviceBits: UInt8 = 16, _ change: (Machine) -> Void = { _ in }) -> (
    Machine, RiscvIommuUnit, Memory, Registers
  ) {
    let machine = Machine()
    change(machine)
    var m = Memory(m: machine)
    var r = Registers(m: machine)
    let unit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: deviceBits, registers: &r, memory: &m)!
    XCTAssertTrue(unit.start(allDevicesBlocked: true, registers: &r, memory: &m))
    return (machine, unit, m, r)
  }

  private func pageRequestDomain(processes: [UInt64]) -> SvaDomain {
    guard var domain = SvaDomain(group: 9, capacity: 8) else { fatalError("domain construction") }
    for process in processes {
      guard case .success = bindTestProcess(&domain, process: process, attach: { _ in true })
      else { fatalError("test binding was not admitted") }
    }
    return domain
  }

  func testUnitRefusesUnsupportedHardware() {
    func probe(_ change: (Machine) -> Void, bytes: UInt32 = 0x1000, devices: UInt8 = 16) -> Bool {
      let machine = Machine()
      change(machine)
      var m = Memory(m: machine)
      var r = Registers(m: machine)
      return RiscvIommuUnit(registerBytes: bytes, deviceBits: devices, registers: &r, memory: &m)
        != nil
    }
    XCTAssertTrue(probe { _ in })
    XCTAssertFalse(probe { $0.cap &= ~(1 << 9) }, "no Sv39 first stage")
    XCTAssertFalse(probe { $0.cap = $0.cap & ~0xff | 0x20 }, "unknown version")
    XCTAssertFalse(probe { $0.features = 1 }, "big-endian-only structures")
    XCTAssertTrue(
      probe {
        $0.features = 1
        $0.cap |= 1 << 27
      }, "a configurable endianness is selected during cold start")
    XCTAssertFalse(probe { $0.cap |= 3 << 28 }, "interrupt-generation value 3 is reserved")
    XCTAssertFalse(probe { $0.cap = .max }, "absent unit")
    XCTAssertFalse(probe({ _ in }, bytes: 0x100), "registers missing")
    XCTAssertFalse(probe({ _ in }, bytes: 0x300), "the MSI configuration table is missing")
    XCTAssertTrue(probe({ _ in }, bytes: 0x400), "the architectural register file ends after the MSI table")
    XCTAssertFalse(probe({ _ in }, devices: 25), "wider than a device ID")
    XCTAssertFalse(probe({ _ in }, devices: 0))
  }

  func testStartNeverTakesOverAnActiveOrPassThroughUnit() {
    func attempt(blocked: Bool = true, _ change: (Machine) -> Void) -> (Bool, Machine) {
      let machine = Machine()
      var m = Memory(m: machine)
      var r = Registers(m: machine)
      let unit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: 16, registers: &r, memory: &m)!
      change(machine)
      return (unit.start(allDevicesBlocked: blocked, registers: &r, memory: &m), machine)
    }
    for (name, change): (String, (Machine) -> Void) in [
      ("pass-through", { $0.r64[0x10] = 1 }), ("translating", { $0.r64[0x10] = 0x4000 | 3 }),
      ("directory busy", { $0.r64[0x10] = 16 }), ("command queue in use", { $0.commandControl = 1 }),
      ("fault queue in use", { $0.faultControl = 1 }),
      ("page-request queue in use", { $0.pageControl = 1 }),
    ] {
      let (ok, machine) = attempt(change)
      XCTAssertFalse(ok, name)
      XCTAssertTrue(machine.order.isEmpty, "\(name): the unit was written")
    }
    let unblocked = attempt(blocked: false) { _ in }
    XCTAssertFalse(unblocked.0)
    XCTAssertTrue(unblocked.1.order.isEmpty)
    let silent = attempt { $0.acknowledges = false }
    XCTAssertFalse(silent.0)
    XCTAssertEqual(silent.1.r64[0x10, default: 0] & 15, 0, "translation on without queues")
    let shallow = attempt { $0.deepest = 2 }
    XCTAssertFalse(shallow.0, "the unit cannot route every device ID")
    let stuck = attempt { $0.stuck = true }
    XCTAssertFalse(stuck.0, "invalidation never completed")
    let good = attempt { _ in }
    XCTAssertTrue(good.0)
    XCTAssertTrue(good.1.order.contains("c3") && good.1.order.contains("c1"))
    XCTAssertNil(good.1.reach(0x0100, 0x1000, write: false))
  }

  func testStartSelectsLittleEndian64BitGuestsAndMessageInterrupts() {
    let machine = Machine()
    machine.cap |= (1 << 27) | (2 << 28)  // endianness configurable; MSI and WSI both supported
    machine.features = 1 | 2 | 4  // reset evidence: big-endian, wire-signaled, 32-bit guests
    var m = Memory(m: machine)
    var r = Registers(m: machine)
    let unit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: 16, registers: &r, memory: &m)!
    XCTAssertTrue(unit.start(allDevicesBlocked: true, registers: &r, memory: &m))
    XCTAssertEqual(machine.features & 7, 0, "BE, WSI and GXL are selected exactly while the unit is off")
    XCTAssertEqual(machine.order.first, "w8", "feature selection precedes every queue and directory write")
  }

  func testDeviceReachesOnlyWhatItsDomainMaps() {
    for (bits, extended, processBits): (UInt8, Bool, UInt8) in [
      (7, false, 0), (16, false, 0), (16, true, 0), (24, false, 0), (24, true, 20), (16, false, 8),
    ] {
      var (machine, unit, m, r) = started(deviceBits: bits) { if extended { $0.cap |= 1 << 22 } }
      let far: UInt32 = (1 << UInt32(bits)) - 1
      let a = RiscvIommuDomain(space: 1, processBits: processBits, unit: unit, memory: &m)!
      let b = RiscvIommuDomain(space: 2, processBits: processBits, unit: unit, memory: &m)!
      var first = a.bind(device: 5, ats: true, unit: unit, memory: &m)!
      var second = b.bind(device: far, ats: false, unit: unit, memory: &m)!
      XCTAssertTrue(refused(a.bind(device: far + 1, ats: false, unit: unit, memory: &m)))
      XCTAssertTrue(first.activate(unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(second.activate(unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(a.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertTrue(a.mapPage(iova: 0x5000, frame: 0x9000_1000, access: .deviceRead, memoryReadable: false, memory: &m))
      XCTAssertTrue(b.mapPage(iova: 0x4000, frame: 0xa000_0000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertEqual(machine.reach(5, 0x4000, write: true), 0x9000_0000)
      XCTAssertEqual(machine.reach(5, 0x5000, write: false), 0x9000_1000)
      XCTAssertNil(machine.reach(5, 0x5000, write: true))
      XCTAssertEqual(machine.reach(far, 0x4000, write: false), 0xa000_0000)
      XCTAssertNil(machine.reach(far, 0x5000, write: false))
      for address: UInt64 in [0, 0x6000, 0x9000_0000, 1 << 38 | 0x4000, 1 << 47] {
        XCTAssertNil(machine.reach(5, address, write: false))
      }
      for stranger: UInt32 in [0, 4, 6, far - 1, far + 1] where stranger != 5 && stranger != far {
        XCTAssertNil(machine.reach(stranger, 0x4000, write: false))
      }
      XCTAssertNil(machine.reach(5, 0x4000, write: false, process: 3), "nothing bound to the process ID")
      // The tables cannot express write-only: device-write is device-readable
      // and needs the caller's read authority.
      XCTAssertFalse(a.mapPage(iova: 0x7000, frame: 0x9000_2000, access: .deviceWrite, memoryReadable: false, memory: &m))
      XCTAssertNil(machine.reach(5, 0x7000, write: true))
      XCTAssertTrue(a.mapPage(iova: 0x7000, frame: 0x9000_2000, access: .deviceWrite, memoryReadable: true, memory: &m))
      XCTAssertEqual(machine.reach(5, 0x7000, write: true), 0x9000_2000)
      // Nothing is widened, replaced or mapped at an unusable address.
      XCTAssertFalse(a.mapPage(iova: 0x5000, frame: 0x9000_1000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertFalse(a.mapPage(iova: 0, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertFalse(a.mapPage(iova: 1 << 38, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertFalse(a.mapPage(iova: 0x8000, frame: 1 << 46, access: .both, memoryReadable: true, memory: &m))
      XCTAssertFalse(a.detach(iova: 0x4000, frame: 0x9000_1000, memory: &m))
      XCTAssertTrue(a.detach(iova: 0x4000, frame: 0x9000_0000, memory: &m))
      XCTAssertNil(machine.reach(5, 0x4000, write: false))
      XCTAssertTrue(a.drainDetached(iova: 0x4000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
      XCTAssertFalse(
        a.mapPage(iova: 0x4000, frame: 0x9000_3000, access: .both, memoryReadable: true, memory: &m),
        "the unit drain alone leaves the slot quarantined")
      XCTAssertTrue(
        unit.invalidateDeviceCache(device: 5, address: 0x4000, span: 0, registers: &r, memory: &m))
      XCTAssertFalse(a.releaseDetached(iova: 0x4000, frame: 0x9000_3000, memory: &m), "another frame")
      XCTAssertTrue(a.releaseDetached(iova: 0x4000, frame: 0x9000_0000, memory: &m))
      XCTAssertFalse(a.releaseDetached(iova: 0x4000, frame: 0x9000_0000, memory: &m), "exactly once")
      XCTAssertTrue(a.mapPage(iova: 0x4000, frame: 0x9000_3000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertEqual(machine.reach(5, 0x4000, write: false), 0x9000_3000)
      XCTAssertTrue(first.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
      XCTAssertNil(machine.reach(5, 0x4000, write: false))
      XCTAssertEqual(machine.reach(far, 0x4000, write: false), 0xa000_0000)
      XCTAssertTrue(second.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    }
  }

  func testNoRegrantAfterFailedInvalidation() {
    var (machine, unit, m, r) = started()
    let d = RiscvIommuDomain(space: 7, processBits: 0, unit: unit, memory: &m)!
    var binding = d.bind(device: 8, ats: true, unit: unit, memory: &m)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(d.mapPage(iova: 0x8000, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
    XCTAssertFalse(d.drainDetached(iova: 0x8000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r), "still mapped")
    XCTAssertTrue(d.detach(iova: 0x8000, frame: 0x9000_0000, memory: &m))
    machine.stuck = true
    for _ in 0..<3 {
      XCTAssertFalse(d.drainDetached(iova: 0x8000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
      XCTAssertFalse(d.mapPage(iova: 0x8000, frame: 0x9000_3000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertNil(machine.reach(8, 0x8000, write: false))
    }
    machine.stuck = false
    XCTAssertFalse(d.drainDetached(iova: 0x8000, frame: 0x9000_3000, unit: unit, memory: &m, registers: &r), "another frame")
    XCTAssertTrue(d.drainDetached(iova: 0x8000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
    XCTAssertFalse(
      d.mapPage(iova: 0x8000, frame: 0x9000_3000, access: .both, memoryReadable: true, memory: &m),
      "device-cache invalidation still owes before release")
    XCTAssertTrue(
      unit.invalidateDeviceCache(device: 8, address: 0x8000, span: 0, registers: &r, memory: &m))
    XCTAssertTrue(d.releaseDetached(iova: 0x8000, frame: 0x9000_0000, memory: &m))
    XCTAssertTrue(d.mapPage(iova: 0x8000, frame: 0x9000_3000, access: .both, memoryReadable: true, memory: &m))
    XCTAssertEqual(machine.reach(8, 0x8000, write: true), 0x9000_3000)
    XCTAssertTrue(binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
  }

  func testDeviceIsNotReassignedUntilEveryCacheIsRetired() {
    var (machine, unit, m, r) = started()
    let a = RiscvIommuDomain(space: 1, processBits: 0, unit: unit, memory: &m)!
    let b = RiscvIommuDomain(space: 2, processBits: 0, unit: unit, memory: &m)!
    var binding = a.bind(device: 0x310, ats: true, unit: unit, memory: &m)!
    XCTAssertTrue(refused(b.bind(device: 0x310, ats: false, unit: unit, memory: &m)))
    // A device is not usable before the unit observed its context.
    machine.stuck = true
    XCTAssertFalse(binding.activate(unit: unit, memory: &m, registers: &r))
    machine.stuck = false
    XCTAssertTrue(binding.activate(unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(a.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
    XCTAssertFalse(binding.retire(deviceStoppedAndDrained: false, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.reach(0x310, 0x4000, write: true), 0x9000_0000)
    // The device never answers its cache invalidation.
    machine.deviceAnswers = false
    for _ in 0..<3 {
      XCTAssertFalse(binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
      XCTAssertNil(machine.reach(0x310, 0x4000, write: true))
      XCTAssertTrue(refused(b.bind(device: 0x310, ats: false, unit: unit, memory: &m)))
    }
    machine.deviceAnswers = true
    XCTAssertTrue(binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(
      machine.deviceInvalidations.contains { $0.0 == 0x310 && $0.1 == 0x7fff_ffff_ffff_f800 },
      "retirement invalidates the device's whole cache in PCIe range form")
    var again = b.bind(device: 0x310, ats: false, unit: unit, memory: &m)!
    XCTAssertTrue(again.activate(unit: unit, memory: &m, registers: &r))
    XCTAssertNil(machine.reach(0x310, 0x4000, write: true), "the old domain leaked")
    XCTAssertTrue(again.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    // Without ATS in the unit it is never offered to a device.
    var (_, plain, m2, r2) = started { $0.cap &= ~(1 << 25) }
    let c = RiscvIommuDomain(space: 1, processBits: 0, unit: plain, memory: &m2)!
    XCTAssertTrue(refused(c.bind(device: 1, ats: true, unit: plain, memory: &m2)))
    XCTAssertFalse(plain.invalidateDeviceCache(device: 1, address: 0, span: 52, registers: &r2, memory: &m2))
    XCTAssertFalse(unit.invalidateDeviceCache(device: 1, address: 0x5000, span: 2, registers: &r, memory: &m), "misaligned")
    XCTAssertTrue(unit.invalidateDeviceCache(device: 1, address: 0x4000, span: 2, registers: &r, memory: &m))
    XCTAssertEqual(
      machine.deviceInvalidations.last?.0, 1)
    XCTAssertEqual(
      machine.deviceInvalidations.last?.1, 0x7800,
      "two low address bits of range evidence are encoded above the page boundary with S set")
  }

  func testProcessContextLifecycle() {
    for wanted: UInt8 in [8, 17, 20] {
      var (machine, unit, m, r) = started()
      let d = RiscvIommuDomain(space: 3, processBits: wanted, unit: unit, memory: &m)!
      let other = RiscvIommuDomain(space: 4, processBits: wanted, unit: unit, memory: &m)!
      XCTAssertEqual(d.processBits, wanted)
      var binding = d.bind(device: 0x500, ats: false, unit: unit, memory: &m)!
      var neighbour = other.bind(device: 0x501, ats: false, unit: unit, memory: &m)!
      let directoryMode: UInt64 = wanted == 8 ? 1 : wanted == 17 ? 2 : 3
      XCTAssertTrue(
        machine.words.values.contains { $0 >> 60 == directoryMode },
        "PD8/PD17/PD20 use the architectural 1/2/3 mode encodings")
      XCTAssertTrue(binding.activate(unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(neighbour.activate(unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(d.mapPage(iova: 0x3000, frame: 0x5000_0000, access: .both, memoryReadable: true, memory: &m))
      // A process address space built with the domain's own table builder.
      let process = RiscvIommuDomain(space: 9, processBits: 0, unit: unit, memory: &m)!
      XCTAssertTrue(process.mapPage(iova: 0x3000, frame: 0x6000_0000, access: .deviceRead, memoryReadable: true, memory: &m))
      func tables(_ space: UInt32, _ mode: RiscvIommuProcessTables.Mode = .sv39) -> RiscvIommuProcessTables {
        RiscvIommuProcessTables(table: process.root, space: space, mode: mode)
      }
      let id: UInt32 = (1 << UInt32(wanted)) - 3
      for bad in [tables(0), tables(3), tables(1 << 20), tables(9, .sv57)] {
        XCTAssertFalse(d.installContext(process: id, tables: bad, unit: unit, memory: &m))
      }
      XCTAssertFalse(d.installContext(process: 0, tables: tables(9), unit: unit, memory: &m))
      XCTAssertFalse(d.installContext(process: 1 << UInt32(wanted), tables: tables(9), unit: unit, memory: &m))
      XCTAssertTrue(d.installContext(process: id, tables: tables(9), unit: unit, memory: &m))
      XCTAssertFalse(d.installContext(process: id, tables: tables(10), unit: unit, memory: &m), "occupied")
      // The device reaches the process's pages with the process's
      // permissions, only through that ID and only from the bound group;
      // plain traffic still uses the DMA domain.
      XCTAssertEqual(machine.reach(0x500, 0x3000, write: false, process: id), 0x6000_0000)
      XCTAssertNil(machine.reach(0x500, 0x3000, write: true, process: id))
      XCTAssertNil(machine.reach(0x500, 0x3000, write: false, process: id - 1))
      XCTAssertEqual(machine.reach(0x500, 0x3000, write: true), 0x5000_0000)
      XCTAssertNil(machine.reach(0x501, 0x3000, write: false, process: id))
      XCTAssertTrue(d.invalidateContextPage(process: id, space: 9, address: 0x3000, unit: unit, memory: &m, registers: &r))
      XCTAssertFalse(d.invalidateContextPage(process: id, space: 10, address: 0x3000, unit: unit, memory: &m, registers: &r))
      // Retirement: detached at once, reusable only after invalidation.
      XCTAssertFalse(d.invalidateContext(process: id, space: 9, device: 0x500, unit: unit, memory: &m, registers: &r), "still live")
      XCTAssertFalse(d.releaseContext(process: id, memory: &m), "still live")
      XCTAssertTrue(d.detachContext(process: id, memory: &m))
      XCTAssertTrue(d.detachContext(process: id, memory: &m))
      XCTAssertNil(machine.reach(0x500, 0x3000, write: false, process: id))
      XCTAssertFalse(d.installContext(process: id, tables: tables(9), unit: unit, memory: &m), "quarantined")
      machine.stuck = true
      XCTAssertFalse(d.invalidateContext(process: id, space: 9, device: 0x500, unit: unit, memory: &m, registers: &r))
      XCTAssertFalse(d.installContext(process: id, tables: tables(9), unit: unit, memory: &m))
      machine.stuck = false
      XCTAssertTrue(d.invalidateContext(process: id, space: 9, device: 0x500, unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(d.releaseContext(process: id, memory: &m))
      XCTAssertFalse(
        d.releaseContext(process: id, memory: &m),
        "a vacant process ID carries no detached-context marker to release again")
      machine.translationInvalidations.removeAll()
      XCTAssertFalse(
        d.invalidateContext(process: id, space: 9, device: 0x500, unit: unit, memory: &m, registers: &r),
        "a vacant process ID is not invalidated as though still quarantined")
      XCTAssertTrue(machine.translationInvalidations.isEmpty)
      XCTAssertFalse(d.detachContext(process: id, memory: &m), "nothing bound")
      XCTAssertTrue(d.installContext(process: id, tables: tables(11, .sv48), unit: unit, memory: &m))
      XCTAssertTrue(d.detachContext(process: id, memory: &m))
      XCTAssertTrue(d.invalidateContext(process: id, space: 11, device: 0x500, unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(d.releaseContext(process: id, memory: &m))
      machine.translationInvalidations.removeAll()
      XCTAssertTrue(binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
      XCTAssertEqual(
        machine.translationInvalidations, [1],
        "retiring a process-directory context invalidates every host translation")
      machine.translationInvalidations.removeAll()
      XCTAssertTrue(neighbour.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
      XCTAssertEqual(machine.translationInvalidations, [1])
    }
    // A unit without process directories has only the DMA address space.
    var (machine, basic, m, r) = started { $0.cap &= ~(7 << 38) }
    let e = RiscvIommuDomain(space: 1, processBits: 20, unit: basic, memory: &m)!
    XCTAssertEqual(e.processBits, 0)
    var binding = e.bind(device: 1, ats: false, unit: basic, memory: &m)!
    XCTAssertTrue(binding.activate(unit: basic, memory: &m, registers: &r))
    XCTAssertTrue(e.mapPage(iova: 0x3000, frame: 0x5000_0000, access: .both, memoryReadable: true, memory: &m))
    XCTAssertEqual(machine.reach(1, 0x3000, write: true), 0x5000_0000)
    XCTAssertFalse(
      e.installContext(process: 1, tables: RiscvIommuProcessTables(table: 0x7000_0000, space: 2, mode: .sv39), unit: basic, memory: &m))
    machine.translationInvalidations.removeAll()
    XCTAssertTrue(binding.retire(deviceStoppedAndDrained: true, unit: basic, memory: &m, registers: &r))
    XCTAssertEqual(
      machine.translationInvalidations, [1 | UInt64(1) << 12 | 1 << 32],
      "retiring a direct context invalidates exactly its PSCID")
  }

  func testStartProgramsPageRequestQueueAndBindingPolicy() {
    var (machine, unit, m, r) = started()
    XCTAssertTrue(unit.servicesPageRequests)
    let base = machine.r64[0x38, default: 0]
    XCTAssertEqual(base & 7, 7, "256 entries are encoded as LOG2SZ-1")
    XCTAssertNotEqual(RiscvIommuWalk.physical(base), 0)
    XCTAssertEqual(machine.pageControl & 1, 1)
    XCTAssertEqual(machine.r32[0x40, default: 1], 0)
    XCTAssertEqual(machine.r32[0x44, default: 1], 0)

    let domain = RiscvIommuDomain(space: 3, processBits: 8, unit: unit, memory: &m)!
    var binding = domain.bind(
      device: 5, ats: true, pageRequests: true, responsePasidRequired: true,
      unit: unit, memory: &m)!
    // V, EN_ATS, EN_PRI, PDTV, PRPR and DPE are exact device-context policy.
    XCTAssertTrue(machine.words.values.contains(1 | 2 | 4 | 32 | 64 | 512))
    XCTAssertTrue(refused(domain.bind(device: 6, ats: false, pageRequests: true, unit: unit, memory: &m)))
    XCTAssertTrue(
      refused(domain.bind(device: 6, ats: true, responsePasidRequired: true, unit: unit, memory: &m)))
    XCTAssertTrue(binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))

    var (plainMachine, plain, plainMemory, plainRegisters) = started { $0.cap &= ~(1 << 25) }
    XCTAssertFalse(plain.servicesPageRequests)
    XCTAssertEqual(plainMachine.r64[0x38, default: 0], 0)
    let plainDomain = RiscvIommuDomain(space: 4, processBits: 0, unit: plain, memory: &plainMemory)!
    XCTAssertTrue(
      refused(plainDomain.bind(device: 2, ats: false, pageRequests: true, unit: plain, memory: &plainMemory)))
    XCTAssertFalse(plainMachine.order.isEmpty)
    _ = plainRegisters
  }

  func testPageRequestsAreValidatedConsumedOnceAndLossIsReported() {
    var (machine, unit, m, r) = started { machine in
      machine.cap = machine.cap & ~(7 << 38) | 1 << 38  // only one-level/eight-bit process IDs
    }
    XCTAssertEqual(unit.nextPageRequest(page: 4096, registers: &r, memory: &m), .empty)
    machine.producePageRequest(
      device: 0x42, pasid: 0x33, read: true, last: true, group: 0x81, address: 0x21_0000)
    guard case .request(let request, false) = unit.nextPageRequest(
      page: 4096, registers: &r, memory: &m)
    else { return XCTFail("a valid page-request record was not decoded") }
    XCTAssertEqual(request.device, 0x42)
    XCTAssertEqual(request.pasid, 0x33)
    XCTAssertEqual(request.address, 0x21_0000)
    XCTAssertEqual(request.access, .read)
    XCTAssertTrue(request.last)
    XCTAssertEqual(request.group, 0x81)
    XCTAssertEqual(machine.r32[0x40], 1)
    let queueBase = RiscvIommuWalk.physical(machine.r64[0x38]!)
    XCTAssertEqual(machine.words[queueBase, default: 1], 0, "the consumed slot is cleared")
    XCTAssertEqual(unit.nextPageRequest(page: 4096, registers: &r, memory: &m), .empty)

    func validLow(
      device: UInt32 = 0x42, pasid: UInt32 = 0x33, present: Bool = true,
      privileged: Bool = false, execute: Bool = false
    ) -> UInt64 {
      UInt64(device) << 40 | UInt64(pasid) << 12 | (present ? 1 << 32 : 0)
        | (privileged ? 1 << 33 : 0) | (execute ? 1 << 34 : 0)
    }
    func validPayload(
      read: Bool = true, write: Bool = false, last: Bool = true,
      group: UInt16 = 0x81, address: UInt64 = 0x21_0000
    ) -> UInt64 {
      (read ? 1 : 0) | (write ? 2 : 0) | (last ? 4 : 0) | UInt64(group) << 3
        | (address & 0xffff_ffff_ffff_f000)
    }
    func nextDefect(
      _ low: UInt64, _ payload: UInt64, page: UInt64 = 4096
    ) -> RiscvIommuPageRequestDefect? {
      machine.produceRawPageRequest(low, payload)
      guard case .invalid(let invalid, false) = unit.nextPageRequest(
        page: page, registers: &r, memory: &m)
      else {
        XCTFail("a malformed page-request record was not rejected")
        return nil
      }
      return invalid.defect
    }
    XCTAssertEqual(nextDefect(validLow() | 1, validPayload()), .reservedFormat)
    XCTAssertEqual(nextDefect(validLow() | 1 << 35, validPayload()), .reservedFormat)
    XCTAssertEqual(nextDefect(validLow(pasid: 0, present: false), validPayload()), .missingPasid)
    XCTAssertEqual(
      nextDefect(validLow(pasid: 0, present: false) | UInt64(7) << 12, validPayload()), .missingPasid,
      "PID is architecturally invalid rather than reserved when PV is clear")
    XCTAssertEqual(nextDefect(validLow(pasid: 0), validPayload()), .pasidZero)
    XCTAssertEqual(nextDefect(validLow(pasid: 0x100), validPayload()), .pasidTooWide)
    XCTAssertEqual(nextDefect(validLow(device: 0x1_0000), validPayload()), .deviceTooWide)
    XCTAssertEqual(
      nextDefect(validLow(), validPayload(read: false, last: false)), .noAccess)
    XCTAssertEqual(nextDefect(validLow(privileged: true), validPayload()), .privilegedRequest)
    XCTAssertEqual(
      nextDefect(validLow(), validPayload(address: 0x21_1000), page: 8192), .misalignedAddress)

    machine.producePageRequest(
      device: 0x42, pasid: 0x33, execute: true, last: true, group: 0x82)
    XCTAssertEqual(
      unit.nextPageRequest(page: 4096, registers: &r, memory: &m), .stopMarker(lost: false),
      "R=W=0 with L=1 is the architectural stop marker even when EXEC is set")

    // Failure of a malformed record names exactly the device, absent-PASID
    // evidence and page-request group the record carried.
    machine.producePageRequest(
      device: 0x43, pasid: nil, read: true, last: true, group: 0x45, address: 0x3000)
    guard case .invalid(let malformed, false) = unit.nextPageRequest(
      page: 4096, registers: &r, memory: &m)
    else { return XCTFail("the answer test record was not decoded as invalid") }
    machine.pageResponses = []
    XCTAssertTrue(unit.failPageRequest(malformed, registers: &r, memory: &m))
    XCTAssertEqual(machine.pageResponses.last?.0, UInt64(4 | 1 << 7) | UInt64(0x43) << 40)
    XCTAssertEqual(machine.pageResponses.last?.1, UInt64(0x45) << 32 | 15 << 44)
  }

  func testPageRequestOverflowIsReportedOnceAfterEveryPresentRecord() {
    var (machine, unit, m, r) = started()
    for index: UInt16 in 0..<255 {
      machine.producePageRequest(
        device: 0x42, pasid: 1, read: true, last: true, group: index & 0x1ff,
        address: 0x4000 + UInt64(index) * 4096)
    }
    machine.producePageRequest(
      device: 0x42, pasid: 1, read: true, last: true, group: 0x100, address: 0x100_0000)
    XCTAssertNotEqual(machine.pageControl & (1 << 9), 0, "the 256th record overflows a 255-useful-slot ring")
    for index in 0..<255 {
      guard case .request(_, lost: true) = unit.nextPageRequest(
        page: 4096, registers: &r, memory: &m)
      else { return XCTFail("present record \(index) did not carry the loss evidence") }
    }
    XCTAssertEqual(unit.nextPageRequest(page: 4096, registers: &r, memory: &m), .lost)
    XCTAssertEqual(unit.nextPageRequest(page: 4096, registers: &r, memory: &m), .empty)
    XCTAssertEqual(machine.pageControl & (1 << 9), 0, "the drained overflow is acknowledged")

    machine.pageControl |= 1 << 8
    XCTAssertEqual(unit.nextPageRequest(page: 4096, registers: &r, memory: &m), .invalidQueue)
    machine.pageControl &= ~(1 << 8)
    machine.r32[0x44] = 300
    XCTAssertEqual(unit.nextPageRequest(page: 4096, registers: &r, memory: &m), .invalidQueue)
  }

  func testPageResponseCommandCarriesExactIdentityAndValidatesInputs() {
    var (machine, unit, m, r) = started { machine in
      machine.cap = machine.cap & ~(7 << 38) | 1 << 38
    }
    machine.pageResponses = []
    XCTAssertTrue(
      unit.completePageRequest(
        device: 0x42, pasid: 0x33, group: 0x101, status: .success,
        registers: &r, memory: &m))
    XCTAssertEqual(machine.pageResponses.count, 1)
    let response = machine.pageResponses[0]
    XCTAssertEqual(
      response.0,
      UInt64(4 | 1 << 7) | UInt64(0x33) << 12 | 1 << 32 | UInt64(0x42) << 40)
    XCTAssertEqual(response.1, UInt64(0x101) << 32)
    XCTAssertEqual(response.1 >> 48, 0, "the command payload's reserved upper bits stay zero")
    for attempt in [
      unit.completePageRequest(
        device: 0x1_0000, pasid: 0x33, group: 0x101, status: .failure,
        registers: &r, memory: &m),
      unit.completePageRequest(
        device: 0x42, pasid: 1 << 20, group: 0x101, status: .failure,
        registers: &r, memory: &m),
      unit.completePageRequest(
        device: 0x42, pasid: 0x33, group: 0x200, status: .failure,
        registers: &r, memory: &m),
      unit.completePageRequest(
        device: 0x42, pasid: 0, group: 0x101, status: .success,
        registers: &r, memory: &m),
      unit.completePageRequest(
        device: 0x42, pasid: 0x33, pasidPresent: false, group: 0x101, status: .success,
        registers: &r, memory: &m),
      unit.completePageRequest(
        device: 0x42, pasid: 0x100, group: 0x101, status: .success,
        registers: &r, memory: &m),
    ] {
      XCTAssertFalse(attempt)
    }
    XCTAssertTrue(
      unit.completePageRequest(
        device: 0x42, pasid: 0, pasidPresent: false, group: 0x101, status: .failure,
        registers: &r, memory: &m),
      "failure can answer malformed no-PASID evidence")
    XCTAssertEqual(machine.pageResponses.count, 2)
  }

  func testPageRequestServiceInterleavesGroupsInQueueOrderAndAnswersAtLast() {
    var (machine, unit, m, r) = started()
    let domain = pageRequestDomain(processes: [100, 200])
    machine.producePageRequest(
      device: 0x42, pasid: 1, read: true, last: false, group: 5, address: 0x4000)
    machine.producePageRequest(
      device: 0x42, pasid: 2, write: true, last: true, group: 7, address: 0x8000)
    machine.producePageRequest(
      device: 0x42, pasid: 1, read: true, last: true, group: 5, address: 0x5000)
    var service = RiscvIommuPageRequestService()
    var faults: [SvaFaultServiceRequest] = []

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in true }
    ) { fault in
      faults.append(fault)
      return true
    }

    XCTAssertEqual(batch.consumedRecords, 3)
    XCTAssertEqual(batch.servicedPages, 3)
    XCTAssertEqual(batch.answeredGroups, 2)
    XCTAssertFalse(batch.responsesPending)
    XCTAssertEqual(service.openGroupCount, 0)
    XCTAssertEqual(faults.map(\.process), [100, 200, 100])
    XCTAssertEqual(faults.map(\.address), [0x4000, 0x8000, 0x5000])
    XCTAssertEqual(faults.map(\.access), [.read, .write, .read])
    // The evidence carries the binding's stable device-node identity rather
    // than the hardware requester, and the exact PASID that faulted.
    XCTAssertEqual(faults.map(\.device), [1, 1, 1])
    XCTAssertEqual(faults.map(\.requester), [0x42, 0x42, 0x42])
    XCTAssertEqual(faults.map(\.pasid), [1, 2, 1])
    XCTAssertEqual(machine.pageResponses.count, 2)
    XCTAssertEqual(machine.pageResponses.map { UInt16(($0.1 >> 32) & 0x1ff) }, [7, 5])
    XCTAssertEqual(machine.pageResponses.map { ($0.1 >> 44) & 0xf }, [0, 0])
    XCTAssertEqual(machine.pageResponses.map { UInt32(($0.0 >> 12) & 0xfffff) }, [2, 1])
    XCTAssertFalse(service.unresolvedRequests(device: 0x42, pasid: 1, pasidPresent: true))
  }

  func testPageRequestServiceForeignDeviceCarriesTheBindingsStableDeviceIdentity() {
    // Two functions share the isolation group's PASID namespace: a fault
    // raised by another device's requester still belongs to the binding the
    // PASID names. The evidence carries the lease's stable device node for
    // memory authentication and the exact hardware requester for
    // diagnostics.
    var (machine, unit, m, r) = started()
    let domain = pageRequestDomain(processes: [100])
    machine.producePageRequest(
      device: 0x43, pasid: 1, read: true, last: true, group: 5, address: 0x4000)
    var service = RiscvIommuPageRequestService()
    var faults: [SvaFaultServiceRequest] = []

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in true }
    ) { fault in
      faults.append(fault)
      return true
    }

    XCTAssertEqual(batch.servicedPages, 1)
    XCTAssertEqual(faults.count, 1)
    XCTAssertEqual(faults.first?.device, 1)
    XCTAssertEqual(faults.first?.requester, 0x43)
    XCTAssertEqual(faults.first?.pasid, 1)
    XCTAssertEqual(faults.first?.process, 100)
    XCTAssertEqual(machine.pageResponses.count, 1)
  }

  func testPageRequestServiceOmitsPasidWhenDeviceDoesNotRequireIt() {
    var (machine, unit, m, r) = started()
    let domain = pageRequestDomain(processes: [100])
    machine.producePageRequest(
      device: 0x42, pasid: 1, read: true, last: true, group: 4, address: 0x4000)
    var service = RiscvIommuPageRequestService()
    var policyDevices: [UInt32] = []

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { device in
        policyDevices.append(device)
        return false
      }
    ) { _ in true }

    XCTAssertEqual(batch.answeredGroups, 1)
    XCTAssertEqual(policyDevices, [0x42])
    XCTAssertEqual(machine.pageResponses.count, 1)
    let response = machine.pageResponses[0]
    XCTAssertEqual(response.0, UInt64(4 | 1 << 7) | UInt64(0x42) << 40)
    XCTAssertEqual(response.1, UInt64(4) << 32, "the response is still the exact successful group")
  }

  func testPageRequestServiceInvalidatesAnUnboundPasidWithoutFaultServicing() {
    var (machine, unit, m, r) = started()
    let domain = pageRequestDomain(processes: [100])
    machine.producePageRequest(
      device: 0x42, pasid: 6, read: true, last: false, group: 3, address: 0x4000)
    machine.producePageRequest(
      device: 0x42, pasid: 6, read: true, last: true, group: 3, address: 0x5000)
    var service = RiscvIommuPageRequestService()
    var serviceCalls = 0

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in true }
    ) { _ in
      serviceCalls += 1
      return true
    }

    XCTAssertEqual(batch.consumedRecords, 2)
    XCTAssertEqual(batch.servicedPages, 0)
    XCTAssertEqual(batch.answeredGroups, 1)
    XCTAssertEqual(serviceCalls, 0)
    XCTAssertEqual(machine.pageResponses.count, 1)
    XCTAssertEqual((machine.pageResponses[0].1 >> 32) & 0x1ff, 3)
    XCTAssertEqual((machine.pageResponses[0].1 >> 44) & 0xf, 1, "unbound evidence is invalid")
  }

  func testPageRequestServiceMalformedRecordPoisonsItsExactGroup() {
    var (machine, unit, m, r) = started()
    let domain = pageRequestDomain(processes: [100])
    machine.producePageRequest(
      device: 0x42, pasid: 1, read: true, last: false, group: 12, address: 0x4000)
    machine.producePageRequest(
      device: 0x42, pasid: 1, last: false, group: 12, address: 0x5000)
    machine.producePageRequest(
      device: 0x42, pasid: 1, read: true, last: true, group: 12, address: 0x6000)
    var service = RiscvIommuPageRequestService()
    var serviced = 0

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in false }
    ) { _ in
      serviced += 1
      return true
    }

    XCTAssertEqual(batch.consumedRecords, 3)
    XCTAssertEqual(batch.malformedRecords, 1)
    XCTAssertEqual(batch.answeredGroups, 1)
    XCTAssertEqual(serviced, 1, "pages after malformed group evidence are not serviced")
    XCTAssertEqual(machine.pageResponses.count, 1)
    XCTAssertEqual((machine.pageResponses[0].1 >> 32) & 0x1ff, 12)
    XCTAssertEqual((machine.pageResponses[0].1 >> 44) & 0xf, 15)
    XCTAssertEqual(UInt32((machine.pageResponses[0].0 >> 12) & 0xfffff), 1,
      "Response Failure retains the request PASID even when ordinary answers omit it")
    XCTAssertNotEqual(machine.pageResponses[0].0 & (1 << 32), 0)
  }

  func testPageRequestServiceRetriesOnlyPreVisibleResponsesAndHoldsIdentity() {
    var (machine, unit, m, r) = started()
    let domain = pageRequestDomain(processes: [100])
    machine.producePageRequest(
      device: 0x42, pasid: 1, read: true, last: true, group: 9, address: 0x4000)
    var service = RiscvIommuPageRequestService()
    machine.commandControl |= 1 << 10

    let first = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in true }
    ) { _ in true }
    XCTAssertTrue(first.responsesPending)
    XCTAssertEqual(first.answeredGroups, 0)
    XCTAssertEqual(service.openGroupCount, 1)
    XCTAssertTrue(machine.pageResponses.isEmpty)
    XCTAssertTrue(service.unresolvedRequests(device: 0x42, pasid: 1, pasidPresent: true))

    machine.producePageRequest(
      device: 0x42, pasid: 1, read: true, last: true, group: 9, address: 0x5000)
    let conflict = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in true }
    ) { _ in
      XCTFail("an answering group must never service another page")
      return true
    }
    XCTAssertEqual(conflict.conflictingRecords, 1)
    XCTAssertTrue(conflict.responsesPending)
    XCTAssertEqual(service.openGroupCount, 1)

    machine.commandControl &= ~(1 << 10)
    let second = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in true }
    ) { _ in
      XCTFail("an answered group must never service another page")
      return true
    }
    XCTAssertEqual(second.answeredGroups, 1)
    XCTAssertFalse(second.responsesPending)
    XCTAssertEqual(service.openGroupCount, 0)
    XCTAssertFalse(service.unresolvedRequests(device: 0x42, pasid: 1, pasidPresent: true))
    XCTAssertEqual(machine.pageResponses.count, 1)
    XCTAssertEqual((machine.pageResponses[0].1 >> 32) & 0x1ff, 9)
    XCTAssertEqual(UInt32((machine.pageResponses[0].0 >> 12) & 0xfffff), 1)
    XCTAssertEqual((machine.pageResponses[0].1 >> 44) & 0xf, 0)
  }

  func testPageRequestServiceOverflowDropsEveryStillCollectingGroup() {
    var (machine, unit, m, r) = started()
    let domain = pageRequestDomain(processes: [100])
    machine.producePageRequest(
      device: 0x42, pasid: 1, read: true, last: false, group: 10, address: 0x4000)
    var service = RiscvIommuPageRequestService()
    let first = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in true }
    ) { _ in true }
    XCTAssertEqual(first.consumedRecords, 1)
    XCTAssertEqual(service.openGroupCount, 1)

    machine.pageControl |= 1 << 9
    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in true }
    ) { _ in
      XCTFail("lost requests never reach process faulting")
      return true
    }

    XCTAssertTrue(batch.lostRequests)
    XCTAssertEqual(batch.answeredGroups, 0)
    XCTAssertEqual(service.openGroupCount, 0)
    XCTAssertEqual(machine.pageResponses.count, 0,
      "the IOMMU may already have answered the dropped last request; software must not duplicate it")
    XCTAssertFalse(service.unresolvedRequests(device: 0x42, pasid: 1, pasidPresent: true))
  }

  func testPageRequestServiceIndexesTwoHundredFiftySixOpenGroups() {
    var (machine, unit, m, r) = started()
    let domain = pageRequestDomain(processes: [100, 200])
    var service = RiscvIommuPageRequestService()
    var serviced = 0

    for round: UInt16 in 0..<16 {
      for item: UInt16 in 0..<16 {
        let group = round * 16 + item
        machine.producePageRequest(
          device: 0x42, pasid: UInt32(group % 2 + 1), read: true, last: false,
          group: group, address: 0x4000 + UInt64(group) * 4096)
      }
      let batch = service.drain(
        unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
        responsePasidRequired: { _ in true }
      ) { _ in
        serviced += 1
        return true
      }
      XCTAssertEqual(batch.consumedRecords, 16)
      XCTAssertFalse(batch.capacityLimited)
    }
    XCTAssertEqual(service.openGroupCount, 256)
    XCTAssertTrue(service.unresolvedRequests(device: 0x42, pasid: 1, pasidPresent: true))
    XCTAssertTrue(service.unresolvedRequests(device: 0x42, pasid: 2, pasidPresent: true))

    machine.producePageRequest(
      device: 0x42, pasid: 1, read: true, last: true, group: 0, address: 0x5000)
    let completing = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in true }
    ) { _ in
      serviced += 1
      return true
    }
    XCTAssertFalse(completing.capacityLimited)
    XCTAssertEqual(completing.conflictingRecords, 0)
    XCTAssertEqual(completing.answeredGroups, 1)
    XCTAssertEqual(service.openGroupCount, 255)
    XCTAssertEqual(machine.pageResponses.count, 1)
    XCTAssertEqual((machine.pageResponses[0].1 >> 32) & 0x1ff, 0)

    machine.producePageRequest(
      device: 0x42, pasid: 2, read: true, last: true, group: 256, address: 0x8000)
    let replacement = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &r, memory: &m,
      responsePasidRequired: { _ in true }
    ) { fault in
      serviced += 1
      return fault.process == 200
    }
    XCTAssertFalse(replacement.capacityLimited)
    XCTAssertEqual(replacement.answeredGroups, 1)
    XCTAssertEqual(service.openGroupCount, 255)
    XCTAssertEqual((machine.pageResponses[1].1 >> 32) & 0x1ff, 256)
    XCTAssertEqual((machine.pageResponses[1].1 >> 44) & 0xf, 0)
    XCTAssertEqual(serviced, 258)
  }

  func testFaultsAreClassifiedConsumedOnceAndLossIsReported() {
    var (machine, unit, m, r) = started()
    XCTAssertEqual(unit.nextFault(registers: &r, memory: &m), .empty)
    let base = RiscvIommuWalk.physical(machine.r64[0x28]!)
    func post(_ index: UInt64, cause: UInt64, device: UInt64, process: UInt64? = nil, type: UInt64, address: UInt64) {
      machine.words[base + index * 32] =
        cause | device << 40 | type << 34 | (process.map { 1 << 32 | $0 << 12 } ?? 0)
      machine.words[base + index * 32 + 16] = address
    }
    post(0, cause: 15, device: 0x42, type: 3, address: 0xdead_0000)
    post(1, cause: 13, device: 0x42, process: 5, type: 2, address: 0x1000)
    post(2, cause: 258, device: 0x99, type: 2, address: 0x7777)
    post(3, cause: 259, device: 0x42, type: 2, address: 0x8888)
    post(4, cause: 266, device: 0x42, process: 9, type: 2, address: 0)
    post(5, cause: 266, device: 0x42, type: 2, address: 0)
    post(6, cause: 262, device: 0x42, type: 3, address: 0x44_0000)
    machine.r32[0x34] = 7
    var seen: [RiscvIommuFault] = []
    for _ in 0..<7 {
      guard case .fault(let fault, lost: false) = unit.nextFault(registers: &r, memory: &m) else {
        return XCTFail()
      }
      seen.append(fault)
    }
    XCTAssertEqual(unit.nextFault(registers: &r, memory: &m), .empty)
    XCTAssertEqual(
      seen.map(\.kind),
      [.outsideDomain, .outsideDomain, .unassigned, .integrity, .outsideDomain, .integrity, .outsideDomain])
    XCTAssertEqual(seen[0].device, 0x42)
    XCTAssertNil(seen[0].process)
    XCTAssertEqual(seen[0].address, 0xdead_0000)
    XCTAssertTrue(seen[0].write)
    XCTAssertEqual(seen[1].process, 5)
    XCTAssertEqual(seen[1].address, 0x1000)
    XCTAssertFalse(seen[1].write)
    XCTAssertEqual(seen[2].device, 0x99)
    XCTAssertEqual(seen[4].process, 9)
    XCTAssertEqual(seen[6].address, 0x44_0000)
    XCTAssertTrue(seen[6].write, "an invalid MSI target is the device's write outside its assigned files")
    // The unit dropped records: reported once, then acknowledged.
    machine.faultControl |= 1 << 9
    XCTAssertEqual(unit.nextFault(registers: &r, memory: &m), .lost)
    XCTAssertEqual(unit.nextFault(registers: &r, memory: &m), .empty)
    machine.faultControl |= 1 << 9
    post(7, cause: 12, device: 1, type: 1, address: 0x2000)
    machine.r32[0x34] = 8
    guard case .fault(_, lost: true) = unit.nextFault(registers: &r, memory: &m) else { return XCTFail() }
    XCTAssertEqual(unit.nextFault(registers: &r, memory: &m), .empty)
    machine.r32[0x34] = 500
    XCTAssertEqual(unit.nextFault(registers: &r, memory: &m), .invalid)
  }

  func testIllegalCommandIsNeutralizedAndQueueRecovers() {
    var (machine, unit, m, r) = started()
    let d = RiscvIommuDomain(space: 1, processBits: 0, unit: unit, memory: &m)!
    XCTAssertTrue(d.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
    XCTAssertTrue(d.detach(iova: 0x4000, frame: 0x9000_0000, memory: &m))
    machine.rejectNext = true
    XCTAssertFalse(d.drainDetached(iova: 0x4000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
    XCTAssertFalse(d.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
    XCTAssertTrue(d.drainDetached(iova: 0x4000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(d.releaseDetached(iova: 0x4000, frame: 0x9000_0000, memory: &m))
    XCTAssertTrue(d.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
    // The queue keeps working across many more batches than it has slots.
    for i in 0..<UInt64(700) {
      let iova = 0x10_0000 + i * 4096
      XCTAssertTrue(d.mapPage(iova: iova, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &m))
      XCTAssertTrue(d.detach(iova: iova, frame: 0x9000_0000, memory: &m))
      XCTAssertTrue(d.drainDetached(iova: iova, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(d.releaseDetached(iova: iova, frame: 0x9000_0000, memory: &m))
    }
  }

  func testMapAndDrainStayFlatAsTheDomainGrows() {
    var (_, unit, m, r) = started()
    let d = RiscvIommuDomain(space: 1, processBits: 0, unit: unit, memory: &m)!
    func cycle(_ base: UInt64, _ count: UInt64) -> UInt64 {
      let clock = ContinuousClock()
      let start = clock.now
      for i in 0..<count {
        let iova = base + i * 4096
        XCTAssertTrue(d.mapPage(iova: iova, frame: 0x1_0000_0000, access: .both, memoryReadable: true, memory: &m))
        XCTAssertTrue(d.detach(iova: iova, frame: 0x1_0000_0000, memory: &m))
        XCTAssertTrue(d.drainDetached(iova: iova, frame: 0x1_0000_0000, unit: unit, memory: &m, registers: &r))
        XCTAssertTrue(d.releaseDetached(iova: iova, frame: 0x1_0000_0000, memory: &m))
      }
      let e = clock.now - start
      return UInt64(e.components.seconds) * 1_000_000_000 + UInt64(e.components.attoseconds / 1_000_000_000)
    }
    _ = cycle(0x1000_0000, 2000)
    let small = cycle(0x1000_0000, 2000)
    for i in 0..<UInt64(100_000) {
      XCTAssertTrue(d.mapPage(iova: 0x10_0000_0000 + i * 4096, frame: 0x1_0000_0000, access: .both, memoryReadable: true, memory: &m))
    }
    let large = cycle(0x1000_0000, 2000)
    print("risc-v iommu map/drain benchmark: \(small) ns empty, \(large) ns beside 100,000 mappings")
    XCTAssertLessThan(large, small * 4 + 5_000_000)
  }
}

extension RiscvIommuTests {
  func testServesTheKernelDmaPathAsATranslation() {
    let (machine, unit, m, r) = started()
    var translation = RiscvIommuTranslation(unit: unit, registers: r, memory: m)
    checkDmaTranslation(&translation, requesters: (0x310, 0x318), exactDirections: false) {
      machine.reach($0, $1, write: $2)
    }
  }

  func testPageRequestInterruptRoutingIsExact() {
    func route(
      vector: UInt32 = 3, address: UInt64 = 0xe100_0000, data: UInt32 = 0x2a,
      change: (Machine) -> Void = { _ in }
    ) -> Bool {
      var (_, unit, m, r) = started { change($0) }
      _ = m
      return unit.routePageRequestInterrupt(
        vector: vector, address: address, data: data, registers: &r)
    }

    var (machine, unit, _, r) = started()
    var registers = r
    XCTAssertTrue(
      unit.routePageRequestInterrupt(
        vector: 3, address: 0xe100_0000, data: 0x2a, registers: &registers))
    // Exact order: mask the entry, write address/data, assign the cause,
    // arm pie, unmask the vector last.
    XCTAssertEqual(
      Array(machine.order.suffix(7)),
      ["w33c", "w330", "w334", "w338", "w2f8", "w50", "w33c"])
    XCTAssertEqual(machine.r32[0x300 + 3 * 16], 0xe100_0000)
    XCTAssertEqual(machine.r32[0x300 + 3 * 16 + 4], 0)
    XCTAssertEqual(machine.r32[0x300 + 3 * 16 + 8], 0x2a)
    XCTAssertEqual(machine.r32[0x300 + 3 * 16 + 12], 0)
    // The cause vector is exactly the page-request field, nothing else.
    XCTAssertEqual(machine.r64[0x2f8, default: 0], 3 << 12)
    // pie armed with the queue enable preserved and error evidence untouched.
    XCTAssertEqual(machine.pageControl & 3, 3)
    XCTAssertFalse(
      unit.routePageRequestInterrupt(
        vector: 4, address: 0xe100_0000, data: 0x2b, registers: &registers),
      "a live route is never replaced underneath its interrupt evidence")
    XCTAssertEqual(machine.r64[0x2f8, default: 0], 3 << 12)

    XCTAssertFalse(route(vector: 16), "sixteen entries exactly")
    XCTAssertFalse(
      route(vector: 0, address: 0xe100_0002),
      "the message address is 4-byte aligned")
    XCTAssertFalse(
      route(vector: 0, address: 1 << 46),
      "the message address is inside the unit's physical width")
    XCTAssertFalse(
      route(change: { $0.cap &= ~(1 << 25) }),
      "a unit without ATS has no page-request queue to route")
    XCTAssertFalse(
      route(change: { $0.cap = ($0.cap & ~(3 << 28)) | 1 << 28 }),
      "a wire-signaled-only unit never carries this configuration")

    // A both-capable unit selected for wires is not a message-signaling
    // unit until cold start selects MSI; mutating the model's live control
    // here is the negative evidence, not a supported transition.
    var (wireMachine, wireUnit, wireMemory, wireRegisters) = started { $0.cap |= 2 << 28 }
    _ = wireMemory
    wireMachine.features = 2
    XCTAssertFalse(
      wireUnit.routePageRequestInterrupt(
        vector: 3, address: 0xe100_0000, data: 0x2a, registers: &wireRegisters))

    // Consumption is exactly-once evidence of the pending bit.
    XCTAssertFalse(unit.consumePageRequestInterrupt(registers: &registers))
    machine.r32[0x54] = 1 << 3
    XCTAssertTrue(unit.consumePageRequestInterrupt(registers: &registers))
    XCTAssertEqual(machine.r32[0x54, default: 0], 0, "the write of one cleared the bit")
    XCTAssertFalse(unit.consumePageRequestInterrupt(registers: &registers),
      "the same notification is never consumed twice")
    machine.r32[0x54] = 1 << 3
    var noAtsMachine = Machine()
    noAtsMachine.cap &= ~(1 << 25)
    var nm = Memory(m: noAtsMachine)
    var nr = Registers(m: noAtsMachine)
    let noAtsUnit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: 16, registers: &nr, memory: &nm)!
    noAtsMachine.r32[0x54] = 1 << 3
    XCTAssertFalse(noAtsUnit.consumePageRequestInterrupt(registers: &nr),
      "a nonexistent queue has no interrupt notification to consume")
  }

}
