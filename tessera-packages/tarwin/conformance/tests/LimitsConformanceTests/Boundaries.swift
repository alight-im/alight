import LimitSearch
import TarwinArchHostedMachine
import TarwinHV
import TarwinIPC
import TarwinIPCChannels
import TarwinMM
import TarwinObject
import TarwinProbe
import TarwinTaskCore
import TarwinTime
import Testing

private func makesCompletionPort(_ storage: UnsafeMutableBufferPointer<PortSlot>) -> Bool {
  guard let port = CompletionPort(storage: storage) else { return false }
  _ = port.readable
  return true
}

private func makesTimerQueue(_ storage: UnsafeMutableBufferPointer<TimerSlot>) -> Bool {
  guard let queue = OneShotTimers(storage: storage, identity: 1, domain: .monotonic, wakesSystem: false)
  else { return false }
  _ = queue.count
  return true
}

// §32 boundary conformance pins. Each test checks the boundary and the first
// representable input beyond it. These are mechanism conformance tests, not
// evidence that a kernel can sustain the full system-wide population.
private func handleTableAdmits(slots: Int) -> Bool {
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: slots)
  defer { cells.deallocate() }
  guard let table = HandleTable(storage: cells, salt: 1) else { return false }
  let usable = table.freeCount == slots
  cells.deinitialize()
  return usable
}

// Handle width is observable in two places: table storage wider than the
// representable index space is invalid input, while an unstated job width
// inherits the narrower default rather than the architectural maximum.
@Test func handleTableLimitAndDefaultPolicyAreBehavioral() {
  #expect(handleTableAdmits(slots: Int(HandleLayout.maximumSlots)))
  #expect(!handleTableAdmits(slots: Int(HandleLayout.maximumSlots) + 1))

  let inherited = JobLimits.handlesPerProcess(
    requested: 0, ceiling: HandleLayout.maximumSlots)
  #expect(inherited < HandleLayout.maximumSlots)
  guard inherited > 0 else {
    Issue.record("an unstated handle width inherited zero slots")
    return
  }
  #expect(
    JobLimits.handlesPerProcess(requested: inherited, ceiling: HandleLayout.maximumSlots)
      == inherited)
  #expect(
    JobLimits.handlesPerProcess(requested: 0, ceiling: inherited - 1) == inherited - 1)
}

@Test func channelMessageLimitsAreSpecExact() {
  #expect(channelMessageFits(65_536, 64))
  #expect(!channelMessageFits(65_537, 64))
  #expect(!channelMessageFits(65_536, 65))
}

private func channelQueueAdmits(storageCount: Int) -> Bool {
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: storageCount)
  lengths.initialize(repeating: ChannelSize())
  defer {
    lengths.deinitialize()
    lengths.deallocate()
  }
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 1, alignment: 1)
  defer { payload.deallocate() }
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: storageCount * 64)
  defer { grants.deallocate() }
  guard let queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants) else {
    return false
  }
  return queue.count == 0 && queue.writable
}

@Test func channelQueueDefaultAndOptionLimitsAreSpecExact() {
  // The fixed queue object is storage-agnostic: composition chooses the
  // 1,024-message default, while the option may allocate up to 65,536.
  // Therefore crossing the default is valid here and crossing the option is not.
  #expect(channelQueueAdmits(storageCount: 1))
  #expect(channelQueueAdmits(storageCount: 1_024))
  #expect(channelQueueAdmits(storageCount: 1_025))
  #expect(channelQueueAdmits(storageCount: 65_536))
  #expect(!channelQueueAdmits(storageCount: 65_537))
}

@Test func portPendingPacketLimitIsSpecExact() {
  var boundary = PortCredits(capacity: 65_536, pending: 0, available: 0)
  #expect(boundary.free() == 65_536)
  let reservedAtBoundary = boundary.reserve()
  #expect(reservedAtBoundary)
  #expect(boundary.free() == 65_535)

  var beyond = PortCredits(capacity: 65_537, pending: 0, available: 0)
  #expect(beyond.free() == 0)
  let reservedBeyond = beyond.reserve()
  let postedBeyond = beyond.postUser()
  #expect(!reservedBeyond)
  #expect(!postedBeyond)
}


