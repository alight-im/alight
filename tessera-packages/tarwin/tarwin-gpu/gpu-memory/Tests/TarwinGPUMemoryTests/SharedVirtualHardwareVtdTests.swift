import TarwinDevice
import TarwinGPU
import TarwinGPUMemory
import TarwinMM
import TarwinObject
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


private struct Tables: GpuVtdProcessTableProvider {
  var pins = 0, releases = 0
  mutating func pinVtdProcessTables(of process: UInt64) -> VtdProcessTables? {
    guard process == 77 else { return nil }
    pins += 1
    return VtdProcessTables(table: 0x6000_0000, fiveLevel: false)
  }
  mutating func releaseVtdProcessTables(of process: UInt64, tables: VtdProcessTables) {
    XCTAssertEqual(process, 77)
    XCTAssertEqual(tables.table, 0x6000_0000)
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

final class GpuVtdSharedVirtualHardwareTests: XCTestCase {
  func testAttachAndOrderedRetirementReleaseTheExactPin() {
    let machine = Machine()
    var memory = Memory(m: machine), registers = Registers(m: machine)
    let unit = VtdScalableUnit(registerBytes: 0x1000, physicalBits: 46, registers: &registers, memory: &memory)!
    XCTAssertTrue(unit.start(allRequestersBlocked: true, registers: &registers, memory: &memory))
    var domain = VtdScalableDomain(id: 1, pasidBits: 4, unit: unit, memory: &memory)!
    var tables = Tables(), lane = Lane()
    let requesters: [UInt16] = [0x0100, 0x0200]
    var storage = [GpuVtdSharedVirtualSlot](repeating: GpuVtdSharedVirtualSlot(), count: 16)
    requesters.withUnsafeBufferPointer { devices in
      storage.withUnsafeMutableBufferPointer { slots in
        withUnsafeMutablePointer(to: &domain) { domainPointer in
          withUnsafeMutablePointer(to: &memory) { memoryPointer in
            withUnsafeMutablePointer(to: &registers) { registersPointer in
              withUnsafeMutablePointer(to: &tables) { tablesPointer in
                withUnsafeMutablePointer(to: &lane) { lanePointer in
                  guard var hardware = GpuVtdSharedVirtualHardware(
                    group: 9, domain: domainPointer, unit: unit, memory: memoryPointer,
                    registers: registersPointer, tables: tablesPointer, lane: lanePointer,
                    requesters: devices, slots: slots)
                  else { return XCTFail("adapter construction refused fixed storage") }
                  XCTAssertFalse(hardware.attach(group: 8, pasid: 3, process: 77))
                  XCTAssertFalse(hardware.attach(group: 9, pasid: 3, process: 78))
                  XCTAssertTrue(hardware.attach(group: 9, pasid: 3, process: 77))
                  XCTAssertFalse(hardware.attach(group: 9, pasid: 3, process: 77), "occupied PASID")
                  XCTAssertEqual(tablesPointer.pointee.pins, 1)

                  machine.invalidationDescriptors.removeAll()
                  XCTAssertFalse(hardware.invalidateRange(group: 8, pasid: 3, base: 0x6000_0000, size: 4096))
                  XCTAssertFalse(hardware.invalidateRange(group: 9, pasid: 4, base: 0x6000_0000, size: 4096))
                  XCTAssertFalse(hardware.invalidateRange(group: 9, pasid: 3, base: 0x6000_0001, size: 4096))
                  XCTAssertFalse(hardware.invalidateRange(group: 9, pasid: 3, base: 0x6000_0000, size: 0))
                  XCTAssertTrue(machine.invalidationDescriptors.isEmpty)
                  XCTAssertTrue(hardware.invalidateRange(group: 9, pasid: 3, base: 0x6000_0000, size: 8192))
                  XCTAssertEqual(
                    machine.invalidationDescriptors.map { $0.low & 15 },
                    [6, 5, 8, 5, 8, 5, 6, 5, 8, 5, 8, 5],
                    "each granule completes its PASID translation and requester ATC invalidation")
                  XCTAssertEqual(machine.invalidationDescriptors[0].high, 0x6000_0000)
                  XCTAssertEqual(machine.invalidationDescriptors[6].high, 0x6000_1000)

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

/// Add `address` to a four-level first-stage table set in machine memory,
/// allocating intermediate tables on demand. Leaf entries carry the exact
/// permission bits the unit tests' own builder uses: read bit 0, write
/// bit 1, user bit 2.
private func vtdMapPage(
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

/// The architecture port's pin of a process's CPU page tables. The tables it
/// answers are built in machine memory from the exact mappings the test
/// process holds, as the CPU's own translation of the same address space
/// would encode them.
private final class CompositionTables: GpuVtdProcessTableProvider {
  let machine: Machine
  var pages: [(address: UInt64, writable: Bool)] = []
  var roots: [UInt64: UInt64] = [:]
  var releases: [UInt64] = []
  init(_ machine: Machine) { self.machine = machine }
  func pinVtdProcessTables(of process: UInt64) -> VtdProcessTables? {
    guard roots[process] == nil, !pages.isEmpty else { return nil }
    let root = machine.next
    machine.next += 4096
    var frame = UInt64(0x4000_0000)
    for page in pages {
      vtdMapPage(machine, root: root, address: page.address, frame: frame, writable: page.writable)
      frame += 4096
    }
    roots[process] = root
    return VtdProcessTables(table: root, fiveLevel: false)
  }
  func releaseVtdProcessTables(of process: UInt64, tables: VtdProcessTables) {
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
/// real VT-d adapter, the real PASID domain of tarwin-device and the real
/// object space, user address space and binding table of tarwin-mm, checked
/// against the independent architectural walk of the unit.
final class GpuVtdSharedVirtualCompositionTests: XCTestCase {
  private func reach(
    _ machine: Machine, _ pasid: UInt32, page: Int, write: Bool
  ) -> UInt64? {
    machine.reach(0x0100, sharedBase + UInt64(page * pageBytes), write: write, pasid: pasid)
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
        let unit = VtdScalableUnit(
          registerBytes: 0x1000, physicalBits: 46, registers: &registersPointer.pointee,
          memory: &memoryPointer.pointee)
      else { return XCTFail("the unit was refused") }
      XCTAssertTrue(
        unit.start(
          allRequestersBlocked: true, registers: &registersPointer.pointee,
          memory: &memoryPointer.pointee))
      let domainPointer = UnsafeMutablePointer<VtdScalableDomain>.allocate(capacity: 1)
      guard
        let scalableDomain = VtdScalableDomain(
          id: 1, pasidBits: 4, unit: unit, memory: &memoryPointer.pointee)
      else { return XCTFail("the domain was refused") }
      domainPointer.initialize(to: scalableDomain)
      if refused(
        domainPointer.pointee.bind(requester: 0x0100, deviceTlb: unit.deviceTlb, unit: unit, memory: &memoryPointer.pointee)
      ) { return XCTFail("the requester was not bound to the domain") }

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
      let requesters: [UInt16] = [0x0100]
      var storage = [GpuVtdSharedVirtualSlot](repeating: GpuVtdSharedVirtualSlot(), count: 16)

      requesters.withUnsafeBufferPointer { devices in
        storage.withUnsafeMutableBufferPointer { slots in
          guard
            var hardware = GpuVtdSharedVirtualHardware(
              group: sharedGroup, domain: domainPointer, unit: unit, memory: memoryPointer,
              registers: registersPointer, tables: tablesPointer, lane: lanePointer,
              requesters: devices, slots: slots)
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
              machine.invalidationDescriptors.isEmpty,
              "no invalidation evidence reached the unit")
          } catch {
            XCTFail("the space was refused: \(error)")
          }
        }
      }
    }
  }
}

extension GpuVtdSharedVirtualCompositionTests {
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
        let unit = VtdScalableUnit(
          registerBytes: 0x1000, physicalBits: 46, registers: &registersPointer.pointee,
          memory: &memoryPointer.pointee)
      else { return XCTFail("the unit was refused") }
      XCTAssertTrue(
        unit.start(
          allRequestersBlocked: true, registers: &registersPointer.pointee,
          memory: &memoryPointer.pointee))
      let domainPointer = UnsafeMutablePointer<VtdScalableDomain>.allocate(capacity: 1)
      guard
        let scalableDomain = VtdScalableDomain(
          id: 1, pasidBits: 4, unit: unit, memory: &memoryPointer.pointee)
      else { return XCTFail("the domain was refused") }
      domainPointer.initialize(to: scalableDomain)
      if refused(
        domainPointer.pointee.bind(requester: 0x0100, deviceTlb: unit.deviceTlb, unit: unit, memory: &memoryPointer.pointee)
      ) { return XCTFail("the requester was not bound to the domain") }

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
      let requesters: [UInt16] = [0x0100]
      var storage = [GpuVtdSharedVirtualSlot](repeating: GpuVtdSharedVirtualSlot(), count: 16)

      requesters.withUnsafeBufferPointer { devices in
        storage.withUnsafeMutableBufferPointer { slots in
          guard
            var hardware = GpuVtdSharedVirtualHardware(
              group: sharedGroup, domain: domainPointer, unit: unit, memory: memoryPointer,
              registers: registersPointer, tables: tablesPointer, lane: lanePointer,
              requesters: devices, slots: slots)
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
            machine.reach(0x0100, sharedBase, write: true, pasid: pasid),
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
            machine.reach(0x0100, sharedBase, write: false, pasid: pasid),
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
          XCTAssertNotNil(machine.reach(0x0100, sharedBase, write: true, pasid: second.pasid))
          XCTAssertTrue(
            second.retire(domain: &host.domain.pointee, bindings: host.table.pointee,
              hardware: &hardware))
        }
      }
    }
  }
}
