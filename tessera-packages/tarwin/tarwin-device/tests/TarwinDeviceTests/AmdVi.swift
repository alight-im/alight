import Foundation
import TarwinDevice
import XCTest

/// An independent model of the unit: registers, command processing, event
/// logging and the architectural device table → I/O page table walk a
/// device transaction takes, including the unit's own caches.
private final class Machine {
  var words: [UInt64: UInt64] = [:], owned: Set<UInt64> = [], next: UInt64 = 0x10_0000
  var features: UInt64 = 1 << 6
  var reg: [UInt32: UInt64] = [:]
  var control: UInt64 = 0, status: UInt64 = 0
  var stuck = false, deviceAnswers = true, rejectNext = false
  var order: [String] = []
  /// What the unit has cached: device entries and leaf translations.
  var cachedEntries: [UInt16: (UInt64, UInt64)] = [:]
  var cachedPages: [UInt64: UInt64] = [:]  // domain << 48 | page → leaf
  var deviceCache: [UInt64: UInt64] = [:]  // device << 48 | page → leaf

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
      let op = low >> 60
      if ![1, 2, 3, 4, 8].contains(op) || (rejectNext && op != 1) {
        rejectNext = false
        status &= ~16
        log(5 << 60, queue + head)
        return
      }
      switch op {
      case 1:
        if low & 1 != 0 { words[low & 0x000f_ffff_ffff_fff8] = high }
      case 2: cachedEntries[UInt16(truncatingIfNeeded: low)] = nil
      case 3:
        let domain = (low >> 32) & 0xffff
        if high & 1 != 0 {
          cachedPages = cachedPages.filter { $0.key >> 48 != domain }
        } else {
          cachedPages[domain << 48 | high >> 12] = nil
        }
      case 4:
        let device = low & 0xffff
        if deviceAnswers {
          if high & 1 != 0 && high | 0xfff == 0x7fff_ffff_ffff_ffff {
            deviceCache = deviceCache.filter { $0.key >> 48 != device }
          } else {
            // The lowest clear bit at or above bit 12 is the size.
            var span: UInt64 = 0
            if high & 1 != 0 { while high >> (12 + span) & 1 == 1 { span += 1 }; span += 1 }
            let first = ((high >> 12) >> span) << span
            for page in first..<first + (1 << span) { deviceCache[device << 48 | page] = nil }
          }
        } else {
          log(7 << 60 | device, high)
        }
      default:
        cachedEntries = [:]
        cachedPages = [:]
      }
      order.append("c\(op)")
      reg[0x2000] = (head + 16) % 4096
    }
  }
  /// What `device` reaches at `address`, if anything; logs what the unit
  /// would log. translationRequest fills the device's own cache.
  func reach(_ device: UInt16, _ address: UInt64, write: Bool, ats: Bool = false) -> UInt64? {
    if let cached = deviceCache[UInt64(device) << 48 | address >> 12] {
      return permitted(cached, write) ? (cached & 0x000f_ffff_ffff_f000) | address & 4095 : nil
    }
    // A disabled unit forwards everything untranslated.
    guard control & 1 != 0 else { return address }
    let base = reg[0x00, default: 0]
    let table = base & 0x000f_ffff_ffff_f000, bytes = ((base & 0x1ff) + 1) * 4096
    guard UInt64(device) * 32 < bytes else { return nil }
    let entry =
      cachedEntries[device]
      ?? (words[table + UInt64(device) * 32, default: 0],
        words[table + UInt64(device) * 32 + 8, default: 0])
    cachedEntries[device] = entry
    let (first, second) = entry
    // Not valid, or translation not valid: untranslated.
    guard first & 1 != 0, first & 2 != 0 else { return address }
    let domain = second & 0xffff
    func fault(_ flags: UInt64) -> UInt64? {
      log(2 << 60 | domain << 32 | flags | (write ? 1 << 53 : 0) | UInt64(device), address)
      return nil
    }
    if ats && second & (1 << 32) == 0 {
      log(8 << 60 | UInt64(device), address)
      return nil
    }
    var level = (first >> 9) & 7
    guard level != 0 else {
      // No table: the entry's own permissions decide.
      return permitted(first, write) ? address : fault(1 << 54)
    }
    guard address >> (12 + 9 * level) == 0 else { return fault(0) }
    var leaf = cachedPages[domain << 48 | address >> 12]
    if leaf == nil {
      var pointer = first & 0x000f_ffff_ffff_f000
      var read = first & (1 << 61) != 0, written = first & (1 << 62) != 0
      while true {
        let e = words[pointer + ((address >> (12 + 9 * (level - 1))) & 511) * 8, default: 0]
        guard e & 1 != 0 else { return fault(0) }
        read = read && e & (1 << 61) != 0
        written = written && e & (1 << 62) != 0
        let below = (e >> 9) & 7
        if below == 0 {
          guard level == 1 else { return fault(1 << 55) }
          leaf = e & ~(3 << 61) | (read ? 1 << 61 : 0) | (written ? 1 << 62 : 0)
          break
        }
        guard below == level - 1 else { return fault(1 << 55) }
        pointer = e & 0x000f_ffff_ffff_f000
        level = below
      }
      cachedPages[domain << 48 | address >> 12] = leaf
    }
    guard let leaf, permitted(leaf, write) else { return fault(1 << 52 | 1 << 54) }
    if ats { deviceCache[UInt64(device) << 48 | address >> 12] = leaf }
    return (leaf & 0x000f_ffff_ffff_f000) | address & 4095
  }
  private func permitted(_ entry: UInt64, _ write: Bool) -> Bool {
    entry & (write ? 1 << 62 : 1 << 61) != 0
  }
}
private struct Memory: AmdViMemory {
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
    case 0x2008:
      m.order.append("tail")
      m.reg[o] = v
    default: m.reg[o] = v
    }
    m.process()
  }
  func expired() -> Bool { true }
}

