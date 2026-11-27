import TarwinKMetal
import TarwinKMetalTvGpu
import GuestPlatform
import GuestSuite
import KCore
import Synchronization
import TarwinABI
import TarwinGPU
import TarwinObject
import TarwinSyscall
import TvGpuGuest

// On-target cases for the GPU suite (Tarwin.md sections 22 and 34.1). Each
// runs the kernel's own GPU code, built in the kernel's language mode, on the
// booted image; the cross-processor parts put the two ends of a shared
// structure on different processors, connected only by that structure.
//
// `gpu.doorbell-revocation` is in GpuDoorbell.swift: it needs a kernel and a
// client beneath the image, which only the aarch64 machine can host.

// MARK: - Shared fixtures

/// A spin lock for the cross-processor parts. Every kernel structure used
/// here documents that its caller holds the owning lock.
private struct SpinLock: ~Copyable {
  private let word = KernelAtomicUInt32(0)
  borrowing func lock() {
    while !word.compareExchangeAcquire(expected: 0, desired: 1).exchanged { guestRelax() }
  }
  borrowing func unlock() { word.storeRelease(0) }
}

/// Spins until `done` holds. A bound keeps a broken peer from hanging the
/// whole run: the case fails instead, and the run goes on to the next one.
private func spin(_ done: () -> Bool) -> Bool {
  var turns: UInt64 = 0
  while !done() {
    turns &+= 1
    if turns > 4_000_000_000 { return false }
    guestRelax()
  }
  return true
}

private func block(_ bytes: Int, fill: UInt8 = 0) -> UnsafeMutableRawBufferPointer {
  let pointer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
  pointer.initializeMemory(as: UInt8.self, repeating: fill)
  return pointer
}

private func objectHeader(
  _ ids: borrowing KoidSource, job: UInt64, kind: UInt32, rights: UInt64
) -> UnsafeMutablePointer<ObjectHeader>? {
  guard let value = ObjectHeader(source: ids, ownerJob: job, kind: kind, maximumRights: rights)
  else { return nil }
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(to: value)
  return pointer
}

private func destroy(_ context: inout CaseContext, _ pointer: UnsafeMutablePointer<ObjectHeader>) {
  context.expect(pointer.pointee.release() == .destroy, "the last reference destroys the object")
  pointer.deinitialize(count: 1)
  pointer.deallocate()
}

private func installed(_ result: HandleMutation) -> UInt64? {
  if case .installed(let name) = result { return name }
  return nil
}

/// A job tree with a root job, one child job holding the client process and a
/// sibling process in the root job, and the driver's handle table: the
/// accounting state GPU memory is charged into (section 13.13).
private func withAccounting(
  _ context: inout CaseContext, entitlements: UInt64 = 0, footprint: UInt64 = 16384,
  _ body: (
    inout CaseContext, inout ProcessExecution, inout HandleTable, inout JobTree, JobKey,
    ProcessKey, UnsafePointer<ObjectHeader>
  ) -> Void
) {
  let ids = KoidSource()
  let policy = JobLimits(
    processes: 4, threadsPerProcess: 2, handlesPerProcess: 8,
    footprint: footprint, cpuShare: 50, maxQos: 3, jetsamBand: 3, ioRank: 2,
    entitlements: entitlements, denials: 0, killOnClose: false)
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 2)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 2)
  let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
  let clientCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let driverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  threads.initialize(repeating: ThreadSlot())
  defer {
    clientCells.deinitialize()
    clientCells.deallocate()
    driverCells.deinitialize()
    driverCells.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
    members.deinitialize()
    members.deallocate()
    threads.deinitialize()
    threads.deallocate()
  }
  guard let root = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0),
    var tree = JobTree(jobs: jobs, members: members, root: root, limits: policy),
    let childHeader = ObjectHeader(
      source: ids, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0),
    let child = tree.create(childHeader, under: tree.root, policy: policy),
    let process = objectHeader(ids, job: child.id, kind: TarwinKind.process, rights: 0x300),
    let sibling = objectHeader(ids, job: tree.root.id, kind: TarwinKind.process, rights: 0x300)
  else { return context.fail("the job tree could not be built") }
  guard
    var client = ProcessExecution(
      header: process, job: child, tree: tree, slots: threads, cells: clientCells, salt: 1,
      executableEntitlements: entitlements),
    let siblingKey = tree.attach(sibling.pointee, to: tree.root),
    var driver = HandleTable(storage: driverCells, salt: 2)
  else { return context.fail("the client process could not be built") }
  body(&context, &client, &driver, &tree, child, siblingKey, UnsafePointer(sibling))
  var stray = false
  driver.drain { _ in stray = true }
  context.expect(!stray, "the driver's handles held no final reference")
  _ = tree.detach(client.member)
  _ = tree.detach(siblingKey)
  destroy(&context, process)
  destroy(&context, sibling)
}

private func kmetalEntitlement() -> UInt64 { TarwinEntitlement.kmetal(0) ?? 0 }

/// One Memory, DmaBuffer and IommuDomain object: what a system-memory GPU
/// allocation is composed from.
private struct DmaObjects {
  let memory: UnsafeMutablePointer<ObjectHeader>
  let buffer: UnsafeMutablePointer<ObjectHeader>
  let domain: UnsafeMutablePointer<ObjectHeader>

  init?() {
    let ids = KoidSource()
    guard let memory = objectHeader(ids, job: 0, kind: TarwinKind.memory, rights: 0x300),
      let buffer = objectHeader(ids, job: 0, kind: TarwinKind.dmaBuffer, rights: 0x300),
      let domain = objectHeader(ids, job: 0, kind: TarwinKind.iommuDomain, rights: 0x300)
    else { return nil }
    self.memory = memory
    self.buffer = buffer
    self.domain = domain
  }

  func release(_ context: inout CaseContext) {
    destroy(&context, memory)
    destroy(&context, buffer)
    destroy(&context, domain)
  }

  func facts(
    mapping: UInt64 = 77, device: UInt64 = 55, offset: UInt64 = 0, bytes: UInt64,
    ioAddress: UInt64 = 0x80_0000, access: GpuSystemMemoryAccess = .both
  ) -> GpuSystemMemoryMappingFacts? {
    GpuSystemMemoryMappingFacts(
      mapping: mapping, buffer: buffer.pointee.koid, memory: memory.pointee.koid,
      domain: domain.pointee.koid, device: device, offset: offset, bytes: bytes,
      ioAddress: ioAddress, access: access)
  }
}

// MARK: - gpu.memory-charging

private func memoryCharging(_ context: inout CaseContext) {
  withAccounting(&context) { context, client, driver, tree, child, sibling, siblingHeader in
    // The client's handle carries neither Manage nor Inspect (TW-037); the
    // sibling's carries both and still names the wrong process.
    guard let name = installed(driver.install(client.header, rights: 0)),
      let wrong = installed(driver.install(siblingHeader, rights: 0x300)),
      var system = GpuAllocation(id: 7, bytes: 4096, backing: .system),
      var local = GpuAllocation(id: 8, bytes: 8192, backing: .deviceLocal),
      var extra = GpuAllocation(id: 9, bytes: 1, backing: .deviceLocal)
    else { return context.fail("the driver's handles could not be installed") }
    var retired = false
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retired = true }
    var gpu = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
    context.expect(tree.resizeFootprint(client.member, to: 2048), "the client holds private memory")
    context.expect(tree.resizeFootprint(sibling, to: 8192), "a sibling holds private memory")

    // Only a live handle to the process that owns the ledger charges it,
    // whatever rights a handle to another process carries.
    context.expect(
      !gpu.charge(
        &system, client: client, name: wrong, driver: driver.reader, nonGpu: 2048, tree: tree,
        retire: retire), "a handle to another process does not charge the client")
    context.expect(tree.usage(child)?.footprint == 2048, "a refused charge changes no footprint")

    context.expect(
      gpu.charge(
        &system, client: client, name: name, driver: driver.reader, nonGpu: 2048, tree: tree,
        retire: retire), "a handle with no rights charges system GPU memory to the client")
    context.expect(
      !gpu.charge(
        &system, client: client, name: name, driver: driver.reader, nonGpu: 2048, tree: tree,
        retire: retire), "one allocation is charged once")
    context.expect(
      !gpu.charge(
        &local, client: client, name: name, driver: driver.reader, nonGpu: 2048, tree: tree,
        retire: retire), "a charge that would pass an ancestor's limit is refused")
    context.expect(gpu.used == 4096 && gpu.count == 1, "the ledger holds exactly the one charge")
    context.expect(
      tree.usage(child)?.footprint == 6144, "the client's job carries private plus GPU memory")
    context.expect(
      tree.usage(tree.root)?.footprint == 14336, "the root job carries every descendant's memory")

    context.expect(tree.resizeFootprint(sibling, to: 0), "the sibling gives its memory back")
    context.expect(
      gpu.charge(
        &local, client: client, name: name, driver: driver.reader, nonGpu: 2048, tree: tree,
        retire: retire), "device-local memory is charged like system memory")
    context.expect(
      !gpu.charge(
        &extra, client: client, name: name, driver: driver.reader, nonGpu: 2048, tree: tree,
        retire: retire), "the ledger's object limit holds")
    context.expect(system.chargedProcess == client.member, "the allocation names who paid for it")

    // The charge outlives the driver's handle and ends only when the
    // allocation's references have drained.
    context.expect(driver.close(name, retire: retire), "the driver closes its process handle")
    context.expect(
      !gpu.release(&system, nonGpu: 2048, tree: tree, isRetired: { _ in false }),
      "memory with live references stays charged")
    context.expect(tree.usage(child)?.footprint == 14336, "an undrained release changes nothing")
    context.expect(
      tree.resizeFootprint(client.member, to: 15360), "the client's private memory grows meanwhile")
    context.expect(
      gpu.release(&system, nonGpu: 3072, tree: tree, isRetired: { $0 == 7 }),
      "drained memory is uncharged")
    var asked = false
    context.expect(
      !gpu.release(
        &system, nonGpu: 3072, tree: tree,
        isRetired: { _ in
          asked = true
          return true
        }) && !asked, "an allocation is uncharged once")
    context.expect(
      tree.usage(child)?.footprint == 11264, "uncharging keeps the private memory's charge")
    context.expect(
      gpu.release(&local, nonGpu: 3072, tree: tree, isRetired: { $0 == 8 }),
      "the device-local allocation is uncharged")
    context.expect(
      tree.usage(tree.root)?.footprint == 3072 && gpu.used == 0,
      "every GPU charge is gone from every ancestor")
    context.expect(driver.close(wrong, retire: retire), "the driver closes the sibling's handle")
    context.expect(!retired, "no process object was retired under a live process")
  }
  context.completeBehavior()
}

// MARK: - gpu.device-local-aperture

