import TarwinMM
import Testing

@Test func compressedCandidateSelectionUsesExactBackingIndexAtScale() {
  let objectCount = 96
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: objectCount + 8)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: (objectCount + 8) * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: (objectCount + 8) * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else {
          Issue.record("space")
          return
        }

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 8)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
            guard var pool = CompressedSegment(identity: 151, storage: poolStorage, slots: slotBuffer)
            else {
              Issue.record("compressed pool")
              return
            }
            let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            defer { scratchMemory.deallocate() }
            let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
            var table = TestTable()

            // Populate a large resident, uncompressed working set. Candidate
            // selection must not scan it: without compressed backing there is
            // exactly nothing for swap or zstd recompression to inspect.
            var handles: [MemoryObjectHandle] = []
            for index in 0..<72 {
              guard let object = space.create(kind: .anonymous, pages: 1) else {
                Issue.record("create \(index)")
                return
              }
              var byte = UInt8(index & 0xff)
              let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
              #expect(written)
              handles.append(object)
            }
            #expect(memoryIndex.compressedEntryCount == 0)
            #expect(space.swapCandidate(pool: pool, coldThreshold: 255) == nil)
            #expect(memoryIndex.lastCompressedCandidateVisits == 0)
            #expect(space.zstdRecompressionCandidate(pool: pool, coldThreshold: 255) == nil)
            #expect(memoryIndex.lastCompressedCandidateVisits == 0)

            // Compress the first page. The candidate scan now inspects the one
            // exact compressed entry even though the uncompressed working set
            // remains two orders of magnitude larger.
            let compressed = space.compressPage(
              handles[0], page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
            #expect(compressed)
            #expect(memoryIndex.compressedEntryCount == 1)
            let swapCandidate = space.swapCandidate(pool: pool, coldThreshold: 255)
            #expect(swapCandidate?.handle == handles[0])
            #expect(swapCandidate?.page == 0)
            #expect(memoryIndex.lastCompressedCandidateVisits == 1)
            let recompressionCandidate = space.zstdRecompressionCandidate(
              pool: pool, coldThreshold: 255)
            #expect(recompressionCandidate?.handle == handles[0])
            #expect(memoryIndex.lastCompressedCandidateVisits == 1)

            // Copy-on-write clones explicitly retain a second compressed-block
            // reference in the same exact-block hash chain. A shared block is
            // not private, so the fixed pool candidate scan rejects it before
            // any owner lookup; zstd recompression still resolves one owner
            // with one exact hash probe.
            guard let clone = space.clone(handles[0], compressedPool: &pool) else {
              Issue.record("clone")
              return
            }
            #expect(memoryIndex.compressedEntryCount == 2)
            #expect(space.swapCandidate(pool: pool, coldThreshold: 255) == nil)
            #expect(memoryIndex.lastCompressedCandidateVisits == 0)
            #expect(space.zstdRecompressionCandidate(pool: pool, coldThreshold: 255) != nil)
            #expect(memoryIndex.lastCompressedCandidateVisits == 1)

            // Write-through shared slices do not own another compressed-block
            // reference and therefore must not enlarge the candidate class.
            guard let shared = space.sliceShared(handles[0], offset: 0, count: 1) else {
              Issue.record("shared slice")
              return
            }
            #expect(memoryIndex.compressedEntryCount == 2)
            let sharedDestroyed = space.destroy(shared)
            #expect(sharedDestroyed)

            // Destroying the clone drops only its reference; the parent's
            // private compressed page becomes swap-eligible again.
            let cloneDestroyed = space.destroy(clone, compressedPool: &pool)
            #expect(cloneDestroyed)
            #expect(memoryIndex.compressedEntryCount == 1)
            #expect(space.swapCandidate(pool: pool, coldThreshold: 255)?.handle == handles[0])
            #expect(memoryIndex.lastCompressedCandidateVisits == 1)

            // Fault restoration unlinks the compressed class member. Once no
            // compressed backing remains, selection is again independent of
            // the number of resident objects and pages.
            let decompressed = space.decompressPage(handles[0], page: 0, scratch: scratch, pool: &pool)
            #expect(decompressed)
            #expect(memoryIndex.compressedEntryCount == 0)
            #expect(space.swapCandidate(pool: pool, coldThreshold: 255) == nil)
            #expect(memoryIndex.lastCompressedCandidateVisits == 0)
            #expect(space.zstdRecompressionCandidate(pool: pool, coldThreshold: 255) == nil)
            #expect(memoryIndex.lastCompressedCandidateVisits == 0)

            for object in handles {
              let destroyed = space.destroy(object, compressedPool: &pool)
              #expect(destroyed)
            }
          }
        }
      }
    }
  }
}

