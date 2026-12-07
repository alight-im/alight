@testable import TarwinMM
import Testing

private func withScaledAllocator(
  slabCount: Int,
  objectCount: Int,
  _ body: (inout HeapArena, inout PerCPUCaches, borrowing AllocatorObjectTable) -> Void
) {
  let byteCount = slabCount * 64 * 32 + 4096
  let memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: byteCount)
  var slabStorage = [HeapSlab](repeating: HeapSlab(), count: slabCount)
  var objectStorage = [AllocatorObject](repeating: AllocatorObject(), count: objectCount)
  var chargeStorage = [JobChargeSlot](repeating: JobChargeSlot(), count: 2)
  var lineStorage = [CacheLine](repeating: CacheLine(), count: 1)
  var cacheObjectStorage = [UInt](repeating: 0, count: 64)
  slabStorage.withUnsafeMutableBufferPointer { slabs in
    objectStorage.withUnsafeMutableBufferPointer { objects in
      chargeStorage.withUnsafeMutableBufferPointer { charges in
        lineStorage.withUnsafeMutableBufferPointer { lines in
          cacheObjectStorage.withUnsafeMutableBufferPointer { cacheObjects in
            guard var heap = HeapArena(storage: raw, metadata: slabs, policy: .noHardwareTags),
              var cache = PerCPUCaches(
                lines: lines, objects: cacheObjects, cpuCount: 1, linesPerCPU: 1,
                capacityPerLine: 64)
            else {
              Issue.record("scaled allocator setup")
              return
            }
            for _ in 0..<slabCount {
              guard heap.provision(typeID: 77, sizeClass: 32, slots: 64) else {
                Issue.record("scaled slab provision")
                return
              }
            }
            let table = AllocatorObjectTable(objects: objects, chargeSlots: charges)
            body(&heap, &cache, table)
          }
        }
      }
    }
  }
}

