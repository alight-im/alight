import TarwinMM
import Testing

private func withArenaAndTable(
  _ body: (inout HeapArena, inout PerCPUCaches, borrowing AllocatorObjectTable) -> Void
) {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 4096)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 2)
  var objectSlots = [AllocatorObject](repeating: AllocatorObject(), count: 8)
  var chargeSlots = [JobChargeSlot](repeating: JobChargeSlot(), count: 4)
  var lineStorage = [CacheLine](repeating: CacheLine(), count: 2)
  var cacheObjectStorage = [UInt](repeating: 0, count: 8)
  slabs.withUnsafeMutableBufferPointer { slabBuffer in
    objectSlots.withUnsafeMutableBufferPointer { objectBuffer in
      chargeSlots.withUnsafeMutableBufferPointer { chargeBuffer in
        lineStorage.withUnsafeMutableBufferPointer { lines in
          cacheObjectStorage.withUnsafeMutableBufferPointer { cacheObjects in
            guard var heap = HeapArena(storage: raw, metadata: slabBuffer, policy: .noHardwareTags),
              var cache = PerCPUCaches(
                lines: lines, objects: cacheObjects, cpuCount: 1, linesPerCPU: 2,
                capacityPerLine: 4),
              heap.provision(typeID: 77, sizeClass: 32, slots: 4)
            else {
              Issue.record("arena setup")
              return
            }
            let table = AllocatorObjectTable(objects: objectBuffer, chargeSlots: chargeBuffer)
            body(&heap, &cache, table)
          }
        }
      }
    }
  }
}

@Test func chargeCapacityFailureDoesNotAllocateAndQuarantineBacking() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 256)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 256)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  var objectSlots = [AllocatorObject](repeating: AllocatorObject(), count: 4)
  var chargeSlots = [JobChargeSlot](repeating: JobChargeSlot(), count: 1)
  var lineStorage = [CacheLine](repeating: CacheLine(), count: 1)
  var cacheObjectStorage = [UInt](repeating: 0, count: 2)
  slabs.withUnsafeMutableBufferPointer { slabBuffer in
    objectSlots.withUnsafeMutableBufferPointer { objectBuffer in
      chargeSlots.withUnsafeMutableBufferPointer { chargeBuffer in
        lineStorage.withUnsafeMutableBufferPointer { lines in
          cacheObjectStorage.withUnsafeMutableBufferPointer { cacheObjects in
            guard var heap = HeapArena(storage: raw, metadata: slabBuffer, policy: .noHardwareTags),
              var cache = PerCPUCaches(
                lines: lines, objects: cacheObjects, cpuCount: 1, linesPerCPU: 1,
                capacityPerLine: 2),
              heap.provision(typeID: 77, sizeClass: 32, slots: 2)
            else {
              Issue.record("charge-failure arena setup")
              return
            }
            let table = AllocatorObjectTable(objects: objectBuffer, chargeSlots: chargeBuffer)
            guard table.allocateRaw(
              size: 24, alignment: 8, typeID: 77, job: 1,
              heap: &heap, cpu: 0, cache: &cache, context: .anyContext) != nil
            else {
              Issue.record("first job allocation")
              return
            }
            // The sole charge slot is occupied by job 1. Job 2 must fail
            // before backing allocation, not allocate bytes and then hide
            // them in quarantine as a side effect of the failed entry.
            #expect(table.allocateRaw(
              size: 24, alignment: 8, typeID: 77, job: 2,
              heap: &heap, cpu: 0, cache: &cache, context: .anyContext) == nil)
            #expect(heap.beginQuarantine() == nil)
          }
        }
      }
    }
  }
}