@Test func compressedIndexSurvivesDecommitAndObjectDestruction() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 4)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 8)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 8)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 8 * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 8 * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 2, pageSize: 4096)
        else {
          Issue.record("space")
          return
        }
        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 8)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
            guard var pool = CompressedSegment(identity: 152, storage: poolStorage, slots: slotBuffer)
            else {
              Issue.record("compressed pool")
              return
            }
            guard let object = space.create(kind: .anonymous, pages: 2) else {
              Issue.record("create")
              return
            }
            let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            defer { scratchMemory.deallocate() }
            let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
            var table = TestTable()
            var zero = UInt8(0)
            #expect(withUnsafeBytes(of: &zero) { space.write(object, offset: 0, from: $0) })
            #expect(withUnsafeBytes(of: &zero) { space.write(object, offset: 4096, from: $0) })
            let firstCompressed = space.compressPage(
              object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
            let secondCompressed = space.compressPage(
              object, page: 1, tagged: false, scratch: scratch, pool: &pool, table: &table)
            #expect(firstCompressed)
            #expect(secondCompressed)
            #expect(memoryIndex.compressedEntryCount == 2)

            // Decommitting one compressed page unlinks exactly that entry;
            // destroying the object unlinks the survivor. Neither path leaves
            // a stale compressed reference for candidate selection.
            let decommitted = space.decommit(object, pageRange: 0..<1, compressedPool: &pool)
            #expect(decommitted)
            #expect(memoryIndex.compressedEntryCount == 1)
            #expect(space.swapCandidate(pool: pool, coldThreshold: 255)?.page == 1)
            #expect(memoryIndex.lastCompressedCandidateVisits == 1)
            let objectDestroyed = space.destroy(object, compressedPool: &pool)
            #expect(objectDestroyed)
            #expect(memoryIndex.compressedEntryCount == 0)
            #expect(space.swapCandidate(pool: pool, coldThreshold: 255) == nil)
            #expect(memoryIndex.lastCompressedCandidateVisits == 0)
          }
        }
      }
    }
  }
}

@Test func residentCompressionCandidateSelectionUsesAgeIndexAtScale() {
  let objectCount = 96
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: objectCount + 8)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: (objectCount + 8) * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: (objectCount + 8) * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else {
          Issue.record("space")
          return
        }

        // Most object records are live but empty holes. They are unrelated to
        // resident compression and must never be visited by candidate search.
        var handles: [MemoryObjectHandle] = []
        for index in 0..<72 {
          guard let object = space.create(kind: .anonymous, pages: 1) else {
            Issue.record("create \(index)")
            return
          }
          handles.append(object)
        }
        #expect(memoryIndex.compressionCandidateCount == 0)
        #expect(space.compressionCandidate(coldThreshold: 255) == nil)
        #expect(memoryIndex.lastCompressionCandidateVisits == 0)

        var byte = UInt8(0x42)
        #expect(withUnsafeBytes(of: &byte) { space.write(handles[0], offset: 0, from: $0) })
        #expect(memoryIndex.compressionCandidateCount == 1)
        #expect(memoryIndex.residentAgeCount == 1)
        #expect(space.compressionCandidate(coldThreshold: 255)?.handle == handles[0])
        #expect(memoryIndex.lastCompressionCandidateVisits == 1)

        // Copy-on-write sharing removes exactly the shared frame from the
        // candidate class; dropping the clone restores it without scanning
        // the 71 unrelated empty objects.
        guard let clone = space.clone(handles[0]) else {
          Issue.record("clone")
          return
        }
        #expect(memoryIndex.compressionCandidateCount == 0)
        #expect(space.compressionCandidate(coldThreshold: 255) == nil)
        #expect(memoryIndex.lastCompressionCandidateVisits == 0)
        let cloneDestroyed = space.destroy(clone)
        #expect(cloneDestroyed)
        #expect(memoryIndex.compressionCandidateCount == 1)
        #expect(space.compressionCandidate(coldThreshold: 255)?.handle == handles[0])
        #expect(memoryIndex.lastCompressionCandidateVisits == 1)

        // DMA wiring and unwiring move the same sole backing entry out of and
        // back into its age bucket in constant time.
        let pinned = space.pin(handles[0], pageRange: 0..<1)
        #expect(pinned)
        #expect(memoryIndex.compressionCandidateCount == 0)
        #expect(space.compressionCandidate(coldThreshold: 255) == nil)
        let unpinned = space.unpin(handles[0], pageRange: 0..<1)
        #expect(unpinned)
        #expect(memoryIndex.compressionCandidateCount == 1)

        // Aging moves the linked entry through the fixed UInt8 age domain.
        // Eight epochs cool 255 exactly to zero; access returns it to 255.
        for _ in 0..<8 { space.ageResidentPages() }
        // 104 page slots are provisioned here, but only the one resident
        // frame is in the aging index. Every epoch must visit exactly it.
        #expect(memoryIndex.lastResidentAgeVisits == 1)
        #expect(memoryIndex.residentAgeCount == 1)
        #expect(memoryIndex.compressionCandidateCount == 1)
        #expect(space.compressionCandidate(coldThreshold: 0)?.handle == handles[0])
        #expect(memoryIndex.lastCompressionCandidateVisits == 1)
        let accessNoted = space.noteAccess(handles[0], page: 0)
        #expect(accessNoted)
        #expect(space.compressionCandidate(coldThreshold: 0) == nil)
        #expect(memoryIndex.lastCompressionCandidateVisits == 0)

        for object in handles {
          let objectDestroyed = space.destroy(object)
          #expect(objectDestroyed)
        }
        #expect(memoryIndex.compressionCandidateCount == 0)
        #expect(memoryIndex.residentAgeCount == 0)
      }
    }
  }
}

