import GuestPlatform
import GuestRuntime
import GuestSuite
import TarwinHV
import TarwinIPC
import TarwinIPCChannels
import TarwinMM
import TarwinObject
import TarwinProbe
import TarwinTaskCore
import TarwinTime

// On-target cases for the §32 limits that have a kernel mechanism on main.
// Each hands the engine in LimitEngine.swift the mechanism that enforces the
// limit; none states the limit itself.

#if arch(arm64)
  private let memoryArchitecture = MemoryArchitecture.aarch64
  private let memoryPageSize = 16384
#elseif arch(riscv64)
  private let memoryArchitecture = MemoryArchitecture.rv64
  private let memoryPageSize = 4096
#elseif arch(x86_64)
  private let memoryArchitecture = MemoryArchitecture.x64
  private let memoryPageSize = 4096
#endif

private func jobPolicy(processes: UInt64, threads: UInt64, handles: UInt64) -> JobPolicy? {
  guard processes <= UInt64(UInt32.max), threads <= UInt64(UInt32.max),
    handles <= UInt64(UInt32.max)
  else { return nil }
  return JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: .max, cpuLimitPpb: 1_000_000_000,
    cpuWindowNS: 1, ioCeiling: .max, maximumProcesses: UInt32(processes),
    maximumThreadsPerProcess: UInt32(threads), maximumHandlesPerProcess: UInt32(handles),
    entitlementCeiling: .max, killOnClose: false)
}

/// Runs `body` with a job table holding one root job under `policy`.
private func withRootJob(_ policy: JobPolicy, _ body: (inout JobTable) -> Void) -> Bool {
  let storage = UnsafeMutableBufferPointer<JobSlot>.allocate(capacity: 1)
  storage.initialize(repeating: JobSlot())
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  var table = JobTable(storage: storage)
  guard table.createRoot(id: 1, policy: policy) else { return false }
  body(&table)
  return true
}

// The widest job policy the kernel constructs, one ceiling at a time.
private func widestPolicy() -> (processes: UInt64, threads: UInt64, handles: UInt64)? {
  let ceiling = UInt64(UInt32.max)
  guard
    let processes = largestAccepted(ceiling: ceiling, {
      jobPolicy(processes: $0, threads: 1, handles: 1) != nil
    }),
    let threads = largestAccepted(ceiling: ceiling, {
      jobPolicy(processes: 1, threads: $0, handles: 1) != nil
    }),
    let handles = largestAccepted(ceiling: ceiling, {
      jobPolicy(processes: 1, threads: 1, handles: $0) != nil
    })
  else { return nil }
  return (processes, threads, handles)
}

private func processors(_ context: inout CaseContext) {
  let heap = HeapMark()
  let slots = UnsafeMutableBufferPointer<KernelStackSlot>.allocate(capacity: 1)
  slots.initialize(repeating: KernelStackSlot())
  var result = measureLimit(actors: context.actors) { total in
    guard total <= UInt64(Int32.max),
      let table = KernelStackTable(
        slots: slots, architecture: memoryArchitecture, cpuCount: Int(total))
    else { return false }
    return table.cpuCount == Int(total)
  }
  slots.deinitialize()
  slots.deallocate()
  result.heapRestored = heap.restored
  reportMaximum(&context, unit: "cpus", override: false, result)
}

private func physicalMemory(_ context: inout CaseContext) {
  let heap = HeapMark()
  // A map whose last page ends at `total`: whole pages for a page multiple,
  // and a one-byte tail for the probe one byte beyond the boundary.
  let page: UInt64 = 4096
  var result = measureLimit(actors: context.actors, granule: page) { total in
    let base = (total &- 1) & ~(page &- 1)
    let entry = PhysicalMemoryMapEntry(base: base, length: total &- base, kind: .usable)
    return withUnsafePointer(to: entry) {
      validPhysicalMemoryMap(UnsafeBufferPointer(start: $0, count: 1))
    }
  }
  result.heapRestored = heap.restored
  reportMaximum(&context, unit: "bytes", override: false, result)
}