@Test func allocatorCountedUniqueWeakAndRawEntries() {
  withArenaAndTable { heap, cache, table in
    guard let counted = table.allocateCounted(
      size: 24, alignment: 8, descriptor: 99, typeID: 77, job: 12,
      heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
    else {
      Issue.record("counted allocate")
      return
    }
    #expect(UnsafeRawBufferPointer(start: counted, count: 24).allSatisfy { $0 == 0 })
    counted.storeBytes(of: 0x5a, toByteOffset: 0, as: UInt8.self)
    let retained = table.retain(counted)
    #expect(retained)
    guard let weak = table.weakNew(counted) else {
      Issue.record("weak new")
      return
    }
    let weakLoaded = table.weakLoad(weak)
    #expect(weakLoaded == counted)
    var destroyed = 0
    let releaseAlive = table.release(counted, heap: &heap, destroy: { _ in destroyed += 1 })
    #expect(releaseAlive == .alive)
    let releaseAliveAgain = table.release(counted, heap: &heap, destroy: { _ in destroyed += 1 })
    #expect(releaseAliveAgain == .alive)
    let releaseDestroyed = table.release(counted, heap: &heap, destroy: { _ in destroyed += 1 })
    #expect(releaseDestroyed == .destroyed)
    #expect(destroyed == 1)
    let deadWeak = table.weakLoad(weak)
    #expect(deadWeak == nil)
    let weakReleased = table.weakRelease(weak)
    #expect(weakReleased)
    let staleRelease = table.release(counted, heap: &heap)
    #expect(staleRelease == .invalid)
    guard let unique = table.allocateUnique(
      size: 32, alignment: 8, descriptor: 100, typeID: 77, job: 12,
      heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
    else {
      Issue.record("unique allocate")
      return
    }
    let uniqueRetain = table.retain(unique)
    #expect(!uniqueRetain)
    let uniqueCanFree = heap.canFree(unique)
    #expect(uniqueCanFree)
    var uniqueDestroyed = 0
    let foreignMemory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { foreignMemory.deallocate() }
    var foreignSlabs = [HeapSlab](repeating: HeapSlab(), count: 1)
    foreignSlabs.withUnsafeMutableBufferPointer { foreignSlabBuffer in
      let foreignRaw = UnsafeMutableRawBufferPointer(start: foreignMemory, count: 4096)
      guard var foreignHeap = HeapArena(
        storage: foreignRaw, metadata: foreignSlabBuffer, policy: .noHardwareTags)
      else {
        Issue.record("foreign arena setup")
        return
      }
      let wrongBackingFree = table.free(unique, heap: &foreignHeap, destroy: { _ in
        uniqueDestroyed += 1
      })
      #expect(!wrongBackingFree)
      #expect(uniqueDestroyed == 0)

      guard let countedForWrongBacking = table.allocateCounted(
        size: 24, alignment: 8, descriptor: 102, typeID: 77, job: 12,
        heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
      else {
        Issue.record("counted wrong-backing allocation")
        return
      }
      var wrongCountedDestroyed = 0
      let wrongCountedRelease = table.release(
        countedForWrongBacking, heap: &foreignHeap, destroy: { _ in wrongCountedDestroyed += 1 })
      #expect(wrongCountedRelease == .invalid)
      #expect(wrongCountedDestroyed == 0)
      let countedRelease = table.release(
        countedForWrongBacking, heap: &heap, destroy: { _ in wrongCountedDestroyed += 1 })
      #expect(countedRelease == .destroyed)
      #expect(wrongCountedDestroyed == 1)
    }
    let uniqueFreed = table.free(unique, heap: &heap, destroy: { pointer in
      if pointer == unique { uniqueDestroyed += 1 }
    })
    #expect(uniqueFreed)
    #expect(uniqueDestroyed == 1)
    let uniqueDoubleFree = table.free(unique, heap: &heap, destroy: { _ in uniqueDestroyed += 1 })
    #expect(!uniqueDoubleFree)
    #expect(uniqueDestroyed == 1)
    let freedUniqueCanFree = heap.canFree(unique)
    #expect(!freedUniqueCanFree)
  }
}

@Test func allocatorWeakGenerationNeverReincarnatesAfterSlotReuse() {
  withArenaAndTable { heap, cache, table in
    guard let first = table.allocateCounted(
      size: 24, alignment: 8, descriptor: 99, typeID: 77, job: 12,
      heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
    else {
      Issue.record("first counted allocation")
      return
    }
    guard let weak = table.weakNew(first) else {
      Issue.record("weak new")
      return
    }
    let staleWeak = weak
    let destroyed = table.release(first, heap: &heap)
    #expect(destroyed == .destroyed)
    let weakReleased = table.weakRelease(weak)
    #expect(weakReleased)
    guard let second = table.allocateCounted(
      size: 24, alignment: 8, descriptor: 100, typeID: 77, job: 12,
      heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
    else {
      Issue.record("second counted allocation")
      return
    }
    let staleLoad = table.weakLoad(staleWeak)
    #expect(staleLoad == nil)
    let secondDestroyed = table.release(second, heap: &heap)
    #expect(secondDestroyed == .destroyed)
  }
}

@Test func allocatorReallocationZeroingAndContexts() {
  withArenaAndTable { heap, cache, table in
    guard let raw = table.allocateRaw(
      size: 17, alignment: 8, typeID: 77, job: 9, heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
    else {
      Issue.record("raw allocate")
      return
    }
    for i in 0..<10 { raw.storeBytes(of: UInt8(40 + i), toByteOffset: i, as: UInt8.self) }
    guard let grown = table.reallocate(
      raw, size: 32, alignment: 8, heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
    else {
      Issue.record("reallocate")
      return
    }
    for i in 0..<10 {
      #expect(grown.load(fromByteOffset: i, as: UInt8.self) == UInt8(40 + i))
    }
    for i in 10..<32 {
      #expect(grown.load(fromByteOffset: i, as: UInt8.self) == 0)
    }
    let failed = table.allocateRaw(
      size: 64, alignment: 64, typeID: 77, job: 9, heap: &heap, cpu: 0, cache: &cache,
      context: .anyContext)
    #expect(failed == nil)
    let foreignMemory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { foreignMemory.deallocate() }
    var foreignSlabs = [HeapSlab](repeating: HeapSlab(), count: 1)
    foreignSlabs.withUnsafeMutableBufferPointer { foreignSlabBuffer in
      let foreignRaw = UnsafeMutableRawBufferPointer(start: foreignMemory, count: 4096)
      guard var foreignHeap = HeapArena(
        storage: foreignRaw, metadata: foreignSlabBuffer, policy: .noHardwareTags),
        foreignHeap.provision(typeID: 77, sizeClass: 64, slots: 2)
      else {
        Issue.record("foreign realloc arena setup")
        return
      }
      let wrongReallocated = table.reallocate(
        grown, size: 64, alignment: 8, heap: &foreignHeap, cpu: 0, cache: &cache,
        context: .anyContext)
      #expect(wrongReallocated == nil)
      #expect(table.charged(job: 9) == 32)
      for i in 0..<10 {
        #expect(grown.load(fromByteOffset: i, as: UInt8.self) == UInt8(40 + i))
      }
    }
    var rawDestroyed = 0
    let grownFreed = table.free(grown, heap: &heap, destroy: { _ in rawDestroyed += 1 })
    #expect(grownFreed)
    #expect(rawDestroyed == 0)
  }
}

@Test func sleepableAllocationWaitsForReclamationProgress() {
  withArenaAndTable { heap, cache, table in
    var allocated: [UnsafeMutableRawPointer] = []
    for _ in 0..<4 {
      guard let object = table.allocateRaw(
        size: 24, alignment: 8, typeID: 77, job: 9, heap: &heap, cpu: 0, cache: &cache,
        context: .anyContext)
      else {
        Issue.record("fill allocation")
        return
      }
      allocated.append(object)
    }
    // Single-attempt failure: the sleepable retry loop lives in the caller,
    // never inside allocator ownership.
    let firstAttempt = table.allocateRaw(
      size: 24, alignment: 8, typeID: 77, job: 9, heap: &heap, cpu: 0, cache: &cache,
      context: .sleepable)
    #expect(firstAttempt == nil)
    guard let victim = allocated.first else {
      Issue.record("missing victim")
      return
    }
    // External reclamation between attempts: free the victim and complete its
    // quarantine epoch outside any allocation call.
    let victimFreed = table.free(victim, heap: &heap)
    #expect(victimFreed)
    guard let batch = heap.beginQuarantine() else {
      Issue.record("quarantine batch")
      return
    }
    let completed = heap.completeQuarantine(batch)
    #expect(completed)
    let secondAttempt = table.allocateRaw(
      size: 24, alignment: 8, typeID: 77, job: 9, heap: &heap, cpu: 0, cache: &cache,
      context: .sleepable)
    #expect(secondAttempt != nil)
    for object in allocated where object != victim {
      _ = table.free(object, heap: &heap)
    }
    if let secondAttempt {
      _ = table.free(secondAttempt, heap: &heap)
    }
  }
}

@Test func allocatorEntriesUsePerCPUCacheBeforeZone() {
  withArenaAndTable { heap, cache, table in
    guard let first = table.allocateRaw(
      size: 24, alignment: 8, typeID: 77, job: 9, heap: &heap, cpu: 0, cache: &cache,
      context: .anyContext),
      let second = table.allocateRaw(
        size: 24, alignment: 8, typeID: 77, job: 9, heap: &heap, cpu: 0, cache: &cache,
        context: .anyContext)
    else {
      Issue.record("initial cached entry allocations")
      return
    }
    #expect(first != second)
    let firstFreed = table.free(first, heap: &heap)
    #expect(firstFreed)
    guard let batch = heap.beginQuarantine() else {
      Issue.record("entry cache quarantine batch")
      return
    }
    let completed = heap.completeQuarantine(batch)
    #expect(completed)
    guard let third = table.allocateRaw(
      size: 24, alignment: 8, typeID: 77, job: 9, heap: &heap, cpu: 0, cache: &cache,
      context: .anyContext)
    else {
      Issue.record("cached entry allocation")
      return
    }
    // Slots already behind the CPU cache must be consumed before the zone's
    // quarantine-released slot. A direct zone allocation would reuse `first`.
    #expect(third != first)
    #expect(third != second)
  }
}

@Test func jobChargeOverflowFailsInsteadOfSaturating() {
  var chargeSlots = [JobChargeSlot](repeating: JobChargeSlot(), count: 2)
  chargeSlots.withUnsafeMutableBufferPointer { slots in
    let ledger = JobMemoryLedger(slots: slots)
    let first = ledger.charge(job: 7, bytes: UInt64.max - 5)
    #expect(first)
    let overflow = ledger.charge(job: 7, bytes: 10)
    #expect(!overflow)
    let charged = ledger.charged(job: 7)
    #expect(charged == UInt64.max - 5)
    let uncharged = ledger.uncharge(job: 7, bytes: UInt64.max - 5)
    #expect(uncharged)
    let empty = ledger.charged(job: 7)
    #expect(empty == 0)
  }
}

@Test func allocatorStructureRules() {
  let layout = largeAllocationLayout(size: 65537, alignment: 4096, pageSize: 4096)
  #expect(layout?.alignedBytes == 69632)
  #expect(layout?.totalBytes == 77824)
  #expect(largeAllocationLayout(size: 65536, alignment: 4096, pageSize: 4096) == nil)
  #expect(contiguousOrder(bytes: 1, pageSize: 4096) == 0)
  #expect(contiguousOrder(bytes: 5 * 4096, pageSize: 4096) == 3)
  #expect(contiguousOrder(bytes: 65 * 4096, pageSize: 4096) == nil)
  // Rounding must not wrap an impossibly large request back to order zero.
  #expect(contiguousOrder(bytes: UInt64.max, pageSize: 4096) == nil)
  #expect(contiguousOrder(bytes: UInt64.max, pageSize: 16384) == nil)
  #expect(allocatorTypeBucket(77) != 0)
  let tagged = HeapTags.tag(0x1234, tag: 7, mode: .synchronousMTE)
  #expect(HeapTags.tagOf(tagged) == 7)
  #expect(HeapTags.untag(tagged) == 0x1234)
  let kernelHigh = UInt(0xffff_8000_0000_1000)
  let taggedKernelHigh = HeapTags.tag(kernelHigh, tag: 7, mode: .synchronousMTE)
  #expect(HeapTags.tagOf(taggedKernelHigh) == 7)
  #expect(taggedKernelHigh & (UInt(1) << 63) != 0)
  #expect(HeapTags.untag(taggedKernelHigh) == kernelHigh)
  #expect(HeapTags.tag(kernelHigh, tag: 3, mode: .noHardwareTags) == kernelHigh)
  #expect(HeapTags.check(tagged, expected: 7, mode: .synchronousMTE))
  #expect(!HeapTags.check(tagged, expected: 8, mode: .synchronousMTE))
  #expect(HeapTags.retagged(7, random: 7) == 6)
  #expect(HeapTags.retagged(7, random: 3) == 3)

  var lineStorage = [CacheLine](repeating: CacheLine(), count: 2)
  var objectStorage = [UInt](repeating: 0, count: 4)
  lineStorage.withUnsafeMutableBufferPointer { lines in
    objectStorage.withUnsafeMutableBufferPointer { objects in
      guard let cache = PerCPUCaches(
        lines: lines, objects: objects, cpuCount: 1, linesPerCPU: 2, capacityPerLine: 2)
      else {
        Issue.record("cache setup")
        return
      }
      let pushFirst = cache.push(cpu: 0, typeID: 77, sizeClass: 64, pointer: 1000)
      #expect(pushFirst)
      let pushSecond = cache.push(cpu: 0, typeID: 77, sizeClass: 64, pointer: 1064)
      #expect(pushSecond)
      let pushFull = cache.push(cpu: 0, typeID: 77, sizeClass: 64, pointer: 1128)
      #expect(!pushFull)
      let popped = cache.pop(cpu: 0, typeID: 77, sizeClass: 64)
      #expect(popped == 1064)
      var flushed: [UInt] = []
      let flushedCount = cache.flush(cpu: 0, typeID: 77, sizeClass: 64, body: { flushed.append($0) })
      #expect(flushedCount == 1)
      #expect(flushed == [1000])
      let emptyPop = cache.pop(cpu: 0, typeID: 77, sizeClass: 64)
      #expect(emptyPop == nil)
    }
  }
}

@Test func cacheMissesNeverConsumeLines() {
  var lineStorage = [CacheLine](repeating: CacheLine(), count: 1)
  var objectStorage = [UInt](repeating: 0, count: 2)
  lineStorage.withUnsafeMutableBufferPointer { lines in
    objectStorage.withUnsafeMutableBufferPointer { objects in
      guard let cache = PerCPUCaches(
        lines: lines, objects: objects, cpuCount: 1, linesPerCPU: 1, capacityPerLine: 2)
      else {
        Issue.record("cache setup")
        return
      }
      // Misses for never-cached types must not allocate cache lines: with a
      // single line per CPU, a miss-created line would starve every real type.
      for typeID in 1...8 {
        let miss = cache.pop(cpu: 0, typeID: UInt64(typeID), sizeClass: 32)
        #expect(miss == nil)
      }
      var flushed = 0
      let flushedCount = cache.flush(cpu: 0, typeID: 99, sizeClass: 32, body: { _ in flushed += 1 })
      #expect(flushedCount == 0)
      #expect(flushed == 0)
      let pushed = cache.push(cpu: 0, typeID: 77, sizeClass: 32, pointer: 1000)
      #expect(pushed)
      let hit = cache.pop(cpu: 0, typeID: 77, sizeClass: 32)
      #expect(hit == 1000)
    }
  }
}

@Test func perCPUBuddyReserveAndLargeGuardedAllocations() {
  var arenaStorage = [
    makeArena(0x100000, pageSize: 4096, usable: .max),
    makeArena(0x140000, pageSize: 4096, usable: .max),
    makeArena(0x180000, pageSize: 4096, usable: .max),
  ]
  var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: 3)
  var headStorage = [Int](repeating: -1, count: 2 * 14)
  arenaStorage.withUnsafeMutableBufferPointer { arenas in
    assignmentStorage.withUnsafeMutableBufferPointer { assignments in
      headStorage.withUnsafeMutableBufferPointer { listHeads in
        guard var buddy = PerCPUBuddySet(
          arenas: arenas, assignments: assignments, listHeads: listHeads,
          cpuAvailability: buddyAvailability(2), cpuCount: 2)
        else {
          Issue.record("buddy setup")
          return
        }
        let assigned0 = buddy.assign(0, cpu: 0, use: .ordinary)
        #expect(assigned0)
        let assigned1 = buddy.assign(1, cpu: 1, use: .ordinary)
        #expect(assigned1)
        let assigned2 = buddy.assign(2, cpu: 0, use: .contiguousReserve)
        #expect(assigned2)
        let reassignedOrdinary = buddy.assign(0, cpu: 1, use: .contiguousReserve)
        let reassignedReserve = buddy.assign(2, cpu: 1, use: .ordinary)
        #expect(!reassignedOrdinary)
        #expect(!reassignedReserve)
        let local = buddy.allocate(cpu: 0, order: 0)
        #expect(local.ok)
        #expect(local.address == 0x100000)
        let localFreed = buddy.free(address: local.address, order: 0)
        #expect(localFreed)
        let big0 = buddy.allocate(cpu: 0, order: 6)
        let big1 = buddy.allocate(cpu: 1, order: 6)
        #expect(big0.ok && big1.ok)
        let ordinaryExhausted = buddy.allocate(cpu: 0, order: 6)
        #expect(!ordinaryExhausted.ok)
        let contiguous = buddy.allocateContiguous(cpu: 0, order: 6)
        #expect(contiguous.ok)
        #expect(contiguous.address == 0x180000)
        let big0Freed = buddy.free(address: big0.address, order: 6)
        #expect(big0Freed)
        let big1Freed = buddy.free(address: big1.address, order: 6)
        #expect(big1Freed)
        let contiguousFreed = buddy.free(address: contiguous.address, order: 6)
        #expect(contiguousFreed)
      }
    }
  }

  let memory = UnsafeMutableRawPointer.allocate(byteCount: 256 * 1024, alignment: 4096)
  defer { memory.deallocate() }
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 3)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    let raw = UnsafeMutableRawBufferPointer(start: memory, count: 256 * 1024)
    guard var large = LargeObjectAllocator(memory: raw, slots: slots, pageSize: 4096) else {
      Issue.record("large allocator setup")
      return
    }
    guard let first = large.allocate(size: 65537, alignment: 4096, typeID: 91) else {
      Issue.record("large allocation")
      return
    }
    #expect(UInt(bitPattern: first) % 4096 == 0)
    #expect(UnsafeRawBufferPointer(start: first, count: 128).allSatisfy { $0 == 0 })
    let validGuard = large.guardsValidate(first)
    #expect(validGuard)
    let firstFreed = large.free(first)
    #expect(firstFreed)
    let earlyReuse = large.allocate(size: 65537, alignment: 4096, typeID: 91)
    #expect(earlyReuse != nil && earlyReuse != first)
    guard let batch = large.beginQuarantine() else {
      Issue.record("large quarantine batch")
      return
    }
    let nested = large.beginQuarantine()
    #expect(nested == nil)
    let completed = large.completeQuarantine(batch)
    let stale = large.completeQuarantine(batch)
    #expect(completed && !stale)
    guard let sameType = large.allocate(size: 65537, alignment: 4096, typeID: 91),
      let otherType = large.allocate(size: 65537, alignment: 4096, typeID: 92)
    else {
      Issue.record("large reallocation")
      return
    }
    #expect(sameType == first)
    #expect(otherType != first)
    let sameTypeFreed = large.free(sameType)
    #expect(sameTypeFreed)
    let otherTypeFreed = large.free(otherType)
    #expect(otherTypeFreed)
  }
}


@Test func largeAllocationsHonorOverPageAlignment() {
  let layout = largeAllocationLayout(size: 65537, alignment: 8192, pageSize: 4096)
  #expect(layout?.alignedBytes == 69632)
  #expect(layout?.totalBytes == 81920)

  let memory = UnsafeMutableRawPointer.allocate(byteCount: 128 * 1024, alignment: 4096)
  defer { memory.deallocate() }
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 1)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    let raw = UnsafeMutableRawBufferPointer(start: memory, count: 128 * 1024)
    guard var large = LargeObjectAllocator(memory: raw, slots: slots, pageSize: 4096) else {
      Issue.record("large allocator setup")
      return
    }
    guard let payload = large.allocate(size: 65537, alignment: 8192, typeID: 91) else {
      Issue.record("over-page-aligned allocation")
      return
    }
    let aligned = UInt(bitPattern: payload) % 8192 == 0
    let zeroed = UnsafeRawBufferPointer(start: payload, count: 4096).allSatisfy { $0 == 0 }
    let validGuards = large.guardsValidate(payload)
    let freed = large.free(payload)
    #expect(aligned)
    #expect(zeroed)
    #expect(validGuards)
    #expect(freed)
  }
}

@Test func largeAllocationGuardsDetectCorruption() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 256 * 1024, alignment: 4096)
  defer { memory.deallocate() }
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 2)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    let raw = UnsafeMutableRawBufferPointer(start: memory, count: 256 * 1024)
    guard var large = LargeObjectAllocator(memory: raw, slots: slots, pageSize: 4096) else {
      Issue.record("large allocator setup")
      return
    }
    guard let payload = large.allocate(size: 65537, alignment: 4096, typeID: 91) else {
      Issue.record("large allocation")
      return
    }
    let base = UInt(bitPattern: payload)
    guard let leading = UnsafeMutableRawPointer(bitPattern: base - 4096),
      let trailing = UnsafeMutableRawPointer(bitPattern: base + 69632)
    else {
      Issue.record("guard pointers")
      return
    }
    leading.storeBytes(of: UInt8(1), toByteOffset: 0, as: UInt8.self)
    let leadingDetected = large.guardsValidate(payload)
    #expect(!leadingDetected)
    leading.storeBytes(of: UInt8(0), toByteOffset: 0, as: UInt8.self)
    trailing.storeBytes(of: UInt8(1), toByteOffset: 4095, as: UInt8.self)
    let trailingDetected = large.guardsValidate(payload)
    #expect(!trailingDetected)
    trailing.storeBytes(of: UInt8(0), toByteOffset: 4095, as: UInt8.self)
    let clean = large.guardsValidate(payload)
    #expect(clean)
    let freed = large.free(payload)
    #expect(freed)
  }
}