@Test func allocatorObjectIndexStaysProbeBoundedAtScale() {
  withScaledAllocator(slabCount: 16, objectCount: 2048) { heap, cache, table in
    var pointers: [UnsafeMutableRawPointer] = []
    pointers.reserveCapacity(1024)
    for _ in 0..<1024 {
      guard let pointer = table.allocateRaw(
        size: 24, alignment: 8, typeID: 77, job: 12,
        heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
      else {
        Issue.record("scaled allocation")
        return
      }
      pointers.append(pointer)
    }
    #expect(pointers.count == 1024)

    var probeTotal = 0
    var probeMaximum = 0
    for pointer in pointers {
      guard table.objectInfo(pointer) != nil else {
        Issue.record("indexed object missing")
        return
      }
      let probes = table.lookupProbeCount(pointer)
      probeTotal += probes
      probeMaximum = max(probeMaximum, probes)
    }
    // A half-full chained index has a small constant expected successful-lookup
    // length. These bounds are conformance evidence against the former scan of
    // every unrelated metadata slot, while leaving ample room for address-space
    // layout variation across host systems.
    #expect(probeTotal < pointers.count * 4)
    #expect(probeMaximum < 64)

    for pointer in pointers {
      let freed = table.free(pointer, heap: &heap)
      #expect(freed)
    }
  }
}

@Test func allocatorObjectIndexSkipsDeadWeakMetadataWithoutLosingLiveObjects() {
  withScaledAllocator(slabCount: 8, objectCount: 512) { heap, cache, table in
    var counted: [UnsafeMutableRawPointer] = []
    var weaks: [AllocatorWeakReference] = []
    for _ in 0..<128 {
      guard let pointer = table.allocateCounted(
        size: 24, alignment: 8, descriptor: 0, typeID: 77, job: 12,
        heap: &heap, cpu: 0, cache: &cache, context: .anyContext),
        let weak = table.weakNew(pointer)
      else {
        Issue.record("counted scale allocation")
        return
      }
      counted.append(pointer)
      weaks.append(weak)
    }
    for pointer in counted {
      let result = table.release(pointer, heap: &heap)
      #expect(result == .destroyed)
    }
    for (index, weak) in weaks.enumerated() {
      let loaded = table.weakLoad(weak)
      #expect(loaded == nil)
      let released = table.weakRelease(weak)
      #expect(released)
      if index % 17 == 0 {
        let secondRelease = table.weakRelease(weak)
        #expect(!secondRelease)
      }
    }

    var live: [UnsafeMutableRawPointer] = []
    for _ in 0..<128 {
      guard let pointer = table.allocateRaw(
        size: 24, alignment: 8, typeID: 77, job: 12,
        heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
      else {
        Issue.record("replacement allocation")
        return
      }
      live.append(pointer)
    }
    for pointer in live {
      let info = table.objectInfo(pointer)
      #expect(info?.kind == .raw)
      let freed = table.free(pointer, heap: &heap)
      #expect(freed)
    }
  }
}

/// Lookup cost must not grow with how many objects have ever been freed.
/// Sixteen times the table's capacity passes through it with a handful live
/// at any moment; afterwards a pointer the table never held is refused, and
/// the live ones are found, within a few chain links.
@Test func allocatorObjectIndexCostIgnoresFreedHistory() {
  withScaledAllocator(slabCount: 260, objectCount: 1024) { heap, cache, table in
    var live: [UnsafeMutableRawPointer] = []
    var absent: [UnsafeMutableRawPointer] = []
    for round in 0..<16_384 {
      guard let pointer = table.allocateRaw(
        size: 24, alignment: 8, typeID: 77, job: 12,
        heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
      else {
        Issue.record("churn allocation \(round)")
        return
      }
      live.append(pointer)
      if live.count > 16 {
        let oldest = live.removeFirst()
        let freed = table.free(oldest, heap: &heap)
        #expect(freed)
        if absent.count < 64 { absent.append(oldest) }
      }
    }
    var worst = 0
    for pointer in absent {
      #expect(table.objectInfo(pointer) == nil)
      worst = max(worst, table.lookupProbeCount(pointer))
    }
    for pointer in live {
      #expect(table.objectInfo(pointer)?.kind == .raw)
      worst = max(worst, table.lookupProbeCount(pointer))
    }
    // Seventeen live objects in 1,024 buckets: a chain longer than all of
    // them together is impossible, and a walk of freed slots would be 1,024.
    #expect(worst <= 17)
    for pointer in live {
      let freed = table.free(pointer, heap: &heap)
      #expect(freed)
    }
  }
}

/// A destroyed counted object that weak references still hold keeps its slot
/// but not its address: the address can be allocated again and resolves to
/// the new object, and the old weak references still refuse to load.
@Test func allocatorObjectIndexSeparatesDeadWeakSlotsFromTheirAddress() {
  withScaledAllocator(slabCount: 1, objectCount: 8) { heap, cache, table in
    guard let first = table.allocateCounted(
      size: 24, alignment: 8, descriptor: 0, typeID: 77, job: 12,
      heap: &heap, cpu: 0, cache: &cache, context: .anyContext),
      let weak = table.weakNew(first)
    else {
      Issue.record("counted allocation")
      return
    }
    #expect(table.release(first, heap: &heap) == .destroyed)
    #expect(table.objectInfo(first) == nil)
    #expect(table.weakLoad(weak) == nil)
    // Seven further slots are free; the dead one is not among them.
    var others: [UnsafeMutableRawPointer] = []
    for _ in 0..<7 {
      guard let pointer = table.allocateRaw(
        size: 24, alignment: 8, typeID: 77, job: 12,
        heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
      else {
        Issue.record("allocation beside a dead weak slot")
        return
      }
      others.append(pointer)
    }
    let overCapacity = table.allocateRaw(
      size: 24, alignment: 8, typeID: 77, job: 12,
      heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
    #expect(overCapacity == nil)
    for pointer in others { #expect(table.objectInfo(pointer)?.kind == .raw) }
    #expect(table.weakLoad(weak) == nil)
    // The last weak release returns the slot; a stale second release fails.
    let released = table.weakRelease(weak)
    #expect(released)
    let releasedTwice = table.weakRelease(weak)
    #expect(!releasedTwice)
    let reused = table.allocateRaw(
      size: 24, alignment: 8, typeID: 77, job: 12,
      heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
    #expect(reused != nil)
    #expect(table.weakLoad(weak) == nil)
  }
}

/// Jobs come and go for the life of the system. After a hundred thousand of
/// them have passed through a 64-slot ledger, a job that holds no charge is
/// still answered in a few probes and every live charge is exact.
@Test func jobChargeLedgerCostIgnoresDepartedJobs() {
  var storage = [JobChargeSlot](repeating: JobChargeSlot(), count: 64)
  storage.withUnsafeMutableBufferPointer { slots in
    let ledger = JobMemoryLedger(slots: slots)
    let window: UInt64 = 8
    for job in UInt64(1)...UInt64(100_000) {
      let charged = ledger.charge(job: job, bytes: job)
      #expect(charged)
      if job > window {
        let uncharged = ledger.uncharge(job: job - window, bytes: job - window)
        #expect(uncharged)
      }
    }
    var worst = 0
    for job in UInt64(1)...UInt64(100_000) - window where job % 997 == 0 {
      #expect(ledger.charged(job: job) == 0)
      worst = max(worst, ledger.lookupProbeCount(job: job))
    }
    for job in (UInt64(100_000) - window + 1)...UInt64(100_000) {
      #expect(ledger.charged(job: job) == job)
      worst = max(worst, ledger.lookupProbeCount(job: job))
    }
    // Eight live jobs: no probe run can be longer than all of them plus the
    // empty slot that ends it. A table of tombstones would cost 64.
    #expect(worst <= 9)
  }
}

/// Removal closes the gap it leaves without losing any job whose probe run
/// crossed it. A small, crowded table makes runs wrap and overlap; every
/// step is checked against a plain dictionary.
@Test func jobChargeLedgerRemovalKeepsEveryOtherJobReachable() {
  var storage = [JobChargeSlot](repeating: JobChargeSlot(), count: 11)
  storage.withUnsafeMutableBufferPointer { slots in
    let ledger = JobMemoryLedger(slots: slots)
    var model: [UInt64: UInt64] = [:]
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
    for _ in 0..<20_000 {
      let job = next() % 24 + 1
      let bytes = next() % 5 + 1
      if next() % 2 == 0 {
        let charged = ledger.charge(job: job, bytes: bytes)
        // A charge fails only when the job is new and the table is full.
        #expect(charged == (model[job] != nil || model.count < 11))
        if charged { model[job, default: 0] += bytes }
      } else {
        let held = model[job] ?? 0
        let uncharged = ledger.uncharge(job: job, bytes: bytes)
        #expect(uncharged == (held >= bytes))
        if uncharged { model[job] = held == bytes ? nil : held - bytes }
      }
      for other in UInt64(1)...UInt64(24) {
        #expect(ledger.charged(job: other) == (model[other] ?? 0))
      }
    }
  }
}

@Test func jobChargeLedgerIndexStaysProbeBoundedAtScale() {
  var storage = [JobChargeSlot](repeating: JobChargeSlot(), count: 1024)
  storage.withUnsafeMutableBufferPointer { slots in
    let ledger = JobMemoryLedger(slots: slots)
    for job in UInt64(1)...UInt64(512) {
      let charged = ledger.charge(job: job, bytes: 128)
      #expect(charged)
    }

    var probeTotal = 0
    var probeMaximum = 0
    for job in UInt64(1)...UInt64(512) {
      let probes = ledger.lookupProbeCount(job: job)
      probeTotal += probes
      probeMaximum = max(probeMaximum, probes)
      #expect(ledger.charged(job: job) == 128)
    }
    #expect(probeTotal < 512 * 4)
    #expect(probeMaximum < 64)

    for job in stride(from: UInt64(2), through: UInt64(512), by: 2) {
      let uncharged = ledger.uncharge(job: job, bytes: 128)
      #expect(uncharged)
      #expect(ledger.charged(job: job) == 0)
    }
    for job in UInt64(1_000)..<UInt64(1_256) {
      let charged = ledger.charge(job: job, bytes: 64)
      #expect(charged)
    }
    for job in stride(from: UInt64(1), through: UInt64(511), by: 2) {
      #expect(ledger.charged(job: job) == 128)
    }
    for job in UInt64(1_000)..<UInt64(1_256) {
      #expect(ledger.charged(job: job) == 64)
    }
  }
}

@Test func heapZoneAndAddressIndexesStayProbeBoundedAtScale() {
  let slabCount = 512
  let byteCount = slabCount * 96 + 4096
  let memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: byteCount)
  var slabStorage = [HeapSlab](repeating: HeapSlab(), count: slabCount)
  slabStorage.withUnsafeMutableBufferPointer { slabs in
    guard var heap = HeapArena(storage: raw, metadata: slabs, policy: .noHardwareTags)
    else {
      Issue.record("heap index setup")
      return
    }
    for type in UInt64(1)...UInt64(slabCount) {
      let provisioned = heap.provision(typeID: type, sizeClass: 32, slots: 1)
      #expect(provisioned)
    }

    var zoneProbeTotal = 0
    var zoneProbeMaximum = 0
    for type in UInt64(1)...UInt64(slabCount) {
      let probes = heap.zoneLookupProbeCount(typeID: type, sizeClass: 32)
      zoneProbeTotal += probes
      zoneProbeMaximum = max(zoneProbeMaximum, probes)
    }
    // The exact-key AVL is height-balanced: 512 keys need no more than a
    // small constant number of comparisons. These bounds reject the former
    // scan over every provisioned zone without depending on insertion order.
    #expect(zoneProbeTotal < slabCount * 12)
    #expect(zoneProbeMaximum <= 16)

    var pointers: [UnsafeMutableRawPointer] = []
    pointers.reserveCapacity(slabCount)
    for type in UInt64(1)...UInt64(slabCount) {
      guard let pointer = heap.allocate(size: 24, alignment: 8, typeID: type) else {
        Issue.record("indexed zone allocation")
        return
      }
      pointers.append(pointer)
    }
    #expect(pointers.count == slabCount)

    var addressProbeMaximum = 0
    for pointer in pointers {
      let owned = heap.canFree(pointer)
      #expect(owned)
      addressProbeMaximum = max(addressProbeMaximum, heap.addressLookupProbeCount(pointer))
    }
    // The provisioned table is address ordered, so ownership validation is a
    // binary search: 512 slabs need at most nine comparisons.
    #expect(addressProbeMaximum <= 10)

    for pointer in pointers {
      let freed = heap.free(pointer)
      #expect(freed)
    }
    guard let batch = heap.beginQuarantine() else {
      Issue.record("scaled quarantine batch")
      return
    }
    #expect(heap.lastQuarantineBeginVisits == slabCount)
    let completed = heap.completeQuarantine(batch)
    #expect(completed)
    #expect(heap.lastQuarantineCompleteVisits == slabCount)

    // Once the whole-table batch is complete, a one-slab batch visits only
    // that slab. Unrelated provisioned zones are not part of the walk.
    guard let one = heap.allocate(size: 24, alignment: 8, typeID: 1) else {
      Issue.record("post-quarantine allocation")
      return
    }
    let oneFreed = heap.free(one)
    #expect(oneFreed)
    guard let smallBatch = heap.beginQuarantine() else {
      Issue.record("small quarantine batch")
      return
    }
    #expect(heap.lastQuarantineBeginVisits == 1)
    let smallCompleted = heap.completeQuarantine(smallBatch)
    #expect(smallCompleted)
    #expect(heap.lastQuarantineCompleteVisits == 1)
  }
}

@Test func heapReadyChainSkipsFullZoneHistory() {
  let slabCount = 256
  let byteCount = slabCount * 32 + 4096
  let memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: byteCount)
  var slabStorage = [HeapSlab](repeating: HeapSlab(), count: slabCount)
  slabStorage.withUnsafeMutableBufferPointer { slabs in
    guard var heap = HeapArena(storage: raw, metadata: slabs, policy: .noHardwareTags)
    else {
      Issue.record("ready-chain heap setup")
      return
    }
    for _ in 0..<slabCount {
      let provisioned = heap.provision(typeID: 7, sizeClass: 32, slots: 1)
      #expect(provisioned)
    }

    var pointers: [UnsafeMutableRawPointer] = []
    pointers.reserveCapacity(slabCount)
    for _ in 0..<slabCount {
      guard let pointer = heap.allocate(size: 24, alignment: 8, typeID: 7) else {
        Issue.record("ready-chain allocation")
        return
      }
      // Every full slab leaves the availability chain when its final slot is
      // consumed. The next allocation must not scan the zone's full history.
      #expect(heap.lastReadyChainProbes == 1)
      pointers.append(pointer)
    }
    #expect(pointers.count == slabCount)

    let recycledAddress = UInt(bitPattern: pointers[17])
    let freed = heap.free(pointers[17])
    #expect(freed)
    guard let batch = heap.beginQuarantine() else {
      Issue.record("ready-chain quarantine")
      return
    }
    let completed = heap.completeQuarantine(batch)
    #expect(completed)
    guard let recycled = heap.allocate(size: 24, alignment: 8, typeID: 7) else {
      Issue.record("ready-chain recycled allocation")
      return
    }
    #expect(heap.lastReadyChainProbes == 1)
    #expect(UInt(bitPattern: recycled) == recycledAddress)
  }
}

@Test func perCPUBuddyIndexesStayProbeBoundedAtScale() {
  let arenaCount = 1024
  let cpuCount = 8
  var arenaStorage = [PageArena](repeating: PageArena(
    base: 0, pageSize: 4096, usable: 0, occupied: 0, starts: 0, ends: 0), count: arenaCount)
  for i in 0..<arenaCount {
    arenaStorage[i] = makeArena(0x100000 + UInt64(i) * 0x40000, pageSize: 4096, usable: .max)
  }
  var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: arenaCount)
  var headStorage = [Int](repeating: -1, count: cpuCount * 14)
  arenaStorage.withUnsafeMutableBufferPointer { arenas in
    assignmentStorage.withUnsafeMutableBufferPointer { assignments in
      headStorage.withUnsafeMutableBufferPointer { listHeads in
        guard var buddy = PerCPUBuddySet(
          arenas: arenas, assignments: assignments, listHeads: listHeads,
          cpuAvailability: buddyAvailability(cpuCount), cpuCount: cpuCount)
        else {
          Issue.record("scaled buddy setup")
          return
        }
        for i in 0..<arenaCount {
          let assigned = buddy.assign(i, cpu: i % cpuCount, use: .ordinary)
          #expect(assigned)
        }

        var addresses: [UInt64] = []
        addresses.reserveCapacity(256)
        for _ in 0..<256 {
          let allocation = buddy.allocate(cpu: 0, order: 0)
          #expect(allocation.ok)
          // The per-order head names a leaf that can satisfy the allocation;
          // allocation never scans unrelated leaves.
          #expect(buddy.lastAllocationArenaProbes == 1)
          addresses.append(allocation.address)
        }

        var probeTotal = 0
        var probeMaximum = 0
        for address in addresses {
          let freed = buddy.free(address: address, order: 0)
          #expect(freed)
          probeTotal += buddy.lastFreeLookupProbes
          probeMaximum = max(probeMaximum, buddy.lastFreeLookupProbes)
        }
        // Exact-address lookup follows one avalanche-mixed fixed hash chain.
        // These bounds reject the former scan over every leaf while allowing
        // ordinary statistical collisions at the fixed table's mean load.
        #expect(probeTotal < addresses.count * 4)
        #expect(probeMaximum < 64)

        let wholeLeaf = buddy.allocate(cpu: 0, order: 6)
        #expect(wholeLeaf.ok)
        #expect(buddy.lastAllocationArenaProbes == 1)
        let wholeLeafFreed = buddy.free(address: wholeLeaf.address, order: 6)
        #expect(wholeLeafFreed)
      }
    }
  }
}

/// Zeroed CPU-availability storage sized for a buddy set of `cpuCount` CPUs.
/// The set keeps the buffer for its lifetime; tests let it live to exit.
func buddyAvailability(_ cpuCount: Int) -> UnsafeMutableBufferPointer<UInt64> {
  let count = PerCPUBuddySet.availabilityWordCount(cpuCount: cpuCount) ?? 0
  let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
  storage.initialize(repeating: 0)
  return storage
}

/// §32: 4,096 CPUs. A CPU with no free page finds the one remote CPU that
/// has some through the availability index, wherever that CPU sits, without
/// visiting the thousands of empty CPUs between them.
@Test func perCPUBuddyRemoteFallbackIsIndexedAtTheCPULimit() {
  let cpuCount = 4096
  let donors = [0, 63, 64, 2047, 4095]
  var arenaStorage = [PageArena]()
  for i in donors.indices {
    arenaStorage.append(makeArena(0x100000 + UInt64(i) * 0x40000, pageSize: 4096, usable: .max))
  }
  var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: donors.count)
  var headStorage = [Int](repeating: -1, count: cpuCount * 14)
  arenaStorage.withUnsafeMutableBufferPointer { arenas in
    assignmentStorage.withUnsafeMutableBufferPointer { assignments in
      headStorage.withUnsafeMutableBufferPointer { listHeads in
        guard var buddy = PerCPUBuddySet(
          arenas: arenas, assignments: assignments, listHeads: listHeads,
          cpuAvailability: buddyAvailability(cpuCount), cpuCount: cpuCount)
        else {
          Issue.record("4,096-CPU buddy setup")
          return
        }
        for (arena, cpu) in donors.enumerated() {
          let assigned = buddy.assign(arena, cpu: cpu, use: .ordinary)
          #expect(assigned)
        }
        func leafBase(_ donor: Int) -> UInt64 { 0x100000 + UInt64(donor) * 0x40000 }

        // Each requester takes a whole leaf, so every donor is used once and
        // the next request must find a different CPU. Fallback goes to the
        // next CPU after the requester, cyclically.
        let requests: [(cpu: Int, donor: Int)] = [
          (1, 1),  // later bit of the requester's own word: CPU 63
          (65, 3),  // a later word: CPU 2047
          (3000, 4),  // a later word: CPU 4095
          (4094, 0),  // wraps to the first word: CPU 0
          (100, 2),  // only an earlier bit of the requester's own word is left: CPU 64
        ]
        var taken: [UInt64] = []
        for request in requests {
          let allocation = buddy.allocate(cpu: request.cpu, order: 6)
          #expect(allocation.ok)
          #expect(allocation.address == leafBase(request.donor))
          // The requester's own empty list, then exactly the donor's.
          #expect(buddy.lastAllocationCPUProbes == 2)
          #expect(buddy.lastAllocationArenaProbes == 1)
          taken.append(allocation.address)
        }
        // Nothing left anywhere: refusal consults only the requester.
        let exhausted = buddy.allocate(cpu: 2048, order: 0)
        #expect(!exhausted.ok)
        #expect(buddy.lastAllocationCPUProbes == 1)
        // The contiguous reserve is a separate class and was never assigned.
        let reserve = buddy.allocateContiguous(cpu: 0, order: 0)
        #expect(!reserve.ok)

        // A freed leaf is findable again from any CPU, at every order.
        let freed = buddy.free(address: taken[1], order: 6)
        #expect(freed)
        let small = buddy.allocate(cpu: 7, order: 0)
        #expect(small.ok)
        #expect(small.address == leafBase(3))
        #expect(buddy.lastAllocationCPUProbes == 2)
        // The leaf no longer holds a whole run, and no other CPU does.
        let whole = buddy.allocate(cpu: 7, order: 6)
        #expect(!whole.ok)
        #expect(buddy.lastAllocationCPUProbes == 1)
        let half = buddy.allocate(cpu: 4000, order: 5)
        #expect(half.ok)
        #expect(buddy.lastAllocationCPUProbes == 2)
      }
    }
  }
}

/// The per-CPU cache fronts take the §32 CPU count: the last CPU's lines are
/// its own, and an object cached there is not visible from another CPU.
@Test func perCPUCachesCoverTheCPULimit() {
  let cpuCount = 4096
  var lineStorage = [CacheLine](repeating: CacheLine(), count: cpuCount * 2)
  var objectStorage = [UInt](repeating: 0, count: cpuCount * 2 * 2)
  lineStorage.withUnsafeMutableBufferPointer { lines in
    objectStorage.withUnsafeMutableBufferPointer { objects in
      guard let cache = PerCPUCaches(
        lines: lines, objects: objects, cpuCount: cpuCount, linesPerCPU: 2, capacityPerLine: 2)
      else {
        Issue.record("4,096-CPU cache setup")
        return
      }
      let pushed = cache.push(cpu: 4095, typeID: 9, sizeClass: 32, pointer: 0x1000)
      #expect(pushed)
      #expect(cache.pop(cpu: 0, typeID: 9, sizeClass: 32) == nil)
      #expect(cache.pop(cpu: 4094, typeID: 9, sizeClass: 32) == nil)
      #expect(cache.pop(cpu: 4095, typeID: 9, sizeClass: 32) == 0x1000)
      #expect(cache.pop(cpu: 4095, typeID: 9, sizeClass: 32) == nil)
      let outside = cache.push(cpu: 4096, typeID: 9, sizeClass: 32, pointer: 0x2000)
      #expect(!outside)
    }
  }
  var oneLine = [CacheLine](repeating: CacheLine(), count: 4097)
  var oneObject = [UInt](repeating: 0, count: 4097)
  oneLine.withUnsafeMutableBufferPointer { lines in
    oneObject.withUnsafeMutableBufferPointer { objects in
      var refused = false
      if PerCPUCaches(
        lines: lines, objects: objects, cpuCount: 4097, linesPerCPU: 1, capacityPerLine: 1) == nil
      {
        refused = true
      }
      #expect(refused)
    }
  }
}

@Test func perCPUBuddySixteenKiBInteriorLookupToleratesReplicaCollisions() {
  var arenaStorage = [makeArena(0x200000, pageSize: 16384, usable: .max)]
  var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: 1)
  var headStorage = [Int](repeating: -1, count: 14)
  arenaStorage.withUnsafeMutableBufferPointer { arenas in
    assignmentStorage.withUnsafeMutableBufferPointer { assignments in
      headStorage.withUnsafeMutableBufferPointer { listHeads in
        guard var buddy = PerCPUBuddySet(
          arenas: arenas, assignments: assignments, listHeads: listHeads,
          cpuAvailability: buddyAvailability(1), cpuCount: 1)
        else {
          Issue.record("16 KiB buddy setup")
          return
        }
        let assigned = buddy.assign(0, cpu: 0, use: .ordinary)
        #expect(assigned)
        let first = buddy.allocate(cpu: 0, order: 0)
        let second = buddy.allocate(cpu: 0, order: 0)
        #expect(first.ok && second.ok)
        #expect(first.address == 0x200000)
        #expect(second.address == 0x204000)
        // With one bucket every 256 KiB replica of the 1 MiB leaf collides.
        // The interior page still resolves through its encoded replica chain.
        let secondFreed = buddy.free(address: second.address, order: 0)
        #expect(secondFreed)
        #expect(buddy.lastFreeLookupProbes < 8)
        let firstFreed = buddy.free(address: first.address, order: 0)
        #expect(firstFreed)
      }
    }
  }
}

@Test func heapZoneDuplicateChainUsesEverySlabOfExactTypeAndSize() {
  let byteCount = 2 * 64 + 4096
  let memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: byteCount)
  var slabStorage = [HeapSlab](repeating: HeapSlab(), count: 2)
  slabStorage.withUnsafeMutableBufferPointer { slabs in
    guard var heap = HeapArena(storage: raw, metadata: slabs, policy: .noHardwareTags)
    else {
      Issue.record("duplicate zone setup")
      return
    }
    let firstProvisioned = heap.provision(typeID: 77, sizeClass: 32, slots: 1)
    let secondProvisioned = heap.provision(typeID: 77, sizeClass: 32, slots: 1)
    #expect(firstProvisioned)
    #expect(secondProvisioned)
    guard let first = heap.allocate(size: 24, alignment: 8, typeID: 77),
      let second = heap.allocate(size: 24, alignment: 8, typeID: 77)
    else {
      Issue.record("duplicate zone allocation")
      return
    }
    #expect(first != second)
    let exhausted = heap.allocate(size: 24, alignment: 8, typeID: 77) == nil
    #expect(exhausted)
  }
}

@Test func largeObjectIndexesStayProbeBoundedAtScale() {
  let slotCount = 96
  let byteCount = slotCount * 77824 + 4096
  let memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: byteCount)
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: slotCount)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    guard var large = LargeObjectAllocator(memory: raw, slots: slots, pageSize: 4096)
    else {
      Issue.record("large index setup")
      return
    }

    var pointers: [UnsafeMutableRawPointer] = []
    pointers.reserveCapacity(slotCount)
    for _ in 0..<slotCount {
      guard let pointer = large.allocate(size: 65537, alignment: 4096, typeID: 77) else {
        Issue.record("large scale allocation")
        return
      }
      pointers.append(pointer)
    }
    #expect(pointers.count == slotCount)

    var probeTotal = 0
    var probeMaximum = 0
    for pointer in pointers {
      let owned = large.canFree(pointer)
      #expect(owned)
      let probes = large.addressLookupProbeCount(pointer)
      probeTotal += probes
      probeMaximum = max(probeMaximum, probes)
    }
    // Active ownership uses one exact-match fixed hash chain rather than a
    // scan of every large slot. The fixed table's mean load is one; these
    // bounds leave room for ordinary statistical collisions.
    #expect(probeTotal < slotCount * 4)
    #expect(probeMaximum < 32)

    for pointer in pointers {
      let freed = large.free(pointer)
      #expect(freed)
    }
    guard let batch = large.beginQuarantine() else {
      Issue.record("large scale quarantine")
      return
    }
    let completed = large.completeQuarantine(batch)
    #expect(completed)

    for _ in 0..<(slotCount / 2) {
      guard large.allocate(size: 65537, alignment: 4096, typeID: 77) != nil else {
        Issue.record("large indexed reuse")
        return
      }
      // Every retired slot in this test has the same exact type/layout key,
      // so indexed reuse inspects the head once and never scans the rest of
      // the retired chain or active allocations.
      #expect(large.lastReuseLookupProbes == 1)
    }
  }
}