private func deviceLocalAperture(_ context: inout CaseContext) {
  context.expect(
    GpuMemoryAperture(deviceBase: 3, deviceBytes: 4096, pageBytes: 4096) == nil,
    "an unaligned aperture base is refused")
  context.expect(
    GpuMemoryAperture(deviceBase: 0x1000, deviceBytes: 4095, pageBytes: 4096) == nil,
    "an aperture of a partial page is refused")
  context.expect(
    GpuMemoryAperture(deviceBase: UInt64.max - 2048, deviceBytes: 4096, pageBytes: 4096) == nil,
    "an aperture wrapping the address space is refused")
  context.expect(
    GpuMemoryAperture(
      deviceBase: 0x1_0000, deviceBytes: 0x1_0000, cpuBase: 0x1_f000, cpuBytes: 0x2000,
      pageBytes: 4096) == nil, "a CPU window running past the aperture is refused")
  context.expect(
    GpuMemoryAperture(
      deviceBase: 0x1_0000, deviceBytes: 0x1_0000, cpuBase: 0x8000, cpuBytes: 0x1000,
      pageBytes: 4096) == nil, "a CPU window outside the aperture is refused")

  withAccounting(&context, footprint: 1 << 30) { context, client, driver, tree, child, _, _ in
    let ids = KoidSource()
    let records = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: 3)
    records.initialize(repeating: DeviceMemoryRecord())
    defer {
      records.deinitialize()
      records.deallocate()
    }
    guard
      let aperture = GpuMemoryAperture(
        deviceBase: 0x10_0000, deviceBytes: 0x10_0000, cpuBase: 0x14_0000, cpuBytes: 0x8000,
        pageBytes: 0x1000),
      let name = installed(driver.install(client.header, rights: 0x200)),
      let memory = objectHeader(ids, job: 0, kind: TarwinKind.memory, rights: 0x300),
      let stranger = objectHeader(ids, job: 0, kind: TarwinKind.dmaBuffer, rights: 0x300)
    else { return context.fail("the aperture could not be built") }
    defer {
      destroy(&context, memory)
      destroy(&context, stranger)
    }
    context.expect(
      DeviceMemoryTable(storage: records, aperture: aperture, device: 0) == nil,
      "a table for no device is refused")
    guard var table = DeviceMemoryTable(storage: records, aperture: aperture, device: 55) else {
      return context.fail("clean table storage was refused")
    }
    context.expect(
      !table.register(base: 0x10_0800, bytes: 0x1000, cpuVisible: false),
      "an unaligned object is refused")
    context.expect(
      !table.register(base: 0x10_0000, bytes: 0x1800, cpuVisible: false),
      "an object of a partial page is refused")
    context.expect(
      !table.register(base: 0x10_0000, bytes: 0x11_0000, cpuVisible: false),
      "an object larger than the aperture is refused")
    context.expect(
      !table.register(base: 0x10_0000, bytes: 0x1000, cpuVisible: true),
      "a CPU-visible object outside the CPU window is refused")
    context.expect(
      table.register(base: 0x18_0000, bytes: 0x2000, cpuVisible: false)
        && table.register(base: 0x10_0000, bytes: 0x1000, cpuVisible: false)
        && table.register(base: 0x14_0000, bytes: 0x1000, cpuVisible: true),
      "objects inside the aperture register")
    context.expect(
      !table.register(base: 0x18_1000, bytes: 0x1000, cpuVisible: false)
        && !table.register(base: 0xf_f000, bytes: 0x2000, cpuVisible: false)
        && !table.register(base: 0x13_f000, bytes: 0x2000, cpuVisible: false),
      "an object overlapping a registered one or the aperture's edge is refused")
    context.expect(table.count == 3, "refused registrations left no record")
    context.expect(
      table.lookup(base: 0x14_0000, bytes: 0x1000)?.cpuVisible == true
        && table.lookup(base: 0x14_0000, bytes: 0x2000) == nil,
      "an object is found by its exact extent only")

    // VRAM is a physical memory object over the aperture: charged once, bound
    // once, and aliased by CPU mappings that charge nothing more.
    var retired = false
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retired = true }
    var gpu = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
    guard var vram = GpuAllocation(id: 21, bytes: 0x1000, backing: .deviceLocal),
      var hidden = GpuAllocation(id: 22, bytes: 0x1000, backing: .deviceLocal),
      let readWrite = GpuDeviceCpuAccess(read: true, write: true)
    else { return context.fail("the allocations could not be built") }
    context.expect(
      !table.bindAllocation(&vram, base: 0x14_0000, memoryObject: memory),
      "uncharged memory does not bind to an aperture object")
    context.expect(
      gpu.charge(
        &vram, client: client, name: name, driver: driver.reader, nonGpu: 0, tree: tree,
        retire: retire)
        && gpu.charge(
          &hidden, client: client, name: name, driver: driver.reader, nonGpu: 0, tree: tree,
          retire: retire), "device-local memory is charged to the client")
    context.expect(
      !table.bindAllocation(&vram, base: 0x14_0000, memoryObject: stranger),
      "an object that is not a Memory object does not back VRAM")
    context.expect(
      !table.bindAllocation(&vram, base: 0x18_0000, memoryObject: memory),
      "an allocation binds only to an object of its exact size")
    context.expect(
      table.bindAllocation(&vram, base: 0x14_0000, memoryObject: memory),
      "charged memory binds to its aperture object")
    context.expect(
      !table.bindAllocation(&hidden, base: 0x14_0000, memoryObject: memory),
      "one aperture object backs one allocation")
    context.expect(
      table.bindAllocation(&hidden, base: 0x10_0000, memoryObject: memory),
      "a second allocation binds to its own object")

    var installs = 0
    func map(_ allocation: borrowing GpuAllocation, _ base: UInt64, _ install: Bool)
      -> GpuDeviceCpuMapping?
    {
      table.mapCpu(
        allocation: allocation, memoryBase: base, memoryBytes: 0x1000, process: client.member,
        context: 44, slotEpoch: 9, access: readWrite,
        installNeverExecutableDeviceMemory: { _ in
          installs &+= 1
          return install
        })
    }
    context.expect(
      map(hidden, 0x10_0000, true) == nil && installs == 0,
      "memory outside the CPU window is never mapped into a process")
    context.expect(
      map(vram, 0x14_0000, false) == nil && installs == 1,
      "a mapping the platform could not install is not recorded")
    guard let first = map(vram, 0x14_0000, true), let second = map(vram, 0x14_0000, true) else {
      return context.fail("CPU-visible VRAM could not be mapped")
    }
    context.expect(first.alias != second.alias, "each CPU alias has its own identity")
    context.expect(
      gpu.used == 0x2000 && tree.usage(child)?.footprint == 0x2000,
      "aliases of one object are charged once")
    context.expect(
      !table.unbindAllocation(&vram, deviceReferencesDrained: { _ in true }),
      "an object with CPU aliases stays bound")
    context.expect(
      !table.unmapCpu(first, unmapAndSynchronize: { _ in false }),
      "an alias whose unmap did not synchronise stays counted")
    context.expect(
      table.unmapCpu(first, unmapAndSynchronize: { $0 == first })
        && !table.unbindAllocation(&vram, deviceReferencesDrained: { _ in true }),
      "one remaining alias keeps the object bound")
    context.expect(
      table.unmapCpu(second, unmapAndSynchronize: { $0 == second }),
      "the last alias is unmapped")
    context.expect(
      !table.unbindAllocation(&vram, deviceReferencesDrained: { _ in false }),
      "an object the device still references stays bound")
    context.expect(
      !table.unregister(base: 0x14_0000, bytes: 0x1000), "a bound object stays registered")
    context.expect(
      table.unbindAllocation(&vram, deviceReferencesDrained: { $0 == 21 })
        && table.unbindAllocation(&hidden, deviceReferencesDrained: { $0 == 22 }),
      "drained objects unbind")
    context.expect(
      table.unregister(base: 0x14_0000, bytes: 0x1000), "an unbound object leaves the aperture")
    context.expect(
      gpu.release(&vram, nonGpu: 0, tree: tree, isRetired: { $0 == 21 })
        && gpu.release(&hidden, nonGpu: 0, tree: tree, isRetired: { $0 == 22 })
        && tree.usage(tree.root)?.footprint == 0, "the device-local memory is uncharged")
    context.expect(driver.close(name, retire: retire) && !retired, "the driver closes its handle")
  }

  // Registration against a reference list of intervals, under churn.
  let pages: UInt64 = 512
  let capacity = 96
  let records = UnsafeMutableBufferPointer<DeviceMemoryRecord>.allocate(capacity: capacity)
  records.initialize(repeating: DeviceMemoryRecord())
  defer {
    records.deinitialize()
    records.deallocate()
  }
  guard
    let aperture = GpuMemoryAperture(
      deviceBase: 0, deviceBytes: pages * 4096, cpuBase: 0, cpuBytes: 0, pageBytes: 4096),
    var table = DeviceMemoryTable(storage: records, aperture: aperture, device: 55)
  else { return context.fail("the churn aperture could not be built") }
  var live: [(base: UInt64, bytes: UInt64)] = []
  var state: UInt64 = 0x9e37_79b9_7f4a_7c15
  func next() -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state >> 33
  }
  var agreed = true
  var registered = 0
  var step = 0
  while step < 6000 {
    step &+= 1
    if next() % 3 == 0, !live.isEmpty {
      let victim = Int(next() % UInt64(live.count))
      let entry = live.remove(at: victim)
      if !table.unregister(base: entry.base, bytes: entry.bytes) { agreed = false }
    } else {
      let base = (next() % pages) * 4096
      let bytes = (next() % 6 + 1) * 4096
      var expected = base + bytes <= pages * 4096 && live.count < capacity
      for entry in live where base < entry.base + entry.bytes && entry.base < base + bytes {
        expected = false
      }
      let accepted = table.register(base: base, bytes: bytes, cpuVisible: false)
      if accepted != expected { agreed = false }
      if accepted {
        live.append((base, bytes))
        registered &+= 1
      }
    }
    if table.count != live.count { agreed = false }
  }
  for entry in live where !table.contains(base: entry.base, bytes: entry.bytes) { agreed = false }
  context.expect(agreed, "registration agrees with a reference interval list under churn")
  context.expect(registered > 100, "the churn registered and removed many objects")
  context.capture.note("aperture objects registered under churn", UInt64(registered))
  live = []
  context.completeBehavior()
}

// MARK: - gpu.fences

/// The scheduler side of a fence on one processor: what was parked, what was
/// woken with which outcome, and the value the fence's word showed then.
private struct RecordingScheduler: FenceScheduler {
  let word: UnsafeMutablePointer<Atomic<UInt64>>
  var parked: [FenceTicket] = []
  var woken: [FenceTicket] = []
  var outcomes: [FenceWake] = []
  var values: [UInt64] = []
  var boost: UInt32 = 0
  var consistent = true
  mutating func park(_ ticket: FenceTicket) { parked.append(ticket) }
  mutating func wake(_ ticket: FenceTicket, _ reason: FenceWake) {
    if !parked.contains(ticket) || woken.contains(ticket) { consistent = false }
    woken.append(ticket)
    outcomes.append(reason)
    values.append(word.pointee.load(ordering: .acquiring))
  }
  mutating func donate(fence: UInt64, priority: UInt32) { boost = priority }
}

/// Storage for one fence: its header, its coherent word and its waiter slabs.
private struct FenceStorage {
  let header: UnsafeMutablePointer<ObjectHeader>
  let word: UnsafeMutablePointer<Atomic<UInt64>>
  let waits: UnsafeMutableBufferPointer<FenceWait>
  let priorities: UnsafeMutableBufferPointer<UInt64>
  let index: UnsafeMutableBufferPointer<FenceWaitIndex>

  init?(_ ids: borrowing KoidSource, waiters: Int) {
    guard let header = objectHeader(ids, job: 2, kind: TarwinKind.fence, rights: 255) else {
      return nil
    }
    self.header = header
    word = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 1)
    word.initialize(to: Atomic(0))
    waits = UnsafeMutableBufferPointer<FenceWait>.allocate(capacity: waiters)
    waits.initialize(repeating: FenceWait(key: 0, target: 0, priority: 0))
    priorities = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: waiters)
    priorities.initialize(repeating: 0)
    // The waiter index is an open-addressed table: a power of two with room
    // to spare.
    var slots = 2
    while slots < waiters * 2 { slots *= 2 }
    index = UnsafeMutableBufferPointer<FenceWaitIndex>.allocate(capacity: slots)
    index.initialize(repeating: FenceWaitIndex())
  }

  func free() {
    header.deinitialize(count: 1)
    header.deallocate()
    word.deinitialize(count: 1)
    word.deallocate()
    waits.deinitialize()
    waits.deallocate()
    priorities.deinitialize()
    priorities.deallocate()
    index.deinitialize()
    index.deallocate()
  }
}

private func fenceExportAndLifetime(_ context: inout CaseContext) {
  let ids = KoidSource()
  let driverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let clientCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
  defer {
    driverCells.deinitialize()
    driverCells.deallocate()
    clientCells.deinitialize()
    clientCells.deallocate()
  }
  guard let storage = FenceStorage(ids, waiters: 2),
    let other = objectHeader(ids, job: 2, kind: TarwinKind.fence, rights: 255),
    let presence = objectHeader(ids, job: 2, kind: TarwinKind.presence, rights: 128),
    var driver = HandleTable(storage: driverCells, salt: 17),
    var client = HandleTable(storage: clientCells, salt: 18),
    var fence = FenceObject(
      header: storage.header, word: storage.word, waiters: storage.waits,
      priorityWaiters: storage.priorities, waiterIndex: storage.index)
  else { return context.fail("the fence could not be built") }
  let fenceHeader = storage.header
  var scheduler = RecordingScheduler(word: storage.word)
  var retired = 0
  let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retired &+= 1 }

  // The driver keeps Signal and exports a handle that can only wait.
  guard let signal = installed(driver.install(fenceHeader, rights: 195)),
    let export = installed(driver.derive(signal, rights: 130, duplicate: true))
  else { return context.fail("the driver's fence handles could not be made") }
  var wait: UInt64 = 0
  var moved = false
  [export].withUnsafeBufferPointer { names in
    let outcome = driver.moveForChannel(names) { (grant: consuming ObjectGrant) in
      switch client.installMoved(grant) {
      case .installed(let name): wait = name
      case .limit(let grant): grant.drop { _ in }
      }
    }
    moved = outcome == .allowed
  }
  context.expect(moved && wait != 0, "the wait handle is exported to the client over a channel")

  func call(_ number: UInt64, _ name: UInt64, _ value: UInt64, _ table: HandleReadView,
    _ priority: UInt32 = 0
  ) -> FenceReply {
    fence.invoke(
      number: number, name: name, value: value, priority: priority, table: table,
      scheduler: &scheduler, retire: retire)
  }
  let waitCall = TarwinCall.fenceWait
  let signalCall = TarwinCall.fenceSignal
  context.expect(
    call(waitCall, export, 1, driver.reader) == .invalidHandle,
    "the exported handle left the driver's table")
  context.expect(
    call(signalCall, wait, 9, client.reader) == .denied, "a wait-only handle cannot signal")
  guard let wrong = installed(driver.install(other, rights: 128)),
    let notFence = installed(driver.install(presence, rights: 128))
  else { return context.fail("the foreign handles could not be installed") }
  context.expect(
    call(waitCall, wrong, 1, driver.reader) == .invalidHandle,
    "a handle to another fence does not reach this one")
  context.expect(
    call(waitCall, notFence, 1, driver.reader) == .wrongType, "a handle of another kind is refused")
  context.expect(
    call(TarwinCall.interruptComplete, signal, 1, driver.reader) == .unsupported,
    "a call that is not a fence call is refused")
  context.expect(
    call(waitCall, wait, 0, client.reader) == .ready, "a value already reached does not block")

  guard case .parked(let a) = call(waitCall, wait, 9, client.reader, 4),
    case .parked(let b) = call(waitCall, wait, 5, client.reader, 6)
  else { return context.fail("a wait for a future value did not park") }
  context.expect(
    call(waitCall, wait, 20, client.reader, 9) == .full, "the waiter slab is a hard capacity")
  context.expect(scheduler.boost == 6, "the highest waiter's QoS reaches the completion side")
  context.expect(
    call(signalCall, signal, 5, driver.reader) == .ready, "the driver signals a value")
  context.expect(
    scheduler.woken == [b] && scheduler.values == [5],
    "exactly the waiter whose value was reached wakes, after the word shows it")
  context.expect(scheduler.boost == 4, "the donation drops to the remaining waiter's QoS")
  context.expect(
    call(signalCall, signal, 4, driver.reader) == .invalidValue, "a timeline never moves backwards")
  context.expect(
    !fence.cancel(b, scheduler: &scheduler, retire: retire), "a finished wait cannot be cancelled")
  context.expect(
    fence.cancel(a, scheduler: &scheduler, retire: retire), "a parked wait can be cancelled")
  context.expect(scheduler.boost == 0, "a cancelled waiter donates nothing")
  guard case .parked(let c) = call(waitCall, wait, 10, client.reader, 5) else {
    return context.fail("a wait after a cancellation did not park")
  }
  context.expect(c != a, "a new wait is not mistaken for the cancelled one")
  context.expect(
    !fence.cancel(a, scheduler: &scheduler, retire: retire), "a wait is cancelled once")

  // Removal: the parked waiter keeps the fence alive until it is told.
  context.expect(client.close(wait, retire: retire), "the client closes its handle while parked")
  context.expect(driver.close(signal, retire: retire), "the driver closes its handle")
  context.expect(
    fenceHeader.pointee.release() == .stillLive && retired == 0,
    "a parked waiter holds the fence past its last handle")
  context.expect(fenceHeader.pointee.retainIfLive(), "teardown pins the fence")
  fence.disconnect(scheduler: &scheduler, retire: retire)
  guard let detached = installed(driver.install(fenceHeader, rights: 128)) else {
    return context.fail("the removed fence could not be named")
  }
  context.expect(
    call(waitCall, detached, 1, driver.reader) == .deviceRemoved,
    "a wait on a removed fence fails at once")
  context.expect(driver.close(detached, retire: retire), "the handle to the removed fence closes")
  fence.disconnect(scheduler: &scheduler, retire: retire)
  context.expect(
    fenceHeader.pointee.release() == .destroy && retired == 0 && !fenceHeader.pointee.retainIfLive(),
    "the fence dies with its last reference, exactly once")
  context.expect(
    scheduler.woken == [b, a, c] && scheduler.consistent,
    "every parked waiter was woken exactly once")
  context.expect(
    scheduler.outcomes.count == 3 && scheduler.outcomes[0] == .signaled
      && scheduler.outcomes[1] == .cancelled && scheduler.outcomes[2] == .deviceRemoved,
    "each waiter learned why it woke: signal, cancellation, removal")
  context.expect(scheduler.boost == 0, "no donation outlived its waiter")

  context.expect(driver.close(wrong, retire: retire), "the foreign fence handle closes")
  context.expect(driver.close(notFence, retire: retire), "the foreign object handle closes")
  var stray = false
  driver.drain { _ in stray = true }
  client.drain { _ in stray = true }
  context.expect(!stray, "the handle tables drained without a final reference")
  destroy(&context, other)
  destroy(&context, presence)
  storage.free()
}