private func refused(_ binding: consuming AmdViBinding?) -> Bool {
  switch consume binding {
  case .some(let b):
    _ = consume b
    return false
  case .none: return true
  }
}

final class AmdViTests: XCTestCase {
  private func started(deviceBits: UInt8 = 16, ats: Bool = true, _ change: (Machine) -> Void = { _ in })
    -> (Machine, AmdViUnit, Memory, Registers)
  {
    let m = Machine()
    change(m)
    var memory = Memory(m: m), registers = Registers(m: m)
    let unit = AmdViUnit(
      registerBytes: 0x4000, deviceBits: deviceBits, ats: ats, registers: &registers,
      memory: &memory)!
    XCTAssertTrue(unit.start(allDevicesBlocked: true, registers: &registers, memory: &memory))
    return (m, unit, memory, registers)
  }

  func testUnitRefusesUnsupportedHardware() {
    func probe(_ change: (Machine) -> Void, bytes: UInt32 = 0x4000, devices: UInt8 = 16) -> Bool {
      let m = Machine()
      change(m)
      var memory = Memory(m: m), registers = Registers(m: m)
      return AmdViUnit(
        registerBytes: bytes, deviceBits: devices, ats: false, registers: &registers,
        memory: &memory) != nil
    }
    XCTAssertTrue(probe { _ in })
    XCTAssertFalse(probe { $0.features = 0 }, "cannot invalidate everything")
    XCTAssertFalse(probe { $0.features = .max }, "absent unit")
    XCTAssertFalse(probe { $0.features |= 3 << 10 }, "undefined table depth")
    XCTAssertFalse(probe({ _ in }, bytes: 0x2000), "short register window")
    XCTAssertFalse(probe({ _ in }, devices: 17))
    XCTAssertFalse(probe({ _ in }, devices: 0))
  }