@Test func memoryObjectsUseMultiShardCompressedPoolBeyondOneShard() {
  let objectCount = 76
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: objectCount + 8)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: (objectCount + 8) * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: (objectCount + 8) * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else {
          Issue.record("space")
          return
        }

        var compressedBytes = [UInt8](repeating: 0, count: 2 * 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 128)
        var compressedShards = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: 2)
        var compressedPositions = [Int](repeating: 0, count: 2)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
            compressedShards.withUnsafeMutableBufferPointer { shardBuffer in
              compressedPositions.withUnsafeMutableBufferPointer { positionBuffer in
                guard var pool = CompressedSegment(
                  identity: 153, storage: poolStorage, slots: slotBuffer,
                  shards: shardBuffer, shardPositions: positionBuffer)
                else {
                  Issue.record("compressed pool")
                  return
                }
                let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                defer { scratchMemory.deallocate() }
                let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
                var table = TestTable()

                // A one-shard pool cannot represent the 65th compressed block
                // even when bytes remain because its fixed slot array is full.
                // Object compression must therefore cross the shard boundary
                // without changing memory-object ownership or lookup behavior.
                var handles: [MemoryObjectHandle] = []
                for index in 0..<70 {
                  guard let object = space.create(kind: .anonymous, pages: 1) else {
                    Issue.record("create \(index)")
                    return
                  }
                  var byte = UInt8(index & 0xff)
                  #expect(withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) })
                  let compressed = space.compressPage(
                    object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
                  #expect(compressed)
                  handles.append(object)
                }
                #expect(memoryIndex.compressedEntryCount == 70)
                #expect(pool.swapCandidate(coldThreshold: 255) != nil)
                #expect(pool.swapCandidateSelectionProbes(coldThreshold: 255) == 1)
                let candidate = space.swapCandidate(pool: pool, coldThreshold: 255)
                #expect(candidate != nil)
                #expect(memoryIndex.lastCompressedCandidateVisits == 1)

                // A composition-wide swap-output failure must stay a bounded
                // pressure step even with more live compressed blocks than
                // the original one-shard slot array could hold. Exact owner
                // lookup normally uses one hash probe per cursor candidate.
                var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
                let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
                let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
                defer {
                  keyMemory.deallocate()
                  nonceMemory.deallocate()
                }
                for index in 0..<32 { keyMemory[index] = UInt8(index &* 5 &+ 1) }
                let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
                guard let swapKey = BootSwapKey(key: keyBuffer) else {
                  Issue.record("swap key")
                  return
                }
                let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
                let emptySwapOutput = UnsafeMutableBufferPointer<UInt8>(start: nil, count: 0)
                swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
                  var ledger = SwapLedger(slots: swapSlotBuffer)
                  let failed = space.reclaimStep(
                    compressedPool: &pool, ledger: &ledger, key: swapKey,
                    device: .laptop, coldThreshold: 255,
                    frameScratch: scratch, compressedScratch: scratch,
                    swapOutput: { _ in emptySwapOutput }, nonceScratch: nonceScratch,
                    table: &table)
                  #expect(failed == .exhausted)
                  #expect(memoryIndex.lastCompressedCandidateAttempts <= 64)
                }

                for object in handles {
                  let destroyed = space.destroy(object, compressedPool: &pool)
                  #expect(destroyed)
                }
                #expect(memoryIndex.compressedEntryCount == 0)
                #expect(pool.usedBytes == 0)
              }
            }
          }
        }
      }
    }
  }
}