@Test func allocatorEntriesHonorOverlargeAlignmentForSmallPayloads() {
  let layout = largeAllocationLayout(size: 32, alignment: 131072, pageSize: 4096)
  #expect(layout?.alignedBytes == 4096)
  #expect(layout?.totalBytes == 139264)

  let smallMemory = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
  let largeMemory = UnsafeMutableRawPointer.allocate(byteCount: 160 * 1024, alignment: 4096)
  defer {
    smallMemory.deallocate()
    largeMemory.deallocate()
  }
  var slabStorage = [HeapSlab](repeating: HeapSlab(), count: 1)
  var largeSlots = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 1)
  var objectSlots = [AllocatorObject](repeating: AllocatorObject(), count: 2)
  var chargeSlots = [JobChargeSlot](repeating: JobChargeSlot(), count: 1)
  let cacheLines = UnsafeMutableBufferPointer<CacheLine>.allocate(capacity: 1)
  let cacheObjects = UnsafeMutableBufferPointer<UInt>.allocate(capacity: 2)
  defer {
    cacheLines.deallocate()
    cacheObjects.deallocate()
  }
  slabStorage.withUnsafeMutableBufferPointer { slabs in
    largeSlots.withUnsafeMutableBufferPointer { largeSlotBuffer in
      objectSlots.withUnsafeMutableBufferPointer { objectBuffer in
        chargeSlots.withUnsafeMutableBufferPointer { chargeBuffer in
          let smallRaw = UnsafeMutableRawBufferPointer(start: smallMemory, count: 8192)
          let largeRaw = UnsafeMutableRawBufferPointer(start: largeMemory, count: 160 * 1024)
          guard var heap = HeapArena(storage: smallRaw, metadata: slabs, policy: .noHardwareTags),
            var cache = PerCPUCaches(
              lines: cacheLines, objects: cacheObjects, cpuCount: 1, linesPerCPU: 1,
              capacityPerLine: 2),
            heap.provision(typeID: 77, sizeClass: 32, slots: 2),
            var large = LargeObjectAllocator(memory: largeRaw, slots: largeSlotBuffer, pageSize: 4096)
          else {
            Issue.record("overlarge-alignment setup")
            return
          }
          let table = AllocatorObjectTable(objects: objectBuffer, chargeSlots: chargeBuffer)
          guard let payload = table.allocateRaw(
            size: 32, alignment: 131072, typeID: 77, job: 9, heap: &heap, cpu: 0,
            cache: &cache, large: &large, context: .anyContext)
          else {
            Issue.record("small overlarge-aligned allocation")
            return
          }
          let aligned = UInt(bitPattern: payload) % 131072 == 0
          let largeBacking = table.usesLargeStorage(payload)
          let validGuards = large.guardsValidate(payload)
          let charged = table.charged(job: 9)
          let freed = table.free(payload, heap: &heap, large: &large)
          let chargeAfterFree = table.charged(job: 9)
          #expect(aligned)
          #expect(largeBacking == true)
          #expect(validGuards)
          #expect(charged == 139264)
          #expect(freed)
          #expect(chargeAfterFree == 0)
        }
      }
    }
  }
}