  func testStartNeverTakesOverAnActiveUnitAndBlocksEveryDeviceFirst() {
    func attempt(blocked: Bool = true, _ change: (Machine) -> Void) -> (Bool, Machine) {
      let m = Machine()
      change(m)
      var memory = Memory(m: m), registers = Registers(m: m)
      let unit = AmdViUnit(
        registerBytes: 0x4000, deviceBits: 8, ats: false, registers: &registers, memory: &memory)!
      return (unit.start(allDevicesBlocked: blocked, registers: &registers, memory: &memory), m)
    }
    XCTAssertFalse(attempt(blocked: false) { _ in }.0)
    XCTAssertFalse(attempt { $0.control = 1 }.0, "firmware left the unit translating")
    XCTAssertFalse(attempt { $0.control = 1 << 12 }.0)
    XCTAssertFalse(attempt { $0.control = 1 << 16 }.0, "guest translation enabled")
    XCTAssertFalse(attempt { $0.stuck = true }.0, "commands never complete")
    let (ok, m) = attempt { $0.control = 1 << 10 }
    XCTAssertTrue(ok)
    XCTAssertEqual(m.control & (1 << 10), 1 << 10, "firmware's bus settings are kept")
    // Once enabled, no device reaches anything, in or beyond the table.
    for device: UInt16 in [0, 1, 0x80, 0xff, 0x100, 0xffff] {
      XCTAssertNil(m.reach(device, 0x5000, write: false), "device \(device)")
      XCTAssertNil(m.reach(device, 0x5000, write: true), "device \(device)")
    }
    XCTAssertEqual(m.order.last, "c1", "start ends by invalidating everything and waiting")
    XCTAssertTrue(m.order.contains("c8"))
  }

  func testDeviceReachesOnlyWhatItsDomainMaps() {
    var (m, unit, memory, registers) = started()
    let domain = AmdViDomain(id: 7, memory: &memory)!
    let other = AmdViDomain(id: 8, memory: &memory)!
    if let zero = AmdViDomain(id: 0, memory: &memory) {
      _ = consume zero
      XCTFail("domain 0 is the blocked one")
    }
    XCTAssertTrue(domain.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .deviceRead, memory: &memory))
    XCTAssertTrue(domain.mapPage(iova: 0x5000, frame: 0x9000_1000, access: .deviceWrite, memory: &memory))
    XCTAssertTrue(
      domain.mapPage(iova: 0x40_0000_0000 - 4096, frame: 0x9000_2000, access: .both, memory: &memory))
    XCTAssertTrue(other.mapPage(iova: 0x4000, frame: 0xa000_0000, access: .both, memory: &memory))
    // Refused: remap, unaligned, zero, beyond the input range, bad frames.
    XCTAssertFalse(domain.mapPage(iova: 0x4000, frame: 0x9000_3000, access: .both, memory: &memory))
    XCTAssertFalse(domain.mapPage(iova: 0x4800, frame: 0x9000_3000, access: .both, memory: &memory))
    XCTAssertFalse(domain.mapPage(iova: 0, frame: 0x9000_3000, access: .both, memory: &memory))
    XCTAssertFalse(domain.mapPage(iova: 1 << 39, frame: 0x9000_3000, access: .both, memory: &memory))
    XCTAssertFalse(domain.mapPage(iova: 0x6000, frame: 0x9000_3001, access: .both, memory: &memory))
    XCTAssertFalse(domain.mapPage(iova: 0x6000, frame: 1 << 52, access: .both, memory: &memory))

    XCTAssertNil(m.reach(0x0310, 0x4000, write: false))
    var binding = domain.bind(device: 0x0310, ats: false, unit: unit, memory: &memory)!
    XCTAssertTrue(refused(domain.bind(device: 0x0310, ats: false, unit: unit, memory: &memory)))
    XCTAssertTrue(refused(other.bind(device: 0x0310, ats: false, unit: unit, memory: &memory)))
    // The unit still holds the blocked entry until activation.
    XCTAssertNil(m.reach(0x0310, 0x4000, write: false))
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertEqual(m.reach(0x0310, 0x4abc, write: false), 0x9000_0abc)
    XCTAssertNil(m.reach(0x0310, 0x4000, write: true), "read-only for the device")
    XCTAssertEqual(m.reach(0x0310, 0x5000, write: true), 0x9000_1000)
    XCTAssertNil(m.reach(0x0310, 0x5000, write: false), "write-only for the device")
    XCTAssertEqual(m.reach(0x0310, 0x40_0000_0000 - 4096, write: true), 0x9000_2000)
    XCTAssertNil(m.reach(0x0310, 0x6000, write: false))
    XCTAssertNil(m.reach(0x0310, 0x40_0000_0000, write: false))
    XCTAssertNil(m.reach(0x0311, 0x4000, write: false), "a neighbouring function")