// The guest evidence engine and the kernel mechanism must agree at the real
// §32 population, not only on a small synthetic model. Drive the actual port
// credit account with a deliberately narrow operation width: geometric growth
// cannot land on the boundary, so only the exact closing search can reach
// 65,536 and prove one beyond. Each amount is atomic at the mechanism
// boundary; release consumes pending completions through the same complete/
// dequeue accounting path a port uses.
@Test func exactLimitSearchAgreesWithPortCreditAccountingAtScale() {
  var credits = PortCredits(capacity: 65_536, pending: 0, available: 0)
  let measurement = measureSolitaryLimit(
    LimitShape(granule: 1, largestStep: 17), unboundedSteps: 1 << 20,
    admit: { amount in
      guard amount <= UInt64(credits.free()) else { return false }
      var remaining = amount
      while remaining > 0 {
        guard credits.reserve() else { return false }
        remaining &-= 1
      }
      return true
    },
    release: { amount in
      guard amount <= UInt64(credits.pending) else { return false }
      var remaining = amount
      while remaining > 0 {
        guard credits.complete(), credits.take() else { return false }
        remaining &-= 1
      }
      return true
    },
    population: { UInt64(credits.pending) + UInt64(credits.available) })
  #expect(measurement.bounded)
  #expect(measurement.accepted == 65_536)
  #expect(measurement.rejected == 65_537)
  #expect(measurement.refusalLeftStateUnchanged)
  #expect(measurement.released)
  #expect(measurement.emptyAfterRelease)
  #expect(credits.pending == 0)
  #expect(credits.available == 0)
}

@Test func ringEntryRangeAndPowerOfTwoRuleAreSpecExact() {
  for count: UInt32 in [64, 128, 4096, 65_536] {
    #expect(RingGeometry(count: count, stride: 64).valid())
    #expect(RingGeometry(count: count, stride: 128).valid())
  }
  for count: UInt32 in [0, 1, 63, 65, 96, 65_535, 65_537] {
    #expect(!RingGeometry(count: count, stride: 64).valid())
  }
  #expect(!RingGeometry(count: 64, stride: 32).valid())
  #expect(!RingGeometry(count: 64, stride: 256).valid())
}

@Test func completionPortCapacityLimitIsSpecExact() {
  let one = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
  defer { one.deallocate() }
  #expect(makesCompletionPort(one))

  let maximum = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 65_536)
  defer { maximum.deallocate() }
  #expect(makesCompletionPort(maximum))

  let beyond = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 65_537)
  defer { beyond.deallocate() }
  #expect(!makesCompletionPort(beyond))
}

@Test func perProcessTimerCapacityLimitIsSpecExact() {
  let maximum = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: 65_536)
  defer { maximum.deallocate() }
  #expect(makesTimerQueue(maximum))

  let beyond = UnsafeMutableBufferPointer<TimerSlot>.allocate(capacity: 65_537)
  defer { beyond.deallocate() }
  #expect(!makesTimerQueue(beyond))
}

@Test func virtualMachineAndVirtualCpuLimitsAreSpecExact() {
  let host = GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: false, confidential: false, attestation: false, nestedConfidential: false,
    addressBits: 48, cpuFeatures: 0)
  #expect(admitGuest(host, 48, 0, false, false, true, false, 63) == .ok)
  #expect(admitGuest(host, 48, 0, false, false, true, false, 64) == .limit)

  #expect(admitVcpu(511, false, 511) == .ok)
  #expect(admitVcpu(511, false, 512) == .limit)
  #expect(admitVcpu(512, false, 511) == .limit)
}

@Test func probeInstructionAndMapCapacityLimitsAreSpecExact() {
  #expect(sequentialCost(500_000, 500_000) == 1_000_000)
  #expect(sequentialCost(500_000, 500_001) == ProbeLimit.invalid)

  let atBoundary = ProbeMapShape(kind: .arrayMap, capacity: 16_777_216, elementSize: 1)
  #expect(validMap(atBoundary, 1, 16_777_216))
  let beyond = ProbeMapShape(kind: .arrayMap, capacity: 16_777_217, elementSize: 1)
  #expect(!validMap(beyond, 1, .max))
}