@Test func allocatorEntriesRouteLargeAllocationsAndReallocations() {
  let smallMemory = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 4096)
  let largeMemory = UnsafeMutableRawPointer.allocate(byteCount: 256 * 1024, alignment: 4096)
  defer {
    smallMemory.deallocate()
    largeMemory.deallocate()
  }
  var slabStorage = [HeapSlab](repeating: HeapSlab(), count: 2)
  var largeSlots = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 3)
  var objectSlots = [AllocatorObject](repeating: AllocatorObject(), count: 8)
  var chargeSlots = [JobChargeSlot](repeating: JobChargeSlot(), count: 4)
  let cacheLines = UnsafeMutableBufferPointer<CacheLine>.allocate(capacity: 2)
  let cacheObjects = UnsafeMutableBufferPointer<UInt>.allocate(capacity: 8)
  defer {
    cacheLines.deallocate()
    cacheObjects.deallocate()
  }
  slabStorage.withUnsafeMutableBufferPointer { slabs in
    largeSlots.withUnsafeMutableBufferPointer { largeSlotBuffer in
      objectSlots.withUnsafeMutableBufferPointer { objectBuffer in
        chargeSlots.withUnsafeMutableBufferPointer { chargeBuffer in
        let smallRaw = UnsafeMutableRawBufferPointer(start: smallMemory, count: 8192)
        let largeRaw = UnsafeMutableRawBufferPointer(start: largeMemory, count: 256 * 1024)
        guard var heap = HeapArena(storage: smallRaw, metadata: slabs, policy: .noHardwareTags),
          var cache = PerCPUCaches(
            lines: cacheLines, objects: cacheObjects, cpuCount: 1, linesPerCPU: 2,
            capacityPerLine: 4),
          heap.provision(typeID: 77, sizeClass: 32, slots: 4),
          var large = LargeObjectAllocator(memory: largeRaw, slots: largeSlotBuffer, pageSize: 4096)
        else {
          Issue.record("routed allocator setup")
          return
        }
        let table = AllocatorObjectTable(objects: objectBuffer, chargeSlots: chargeBuffer)
        let tooLargeForSmallOnly = table.allocateRaw(
          size: 65537, alignment: 4096, typeID: 77, job: 9, heap: &heap, cpu: 0, cache: &cache, context: .anyContext)
        #expect(tooLargeForSmallOnly == nil)
        guard let small = table.allocateRaw(
          size: 32, alignment: 8, typeID: 77, job: 9, heap: &heap, cpu: 0, cache: &cache, large: &large,
          context: .anyContext)
        else {
          Issue.record("small routed allocation")
          return
        }
        let smallCharge = table.charged(job: 9)
        let smallBackingLarge = table.usesLargeStorage(small)
        let smallHasLargeGuards = large.guardsValidate(small)
        #expect(smallCharge == 32)
        #expect(smallBackingLarge == false)
        #expect(!smallHasLargeGuards)
        for i in 0..<10 { small.storeBytes(of: UInt8(70 + i), toByteOffset: i, as: UInt8.self) }
        guard let grown = table.reallocate(
          small, size: 65537, alignment: 4096, heap: &heap, cpu: 0, cache: &cache, large: &large,
          context: .anyContext)
        else {
          Issue.record("grow across large boundary")
          return
        }
        let grownCharge = table.charged(job: 9)
        let grownBackingLarge = table.usesLargeStorage(grown)
        let grownHasLargeGuards = large.guardsValidate(grown)
        #expect(grownCharge == 77824)
        #expect(grownBackingLarge == true)
        #expect(grownHasLargeGuards)
        for i in 0..<10 {
          #expect(grown.load(fromByteOffset: i, as: UInt8.self) == UInt8(70 + i))
        }
        for i in 10..<64 {
          #expect(grown.load(fromByteOffset: i, as: UInt8.self) == 0)
        }
        guard let shrunk = table.reallocate(
          grown, size: 32, alignment: 8, heap: &heap, cpu: 0, cache: &cache, large: &large, context: .anyContext)
        else {
          Issue.record("shrink across large boundary")
          return
        }
        let shrunkCharge = table.charged(job: 9)
        let shrunkBackingLarge = table.usesLargeStorage(shrunk)
        #expect(shrunkCharge == 32)
        #expect(shrunkBackingLarge == false)
        for i in 0..<10 {
          #expect(shrunk.load(fromByteOffset: i, as: UInt8.self) == UInt8(70 + i))
        }
        let shrunkFreed = table.free(shrunk, heap: &heap, large: &large)
        let chargeAfterSmallFree = table.charged(job: 9)
        #expect(shrunkFreed)
        #expect(chargeAfterSmallFree == 0)

        guard let counted = table.allocateCounted(
          size: 65537, alignment: 4096, descriptor: 101, typeID: 77, job: 9,
          heap: &heap, cpu: 0, cache: &cache, large: &large, context: .anyContext)
        else {
          Issue.record("counted large allocation")
          return
        }
        let countedCharge = table.charged(job: 9)
        let countedBackingLarge = table.usesLargeStorage(counted)
        let countedRetained = table.retain(counted)
        #expect(countedCharge == 77824)
        #expect(countedBackingLarge == true)
        #expect(countedRetained)
        var destroyed = 0
        let firstRelease = table.release(counted, heap: &heap, large: &large, destroy: { _ in destroyed += 1 })
        let finalRelease = table.release(counted, heap: &heap, large: &large, destroy: { _ in destroyed += 1 })
        let staleRelease = table.release(counted, heap: &heap, large: &large)
        #expect(firstRelease == .alive)
        #expect(finalRelease == .destroyed)
        #expect(destroyed == 1)
        let chargeAfterLargeRelease = table.charged(job: 9)
        #expect(staleRelease == .invalid)
        #expect(chargeAfterLargeRelease == 0)
        }
      }
    }
  }
}