// Cross-processor state of the fence case. One lock stands for the fence's
// IRQ-safe lock; everything else is what the scheduler hooks record under it.
private let fenceLock = SpinLock()
private let fenceParked = KernelAtomicUInt32(0)
private let fenceBroken = KernelAtomicUInt32(0)

/// Scheduler hooks for waiters blocked on other processors: a waiter's
/// processor leaves its wait only when `wake` has recorded its ticket.
private struct BlockingScheduler: FenceScheduler {
  let word: UnsafeMutablePointer<Atomic<UInt64>>
  /// Per waiter: the ticket's sequence, the wake reason (1 signalled,
  /// 2 cancelled, 3 removed) and the word's value at the wake.
  let sequence: UnsafeMutableBufferPointer<UInt64>
  let reason: UnsafeMutableBufferPointer<KernelAtomicUInt32>
  let seen: UnsafeMutableBufferPointer<UInt64>
  var boost: UInt32 = 0
  mutating func park(_ ticket: FenceTicket) {}
  mutating func wake(_ ticket: FenceTicket, _ why: FenceWake) {
    var slot = 0
    while slot < sequence.count {
      if sequence[slot] == ticket.sequence {
        seen[slot] = word.pointee.load(ordering: .acquiring)
        let code: UInt32
        switch why {
        case .signaled: code = 1
        case .cancelled: code = 2
        case .deviceRemoved: code = 3
        }
        reason[slot].storeRelease(code)
        return
      }
      slot &+= 1
    }
    fenceBroken.storeRelease(1)
  }
  mutating func donate(fence: UInt64, priority: UInt32) { boost = priority }
}

/// Waiters blocked on other processors, the driver's completion side on this
/// one: waits, signals, a cancellation and removal race for one fence.
private func fenceAcrossProcessors(_ context: inout CaseContext) {
  let waiters = context.actors &- 1
  guard waiters >= 1 else {
    return context.fail("blocking a waiter needs a second processor")
  }
  let ids = KoidSource()
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
  let sequence = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: waiters)
  let reason = UnsafeMutableBufferPointer<KernelAtomicUInt32>.allocate(capacity: waiters)
  let seen = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: waiters)
  sequence.initialize(repeating: .max)
  seen.initialize(repeating: 0)
  var slot = 0
  while slot < waiters {
    (reason.baseAddress! + slot).initialize(to: KernelAtomicUInt32(0))
    slot &+= 1
  }
  defer {
    cells.deinitialize()
    cells.deallocate()
    sequence.deallocate()
    reason.deinitialize()
    reason.deallocate()
    seen.deallocate()
  }
  guard let storage = FenceStorage(ids, waiters: waiters),
    var table = HandleTable(storage: cells, salt: 23),
    var fence = FenceObject(
      header: storage.header, word: storage.word, waiters: storage.waits,
      priorityWaiters: storage.priorities, waiterIndex: storage.index),
    let name = installed(table.install(storage.header, rights: 195))
  else { return context.fail("the shared fence could not be built") }
  var scheduler = BlockingScheduler(
    word: storage.word, sequence: sequence, reason: reason, seen: seen)
  var retired = 0
  let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retired &+= 1 }
  let reader = table.reader
  fenceParked.storeRelease(0)
  fenceBroken.storeRelease(0)

  // Waiter `w` waits for value `(w + 1) * 10` at QoS `w + 1`. With three or
  // more waiters the last one is cancelled instead of signalled; the one
  // before it is still parked when the fence is removed.
  let rounds = 200
  var signalled = true
  var cancelled = true
  var removed = true
  var donated = true
  var ordered = true
  var round = 0
  var base: UInt64 = 0
  var tickets = [FenceTicket?](repeating: nil, count: waiters)
  let lastRound = rounds &- 1
  while round < rounds, fenceBroken.loadAcquire() == 0 {
    let final = round == lastRound
    slot = 0
    while slot < waiters {
      reason[slot].storeRelease(0)
      sequence[slot] = .max
      slot &+= 1
    }
    fenceParked.storeRelease(0)
    let roundBase = base
    guestConcurrently(actors: context.actors) { actor in
      if actor != 0 {
        // A blocked thread: park under the fence lock, then stay off the
        // fence until the scheduler hook says this exact wait ended.
        let me = actor &- 1
        let target = roundBase &+ UInt64(me &+ 1) &* 10
        fenceLock.lock()
        let reply = fence.invoke(
          number: TarwinCall.fenceWait, name: name, value: target, priority: UInt32(me &+ 1),
          table: reader, scheduler: &scheduler, retire: retire)
        if case .parked(let ticket) = reply {
          sequence[me] = ticket.sequence
          tickets[me] = ticket
        } else {
          fenceBroken.storeRelease(1)
        }
        fenceLock.unlock()
        _ = fenceParked.wrappingAddRelease(1)
        if !spin({ reason[me].loadAcquire() != 0 || fenceBroken.loadAcquire() != 0 }) {
          fenceBroken.storeRelease(1)
        }
        return
      }
      // The driver's completion side.
      guard
        spin({ Int(fenceParked.loadAcquire()) == waiters || fenceBroken.loadAcquire() != 0 }),
        fenceBroken.loadAcquire() == 0
      else {
        fenceBroken.storeRelease(1)
        return
      }
      fenceLock.lock()
      if scheduler.boost != UInt32(waiters) { donated = false }
      fenceLock.unlock()
      var cancelSlot = -1
      if waiters >= 3 {
        cancelSlot = waiters &- 1
        fenceLock.lock()
        if let ticket = tickets[cancelSlot] {
          if !fence.cancel(ticket, scheduler: &scheduler, retire: retire) { cancelled = false }
        } else {
          cancelled = false
        }
        if scheduler.boost != UInt32(waiters &- 1) { donated = false }
        fenceLock.unlock()
        if reason[cancelSlot].loadAcquire() != 2 { cancelled = false }
      }
      let keep = final && waiters >= 2 ? (cancelSlot < 0 ? waiters &- 1 : waiters &- 2) : -1
      var w = 0
      while w < waiters {
        if w == cancelSlot || w == keep {
          w &+= 1
          continue
        }
        let value = roundBase &+ UInt64(w &+ 1) &* 10
        // One below the target wakes nobody new.
        fenceLock.lock()
        let early = fence.invoke(
          number: TarwinCall.fenceSignal, name: name, value: value &- 1, priority: 0,
          table: reader, scheduler: &scheduler, retire: retire)
        let stillParked = reason[w].loadAcquire() == 0
        let reply = fence.invoke(
          number: TarwinCall.fenceSignal, name: name, value: value, priority: 0, table: reader,
          scheduler: &scheduler, retire: retire)
        let woke = reason[w].loadAcquire() == 1
        let shown = seen[w]
        var later = w &+ 1
        while later < waiters {
          if later != cancelSlot, reason[later].loadAcquire() != 0 { ordered = false }
          later &+= 1
        }
        fenceLock.unlock()
        if early != .ready || !stillParked || reply != .ready || !woke || shown != value {
          signalled = false
        }
        w &+= 1
      }
      if keep >= 0 {
        // Removal with a waiter still blocked on another processor.
        fenceLock.lock()
        if storage.header.pointee.retainIfLive() {
          fence.disconnect(scheduler: &scheduler, retire: retire)
          if storage.header.pointee.release() == .destroy { removed = false }
        } else {
          removed = false
        }
        fenceLock.unlock()
        if reason[keep].loadAcquire() != 3 { removed = false }
      }
    }
    base = roundBase &+ UInt64(waiters &+ 1) &* 10
    round &+= 1
  }
  context.expect(fenceBroken.loadAcquire() == 0, "every blocked processor was woken by its own wait")
  context.expect(round == rounds, "every round of waits ran")
  context.expect(
    signalled, "a blocked waiter wakes at its value, not before, and sees the word at that value")
  context.expect(ordered, "a signal wakes no waiter of a later value")
  context.expect(donated, "the blocked waiters' highest QoS is donated to the completion side")
  context.expect(cancelled, "a waiter blocked on another processor can be cancelled")
  context.expect(removed, "removal wakes the waiter still blocked on another processor")
  context.capture.note("waiters blocked on other processors", UInt64(waiters))
  context.capture.note("rounds of waits", UInt64(round))
  if waiters < 2 { context.capture.note("removal with a blocked waiter needs three processors") }
  if waiters < 3 { context.capture.note("cancelling a blocked waiter needs four processors") }

  fenceLock.lock()
  if waiters < 2 {
    // Nobody was left to be woken by removal; remove the idle fence.
    if storage.header.pointee.retainIfLive() {
      fence.disconnect(scheduler: &scheduler, retire: retire)
      _ = storage.header.pointee.release()
    }
  }
  let after = fence.invoke(
    number: TarwinCall.fenceWait, name: name, value: .max, priority: 0, table: reader,
    scheduler: &scheduler, retire: retire)
  fenceLock.unlock()
  context.expect(after == .deviceRemoved, "the removed fence accepts no further wait")
  context.expect(table.close(name, retire: retire), "the last handle closes")
  var stray = false
  table.drain { _ in stray = true }
  context.expect(!stray && retired <= 1, "the fence was retired at most once")
  tickets = []
  storage.free()
}

// The fence system calls. The waiters are threads blocked on other
// processors in `Fence.wait`, entered in register form through the call
// provider; this processor is the driver, in `Fence.signal`, and the device
// layer revoking the driver's slot. The scheduler behind the calls is the
// one this image has: a blocked thread keeps its processor and leaves the
// wait only when the pool names it ready.
private let fenceCallBlocked = UnsafeMutableBufferPointer<KernelAtomicUInt32>.allocate(
  capacity: 64)
private let fenceCallBoost = KernelAtomicUInt32(0)
private let fenceCallDestroyed = KernelAtomicUInt32(0)
// The fence-signal trace events (section 28.2) the pool reported: how many,
// and the value of the last one.
private let fenceCallSignals = KernelAtomicUInt32(0)
private let fenceCallSignalValue = KernelAtomicUInt32(0)

private struct GuestFenceMachine: FenceMachine {
  let fences: KernelFences
  let threadSlot: Int
  let waitPriority: UInt32
  func critical<R>(_ body: () -> R) -> R { body() }
  func withHandleEpoch<R: ~Copyable>(_ body: () -> R) -> R { body() }
  func blocked(thread slot: Int) { fenceCallBlocked[slot].storeRelease(1) }
  func ready(thread slot: Int) { fenceCallBlocked[slot].storeRelease(0) }
  func donate(fence koid: UInt64, index: Int, priority: UInt32) {
    fenceCallBoost.storeRelease(priority)
  }
  func signaled(fence koid: UInt64, value: UInt64) {
    fenceCallSignalValue.storeRelease(UInt32(truncatingIfNeeded: value))
    _ = fenceCallSignals.wrappingAddRelease(1)
  }
  func park(thread slot: Int) {
    while fenceCallBlocked[slot].loadAcquire() != 0 { guestRelax() }
  }
  func retire(_ header: UnsafePointer<ObjectHeader>) {
    if fences.destroyed(header, machine: self), fences.recycle(header, machine: self) {
      _ = fenceCallDestroyed.wrappingAddRelease(1)
    }
  }
}