@Test func memoryObjectByteLimitIsSpecExactAcrossSupportedPageSizes() {
  let byteLimit: UInt64 = 1 << 46
  for pageSize in [4_096, 16_384] {
    let pages = memoryObjectPageLimit(pageSize: pageSize)
    #expect(pages != nil)
    if let pages {
      #expect(UInt64(pages) * UInt64(pageSize) == byteLimit)
      #expect(UInt64(pages + 1) * UInt64(pageSize) > byteLimit)
    }
  }
  for unsupported in [0, 1, 2_048, 8_192, 65_536] {
    #expect(memoryObjectPageLimit(pageSize: unsupported) == nil)
  }
}

// The NUMA boundary is behavioral machine-description input: a complete
// 64-node topology is a machine, while the same topology with one more node
// is refused rather than truncated or partially installed.
@Test func numaNodeLimitIsEnforcedAsMachineInput() {
  func topology(nodes count: Int) -> HostedMemoryNodeTopology? {
    HostedMemoryNodeTopology(
      nodes: (0..<count).map { HostedMemoryNode(cpus: [$0], memory: []) }, remote: 20)
  }
  #expect(topology(nodes: 64) != nil)
  #expect(topology(nodes: 65) == nil)
}

@Test func cpuAndPhysicalMemoryLimitsAreSpecExact() {
  let exactEnd = [
    PhysicalMemoryMapEntry(
      base: physicalMemoryAddressLimit - 4096, length: 4096, kind: .usable)
  ]
  exactEnd.withUnsafeBufferPointer { entries in
    #expect(validPhysicalMemoryMap(entries))
  }
  let pastEnd = [
    PhysicalMemoryMapEntry(
      base: physicalMemoryAddressLimit - 4096, length: 8192, kind: .usable)
  ]
  pastEnd.withUnsafeBufferPointer { entries in
    #expect(!validPhysicalMemoryMap(entries))
  }
  let startingPastLimit = [
    PhysicalMemoryMapEntry(base: physicalMemoryAddressLimit, length: 4096, kind: .usable)
  ]
  startingPastLimit.withUnsafeBufferPointer { entries in
    #expect(!validPhysicalMemoryMap(entries))
  }

  func kernelStackTableAdmits(
    _ cpuCount: Int, slots: UnsafeMutableBufferPointer<KernelStackSlot>
  ) -> Bool {
    guard let table = KernelStackTable(slots: slots, architecture: .x64, cpuCount: cpuCount)
    else { return false }
    return table.cpuCount == cpuCount
  }
  var stackSlots = [KernelStackSlot](repeating: KernelStackSlot(), count: 1)
  stackSlots.withUnsafeMutableBufferPointer { slots in
    #expect(kernelStackTableAdmits(4096, slots: slots))
    #expect(!kernelStackTableAdmits(4097, slots: slots))
  }
}

