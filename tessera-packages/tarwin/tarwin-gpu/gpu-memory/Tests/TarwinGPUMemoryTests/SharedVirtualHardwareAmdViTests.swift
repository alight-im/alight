import TarwinDevice
import TarwinGPU
import TarwinGPUMemory
import TarwinMM
import TarwinObject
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


private struct Tables: GpuAmdViProcessTableProvider {
  var pins = 0, releases = 0
  var privilegedRequestsExcluded = true
  var root: UInt64 = 0x6000_0000
  mutating func pinAmdViProcessTables(of process: UInt64) -> AmdViProcessTables? {
    guard process == 77 else { return nil }
    pins += 1
    return AmdViProcessTables(
      table: root, fiveLevel: false, privilegedRequestsExcluded: privilegedRequestsExcluded)
  }
  mutating func releaseAmdViProcessTables(of process: UInt64, tables: AmdViProcessTables) {
    XCTAssertEqual(process, 77)
    XCTAssertEqual(tables.table, root)
    releases += 1
  }
}

private struct Lane: GpuSharedVirtualDeviceLane {
  var events: [String] = []
  var stop: SvaCompletion = .complete
  var drain: SvaCompletion = .complete
  mutating func stopSharedVirtualPageRequests(group: UInt64, pasid: UInt32) -> SvaCompletion {
    events.append("stop\(pasid)")
    return stop
  }
  mutating func drainSharedVirtualWrites(group: UInt64, pasid: UInt32) -> SvaCompletion {
    events.append("drain\(pasid)")
    return drain
  }
}

private func started(_ machine: Machine, ats: Bool = true) -> (AmdViUnit, Memory, Registers)? {
  var memory = Memory(m: machine)
  var registers = Registers(m: machine)
  guard
    let unit = AmdViUnit(
      registerBytes: 0x4000, deviceBits: 16, ats: ats, registers: &registers,
      memory: &memory),
    unit.start(allDevicesBlocked: true, registers: &registers, memory: &memory)
  else { return nil }
  return (unit, memory, registers)
}