private func fenceCallsAcrossProcessors(_ context: inout CaseContext) {
  let waiters = context.actors &- 1
  guard waiters >= 1, context.actors <= fenceCallBlocked.count else {
    return context.fail("a blocked waiter needs a second processor")
  }
  let ids = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
  ids.initialize(to: KoidSource())
  let state = UnsafeMutablePointer<FencePoolState>.allocate(capacity: 1)
  let slots = UnsafeMutableBufferPointer<FenceSlot>.allocate(capacity: 2)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 2)
  var perFence = 2
  while perFence < waiters { perFence &*= 2 }
  let waits = UnsafeMutableBufferPointer<FenceWait>.allocate(capacity: 2 &* perFence)
  let priorities = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2 &* perFence)
  let index = UnsafeMutableBufferPointer<FenceWaitIndex>.allocate(capacity: 4 &* perFence)
  let owners = UnsafeMutableBufferPointer<FenceOwner>.allocate(capacity: 1)
  var threads = 2
  while threads < context.actors { threads &*= 2 }
  let sleeps = UnsafeMutableBufferPointer<FenceSleep>.allocate(capacity: threads)
  let sleepIndex = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2 &* threads)
  let word = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 1)
  word.initialize(to: Atomic(0))
  let driverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
  let clientCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
  let status = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: context.actors)
  let shown = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: context.actors)
  var slot = 0
  while slot < fenceCallBlocked.count {
    (fenceCallBlocked.baseAddress! + slot).initialize(to: KernelAtomicUInt32(0))
    slot &+= 1
  }
  fenceCallBoost.storeRelease(0)
  fenceCallDestroyed.storeRelease(0)
  fenceCallSignals.storeRelease(0)
  fenceCallSignalValue.storeRelease(0)
  defer {
    driverCells.deinitialize()
    driverCells.deallocate()
    clientCells.deinitialize()
    clientCells.deallocate()
    status.deallocate()
    shown.deallocate()
    word.deallocate()
    sleepIndex.deallocate()
    sleeps.deallocate()
    owners.deallocate()
    index.deallocate()
    priorities.deallocate()
    waits.deallocate()
    headers.deallocate()
    slots.deallocate()
    state.deallocate()
    ids.deallocate()
  }
  guard
    let fences = KernelFences(
      koids: ids,
      storage: FencePoolStorage(
        state: state, slots: slots, headers: headers, waiters: waits, priorities: priorities,
        waiterIndex: index, owners: owners, sleeps: sleeps, sleepIndex: sleepIndex)),
    var driver = HandleTable(storage: driverCells, salt: 29),
    var client = HandleTable(storage: clientCells, salt: 31)
  else { return context.fail("the fence pool could not be built") }
  let me = GuestFenceMachine(fences: fences, threadSlot: 0, waitPriority: 0)
  guard fences.open(owner: 0, machine: me),
    let header = fences.create(
      owner: 0, job: 2, rights: 195, word: word, initialValue: 0, machine: me),
    let signalName = installed(driver.install(header, rights: 195)),
    let waitName = installed(client.install(header, rights: 128))
  else { return context.fail("the driver's fence could not be made") }
  context.expect(header.pointee.release() == .stillLive, "the handles hold the fence")
  let driverView = driver.reader
  let clientView = client.reader

  /// One system call in register form, as the dispatcher delivers it.
  func call(_ number: UInt64, _ name: UInt64, _ value: UInt64, _ view: HandleReadView, actor: Int)
    -> UInt64
  {
    var calls = FenceCalls(
      KernelFenceContext(
        fences: fences, table: view,
        machine: GuestFenceMachine(
          fences: fences, threadSlot: actor, waitPriority: UInt32(actor))))
    guard calls.argumentCount(for: number) == 2 else { return .max }
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
    defer { words.deallocate() }
    words[0] = name
    words[1] = value
    return calls.invoke(number: number, words: UnsafeBufferPointer(words)).status
  }
  func code(_ status: UInt64) -> UInt32 { UInt32(truncatingIfNeeded: status) }

  context.expect(
    code(call(TarwinCall.fenceSignal, waitName, 5, clientView, actor: 0)) == 4
      && word.pointee.load(ordering: .acquiring) == 0,
    "a client holding only Wait cannot signal the driver's fence")
  context.expect(
    fenceCallSignals.loadAcquire() == 0, "a refused Fence.signal is no fence-signal trace event")
  context.expect(
    call(TarwinCall.fenceWait, waitName, 0, clientView, actor: 0) == 0,
    "a wait for a value already reached returns without sleeping")

  let rounds = 200
  var round = 0
  var base: UInt64 = 0
  var signalled = true
  // Successful Fence.signal calls, all made by this processor, and whether
  // each was reported once with its value.
  var sent: UInt32 = 0
  var traced = true
  var ordered = true
  var donated = true
  var cancelled = true
  var removed = true
  var broken = false
  while round < rounds, !broken {
    let final = round == rounds &- 1
    let roundBase = base
    slot = 0
    while slot < context.actors {
      status[slot] = .max
      shown[slot] = 0
      slot &+= 1
    }
    guestConcurrently(actors: context.actors) { actor in
      if actor != 0 {
        // A client thread: blocked in the call until its value is signalled,
        // its wait cancelled or the driver's slot revoked.
        let target = roundBase &+ UInt64(actor) &* 10
        let result = call(TarwinCall.fenceWait, waitName, target, clientView, actor: actor)
        shown[actor] = word.pointee.load(ordering: .acquiring)
        status[actor] = result
        return
      }
      var w = 1
      while w <= waiters {
        if !spin({ fences.sleeping(thread: w) }) {
          broken = true
          return
        }
        w &+= 1
      }
      if !spin({ fenceCallBoost.loadAcquire() == UInt32(waiters) }) { donated = false }
      var cancelSlot = -1
      if waiters >= 3 {
        cancelSlot = waiters
        if !fences.cancel(thread: cancelSlot, machine: me) { cancelled = false }
        if fenceCallBoost.loadAcquire() != UInt32(waiters &- 1) { donated = false }
      }
      let keep = final && waiters >= 2 ? (cancelSlot < 0 ? waiters : waiters &- 1) : -1
      w = 1
      while w <= waiters {
        if w == cancelSlot || w == keep {
          w &+= 1
          continue
        }
        let value = roundBase &+ UInt64(w) &* 10
        // One below the target wakes nobody new.
        let early = call(TarwinCall.fenceSignal, signalName, value &- 1, driverView, actor: 0)
        let stillAsleep = fences.sleeping(thread: w)
        let reply = call(TarwinCall.fenceSignal, signalName, value, driverView, actor: 0)
        if early == 0 { sent &+= 1 }
        if reply == 0 {
          sent &+= 1
          if fenceCallSignalValue.loadAcquire() != UInt32(truncatingIfNeeded: value) {
            traced = false
          }
        }
        if fenceCallSignals.loadAcquire() != sent { traced = false }
        var later = w &+ 1
        while later <= waiters {
          if later != cancelSlot, !fences.sleeping(thread: later) { ordered = false }
          later &+= 1
        }
        if early != 0 || !stillAsleep || reply != 0 || fences.sleeping(thread: w) {
          signalled = false
        }
        w &+= 1
      }
      if keep >= 0 {
        // The driver's slot is revoked with a client still blocked.
        fences.disconnect(owner: 0, machine: me)
      }
    }
    var w = 1
    while w <= waiters {
      let expected: UInt32 =
        waiters >= 3 && w == waiters
        ? 26 : (final && waiters >= 2 && w == (waiters >= 3 ? waiters &- 1 : waiters) ? 70 : 0)
      if expected == 26 {
        if code(status[w]) != 26 { cancelled = false }
      } else if expected == 70 {
        if code(status[w]) != 70 { removed = false }
      } else if status[w] != 0 || shown[w] < roundBase &+ UInt64(w) &* 10 {
        signalled = false
      }
      w &+= 1
    }
    base = roundBase &+ UInt64(waiters &+ 1) &* 10
    round &+= 1
  }
  context.expect(!broken && round == rounds, "every round of blocked calls ran")
  context.expect(
    signalled,
    "a thread blocked in Fence.wait returns success at its value, not before, with the word there")
  context.expect(ordered, "a Fence.signal wakes no thread waiting for a later value")
  context.expect(
    traced && sent != 0,
    "each Fence.signal that advances the timeline is one fence-signal trace event with its value")
  context.expect(
    donated, "the blocked callers' highest QoS reaches the driver's completion side")
  context.expect(cancelled, "a cancelled Fence.wait returns Cancelled to its blocked thread")
  context.expect(removed, "revoking the driver's slot returns DeviceLost to the blocked thread")
  context.capture.note("threads blocked in Fence.wait on other processors", UInt64(waiters))
  context.capture.note("rounds of blocked calls", UInt64(round))

  if waiters < 2 { fences.disconnect(owner: 0, machine: me) }
  context.expect(
    code(call(TarwinCall.fenceWait, waitName, .max, clientView, actor: 0)) == 70
      && code(call(TarwinCall.fenceSignal, signalName, .max, driverView, actor: 0)) == 70,
    "after revocation the fence refuses both calls")
  context.expect(
    fenceCallSignals.loadAcquire() == sent,
    "a Fence.signal on a revoked fence is no fence-signal trace event")
  context.expect(
    fences.create(owner: 0, job: 2, rights: 195, word: word, initialValue: 0, machine: me) == nil,
    "a revoked slot makes no more fences")
  context.expect(
    client.close(waitName, retire: { me.retire($0) }) && fenceCallDestroyed.loadAcquire() == 0
      && driver.close(signalName, retire: { me.retire($0) })
      && fenceCallDestroyed.loadAcquire() == 1 && fences.count == 0,
    "the fence is destroyed with its last handle, once, and its slot returns to the pool")
  context.expect(
    code(call(TarwinCall.fenceWait, waitName, 0, clientView, actor: 0)) == 2,
    "a closed handle names no fence")
}

private func fences(_ context: inout CaseContext) {
  fenceExportAndLifetime(&context)
  fenceAcrossProcessors(&context)
  fenceCallsAcrossProcessors(&context)
  context.completeBehavior()
}

// MARK: - gpu.address-spaces

/// Where a process GPU address space sits (§13.9, Appendix A.2): drawn among
/// 2^24 positions of the reservation, apart from the process's other spaces.
/// The words are fixed so the capture is the same on every run; the image has
/// no generator of its own.
private func drawnReservations(_ context: inout CaseContext, process: ProcessKey) {
  let storage = UnsafeMutableBufferPointer<GpuAddressReservationRecord>.allocate(capacity: 4)
  storage.initialize(repeating: GpuAddressReservationRecord())
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard
    var table = GpuAddressReservations(
      process: process, pageBytes: 16384, granuleBytes: 16384, storage: storage)
  else { return context.fail("the reservation table could not be built") }
  let region = gpuAddressReservationRegion
  let positions = UInt64(1) << UInt64(gpuAddressReservationEntropyBits)
  let bytes = UInt64(1) << 40
  func inside(_ held: GpuAddressReservation) -> Bool {
    held.base >= region.lowerBound && held.bytes <= region.upperBound - held.base
      && held.base % 16384 == 0
  }
  var distinct = true
  var contained = true
  var previous = UInt64.max
  var word: UInt64 = 0
  while word < positions {
    if let held = table.reserve(bytes: bytes, randomWord: word | (word << 24)) {
      if !inside(held) { contained = false }
      if held.base == previous { distinct = false }
      previous = held.base
      if !table.release(held) { contained = false }
    } else {
      contained = false
    }
    word += 65_521
  }
  context.expect(contained, "every drawn GPU address space lies inside the reservation")
  context.expect(distinct, "different draws give different positions")
  guard let top = table.reserve(bytes: bytes, randomWord: positions - 1),
    let wrapped = table.reserve(bytes: bytes, randomWord: positions - 1),
    let next = table.reserve(bytes: bytes, randomWord: 0)
  else { return context.fail("a reservation with room in the region was refused") }
  context.expect(
    inside(top) && wrapped.base == region.lowerBound && next.base == wrapped.base + bytes,
    "a taken position gives the next free range, from the start of the region at its end")
  context.expect(
    table.reserve(bytes: region.upperBound - region.lowerBound, randomWord: 1) == nil
      && table.reserve(bytes: 16384 + 4096, randomWord: 1) == nil,
    "a size that cannot be drawn with full entropy is refused")
  context.expect(
    table.release(wrapped) && !table.release(wrapped) && !table.holds(wrapped)
      && table.reserve(bytes: bytes, randomWord: 0)?.base == region.lowerBound,
    "a released reservation is free for the next draw, once")
  context.expect(
    top.geometry(pageBytes: 4096)?.contains(address: top.base + bytes - 4096, bytes: 4096)
      == true, "a reservation is the geometry of its address space")
}