@Test func largeObjectRejectsOutOfExtentPointerWithoutIntTrap() {
  let byteCount = 2 * 77824 + 4096
  let memory = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: byteCount)
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 4)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    guard var large = LargeObjectAllocator(memory: raw, slots: slots, pageSize: 4096)
    else {
      Issue.record("large malformed-pointer setup")
      return
    }
    guard large.allocate(size: 65537, alignment: 4096, typeID: 77) != nil else {
      Issue.record("large malformed-pointer allocation")
      return
    }

    let base = UInt(bitPattern: memory)
    let malformedValue = base &+ (UInt(1) << 63)
    #expect(malformedValue >= base)
    guard let malformed = UnsafeMutableRawPointer(bitPattern: malformedValue) else {
      Issue.record("malformed pointer bit pattern")
      return
    }
    // The huge unsigned distance used to be converted to Int before being
    // range-checked, trapping instead of rejecting the malformed pointer.
    let canFreeRejected = large.canFree(malformed)
    #expect(!canFreeRejected)
    let freeRejected = large.free(malformed)
    #expect(!freeRejected)
  }
}


@Test func swapLedgerFreeListStaysProbeBoundedAtScale() {
  let slotCount = 256
  var slotStorage = [SwapSlot](repeating: SwapSlot(), count: slotCount)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    var ledger = SwapLedger(slots: slots)
    var published: [Int] = []
    published.reserveCapacity(slotCount)
    for _ in 0..<slotCount {
      guard let slot = ledger.publish(
        compressedBytes: 512, logicalBytes: Int(frameBytes(4096, tagged: false)),
        tagged: false, codec: .lz4Reclaim)
      else {
        Issue.record("scaled swap publication")
        return
      }
      published.append(slot)
      #expect(ledger.lastPublishProbes == 1)
    }
    #expect(ledger.publish(
      compressedBytes: 512, logicalBytes: Int(frameBytes(4096, tagged: false)),
      tagged: false, codec: .lz4Reclaim) == nil)
    #expect(ledger.lastPublishProbes == 0)

    for slot in [published[0], published[127], published[255]] {
      let retired = ledger.retire(slot)
      #expect(retired)
    }
    for _ in 0..<3 {
      guard ledger.publish(
        compressedBytes: 512, logicalBytes: Int(frameBytes(4096, tagged: false)),
        tagged: false, codec: .lz4Reclaim) != nil
      else {
        Issue.record("swap free-list reuse")
        return
      }
      // Publication pops the intrusive free-list head directly; the number of
      // active swap publications elsewhere in the ledger is irrelevant.
      #expect(ledger.lastPublishProbes == 1)
    }
  }
}