private func numaNodes(_ context: inout CaseContext) {
  let heap = HeapMark()
  // The mechanism is the memory manager's machine-topology validation: a
  // firmware statement of `total` nodes either validates as a machine whole
  // or is refused before any table is written. The exact search doubles
  // from one node, so the largest population it ever constructs is the first
  // power of two past the boundary; storage is sized for that probe, never
  // for the boundary itself, and one CPU in node zero with no memory ranges
  // is a valid machine at every population.
  let probeStorage = 128
  let cpuNode = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 1)
  cpuNode.initialize(repeating: 0)
  let distances = UnsafeMutableBufferPointer<UInt8>.allocate(
    capacity: probeStorage * probeStorage)
  let rankings = UnsafeMutableBufferPointer<UInt8>.allocate(
    capacity: probeStorage * probeStorage)
  let ranges = UnsafeMutableBufferPointer<MemoryNodeRange>.allocate(capacity: 1)
  let nodeCPUs = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 1)
  let nodeCPUStart = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: probeStorage + 1)
  var result = measureLimit(actors: context.actors) { total in
    guard total >= 1, total <= UInt64(probeStorage) else { return false }
    let count = Int(total)
    var row = 0
    while row < count {
      var column = 0
      while column < count {
        distances[row * count + column] =
          row == column
          ? MemoryNodeTopology.localDistance : MemoryNodeTopology.localDistance &+ 10
        column &+= 1
      }
      row &+= 1
    }
    return MemoryNodeTopology(
      nodeCount: count, cpuCount: 1,
      cpuNode: UnsafeMutableBufferPointer(rebasing: cpuNode[0..<1]),
      distances: UnsafeMutableBufferPointer(rebasing: distances[0..<(count * count)]),
      ranges: UnsafeMutableBufferPointer(rebasing: ranges[0..<0]),
      rankings: UnsafeMutableBufferPointer(rebasing: rankings[0..<(count * count)]),
      nodeCPUs: UnsafeMutableBufferPointer(rebasing: nodeCPUs[0..<1]),
      nodeCPUStart: UnsafeMutableBufferPointer(rebasing: nodeCPUStart[0..<(count + 1)])) != nil
  }
  cpuNode.deinitialize()
  cpuNode.deallocate()
  distances.deallocate()
  rankings.deallocate()
  ranges.deallocate()
  nodeCPUs.deallocate()
  nodeCPUStart.deallocate()
  result.heapRestored = heap.restored
  reportMaximum(&context, unit: "nodes", override: false, result)
}

private func processes(_ context: inout CaseContext) {
  guard let widest = widestPolicy(),
    let policy = jobPolicy(
      processes: widest.processes, threads: widest.threads, handles: widest.handles)
  else {
    reportMaximum(&context, unit: "processes", override: false, LimitMeasurement())
    return
  }
  let heap = HeapMark()
  var result = LimitMeasurement()
  let created = withRootJob(policy) { table in
    // The table keeps the population; this count only mirrors what the
    // table itself admitted and released.
    var live: UInt64 = 0
    result = measureLimit(
      actors: context.actors, LimitShape(largestStep: 1),
      admit: { _ in
        guard table.addProcess(to: 1, initialFootprint: 0) else { return false }
        live &+= 1
        return true
      },
      release: { _ in
        guard table.removeProcess(from: 1, finalFootprint: 0) else { return false }
        live &-= 1
        return true
      },
      population: { live })
  }
  result.heapRestored = heap.restored
  reportMaximum(
    &context, unit: "processes", override: false, result,
    extra: [("the kernel created a root job under its widest policy", created)])
}

private func threads(_ context: inout CaseContext, policyOverride: Bool) {
  guard let widest = widestPolicy(), widest.threads <= UInt64(UInt32.max) else {
    reportMaximum(
      &context, unit: "threads-per-process", override: policyOverride, LimitMeasurement())
    return
  }
  // Without an override a process gets the width the kernel gives a job
  // whose policy states none, under a parent that allows the widest.
  let width =
    policyOverride
    ? widest.threads
    : UInt64(JobLimits.threadsPerProcess(requested: 0, ceiling: UInt32(widest.threads)))
  guard let policy = jobPolicy(processes: 1, threads: width, handles: 1) else {
    reportMaximum(
      &context, unit: "threads-per-process", override: policyOverride, LimitMeasurement())
    return
  }
  let heap = HeapMark()
  var result = LimitMeasurement()
  let created = withRootJob(policy) { table in
    result = measureLimit(actors: context.actors) { total in
      total >= 1 && total &- 1 <= UInt64(UInt32.max)
        && table.canCreateThread(in: 1, existingThreadsInProcess: UInt32(total &- 1))
    }
  }
  result.heapRestored = heap.restored
  var extra: [(StaticString, Bool)] = [
    ("the kernel created a root job under the thread policy", created)
  ]
  if policyOverride {
    extra.append(
      (
        "a policy one thread wider is refused",
        jobPolicy(processes: 1, threads: widest.threads &+ 1, handles: 1) == nil
      ))
  } else {
    extra.append(
      (
        "a job under a narrower parent gets the parent's width, not the default",
        width >= 2
          && JobLimits.threadsPerProcess(requested: 0, ceiling: UInt32(width &- 1))
            == UInt32(width &- 1)
      ))
    extra.append(
      (
        "a stated width is taken as stated",
        JobLimits.threadsPerProcess(requested: UInt32(width &+ 1), ceiling: UInt32(widest.threads))
          == UInt32(width &+ 1)
      ))
  }
  reportMaximum(
    &context, unit: "threads-per-process", override: policyOverride, result, extra: extra)
}