private func addressSpaces(_ context: inout CaseContext) {
  let gpuBase: UInt64 = 0x1_0000_0000
  context.expect(
    GpuAddressSpaceGeometry(base: gpuBase + 1, bytes: 0x1000, pageBytes: 0x1000) == nil
      && GpuAddressSpaceGeometry(base: gpuBase, bytes: 0x1800, pageBytes: 0x1000) == nil
      && GpuAddressSpaceGeometry(base: gpuBase, bytes: 0x1000, pageBytes: 0x1800) == nil
      && GpuAddressSpaceGeometry(base: UInt64.max - 0xfff, bytes: 0x2000, pageBytes: 0x1000)
        == nil, "an unaligned, non-power-of-two or wrapping GPU address range is refused")
  context.expect(
    GpuTranslationAccess(read: false, write: false, execute: false) == nil
      && GpuTranslationAccess(read: false, write: true, execute: true) == nil,
    "a translation with no access, or writable and executable, is refused")

  withAccounting(&context) { context, client, driver, tree, _, _, _ in
    guard let name = installed(driver.install(client.header, rights: 0x200)),
      let objects = DmaObjects(),
      let geometry = GpuAddressSpaceGeometry(base: gpuBase, bytes: 0x1_0000, pageBytes: 0x1000),
      let trusted = objects.facts(offset: 4096, bytes: 8192),
      let foreignDevice = objects.facts(device: 56, offset: 4096, bytes: 8192),
      let unalignedIo = objects.facts(offset: 4096, bytes: 8192, ioAddress: 0x80_0800),
      let readFacts = objects.facts(offset: 4096, bytes: 8192, access: .deviceRead),
      let writeFacts = objects.facts(offset: 4096, bytes: 8192, access: .deviceWrite),
      let readWrite = GpuTranslationAccess(read: true, write: true, execute: false),
      let writeOnly = GpuTranslationAccess(read: false, write: true, execute: false),
      let execute = GpuTranslationAccess(read: false, write: false, execute: true),
      var allocation = GpuAllocation(id: 31, bytes: 8192, backing: .system),
      var uncharged = GpuAllocation(id: 32, bytes: 8192, backing: .system)
    else { return context.fail("the address-space inputs could not be built") }
    defer { objects.release(&context) }
    drawnReservations(&context, process: client.member)
    context.expect(
      geometry.contains(address: gpuBase + 0xf000, bytes: 0x1000)
        && !geometry.contains(address: gpuBase + 0x1_0000, bytes: 0x1000)
        && !geometry.contains(address: gpuBase + 0x800, bytes: 0x1000)
        && !geometry.contains(address: gpuBase - 0x1000, bytes: 0x1000),
      "the geometry admits exactly its aligned interior")
    var retired = false
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retired = true }
    var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
    context.expect(
      footprint.charge(
        &allocation, client: client, name: name, driver: driver.reader, nonGpu: 0, tree: tree,
        retire: retire), "the backing allocation is charged")
    let records = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 4)
    records.initialize(repeating: GpuTranslationRecord())
    let one = UnsafeMutableBufferPointer<GpuTranslationRecord>.allocate(capacity: 1)
    one.initialize(repeating: GpuTranslationRecord())
    defer {
      records.deinitialize()
      records.deallocate()
      one.deinitialize()
      one.deallocate()
    }
    guard
      var space = GpuAddressSpace(
        process: client.member, context: 44, device: 55, slotEpoch: 9, kind: .driverManaged,
        geometry: geometry, storage: records),
      var direction = GpuAddressSpace(
        process: client.member, context: 44, device: 55, slotEpoch: 9, kind: .driverManaged,
        geometry: geometry, storage: one)
    else { return context.fail("the GPU address space could not be built") }
    func map(
      _ space: inout GpuAddressSpace, _ allocation: borrowing GpuAllocation,
      _ facts: GpuSystemMemoryMappingFacts, offset: UInt64, at address: UInt64,
      _ access: GpuTranslationAccess
    ) -> GpuTranslation? {
      space.mapSystem(
        allocation: allocation, memory: objects.memory, memoryBytes: 12_288,
        buffer: objects.buffer, domain: objects.domain, facts: facts, allocationOffset: offset,
        bytes: 4096, gpuAddress: address, access: access)
    }
    context.expect(
      map(&space, uncharged, trusted, offset: 0, at: gpuBase, readWrite) == nil,
      "memory nobody was charged for gets no GPU translation")
    guard let first = map(&space, allocation, trusted, offset: 0, at: gpuBase, readWrite) else {
      return context.fail("a valid translation was refused")
    }
    context.expect(
      first.allocation == 31 && space.lookup(gpuAddress: gpuBase, bytes: 4096) == first
        && space.lookup(gpuAddress: gpuBase, bytes: 8192) == nil,
      "a translation is found by its exact GPU extent")
    context.expect(
      map(&space, allocation, foreignDevice, offset: 4096, at: gpuBase + 4096, readWrite) == nil,
      "a DMA mapping of another device's domain is refused")
    context.expect(
      map(&space, allocation, trusted, offset: 2048, at: gpuBase + 4096, readWrite) == nil,
      "a backing range off the device's page grid is refused")
    context.expect(
      map(&space, allocation, unalignedIo, offset: 0, at: gpuBase + 4096, readWrite) == nil,
      "an I/O address off the device's page grid is refused")
    context.expect(
      map(&space, allocation, trusted, offset: 4096, at: gpuBase + 2048, readWrite) == nil,
      "a translation overlapping a live one is refused")
    context.expect(
      map(&space, allocation, trusted, offset: 4096, at: gpuBase + 0x1_0000, readWrite) == nil,
      "a translation outside the GPU address space is refused")
    context.expect(
      map(&space, allocation, trusted, offset: 4096, at: gpuBase + 4096, readWrite) != nil
        && map(&space, allocation, trusted, offset: 0, at: gpuBase + 8192, readWrite) != nil
        && map(&space, allocation, trusted, offset: 0, at: gpuBase + 12_288, readWrite) != nil,
      "disjoint translations of one allocation are accepted")
    context.expect(
      map(&space, allocation, trusted, offset: 0, at: gpuBase + 16_384, readWrite) == nil
        && space.count == 4, "the translation table is a hard capacity")
    context.expect(
      footprint.used == 8192 && footprint.count == 1,
      "translations aliasing one allocation are charged once")
    context.expect(
      map(&direction, allocation, readFacts, offset: 0, at: gpuBase, writeOnly) == nil,
      "the GPU cannot store through a mapping the device may only read")
    context.expect(
      map(&direction, allocation, writeFacts, offset: 0, at: gpuBase, execute) == nil,
      "the GPU cannot execute from a mapping the device may only write")
    context.expect(
      space.resolve(gpuAddress: gpuBase, bytes: 4096, access: readWrite) != nil
        && space.resolve(gpuAddress: gpuBase, bytes: 4096, access: execute) == nil,
      "a GPU access resolves only with the translation's own access")

    var invalidations = 0
    context.expect(
      !space.unmap(gpuAddress: gpuBase, bytes: 4096) { _ in
        invalidations &+= 1
        return false
      } && space.lookup(gpuAddress: gpuBase, bytes: 4096) != nil,
      "a translation the device did not invalidate stays mapped")
    context.expect(
      space.unmap(gpuAddress: gpuBase, bytes: 4096) { translation in
        invalidations &+= 1
        return translation == first
      } && space.lookup(gpuAddress: gpuBase, bytes: 4096) == nil && space.count == 3
        && invalidations == 2, "an invalidated translation is removed")
    space.disconnect()
    context.expect(
      map(&space, allocation, trusted, offset: 0, at: gpuBase, readWrite) == nil,
      "a disconnected address space accepts no translation")
    var drained = 0
    context.expect(
      space.drain { _ in
        drained &+= 1
        return true
      } && drained == 3 && space.count == 0, "disconnecting drains every live translation")
    context.expect(
      footprint.release(&allocation, nonGpu: 0, tree: tree, isRetired: { $0 == 31 }),
      "the allocation is uncharged after its translations drained")
    _ = footprint.release(&uncharged, nonGpu: 0, tree: tree, isRetired: { _ in true })
    context.expect(driver.close(name, retire: retire) && !retired, "the driver closes its handle")
  }
  context.completeBehavior()
}

// MARK: - gpu.user-mode-queues

// Cross-processor state shared by the queue and presentation cases: the
// doorbell and completion-interrupt edges, a logical clock both processors
// advance, and flags the two sides use to steer each other.
private let doorbellEdges = KernelAtomicUInt32(0)
private let interruptEdges = KernelAtomicUInt32(0)
private let logicalClock = KernelAtomicUInt32(0)
private let deviceStop = KernelAtomicUInt32(0)
private let deviceFault = KernelAtomicUInt32(0)
// The queue transport's device takes nothing until the client has met a full
// command ring, so that case sees backpressure on every run, not only when
// the client's processor happens to be the faster one.
private let deviceStart = KernelAtomicUInt32(0)
private let deviceStall = KernelAtomicUInt32(0)
private let deviceRejected = KernelAtomicUInt32(0)
private let composePlace = KernelAtomicUInt32(0)

/// The doorbell: an edge the device's processor observes. It is rung only
/// after a command is published, so an edge with no command is a fault.
private struct SharedDoorbell: TvGpuDoorbellHook {
  mutating func ring() { _ = doorbellEdges.wrappingAddRelease(1) }
}

/// The completion interrupt: an edge the client's processor observes.
private struct SharedInterrupt: TvGpuCompletionInterruptHook {
  mutating func raise() { _ = interruptEdges.wrappingAddRelease(1) }
}

private func tick() -> UInt64 { UInt64(logicalClock.wrappingAddRelease(1).newValue) }

private func resetSharedEdges() {
  doorbellEdges.storeRelease(0)
  interruptEdges.storeRelease(0)
  deviceStop.storeRelease(0)
  deviceFault.storeRelease(0)
  deviceStart.storeRelease(0)
  deviceStall.storeRelease(0)
  deviceRejected.storeRelease(0)
  composePlace.storeRelease(0)
}

private func negotiate(context: UInt64, epoch: UInt64, client: UInt64, device: UInt64)
  -> TvGpuQueueNegotiation?
{
  guard
    let capabilities = TvGpuParavirtualCapabilities(
      device: device, slotEpoch: epoch, features: TvGpuParavirtualFeature.validMask,
      maximumCommandCapacity: 65_536, maximumReceiptCapacity: 65_536)
  else { return nil }
  return TvGpuQueueNegotiation.negotiate(
    capabilities: capabilities, client: client, context: context, profileVersion: 1,
    requestedFeatures: 0, commandCapacity: 64, receiptCapacity: 64)
}

private func queueValidation(_ context: inout CaseContext) {
  let render = kmetalEntitlement()
  withAccounting(&context, entitlements: render) { context, client, driver, tree, _, _, _ in
    let slots = UnsafeMutableBufferPointer<GpuContextSlot>.allocate(capacity: 1)
    slots.initialize(repeating: GpuContextSlot())
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    guard let name = installed(driver.install(client.header, rights: 0x200)),
      let objects = DmaObjects(),
      let geometry = GpuUserQueueGeometry(capacity: 64, slotBytes: 64),
      let facts = objects.facts(bytes: 12_288),
      let foreignFacts = objects.facts(mapping: 79, device: 56, bytes: 12_288),
      var allocation = GpuAllocation(id: 31, bytes: 12_288, backing: .system),
      var registry = GpuContextRegistry(slots: slots),
      let adapter = GpuAdapterFacts(
        adapter: 44, device: 55, slotEpoch: 9, supportedOperations: GpuOperationClass.render,
        capabilities: 0, replacing: false),
      let proof = registry.create(
        client: client, tree: tree, adapter: adapter, operations: GpuOperationClass.render)
    else { return context.fail("the queue inputs could not be built") }
    defer { objects.release(&context) }
    var retired = false
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retired = true }
    var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 2)
    let pages: [UInt64] = [4096, 8192]
    pages.withUnsafeBufferPointer { pages in
      guard let designated = DoorbellPageSet(storage: pages, apertureBytes: 12_288, pageBytes: 4096)
      else { return context.fail("the designated doorbell pages were refused") }
      func submission(
        _ facts: GpuSystemMemoryMappingFacts, page: UInt64 = 4096, epoch: UInt64 = 9,
        offset: UInt64 = 0
      ) -> GpuUserQueueBinding? {
        GpuUserQueue.validateSystemSubmission(
          geometry: geometry, allocation: allocation, memory: objects.memory,
          memoryBytes: 12_288, buffer: objects.buffer, domain: objects.domain, facts: facts,
          queueOffset: offset, process: client.member, context: proof.context, device: 55,
          doorbell: DoorbellGrant(process: client.member.id, page: page, slotEpoch: epoch),
          designated: designated, liveEpoch: 9)
      }
      func completion(_ offset: UInt64, context ticket: UInt64) -> GpuUserQueueBinding? {
        GpuUserQueue.validateSystemCompletion(
          geometry: geometry, allocation: allocation, memory: objects.memory,
          memoryBytes: 12_288, buffer: objects.buffer, domain: objects.domain, facts: facts,
          queueOffset: offset, process: client.member, context: ticket, device: 55, liveEpoch: 9)
      }
      context.expect(
        submission(facts) == nil, "a queue in memory nobody was charged for is refused")
      context.expect(
        footprint.charge(
          &allocation, client: client, name: name, driver: driver.reader, nonGpu: 0, tree: tree,
          retire: retire), "the queue memory is charged to the client")
      context.expect(
        submission(foreignFacts) == nil, "a queue in another device's DMA domain is refused")
      context.expect(
        submission(facts, page: 0) == nil, "a doorbell on a page that is not designated is refused")
      context.expect(
        submission(facts, epoch: 8) == nil, "a doorbell of an ended slot epoch is refused")
      context.expect(
        submission(facts, offset: 12_288) == nil, "a ring running past its memory is refused")
      guard let submit = submission(facts), let complete = completion(4224, context: proof.context),
        let overlapping = completion(4096, context: proof.context),
        let foreign = completion(4224, context: proof.context &+ 1)
      else { return context.fail("a valid queue binding was refused") }
      func pair(_ a: GpuUserQueueBinding, _ b: GpuUserQueueBinding, _ operations: UInt64) -> Bool {
        GpuUserQueue.validatePair(
          submission: a, completion: b, context: proof, operations: operations, client: client,
          tree: tree) != nil
      }
      context.expect(
        pair(submit, complete, GpuOperationClass.render), "disjoint rings compose as a queue pair")
      context.expect(
        !pair(submit, overlapping, GpuOperationClass.render), "rings sharing memory do not compose")
      context.expect(
        !pair(submit, foreign, GpuOperationClass.render),
        "rings of different contexts do not compose")
      context.expect(
        !pair(complete, submit, GpuOperationClass.render), "ring directions are not interchangeable")
      context.expect(
        !pair(submit, complete, GpuOperationClass.compute),
        "a queue pair grants only the context's operation classes")
    }
    context.expect(
      footprint.release(&allocation, nonGpu: 0, tree: tree, isRetired: { $0 == 31 }),
      "the queue memory is uncharged")
    context.expect(
      registry.remove(proof.context, referencesDrained: { true }), "the context is removed")
    context.expect(driver.close(name, retire: retire) && !retired, "the driver closes its handle")
  }
}

/// A command a test client encodes: a sequence number and bytes derived from
/// it, so a torn, repeated or reordered slot is visible to the consumer.
private func fill(_ slot: UnsafeMutableRawBufferPointer, _ sequence: UInt64, salt: UInt8) {
  var index = 0
  while index < 8 {
    slot[index] = UInt8(truncatingIfNeeded: sequence >> UInt64(8 &* index))
    index &+= 1
  }
  while index < slot.count {
    slot[index] = UInt8(truncatingIfNeeded: sequence &* 31 &+ UInt64(index)) ^ salt
    index &+= 1
  }
}

private func matches(_ slot: UnsafeMutableRawBufferPointer, _ sequence: UInt64, salt: UInt8)
  -> Bool
{
  var index = 0
  while index < 8 {
    if slot[index] != UInt8(truncatingIfNeeded: sequence >> UInt64(8 &* index)) { return false }
    index &+= 1
  }
  while index < slot.count {
    if slot[index] != UInt8(truncatingIfNeeded: sequence &* 31 &+ UInt64(index)) ^ salt {
      return false
    }
    index &+= 1
  }
  return true
}