// §32's per-process mapping ceiling has two observable sides: storage wider
// than the ceiling is invalid input, and a provisioned address space that is
// full refuses another mapping without losing the mappings it already holds.
@Test func mappingLimitRejectsOversizedStorageAndFullSpacesRefuseCleanly() {
  var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 4)
  reservationSlots.withUnsafeMutableBufferPointer { reservations in
    let oversized = UnsafeMutableBufferPointer<MappingRecord>.allocate(
      capacity: maximumMappingsPerProcess + 1)
    defer { oversized.deallocate() }
    var oversizedIndex = UserAddressSpaceIndex()
    let oversizedAdmitted =
      UserAddressSpace(
        mappings: oversized, reservations: reservations, index: &oversizedIndex,
        architecture: .x64, userBits: 47) != nil
    #expect(!oversizedAdmitted)
  }

  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
        guard
          let memory = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096),
          let object = memory.create(kind: .anonymous, pages: 1)
        else {
          Issue.record("memory object")
          return
        }
        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 2)
        mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard
              let space = UserAddressSpace(
                mappings: mappings, reservations: reservations, index: &addressIndex,
                architecture: .x64, userBits: 47)
            else {
              Issue.record("address space")
              return
            }
            let dynamicBase = UInt64(1) << 42
            func mapOne(at base: UInt64) -> UInt64? {
              space.map(
                space: memory, object: object, objectOffset: 0, size: 4096,
                fixedBase: nil, dynamicBase: base, protection: .readWrite,
                writeRight: true, executeRight: false)
            }
            guard let first = mapOne(at: dynamicBase),
              let second = mapOne(at: dynamicBase + 4096)
            else {
              Issue.record("provisioned mappings")
              return
            }
            #expect(first != second)
            #expect(space.lookup(first, write: true, execute: false) != nil)
            #expect(space.lookup(second, write: true, execute: false) != nil)
            #expect(mapOne(at: dynamicBase + 8192) == nil)
            #expect(space.lookup(first, write: true, execute: false) != nil)
            #expect(space.lookup(second, write: true, execute: false) != nil)
            let unmapped = space.unmap(base: first)
            #expect(unmapped)
            #expect(mapOne(at: dynamicBase + 8192) != nil)
          }
        }
      }
    }
  }
}

private func limitJobPolicy(
  processes: UInt32, threads: UInt32, handles: UInt32
) -> JobPolicy {
  JobPolicy(
    memoryLimit: .max, jetsamBand: 0, qosCeiling: .max, cpuLimitPpb: 1_000_000_000,
    cpuWindowNS: 1, ioCeiling: .max, maximumProcesses: processes,
    maximumThreadsPerProcess: threads, maximumHandlesPerProcess: handles,
    entitlementCeiling: .max, killOnClose: false)!
}

@Test func systemProcessLimitIsExactAndCleansUpWithoutPartialAdmission() {
  var storage = [JobSlot](repeating: JobSlot(), count: 1)
  storage.withUnsafeMutableBufferPointer { buffer in
    var table = JobTable(storage: buffer)
    let policy = limitJobPolicy(processes: 1_048_576, threads: 65_536, handles: 1_048_576)
    let rootCreated = table.createRoot(id: 1, policy: policy)
    #expect(rootCreated)

    var admitted = 0
    while admitted < 1_048_576 {
      guard table.addProcess(to: 1, initialFootprint: 0) else { break }
      admitted += 1
    }
    #expect(admitted == 1_048_576)
    let beyondAdmission = table.addProcess(to: 1, initialFootprint: 0)
    #expect(!beyondAdmission)

    var removed = 0
    while removed < 1_048_576 {
      guard table.removeProcess(from: 1, finalFootprint: 0) else { break }
      removed += 1
    }
    #expect(removed == 1_048_576)
    let beyondRemoval = table.removeProcess(from: 1, finalFootprint: 0)
    #expect(!beyondRemoval)
  }
}

@Test func threadAndHandleJobPolicyLimitsAreSpecExact() {
  func admissionIsExact(threads: UInt32, handles: UInt32) -> Bool {
    var storage = [JobSlot](repeating: JobSlot(), count: 1)
    return storage.withUnsafeMutableBufferPointer { buffer in
      var table = JobTable(storage: buffer)
      let policy = limitJobPolicy(processes: 1_048_576, threads: threads, handles: handles)
      guard table.createRoot(id: 1, policy: policy) else { return false }
      return table.canCreateThread(in: 1, existingThreadsInProcess: threads - 1)
        && !table.canCreateThread(in: 1, existingThreadsInProcess: threads)
        && table.canInstallHandle(in: 1, existingHandlesInProcess: handles - 1)
        && !table.canInstallHandle(in: 1, existingHandlesInProcess: handles)
    }
  }

  #expect(admissionIsExact(threads: 8_192, handles: 65_536))
  #expect(admissionIsExact(threads: 65_536, handles: 1_048_576))
}