@Test func kernelStackIndexesStayProbeBoundedAtScale() {
  let count = 512
  var slotStorage = [KernelStackSlot](repeating: KernelStackSlot(), count: count)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    guard var table = KernelStackTable(slots: slots, architecture: .x64, cpuCount: 1) else {
      Issue.record("scaled kernel stack table setup")
      return
    }
    let extentStride: UInt64 = 0x8000
    var maximumInstallProbes = 0
    for i in 0..<count {
      let owner = KernelStackOwner.thread(UInt64(i + 1))
      let installed = table.install(
        owner: owner, base: 0x10000 + UInt64(i) * extentStride, shadowBytes: 4096)
      #expect(installed != nil)
      maximumInstallProbes = max(maximumInstallProbes, table.lastInstallOverlapProbes)
    }
    // Overlap placement uses predecessor/successor AVL paths. A 512-node
    // balanced tree needs only single-digit depth per path; this bound leaves
    // broad room while rejecting the former scan of every stack slot.
    #expect(maximumInstallProbes < 64)

    var ownerProbeTotal = 0
    var ownerProbeMaximum = 0
    for i in 0..<count {
      let owner = KernelStackOwner.thread(UInt64(i + 1))
      let probes = table.ownerLookupProbeCount(owner)
      ownerProbeTotal += probes
      ownerProbeMaximum = max(ownerProbeMaximum, probes)
      let extent = table.extent(of: owner)
      #expect(extent != nil)
    }
    #expect(ownerProbeTotal < count * 4)
    #expect(ownerProbeMaximum < 64)

    let overlapping = table.install(owner: .thread(20000), base: 0x11000, shadowBytes: 4096)
    #expect(overlapping == nil)
    #expect(table.lastInstallOverlapProbes < 64)

    var expectedLive = count
    for i in stride(from: 0, to: count, by: 2) {
      let owner = KernelStackOwner.thread(UInt64(i + 1))
      let retiring = table.beginRetire(owner)
      #expect(retiring != nil)
      let attached = table.attachRetireShootdown(owner, ticket: 1)
      #expect(attached)
      let completed = table.completeRetire(owner, evidence: .complete(1))
      #expect(completed)
      expectedLive -= 1
    }
    #expect(table.liveCount() == expectedLive)

    // Freed slots and AVL positions are reusable without rescanning or losing
    // the overlap reservation of the surviving odd-numbered extents.
    for i in stride(from: 0, to: count, by: 2) {
      let owner = KernelStackOwner.thread(UInt64(30000 + i))
      let installed = table.install(
        owner: owner, base: 0x10000 + UInt64(i) * extentStride, shadowBytes: 4096)
      #expect(installed != nil)
    }
    let stillOverlapping = table.install(owner: .thread(60000), base: 0x19000, shadowBytes: 4096)
    #expect(stillOverlapping == nil)
  }
}