    var second = other.bind(device: 0x0318, ats: false, unit: unit, memory: &memory)!
    XCTAssertTrue(second.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertEqual(m.reach(0x0318, 0x4000, write: true), 0xa000_0000)
    XCTAssertEqual(m.reach(0x0310, 0x4000, write: false), 0x9000_0000)
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(
      second.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  func testNoRegrantAfterFailedInvalidation() {
    var (m, unit, memory, registers) = started()
    let domain = AmdViDomain(id: 3, memory: &memory)!
    var binding = domain.bind(device: 9, ats: false, unit: unit, memory: &memory)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(domain.mapPage(iova: 0x7000, frame: 0x8000_0000, access: .both, memory: &memory))
    XCTAssertEqual(m.reach(9, 0x7000, write: true), 0x8000_0000)
    XCTAssertFalse(domain.detach(iova: 0x7000, frame: 0x8000_1000, memory: &memory), "wrong frame")
    XCTAssertTrue(domain.detach(iova: 0x7000, frame: 0x8000_0000, memory: &memory))
    // The unit's cache still translates until the invalidation completes.
    XCTAssertEqual(m.reach(9, 0x7000, write: true), 0x8000_0000)
    m.stuck = true
    XCTAssertFalse(
      domain.drainDetached(iova: 0x7000, frame: 0x8000_0000, unit: unit, memory: &memory, registers: &registers))
    XCTAssertFalse(
      domain.mapPage(iova: 0x7000, frame: 0x8000_2000, access: .both, memory: &memory),
      "the address stays quarantined")
    m.stuck = false
    XCTAssertTrue(
      domain.drainDetached(iova: 0x7000, frame: 0x8000_0000, unit: unit, memory: &memory, registers: &registers))
    XCTAssertNil(m.reach(9, 0x7000, write: false))
    XCTAssertTrue(domain.mapPage(iova: 0x7000, frame: 0x8000_2000, access: .both, memory: &memory))
    XCTAssertEqual(m.reach(9, 0x7000, write: false), 0x8000_2000)
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  func testDeviceIsNotReassignedUntilEveryCacheIsRetired() {
    var (m, unit, memory, registers) = started()
    let domain = AmdViDomain(id: 4, memory: &memory)!
    let next = AmdViDomain(id: 5, memory: &memory)!
    XCTAssertTrue(domain.mapPage(iova: 0x3000, frame: 0x7000_0000, access: .both, memory: &memory))
    var binding = domain.bind(device: 0x20, ats: true, unit: unit, memory: &memory)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertEqual(m.reach(0x20, 0x3000, write: true, ats: true), 0x7000_0000)

    XCTAssertFalse(
      binding.retire(deviceStoppedAndDrained: false, unit: unit, memory: &memory, registers: &registers))
    XCTAssertEqual(m.reach(0x20, 0x3000, write: true), 0x7000_0000)
    // The device does not answer its cache invalidation: the unit times
    // the command out and completes it, which must not count as success.
    m.deviceAnswers = false
    XCTAssertFalse(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(refused(next.bind(device: 0x20, ats: false, unit: unit, memory: &memory)))
    guard case .fault(let fault, lost: false) = unit.nextFault(registers: &registers, memory: &memory)
    else { return XCTFail("the timeout is reported") }
    XCTAssertEqual(fault.kind, .unresponsive)
    XCTAssertEqual(fault.device, 0x20)
    m.deviceAnswers = true
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers),
      "retirement is idempotent")
    XCTAssertNil(m.reach(0x20, 0x3000, write: true), "neither the unit nor the device kept it")
    var again = next.bind(device: 0x20, ats: false, unit: unit, memory: &memory)!
    XCTAssertTrue(again.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertNil(m.reach(0x20, 0x3000, write: true), "the old domain is unreachable")
    XCTAssertNil(m.reach(0x20, 0x3000, write: false, ats: true), "translation requests are refused")
    XCTAssertTrue(
      again.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))

    // A unit that does not forward translation-cache traffic offers none.
    var (_, plain, plainMemory, _) = started(ats: false)
    let plainDomain = AmdViDomain(id: 1, memory: &plainMemory)!
    XCTAssertTrue(refused(plainDomain.bind(device: 1, ats: true, unit: plain, memory: &plainMemory)))
  }

  func testDeviceCacheInvalidationCoversExactlyTheSpan() {
    var (m, unit, memory, registers) = started()
    let domain = AmdViDomain(id: 6, memory: &memory)!
    var binding = domain.bind(device: 5, ats: true, unit: unit, memory: &memory)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    for page: UInt64 in 0x10..<0x20 {
      XCTAssertTrue(
        domain.mapPage(iova: page << 12, frame: 0x6000_0000 + page << 12, access: .both, memory: &memory))
      XCTAssertNotNil(m.reach(5, page << 12, write: true, ats: true))
    }
    func cached() -> [UInt64] { m.deviceCache.keys.map { $0 & 0xffff_ffff }.sorted() }
    XCTAssertTrue(
      unit.invalidateDeviceCache(device: 5, address: 0x14000, span: 2, registers: &registers, memory: &memory))
    XCTAssertEqual(cached(), Array(0x10..<0x14) + Array(0x18..<0x20))
    XCTAssertTrue(
      unit.invalidateDeviceCache(device: 5, address: 0x1f000, span: 0, registers: &registers, memory: &memory))
    XCTAssertEqual(cached(), Array(0x10..<0x14) + Array(0x18..<0x1f))
    XCTAssertFalse(
      unit.invalidateDeviceCache(device: 5, address: 0x15000, span: 2, registers: &registers, memory: &memory),
      "misaligned for its span")
    XCTAssertTrue(
      unit.invalidateDeviceCache(device: 5, address: 0, span: 52, registers: &registers, memory: &memory))
    XCTAssertEqual(cached(), [])
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  func testFaultsAreClassifiedConsumedOnceAndLossIsReported() {
    var (m, unit, memory, registers) = started()
    let domain = AmdViDomain(id: 2, memory: &memory)!
    var binding = domain.bind(device: 0x40, ats: false, unit: unit, memory: &memory)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertEqual(unit.nextFault(registers: &registers, memory: &memory), .empty)

    XCTAssertNil(m.reach(0x40, 0xdead_0000, write: true))
    XCTAssertNil(m.reach(0x41, 0xbeef_0000, write: false))
    XCTAssertNil(m.reach(0x40, 0x1000, write: false, ats: true))
    m.log(4 << 60 | 0x40, 0x1234)
    func next() -> AmdViFaultPoll { unit.nextFault(registers: &registers, memory: &memory) }
    XCTAssertEqual(
      next(),
      .fault(
        AmdViFault(kind: .outsideDomain, code: 2, device: 0x40, address: 0xdead_0000, write: true),
        lost: false))
    XCTAssertEqual(
      next(),
      .fault(
        AmdViFault(kind: .unassigned, code: 2, device: 0x41, address: 0xbeef_0000, write: false),
        lost: false))
    XCTAssertEqual(
      next(),
      .fault(
        AmdViFault(kind: .invalidRequest, code: 8, device: 0x40, address: 0, write: false),
        lost: false))
    XCTAssertEqual(
      next(),
      .fault(AmdViFault(kind: .integrity, code: 4, device: 0x40, address: 0, write: false), lost: false),
      "a table error is never blamed on the driver's address")
    XCTAssertEqual(next(), .empty)

    // Flood the log: loss is reported, logging resumes afterwards.
    for i in 0..<400 { XCTAssertNil(m.reach(0x40, 0x10_0000 + UInt64(i) << 12, write: false)) }
    var seen = 0, lost = false
    loop: while true {
      switch next() {
      case .fault(_, let dropped):
        seen += 1
        lost = lost || dropped
      case .lost:
        lost = true
        break loop
      case .empty: break loop
      case .invalid: return XCTFail("invalid log state")
      }
    }
    XCTAssertTrue(lost)
    XCTAssertLessThan(seen, 400)
    XCTAssertEqual(next(), .empty)
    XCTAssertNil(m.reach(0x40, 0x9999_0000, write: false))
    guard case .fault(let fault, lost: false) = next() else { return XCTFail("logging resumed") }
    XCTAssertEqual(fault.address, 0x9999_0000)

    m.reg[0x2010] = 0x1008
    XCTAssertEqual(next(), .invalid)
    m.reg[0x2010] = m.reg[0x2018]
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  func testStoppedCommandBufferFailsTheBatchAndRecovers() {
    var (m, unit, memory, registers) = started()
    let domain = AmdViDomain(id: 2, memory: &memory)!
    var binding = domain.bind(device: 3, ats: false, unit: unit, memory: &memory)!
    m.rejectNext = true
    XCTAssertFalse(binding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertNil(m.reach(3, 0x1000, write: false))
    // The failed batch is dropped and the buffer restarted; the retry runs.
    XCTAssertEqual(m.status & 16, 16, "command processing was restarted")
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    guard case .fault(let fault, lost: false) = unit.nextFault(registers: &registers, memory: &memory)
    else { return XCTFail("the illegal command is logged") }
    XCTAssertEqual(fault.kind, .integrity)
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  func testLateCompletionOfATimedOutBatchIsNotMistakenForTheNext() {
    var (m, unit, memory, registers) = started()
    let domain = AmdViDomain(id: 2, memory: &memory)!
    XCTAssertTrue(domain.mapPage(iova: 0x1000, frame: 0x5000_0000, access: .both, memory: &memory))
    XCTAssertTrue(domain.mapPage(iova: 0x2000, frame: 0x5000_1000, access: .both, memory: &memory))
    var binding = domain.bind(device: 3, ats: false, unit: unit, memory: &memory)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertNotNil(m.reach(3, 0x1000, write: false))
    XCTAssertNotNil(m.reach(3, 0x2000, write: false))
    XCTAssertTrue(domain.detach(iova: 0x1000, frame: 0x5000_0000, memory: &memory))
    XCTAssertTrue(domain.detach(iova: 0x2000, frame: 0x5000_1000, memory: &memory))
    m.stuck = true
    XCTAssertFalse(
      domain.drainDetached(iova: 0x1000, frame: 0x5000_0000, unit: unit, memory: &memory, registers: &registers))
    // Still stuck: a second batch is not queued behind the unfinished one.
    let queued = m.reg[0x2008]
    XCTAssertFalse(
      domain.drainDetached(iova: 0x2000, frame: 0x5000_1000, unit: unit, memory: &memory, registers: &registers))
    XCTAssertEqual(m.reg[0x2008], queued)
    XCTAssertNotNil(m.reach(3, 0x2000, write: false), "the unit still caches it")
    m.stuck = false
    XCTAssertTrue(
      domain.drainDetached(iova: 0x2000, frame: 0x5000_1000, unit: unit, memory: &memory, registers: &registers))
    XCTAssertNil(m.reach(3, 0x2000, write: false))
    XCTAssertTrue(
      domain.drainDetached(iova: 0x1000, frame: 0x5000_0000, unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// Mapping and synchronous unmapping cost the table depth, not the
  /// number of pages already mapped in the domain.
  func testMapAndDrainStayFlatAsTheDomainGrows() {
    var (_, unit, memory, registers) = started()
    let domain = AmdViDomain(id: 9, memory: &memory)!
    func cycle(_ base: UInt64, _ count: UInt64) -> UInt64 {
      let start = Self.nanoseconds()
      for i in 0..<count {
        let iova = base + i << 12, frame = 0x1_0000_0000 + i << 12
        XCTAssertTrue(domain.mapPage(iova: iova, frame: frame, access: .both, memory: &memory))
        XCTAssertTrue(domain.detach(iova: iova, frame: frame, memory: &memory))
        XCTAssertTrue(
          domain.drainDetached(iova: iova, frame: frame, unit: unit, memory: &memory, registers: &registers))
      }
      return Self.nanoseconds() - start
    }
    let small = cycle(0x1000_0000, 2_000)
    for i: UInt64 in 0..<60_000 {
      XCTAssertTrue(
        domain.mapPage(iova: 0x10_0000_0000 + i << 12, frame: 0x2_0000_0000 + i << 12, access: .both, memory: &memory))
    }
    let large = cycle(0x2000_0000, 2_000)
    print("amd-vi map/drain benchmark: \(small) ns empty, \(large) ns with 60000 mapped")
    XCTAssertLessThanOrEqual(large, small * 3 + 5_000_000, "cost grew with the mapped population")
  }
}
