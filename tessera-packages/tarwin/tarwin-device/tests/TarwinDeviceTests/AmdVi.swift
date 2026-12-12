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
  /// Translations by PASID: [domain or device, PASID, page] → frame and
  /// rights (bit 1 writable, bit 2 user); [domain, PASID] → table root.
  var cachedGuest: [[UInt64]: UInt64] = [:]
  var cachedContexts: [[UInt64]: UInt64] = [:]
  var deviceGuestCache: [[UInt64]: UInt64] = [:]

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
        if high & 4 != 0 {
          // By PASID: host translations of the domain are untouched.
          let pasid = low & 0xf_ffff
          if high & 1 != 0 {
            cachedGuest = cachedGuest.filter { $0.key[0] != domain || $0.key[1] != pasid }
            cachedContexts[[domain, pasid]] = nil
          } else {
            cachedGuest[[domain, pasid, high >> 12]] = nil
          }
        } else if high & 1 != 0 {
          cachedPages = cachedPages.filter { $0.key >> 48 != domain }
        } else {
          cachedPages[domain << 48 | high >> 12] = nil
        }
      case 4:
        let device = low & 0xffff
        if deviceAnswers, high & 4 != 0 {
          // A device drops only the named PASID's translations.
          let pasid = ((low >> 16) & 0xff) << 8 | (low >> 48) & 0xff
          let all = high & 1 != 0 && high | 0xfff == 0x7fff_ffff_ffff_ffff
          var span: UInt64 = 0
          if high & 1 != 0 && !all { while high >> (12 + span) & 1 == 1 { span += 1 }; span += 1 }
          let first = ((high >> 12) >> span) << span
          deviceGuestCache = deviceGuestCache.filter {
            $0.key[0] != device || $0.key[1] != pasid
              || !(all || ($0.key[2] >= first && $0.key[2] < first + (1 << span)))
          }
        } else if deviceAnswers {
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
        cachedGuest = [:]
        cachedContexts = [:]
      }
      order.append("c\(op)")
      reg[0x2000] = (head + 16) % 4096
    }
  }
  /// What `device` reaches at `address`, if anything; logs what the unit
  /// would log. translationRequest fills the device's own cache.
  func reach(
    _ device: UInt16, _ address: UInt64, write: Bool, ats: Bool = false, pasid: UInt32? = nil,
    privileged: Bool = false
  ) -> UInt64? {
    if let pasid {
      if let cached = deviceGuestCache[[UInt64(device), UInt64(pasid), address >> 12]] {
        guard !write || cached & 2 != 0, privileged || cached & 4 != 0 else { return nil }
        return (cached & 0x000f_ffff_ffff_f000) | address & 4095
      }
    } else if let cached = deviceCache[UInt64(device) << 48 | address >> 12] {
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
    if first & (1 << 55) != 0 {
      // Translation by PASID; without one, PASID 0 when the entry says so.
      guard control & (1 << 16) != 0 else { return fault(1 << 55) }
      if let tag = pasid ?? (first & (1 << 54) != 0 ? 0 : nil) {
        return guest(
          device, first, second, UInt64(tag), address, write: write, privileged: privileged,
          cache: ats ? (pasid != nil ? 2 : 1) : 0)
      }
    } else if pasid != nil {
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
  /// PASID table, then the processor-format tables it names, then the
  /// device entry's own permissions (these entries have no host table).
  private func guest(
    _ device: UInt16, _ first: UInt64, _ second: UInt64, _ pasid: UInt64, _ address: UInt64,
    write: Bool, privileged: Bool, cache: Int
  ) -> UInt64? {
    let domain = second & 0xffff
    func fault(_ flags: UInt64) -> UInt64? {
      log(
        2 << 60 | 1 << 48 | (pasid & 0xffff) << 32 | (pasid >> 16) << 16 | flags
          | (write ? 1 << 53 : 0) | UInt64(device), address)
      return nil
    }
    precondition((first >> 9) & 7 == 0, "nested host tables are not modelled")
    guard permitted(first, write) else { return fault(1 << 54) }
    var leaf = cachedGuest[[domain, pasid, address >> 12]]
    if leaf == nil {
      var root = cachedContexts[[domain, pasid]]
      if root == nil {
        var level = (first >> 56) & 3
        guard pasid >> (9 * (level + 1)) == 0 else { return fault(0) }
        var table =
          ((first >> 58) & 7) << 12 | ((second >> 16) & 0xffff) << 15
          | ((second >> 43) & 0x1f_ffff) << 31
        while true {
          let e = words[table + ((pasid >> (9 * level)) & 511) * 8, default: 0]
          guard e & 1 != 0 else { return fault(0) }
          table = e & 0x000f_ffff_ffff_f000
          if level == 0 { break }
          level -= 1
        }
        root = table
        cachedContexts[[domain, pasid]] = table
      }
      // Canonical 48-bit address, four levels.
      guard address >> 47 == 0 || address >> 47 == 0x1ffff else { return fault(0) }
      var table = root!, rights: UInt64 = 6
      for shift: UInt64 in [39, 30, 21, 12] {
        let e = words[table + ((address >> shift) & 511) * 8, default: 0]
        guard e & 1 != 0 else { return fault(0) }
        rights &= e
        table = e & 0x000f_ffff_ffff_f000
      }
      leaf = table | rights
      cachedGuest[[domain, pasid, address >> 12]] = leaf
    }
    guard let leaf, !write || leaf & 2 != 0, privileged || leaf & 4 != 0 else {
      return fault(1 << 52 | 1 << 54)
    }
    if cache == 1 { deviceCache[UInt64(device) << 48 | address >> 12] = leaf & ~(3 << 61) | (leaf & 2 != 0 ? 3 << 61 : 1 << 61) }
    if cache == 2 { deviceGuestCache[[UInt64(device), pasid, address >> 12]] = leaf }
    return (leaf & 0x000f_ffff_ffff_f000) | address & 4095
  }
  /// A process's own page tables mapping one page.
  func processTables(_ address: UInt64, _ frame: UInt64, writable: Bool, user: Bool = true)
    -> UInt64
  {
    let root = next
    var table = root
    next += 4 * 4096
    for (i, shift) in [UInt64(39), 30, 21].enumerated() {
      let below = root + UInt64(i + 1) * 4096
      words[table + ((address >> shift) & 511) * 8] = below | 7
      table = below
    }
    words[table + ((address >> 12) & 511) * 8] =
      frame | 1 | (user ? 4 : 0) | (writable ? 2 : 0)
    return root
  }
  /// Translation by PASID with user/supervisor protection, two-level PASID
  /// tables and 16-bit PASIDs.
  func shareAddressSpaces() { features |= 1 << 1 | 1 << 4 | 1 << 37 | 1 << 48 | 1 << 50 | 1 << 14 | 15 << 32 }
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
      m.status = m.status & ~(8 | 16 | 128) | (v & 4 != 0 && m.status & 1 == 0 ? 8 : 0)
        | (v & (1 << 12) != 0 ? 16 : 0) | (v & (1 << 13) != 0 && m.status & 32 == 0 ? 128 : 0)
    case 0x2020: m.status &= ~(v & 0x67)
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
    XCTAssertFalse(
      domain.mapPage(iova: 0x7000, frame: 0x8000_2000, access: .both, memory: &memory),
      "the unit drain alone leaves the slot quarantined")
    XCTAssertTrue(domain.releaseDetached(iova: 0x7000, frame: 0x8000_0000, memory: &memory))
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

  func testCommandBatchCrossesTheEndOfTheCircularRing() {
    var (m, unit, memory, registers) = started()
    // A drained ring may have its tail at the final entry. The command batch
    // occupies that entry and then wraps; refusing here would wedge every
    // later invalidation even though the ring is empty.
    m.reg[0x2000] = 4080
    m.reg[0x2008] = 4080
    m.deviceCache[UInt64(5) << 48 | 0x14] = 1
    XCTAssertTrue(
      unit.invalidateDeviceCache(
        device: 5, address: 0x14000, span: 0, registers: &registers, memory: &memory))
    XCTAssertNil(m.deviceCache[UInt64(5) << 48 | 0x14])
    XCTAssertEqual(m.reg[0x2008, default: 0], 16)
    XCTAssertEqual(m.reg[0x2000, default: 0], 16)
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
    XCTAssertTrue(domain.releaseDetached(iova: 0x2000, frame: 0x5000_1000, memory: &memory))
    XCTAssertTrue(
      domain.drainDetached(iova: 0x1000, frame: 0x5000_0000, unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(domain.releaseDetached(iova: 0x1000, frame: 0x5000_0000, memory: &memory))
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  func testSharedAddressingNeedsEveryPartOfTranslationByPasid() {
    for missing: UInt64 in [1 << 4, 1 << 37, 1 << 48] {
      var (_, unit, memory, _) = started {
        $0.shareAddressSpaces()
        $0.features &= ~missing
      }
      XCTAssertEqual(unit.pasidBits, 0)
      if let domain = AmdViSharedDomain(id: 3, pasidBits: 16, unit: unit, memory: &memory) {
        _ = consume domain
        XCTFail("a shared domain on a unit that cannot isolate one")
      }
    }
    var (_, noPprUnit, noPprMemory, _) = started {
      $0.shareAddressSpaces()
      $0.features &= ~(1 << 1)
    }
    XCTAssertTrue(noPprUnit.pasidBits != 0)
    XCTAssertFalse(noPprUnit.servicesPageRequests)
    if let detached = AmdViSharedDomain(id: 4, pasidBits: 16, unit: noPprUnit, memory: &noPprMemory) {
      if let forbidden = detached.bind(device: 0x30, ats: false, unit: noPprUnit, memory: &noPprMemory) {
        _ = consume forbidden
        XCTFail("a shared device without page-request service would wait forever")
      }
      _ = consume detached
    } else {
      XCTFail("PASID translation without PPR still forms a PASID-0 DMA domain")
    }
    var (_, unit, memory, _) = started { $0.shareAddressSpaces() }
    if let zero = AmdViSharedDomain(id: 0, pasidBits: 16, unit: unit, memory: &memory) {
      _ = consume zero
      XCTFail("domain 0 is the blocked one")
    }
    if let none = AmdViSharedDomain(id: 3, pasidBits: 0, unit: unit, memory: &memory) {
      _ = consume none
      XCTFail("a shared domain without PASIDs")
    }
  }

  func testSharedDomainDeviceReachesOnlyWhatItMaps() {
    var (m, unit, memory, registers) = started { $0.shareAddressSpaces() }
    let domain = AmdViSharedDomain(id: 7, pasidBits: 16, unit: unit, memory: &memory)!
    let other = AmdViSharedDomain(id: 8, pasidBits: 16, unit: unit, memory: &memory)!
    let plain = AmdViDomain(id: 9, memory: &memory)!
    func map(_ iova: UInt64, _ frame: UInt64, _ access: DmaAccess, readable: Bool = true) -> Bool {
      domain.mapPage(iova: iova, frame: frame, access: access, memoryReadable: readable, memory: &memory)
    }
    XCTAssertTrue(map(0x4000, 0x9000_0000, .deviceRead, readable: false))
    XCTAssertFalse(map(0x5000, 0x9000_1000, .deviceWrite, readable: false), "would also be readable")
    XCTAssertFalse(map(0x5000, 0x9000_1000, .both, readable: false))
    XCTAssertTrue(map(0x5000, 0x9000_1000, .deviceWrite))
    XCTAssertTrue(map(0x40_0000_0000 - 4096, 0x9000_2000, .both))
    XCTAssertTrue(
      other.mapPage(iova: 0x4000, frame: 0xa000_0000, access: .both, memoryReadable: true, memory: &memory))
    XCTAssertTrue(plain.mapPage(iova: 0x4000, frame: 0xb000_0000, access: .both, memory: &memory))
    XCTAssertFalse(map(0x4000, 0x9000_3000, .both))
    XCTAssertFalse(map(0x4800, 0x9000_3000, .both))
    XCTAssertFalse(map(0, 0x9000_3000, .both))
    XCTAssertFalse(map(1 << 39, 0x9000_3000, .both))
    XCTAssertFalse(map(0x6000, 0x9000_3001, .both))
    XCTAssertFalse(map(0x6000, 1 << 52, .both))

    XCTAssertNil(m.reach(0x0310, 0x4000, write: false))
    var binding = domain.bind(device: 0x0310, ats: false, unit: unit, memory: &memory)!
    XCTAssertTrue(refused(domain.bind(device: 0x0310, ats: false, unit: unit, memory: &memory)))
    XCTAssertTrue(refused(plain.bind(device: 0x0310, ats: false, unit: unit, memory: &memory)))
    XCTAssertNil(m.reach(0x0310, 0x4000, write: false), "the unit still holds the blocked entry")
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertEqual(m.reach(0x0310, 0x4abc, write: false), 0x9000_0abc)
    XCTAssertNil(m.reach(0x0310, 0x4000, write: true), "read-only for the device")
    XCTAssertEqual(m.reach(0x0310, 0x5000, write: true), 0x9000_1000)
    XCTAssertEqual(m.reach(0x0310, 0x40_0000_0000 - 4096, write: true), 0x9000_2000)
    XCTAssertNil(m.reach(0x0310, 0x6000, write: false))
    XCTAssertNil(m.reach(0x0310, 0x9000_0000, write: false), "memory itself is not an address")
    XCTAssertNil(m.reach(0x0311, 0x4000, write: false), "a neighbouring function")
    XCTAssertNil(m.reach(0x0310, 0x4000, write: false, pasid: 5), "no such address space")

    // Shared and plain domains coexist on one unit.
    var second = other.bind(device: 0x0318, ats: false, unit: unit, memory: &memory)!
    var third = plain.bind(device: 0x0320, ats: false, unit: unit, memory: &memory)!
    XCTAssertTrue(second.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(third.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertEqual(m.reach(0x0318, 0x4000, write: true), 0xa000_0000)
    XCTAssertEqual(m.reach(0x0320, 0x4000, write: true), 0xb000_0000)
    XCTAssertNil(m.reach(0x0320, 0x4000, write: false, pasid: 1), "no PASIDs on a plain domain")
    XCTAssertEqual(m.reach(0x0310, 0x4000, write: false), 0x9000_0000)

    // Unmapping: nothing is regranted until the unit has forgotten it.
    XCTAssertTrue(domain.detach(iova: 0x4000, frame: 0x9000_0000, memory: &memory))
    m.stuck = true
    XCTAssertFalse(
      domain.drainDetached(iova: 0x4000, frame: 0x9000_0000, unit: unit, memory: &memory, registers: &registers))
    XCTAssertFalse(map(0x4000, 0x9000_4000, .both), "quarantined")
    m.stuck = false
    XCTAssertTrue(
      domain.drainDetached(iova: 0x4000, frame: 0x9000_0000, unit: unit, memory: &memory, registers: &registers))
    XCTAssertNil(m.reach(0x0310, 0x4000, write: false))
    XCTAssertFalse(map(0x4000, 0x9000_4000, .both), "the unit drain alone leaves the slot quarantined")
    XCTAssertTrue(domain.releaseDetached(iova: 0x4000, frame: 0x9000_0000, memory: &memory))
    XCTAssertTrue(map(0x4000, 0x9000_4000, .both))
    XCTAssertEqual(m.reach(0x0310, 0x4000, write: true), 0x9000_4000)
    for retiring in [0, 1, 2] {
      let done =
        retiring == 0
        ? binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers)
        : retiring == 1
          ? second.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers)
          : third.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers)
      XCTAssertTrue(done)
    }
  }

  func testSharedDeviceIsNotReassignedWithStaleTranslations() {
    var (m, unit, memory, registers) = started { $0.shareAddressSpaces() }
    let domain = AmdViSharedDomain(id: 7, pasidBits: 16, unit: unit, memory: &memory)!
    XCTAssertTrue(
      domain.mapPage(iova: 0x4000, frame: 0x9000_0000, access: .both, memoryReadable: true, memory: &memory))
    var binding = domain.bind(device: 0x0310, ats: true, unit: unit, memory: &memory)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertEqual(m.reach(0x0310, 0x4000, write: true, ats: true), 0x9000_0000)
    XCTAssertFalse(
      binding.retire(deviceStoppedAndDrained: false, unit: unit, memory: &memory, registers: &registers))
    m.deviceAnswers = false
    XCTAssertFalse(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
    // The same domain ID and device, reused by the next owner.
    let next = AmdViSharedDomain(id: 7, pasidBits: 16, unit: unit, memory: &memory)!
    XCTAssertTrue(refused(next.bind(device: 0x0310, ats: true, unit: unit, memory: &memory)), "still retiring")
    m.deviceAnswers = true
    while case .fault = unit.nextFault(registers: &registers, memory: &memory) {}
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(
      next.mapPage(iova: 0x4000, frame: 0xc000_0000, access: .both, memoryReadable: true, memory: &memory))
    var again = next.bind(device: 0x0310, ats: true, unit: unit, memory: &memory)!
    XCTAssertTrue(again.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertEqual(m.reach(0x0310, 0x4000, write: true), 0xc000_0000)
    XCTAssertTrue(
      again.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  func testProcessContextLifecycle() {
    var (m, unit, memory, registers) = started { $0.shareAddressSpaces() }
    let d = AmdViSharedDomain(id: 3, pasidBits: 20, unit: unit, memory: &memory)!
    let other = AmdViSharedDomain(id: 4, pasidBits: 20, unit: unit, memory: &memory)!
    var binding = d.bind(device: 0x0500, ats: true, unit: unit, memory: &memory)!
    var neighbour = other.bind(device: 0x0501, ats: true, unit: unit, memory: &memory)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(neighbour.activate(unit: unit, memory: &memory, registers: &registers))
    let va: UInt64 = 0x7f12_3456_7000, kernel: UInt64 = 0xffff_8000_0000_1000
    let root = m.processTables(va, 0xb000_0000, writable: false)
    // The same tables also map a supervisor page, as a process's do.
    var table = root
    for shift: UInt64 in [39, 30, 21] {
      let slot = table + ((kernel >> shift) & 511) * 8
      if m.words[slot, default: 0] == 0 {
        m.words[slot] = m.next | 3
        m.next += 4096
      }
      table = m.words[slot]! & 0x000f_ffff_ffff_f000
    }
    m.words[table + ((kernel >> 12) & 511) * 8] = 0xd000_0000 | 3
    let tables = AmdViProcessTables(table: root, fiveLevel: false, privilegedRequestsExcluded: true)
    let pasid = (UInt32(1) << d.pasidBits) - 2
    func install(_ pasid: UInt32, _ tables: AmdViProcessTables) -> Bool {
      d.installContext(pasid: pasid, tables: tables, memory: &memory)
    }
    XCTAssertFalse(install(0, tables), "the DMA address space")
    XCTAssertFalse(install(1 << d.pasidBits, tables))
    XCTAssertFalse(
      install(pasid, AmdViProcessTables(table: root, fiveLevel: true, privilegedRequestsExcluded: true)))
    XCTAssertFalse(
      install(pasid, AmdViProcessTables(table: root, fiveLevel: false, privilegedRequestsExcluded: false)),
      "a privileged request would reach supervisor pages")
    XCTAssertFalse(
      install(pasid, AmdViProcessTables(table: d.root, fiveLevel: false, privilegedRequestsExcluded: true)))
    XCTAssertTrue(install(pasid, tables))
    XCTAssertFalse(install(pasid, tables), "occupied")
    // The device reaches the process's user pages with the process's
    // permissions, only through that PASID and only from the bound group.
    XCTAssertEqual(m.reach(0x0500, va | 0x123, write: false, pasid: pasid), 0xb000_0123)
    XCTAssertNil(m.reach(0x0500, va, write: true, pasid: pasid))
    XCTAssertNil(m.reach(0x0500, kernel, write: false, pasid: pasid), "supervisor memory")
    XCTAssertNil(m.reach(0x0500, va, write: false, pasid: pasid - 1))
    XCTAssertNil(m.reach(0x0500, va, write: false))
    XCTAssertNil(m.reach(0x0501, va, write: false, pasid: pasid))
    func page(_ pasid: UInt32) -> Bool {
      d.invalidateContextPage(pasid: pasid, address: va, unit: unit, memory: &memory, registers: &registers)
    }
    func invalidate() -> Bool {
      d.invalidateContext(pasid: pasid, unit: unit, memory: &memory, registers: &registers)
    }
    // The process narrows a page: the unit follows after invalidation.
    m.words[m.words.first { $0.value == 0xb000_0000 | 5 }!.key] = 0
    XCTAssertEqual(m.reach(0x0500, va, write: false, pasid: pasid), 0xb000_0000, "still cached")
    XCTAssertFalse(page(pasid - 1))
    XCTAssertTrue(page(pasid))
    XCTAssertNil(m.reach(0x0500, va, write: false, pasid: pasid))
    m.words[root + 4096 * 3 + ((va >> 12) & 511) * 8] = 0xb000_0000 | 5
    // The device keeps its own copy.
    XCTAssertEqual(m.reach(0x0500, va, write: false, ats: true, pasid: pasid), 0xb000_0000)

    // Retirement: detached at once, reusable only after invalidation.
    XCTAssertFalse(invalidate(), "still live")
    XCTAssertFalse(d.releaseContext(pasid: pasid, memory: &memory), "still live")
    XCTAssertTrue(d.detachContext(pasid: pasid, memory: &memory))
    XCTAssertTrue(d.detachContext(pasid: pasid, memory: &memory))
    XCTAssertFalse(install(pasid, tables), "quarantined")
    m.stuck = true
    XCTAssertFalse(invalidate())
    XCTAssertFalse(install(pasid, tables))
    m.stuck = false
    XCTAssertTrue(invalidate())
    // Invalidating the device's DMA translations leaves the PASID's.
    XCTAssertTrue(
      unit.invalidateDeviceCache(device: 0x0500, address: 0, span: 52, registers: &registers, memory: &memory))
    XCTAssertEqual(m.reach(0x0500, va, write: false, pasid: pasid), 0xb000_0000, "the device's copy")
    XCTAssertFalse(
      unit.invalidateDeviceCache(
        device: 0x0500, pasid: 0, address: 0, span: 52, registers: &registers, memory: &memory))
    XCTAssertTrue(
      unit.invalidateDeviceCache(
        device: 0x0500, pasid: pasid, address: 0, span: 52, registers: &registers, memory: &memory))
    XCTAssertNil(m.reach(0x0500, va, write: false, pasid: pasid))
    XCTAssertTrue(d.releaseContext(pasid: pasid, memory: &memory))
    XCTAssertFalse(d.detachContext(pasid: pasid, memory: &memory), "nothing bound")
    XCTAssertFalse(d.releaseContext(pasid: pasid, memory: &memory))
    // The next process on the same PASID sees nothing of the last.
    let later = AmdViProcessTables(
      table: m.processTables(va, 0xe000_0000, writable: true), fiveLevel: false,
      privilegedRequestsExcluded: true)
    XCTAssertTrue(install(pasid, later))
    XCTAssertEqual(m.reach(0x0500, va, write: true, pasid: pasid), 0xe000_0000)
    XCTAssertTrue(d.detachContext(pasid: pasid, memory: &memory))
    XCTAssertTrue(invalidate())
    XCTAssertTrue(d.releaseContext(pasid: pasid, memory: &memory))
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(
      neighbour.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))

    // A unit with a one-level PASID table carries fewer address spaces.
    var (small, basic, m2, r2) = started {
      $0.shareAddressSpaces()
      $0.features &= ~(3 << 14)
    }
    let e = AmdViSharedDomain(id: 1, pasidBits: 20, unit: basic, memory: &m2)!
    XCTAssertLessThan(e.pasidBits, d.pasidBits)
    let last = (UInt32(1) << e.pasidBits) - 1
    let own = AmdViProcessTables(
      table: small.processTables(va, 0xb000_0000, writable: false), fiveLevel: false,
      privilegedRequestsExcluded: true)
    XCTAssertFalse(e.installContext(pasid: last + 1, tables: own, memory: &m2))
    XCTAssertTrue(e.installContext(pasid: last, tables: own, memory: &m2))
    var lone = e.bind(device: 0x10, ats: false, unit: basic, memory: &m2)!
    XCTAssertTrue(lone.activate(unit: basic, memory: &m2, registers: &r2))
    XCTAssertEqual(small.reach(0x10, va, write: false, pasid: last), 0xb000_0000)
    XCTAssertNil(small.reach(0x10, va, write: false, pasid: last + 1))
    XCTAssertTrue(e.detachContext(pasid: last, memory: &m2))
    XCTAssertTrue(e.invalidateContext(pasid: last, unit: basic, memory: &m2, registers: &r2))
    XCTAssertTrue(e.releaseContext(pasid: last, memory: &m2))
    XCTAssertTrue(lone.retire(deviceStoppedAndDrained: true, unit: basic, memory: &m2, registers: &r2))
  }

  func testFaultsOfSharedDomainsNameTheAddressSpace() {
    var (m, unit, memory, registers) = started { $0.shareAddressSpaces() }
    let domain = AmdViSharedDomain(id: 2, pasidBits: 16, unit: unit, memory: &memory)!
    var binding = domain.bind(device: 0x40, ats: false, unit: unit, memory: &memory)!
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertNil(m.reach(0x40, 0xdead_0000, write: true))
    XCTAssertNil(m.reach(0x40, 0xbeef_0000, write: false, pasid: 0x321))
    XCTAssertEqual(
      unit.nextFault(registers: &registers, memory: &memory),
      .fault(
        AmdViFault(kind: .outsideDomain, code: 2, device: 0x40, address: 0xdead_0000, write: true),
        lost: false))
    XCTAssertEqual(
      unit.nextFault(registers: &registers, memory: &memory),
      .fault(
        AmdViFault(
          kind: .outsideDomain, code: 2, device: 0x40, pasid: 0x321, address: 0xbeef_0000,
          write: false),
        lost: false))
    XCTAssertEqual(unit.nextFault(registers: &registers, memory: &memory), .empty)
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  /// Binding and retiring a process address space costs the PASID table
  /// depth, not the number of address spaces already bound; the same for
  /// mapping and unmapping in the domain's DMA address space.
  func testSharedDomainStaysFlatAsItGrows() {
    var (m, unit, memory, registers) = started { $0.shareAddressSpaces() }
    let domain = AmdViSharedDomain(id: 9, pasidBits: 20, unit: unit, memory: &memory)!
    let tables = AmdViProcessTables(
      table: m.processTables(0x1000, 0xb000_0000, writable: true), fiveLevel: false,
      privilegedRequestsExcluded: true)
    func contexts(_ first: UInt32, _ count: UInt32) -> UInt64 {
      let start = Self.nanoseconds()
      for pasid in first..<first + count {
        XCTAssertTrue(domain.installContext(pasid: pasid, tables: tables, memory: &memory))
        XCTAssertTrue(domain.detachContext(pasid: pasid, memory: &memory))
        XCTAssertTrue(
          domain.invalidateContext(pasid: pasid, unit: unit, memory: &memory, registers: &registers))
        XCTAssertTrue(domain.releaseContext(pasid: pasid, memory: &memory))
      }
      return Self.nanoseconds() - start
    }
    func pages(_ base: UInt64, _ count: UInt64) -> UInt64 {
      let start = Self.nanoseconds()
      for i in 0..<count {
        let iova = base + i << 12, frame = 0x1_0000_0000 + i << 12
        XCTAssertTrue(
          domain.mapPage(iova: iova, frame: frame, access: .both, memoryReadable: true, memory: &memory))
        XCTAssertTrue(domain.detach(iova: iova, frame: frame, memory: &memory))
        XCTAssertTrue(
          domain.drainDetached(iova: iova, frame: frame, unit: unit, memory: &memory, registers: &registers))
        XCTAssertTrue(domain.releaseDetached(iova: iova, frame: frame, memory: &memory))
      }
      return Self.nanoseconds() - start
    }
    let fewContexts = contexts(1, 2_000), fewPages = pages(0x1000_0000, 2_000)
    for pasid: UInt32 in 2_001..<(1 << domain.pasidBits) {
      XCTAssertTrue(domain.installContext(pasid: pasid, tables: tables, memory: &memory))
    }
    for i: UInt64 in 0..<60_000 {
      XCTAssertTrue(
        domain.mapPage(
          iova: 0x10_0000_0000 + i << 12, frame: 0x2_0000_0000 + i << 12, access: .both,
          memoryReadable: true, memory: &memory))
    }
    let manyContexts = contexts(1, 2_000), manyPages = pages(0x2000_0000, 2_000)
    print(
      "amd-vi shared benchmark: contexts \(fewContexts) ns empty, \(manyContexts) ns with "
        + "\((1 << domain.pasidBits) - 2_001) bound; map/drain \(fewPages) ns empty, "
        + "\(manyPages) ns with 60000 mapped")
    XCTAssertLessThanOrEqual(manyContexts, fewContexts * 3 + 5_000_000, "cost grew with bound contexts")
    XCTAssertLessThanOrEqual(manyPages, fewPages * 3 + 5_000_000, "cost grew with the mapped population")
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
        XCTAssertTrue(domain.releaseDetached(iova: iova, frame: frame, memory: &memory))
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

extension AmdViTests {
  /// The shared PASID-table domain still owes ordinary no-PASID DMA the
  /// same quarantine and isolation behavior; requests without a PASID use
  /// PASID 0's processor-format host table.
  func testSharedTranslationServesTheKernelDmaPath() {
    let (machine, unit, memory, registers) = started { $0.shareAddressSpaces() }
    var translation = AmdViSharedTranslation(
      unit: unit, registers: registers, memory: memory, sharedPasidBits: 8)
    checkDmaTranslation(&translation, requesters: (0x0310, 0x0318), exactDirections: false) {
      machine.reach(UInt16($0), $1, write: $2)
    }
  }

  /// As a backend-neutral shared-virtual translation the same domain
  /// exposes exact PASID install, keyed invalidation, PASID-tagged ATC
  /// invalidation and non-idempotent release. The device-visible evidence is
  /// still read through the independent PASID-table walk and cache model.
  func testSharedTranslationServesTheKernelSvaPath() {
    var (machine, unit, memory, registers) = started { $0.shareAddressSpaces() }
    var translation = AmdViSharedTranslation(
      unit: unit, registers: registers, memory: memory, sharedPasidBits: 8)
    let domain = translation.makeDomain(id: 7)!
    var binding = translation.bind(domain, requester: 0x0310, deviceCache: true)!
    XCTAssertTrue(translation.activate(&binding))
    XCTAssertEqual(translation.sharedPasidBits(of: domain), 8)
    XCTAssertEqual(translation.sharedContextInvalidationScope, .domain)

    let va: UInt64 = 0x7f12_3456_7000
    let tables = AmdViProcessTables(
      table: machine.processTables(va, 0xb000_0000, writable: false), fiveLevel: false,
      privilegedRequestsExcluded: true)
    XCTAssertNil(translation.installSharedContext(domain, pasid: 0, tables: tables))
    XCTAssertNil(translation.installSharedContext(domain, pasid: 1 << 8, tables: tables))
    guard let key = translation.installSharedContext(domain, pasid: 3, tables: tables) else {
      return XCTFail("a vacant in-width PASID was not installed")
    }
    XCTAssertEqual(key, SvaContextKey(addressSpace: 0))
    XCTAssertEqual(machine.reach(0x0310, va, write: false, ats: true, pasid: 3), 0xb000_0000)

    // Live-page invalidation carries the zero architectural key exactly and
    // reaches the unit before the PASID-tagged device-cache invalidation.
    machine.words[machine.words.first { $0.value == 0xb000_0000 | 5 }!.key] = 0
    XCTAssertFalse(
      translation.invalidateSharedContextPage(
        domain, pasid: 3, key: SvaContextKey(addressSpace: 1), address: va))
    XCTAssertTrue(translation.invalidateSharedContextPage(domain, pasid: 3, key: key, address: va))
    XCTAssertEqual(
      machine.reach(0x0310, va, write: false, ats: true, pasid: 3), 0xb000_0000,
      "the device's own PASID-tagged copy survives the unit invalidation")
    XCTAssertTrue(
      translation.invalidateSharedDeviceCache(requester: 0x0310, pasid: 3, address: va, span: 0))
    XCTAssertNil(machine.reach(0x0310, va, write: false, ats: true, pasid: 3))

    XCTAssertFalse(translation.invalidateSharedContext(domain, pasid: 3, key: key, requester: nil), "still live")
    XCTAssertFalse(translation.releaseSharedContext(domain, pasid: 3), "still live")
    XCTAssertTrue(translation.detachSharedContext(domain, pasid: 3))
    XCTAssertFalse(
      translation.invalidateSharedContext(
        domain, pasid: 3, key: SvaContextKey(addressSpace: 1), requester: nil),
      "AMD-Vi contexts are named by domain and PASID, never by a nonzero key")
    XCTAssertFalse(
      translation.invalidateSharedContext(domain, pasid: 3, key: key, requester: 0x0310),
      "whole-context invalidation is domain-scoped, not per requester")
    XCTAssertTrue(translation.invalidateSharedContext(domain, pasid: 3, key: key, requester: nil))
    XCTAssertTrue(
      translation.invalidateSharedDeviceCache(requester: 0x0310, pasid: 3, address: 0, span: 52))
    XCTAssertTrue(translation.releaseSharedContext(domain, pasid: 3))
    XCTAssertFalse(
      translation.releaseSharedContext(domain, pasid: 3),
      "a vacant PASID carries no detached-context marker to release again")
    XCTAssertTrue(
      binding.retire(deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  func testServesTheKernelDmaPathAsATranslation() {
    let (machine, unit, memory, registers) = started()
    var translation = AmdViTranslation(unit: unit, registers: registers, memory: memory)
    checkDmaTranslation(&translation, requesters: (0x0310, 0x0318), exactDirections: true) {
      machine.reach(UInt16($0), $1, write: $2)
    }
    let domain = translation.makeDomain(id: 3)!
    switch translation.bind(domain, requester: 1 << 16, deviceCache: false) {
    case .none: break
    case .some: XCTFail("bound a requester outside the bus")
    }
  }
}