private func handles(_ context: inout CaseContext, policyOverride: Bool) {
  guard let widest = widestPolicy() else {
    reportMaximum(
      &context, unit: "handles-per-process", override: policyOverride, LimitMeasurement())
    return
  }
  // Without an override a process gets the kernel's default table size.
  let slots = policyOverride ? widest.handles : UInt64(HandleLayout.defaultSlots)
  guard let policy = jobPolicy(processes: 1, threads: 1, handles: slots) else {
    reportMaximum(
      &context, unit: "handles-per-process", override: policyOverride, LimitMeasurement())
    return
  }
  let heap = HeapMark()
  var result = LimitMeasurement()
  let created = withRootJob(policy) { table in
    result = measureLimit(actors: context.actors) { total in
      total >= 1 && total &- 1 <= UInt64(UInt32.max)
        && table.canInstallHandle(in: 1, existingHandlesInProcess: UInt32(total &- 1))
    }
  }
  result.heapRestored = heap.restored
  var extra: [(StaticString, Bool)] = [
    ("the kernel created a root job under the handle policy", created)
  ]
  if policyOverride {
    extra.append(
      (
        "a policy one handle wider is refused",
        jobPolicy(processes: 1, threads: 1, handles: widest.handles &+ 1) == nil
      ))
    extra.append(
      (
        "the policy ceiling is the widest handle table the kernel lays out",
        widest.handles == UInt64(HandleLayout.maximumSlots)
      ))
  }
  reportMaximum(
    &context, unit: "handles-per-process", override: policyOverride, result, extra: extra)
}

private func channelBytes(_ context: inout CaseContext) {
  let heap = HeapMark()
  var result = measureLimit(actors: context.actors) { channelMessageFits($0, 0) }
  result.heapRestored = heap.restored
  reportMaximum(&context, unit: "bytes-per-message", override: false, result)
}

private func channelHandles(_ context: inout CaseContext) {
  let heap = HeapMark()
  var result = measureLimit(actors: context.actors) { channelMessageFits(0, $0) }
  result.heapRestored = heap.restored
  reportMaximum(&context, unit: "handles-per-message", override: false, result)
}

/// Whether the kernel constructs a channel queue over storage for `messages`.
private func withChannelQueue(messages: Int, _ body: (inout ChannelQueue) -> Void) -> Bool {
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: messages)
  lengths.initialize(repeating: ChannelSize())
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: messages, alignment: 16)
  // Grant storage holds only unread handles and stays uninitialized.
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: messages &* 64)
  defer {
    grants.deallocate()
    payload.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
  }
  guard var queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants) else {
    return false
  }
  body(&queue)
  queue.closeReceiver(retire: { _ in })
  return true
}

private func channelQueue(_ context: inout CaseContext, option: Bool) {
  // A channel gets the default depth unless its creator asks for the option.
  let messages = option ? ChannelQueue.maxMessages : ChannelQueue.defaultMessages
  let heap = HeapMark()
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let byte = UnsafeMutableRawBufferPointer.allocate(byteCount: 1, alignment: 1)
  byte.storeBytes(of: 0x5a, as: UInt8.self)
  let none = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
  var result = LimitMeasurement()
  var constructed = false
  if var table = HandleTable(storage: cells, salt: 1) {
    constructed = withChannelQueue(messages: messages) { queue in
      result = measureLimit(
        actors: context.actors, LimitShape(largestStep: 1),
        admit: { _ in
          queue.write(
            UnsafeRawBufferPointer(byte), names: UnsafeBufferPointer(none), from: &table,
            invalidate: { _ in }, retire: { _ in }) == .ok
        },
        release: { _ in
          var size = ChannelSize()
          return queue.read(into: byte, names: none, to: &table, size: &size) == .ok
        },
        population: { UInt64(queue.count) })
    }
    cells.deinitialize()
  }
  byte.deallocate()
  cells.deallocate()
  result.heapRestored = heap.restored
  var extra: [(StaticString, Bool)] = [
    ("the kernel constructed the queue over this depth", constructed)
  ]
  if option {
    extra.append(
      (
        "the kernel refuses a queue one message deeper than the option",
        !withChannelQueue(messages: messages &+ 1) { _ in }
      ))
  }
  reportMaximum(&context, unit: "messages-per-channel", override: option, result, extra: extra)
}