@Test func volatileReclaimListSkipsNonvolatileAndEmptyHistoryAtScale() {
  let objectCount = 160
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: objectCount)
  var memoryIndex = MemoryObjectSpaceIndex()
  var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 2)
  var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: objectCount * 4096, alignment: 4096)
  let compressedStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
  let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
  let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
  let compressedScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
  let swapOutputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
  let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
  defer {
    backing.deallocate()
    compressedStorage.deallocate()
    keyMemory.deallocate()
    scratchMemory.deallocate()
    compressedScratchMemory.deallocate()
    swapOutputMemory.deallocate()
    nonceMemory.deallocate()
  }
  for i in 0..<4096 { compressedStorage[i] = 0 }
  for i in 0..<32 { keyMemory[i] = UInt8(i &+ 1) }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
          swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
            let bytes = UnsafeMutableRawBufferPointer(start: backing, count: objectCount * 4096)
            guard let space = MemoryObjectSpace(
              objects: objects, entries: entries, pages: pages, bytes: bytes,
              index: &memoryIndex, pageCapacity: 1, pageSize: 4096),
              var pool = CompressedSegment(
                identity: 97,
                storage: UnsafeMutableBufferPointer(start: compressedStorage, count: 4096),
                slots: compressedSlotBuffer),
              let key = BootSwapKey(key: UnsafeMutableBufferPointer(start: keyMemory, count: 32))
            else {
              Issue.record("volatile scale setup")
              return
            }
            var ledger = SwapLedger(slots: swapSlotBuffer)
            let frameScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
            let compressedScratch = UnsafeMutableBufferPointer(start: compressedScratchMemory, count: 4224)
            let swapOutput = UnsafeMutableBufferPointer(start: swapOutputMemory, count: 4224)
            let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
            var table = TestTable()
            var byte: UInt8 = 1

            // A long nonvolatile history is outside the reclaim class. Empty
            // volatile objects are dormant until backing materializes.
            var ordinary: [MemoryObjectHandle] = []
            for _ in 0..<112 {
              guard let object = space.create(kind: .anonymous, pages: 1) else {
                Issue.record("ordinary create")
                return
              }
              let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
              #expect(written)
              ordinary.append(object)
            }
            var emptyVolatile: [MemoryObjectHandle] = []
            for _ in 0..<16 {
              guard let object = space.create(kind: .anonymous, pages: 1) else {
                Issue.record("empty volatile create")
                return
              }
              #expect(space.markPurgeable(object, volatile: true) == true)
              emptyVolatile.append(object)
            }
            var volatileBacked: [MemoryObjectHandle] = []
            for _ in 0..<8 {
              guard let object = space.create(kind: .anonymous, pages: 1) else {
                Issue.record("backed volatile create")
                return
              }
              let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
              #expect(written)
              #expect(space.markPurgeable(object, volatile: true) == true)
              volatileBacked.append(object)
            }
            #expect(memoryIndex.volatileObjectCount == 8)

            let candidate = space.volatileReclaimCandidate()
            #expect(candidate != nil)
            #expect(memoryIndex.lastVolatileObjectVisits == 1)

            let first = space.reclaimStep(
              compressedPool: &pool, ledger: &ledger, key: key,
              device: .laptop, coldThreshold: 0,
              frameScratch: frameScratch, compressedScratch: compressedScratch,
              swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
            #expect(first == .purgeVolatile)
            #expect(memoryIndex.lastVolatileObjectVisits == 1)
            #expect(memoryIndex.volatileObjectCount == 7)

            // The first victim became empty and left the exact candidate list;
            // the next step does not pay for it, nor for the 112 nonvolatile
            // or 16 never-backed volatile objects.
            let second = space.reclaimStep(
              compressedPool: &pool, ledger: &ledger, key: key,
              device: .laptop, coldThreshold: 0,
              frameScratch: frameScratch, compressedScratch: compressedScratch,
              swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
            #expect(second == .purgeVolatile)
            #expect(memoryIndex.lastVolatileObjectVisits == 1)
            #expect(memoryIndex.volatileObjectCount == 6)

            // A pinned head is blocked means, not a license to scan the whole
            // volatile class. One legacy step rotates it in constant time and
            // reaches the next victim inside the fixed object quantum.
            guard let pinnedHead = space.volatileReclaimCandidate() else {
              Issue.record("volatile head missing")
              return
            }
            let pinned = space.pin(pinnedHead, pageRange: 0..<1)
            #expect(pinned)
            let third = space.reclaimStep(
              compressedPool: &pool, ledger: &ledger, key: key,
              device: .laptop, coldThreshold: 0,
              frameScratch: frameScratch, compressedScratch: compressedScratch,
              swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
            #expect(third == .purgeVolatile)
            #expect(memoryIndex.lastVolatileObjectVisits == 2)
            #expect(memoryIndex.volatileObjectCount == 5)
            #expect(space.residentReference(pinnedHead, page: 0) != nil)
            let unpinned = space.unpin(pinnedHead, pageRange: 0..<1)
            #expect(unpinned)

            for object in ordinary + emptyVolatile + volatileBacked {
              _ = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
            }
            #expect(memoryIndex.volatileObjectCount == 0)
          }
        }
      }
    }
  }
}

