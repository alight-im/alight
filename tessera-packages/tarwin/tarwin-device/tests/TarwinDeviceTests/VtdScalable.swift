import TarwinDevice
import XCTest

/// An independent model of the unit: registers, invalidation-queue
/// processing and the architectural root → context → PASID → table walk a
/// device request takes in scalable mode.
private final class Machine {
  var words: [UInt64: UInt64] = [:], owned: Set<UInt64> = [], next: UInt64 = 0x10_0000
  var cap: UInt64 =
    6 | 1 << 9 | 38 << 16 | (0x200 / 16) << 24 | 1 << 39 | 3 << 40 | 3 << 54 | 1 << 60
  var ecap: UInt64 = 2 | 4 | 1 << 29 | 19 << 35 | 1 << 40 | 1 << 43 | 1 << 46 | 1 << 47
  var r32: [UInt32: UInt32] = [:], r64: [UInt32: UInt64] = [:]
  var state: UInt32 = 0, latched: UInt32 = 0, head: UInt64 = 0
  var stuck = false, acknowledges = true, deviceAnswers = true, rejectNext = false
  var order: [String] = []
  private var pendingDevice = false
  func process() {
    guard !stuck, state & (1 << 26) != 0, latched & 0x70 == 0 else { return }
    let queue = r64[0x90, default: 0] & ~UInt64(4095)
    let tail = r64[0x88, default: 0] >> 5
    while head != tail {
      let slot = queue + head * 32
      let low = words[slot, default: 0], high = words[slot + 8, default: 0]
      let kind = low & 15
      let legal =
        words[slot + 16, default: 0] == 0 && words[slot + 24, default: 0] == 0
        && [1, 2, 3, 5, 6, 7, 8].contains(kind)
      if !legal || (rejectNext && kind != 5) {
        rejectNext = false
        latched |= 1 << 4
        return
      }
      head = (head + 1) % 128
      switch kind {
      case 3, 8: pendingDevice = !deviceAnswers
      case 5:
        if pendingDevice {
          pendingDevice = false
          latched |= 1 << 6
          return
        }
        if low & 32 != 0 { words[high] = low >> 32 }
      default: break
      }
      order.append("q\(kind)")
    }
  }
  private func walk(_ root: UInt64, _ levels: UInt64, _ address: UInt64, _ ok: (UInt64, Bool) -> Bool)
    -> UInt64?
  {
    guard levels == 5 || address >> (12 + 9 * levels) == 0 else { return nil }
    var table = root
    var shift = 12 + 9 * (levels - 1)
    while true {
      let entry = words[table + ((address >> shift) & 511) * 8, default: 0]
      guard ok(entry, shift == 12) else { return nil }
      table = entry & 0x000f_ffff_ffff_f000
      if shift == 12 { return table }
      shift -= 9
    }
  }
  /// What `requester` reaches at `address`, if anything.
  func reach(_ requester: UInt16, _ address: UInt64, write: Bool, pasid: UInt32? = nil) -> UInt64? {
    let pointer = r64[0x20, default: 0]
    guard state & (1 << 31) != 0, state & (1 << 30) != 0, pointer & (1 << 10) != 0 else { return nil }
    let function = UInt64(requester & 255)
    let re = words[(pointer & ~UInt64(4095)) + UInt64(requester >> 8) * 16 + (function >= 128 ? 8 : 0), default: 0]
    guard re & 1 == 1 else { return nil }
    let ce = (re & ~UInt64(4095)) + (function & 127) * 32
    let c0 = words[ce, default: 0]
    guard c0 & 1 == 1, c0 & 0x1c0 == 0, words[ce + 16, default: 0] == 0, words[ce + 24, default: 0] == 0
    else { return nil }
    var p = words[ce + 8, default: 0] & 0xfffff
    if let pasid {
      guard c0 & 8 != 0 else { return nil }
      p = UInt64(pasid)
    }
    guard p >> (((c0 >> 9) & 7) + 13) == 0 else { return nil }
    let de = words[(c0 & ~UInt64(4095)) + (p >> 6) * 8, default: 0]
    guard de & 1 == 1 else { return nil }
    let pe = (de & ~UInt64(4095)) + (p & 63) * 64
    let w0 = words[pe, default: 0]
    guard w0 & 1 == 1 else { return nil }
    switch (w0 >> 6) & 7 {
    case 2:
      return walk(w0 & 0x000f_ffff_ffff_f000, ((w0 >> 2) & 7) + 2, address) { entry, leaf in
        leaf ? entry & (write ? 2 : 1) != 0 : entry & 3 != 0
      }
    case 1:
      let w2 = words[pe + 16, default: 0]
      return walk(w2 & 0x000f_ffff_ffff_f000, (w2 >> 2) & 3 == 1 ? 5 : 4, address) { entry, _ in
        entry & 1 != 0 && entry & 4 != 0 && (!write || entry & 2 != 0)
      }
    default: return nil
    }
  }
  /// A process's own four-level tables mapping one user page.
  func processTables(_ address: UInt64, _ frame: UInt64, writable: Bool) -> UInt64 {
    let root = next
    var table = root
    next += 4 * 4096
    for (i, shift) in [39, 30, 21].enumerated() {
      let below = root + UInt64(i + 1) * 4096
      words[table + ((address >> UInt64(shift)) & 511) * 8] = below | 7
      table = below
    }
    words[table + ((address >> 12) & 511) * 8] = frame | 5 | (writable ? 2 : 0)
    return root
  }
}
private struct Memory: VtdTableMemory {
  let m: Machine
  func allocateTable() -> UInt64? {
    defer { m.next += 4096 }
    m.owned.insert(m.next)
    return m.next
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
  private func recording() -> Bool {
    (0..<4).contains { m.r32[0x200 + UInt32($0) * 16 + 12, default: 0] >> 31 != 0 }
  }
  func read32(_ o: UInt32) -> UInt32 {
    m.process()
    switch o {
    case 0x1c: return m.state
    case 0x34: return m.latched | (recording() ? 2 : 0)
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
      m.order.append("command")
      if m.acknowledges { m.state |= v & (1 << 26 | 1 << 30 | 1 << 31) }
      if m.state >> 31 != 0, !m.order.contains("translating") { m.order.append("translating") }
    case 0x34: m.latched &= ~v
    default:
      if v >> 31 != 0, o >= 0x200 { m.r32[o, default: 0] &= ~(1 << 31) } else { m.r32[o] = v }
    }
    m.process()
  }
  func write64(_ o: UInt32, _ v: UInt64) {
    m.order.append("w\(String(o, radix: 16))")
    m.r64[o] = v
    m.process()
  }
  func expired() -> Bool { true }
}

private func refused(_ binding: consuming VtdScalableBinding?) -> Bool {
  switch consume binding {
  case .none: true
  case .some: false
  }
}

final class VtdScalableTests: XCTestCase {
  private func started(_ change: (Machine) -> Void = { _ in }) -> (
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

  func testUnitRefusesUnsupportedHardware() {
    func probe(_ change: (Machine) -> Void, bytes: UInt32 = 0x1000) -> Bool {
      let machine = Machine()
      change(machine)
      var m = Memory(m: machine)
      var r = Registers(m: machine)
      return VtdScalableUnit(registerBytes: bytes, physicalBits: 46, registers: &r, memory: &m)
        != nil
    }
    XCTAssertTrue(probe { _ in })
    XCTAssertFalse(probe { $0.ecap &= ~(1 << 43) }, "legacy mode only")
    XCTAssertFalse(probe { $0.ecap &= ~(1 << 46) }, "no second-level translation")
    XCTAssertFalse(probe { $0.ecap &= ~2 }, "no queued invalidation")
    XCTAssertFalse(probe { $0.cap |= 1 << 7 }, "caches non-present entries")
    XCTAssertFalse(probe { $0.cap |= 1 << 4 }, "needs write-buffer flushing")
    XCTAssertFalse(probe { $0.cap &= ~(1 << 9) }, "no three-level walk")
    XCTAssertFalse(probe { $0.cap &= ~(1 << 54) }, "cannot drain writes")
    XCTAssertFalse(probe { $0.cap = .max }, "absent unit")
    XCTAssertFalse(probe({ _ in }, bytes: 0x220), "fault recording outside the registers")
  }

  func testStartNeverTakesOverAnActiveUnit() {
    func attempt(blocked: Bool = true, _ change: (Machine) -> Void) -> (Bool, Machine) {
      let machine = Machine()
      var m = Memory(m: machine)
      var r = Registers(m: machine)
      let unit = VtdScalableUnit(registerBytes: 0x1000, physicalBits: 46, registers: &r, memory: &m)!
      change(machine)
      return (unit.start(allRequestersBlocked: blocked, registers: &r, memory: &m), machine)
    }
    for (name, change): (String, (Machine) -> Void) in [
      ("translating", { $0.state = 1 << 31 }), ("interrupt remapping", { $0.state = 1 << 25 }),
      ("queue in use", { $0.state = 1 << 26 }), ("latched queue error", { $0.latched = 1 << 4 }),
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
    XCTAssertEqual(silent.1.state >> 31, 0)
    let stuck = attempt { $0.stuck = true }
    XCTAssertFalse(stuck.0, "invalidation never completed")
    XCTAssertEqual(stuck.1.state >> 31, 0, "translation enabled over unknown caches")
    // Every cache is invalidated before translation is enabled.
    let good = attempt { _ in }
    XCTAssertTrue(good.0)
    let enabled = good.1.order.firstIndex(of: "translating")!
    for kind in ["q1", "q7", "q2"] {
      XCTAssertLessThan(good.1.order.firstIndex(of: kind) ?? .max, enabled, kind)
    }
    XCTAssertNil(good.1.reach(0x0100, 0x1000, write: false))
  }

  func testDeviceReachesOnlyWhatItsDomainMaps() {
    var (machine, unit, m, r) = started()
    let a = VtdScalableDomain(id: 1, pasidBits: 0, unit: unit, memory: &m)!
    let b = VtdScalableDomain(id: 2, pasidBits: 0, unit: unit, memory: &m)!
    var first = a.bind(requester: 0x0100, deviceTlb: false, unit: unit, memory: &m)!
    var second = b.bind(requester: 0x0180, deviceTlb: false, unit: unit, memory: &m)!
    XCTAssertTrue(a.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .deviceWrite, memory: &m))
    XCTAssertTrue(a.mapPage(iova: 0x5000, frame: 0x9000_1000, access: .deviceRead, memory: &m))
    XCTAssertTrue(b.mapPage(iova: 0x4000, frame: 0xa000_0000, access: .both, memory: &m))
    // Exact permissions: a receive buffer is not readable by the device.
    XCTAssertEqual(machine.reach(0x0100, 0x4000, write: true), 0x9000_0000)
    XCTAssertNil(machine.reach(0x0100, 0x4000, write: false))
    XCTAssertEqual(machine.reach(0x0100, 0x5000, write: false), 0x9000_1000)
    XCTAssertNil(machine.reach(0x0100, 0x5000, write: true))
    XCTAssertEqual(machine.reach(0x0180, 0x4000, write: false), 0xa000_0000)
    XCTAssertNil(machine.reach(0x0180, 0x5000, write: false))
    for address: UInt64 in [0, 0x6000, 0x9000_0000, 1 << 39 | 0x4000, 1 << 47] {
      XCTAssertNil(machine.reach(0x0100, address, write: true))
    }
    for stranger: UInt16 in [0x0101, 0x0000, 0x0200, 0x0181, 0xffff] {
      XCTAssertNil(machine.reach(stranger, 0x4000, write: true))
    }
    XCTAssertNil(machine.reach(0x0100, 0x4000, write: true, pasid: 1), "PASIDs were not enabled")
    // Nothing is widened, replaced or mapped at an unusable address.
    XCTAssertFalse(a.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memory: &m))
    XCTAssertFalse(a.mapPage(iova: 0, frame: 0x9000_0000, access: .both, memory: &m))
    XCTAssertFalse(a.mapPage(iova: 1 << 39, frame: 0x9000_0000, access: .both, memory: &m))
    XCTAssertFalse(a.mapPage(iova: 0x7000, frame: 1 << 46, access: .both, memory: &m))
    XCTAssertFalse(a.mapPage(iova: 0x7000, frame: 0x9000_0800, access: .both, memory: &m))
    // An unmapped page is unreachable at once and reusable once drained.
    XCTAssertFalse(a.detach(iova: 0x4000, frame: 0x9000_1000, memory: &m))
    XCTAssertTrue(a.detach(iova: 0x4000, frame: 0x9000_0000, memory: &m))
    XCTAssertNil(machine.reach(0x0100, 0x4000, write: true))
    XCTAssertTrue(a.drainDetached(iova: 0x4000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(a.mapPage(iova: 0x4000, frame: 0x9000_2000, access: .both, memory: &m))
    XCTAssertEqual(machine.reach(0x0100, 0x4000, write: false), 0x9000_2000)
    XCTAssertTrue(first.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertNil(machine.reach(0x0100, 0x4000, write: false))
    XCTAssertEqual(machine.reach(0x0180, 0x4000, write: false), 0xa000_0000)
    XCTAssertTrue(second.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
  }

  func testNoRegrantAfterFailedInvalidation() {
    for selective in [true, false] {
      var (machine, unit, m, r) = started { if !selective { $0.cap &= ~(1 << 39) } }
      let d = VtdScalableDomain(id: 7, pasidBits: 0, unit: unit, memory: &m)!
      var binding = d.bind(requester: 0x0008, deviceTlb: false, unit: unit, memory: &m)!
      XCTAssertTrue(d.mapPage(iova: 0x8000, frame: 0x9000_0000, access: .both, memory: &m))
      XCTAssertFalse(d.drainDetached(iova: 0x8000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r), "still mapped")
      XCTAssertTrue(d.detach(iova: 0x8000, frame: 0x9000_0000, memory: &m))
      machine.stuck = true
      for _ in 0..<3 {
        XCTAssertFalse(d.drainDetached(iova: 0x8000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
        XCTAssertFalse(d.mapPage(iova: 0x8000, frame: 0x9000_3000, access: .both, memory: &m))
        XCTAssertNil(machine.reach(0x0008, 0x8000, write: false))
      }
      machine.stuck = false
      XCTAssertFalse(d.drainDetached(iova: 0x8000, frame: 0x9000_3000, unit: unit, memory: &m, registers: &r), "another frame")
      XCTAssertTrue(d.drainDetached(iova: 0x8000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(d.mapPage(iova: 0x8000, frame: 0x9000_3000, access: .both, memory: &m))
      XCTAssertEqual(machine.reach(0x0008, 0x8000, write: true), 0x9000_3000)
      XCTAssertTrue(binding.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    }
  }

  func testRequesterIsNotReassignedUntilEveryCacheIsRetired() {
    var (machine, unit, m, r) = started()
    let a = VtdScalableDomain(id: 1, pasidBits: 0, unit: unit, memory: &m)!
    let b = VtdScalableDomain(id: 2, pasidBits: 0, unit: unit, memory: &m)!
    var binding = a.bind(requester: 0x0310, deviceTlb: true, unit: unit, memory: &m)!
    XCTAssertTrue(refused(b.bind(requester: 0x0310, deviceTlb: false, unit: unit, memory: &m)))
    XCTAssertTrue(a.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memory: &m))
    XCTAssertFalse(binding.retire(requesterStoppedAndDrained: false, unit: unit, memory: &m, registers: &r))
    XCTAssertEqual(machine.reach(0x0310, 0x4000, write: true), 0x9000_0000)
    // The device never answers its cache invalidation.
    machine.deviceAnswers = false
    for _ in 0..<3 {
      XCTAssertFalse(binding.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
      XCTAssertNil(machine.reach(0x0310, 0x4000, write: true))
      XCTAssertTrue(refused(b.bind(requester: 0x0310, deviceTlb: false, unit: unit, memory: &m)))
    }
    machine.deviceAnswers = true
    XCTAssertTrue(binding.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(binding.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    var again = b.bind(requester: 0x0310, deviceTlb: false, unit: unit, memory: &m)!
    XCTAssertNil(machine.reach(0x0310, 0x4000, write: true), "the old domain leaked")
    XCTAssertTrue(again.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    // A stalled queue also keeps the requester quarantined.
    var third = a.bind(requester: 0x0310, deviceTlb: false, unit: unit, memory: &m)!
    machine.stuck = true
    XCTAssertFalse(third.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(refused(b.bind(requester: 0x0310, deviceTlb: false, unit: unit, memory: &m)))
    machine.stuck = false
    XCTAssertTrue(third.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
  }

  func testDeviceTlbIsOfferedOnlyWhenImplemented() {
    var (_, unit, m, r) = started { $0.ecap &= ~4 }
    let d = VtdScalableDomain(id: 1, pasidBits: 0, unit: unit, memory: &m)!
    XCTAssertTrue(refused(d.bind(requester: 1, deviceTlb: true, unit: unit, memory: &m)))
    XCTAssertFalse(unit.invalidateDeviceCache(requester: 1, address: 0, span: 52, registers: &r, memory: &m))
    var (_, capable, m2, r2) = started()
    XCTAssertTrue(capable.invalidateDeviceCache(requester: 1, address: 0x4000, span: 2, registers: &r2, memory: &m2))
    XCTAssertFalse(capable.invalidateDeviceCache(requester: 1, address: 0x5000, span: 2, registers: &r2, memory: &m2), "misaligned")
    XCTAssertFalse(capable.invalidateDeviceCache(requester: 1, pasid: 0, address: 0, span: 52, registers: &r2, memory: &m2))
  }

  func testProcessContextLifecycle() {
    var (machine, unit, m, r) = started()
    let d = VtdScalableDomain(id: 3, pasidBits: 20, unit: unit, memory: &m)!
    let other = VtdScalableDomain(id: 4, pasidBits: 20, unit: unit, memory: &m)!
    var binding = d.bind(requester: 0x0500, deviceTlb: false, unit: unit, memory: &m)!
    var neighbour = other.bind(requester: 0x0501, deviceTlb: false, unit: unit, memory: &m)!
    let va: UInt64 = 0x7f12_3456_7000
    let tables = VtdProcessTables(
      table: machine.processTables(va, 0xb000_0000, writable: false), fiveLevel: false)
    let pasid: UInt32 = 0x4321
    XCTAssertFalse(d.installContext(pasid: 0, tables: tables, unit: unit, memory: &m))
    XCTAssertFalse(d.installContext(pasid: 1 << d.pasidBits, tables: tables, unit: unit, memory: &m))
    XCTAssertTrue(d.installContext(pasid: pasid, tables: tables, unit: unit, memory: &m))
    XCTAssertFalse(d.installContext(pasid: pasid, tables: tables, unit: unit, memory: &m), "occupied")
    // The device reaches the process's pages with the process's permissions,
    // only through that PASID and only from the bound group.
    XCTAssertEqual(machine.reach(0x0500, va, write: false, pasid: pasid), 0xb000_0000)
    XCTAssertNil(machine.reach(0x0500, va, write: true, pasid: pasid))
    XCTAssertNil(machine.reach(0x0500, va, write: false, pasid: pasid + 1))
    XCTAssertNil(machine.reach(0x0500, va, write: false))
    XCTAssertNil(machine.reach(0x0501, va, write: false, pasid: pasid))
    XCTAssertTrue(d.invalidateContextPage(pasid: pasid, address: va, unit: unit, memory: &m, registers: &r))
    XCTAssertFalse(d.invalidateContextPage(pasid: pasid + 1, address: va, unit: unit, memory: &m, registers: &r))
    // Retirement: detached at once, reusable only after invalidation.
    XCTAssertFalse(d.invalidateContext(pasid: pasid, unit: unit, memory: &m, registers: &r), "still live")
    XCTAssertFalse(d.releaseContext(pasid: pasid, memory: &m), "still live")
    XCTAssertTrue(d.detachContext(pasid: pasid, memory: &m))
    XCTAssertTrue(d.detachContext(pasid: pasid, memory: &m))
    XCTAssertNil(machine.reach(0x0500, va, write: false, pasid: pasid))
    XCTAssertFalse(d.installContext(pasid: pasid, tables: tables, unit: unit, memory: &m), "quarantined")
    machine.stuck = true
    XCTAssertFalse(d.invalidateContext(pasid: pasid, unit: unit, memory: &m, registers: &r))
    XCTAssertFalse(d.installContext(pasid: pasid, tables: tables, unit: unit, memory: &m))
    machine.stuck = false
    XCTAssertTrue(d.invalidateContext(pasid: pasid, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(d.releaseContext(pasid: pasid, memory: &m))
    XCTAssertFalse(d.detachContext(pasid: pasid, memory: &m), "nothing bound")
    XCTAssertTrue(d.installContext(pasid: pasid, tables: tables, unit: unit, memory: &m))
    XCTAssertEqual(machine.reach(0x0500, va, write: false, pasid: pasid), 0xb000_0000)
    XCTAssertTrue(d.detachContext(pasid: pasid, memory: &m))
    XCTAssertTrue(d.invalidateContext(pasid: pasid, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(d.releaseContext(pasid: pasid, memory: &m))
    XCTAssertTrue(binding.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(neighbour.retire(requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))
    // Without first-level translation there is no shared addressing, and
    // five-level process tables need a unit that walks them.
    var (plain, basic, m2, _) = started { $0.ecap &= ~(1 << 47) }
    let e = VtdScalableDomain(id: 1, pasidBits: 20, unit: basic, memory: &m2)!
    XCTAssertEqual(e.pasidBits, 0)
    XCTAssertFalse(e.installContext(pasid: 1, tables: tables, unit: basic, memory: &m2))
    _ = plain
    var (_, four, m3, _) = started { $0.cap &= ~(1 << 60) }
    let f = VtdScalableDomain(id: 1, pasidBits: 20, unit: four, memory: &m3)!
    XCTAssertFalse(
      f.installContext(pasid: 1, tables: VtdProcessTables(table: tables.table, fiveLevel: true), unit: four, memory: &m3))
  }

  func testFaultsAreConsumedOnceAndLossIsReported() {
    var (machine, unit, _, r) = started()
    XCTAssertEqual(unit.nextFault(registers: &r), .empty)
    func record(_ index: UInt32, requester: UInt32, pasid: UInt32? = nil, read: Bool, address: UInt64) {
      let at = 0x200 + index * 16
      machine.r64[at] = address
      machine.r32[at + 8] = requester | (pasid == nil ? 0 : 1 << 31)
      machine.r32[at + 12] = 1 << 31 | (read ? 1 << 30 : 0) | (pasid ?? 0) << 8 | 5
    }
    record(1, requester: 0x0310, read: false, address: 0xdead_0000)
    record(2, requester: 0x0408, pasid: 9, read: true, address: 0x7000)
    guard case .fault(let first, lost: false) = unit.nextFault(registers: &r),
      case .fault(let second, lost: false) = unit.nextFault(registers: &r)
    else { return XCTFail() }
    XCTAssertEqual(first.requester, 0x0310)
    XCTAssertNil(first.pasid)
    XCTAssertEqual(first.address, 0xdead_0000)
    XCTAssertTrue(first.write)
    XCTAssertEqual(second.requester, 0x0408)
    XCTAssertEqual(second.pasid, 9)
    XCTAssertEqual(second.address, 0x7000)
    XCTAssertFalse(second.write)
    XCTAssertEqual(unit.nextFault(registers: &r), .empty)
    // Dropped records are reported once, with or without a surviving record.
    machine.latched |= 1
    XCTAssertEqual(unit.nextFault(registers: &r), .lost)
    XCTAssertEqual(unit.nextFault(registers: &r), .empty)
    machine.latched |= 1
    record(0, requester: 1, read: true, address: 0x1000)
    guard case .fault(_, lost: true) = unit.nextFault(registers: &r) else { return XCTFail() }
    XCTAssertEqual(unit.nextFault(registers: &r), .empty)
  }

  func testRejectedDescriptorIsNeutralizedAndQueueRecovers() {
    var (machine, unit, m, r) = started()
    let d = VtdScalableDomain(id: 1, pasidBits: 0, unit: unit, memory: &m)!
    XCTAssertTrue(d.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memory: &m))
    XCTAssertTrue(d.detach(iova: 0x4000, frame: 0x9000_0000, memory: &m))
    machine.rejectNext = true
    XCTAssertFalse(d.drainDetached(iova: 0x4000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
    XCTAssertFalse(d.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memory: &m))
    XCTAssertTrue(d.drainDetached(iova: 0x4000, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
    XCTAssertTrue(d.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memory: &m))
    // The queue keeps working across many more batches than it has slots.
    for i in 0..<UInt64(500) {
      let iova = 0x10_0000 + i * 4096
      XCTAssertTrue(d.mapPage(iova: iova, frame: 0x9000_0000, access: .both, memory: &m))
      XCTAssertTrue(d.detach(iova: iova, frame: 0x9000_0000, memory: &m))
      XCTAssertTrue(d.drainDetached(iova: iova, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
    }
  }

  func testMapAndDrainStayFlatAsTheDomainGrows() {
    var (_, unit, m, r) = started()
    let d = VtdScalableDomain(id: 1, pasidBits: 0, unit: unit, memory: &m)!
    func cycle(_ base: UInt64, _ count: UInt64) -> UInt64 {
      let clock = ContinuousClock()
      let start = clock.now
      for i in 0..<count {
        let iova = base + i * 4096
        XCTAssertTrue(d.mapPage(iova: iova, frame: 0x1_0000_0000, access: .both, memory: &m))
        XCTAssertTrue(d.detach(iova: iova, frame: 0x1_0000_0000, memory: &m))
        XCTAssertTrue(d.drainDetached(iova: iova, frame: 0x1_0000_0000, unit: unit, memory: &m, registers: &r))
      }
      let e = clock.now - start
      return UInt64(e.components.seconds) * 1_000_000_000 + UInt64(e.components.attoseconds / 1_000_000_000)
    }
    _ = cycle(0x1000_0000, 2000)
    let small = cycle(0x1000_0000, 2000)
    for i in 0..<UInt64(100_000) {
      XCTAssertTrue(d.mapPage(iova: 0x10_0000_0000 + i * 4096, frame: 0x1_0000_0000, access: .both, memory: &m))
    }
    let large = cycle(0x1000_0000, 2000)
    print("vt-d scalable map/drain benchmark: \(small) ns empty, \(large) ns beside 100,000 mappings")
    XCTAssertLessThan(large, small * 4 + 5_000_000)
  }
}

extension VtdScalableTests {
  func testServesTheKernelDmaPathAsATranslation() {
    let (machine, unit, m, r) = started()
    var translation = VtdScalableTranslation(unit: unit, registers: r, memory: m)
    checkDmaTranslation(&translation, requesters: (0x0310, 0x0318), exactDirections: true) {
      machine.reach(UInt16($0), $1, write: $2)
    }
    // A requester wider than a source identifier names no device.
    let domain = translation.makeDomain(id: 3)!
    switch translation.bind(domain, requester: 1 << 16, deviceCache: false) {
    case .none: break
    case .some: XCTFail("bound a requester outside the bus")
    }
  }
}