private func portPackets(_ context: inout CaseContext) {
  // The deepest port the credit accounting serves at all.
  let deepest = largestAccepted(ceiling: UInt64(UInt32.max)) {
    PortCredits(capacity: UInt32($0), pending: 0, available: 0).free() == UInt32($0)
  }
  guard let deepest else {
    reportMaximum(
      &context, unit: "pending-user-packets-per-port", override: false, LimitMeasurement())
    return
  }
  let heap = HeapMark()
  var credits = PortCredits(capacity: UInt32(deepest), pending: 0, available: 0)
  var result = measureLimit(
    actors: context.actors, LimitShape(largestStep: 1),
    admit: { _ in credits.postUser() },
    release: { _ in credits.take() },
    population: { UInt64(credits.available) &+ UInt64(credits.pending) })
  result.heapRestored = heap.restored
  var beyond = PortCredits(capacity: UInt32(deepest) &+ 1, pending: 0, available: 0)
  let beyondPosted = beyond.postUser()
  let beyondReserved = beyond.reserve()
  reportMaximum(
    &context, unit: "pending-user-packets-per-port", override: false, result,
    extra: [("a port one packet deeper accepts nothing", !beyondPosted && !beyondReserved)])
}

private func ringEntries(_ context: inout CaseContext) {
  let result = measureRange(actors: context.actors) { count in
    // Both record strides must agree on every count.
    let narrow = RingGeometry(count: count, stride: 64).valid()
    let wide = RingGeometry(count: count, stride: 128).valid()
    return narrow && wide
  }
  reportRange(&context, unit: "entries", result)
}

/// Raw storage for as many mapping records as the heap gives in one block
/// while leaving room for everything else a case allocates, or nil. The
/// kernel initializes the records it is given, so the storage starts raw.
private func widestMappingStorage() -> UnsafeMutableBufferPointer<MappingRecord>? {
  let stride = MemoryLayout<MappingRecord>.stride
  let alignment = MemoryLayout<MappingRecord>.alignment
  var records = 1 << 26
  while records >= 2 {
    var block: UnsafeMutableRawPointer? = nil
    if guestPosixMemalign(&block, alignment, records &* stride) == 0, let block {
      var spare: UnsafeMutableRawPointer? = nil
      if guestPosixMemalign(&spare, 16, 16 << 20) == 0 {
        guestFree(spare)
        return UnsafeMutableBufferPointer(
          start: block.bindMemory(to: MappingRecord.self, capacity: records), count: records)
      }
      guestFree(block)
    }
    records /= 2
  }
  return nil
}

/// Runs `body` with a process address space whose mapping records are the
/// first `count` of `storage`, and with the kernel's own count of its active
/// mappings; false when the kernel refuses that storage.
private func withAddressSpace(
  over storage: UnsafeMutableBufferPointer<MappingRecord>, count: Int,
  _ body: (borrowing UserAddressSpace, () -> UInt64) -> Void
) -> Bool {
  guard count >= 1, count <= storage.count else { return false }
  let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 1)
  reservations.initialize(repeating: ReservationRecord())
  let index = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
  index.initialize(to: UserAddressSpaceIndex())
  defer {
    index.deinitialize(count: 1)
    index.deallocate()
    reservations.deinitialize()
    reservations.deallocate()
  }
  guard
    let space = UserAddressSpace(
      mappings: UnsafeMutableBufferPointer(rebasing: storage[0..<count]),
      reservations: reservations, index: index, architecture: memoryArchitecture, userBits: 47)
  else { return false }
  body(space) { UInt64(index.pointee.activeMappings) }
  return true
}