/// Section 14.5, decision MM-220: the kernel's own job is charged whatever
/// the other jobs do. A crowded table whose runs wrap is checked against a
/// dictionary at every step; a charge for the kernel's job never fails for
/// want of a slot, and its record is never the gap a removal closes.
@Test func jobChargeLedgerKeepsTheKernelJobThroughCrowdingAndRemoval() {
  var storage = [JobChargeSlot](repeating: JobChargeSlot(), count: 12)
  storage.withUnsafeMutableBufferPointer { slots in
    let kernel: UInt64 = 5
    let ledger = JobMemoryLedger(slots: slots, kernelJob: kernel)
    var model: [UInt64: UInt64] = [:]
    var state: UInt64 = 0xD1B5_4A32_D192_ED03
    func next() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
    for _ in 0..<20_000 {
      let job = next() % 24 + 1
      let bytes = next() % 5 + 1
      if next() % 2 == 0 {
        let charged = ledger.charge(job: job, bytes: bytes)
        let others = model.keys.filter { $0 != kernel }.count
        #expect(charged == (job == kernel || model[job] != nil || others < 11))
        if charged { model[job, default: 0] += bytes }
      } else {
        let held = model[job] ?? 0
        let uncharged = ledger.uncharge(job: job, bytes: bytes)
        #expect(uncharged == (held >= bytes))
        if uncharged { model[job] = held == bytes ? nil : held - bytes }
      }
      for other in UInt64(1)...UInt64(24) {
        #expect(ledger.charged(job: other) == (model[other] ?? 0))
      }
    }
  }
}