@Test func largeMteAllocationsAreTaggedAndRetagged() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 160 * 1024, alignment: 4096)
  defer { memory.deallocate() }
  var slotStorage = [LargeAllocationSlot](repeating: LargeAllocationSlot(), count: 1)
  slotStorage.withUnsafeMutableBufferPointer { slots in
    let raw = UnsafeMutableRawBufferPointer(start: memory, count: 160 * 1024)
    let draws: [UInt8] = [4, 6]
    var index = 0
    guard var large = LargeObjectAllocator(
      memory: raw, slots: slots, pageSize: 4096, policy: .synchronousMTE,
      randomTag: {
        defer { index += 1 }
        return draws[min(index, draws.count - 1)]
      }, storeTag: { _, _, _ in })
    else {
      Issue.record("tagged large allocator setup")
      return
    }
    guard let first = large.allocate(size: 65537, alignment: 4096, typeID: 91) else {
      Issue.record("tagged large allocation")
      return
    }
    #expect(HeapTags.tagOf(UInt(bitPattern: first)) == 4)
    let validGuard = large.guardsValidate(first)
    let firstFree = large.free(first)
    let repeatedFree = large.free(first)
    #expect(validGuard && firstFree && !repeatedFree)
    guard let second = large.allocate(size: 65537, alignment: 4096, typeID: 91) else {
      Issue.record("tagged large reuse")
      return
    }
    #expect(HeapTags.untag(UInt(bitPattern: second)) == HeapTags.untag(UInt(bitPattern: first)))
    #expect(HeapTags.tagOf(UInt(bitPattern: second)) == 6)
    let staleFree = large.free(first)
    let currentFree = large.free(second)
    #expect(!staleFree && currentFree)
  }
}