/// The queue pair with its two ends on different processors, then with the
/// shared ring positions corrupted under the running device.
private func queueTransport(_ context: inout CaseContext) {
  guard context.actors >= 2 else {
    return context.fail("a queue pair between processors needs a second processor")
  }
  guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
    let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
  else { return context.fail("the negotiated capacity has no layout") }
  let commandRing = block(commandBytes)
  let receiptRing = block(receiptBytes)
  let scratch = [block(64), block(64), block(64), block(64)]
  defer {
    commandRing.deallocate()
    receiptRing.deallocate()
    for buffer in scratch { buffer.deallocate() }
  }
  guard let negotiation = negotiate(context: 44, epoch: 7, client: 5, device: 31),
    var guest = TvGpuGuestEndpoint.initialize(
      commandMemory: commandRing, receiptMemory: receiptRing, negotiation: negotiation),
    var device = TvGpuDeviceEndpoint(
      openingCommandMemory: commandRing, receiptMemory: receiptRing, negotiation: negotiation)
  else { return context.fail("the queue pair could not be opened") }
  resetSharedEdges()
  let total: UInt64 = 20_000
  var bell = SharedDoorbell()
  var interrupt = SharedInterrupt()
  var sent: UInt64 = 0
  var received: UInt64 = 0
  var full: UInt64 = 0
  var guestSound = true
  var deviceSound = true
  var deviceViolation = false
  var deviceLatched = false
  var executedAfterFault: UInt64 = 0
  var consumed: UInt64 = 0
  guestConcurrently(actors: 2) { actor in
    if actor == 1 {
      // The device: one command per doorbell edge at most, each answered by
      // one completion and one interrupt.
      var edges: UInt32 = 0
      if !spin({ deviceStart.loadAcquire() != 0 || deviceStop.loadAcquire() != 0 }) {
        deviceSound = false
        return
      }
      while true {
        if !spin({
          doorbellEdges.loadAcquire() != edges || deviceStop.loadAcquire() != 0
        }) {
          deviceSound = false
          return
        }
        if doorbellEdges.loadAcquire() == edges { return }
        edges &+= 1
        switch device.pollCommand(into: scratch[2]) {
        case .copied:
          if deviceViolation { executedAfterFault &+= 1 }
          if !matches(scratch[2], consumed, salt: 0x5a) { deviceSound = false }
          fill(scratch[3], consumed, salt: 0xa5)
          consumed &+= 1
          while true {
            let wrote = device.complete(UnsafeRawBufferPointer(scratch[3]), interrupt: &interrupt)
            if wrote == .written { break }
            if wrote != .full {
              deviceSound = false
              return
            }
            guestRelax()
          }
        case .violation:
          // Latched: the corrupted ring is never trusted again, even once
          // its positions look valid.
          deviceViolation = true
          deviceFault.storeRelease(1)
          if !spin({ deviceStop.loadAcquire() != 0 }) { deviceSound = false }
          deviceLatched = device.pollCommand(into: scratch[2]) == .violation
          return
        case .empty, .malformed:
          // A doorbell edge is only raised after a publication.
          deviceSound = false
          return
        }
      }
    }
    // The client: submit until the ring refuses one more, take completions
    // as their interrupts arrive, and once held back wait for an interrupt
    // rather than retry: a completion is what frees a command slot.
    var edges: UInt32 = 0
    while received < total {
      var held = false
      if sent < total {
        fill(scratch[0], sent, salt: 0x5a)
        switch guest.submitCommand(UnsafeRawBufferPointer(scratch[0]), doorbell: &bell) {
        case .written: sent &+= 1
        case .full:
          full &+= 1
          held = true
          deviceStart.storeRelease(1)
        case .malformed, .violation:
          guestSound = false
          received = total
        }
      }
      if interruptEdges.loadAcquire() != edges {
        edges &+= 1
        if guest.pollReceipt(into: scratch[1]) != .copied
          || !matches(scratch[1], received, salt: 0xa5)
        {
          guestSound = false
          received = total
        } else {
          received &+= 1
        }
      } else if sent == total || held {
        if !spin({ interruptEdges.loadAcquire() != edges }) {
          guestSound = false
          received = total
        }
      }
    }
    guard guestSound, sent == total else {
      deviceStop.storeRelease(1)
      return
    }
    // Fault injection: the client's side of the shared memory rewrites the
    // producer position backwards and rings the doorbell. The device must
    // execute nothing and latch the corruption.
    let producer = commandRing.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
    producer.pointee.store(total &- 3, ordering: .releasing)
    _ = doorbellEdges.wrappingAddRelease(1)
    if !spin({ deviceFault.loadAcquire() != 0 }) { guestSound = false }
    producer.pointee.store(total, ordering: .releasing)
    deviceStop.storeRelease(1)
  }
  context.expect(guestSound, "the client's end saw every completion once, in order, intact")
  context.expect(deviceSound, "the device's end saw every command once, in order, intact")
  context.expect(
    sent == total && consumed == total, "every command crossed between the processors")
  context.expect(full > 0, "the client met a full ring and was held back, not dropped")
  context.expect(
    interruptEdges.loadAcquire() == UInt32(total), "one interrupt was raised per completion")
  context.expect(deviceViolation, "the device detected the regressed producer position")
  context.expect(executedAfterFault == 0, "nothing was executed from the corrupted ring")
  context.expect(deviceLatched, "the corruption stays latched once the positions look valid again")
  context.capture.note("commands across processors", consumed)
  context.capture.note("submissions held back by a full ring", full)

  // The client's own end: its position was rewritten under it too.
  fill(scratch[0], total, salt: 0x5a)
  let producer = commandRing.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
  producer.pointee.store(total &+ 1, ordering: .releasing)
  let edgesBefore = doorbellEdges.loadAcquire()
  context.expect(
    guest.submitCommand(UnsafeRawBufferPointer(scratch[0]), doorbell: &bell) == .violation
      && doorbellEdges.loadAcquire() == edgesBefore,
    "a client whose position was rewritten submits nothing and rings no doorbell")
  let short = UnsafeMutableRawBufferPointer(rebasing: scratch[1][0..<32])
  context.expect(
    guest.pollReceipt(into: short) == .malformed,
    "a completion is never copied into a short buffer")
}

private func userModeQueues(_ context: inout CaseContext) {
  queueValidation(&context)
  queueTransport(&context)
  context.completeBehavior()
}

// MARK: - gpu.presentation-deadline

private func presentationDeadline(_ context: inout CaseContext) {
  let render = kmetalEntitlement()
  withAccounting(&context, entitlements: render) { context, client, _, tree, child, _, _ in
    let slots = UnsafeMutableBufferPointer<GpuContextSlot>.allocate(capacity: 1)
    slots.initialize(repeating: GpuContextSlot())
    let members = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
    members.initialize(repeating: 0)
    defer {
      slots.deinitialize()
      slots.deallocate()
      members.deallocate()
    }
    guard var registry = GpuContextRegistry(slots: slots),
      let adapter = GpuAdapterFacts(
        adapter: 44, device: 55, slotEpoch: 4, supportedOperations: GpuOperationClass.render,
        capabilities: 0, replacing: false),
      let proof = registry.create(
        client: client, tree: tree, adapter: adapter, operations: GpuOperationClass.render),
      var queue = PresentationQueue(
        queue: 10, presenter: client.member.id, driver: 20, slotEpoch: 4, context: proof.context,
        device: proof.device, operations: GpuOperationClass.render, registry: registry,
        client: client, tree: tree, referenceCapacity: 1024, members: members)
    else { return context.fail("the presentation queue could not be built") }
    let presenter = client.member.id
    context.expect(
      !queue.addWorker(101, owner: presenter, epoch: 4),
      "a client cannot nominate its own thread for the deadline")
    context.expect(
      !queue.addWorker(101, owner: 20, epoch: 3), "a worker of an ended slot epoch is refused")
    context.expect(
      queue.addWorker(101, owner: 20, epoch: 4) && queue.addWorker(102, owner: 20, epoch: 4),
      "the driver's completion threads join the frame's work interval")
    context.expect(
      !queue.addWorker(101, owner: 20, epoch: 4) && !queue.addWorker(103, owner: 20, epoch: 4),
      "a worker joins once and the group is a hard capacity")
    context.expect(
      queue.present(
        by: 20, epoch: 4, now: 0, deadline: 100, registry: registry, client: client, tree: tree)
        == nil, "only the presenting process starts a frame")
    context.expect(
      queue.present(
        by: presenter, epoch: 5, now: 0, deadline: 100, registry: registry, client: client,
        tree: tree) == nil, "a frame of another slot epoch is refused")
    context.expect(
      queue.present(
        by: presenter, epoch: 4, now: 100, deadline: 100, registry: registry, client: client,
        tree: tree) == nil, "a deadline that has already passed starts no interval")
    guard
      let frame = queue.present(
        by: presenter, epoch: 4, now: 1, deadline: 100, registry: registry, client: client,
        tree: tree)
    else { return context.fail("a live presentation was refused") }
    context.expect(
      frame.deadline == 100, "the presentation deadline is the work interval's deadline")
    context.expect(
      queue.present(
        by: presenter, epoch: 4, now: 2, deadline: 90, registry: registry, client: client,
        tree: tree) == nil, "one frame is in flight at a time")
    context.expect(
      !queue.charge(frame, worker: 103, from: 1, to: 51, capacity: 512),
      "a thread outside the group is not charged to the frame")
    context.expect(
      queue.charge(frame, worker: 101, from: 1, to: 51, capacity: 512),
      "a driver worker's time is charged to the frame")
    context.expect(
      !queue.complete(frame, by: presenter, now: 80), "the client cannot complete the frame")
    context.expect(queue.complete(frame, by: 20, now: 80), "the driver completes the frame")
    context.expect(!queue.complete(frame, by: 20, now: 80), "a frame completes once")
    context.expect(queue.demand(101, now: 200) == 0, "no frame in flight asks for no capacity")
    context.expect(
      queue.present(
        by: presenter, epoch: 4, now: 75, deadline: 100, registry: registry, client: client,
        tree: tree) == nil, "a frame cannot start before the previous one ended")
    guard
      let second = queue.present(
        by: presenter, epoch: 4, now: 100, deadline: 200, registry: registry, client: client,
        tree: tree)
    else { return context.fail("the second presentation was refused") }
    context.expect(second != frame, "each frame has its own interval")
    context.expect(
      !queue.charge(frame, worker: 101, from: 140, to: 150, capacity: 1024)
        && !queue.complete(frame, by: 20, now: 150),
      "a finished frame is neither charged nor completed again")
    // The demand a worker carries rises as its frame's deadline nears, and a
    // worker with no history is asked for the reference capacity.
    let early = queue.demand(101, now: 100)
    let late = queue.demand(101, now: 190)
    context.expect(
      early > 0 && late >= early, "a worker's demand does not fall as the deadline nears")
    context.expect(queue.removeWorker(102), "a worker leaves the group")
    context.expect(queue.demand(102, now: 150) == 0, "a departed worker carries no demand")

    // Authority is live: a narrowed job ends presentation at once.
    if var narrowed = tree.policy(child) {
      narrowed.entitlements = 0
      context.expect(tree.tighten(child, to: narrowed), "the job loses its GPU entitlement")
      context.expect(queue.complete(second, by: 20, now: 150), "the frame in flight completes")
      context.expect(
        queue.present(
          by: presenter, epoch: 4, now: 200, deadline: 300, registry: registry, client: client,
          tree: tree) == nil, "a process that lost its entitlement presents nothing more")
    } else {
      context.fail("the job's policy could not be read")
    }
    queue.disconnect()
    context.expect(queue.demand(101, now: 150) == 0, "a removed queue carries no demand")
    context.expect(
      registry.remove(proof.context, referencesDrained: { true }), "the context is removed")
  }
  context.completeBehavior()
}

// MARK: - device.kmetal-paravirtual-gpu

private func pixel(_ memory: UnsafeMutableRawBufferPointer, _ index: Int) -> UInt32 {
  UInt32(memory[index &* 4]) | UInt32(memory[index &* 4 &+ 1]) << 8
    | UInt32(memory[index &* 4 &+ 2]) << 16 | UInt32(memory[index &* 4 &+ 3]) << 24
}