/// The kernel job's charge and uncharge cost one record however many jobs
/// hold charges: 100,000 jobs pass through a ledger kept nearly full while
/// the kernel's job is charged and uncharged beside them.
@Test func jobChargeLedgerKernelJobCostIgnoresOtherJobsAtScale() {
  var storage = [JobChargeSlot](repeating: JobChargeSlot(), count: 4_097)
  storage.withUnsafeMutableBufferPointer { slots in
    let kernel: UInt64 = 1
    let ledger = JobMemoryLedger(slots: slots, kernelJob: kernel)
    let window: UInt64 = 2_000
    var kernelBytes: UInt64 = 0
    var worst = 0
    for job in UInt64(2)...UInt64(100_000) {
      var held = ledger.charge(job: job, bytes: job)
      if job > window + 1 {
        held = ledger.uncharge(job: job - window, bytes: job - window) && held
      }
      held = ledger.charge(job: kernel, bytes: 3) && held
      kernelBytes += 3
      if job % 2 == 0 {
        held = ledger.uncharge(job: kernel, bytes: kernelBytes) && held
        kernelBytes = 0
      }
      #expect(held)
      worst = max(worst, ledger.lookupProbeCount(job: kernel))
    }
    #expect(worst == 1)
    #expect(ledger.charged(job: kernel) == kernelBytes)
    #expect(ledger.charged(job: 100_000) == 100_000)
  }
}