private func mappings(_ context: inout CaseContext) {
  let unit: StaticString = "mappings-per-process"
  let heap = HeapMark()
  var result = LimitMeasurement()
  var widestBuilt = false
  var holdsItsStorage = false
  var refusalIsCapacity = false
  var widest: UInt64? = nil
  let memory = SpaceMemory(pageSize: memoryPageSize)
  if let storage = widestMappingStorage() {
    // The most mapping records the kernel lays an address space over. The
    // search stays inside the storage, so it finds nothing when the kernel
    // accepts all of it.
    widest = largestAccepted(ceiling: UInt64(storage.count)) { count in
      withAddressSpace(over: storage, count: Int(count)) { _, _ in }
    }
    if let widest, let objects = memory.space(),
      let object = objects.create(kind: .anonymous, pages: 1)
    {
      let page = UInt64(memoryPageSize)
      let first: UInt64 = 0x1_0000_0000
      // Mapping `n` is one read-only page at the n-th page above `first`.
      func map(_ space: borrowing UserAddressSpace, _ position: UInt64) -> Bool {
        space.map(
          space: objects, object: object, objectOffset: 0, size: page, fixedBase: nil,
          dynamicBase: first &+ position &* page, protection: .read, writeRight: false,
          executeRight: false) != nil
      }
      widestBuilt = withAddressSpace(over: storage, count: Int(widest)) { space, active in
        var live: UInt64 = 0
        result = measureLimit(
          actors: context.actors, LimitShape(largestStep: 1),
          admit: { _ in
            guard map(space, live) else { return false }
            live &+= 1
            return true
          },
          release: { _ in
            guard live > 0, space.unmap(base: first &+ (live &- 1) &* page) else { return false }
            live &-= 1
            return true
          },
          population: active)
        holdsItsStorage = result.accepted == widest
      }
      // On a small address space: the mapping refused when the records are
      // used up is the one admitted as soon as a record is free, so the
      // refusal is the record count and not the placement.
      let few = 8
      _ = withAddressSpace(over: storage, count: few) { space, active in
        var filled = true
        var position: UInt64 = 0
        while position < UInt64(few) {
          if !map(space, position) { filled = false }
          position &+= 1
        }
        let refused = !map(space, UInt64(few))
        let freed = space.unmap(base: first)
        let admitted = map(space, UInt64(few))
        var emptied = true
        position = 1
        while position <= UInt64(few) {
          if !space.unmap(base: first &+ position &* page) { emptied = false }
          position &+= 1
        }
        refusalIsCapacity = filled && refused && freed && admitted && emptied && active() == 0
      }
    }
    guestFree(UnsafeMutableRawPointer(storage.baseAddress))
  }
  memory.release()
  result.heapRestored = heap.restored
  reportMaximum(
    &context, unit: unit, override: false, result,
    extra: [
      ("the kernel refused mapping storage wider than its widest", widest != nil),
      ("the kernel built an address space over its widest mapping storage", widestBuilt),
      ("a process held exactly as many mappings as that storage has records", holdsItsStorage),
      (
        "a mapping refused for want of a record is admitted once one is released",
        refusalIsCapacity
      ),
    ])
}

private func memoryObjectBytes(_ context: inout CaseContext) {
  let heap = HeapMark()
  // An object of `total` bytes needs this many pages at each supported page
  // size, and the kernel bounds the pages an object may have.
  var result = measureLimit(actors: context.actors, granule: 4096) { total in
    for pageSize: UInt64 in [4096, 16384] {
      guard let limit = memoryObjectPageLimit(pageSize: Int(pageSize)) else { return false }
      let pages = total / pageSize &+ (total % pageSize == 0 ? 0 : 1)
      if pages > UInt64(limit) { return false }
    }
    return true
  }
  result.heapRestored = heap.restored
  reportMaximum(&context, unit: "bytes", override: false, result)
}

private func withTimerQueue(slots: Int, _ body: (inout OneShotTimers) -> Void) -> Bool {
  let storage = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: slots)
  storage.initialize(repeating: TimerSlot())
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard
    var queue = OneShotTimers(storage: storage, identity: 1, domain: .monotonic, wakesSystem: false)
  else { return false }
  body(&queue)
  return true
}

