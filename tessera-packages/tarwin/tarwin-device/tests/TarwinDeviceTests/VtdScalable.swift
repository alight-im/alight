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
  var pageResponses: [(low: UInt64, high: UInt64)] = []
  var pageEvents: [(address: UInt64, data: UInt32)] = []
  var invalidationDescriptors: [(low: UInt64, high: UInt64)] = []
  private var pendingDevice = false
  /// Section 7.5 edge behavior: one event is latched only when neither PPR
  /// nor PRO was already pending. An unmasked pending event is emitted as it
  /// becomes unmasked and hardware clears its interrupt-pending bit.
  private func pageEvent(statusBefore: UInt32) {
    guard statusBefore & 3 == 0 else { return }
    r32[0xe0, default: 0] |= 1 << 30
    guard r32[0xe0, default: 0] & 1 << 31 == 0 else { return }
    r32[0xe0, default: 0] &= ~UInt32(1 << 30)
    pageEvents.append((
      address: UInt64(r32[0xec, default: 0]) << 32 | UInt64(r32[0xe8, default: 0]),
      data: r32[0xe4, default: 0]))
  }

  /// Hardware-observable injection of one page-service record into the PRQ.
  /// The model implements the ring's one-empty-slot fullness rule: when a
  /// producer would catch the consumer, the record is dropped and PRO is
  /// raised rather than overwriting live evidence.
  func submitPageRequest(low: UInt64, high: UInt64) {
    let base = r64[0xd0, default: 0] & ~UInt64(4095)
    let head = r64[0xc0, default: 0] / 32
    let tail = r64[0xc8, default: 0] / 32
    let next = (tail + 1) % 128
    let before = r32[0xdc, default: 0]
    guard next != head else {
      r32[0xdc, default: 0] |= 2
      pageEvent(statusBefore: before)
      return
    }
    let slot = base + tail * 32
    words[slot] = low
    words[slot + 8] = high
    words[slot + 16] = 0
    words[slot + 24] = 0
    r64[0xc8] = next * 32
    r32[0xdc, default: 0] |= 1
    pageEvent(statusBefore: before)
  }
  func process() {
    guard !stuck, state & (1 << 26) != 0, latched & 0x70 == 0 else { return }
    let queue = r64[0x90, default: 0] & ~UInt64(4095)
    let tail = r64[0x88, default: 0] >> 5
    while head != tail {
      let slot = queue + head * 32
      let low = words[slot, default: 0], high = words[slot + 8, default: 0]
      invalidationDescriptors.append((low: low, high: high))
      let kind = low & 15
      let legal =
        words[slot + 16, default: 0] == 0 && words[slot + 24, default: 0] == 0
        && [1, 2, 3, 5, 6, 7, 8, 9].contains(kind)
      if !legal || (rejectNext && kind != 5) {
        rejectNext = false
        latched |= 1 << 4
        return
      }
      head = (head + 1) % 128
      switch kind {
      case 3, 8: pendingDevice = !deviceAnswers
      case 9: pageResponses.append((low: low, high: high))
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
    case 0xdc: m.r32[o, default: 0] &= ~v
    case 0xe0:
      // Only the mask bit is writable. Clearing it while interrupt-pending
      // evidence is set emits the message and hardware clears that bit.
      let before = m.r32[o, default: 0]
      m.r32[o] = (before & 1 << 30) | (v & 1 << 31)
      if before & 1 << 30 != 0, v & 1 << 31 == 0 {
        m.r32[o, default: 0] &= ~UInt32(1 << 30)
        m.pageEvents.append((
          address: UInt64(m.r32[0xec, default: 0]) << 32 | UInt64(m.r32[0xe8, default: 0]),
          data: m.r32[0xe4, default: 0]))
      }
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
    XCTAssertFalse(a.mapPage(iova: 0x4000, frame: 0x9000_2000, access: .both, memory: &m))
    XCTAssertTrue(a.releaseDetached(iova: 0x4000, frame: 0x9000_0000, memory: &m))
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
      XCTAssertFalse(d.mapPage(iova: 0x8000, frame: 0x9000_3000, access: .both, memory: &m))
      XCTAssertTrue(d.releaseDetached(iova: 0x8000, frame: 0x9000_0000, memory: &m))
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
    XCTAssertFalse(
      d.releaseContext(pasid: pasid, memory: &m),
      "a vacant PASID carries no detached-context marker to release again")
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
    XCTAssertTrue(d.releaseDetached(iova: 0x4000, frame: 0x9000_0000, memory: &m))
    XCTAssertTrue(d.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memory: &m))
    // The queue keeps working across many more batches than it has slots.
    for i in 0..<UInt64(500) {
      let iova = 0x10_0000 + i * 4096
      XCTAssertTrue(d.mapPage(iova: iova, frame: 0x9000_0000, access: .both, memory: &m))
      XCTAssertTrue(d.detach(iova: iova, frame: 0x9000_0000, memory: &m))
      XCTAssertTrue(d.drainDetached(iova: iova, frame: 0x9000_0000, unit: unit, memory: &m, registers: &r))
      XCTAssertTrue(d.releaseDetached(iova: iova, frame: 0x9000_0000, memory: &m))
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
        XCTAssertTrue(d.releaseDetached(iova: iova, frame: 0x1_0000_0000, memory: &m))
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

extension VtdScalableTests {
  private func pageLow(
    type: UInt64 = 1, pasidPresent: Bool = true, device: UInt16 = 0x2300,
    pasid: UInt32 = 1, execute: Bool = false, privileged: Bool = false,
    extra: UInt64 = 0
  ) -> UInt64 {
    type | (pasidPresent ? 1 << 8 : 0) | UInt64(device) << 16 | UInt64(pasid) << 32
      | (execute ? 1 << 52 : 0) | (privileged ? 1 << 53 : 0) | extra
  }

  private func pageHigh(
    read: Bool = true, write: Bool = false, execute: Bool = false, last: Bool = true,
    tag: UInt16 = 5, address: UInt64 = 0x4000
  ) -> UInt64 {
    address | (read ? 1 : 0) | (write ? 2 : 0) | (last ? 4 : 0) | UInt64(tag) << 3
  }

  private func contextLow(_ machine: Machine, _ requester: UInt16) -> UInt64 {
    let root = machine.r64[0x20, default: 0] & ~UInt64(4095)
    let function = UInt64(requester & 255)
    let re = machine.words[root + UInt64(requester >> 8) * 16 + (function >= 128 ? 8 : 0), default: 0]
    let ce = (re & ~UInt64(4095)) + (function & 127) * 32
    return machine.words[ce, default: 0]
  }

  func testPageRequestQueueStartsExactlyAndBindingRequiresExplicitOptIn() {
    var (machine, unit, m, r) = started()
    XCTAssertTrue(unit.pageRequests)
    XCTAssertTrue(unit.servicesPageRequests)
    XCTAssertEqual(machine.r64[0xc0], 0)
    XCTAssertEqual(machine.r64[0xc8], 0)
    let base = machine.r64[0xd0, default: 0]
    XCTAssertNotEqual(base, 0)
    XCTAssertEqual(base & 4095, 0)
    XCTAssertTrue(machine.owned.contains(base))
    XCTAssertEqual(machine.r32[0xdc, default: 0], 0)

    let withoutPasids = VtdScalableDomain(id: 1, pasidBits: 0, unit: unit, memory: &m)!
    XCTAssertTrue(refused(withoutPasids.bind(
      requester: 0x0500, deviceTlb: false, pageRequests: true, unit: unit, memory: &m)))
    let pasidDomain = VtdScalableDomain(id: 2, pasidBits: 4, unit: unit, memory: &m)!
    var binding = pasidDomain.bind(
      requester: 0x0500, deviceTlb: false, pageRequests: true, unit: unit, memory: &m)!
    XCTAssertNotEqual(contextLow(machine, 0x0500) & (1 << 4), 0)
    XCTAssertTrue(binding.retire(
      requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))

    var plain = pasidDomain.bind(
      requester: 0x0501, deviceTlb: false, pageRequests: false, unit: unit, memory: &m)!
    XCTAssertEqual(contextLow(machine, 0x0501) & (1 << 4), 0)
    XCTAssertTrue(plain.retire(
      requesterStoppedAndDrained: true, unit: unit, memory: &m, registers: &r))

    let noPrq = Machine()
    noPrq.ecap &= ~(1 << 29)
    var noPrqMemory = Memory(m: noPrq), noPrqRegisters = Registers(m: noPrq)
    let noPrqUnit = VtdScalableUnit(
      registerBytes: 0x1000, physicalBits: 46, registers: &noPrqRegisters,
      memory: &noPrqMemory)!
    XCTAssertFalse(noPrqUnit.pageRequests)
    XCTAssertFalse(noPrqUnit.servicesPageRequests)
    XCTAssertTrue(noPrqUnit.start(
      allRequestersBlocked: true, registers: &noPrqRegisters, memory: &noPrqMemory))

    let short = Machine()
    var shortMemory = Memory(m: short), shortRegisters = Registers(m: short)
    XCTAssertNil(VtdScalableUnit(
      registerBytes: 0xe8, physicalBits: 46, registers: &shortRegisters, memory: &shortMemory))

    let active = Machine()
    var activeMemory = Memory(m: active), activeRegisters = Registers(m: active)
    let activeUnit = VtdScalableUnit(
      registerBytes: 0x1000, physicalBits: 46, registers: &activeRegisters,
      memory: &activeMemory)!
    active.r32[0xdc] = 1
    XCTAssertFalse(activeUnit.start(
      allRequestersBlocked: true, registers: &activeRegisters, memory: &activeMemory))
  }

  func testPageRequestHardwareDrainUsesFenceInvalidationsAndDrainWait() {
    var (machine, unit, memory, registers) = started()
    XCTAssertFalse(unit.drainPageRequests(
      domain: 3, requester: 0x2300, pasid: 0, deviceTlb: true,
      registers: &registers, memory: &memory))
    XCTAssertTrue(unit.drainPageRequests(
      domain: 3, requester: 0x2300, pasid: 7, deviceTlb: true,
      registers: &registers, memory: &memory))

    let flushed = machine.invalidationDescriptors.suffix(4).map { $0 }
    XCTAssertEqual(flushed.map { $0.low & 15 }, [5, 6, 8, 5])
    XCTAssertEqual(flushed[0].low & (1 << 5 | 1 << 6 | 1 << 7), 1 << 6)
    XCTAssertEqual(flushed[1].low & (7 << 4), 2 << 4)
    XCTAssertEqual((flushed[1].low >> 16) & 0xffff, 3)
    XCTAssertEqual((flushed[1].low >> 32) & 0xfffff, 7)
    XCTAssertEqual((flushed[2].low >> 16) & 0xffff, 0x2300)
    XCTAssertEqual((flushed[2].low >> 32) & 0xfffff, 7)
    XCTAssertEqual(flushed[2].high & 1 << 11, 1 << 11)
    XCTAssertEqual(flushed[3].low & (1 << 5 | 1 << 6 | 1 << 7), 1 << 5 | 1 << 7)

    machine.invalidationDescriptors.removeAll()
    XCTAssertTrue(unit.drainPageRequests(
      domain: 3, requester: 0x2300, pasid: 7, deviceTlb: false,
      registers: &registers, memory: &memory))
    XCTAssertEqual(machine.invalidationDescriptors.map { $0.low & 15 }, [5, 6, 5])

    machine.deviceAnswers = false
    XCTAssertFalse(unit.drainPageRequests(
      domain: 3, requester: 0x2300, pasid: 7, deviceTlb: true,
      registers: &registers, memory: &memory))
  }

  func testPageRequestInterruptMessageIsMaskedProgrammedAndEdgeGenerated() {
    var (machine, unit, memory, registers) = started()
    XCTAssertEqual(machine.r32[0xe0, default: 0], 1 << 31)

    let address: UInt64 = 0x1_fee0_0010
    XCTAssertFalse(unit.programPageRequestInterrupt(
      address: address | 2, data: 0x41, registers: &registers))
    XCTAssertTrue(unit.programPageRequestInterrupt(
      address: address, data: 0x41, registers: &registers))
    XCTAssertEqual(machine.r32[0xe4, default: 0], 0x41)
    XCTAssertEqual(machine.r32[0xe8, default: 0], UInt32(truncatingIfNeeded: address))
    XCTAssertEqual(machine.r32[0xec, default: 0], 1)
    XCTAssertEqual(machine.r32[0xe0, default: 0], 1 << 31)

    machine.submitPageRequest(low: pageLow(), high: pageHigh(tag: 7))
    XCTAssertEqual(machine.r32[0xe0, default: 0], 1 << 31 | 1 << 30)
    XCTAssertEqual(machine.pageEvents.count, 0)
    XCTAssertTrue(unit.unmaskPageRequestInterrupt(registers: &registers))
    XCTAssertEqual(machine.pageEvents.count, 1)
    XCTAssertEqual(machine.pageEvents[0].address, address)
    XCTAssertEqual(machine.pageEvents[0].data, 0x41)
    XCTAssertEqual(machine.r32[0xe0, default: 0] & (1 << 31 | 1 << 30), 0)

    XCTAssertTrue(unit.acknowledgePageRequestInterrupt(registers: &registers))
    _ = unit.nextPageRequest(page: 4096, registers: &registers, memory: &memory)
    machine.submitPageRequest(low: pageLow(), high: pageHigh(tag: 8))
    XCTAssertEqual(machine.pageEvents.count, 2)
    XCTAssertEqual(machine.pageEvents[1].address, address)
    XCTAssertEqual(machine.pageEvents[1].data, 0x41)

    XCTAssertTrue(unit.maskPageRequestInterrupt(registers: &registers))
    machine.r32[0xe0, default: 0] |= 1
    XCTAssertFalse(unit.maskPageRequestInterrupt(registers: &registers))
    XCTAssertFalse(unit.programPageRequestInterrupt(
      address: address, data: 0x41, registers: &registers))
    XCTAssertFalse(unit.unmaskPageRequestInterrupt(registers: &registers))
  }

  func testPageRequestIsParsedConsumedExactlyOnceAndInterruptAcknowledged() {
    var (machine, unit, memory, registers) = started()
    machine.submitPageRequest(
      low: pageLow(device: 0x2301, pasid: 7, execute: true),
      high: pageHigh(read: true, write: true, execute: true, last: true, tag: 0x101, address: 0x8000))
    XCTAssertNotEqual(machine.r32[0xdc, default: 0] & 1, 0)
    XCTAssertTrue(unit.acknowledgePageRequestInterrupt(registers: &registers))
    XCTAssertEqual(machine.r32[0xdc, default: 0] & 1, 0)

    guard case .request(let request, lost: false) = unit.nextPageRequest(
      page: 4096, registers: &registers, memory: &memory)
    else { return XCTFail("valid page request refused") }
    XCTAssertEqual(request.device, 0x2301)
    XCTAssertEqual(request.pasid, 7)
    XCTAssertEqual(request.address, 0x8000)
    XCTAssertEqual(request.access, [.read, .write, .execute])
    XCTAssertTrue(request.last)
    XCTAssertEqual(request.tag, 0x101)
    XCTAssertEqual(machine.r64[0xc0], 32)
    XCTAssertEqual(unit.nextPageRequest(page: 4096, registers: &registers, memory: &memory), .empty)
    let base = machine.r64[0xd0, default: 0]
    for offset: UInt64 in [0, 8, 16, 24] {
      XCTAssertEqual(machine.words[base + offset, default: 0], 0)
    }
  }

  func testMalformedPageRequestsHaveExactDefectsAndStopMarkersAreNotAnswered() {
    var (machine, unit, memory, registers) = started { $0.ecap = ($0.ecap & ~(31 << 35)) | 3 << 35 }
    func pollDefect(_ low: UInt64, _ high: UInt64) -> VtdPageRequestDefect? {
      machine.submitPageRequest(low: low, high: high)
      switch unit.nextPageRequest(page: 4096, registers: &registers, memory: &memory) {
      case .invalid(let invalid, lost: false): return invalid.defect
      case .stopMarker(lost: false): return nil
      default: XCTFail("unexpected page-request poll"); return nil
      }
    }
    XCTAssertEqual(pollDefect(pageLow(type: 0), pageHigh()), .unsupportedType)
    XCTAssertEqual(pollDefect(pageLow(extra: 1 << 9), pageHigh()), .reservedFormat)
    XCTAssertEqual(pollDefect(pageLow(pasidPresent: false), pageHigh()), .missingPasid)
    XCTAssertEqual(pollDefect(pageLow(pasid: 0), pageHigh()), .pasidZero)
    XCTAssertEqual(pollDefect(pageLow(pasid: 16), pageHigh()), .pasidTooWide)
    XCTAssertEqual(
      pollDefect(pageLow(), pageHigh(read: false, last: false)), .noAccess)
    XCTAssertNil(pollDefect(pageLow(), pageHigh(read: false, last: true)), "stop marker")
    XCTAssertEqual(pollDefect(pageLow(privileged: true), pageHigh()), .privilegedRequest)
    XCTAssertEqual(
      pollDefect(pageLow(), pageHigh(address: 1 << 56)), .nonCanonicalAddress)
    machine.submitPageRequest(low: pageLow(), high: pageHigh(address: 0x5000))
    guard case .invalid(let misaligned, lost: false) = unit.nextPageRequest(
      page: 8192, registers: &registers, memory: &memory)
    else { return XCTFail("large-granule misalignment accepted") }
    XCTAssertEqual(misaligned.defect, .misalignedAddress)
  }

  func testPageGroupResponseEncodingAndFailureOfMalformedIdentity() {
    var (machine, unit, memory, registers) = started()
    XCTAssertEqual(unit.completePageRequest(
      device: 0x2301, pasid: 0x12345, tag: 0x101, status: .success, token: 1,
      registers: &registers, memory: &memory), .complete)
    XCTAssertEqual(machine.pageResponses.count, 1)
    let response = machine.pageResponses[0]
    XCTAssertEqual(
      response.low,
      9 | 1 << 4 | UInt64(0x2301) << 16 | UInt64(0x12345) << 32)
    XCTAssertEqual(response.high, UInt64(0x101) << 3)

    XCTAssertEqual(unit.completePageRequest(
      device: 0x2301, pasid: 0, pasidPresent: false, tag: 2, status: .failure, token: 2,
      registers: &registers, memory: &memory), .complete)
    XCTAssertEqual(machine.pageResponses.count, 2)
    XCTAssertEqual(machine.pageResponses[1].low & (1 << 4), 0)
    XCTAssertEqual((machine.pageResponses[1].low >> 12) & 0xf, 15)
    XCTAssertEqual(unit.completePageRequest(
      device: 0x2301, pasid: 0, pasidPresent: false, tag: 2, status: .success, token: 3,
      registers: &registers, memory: &memory), .refused)
    XCTAssertEqual(unit.completePageRequest(
      device: 0x2301, pasid: 1 << 20, tag: 2, status: .failure, token: 4,
      registers: &registers, memory: &memory), .refused)
    XCTAssertEqual(unit.completePageRequest(
      device: 0x2301, pasid: 1, tag: 0x200, status: .failure, token: 5,
      registers: &registers, memory: &memory), .refused)

    machine.submitPageRequest(low: pageLow(type: 0), high: pageHigh(tag: 9))
    guard case .invalid(let unsupported, lost: false) = unit.nextPageRequest(
      page: 4096, registers: &registers, memory: &memory)
    else { return XCTFail("unsupported type was accepted") }
    XCTAssertEqual(
      unit.failPageRequest(unsupported, token: 6, registers: &registers, memory: &memory), .refused)
    XCTAssertEqual(machine.pageResponses.count, 2, "unknown record type was answered")

    machine.submitPageRequest(low: pageLow(device: 0x2302, pasid: 0), high: pageHigh(tag: 4))
    guard case .invalid(let malformed, lost: false) = unit.nextPageRequest(
      page: 4096, registers: &registers, memory: &memory)
    else { return XCTFail("malformed request was accepted") }
    XCTAssertEqual(
      unit.failPageRequest(malformed, token: 7, registers: &registers, memory: &memory), .complete)
    XCTAssertEqual(machine.pageResponses.count, 3)
    XCTAssertEqual((machine.pageResponses[2].low >> 16) & 0xffff, 0x2302)
    XCTAssertEqual((machine.pageResponses[2].low >> 12) & 0xf, 15)
    XCTAssertEqual(machine.pageResponses[2].high, UInt64(4) << 3)
  }

  func testPageRequestOverflowIsExplicitAndRestartsOnlyAfterDrain() {
    var (machine, unit, memory, registers) = started()
    for index: UInt16 in 0..<128 {
      machine.submitPageRequest(
        low: pageLow(pasid: 7), high: pageHigh(tag: index & 0x1ff, address: 0x4000))
    }
    XCTAssertNotEqual(machine.r32[0xdc, default: 0] & 2, 0)
    var present = 0
    var terminal: VtdPageRequestPoll?
    while terminal == nil {
      let poll = unit.nextPageRequest(page: 4096, registers: &registers, memory: &memory)
      if case .request(_, lost: true) = poll {
        present += 1
      } else {
        terminal = poll
      }
    }
    XCTAssertEqual(present, 127)
    XCTAssertEqual(terminal, .lost)
    XCTAssertEqual(machine.r32[0xdc, default: 0] & 2, 0)
    machine.submitPageRequest(low: pageLow(pasid: 7), high: pageHigh(tag: 9, address: 0x4000))
    guard case .request(_, lost: false) = unit.nextPageRequest(
      page: 4096, registers: &registers, memory: &memory)
    else { return XCTFail("restarted queue did not accept a fresh request") }
  }
}

final class VtdPageRequestServiceTests: XCTestCase {
  private let device: UInt16 = 0x2300

  private func started() -> (Machine, VtdScalableUnit, Memory, Registers) {
    let machine = Machine()
    var memory = Memory(m: machine), registers = Registers(m: machine)
    let unit = VtdScalableUnit(
      registerBytes: 0x1000, physicalBits: 46, registers: &registers, memory: &memory)!
    XCTAssertTrue(unit.start(allRequestersBlocked: true, registers: &registers, memory: &memory))
    return (machine, unit, memory, registers)
  }

  private func offer(
    _ machine: Machine, pasid: UInt32, tag: UInt16, last: Bool,
    address: UInt64, device: UInt16? = nil, read: Bool = true, write: Bool = false
  ) {
    machine.submitPageRequest(
      low: 1 | 1 << 8 | UInt64(device ?? self.device) << 16 | UInt64(pasid) << 32,
      high: address | (read ? 1 : 0) | (write ? 2 : 0) | (last ? 4 : 0) | UInt64(tag) << 3)
  }

  private func domain(processes: [UInt64]) -> SvaDomain {
    guard var domain = SvaDomain(group: 9, capacity: 8) else { fatalError("domain construction") }
    for process in processes {
      guard case .success = bindTestProcess(&domain, process: process, attach: { _ in true })
      else { fatalError("test binding was not admitted") }
    }
    return domain
  }

  func testInterleavedGroupsAreServicedInRingOrderAndAnsweredAtEachLastRecord() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100, 200])
    offer(machine, pasid: 1, tag: 5, last: false, address: 0x4000)
    offer(machine, pasid: 2, tag: 7, last: true, address: 0x8000)
    offer(machine, pasid: 1, tag: 5, last: true, address: 0x5000)
    var service = VtdPageRequestService()
    var faults: [SvaFaultServiceRequest] = []

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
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
    // The evidence carries the binding's stable device-node identity rather
    // than the hardware requester, and the exact PASID that faulted.
    XCTAssertEqual(faults.map(\.device), [1, 1, 1])
    XCTAssertEqual(faults.map(\.requester), [UInt32(device), UInt32(device), UInt32(device)])
    XCTAssertEqual(faults.map(\.pasid), [1, 2, 1])
    XCTAssertEqual(machine.pageResponses.map { UInt16(($0.high >> 3) & 0x1ff) }, [7, 5])
    XCTAssertEqual(machine.pageResponses.map { ($0.low >> 12) & 0xf }, [0, 0])
    XCTAssertEqual(machine.pageResponses.map { ($0.low >> 16) & 0xffff }, [UInt64(device), UInt64(device)])
  }

  func testForeignRequesterFaultCarriesTheBindingsStableDeviceIdentity() {
    // Two functions share the isolation group's PASID namespace: a fault
    // raised by another function's requester still belongs to the binding
    // the PASID names. The evidence carries the lease's stable device node
    // for memory authentication and the exact hardware requester for
    // diagnostics.
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    offer(machine, pasid: 1, tag: 5, last: true, address: 0x4000, device: 0x2301)
    var service = VtdPageRequestService()
    var faults: [SvaFaultServiceRequest] = []

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { fault in
      faults.append(fault)
      return true
    }

    XCTAssertEqual(batch.servicedPages, 1)
    XCTAssertEqual(faults.count, 1)
    XCTAssertEqual(faults.first?.device, 1)
    XCTAssertEqual(faults.first?.requester, 0x2301)
    XCTAssertEqual(faults.first?.pasid, 1)
    XCTAssertEqual(faults.first?.process, 100)
    XCTAssertEqual(machine.pageResponses.count, 1)
  }

  func testUnboundPasidIsNeverFaultServicedAndTheCompleteGroupIsInvalid() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    offer(machine, pasid: 6, tag: 3, last: false, address: 0x4000)
    offer(machine, pasid: 6, tag: 3, last: true, address: 0x5000)
    var service = VtdPageRequestService()
    var serviceCalls = 0

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      serviceCalls += 1
      return true
    }

    XCTAssertEqual(batch.consumedRecords, 2)
    XCTAssertEqual(batch.servicedPages, 0)
    XCTAssertEqual(batch.answeredGroups, 1)
    XCTAssertEqual(serviceCalls, 0)
    XCTAssertEqual(machine.pageResponses.count, 1)
    XCTAssertEqual((machine.pageResponses[0].high >> 3) & 0x1ff, 3)
    XCTAssertEqual((machine.pageResponses[0].low >> 12) & 0xf, 1)
  }

  func testFaultServiceFailureSkipsLaterPagesOfThatGroupAndAnswersFailureOnce() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    offer(machine, pasid: 1, tag: 8, last: false, address: 0x4000)
    offer(machine, pasid: 1, tag: 8, last: false, address: 0x5000)
    offer(machine, pasid: 1, tag: 8, last: true, address: 0x6000)
    var service = VtdPageRequestService()
    var serviceCalls = 0

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      serviceCalls += 1
      return false
    }

    XCTAssertEqual(batch.servicedPages, 1)
    XCTAssertEqual(batch.answeredGroups, 1)
    XCTAssertEqual(machine.pageResponses.count, 1)
    XCTAssertEqual((machine.pageResponses[0].low >> 12) & 0xf, 15)
  }

  func testSameTagOnDistinctPasidsAndDevicesDoesNotShareGroupState() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100, 200])
    offer(machine, pasid: 1, tag: 4, last: true, address: 0x4000, device: 0x2300)
    offer(machine, pasid: 2, tag: 4, last: true, address: 0x5000, device: 0x2300)
    offer(machine, pasid: 1, tag: 4, last: true, address: 0x6000, device: 0x2301)
    var service = VtdPageRequestService()

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }

    XCTAssertEqual(batch.answeredGroups, 3)
    XCTAssertEqual(machine.pageResponses.count, 3)
    XCTAssertEqual(
      Set(machine.pageResponses.map { ($0.low >> 16) & 0xffff }), [0x2300, 0x2301])
    XCTAssertEqual(
      Set(machine.pageResponses.map { ($0.low >> 32) & 0xfffff }), [1, 2])
  }

  func testMalformedRecordPoisonsItsGroupAndUnsupportedTypeIsNotAnswered() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    machine.submitPageRequest(
      low: 1 | 1 << 8 | UInt64(device) << 16 | UInt64(1) << 32,
      high: 0x4000 | 1 | UInt64(6) << 3)
    machine.submitPageRequest(
      low: 1 | 1 << 8 | 1 << 9 | UInt64(device) << 16 | UInt64(1) << 32,
      high: 0x5000 | 1 | UInt64(6) << 3)
    machine.submitPageRequest(
      low: 1 | 1 << 8 | UInt64(device) << 16 | UInt64(1) << 32,
      high: 0x6000 | 1 | 4 | UInt64(6) << 3)
    var service = VtdPageRequestService()
    var pages: [UInt64] = []

    let batch = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { request in
      pages.append(request.address)
      return true
    }

    XCTAssertEqual(batch.malformedRecords, 1)
    XCTAssertEqual(pages, [0x4000])
    XCTAssertEqual(machine.pageResponses.count, 1)
    XCTAssertEqual((machine.pageResponses[0].low >> 12) & 0xf, 15)
    XCTAssertEqual((machine.pageResponses[0].high >> 3) & 0x1ff, 6)
  }

  func testUncertainResponseIsRetriedWithExactIdentityBeforeNewAnswers() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    offer(machine, pasid: 1, tag: 2, last: true, address: 0x4000)
    machine.stuck = true
    var service = VtdPageRequestService()

    let first = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertTrue(first.responsesPending)
    XCTAssertEqual(first.answeredGroups, 0)
    XCTAssertEqual(service.openGroupCount, 1)
    XCTAssertTrue(machine.pageResponses.isEmpty)
    XCTAssertTrue(service.unresolvedRequests(device: device, pasid: 1, pasidPresent: true))
    XCTAssertFalse(service.unresolvedRequests(device: device, pasid: 1, pasidPresent: false))
    XCTAssertFalse(service.unresolvedRequests(device: device, pasid: 2, pasidPresent: true))
    XCTAssertFalse(service.unresolvedRequests(device: 0x2301, pasid: 1, pasidPresent: true))

    machine.stuck = false
    offer(machine, pasid: 1, tag: 3, last: true, address: 0x5000)
    let second = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertEqual(second.answeredGroups, 2)
    XCTAssertFalse(second.responsesPending)
    XCTAssertEqual(machine.pageResponses.count, 2)
    XCTAssertEqual(machine.pageResponses.map { UInt16(($0.high >> 3) & 0x1ff) }, [2, 3])
    XCTAssertFalse(service.unresolvedRequests(device: device, pasid: 1, pasidPresent: true))
  }

  func testUnresolvedResponseStopsRingConsumptionAndNeverDuplicates() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    offer(machine, pasid: 1, tag: 2, last: true, address: 0x4000)
    offer(machine, pasid: 1, tag: 2, last: true, address: 0x5000)
    machine.stuck = true
    var service = VtdPageRequestService()
    var serviceCalls = 0

    let first = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      serviceCalls += 1
      return true
    }
    XCTAssertEqual(first.consumedRecords, 1)
    XCTAssertEqual(first.conflictingRecords, 0)
    XCTAssertTrue(first.responsesPending)
    XCTAssertEqual(machine.pageResponses.count, 0)
    XCTAssertEqual(serviceCalls, 1)

    machine.stuck = false
    let second = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in
      serviceCalls += 1
      return true
    }
    XCTAssertEqual(second.answeredGroups, 2)
    XCTAssertFalse(second.responsesPending)
    XCTAssertEqual(serviceCalls, 2)
    XCTAssertEqual(machine.pageResponses.count, 2)
    XCTAssertEqual(machine.pageResponses.map { UInt16(($0.high >> 3) & 0x1ff) }, [2, 2])
    XCTAssertEqual(service.openGroupCount, 0)
  }

  func testOverflowFailsEveryStillCollectingGroupAfterTheRingDrains() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100])
    offer(machine, pasid: 1, tag: 7, last: false, address: 0x6000)
    var service = VtdPageRequestService()
    _ = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertEqual(service.openGroupCount, 1)
    machine.r32[0xdc, default: 0] |= 2

    let loss = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertTrue(loss.lostRequests)
    XCTAssertEqual(machine.pageResponses.count, 1)
    XCTAssertEqual((machine.pageResponses[0].low >> 12) & 0xf, 15)
    XCTAssertEqual((machine.pageResponses[0].high >> 3) & 0x1ff, 7)
    XCTAssertEqual(service.openGroupCount, 0)
  }

  /// Opening, extending and closing almost every service slot exercises the
  /// fixed open-addressed index across insertion, successful lookup and
  /// deletion. Exact identities and response order must survive the full
  /// table rather than degrading into first-match group state.
  func testIndexedGroupsAtCapacityRemainExact() {
    var (machine, unit, memory, registers) = started()
    let domain = domain(processes: [100, 101, 102, 103, 104, 105, 106, 107])
    for index in 0..<127 {
      offer(
        machine, pasid: UInt32(index % 8 + 1), tag: UInt16(index), last: false,
        address: UInt64(0x4000 + index * 0x1000))
    }
    var service = VtdPageRequestService()

    let opened = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertEqual(opened.consumedRecords, 127)
    XCTAssertEqual(opened.servicedPages, 127)
    XCTAssertEqual(opened.answeredGroups, 0)
    XCTAssertEqual(service.openGroupCount, 127)

    for index in 0..<127 {
      offer(
        machine, pasid: UInt32(index % 8 + 1), tag: UInt16(index), last: true,
        address: UInt64(0x100_0000 + index * 0x1000))
    }
    let closed = service.drain(
      unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
    ) { _ in true }
    XCTAssertEqual(closed.consumedRecords, 127)
    XCTAssertEqual(closed.servicedPages, 127)
    XCTAssertEqual(closed.answeredGroups, 127)
    XCTAssertEqual(service.openGroupCount, 0)
    XCTAssertEqual(
      machine.pageResponses.map { UInt16(($0.high >> 3) & 0x1ff) },
      (0..<127).map { UInt16($0) })
    XCTAssertEqual(machine.pageResponses.map { ($0.low >> 12) & 0xf }, [UInt64](repeating: 0, count: 127))
    for index in [0, 63, 126] {
      XCTAssertFalse(service.unresolvedRequests(
        device: device, pasid: UInt32(index % 8 + 1), pasidPresent: true))
    }
  }

  /// PASID retirement probes are part of the removal path. Their cost is
  /// bounded by fixed service storage and must not become dependent on how
  /// many unrelated devices or groups fill that storage.
  func testUnresolvedRequestProbeStaysFlatAtCapacity() {
    func measure(_ groups: Int) -> UInt64 {
      var (machine, unit, memory, registers) = started()
      let domain = domain(processes: [100, 101, 102, 103, 104, 105, 106, 107])
      for index in 0..<groups {
        offer(
          machine, pasid: UInt32(index % 8 + 1), tag: UInt16(index), last: false,
          address: UInt64(0x4000 + index * 0x1000))
      }
      var service = VtdPageRequestService()
      _ = service.drain(
        unit: unit, domain: domain, page: 4096, registers: &registers, memory: &memory
      ) { _ in true }
      guard service.openGroupCount == groups else {
        XCTFail("service did not retain the requested population")
        return .max
      }
      let clock = ContinuousClock()
      var best = UInt64.max
      for _ in 0..<3 {
        let start = clock.now
        for probe in 0..<4_000 {
          let pasid = UInt32(probe % 8 + 1)
          if !service.unresolvedRequests(device: device, pasid: pasid, pasidPresent: true) {
            preconditionFailure("live group was not reported unresolved")
          }
          if service.unresolvedRequests(device: device, pasid: pasid, pasidPresent: false) {
            preconditionFailure("PASID-absent identity aliased a live group")
          }
        }
        let elapsed = clock.now - start
        let nanos = UInt64(elapsed.components.seconds) * 1_000_000_000
          + UInt64(elapsed.components.attoseconds / 1_000_000_000)
        best = min(best, nanos)
      }
      return best
    }
    let eight = measure(8)
    let full = measure(127)
    print("vt-d page-request unresolved probe benchmark: \(eight) ns at 8 groups, \(full) ns at 127")
    XCTAssertLessThan(full, eight * 4 + 1_000_000)
  }
}
