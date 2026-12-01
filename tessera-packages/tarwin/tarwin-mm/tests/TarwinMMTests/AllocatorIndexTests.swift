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
    // Half-full linear probing has a small constant expected successful-lookup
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
          arenas: arenas, assignments: assignments, listHeads: listHeads, cpuCount: cpuCount)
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

@Test func perCPUBuddySixteenKiBInteriorLookupToleratesReplicaCollisions() {
  var arenaStorage = [makeArena(0x200000, pageSize: 16384, usable: .max)]
  var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: 1)
  var headStorage = [Int](repeating: -1, count: 14)
  arenaStorage.withUnsafeMutableBufferPointer { arenas in
    assignmentStorage.withUnsafeMutableBufferPointer { assignments in
      headStorage.withUnsafeMutableBufferPointer { listHeads in
        guard var buddy = PerCPUBuddySet(
          arenas: arenas, assignments: assignments, listHeads: listHeads, cpuCount: 1)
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