final class GpuAmdViSharedVirtualHardwareTests: XCTestCase {
  func testAttachAndOrderedRetirementReleaseTheExactPin() {
    let machine = Machine()
    machine.shareAddressSpaces()
    guard var (unit, memory, registers) = started(machine)
    else { return XCTFail("the unit did not start") }
    guard var domain = AmdViSharedDomain(id: 1, pasidBits: 4, unit: unit, memory: &memory)
    else { return XCTFail("the domain was refused") }
    guard var binding = domain.bind(device: 0x0100, ats: true, unit: unit, memory: &memory)
    else { return XCTFail("the device was not bound") }
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    var tables = Tables(), lane = Lane()
    let devices: [UInt16] = [0x0100]
    var storage = [GpuAmdViSharedVirtualSlot](repeating: GpuAmdViSharedVirtualSlot(), count: 16)
    devices.withUnsafeBufferPointer { deviceList in
      storage.withUnsafeMutableBufferPointer { slots in
        withUnsafeMutablePointer(to: &domain) { domainPointer in
          withUnsafeMutablePointer(to: &memory) { memoryPointer in
            withUnsafeMutablePointer(to: &registers) { registersPointer in
              withUnsafeMutablePointer(to: &tables) { tablesPointer in
                withUnsafeMutablePointer(to: &lane) { lanePointer in
                  guard var hardware = GpuAmdViSharedVirtualHardware(
                    group: 9, domain: domainPointer, unit: unit, memory: memoryPointer,
                    registers: registersPointer, tables: tablesPointer, lane: lanePointer,
                    devices: deviceList, slots: slots)
                  else { return XCTFail("adapter construction refused fixed storage") }
                  XCTAssertFalse(hardware.attach(group: 8, pasid: 3, process: 77))
                  XCTAssertFalse(hardware.attach(group: 9, pasid: 3, process: 78))
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 3, process: 77))
                  XCTAssertFalse(hardware.attach(group: 9, pasid: 3, process: 77), "occupied PASID")
                  XCTAssertEqual(tablesPointer.pointee.pins, 1)
                  lanePointer.pointee.stop = .uncertain
                  XCTAssertEqual(hardware.retire(.stoppingRequests, group: 9, pasid: 3), .uncertain)
                  XCTAssertEqual(tablesPointer.pointee.releases, 0, "an uncertain step released the pin")
                  lanePointer.pointee.stop = .complete
                  for step in [SvaStep.stoppingRequests, .detaching, .invalidatingIotlb, .invalidatingAtc, .drainingWrites, .releasingPageTables] {
                    XCTAssertEqual(hardware.retire(step, group: 9, pasid: 3), .complete, "\(step)")
                  }
                  XCTAssertEqual(lanePointer.pointee.events, ["stop3", "stop3", "drain3"])
                  XCTAssertEqual(tablesPointer.pointee.releases, 1)
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 3, process: 77), "released PASID not reusable")
                  for step in [SvaStep.stoppingRequests, .detaching, .invalidatingIotlb, .invalidatingAtc, .drainingWrites, .releasingPageTables] {
                    XCTAssertEqual(hardware.retire(step, group: 9, pasid: 3), .complete, "reused \(step)")
                  }
                  XCTAssertEqual(tablesPointer.pointee.releases, 2, "the reused pin was not retired")
                }
              }
            }
          }
        }
      }
    }
    XCTAssertTrue(
      binding.retire(
        deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }



  func testAtcInvalidationIsVacuousWithoutDeviceTranslationCache() {
    let machine = Machine()
    machine.shareAddressSpaces()
    guard var (unit, memory, registers) = started(machine, ats: false)
    else { return XCTFail("the unit did not start") }
    guard var domain = AmdViSharedDomain(id: 1, pasidBits: 4, unit: unit, memory: &memory)
    else { return XCTFail("the domain was refused") }
    guard var binding = domain.bind(device: 0x0100, ats: false, unit: unit, memory: &memory)
    else { return XCTFail("the device was not bound") }
    XCTAssertTrue(binding.activate(unit: unit, memory: &memory, registers: &registers))
    var tables = Tables(), lane = Lane()
    let devices: [UInt16] = [0x0100]
    var storage = [GpuAmdViSharedVirtualSlot](repeating: GpuAmdViSharedVirtualSlot(), count: 4)
    devices.withUnsafeBufferPointer { deviceList in
      storage.withUnsafeMutableBufferPointer { slots in
        withUnsafeMutablePointer(to: &domain) { domainPointer in
          withUnsafeMutablePointer(to: &memory) { memoryPointer in
            withUnsafeMutablePointer(to: &registers) { registersPointer in
              withUnsafeMutablePointer(to: &tables) { tablesPointer in
                withUnsafeMutablePointer(to: &lane) { lanePointer in
                  guard var hardware = GpuAmdViSharedVirtualHardware(
                    group: 9, domain: domainPointer, unit: unit, memory: memoryPointer,
                    registers: registersPointer, tables: tablesPointer, lane: lanePointer,
                    devices: deviceList, slots: slots)
                  else { return XCTFail("adapter construction refused fixed storage") }
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 1, process: 77))
                  XCTAssertEqual(hardware.retire(.stoppingRequests, group: 9, pasid: 1), .complete)
                  XCTAssertEqual(hardware.retire(.detaching, group: 9, pasid: 1), .complete)
                  XCTAssertEqual(hardware.retire(.invalidatingIotlb, group: 9, pasid: 1), .complete)
                  let commandsBeforeAtc = machine.order.count
                  XCTAssertEqual(hardware.retire(.invalidatingAtc, group: 9, pasid: 1), .complete)
                  XCTAssertEqual(
                    machine.order.count, commandsBeforeAtc,
                    "a unit without ATS was sent a device-cache invalidation")
                  XCTAssertEqual(hardware.retire(.drainingWrites, group: 9, pasid: 1), .complete)
                  XCTAssertEqual(hardware.retire(.releasingPageTables, group: 9, pasid: 1), .complete)
                }
              }
            }
          }
        }
      }
    }
    XCTAssertTrue(
      binding.retire(
        deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  func testDeviceAtcInvalidationCoversEveryBoundDevice() {
    let machine = Machine()
    machine.shareAddressSpaces()
    guard var (unit, memory, registers) = started(machine)
    else { return XCTFail("the unit did not start") }
    guard var domain = AmdViSharedDomain(id: 1, pasidBits: 4, unit: unit, memory: &memory)
    else { return XCTFail("the domain was refused") }
    guard var firstBinding = domain.bind(device: 0x0100, ats: true, unit: unit, memory: &memory),
      var secondBinding = domain.bind(device: 0x0200, ats: true, unit: unit, memory: &memory)
    else { return XCTFail("a device was not bound") }
    XCTAssertTrue(firstBinding.activate(unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(secondBinding.activate(unit: unit, memory: &memory, registers: &registers))
    var tables = Tables(), lane = Lane()
    tables.root = machine.processTables(0x6000_0000, 0x4000_0000, writable: true)
    let devices: [UInt16] = [0x0100, 0x0200]
    var storage = [GpuAmdViSharedVirtualSlot](repeating: GpuAmdViSharedVirtualSlot(), count: 4)
    devices.withUnsafeBufferPointer { deviceList in
      storage.withUnsafeMutableBufferPointer { slots in
        withUnsafeMutablePointer(to: &domain) { domainPointer in
          withUnsafeMutablePointer(to: &memory) { memoryPointer in
            withUnsafeMutablePointer(to: &registers) { registersPointer in
              withUnsafeMutablePointer(to: &tables) { tablesPointer in
                withUnsafeMutablePointer(to: &lane) { lanePointer in
                  guard var hardware = GpuAmdViSharedVirtualHardware(
                    group: 9, domain: domainPointer, unit: unit, memory: memoryPointer,
                    registers: registersPointer, tables: tablesPointer, lane: lanePointer,
                    devices: deviceList, slots: slots)
                  else { return XCTFail("adapter construction refused fixed storage") }
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 1, process: 77))
                  for device in devices {
                    XCTAssertNotNil(
                      machine.reach(device, 0x6000_0000, write: true, ats: true, pasid: 1),
                      "device \(device) did not reach the process page")
                    XCTAssertNotNil(
                      machine.deviceGuestCache[[UInt64(device), 1, 0x6000_0000 >> 12]],
                      "device \(device) did not cache its PASID translation")
                    machine.deviceGuestCache[[UInt64(device), 1, 0x6000_1000 >> 12]] =
                      0x4000_1000 | 1 | 2 | 4
                  }

                  machine.order.removeAll()
                  XCTAssertFalse(hardware.invalidateRange(group: 8, pasid: 1, base: 0x6000_1000, size: 4096))
                  XCTAssertFalse(hardware.invalidateRange(group: 9, pasid: 2, base: 0x6000_1000, size: 4096))
                  XCTAssertFalse(hardware.invalidateRange(group: 9, pasid: 1, base: 0x6000_1001, size: 4096))
                  XCTAssertTrue(machine.order.isEmpty)
                  XCTAssertTrue(hardware.invalidateRange(group: 9, pasid: 1, base: 0x6000_1000, size: 4096))
                  XCTAssertEqual(
                    machine.order.filter { $0.hasPrefix("c") },
                    ["c3", "c1", "c4", "c1", "c4", "c1"],
                    "the live range invalidation did not cover both device ATCs")
                  for device in devices {
                    XCTAssertNil(
                      machine.deviceGuestCache[[UInt64(device), 1, 0x6000_1000 >> 12]],
                      "device \(device) retained the revoked range")
                    XCTAssertNotNil(
                      machine.deviceGuestCache[[UInt64(device), 1, 0x6000_0000 >> 12]],
                      "device \(device) lost a translation outside the range")
                  }

                  XCTAssertEqual(hardware.retire(.stoppingRequests, group: 9, pasid: 1), .complete)
                  XCTAssertEqual(hardware.retire(.detaching, group: 9, pasid: 1), .complete)
                  XCTAssertEqual(hardware.retire(.invalidatingIotlb, group: 9, pasid: 1), .complete)
                  XCTAssertEqual(
                    machine.deviceGuestCache.count, 2,
                    "the PASID invalidation wrongly reached device caches")
                  XCTAssertEqual(hardware.retire(.invalidatingAtc, group: 9, pasid: 1), .complete)
                  XCTAssertTrue(
                    machine.deviceGuestCache.isEmpty,
                    "ATC invalidation did not cover every bound device")
                  XCTAssertEqual(hardware.retire(.drainingWrites, group: 9, pasid: 1), .complete)
                  XCTAssertEqual(hardware.retire(.releasingPageTables, group: 9, pasid: 1), .complete)
                  XCTAssertEqual(tablesPointer.pointee.releases, 1)
                }
              }
            }
          }
        }
      }
    }
    XCTAssertTrue(
      firstBinding.retire(
        deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
    XCTAssertTrue(
      secondBinding.retire(
        deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers))
  }

  func testPinIsReleasedWhenInstallIsRefused() {
    let machine = Machine()
    machine.shareAddressSpaces()
    guard var (unit, memory, registers) = started(machine)
    else { return XCTFail("the unit did not start") }
    guard var domain = AmdViSharedDomain(id: 1, pasidBits: 4, unit: unit, memory: &memory)
    else { return XCTFail("the domain was refused") }
    var tables = Tables(), lane = Lane()
    let devices: [UInt16] = [0x0100]
    var storage = [GpuAmdViSharedVirtualSlot](repeating: GpuAmdViSharedVirtualSlot(), count: 2)
    devices.withUnsafeBufferPointer { deviceList in
      storage.withUnsafeMutableBufferPointer { slots in
        withUnsafeMutablePointer(to: &domain) { domainPointer in
          withUnsafeMutablePointer(to: &memory) { memoryPointer in
            withUnsafeMutablePointer(to: &registers) { registersPointer in
              withUnsafeMutablePointer(to: &tables) { tablesPointer in
                withUnsafeMutablePointer(to: &lane) { lanePointer in
                  guard var hardware = GpuAmdViSharedVirtualHardware(
                    group: 9, domain: domainPointer, unit: unit, memory: memoryPointer,
                    registers: registersPointer, tables: tablesPointer, lane: lanePointer,
                    devices: deviceList, slots: slots)
                  else { return XCTFail("adapter construction refused fixed storage") }
                  // PASID 3 is beyond this two-slot adapter and PASID 1 is
                  // occupied, so both are refused before another pin is taken.
                  // A privileged-request-capable process table passes those
                  // checks and is pinned, the domain refuses it, and the
                  // adapter unwinds exactly that pin.
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 1, process: 77))
                  XCTAssertEqual(tablesPointer.pointee.pins, 1)
                  XCTAssertFalse(hardware.attach(group: 9, pasid: 3, process: 77))
                  XCTAssertEqual(tablesPointer.pointee.pins, 1, "capacity was checked only after a pin")
                  XCTAssertFalse(hardware.attach(group: 9, pasid: 1, process: 77))
                  XCTAssertEqual(tablesPointer.pointee.pins, 1, "occupancy was checked only after a pin")
                  tablesPointer.pointee.privilegedRequestsExcluded = false
                  XCTAssertFalse(hardware.attach(group: 9, pasid: 2, process: 77))
                  XCTAssertEqual(tablesPointer.pointee.pins, 2, "the refused install was pinned first")
                  XCTAssertEqual(tablesPointer.pointee.releases, 1, "the refused install kept its pin")
                }
              }
            }
          }
        }
      }
    }
  }
}

// MARK: - Composition over the real shared-virtual address space

private func amdMapPage(
  _ machine: Machine, root: UInt64, address: UInt64, frame: UInt64, writable: Bool
) {
  var table = root
  for shift in [UInt64(39), 30, 21] {
    let slot = table + ((address >> shift) & 511) * 8
    var entry = machine.words[slot, default: 0]
    if entry == 0 {
      let below = machine.next
      machine.next += 4096
      entry = below | 7
      machine.words[slot] = entry
    }
    table = entry & 0x000f_ffff_ffff_f000
  }
  machine.words[table + ((address >> 12) & 511) * 8] = frame | 5 | (writable ? 2 : 0)
}

private final class CompositionTables: GpuAmdViProcessTableProvider {
  let machine: Machine
  var pages: [(address: UInt64, writable: Bool)] = []
  var roots: [UInt64: UInt64] = [:]
  var releases: [UInt64] = []
  init(_ machine: Machine) { self.machine = machine }
  func pinAmdViProcessTables(of process: UInt64) -> AmdViProcessTables? {
    guard roots[process] == nil, !pages.isEmpty else { return nil }
    let root = machine.next
    machine.next += 4096
    var frame = UInt64(0x4000_0000)
    for page in pages {
      amdMapPage(machine, root: root, address: page.address, frame: frame, writable: page.writable)
      frame += 4096
    }
    roots[process] = root
    return AmdViProcessTables(
      table: root, fiveLevel: false, privilegedRequestsExcluded: true)
  }
  func releaseAmdViProcessTables(of process: UInt64, tables: AmdViProcessTables) {
    XCTAssertEqual(tables.table, roots[process], "released foreign or reused tables")
    releases.append(process)
  }
}

private final class CompositionLane: GpuSharedVirtualDeviceLane {
  var events: [String] = []
  var stop: SvaCompletion = .complete
  var drain: SvaCompletion = .complete
  func stopSharedVirtualPageRequests(group: UInt64, pasid: UInt32) -> SvaCompletion {
    events.append("stop\(pasid)")
    return stop
  }
  func drainSharedVirtualWrites(group: UInt64, pasid: UInt32) -> SvaCompletion {
    events.append("drain\(pasid)")
    return drain
  }
}

final class GpuAmdViSharedVirtualCompositionTests: XCTestCase {
  private func reach(
    _ machine: Machine, _ pasid: UInt32, page: Int, write: Bool
  ) -> UInt64? {
    machine.reach(0x0100, sharedBase + UInt64(page * pageBytes), write: write, ats: true, pasid: pasid)
  }

  func testSpaceBindsTranslatesAndRetiresThroughTheRealAdapter() {
    withChargedClient { client, _, allocation in
      let host = SharedHost()
      let (writable, writableHeader) = host.object()
      let (readOnly, readOnlyHeader) = host.object()
      XCTAssertNotNil(host.map(writable, at: 0))
      XCTAssertNotNil(host.map(readOnly, at: 8, .read))

      let machine = Machine()
      machine.shareAddressSpaces()
      let memoryPointer = UnsafeMutablePointer<Memory>.allocate(capacity: 1)
      memoryPointer.initialize(to: Memory(m: machine))
      let registersPointer = UnsafeMutablePointer<Registers>.allocate(capacity: 1)
      registersPointer.initialize(to: Registers(m: machine))
      guard
        let unit = AmdViUnit(
          registerBytes: 0x4000, deviceBits: 16, ats: true,
          registers: &registersPointer.pointee, memory: &memoryPointer.pointee)
      else { return XCTFail("the unit was refused") }
      XCTAssertTrue(
        unit.start(
          allDevicesBlocked: true, registers: &registersPointer.pointee,
          memory: &memoryPointer.pointee))
      let domainPointer = UnsafeMutablePointer<AmdViSharedDomain>.allocate(capacity: 1)
      guard
        let sharedDomain = AmdViSharedDomain(
          id: 1, pasidBits: 4, unit: unit, memory: &memoryPointer.pointee)
      else { return XCTFail("the domain was refused") }
      domainPointer.initialize(to: sharedDomain)
      guard var binding = domainPointer.pointee.bind(
        device: 0x0100, ats: true, unit: unit, memory: &memoryPointer.pointee)
      else { return XCTFail("the device was not bound to the domain") }
      XCTAssertTrue(
        binding.activate(
          unit: unit, memory: &memoryPointer.pointee, registers: &registersPointer.pointee))

      let tables = CompositionTables(machine)
      for at in 0..<32 {
        let address = sharedBase + UInt64(at * pageBytes)
        guard let info = host.user.pointee.lookup(address, write: false, execute: false)
        else { continue }
        tables.pages.append((address: address, writable: info.protection == .readWrite))
      }
      XCTAssertFalse(tables.pages.isEmpty, "no process mapping was probed")
      let lane = CompositionLane()
      let tablesPointer = UnsafeMutablePointer<CompositionTables>.allocate(capacity: 1)
      tablesPointer.initialize(to: tables)
      let lanePointer = UnsafeMutablePointer<CompositionLane>.allocate(capacity: 1)
      lanePointer.initialize(to: lane)
      let devices: [UInt16] = [0x0100]
      var storage = [GpuAmdViSharedVirtualSlot](repeating: GpuAmdViSharedVirtualSlot(), count: 16)

      devices.withUnsafeBufferPointer { deviceList in
        storage.withUnsafeMutableBufferPointer { slots in
          guard
            var hardware = GpuAmdViSharedVirtualHardware(
              group: sharedGroup, domain: domainPointer, unit: unit, memory: memoryPointer,
              registers: registersPointer, tables: tablesPointer, lane: lanePointer,
              devices: deviceList, slots: slots)
          else { return XCTFail("adapter construction refused fixed storage") }
          let proof = host.consent(process: client.id)
          do {
            var space = try GpuSharedVirtualSpace(
              process: client, memorySpace: host.memorySpace(client), consent: proof,
              validateLease: { $0 == proof.lease }, validateConsent: { $0 == proof },
              context: 44, device: 55, slotEpoch: 3, geometry: host.geometry,
              storage: host.records(), domain: &host.domain.pointee, bindings: host.table.pointee,
              hardware: &hardware)
            let pasid = space.pasid
            XCTAssertEqual(tables.roots.count, 1, "the process tables were not pinned once")

            XCTAssertNotNil(reach(machine, pasid, page: 0, write: true))
            XCTAssertNotNil(reach(machine, pasid, page: 8, write: false))
            XCTAssertNil(
              reach(machine, pasid, page: 8, write: true),
              "the device could write a read-only mapping")
            XCTAssertNil(reach(machine, pasid, page: 18, write: false), "unmapped page")
            XCTAssertNotNil(host.service(pasid: pasid, page: 0, .deviceWrite))
            XCTAssertNotNil(host.service(pasid: pasid, page: 8, .deviceRead))
            XCTAssertNil(host.service(pasid: pasid, page: 8, .deviceWrite))
            XCTAssertNil(host.service(pasid: pasid, page: 18, .deviceRead))
            XCTAssertNotNil(
              space.map(
                allocation: allocation, memory: writableHeader, address: sharedBase,
                allocationOffset: 0, bytes: UInt64(pageBytes),
                access: GpuTranslationAccess(read: true, write: true, execute: false)!,
                userSpace: host.user.pointee, memory: host.memory.memory))
            XCTAssertNil(
              space.map(
                allocation: allocation, memory: readOnlyHeader,
                address: sharedBase + 8 * UInt64(pageBytes),
                allocationOffset: 0, bytes: UInt64(pageBytes),
                access: GpuTranslationAccess(read: true, write: true, execute: false)!,
                userSpace: host.user.pointee, memory: host.memory.memory),
              "the device could write where the process cannot")

            lane.stop = .uncertain
            XCTAssertFalse(
              space.retire(
                domain: &host.domain.pointee, bindings: host.table.pointee,
                hardware: &hardware))
            XCTAssertNotNil(reach(machine, pasid, page: 0, write: true))
            XCTAssertTrue(tables.releases.isEmpty, "an uncertain stop released the pin")

            lane.stop = .complete
            XCTAssertTrue(
              space.retire(
                domain: &host.domain.pointee, bindings: host.table.pointee,
                hardware: &hardware))
            XCTAssertEqual(lane.events, ["stop\(pasid)", "stop\(pasid)", "drain\(pasid)"])
            XCTAssertEqual(tables.releases, [host.memorySpace(client)], "the exact pin was not released")
            XCTAssertNil(
              reach(machine, pasid, page: 0, write: false),
              "the context still walked after release")
            XCTAssertNil(
              host.request(pasid: pasid, page: 0, .deviceRead),
              "the memory manager kept a retired binding")
            XCTAssertTrue(
              machine.order.contains("c3"), "no PASID invalidation evidence reached the unit")
            XCTAssertTrue(
              machine.order.contains("c4"), "no device-cache invalidation evidence reached the unit")
          } catch {
            XCTFail("the space was refused: \(error)")
          }
        }
      }
      XCTAssertTrue(
        binding.retire(
          deviceStoppedAndDrained: true, unit: unit,
          memory: &memoryPointer.pointee, registers: &registersPointer.pointee))
    }
  }
}

extension GpuAmdViSharedVirtualCompositionTests {
  /// Slot revocation (`SvaDomain.retireAll`) drives the same mandatory
  /// retirement through the adapter; the space then only withdraws what is
  /// left, the exact pin is released once, and the freed PASID can be bound
  /// again by another consenting process.
  func testSlotRevocationRetiresThroughTheAdapterAndThePasidIsReusable() {
    withChargedClient { client, sibling, _ in
      let host = SharedHost()
      let (writable, _) = host.object()
      XCTAssertNotNil(host.map(writable, at: 0))

      let machine = Machine()
      machine.shareAddressSpaces()
      let memoryPointer = UnsafeMutablePointer<Memory>.allocate(capacity: 1)
      memoryPointer.initialize(to: Memory(m: machine))
      let registersPointer = UnsafeMutablePointer<Registers>.allocate(capacity: 1)
      registersPointer.initialize(to: Registers(m: machine))
      guard
        let unit = AmdViUnit(
          registerBytes: 0x4000, deviceBits: 16, ats: true,
          registers: &registersPointer.pointee, memory: &memoryPointer.pointee)
      else { return XCTFail("the unit was refused") }
      XCTAssertTrue(
        unit.start(
          allDevicesBlocked: true, registers: &registersPointer.pointee,
          memory: &memoryPointer.pointee))
      let domainPointer = UnsafeMutablePointer<AmdViSharedDomain>.allocate(capacity: 1)
      guard
        let sharedDomain = AmdViSharedDomain(
          id: 1, pasidBits: 4, unit: unit, memory: &memoryPointer.pointee)
      else { return XCTFail("the domain was refused") }
      domainPointer.initialize(to: sharedDomain)
      guard var binding = domainPointer.pointee.bind(
        device: 0x0100, ats: true, unit: unit, memory: &memoryPointer.pointee)
      else { return XCTFail("the device was not bound to the domain") }
      XCTAssertTrue(
        binding.activate(
          unit: unit, memory: &memoryPointer.pointee, registers: &registersPointer.pointee))

      let tables = CompositionTables(machine)
      for at in 0..<32 {
        let address = sharedBase + UInt64(at * pageBytes)
        guard let info = host.user.pointee.lookup(address, write: false, execute: false)
        else { continue }
        tables.pages.append((address: address, writable: info.protection == .readWrite))
      }
      let lane = CompositionLane()
      let tablesPointer = UnsafeMutablePointer<CompositionTables>.allocate(capacity: 1)
      tablesPointer.initialize(to: tables)
      let lanePointer = UnsafeMutablePointer<CompositionLane>.allocate(capacity: 1)
      lanePointer.initialize(to: lane)
      let devices: [UInt16] = [0x0100]
      var storage = [GpuAmdViSharedVirtualSlot](repeating: GpuAmdViSharedVirtualSlot(), count: 16)

      devices.withUnsafeBufferPointer { deviceList in
        storage.withUnsafeMutableBufferPointer { slots in
          guard
            var hardware = GpuAmdViSharedVirtualHardware(
              group: sharedGroup, domain: domainPointer, unit: unit, memory: memoryPointer,
              registers: registersPointer, tables: tablesPointer, lane: lanePointer,
              devices: deviceList, slots: slots)
          else { return XCTFail("adapter construction refused fixed storage") }

          func open(_ process: ProcessKey) -> GpuSharedVirtualSpace? {
            let proof = host.consent(process: process.id)
            return try? GpuSharedVirtualSpace(
              process: process, memorySpace: host.memorySpace(process), consent: proof,
              validateLease: { $0 == proof.lease }, validateConsent: { $0 == proof },
              context: 44, device: 55, slotEpoch: 3, geometry: host.geometry,
              storage: host.records(), domain: &host.domain.pointee, bindings: host.table.pointee,
              hardware: &hardware)
          }
          guard var space = open(client) else { return XCTFail("the space was refused") }
          let pasid = space.pasid
          XCTAssertNotNil(
            machine.reach(0x0100, sharedBase, write: true, ats: true, pasid: pasid),
            "the live space did not walk")

          // The slot is revoked: the domain retires every binding through
          // the adapter in the mandatory order.
          XCTAssertTrue(
            host.domain.pointee.retireAll(
              stopRequests: { hardware.retire(.stoppingRequests, group: $0, pasid: $1) },
              detach: { hardware.retire(.detaching, group: $0, pasid: $1) },
              invalidateIotlb: { hardware.retire(.invalidatingIotlb, group: $0, pasid: $1) },
              invalidateAtc: { hardware.retire(.invalidatingAtc, group: $0, pasid: $1) },
              drainWrites: { hardware.retire(.drainingWrites, group: $0, pasid: $1) },
              releasePageTables: { hardware.retire(.releasingPageTables, group: $0, pasid: $1) }))
          XCTAssertEqual(lane.events, ["stop\(pasid)", "drain\(pasid)"])
          XCTAssertNil(
            machine.reach(0x0100, sharedBase, write: false, ats: true, pasid: pasid),
            "the revoked context still walked")

          // The space's own retirement now only withdraws what is left; the
          // pin was released exactly once, by the domain's retirement.
          XCTAssertTrue(
            space.retire(domain: &host.domain.pointee, bindings: host.table.pointee,
              hardware: &hardware))
          XCTAssertTrue(space.retired)
          XCTAssertEqual(tables.releases, [host.memorySpace(client)], "the pin was not released exactly once")
          XCTAssertNil(host.request(pasid: pasid, page: 0, .deviceRead))

          // The freed PASID is bound again by another consenting process.
          guard var second = open(sibling) else { return XCTFail("the PASID was not reusable") }
          XCTAssertEqual(second.pasid, pasid, "the retired PASID was not the first free one")
          XCTAssertNotNil(
            machine.reach(0x0100, sharedBase, write: true, ats: true, pasid: second.pasid))
          XCTAssertTrue(
            second.retire(domain: &host.domain.pointee, bindings: host.table.pointee,
              hardware: &hardware))
        }
      }
      XCTAssertTrue(
        binding.retire(
          deviceStoppedAndDrained: true, unit: unit,
          memory: &memoryPointer.pointee, registers: &registersPointer.pointee))
    }
  }
}