/// The KMetal driver contract on the paravirtual GPU (milestone W4's exit,
/// decision GP-062). A client of the contract on one processor presents through the `tessera.tvgpu` queue pair; the device
/// model and the compositor path run on another. The only things the two
/// share are the rings, the doorbell and interrupt edges, and the pixel
/// memory the grant names. The kernel side of the same frames (the charged
/// memory, the context, the frame's work interval and its fence) runs beside
/// the client, as the driver's completion handling would.
private func kmetalOnParavirtualGpu(_ context: inout CaseContext) {
  guard context.actors >= 2 else {
    return context.fail("the device model needs a processor of its own")
  }
  guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
    let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
  else { return context.fail("the negotiated capacity has no layout") }
  let width: UInt32 = 4
  let height: UInt32 = 4
  let outputSide = 8
  let compositor: UInt64 = 9
  let driverProcess: UInt64 = 20
  let epoch: UInt64 = 9
  let binding: UInt64 = 77
  let commandRing = block(commandBytes)
  let receiptRing = block(receiptBytes)
  let surfacePixels = block(Int(width * height * 4), fill: 0x7f)
  let sourcePixels = block(Int(width * height * 4))
  let output = block(outputSide * outputSide * 4, fill: 0xcc)
  let scratch = [block(64), block(64), block(64), block(64)]
  let textureSlots = UnsafeMutableBufferPointer<KMetalTextureSlot>.allocate(capacity: 4)
  textureSlots.initialize(repeating: KMetalTextureSlot())
  let contextSlots = UnsafeMutableBufferPointer<GpuContextSlot>.allocate(capacity: 1)
  contextSlots.initialize(repeating: GpuContextSlot())
  let workers = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
  workers.initialize(repeating: 0)
  let fenceCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  defer {
    commandRing.deallocate()
    receiptRing.deallocate()
    surfacePixels.deallocate()
    sourcePixels.deallocate()
    output.deallocate()
    for buffer in scratch { buffer.deallocate() }
    textureSlots.deinitialize()
    textureSlots.deallocate()
    contextSlots.deinitialize()
    contextSlots.deallocate()
    workers.deallocate()
    fenceCells.deinitialize()
    fenceCells.deallocate()
  }
  let render = kmetalEntitlement()
  withAccounting(&context, entitlements: render, footprint: 1 << 30) {
    context, client, driver, tree, child, _, _ in
    let process = client.member.id
    let surfaceBytes = UInt64(width) * UInt64(height) * 4
    // The kernel's side: the memory is charged to the client, the client
    // holds a live render context on the adapter, and each frame has a work
    // interval and a point on a kernel fence.
    var retired = false
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in retired = true }
    var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 3)
    let fenceIDs = KoidSource()
    guard let processName = installed(driver.install(client.header, rights: 0x200)),
      var commandAllocation = GpuAllocation(id: 61, bytes: UInt64(commandBytes), backing: .system),
      var receiptAllocation = GpuAllocation(id: 62, bytes: UInt64(receiptBytes), backing: .system),
      var surfaceAllocation = GpuAllocation(id: 63, bytes: surfaceBytes, backing: .system),
      var registry = GpuContextRegistry(slots: contextSlots),
      let adapter = GpuAdapterFacts(
        adapter: 44, device: 55, slotEpoch: epoch, supportedOperations: GpuOperationClass.render,
        capabilities: 0, replacing: false),
      let proof = registry.create(
        client: client, tree: tree, adapter: adapter, operations: GpuOperationClass.render),
      var interval = PresentationQueue(
        queue: 10, presenter: process, driver: driverProcess, slotEpoch: epoch,
        context: proof.context, device: proof.device, operations: GpuOperationClass.render,
        registry: registry, client: client, tree: tree, referenceCapacity: 1024, members: workers),
      let fenceStorage = FenceStorage(fenceIDs, waiters: 1),
      var fenceTable = HandleTable(storage: fenceCells, salt: 29),
      var fence = FenceObject(
        header: fenceStorage.header, word: fenceStorage.word, waiters: fenceStorage.waits,
        priorityWaiters: fenceStorage.priorities, waiterIndex: fenceStorage.index),
      let fenceName = installed(fenceTable.install(fenceStorage.header, rights: 195))
    else { return context.fail("the kernel's side of the GPU could not be built") }
    var scheduler = RecordingScheduler(word: fenceStorage.word)
    var charged = true
    for index in 0..<3 {
      let ok: Bool
      switch index {
      case 0:
        ok = footprint.charge(
          &commandAllocation, client: client, name: processName, driver: driver.reader, nonGpu: 0,
          tree: tree, retire: retire)
      case 1:
        ok = footprint.charge(
          &receiptAllocation, client: client, name: processName, driver: driver.reader, nonGpu: 0,
          tree: tree, retire: retire)
      default:
        ok = footprint.charge(
          &surfaceAllocation, client: client, name: processName, driver: driver.reader, nonGpu: 0,
          tree: tree, retire: retire)
      }
      if !ok { charged = false }
    }
    context.expect(
      charged
        && tree.usage(child)?.footprint == UInt64(commandBytes) + UInt64(receiptBytes)
          + surfaceBytes, "the queue pair and the surface are charged to the client's footprint")
    context.expect(
      interval.addWorker(101, owner: driverProcess, epoch: epoch),
      "the driver's completion thread joins the presentation work interval")

    // The paravirtual GPU: negotiation, the two ends of the queue pair, the
    // surface grant, the device lane, and the contract's backend over the guest end.
    guard
      let negotiation = negotiate(
        context: proof.context, epoch: epoch, client: process, device: proof.device),
      let guest = TvGpuGuestEndpoint.initialize(
        commandMemory: commandRing, receiptMemory: receiptRing, negotiation: negotiation),
      let device = TvGpuDeviceEndpoint(
        openingCommandMemory: commandRing, receiptMemory: receiptRing, negotiation: negotiation),
      let grant = MosaicGrant(
        client: process, context: proof.context, compositor: compositor, epoch: epoch,
        surface: 19, width: width, height: height, chargedBytes: surfaceBytes),
      let target = TvGpuSoftwareImage(bytes: surfacePixels, width: width, height: height),
      let surface = TvGpuSoftwareSurface(grant: grant, target: target),
      let identity = TvGpuLaneIdentity(adapter: 44, queue: 41),
      var lane = TvGpuSoftwareDeviceLane(
        surface: surface, endpoint: device, identity: identity, commandScratch: scratch[2],
        completionScratch: scratch[3]),
      let backend = KMetalTvGpuPresentation(
        grant: grant, endpoint: guest, commandScratch: scratch[0], receiptScratch: scratch[1],
        doorbell: SharedDoorbell()),
      let kmetal = KMetalContext(
        process: process, adapter: 44, id: proof.context, epoch: epoch,
        operations: KMetalOperation.render),
      var queue = KMetalPresentationQueue(context: kmetal, backend: backend),
      var textures = KMetalTextureTable(slots: textureSlots),
      let texture = textures.create(
        context: kmetal, binding: binding, width: width, height: height, depth: 1, layers: 1,
        mipLevels: 1, sampleCount: 1, format: KMetalTvGpuTextureProfile.bgra8Unorm,
        layout: KMetalTvGpuTextureProfile.linear, compression: 0,
        usage: KMetalTextureUsage.presentSource)
    else { return context.fail("the paravirtual GPU could not be set up") }

    resetSharedEdges()
    let frames = 48
    var presented = 0
    var clientSound = true
    var composedRight = true
    var separate = true
    var fenceExact = true
    var deadlineCarried = true
    var busyRefused = true
    var deviceSound = true
    var failedExplicitly = false
    var untouched = false
    var lostAfterFailure = false
    var retiredOnlyWhenDrained = false
    var refusedQuietly = false
    var lateFrames: UInt64 = 0
    guestConcurrently(actors: 2) { actor in
      if actor == 1 {
        // The device model and the compositor path.
        var interrupt = SharedInterrupt()
        var edges: UInt32 = 0
        let resolve: (UInt64) -> TvGpuSoftwareSourceGrant? = { image in
          guard image == binding,
            let pixels = TvGpuSoftwareImage(bytes: sourcePixels, width: width, height: height)
          else { return nil }
          return TvGpuSoftwareSourceGrant(
            image: image, client: grant.client, context: grant.context, epoch: grant.epoch,
            pixels: pixels)
        }
        while true {
          if !spin({ doorbellEdges.loadAcquire() != edges || deviceStop.loadAcquire() != 0 }) {
            deviceSound = false
            deviceFault.storeRelease(1)
            return
          }
          if doorbellEdges.loadAcquire() == edges { return }
          edges &+= 1
          // A stalled device reaches the command long after it was sent.
          if deviceStall.loadAcquire() != 0 { _ = logicalClock.wrappingAddRelease(1000) }
          switch lane.pollCommand(now: tick(), resolveRead: resolve, interrupt: &interrupt) {
          case .accepted:
            guard lane.pollRendered(interrupt: &interrupt) == .published,
              let command = lane.outstanding,
              let sampled = lane.sample(by: compositor, command: command),
              let image = TvGpuSoftwareImage(
                bytes: output, width: UInt32(outputSide), height: UInt32(outputSide))
            else {
              deviceSound = false
              deviceFault.storeRelease(1)
              return
            }
            let place = composePlace.loadAcquire()
            lane.holdForCopy()
            let layer = TvGpuSoftwareLayer(
              grant: sampled.grant, image: sampled.image.readOnly, x: Int32(place & 0xff),
              y: Int32(place >> 8))
            var latched = false
            withUnsafePointer(to: layer) { pointer in
              let (admission, composition) = TvGpuSoftwareComposition.begin(
                by: compositor, output: image,
                layers: UnsafeBufferPointer(start: pointer, count: 1))
              guard admission == .admitted, var composition else { return }
              latched = composition.collect() && composition.latch(by: compositor)
            }
            lane.endCopy()
            guard latched,
              lane.publishRelease(
                by: compositor, epoch: command.epoch, serial: command.serial,
                interrupt: &interrupt) == .published
            else {
              deviceSound = false
              deviceFault.storeRelease(1)
              return
            }
          case .rejected:
            _ = deviceRejected.wrappingAddRelease(1)
          case .empty, .transportFault:
            deviceSound = false
            deviceFault.storeRelease(1)
            return
          }
        }
      }

      // The contract's client, and beside it the kernel's bookkeeping for each
      // frame.
      var edges: UInt32 = 0
      func awaitInterrupt() -> Bool {
        guard
          spin({ interruptEdges.loadAcquire() != edges || deviceFault.loadAcquire() != 0 }),
          interruptEdges.loadAcquire() != edges
        else { return false }
        edges &+= 1
        return true
      }
      var number = 0
      while number < frames, clientSound {
        let color = 0xff00_0000 | UInt32(number &* 37 &+ 11) << 8 | UInt32(255 &- number)
        let textured = number % 2 == 1
        if textured {
          var index = 0
          while index < Int(width * height) {
            let value =
              0xff00_0000 | UInt32(index) << 16 | UInt32(number) << 8 | UInt32(index &* 3)
            var byte = 0
            while byte < 4 {
              sourcePixels[index &* 4 &+ byte] = UInt8(truncatingIfNeeded: value >> UInt32(8 &* byte))
              byte &+= 1
            }
            index &+= 1
          }
        }
        let x = number % 5
        let y = (number / 5) % 5
        composePlace.storeRelease(UInt32(x) | UInt32(y) << 8)
        let now = tick()
        let deadline = now &+ 1_000_000
        // Refused before anything is encoded: no command, no doorbell.
        let bellsBefore = doorbellEdges.loadAcquire()
        if queue.present(.clear(1), deadline: now, now: now, context: kmetal, textures: &textures)
          != .refused(.deadlinePassed) || doorbellEdges.loadAcquire() != bellsBefore
        {
          refusedQuietly = false
          clientSound = false
          break
        }
        refusedQuietly = true
        guard
          let ticket = interval.present(
            by: process, epoch: epoch, now: now, deadline: deadline, registry: registry,
            client: client, tree: tree),
          case .submitted(let frame) = queue.present(
            textured ? .texture(texture) : .clear(color), deadline: deadline, now: now,
            context: kmetal, textures: &textures)
        else {
          clientSound = false
          break
        }
        if ticket.deadline != frame.deadline { deadlineCarried = false }
        // A thread waits on the frame's point of the exported fence.
        guard
          case .parked(let waiting) = fence.invoke(
            number: TarwinCall.fenceWait, name: fenceName, value: frame.signalValue, priority: 5,
            table: fenceTable.reader, scheduler: &scheduler, retire: retire)
        else {
          clientSound = false
          break
        }
        if scheduler.boost != 5 { fenceExact = false }
        if queue.present(
          .clear(0), deadline: deadline, now: now, context: kmetal, textures: &textures)
          != .refused(.drawableBusy)
        {
          busyRefused = false
        }
        // GPU completion: the compositor owns the frame from here.
        guard awaitInterrupt() else {
          clientSound = false
          break
        }
        if scheduler.woken.last == waiting { fenceExact = false }
        switch queue.poll(now: tick(), textures: &textures) {
        case .gpuCompleted(let done, let late):
          if done != frame { clientSound = false }
          if late { lateFrames &+= 1 }
          // The driver's completion handling signals exactly that point.
          let reply = fence.invoke(
            number: TarwinCall.fenceSignal, name: fenceName, value: done.signalValue, priority: 0,
            table: fenceTable.reader, scheduler: &scheduler, retire: retire)
          if reply != .ready || scheduler.woken.last != waiting
            || scheduler.values.last != queue.event.value || scheduler.boost != 0
          {
            fenceExact = false
          }
          if !interval.complete(ticket, by: driverProcess, now: tick()) { deadlineCarried = false }
        default:
          clientSound = false
        }
        if textured, textures.inUse(texture) { clientSound = false }
        if queue.drawableAvailable { separate = false }
        // Release: a second, separate event, after the compositor latched.
        guard clientSound, awaitInterrupt() else {
          clientSound = false
          break
        }
        if queue.poll(now: tick(), textures: &textures) != .released(frame)
          || !queue.drawableAvailable
        {
          separate = false
          clientSound = false
          break
        }
        // What the compositor produced, pixel by pixel.
        var row = 0
        while row < outputSide {
          var column = 0
          while column < outputSide {
            let inside =
              column >= x && column < x &+ Int(width) && row >= y && row < y &+ Int(height)
            var expected: UInt32 = 0xff00_0000
            if inside {
              expected =
                textured
                ? pixel(sourcePixels, (row &- y) &* Int(width) &+ (column &- x)) : color
            }
            if pixel(output, row &* outputSide &+ column) != expected { composedRight = false }
            column &+= 1
          }
          row &+= 1
        }
        presented &+= 1
        number &+= 1
      }

      // A frame the device cannot present in time fails explicitly: nothing
      // is drawn, its point fails, and the queue is lost.
      if clientSound {
        var before = [UInt32](repeating: 0, count: Int(width * height))
        var index = 0
        while index < before.count {
          before[index] = pixel(surfacePixels, index)
          index &+= 1
        }
        deviceStall.storeRelease(1)
        let now = tick()
        if case .submitted(let frame) = queue.present(
          .clear(0xffff_ffff), deadline: now &+ 10, now: now, context: kmetal, textures: &textures),
          awaitInterrupt()
        {
          failedExplicitly =
            queue.poll(now: tick(), textures: &textures) == .failed(frame)
            && queue.event.outcome(of: frame.signalValue) == .failed
          untouched = true
          index = 0
          while index < before.count {
            if pixel(surfacePixels, index) != before[index] { untouched = false }
            index &+= 1
          }
          lostAfterFailure =
            queue.isLost
            && queue.present(
              .clear(0), deadline: now &+ 1_000_000_000, now: tick(), context: kmetal,
              textures: &textures) == .refused(.queueLost) && queue.outstanding == frame
          retiredOnlyWhenDrained =
            !queue.retire(textures: &textures, drained: { false })
            && queue.retire(textures: &textures, drained: { true }) && queue.outstanding == nil
        }
        before = []
      }
      deviceStop.storeRelease(1)
    }

    context.expect(deviceSound, "the device model executed every command it was sent")
    context.expect(clientSound, "every frame was submitted, completed and released in order")
    context.expect(presented == frames, "every frame reached the compositor")
    context.expect(composedRight, "the compositor's output holds each frame's exact pixels")
    context.expect(separate, "GPU completion and compositor release are separate events")
    context.expect(busyRefused, "a frame the compositor owns cannot be presented over")
    context.expect(refusedQuietly, "a refused presentation sends nothing to the device")
    context.expect(
      doorbellEdges.loadAcquire() == UInt32(frames &+ 1),
      "the doorbell rang once per published command")
    context.expect(
      interruptEdges.loadAcquire() == UInt32(frames &* 2 &+ 1),
      "one interrupt was raised per completion")
    context.expect(lateFrames == 0, "no frame that met its deadline was reported late")
    context.expect(
      fenceExact, "the kernel fence wakes its waiter at the frame's exact completion point")
    context.expect(
      deadlineCarried, "the frame's deadline is its work interval's deadline, completed by the driver")
    context.expect(
      failedExplicitly && deviceRejected.loadAcquire() == 1,
      "a frame the device reached after its deadline failed explicitly")
    context.expect(untouched, "the failed frame drew nothing")
    context.expect(lostAfterFailure, "the queue is lost after the failure and keeps the frame's memory")
    context.expect(retiredOnlyWhenDrained, "the lost queue is retired only once everything drained")
    context.capture.note("frames presented across processors", UInt64(presented))

    // Teardown, kernel side.
    interval.disconnect()
    context.expect(fenceTable.close(fenceName, retire: retire), "the fence handle closes")
    fence.disconnect(scheduler: &scheduler, retire: retire)
    context.expect(scheduler.consistent, "every fence waiter was woken exactly once")
    var stray = false
    fenceTable.drain { _ in stray = true }
    context.expect(!stray, "the fence's handle table drained")
    context.expect(
      fenceStorage.header.pointee.release() == .destroy, "the fence dies with its last reference")
    fenceStorage.free()
    context.expect(
      footprint.release(&commandAllocation, nonGpu: 0, tree: tree, isRetired: { $0 == 61 })
        && footprint.release(&receiptAllocation, nonGpu: 0, tree: tree, isRetired: { $0 == 62 })
        && footprint.release(&surfaceAllocation, nonGpu: 0, tree: tree, isRetired: { $0 == 63 })
        && tree.usage(child)?.footprint == 0, "the GPU memory is uncharged once drained")
    context.expect(
      registry.remove(proof.context, referencesDrained: { true }), "the context is removed")
    context.expect(
      driver.close(processName, retire: retire) && !retired, "the driver closes its process handle")
  }
  context.completeBehavior()
}