private func timers(_ context: inout CaseContext) {
  // The largest per-process timer queue the kernel constructs.
  let largest = largestAccepted(ceiling: 1 << 24) { slots in
    withTimerQueue(slots: Int(slots)) { _ in }
  }
  guard let largest else {
    reportMaximum(&context, unit: "timers-per-process", override: false, LimitMeasurement())
    return
  }
  let heap = HeapMark()
  var result = LimitMeasurement()
  let keys = UnsafeMutablePointer<TimerKey>.allocate(capacity: Int(largest))
  let now = SystemTime(monotonic: 0, boot: 0, utc: nil)
  let constructed = withTimerQueue(slots: Int(largest)) { queue in
    var armed = 0
    result = measureLimit(
      actors: context.actors, LimitShape(largestStep: 1),
      admit: { _ in
        guard armed < Int(largest),
          let key = queue.arm(
            deadline: UInt64(armed) &+ 1, at: now, tolerance: .strict,
            cookie: UInt64(armed) &+ 1)
        else { return false }
        (keys + armed).initialize(to: key)
        armed &+= 1
        return true
      },
      release: { _ in
        guard armed > 0, queue.cancel((keys + (armed &- 1)).move()) else { return false }
        armed &-= 1
        return true
      },
      population: { UInt64(queue.count) })
  }
  keys.deallocate()
  result.heapRestored = heap.restored
  reportMaximum(
    &context, unit: "timers-per-process", override: false, result,
    extra: [("the kernel constructed its largest timer queue", constructed)])
}

private func virtualMachines(_ context: inout CaseContext) {
  let heap = HeapMark()
  let host = GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: false, confidential: false, attestation: false, nestedConfidential: false,
    addressBits: 48, cpuFeatures: 0)
  var result = measureLimit(actors: context.actors) { total in
    total >= 1 && admitGuest(host, 48, 0, false, false, true, false, total &- 1) == .ok
  }
  result.heapRestored = heap.restored
  reportMaximum(&context, unit: "virtual-machines-per-process", override: false, result)
}

private func virtualProcessors(_ context: inout CaseContext) {
  let heap = HeapMark()
  var result = measureLimit(actors: context.actors) { total in
    total >= 1 && admitVcpu(total &- 1, false, total &- 1) == .ok
  }
  result.heapRestored = heap.restored
  reportMaximum(&context, unit: "virtual-cpus-per-machine", override: false, result)
}

private func probeInstructions(_ context: inout CaseContext) {
  let heap = HeapMark()
  // The verifier's cost accounting: a program whose proven worst case is
  // `total` instructions is accepted unless the accounting marks it invalid.
  var result = measureLimit(actors: context.actors) { total in
    sequentialCost(total, 0) != ProbeLimit.invalid
  }
  result.heapRestored = heap.restored
  reportMaximum(&context, unit: "worst-case-instructions", override: false, result)
}

private func probeMapEntries(_ context: inout CaseContext) {
  let heap = HeapMark()
  var result = measureLimit(actors: context.actors) { total in
    validMap(ProbeMapShape(kind: .arrayMap, capacity: total, elementSize: 1), 1, .max)
  }
  result.heapRestored = heap.restored
  reportMaximum(&context, unit: "entries-per-map", override: false, result)
}

func limitCases() -> [GuestCase] {
  [
    GuestCase("limits.cpus", processors),
    GuestCase("limits.physical-memory", physicalMemory),
    GuestCase("limits.numa-nodes", numaNodes),
    GuestCase("limits.processes", processes),
    GuestCase("limits.threads-default") { threads(&$0, policyOverride: false) },
    GuestCase("limits.threads-policy") { threads(&$0, policyOverride: true) },
    GuestCase("limits.handles-default") { handles(&$0, policyOverride: false) },
    GuestCase("limits.handles-policy") { handles(&$0, policyOverride: true) },
    GuestCase("limits.channel-bytes", channelBytes),
    GuestCase("limits.channel-handles", channelHandles),
    GuestCase("limits.queue-default") { channelQueue(&$0, option: false) },
    GuestCase("limits.queue-option") { channelQueue(&$0, option: true) },
    GuestCase("limits.port-packets", portPackets),
    GuestCase("limits.ring-range-and-power-of-two", ringEntries),
    GuestCase("limits.mappings", mappings),
    GuestCase("limits.memory-object-bytes", memoryObjectBytes),
    GuestCase("limits.timers", timers),
    GuestCase("limits.virtual-machines", virtualMachines),
    GuestCase("limits.vcpus", virtualProcessors),
    GuestCase("limits.probe-instructions", probeInstructions),
    GuestCase("limits.probe-map-entries", probeMapEntries),
  ]
}
