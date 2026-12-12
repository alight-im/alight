import TarwinDevice
import TarwinGPU
import TarwinGPUMemory
import TarwinMM
import TarwinObject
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
      if op == 4 { pendingDevice = !deviceAnswers }
      if op == 2, pendingDevice {
        pendingDevice = false
        commandControl |= 1 << 9
        return
      }
      order.append("c\(op)")
      head = (head + 1) % 256
    }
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
      let depth = UInt32(stage >> 60)
      guard (1...3).contains(depth), id >> [8, 17, 20][Int(depth) - 1] == 0 else { return nil }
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


private struct Tables: GpuRiscvIommuProcessTableProvider {
  var pins = 0, releases = 0
  mutating func pinRiscvIommuProcessTables(of process: UInt64) -> RiscvIommuProcessTables? {
    guard process == 77 else { return nil }
    pins += 1
    return RiscvIommuProcessTables(table: 0x6000_0000, space: 7, mode: .sv39)
  }
  mutating func releaseRiscvIommuProcessTables(of process: UInt64, tables: RiscvIommuProcessTables) {
    XCTAssertEqual(process, 77)
    XCTAssertEqual(tables.space, 7)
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

final class GpuRiscvIommuSharedVirtualHardwareTests: XCTestCase {
  func testAttachAndOrderedRetirementReleaseTheExactPin() {
    let machine = Machine()
    var memory = Memory(m: machine), registers = Registers(m: machine)
    let unit = RiscvIommuUnit(registerBytes: 0x1000, deviceBits: 16, registers: &registers, memory: &memory)!
    XCTAssertTrue(unit.start(allDevicesBlocked: true, registers: &registers, memory: &memory))
    var domain = RiscvIommuDomain(space: 3, processBits: 8, unit: unit, memory: &memory)!
    var tables = Tables(), lane = Lane()
    let devices: [UInt32] = [0x500, 0x501]
    var storage = [GpuRiscvIommuSharedVirtualSlot](repeating: GpuRiscvIommuSharedVirtualSlot(), count: 16)
    devices.withUnsafeBufferPointer { deviceBuffer in
      storage.withUnsafeMutableBufferPointer { slots in
        withUnsafeMutablePointer(to: &domain) { domainPointer in
          withUnsafeMutablePointer(to: &memory) { memoryPointer in
            withUnsafeMutablePointer(to: &registers) { registersPointer in
              withUnsafeMutablePointer(to: &tables) { tablesPointer in
                withUnsafeMutablePointer(to: &lane) { lanePointer in
                  guard var hardware = GpuRiscvIommuSharedVirtualHardware(
                    group: 9, domain: domainPointer, unit: unit, memory: memoryPointer,
                    registers: registersPointer, tables: tablesPointer, lane: lanePointer,
                    devices: deviceBuffer, slots: slots)
                  else { return XCTFail("adapter construction refused fixed storage") }
                  XCTAssertFalse(hardware.attach(group: 8, pasid: 3, process: 77))
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 3, process: 77))

                  machine.order.removeAll()
                  XCTAssertFalse(hardware.invalidateRange(group: 8, pasid: 3, base: 0x6000_0000, size: 4096))
                  XCTAssertFalse(hardware.invalidateRange(group: 9, pasid: 4, base: 0x6000_0000, size: 4096))
                  XCTAssertFalse(hardware.invalidateRange(group: 9, pasid: 3, base: 0x6000_0800, size: 4096))
                  XCTAssertFalse(hardware.invalidateRange(group: 9, pasid: 3, base: 0x6000_0000, size: 0))
                  XCTAssertEqual(machine.order, [])
                  XCTAssertTrue(hardware.invalidateRange(group: 9, pasid: 3, base: 0x6000_0000, size: 8192))
                  XCTAssertEqual(
                    machine.order.filter { $0.hasPrefix("c") },
                    ["c1", "c2", "c4", "c2", "c4", "c2", "c1", "c2", "c4", "c2", "c4", "c2"],
                    "each granule completes its address-space translation and device ATC invalidation")

                  lanePointer.pointee.stop = .uncertain
                  XCTAssertEqual(hardware.retire(.stoppingRequests, group: 9, pasid: 3), .uncertain)
                  XCTAssertEqual(tablesPointer.pointee.releases, 0, "an uncertain step released the pin")
                  lanePointer.pointee.stop = .complete
                  for step in [SvaStep.stoppingRequests, .detaching, .invalidatingIotlb, .invalidatingAtc, .drainingWrites, .releasingPageTables] {
                    XCTAssertEqual(hardware.retire(step, group: 9, pasid: 3), .complete, "\(step)")
                  }
                  XCTAssertEqual(lanePointer.pointee.events, ["stop3", "stop3", "drain3"])
                  XCTAssertEqual(tablesPointer.pointee.releases, 1)
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 3, process: 77), "released process ID not reusable")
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

/// Add `address` to an Sv48 first-stage table set in machine memory,
/// allocating intermediate tables on demand. Entries encode their target as
/// a page number at bit 10. A leaf carries valid+read+user+accessed, plus
/// write+dirty exactly where the process may write.
private func riscvMapPage(
  _ machine: Machine, root: UInt64, address: UInt64, frame: UInt64, writable: Bool
) {
  var table = root
  for shift in [UInt64(39), 30, 21] {
    let slot = table + ((address >> shift) & 511) * 8
    var entry = machine.words[slot, default: 0]
    if entry == 0 {
      let below = machine.next
      machine.next += 4096
      entry = (below >> 12) << 10 | 1
      machine.words[slot] = entry
    }
    table = RiscvIommuWalk.physical(entry)
  }
  machine.words[table + ((address >> 12) & 511) * 8] =
    (frame >> 12) << 10 | 1 | 2 | 1 << 4 | 1 << 6 | (writable ? 4 | 1 << 7 : 0)
}

/// The architecture port's pin of a process's CPU page tables, built in
/// machine memory from the exact mappings the test process holds.
private final class CompositionTables: GpuRiscvIommuProcessTableProvider {
  let machine: Machine
  var pages: [(address: UInt64, writable: Bool)] = []
  var roots: [UInt64: UInt64] = [:]
  var releases: [UInt64] = []
  init(_ machine: Machine) { self.machine = machine }
  func pinRiscvIommuProcessTables(of process: UInt64) -> RiscvIommuProcessTables? {
    guard roots[process] == nil, !pages.isEmpty else { return nil }
    let root = machine.next
    machine.next += 4096
    var frame = UInt64(0x4000_0000)
    for page in pages {
      riscvMapPage(machine, root: root, address: page.address, frame: frame, writable: page.writable)
      frame += 4096
    }
    roots[process] = root
    return RiscvIommuProcessTables(table: root, space: 7, mode: .sv48)
  }
  func releaseRiscvIommuProcessTables(of process: UInt64, tables: RiscvIommuProcessTables) {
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

/// The composition a kernel image runs: `GpuSharedVirtualSpace` over the
/// real RISC-V IOMMU adapter, the real PASID domain of tarwin-device and the
/// real object space, user address space and binding table of tarwin-mm,
/// checked against the independent architectural walk of the unit.
final class GpuRiscvIommuSharedVirtualCompositionTests: XCTestCase {
  private func reach(
    _ machine: Machine, _ pasid: UInt32, page: Int, write: Bool
  ) -> UInt64? {
    machine.reach(0x500, sharedBase + UInt64(page * pageBytes), write: write, process: pasid)
  }

  func testSpaceBindsTranslatesAndRetiresThroughTheRealAdapter() {
    withChargedClient { client, _, allocation in
      let host = SharedHost()
      let (writable, writableHeader) = host.object()
      let (readOnly, readOnlyHeader) = host.object()
      XCTAssertNotNil(host.map(writable, at: 0))
      XCTAssertNotNil(host.map(readOnly, at: 8, .read))

      let machine = Machine()
      let memoryPointer = UnsafeMutablePointer<Memory>.allocate(capacity: 1)
      memoryPointer.initialize(to: Memory(m: machine))
      let registersPointer = UnsafeMutablePointer<Registers>.allocate(capacity: 1)
      registersPointer.initialize(to: Registers(m: machine))
      guard
        let unit = RiscvIommuUnit(
          registerBytes: 0x1000, deviceBits: 16, registers: &registersPointer.pointee,
          memory: &memoryPointer.pointee)
      else { return XCTFail("the unit was refused") }
      XCTAssertTrue(
        unit.start(
          allDevicesBlocked: true, registers: &registersPointer.pointee,
          memory: &memoryPointer.pointee))
      let domainPointer = UnsafeMutablePointer<RiscvIommuDomain>.allocate(capacity: 1)
      guard
        let iommuDomain = RiscvIommuDomain(
          space: 3, processBits: 8, unit: unit, memory: &memoryPointer.pointee)
      else { return XCTFail("the domain was refused") }
      domainPointer.initialize(to: iommuDomain)
      if refused(
        domainPointer.pointee.bind(device: 0x500, ats: unit.ats, unit: unit, memory: &memoryPointer.pointee)
      ) { return XCTFail("the device was not bound to the domain") }

      // The process's CPU page tables as the port pins them: the exact
      // writable/read-only shape of the process's mappings at pin time.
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
      let devices: [UInt32] = [0x500]
      var storage = [GpuRiscvIommuSharedVirtualSlot](repeating: GpuRiscvIommuSharedVirtualSlot(), count: 16)

      devices.withUnsafeBufferPointer { deviceBuffer in
        storage.withUnsafeMutableBufferPointer { slots in
          guard
            var hardware = GpuRiscvIommuSharedVirtualHardware(
              group: sharedGroup, domain: domainPointer, unit: unit, memory: memoryPointer,
              registers: registersPointer, tables: tablesPointer, lane: lanePointer,
              devices: deviceBuffer, slots: slots)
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

            // The device walks the process's own tables through the PASID the
            // kernel chose, and the memory manager's answer for the same
            // device page request agrees with the architectural walk.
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

            // A stalled device lane holds the whole retirement: nothing is
            // detached, the walk still reaches and the pin survives.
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
            XCTAssertFalse(
              machine.order.isEmpty, "no invalidation evidence reached the unit")
          } catch {
            XCTFail("the space was refused: \(error)")
          }
        }
      }
    }
  }
}

extension GpuRiscvIommuSharedVirtualCompositionTests {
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
      let memoryPointer = UnsafeMutablePointer<Memory>.allocate(capacity: 1)
      memoryPointer.initialize(to: Memory(m: machine))
      let registersPointer = UnsafeMutablePointer<Registers>.allocate(capacity: 1)
      registersPointer.initialize(to: Registers(m: machine))
      guard
        let unit = RiscvIommuUnit(
          registerBytes: 0x1000, deviceBits: 16, registers: &registersPointer.pointee,
          memory: &memoryPointer.pointee)
      else { return XCTFail("the unit was refused") }
      XCTAssertTrue(
        unit.start(
          allDevicesBlocked: true, registers: &registersPointer.pointee,
          memory: &memoryPointer.pointee))
      let domainPointer = UnsafeMutablePointer<RiscvIommuDomain>.allocate(capacity: 1)
      guard
        let iommuDomain = RiscvIommuDomain(
          space: 3, processBits: 8, unit: unit, memory: &memoryPointer.pointee)
      else { return XCTFail("the domain was refused") }
      domainPointer.initialize(to: iommuDomain)
      if refused(
        domainPointer.pointee.bind(device: 0x500, ats: unit.ats, unit: unit, memory: &memoryPointer.pointee)
      ) { return XCTFail("the device was not bound to the domain") }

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
      let devices: [UInt32] = [0x500]
      var storage = [GpuRiscvIommuSharedVirtualSlot](repeating: GpuRiscvIommuSharedVirtualSlot(), count: 16)

      devices.withUnsafeBufferPointer { deviceBuffer in
        storage.withUnsafeMutableBufferPointer { slots in
          guard
            var hardware = GpuRiscvIommuSharedVirtualHardware(
              group: sharedGroup, domain: domainPointer, unit: unit, memory: memoryPointer,
              registers: registersPointer, tables: tablesPointer, lane: lanePointer,
              devices: deviceBuffer, slots: slots)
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
            machine.reach(0x500, sharedBase, write: true, process: pasid),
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
            machine.reach(0x500, sharedBase, write: false, process: pasid),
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
          XCTAssertNotNil(machine.reach(0x500, sharedBase, write: true, process: second.pasid))
          XCTAssertTrue(
            second.retire(domain: &host.domain.pointee, bindings: host.table.pointee,
              hardware: &hardware))
        }
      }
    }
  }
}