// MARK: - gpu.device-interface

/// The hosting machine's memory evidence for the register file: a fixed
/// window of the case's own memory standing for guest RAM.
private struct InterfaceRig: TvGpuInterfaceMachine {
  let ramBase: UInt64
  let ramBytes: UInt64
  var zeroed1: UInt64 = 0
  var zeroed2: UInt64 = 0

  mutating func validateInterfaceGuestMemory(base: UInt64, bytes: UInt64) -> Bool {
    bytes > 0 && base >= ramBase && base - ramBase <= ramBytes
      && bytes <= ramBytes - (base - ramBase)
  }

  mutating func zeroInterfaceGuestMemory(base: UInt64, bytes: UInt64) -> Bool {
    guard validateInterfaceGuestMemory(base: base, bytes: bytes) else { return false }
    if zeroed1 == 0 { zeroed1 = base } else { zeroed2 = base }
    return true
  }
}

/// The `tessera.tvgpu` device interface register file on target
/// (MosaicDisplay.md, "Device interface 1"; decisions GP-074, GP-075 and
/// GP-076): control-page decode, atomic negotiation through the wire
/// registers, surface registration, doorbell routing and lane teardown,
/// driven as MMIO accesses exactly as a guest driver would issue them.
private func deviceInterface(_ context: inout CaseContext) {
  let laneCount = 2
  let imagesPerLane = 4
  let laneStorage = UnsafeMutablePointer<TvGpuInterfaceLaneSlot>.allocate(capacity: laneCount)
  let imageStorage = UnsafeMutablePointer<TvGpuInterfaceImageSlot>.allocate(
    capacity: laneCount * imagesPerLane)
  for index in 0..<laneCount { laneStorage[index] = TvGpuInterfaceLaneSlot() }
  for index in 0..<(laneCount * imagesPerLane) { imageStorage[index] = TvGpuInterfaceImageSlot() }
  defer {
    laneStorage.deallocate()
    imageStorage.deallocate()
  }
  // The window standing for guest RAM, backed by the case's own memory.
  let backing = block((1 << 20) + 4096)
  defer { backing.baseAddress?.deallocate() }
  // The interface aligns image memory to pages; the window stands for guest
  // RAM, so it is page-aligned itself.
  let ramBase = (UInt64(UInt(bitPattern: backing.baseAddress!)) + 4095) & ~UInt64(4095)
  var machine = InterfaceRig(ramBase: ramBase, ramBytes: UInt64(1 << 20))
  guard var interface = TvGpuDeviceInterface(
    device: 9, deviceEpoch: 3,
    features: TvGpuParavirtualFeature.validMask,
    maximumCommandCapacity: 256, maximumReceiptCapacity: 256,
    lanes: UnsafeMutableBufferPointer(start: laneStorage, count: laneCount),
    images: UnsafeMutableBufferPointer(start: imageStorage, count: laneCount * imagesPerLane),
    imagesPerLane: imagesPerLane)
  else {
    return context.fail("the register file accepts a valid device generation")
  }

  func load(_ offset: UInt64, bytes: Int = 4) -> TvGpuInterfaceOutcome {
    interface.access(.load, offset: offset, bytes: bytes, value: 0, machine: &machine) { _, _ in
      false
    }
  }
  func store(_ offset: UInt64, _ value: UInt64, bytes: Int = 4) -> TvGpuInterfaceOutcome {
    interface.access(
      .store, offset: offset, bytes: bytes, value: value, machine: &machine) { _, _ in false }
  }
  func word(_ offset: UInt64, bytes: Int = 4) -> UInt64? {
    if case .load(let value) = load(offset, bytes: bytes) { return value }
    return nil
  }

  // Identity is exact from the first access.
  context.expect(
    word(TvGpuDeviceInterface.magicOffset) == UInt64(TvGpuDeviceInterface.magic),
    "the control page names the tessera.tvgpu interface")
  context.expect(
    word(TvGpuDeviceInterface.versionOffset) == 1, "interface version 1")
  context.expect(
    word(TvGpuDeviceInterface.laneCountOffset) == 2, "the lane count is exact")
  // Width, alignment and range discipline.
  context.expect(load(0, bytes: 2) == .fault, "a narrow load faults")
  context.expect(load(2, bytes: 4) == .fault, "a misaligned load faults")
  context.expect(load(8, bytes: 4) == .fault, "a narrow feature load faults")
  context.expect(store(0, 1) == .fault, "the identity registers are read-only")
  context.expect(
    interface.access(.fetch, offset: 0, bytes: 4, value: 0, machine: &machine) { _, _ in false }
      == .fault, "a fetch of the control page faults")

  // Negotiation through the wire registers is atomic and publishes the lane.
  let commandRing = ramBase + 0x1000
  let receiptRing = ramBase + 0x8000
  store(TvGpuDeviceInterface.reqFeaturesOffset, 0, bytes: 8)
  store(TvGpuDeviceInterface.reqCommandCapacityOffset, 64)
  store(TvGpuDeviceInterface.reqReceiptCapacityOffset, 64)
  store(TvGpuDeviceInterface.reqClientOffset, 7, bytes: 8)
  store(TvGpuDeviceInterface.reqContextOffset, 11, bytes: 8)
  store(TvGpuDeviceInterface.commandRingBaseOffset, commandRing, bytes: 8)
  store(TvGpuDeviceInterface.receiptRingBaseOffset, receiptRing, bytes: 8)
  store(TvGpuDeviceInterface.negotiateOffset, 1)
  context.expect(
    word(TvGpuDeviceInterface.negotiateResultOffset) == 1, "a valid negotiation is accepted")
  context.expect(
    word(TvGpuDeviceInterface.laneStatusOffset) == 1, "the lane is live after acceptance")
  let laneEpoch = word(TvGpuDeviceInterface.laneEpochOffset, bytes: 8)
  context.expect(laneEpoch != nil && laneEpoch != 0, "the lane epoch is nonzero")
  context.expect(
    machine.zeroed1 == commandRing && machine.zeroed2 == receiptRing,
    "both rings were zeroed before publication")
  let live = interface.liveLane(0)
  context.expect(
    live?.negotiation.client == 7 && live?.negotiation.context == 11
      && live?.negotiation.slotEpoch == laneEpoch,
    "the live lane reconstructs the exact negotiation")

  // A refused negotiation publishes nothing: over-capacity rings.
  store(TvGpuDeviceInterface.laneResetOffset, 1)
  interface.completeTeardown(0)
  store(TvGpuDeviceInterface.reqCommandCapacityOffset, 65_536)
  store(TvGpuDeviceInterface.negotiateOffset, 1)
  context.expect(
    word(TvGpuDeviceInterface.negotiateResultOffset) == 2, "over-capacity refuses")
  context.expect(
    word(TvGpuDeviceInterface.laneStatusOffset) == 0, "refusal leaves the lane idle")
  store(TvGpuDeviceInterface.reqCommandCapacityOffset, 64)
  store(TvGpuDeviceInterface.negotiateOffset, 1)
  context.expect(
    word(TvGpuDeviceInterface.negotiateResultOffset) == 1, "a rewritten request negotiates")

  // Request registers are idle-only.
  context.expect(
    store(TvGpuDeviceInterface.reqClientOffset, 99, bytes: 8) == .fault,
    "a request store on a live lane faults")

  // The lane's one surface registers through the wire.
  let surfaceBacking = ramBase + 0x1_0000
  store(TvGpuDeviceInterface.regIdOffset, 5, bytes: 8)
  store(TvGpuDeviceInterface.regBaseOffset, surfaceBacking, bytes: 8)
  store(TvGpuDeviceInterface.regBytesOffset, 64 * 64 * 4, bytes: 8)
  store(TvGpuDeviceInterface.regWidthOffset, 64)
  store(TvGpuDeviceInterface.regHeightOffset, 64)
  store(TvGpuDeviceInterface.regSubmitOffset, 3)
  context.expect(
    word(TvGpuDeviceInterface.regResultOffset) == 1, "the surface registration is accepted")
  context.expect(
    interface.surfaceImage(lane: 0)?.id == 5, "the lane binds exactly its surface")
  store(TvGpuDeviceInterface.regIdOffset, 6, bytes: 8)
  store(TvGpuDeviceInterface.regSubmitOffset, 3)
  context.expect(
    word(TvGpuDeviceInterface.regResultOffset) == 2, "a second surface refuses")

  // Doorbell routing follows lane liveness.
  let slot0 = TvGpuDeviceInterface.doorbellSlotBase(lane: 0)
  context.expect(
    interface.access(.store, offset: slot0, bytes: 4, value: 0, machine: &machine) { _, _ in
      false
    } == .doorbell(lane: 0, offset: 0), "a live lane's doorbell store routes")
  let slot1 = TvGpuDeviceInterface.doorbellSlotBase(lane: 1)
  context.expect(
    interface.access(.store, offset: slot1, bytes: 4, value: 0, machine: &machine) { _, _ in
      false
    } == .fault, "an idle lane's doorbell slot is not present")

  // Teardown closes the doorbell first and idles only after the drain.
  store(TvGpuDeviceInterface.laneResetOffset, 1)
  context.expect(
    interface.access(.store, offset: slot0, bytes: 4, value: 0, machine: &machine) { _, _ in
      false
    } == .fault, "teardown closes the doorbell before the drain")
  context.expect(
    word(TvGpuDeviceInterface.laneStatusOffset) != 0, "the lane is not idle mid-drain")
  interface.completeTeardown(0)
  context.expect(
    word(TvGpuDeviceInterface.laneStatusOffset) == 0, "the lane idles after the drain")
  context.expect(
    interface.surfaceImage(lane: 0) == nil, "teardown retires the surface registration")
  context.completeBehavior()
}

public func gpuCases() -> [GuestCase] {
  [
    GuestCase("gpu.memory-charging") { context in
      measuredCaseBehavior(
        &context, rowKind: "gpu-behavior", health: "tarwin-gpu-health",
        behavior: "memory-charging-and-aliasing", memoryCharging)
    },
    GuestCase("gpu.device-local-aperture") { context in
      measuredCaseBehavior(
        &context, rowKind: "gpu-behavior", health: "tarwin-gpu-health",
        behavior: "device-local-aperture-validation", deviceLocalAperture)
    },
    GuestCase("gpu.fences") { context in
      measuredCaseBehavior(
        &context, rowKind: "gpu-behavior", health: "tarwin-gpu-health",
        behavior: "fence-export-wait-signal-cancellation-removal-and-qos-donation", fences)
    },
    GuestCase("gpu.address-spaces") { context in
      measuredCaseBehavior(
        &context, rowKind: "gpu-behavior", health: "tarwin-gpu-health",
        behavior: "gpu-address-space-validation", addressSpaces)
    },
    GuestCase("gpu.user-mode-queues") { context in
      measuredCaseBehavior(
        &context, rowKind: "gpu-behavior", health: "tarwin-gpu-health",
        behavior: "user-mode-queue-transport-with-fault-injection", userModeQueues)
    },
    GuestCase("gpu.presentation-deadline") { context in
      measuredCaseBehavior(
        &context, rowKind: "gpu-behavior", health: "tarwin-gpu-health",
        behavior: "presentation-deadline", presentationDeadline)
    },
    GuestCase("device.kmetal-paravirtual-gpu") { context in
      measuredCaseBehavior(
        &context, rowKind: "device-behavior", health: "tarwin-device-health",
        behavior: "kmetal-presentation-on-paravirtual-gpu", kmetalOnParavirtualGpu)
    },
    GuestCase("gpu.device-interface") { context in
      measuredCaseBehavior(
        &context, rowKind: "gpu-behavior", health: "tarwin-gpu-health",
        behavior: "device-interface", deviceInterface)
    },
  ]
}
