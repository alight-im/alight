import TarwinMM
import TarwinMMReclaim
import Testing

/// End-to-end owner-aware batching: a clone-shared compressed block and an
/// independently owned compressed block both become swap-backed in one bounded
/// pass, with every owner retargeted and no compressed references left.
@Test func objectSwapBatchMigratesCloneSharedAndIndependentOwnersAtomically() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 4)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 4)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4 * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { Issue.record("space"); return }

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 1401, storage: poolStorage, slots: compressedSlotBuffer)
              else { Issue.record("pool"); return }
              var ledger = SwapLedger(slots: swapSlotBuffer)
              guard let parent = space.create(kind: .anonymous, pages: 1),
                let independent = space.create(kind: .anonymous, pages: 1)
              else { Issue.record("create"); return }

              let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
              let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
              defer {
                inputMemory.deallocate()
                scratchMemory.deallocate()
                keyMemory.deallocate()
                nonceMemory.deallocate()
              }
              for i in 0..<4096 { inputMemory[i] = i % 128 < 100 ? 0x5d : UInt8(i % 241) }
              for i in 0..<32 { keyMemory[i] = UInt8(i &+ 3) }
              let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
              let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
              let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
              guard let key = BootSwapKey(key: keyBuffer) else { Issue.record("key"); return }

              let parentWritten = space.write(parent, offset: 0, from: input)
              let independentWritten = space.write(independent, offset: 0, from: input)
              #expect(parentWritten)
              #expect(independentWritten)
              var table = ReclaimTestTable()
              let parentCompressed = space.compressPage(
                parent, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
              let independentCompressed = space.compressPage(
                independent, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
              #expect(parentCompressed)
              #expect(independentCompressed)
              guard let clone = space.clone(parent, compressedPool: &pool, swapLedger: &ledger)
              else { Issue.record("clone"); return }
              #expect(memoryIndex.compressedEntryCount == 3)
              for _ in 0..<6 { pool.ageCompressedBlocks() }

              guard let geometry = SwapFileGeometry(stride: 4096, slots: 2, ceiling: 2)
              else { Issue.record("geometry"); return }
              var image = [UInt8](repeating: 0, count: 8192)
              let report = image.withUnsafeMutableBufferPointer { imageBuffer in
                executeObjectSwapBatch(
                  space: space, pool: &pool,
                  coldThreshold: machineColdnessThresholds().coldest,
                  blocks: swapBatchExecutionLimit(), ledger: &ledger, key: key,
                  compressedScratch: scratch,
                  swapOutput: { slot in
                    swapSlotWriteWindow(
                      backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                  }, nonceScratch: nonceScratch)
              }

              #expect(report.attempted == 2)
              #expect(report.swapped == 2)
              #expect(report.failed == 0)
              #expect(report.exhaustedCandidates == true)
              #expect(objectSwapBatchWorkRemains(report, budget: swapBatchExecutionLimit()) == false)
              // The clone-shared block counts as one compressed block but two
              // object owners. Both, and the independent object, must name a
              // swap slot when the batch ends.
              #expect(memoryIndex.compressedEntryCount == 0)
              let parentSwapped = space.pageSwapped(parent, page: 0)
              let cloneSwapped = space.pageSwapped(clone, page: 0)
              let independentSwapped = space.pageSwapped(independent, page: 0)
              #expect(parentSwapped == true)
              #expect(cloneSwapped == true)
              #expect(independentSwapped == true)
              let candidateAfterBatch = space.swapCandidate(
                pool: pool, coldThreshold: machineColdnessThresholds().coldest)
              #expect(candidateAfterBatch == nil)

              let parentDestroyed = space.destroy(parent, compressedPool: &pool, swapLedger: &ledger)
              let cloneDestroyed = space.destroy(clone, compressedPool: &pool, swapLedger: &ledger)
              let independentDestroyed = space.destroy(independent, compressedPool: &pool, swapLedger: &ledger)
              #expect(parentDestroyed)
              #expect(cloneDestroyed)
              #expect(independentDestroyed)
            }
          }
        }
      }
    }
  }
}

@Test func objectSwapBatchWorkRemainsHonorsFailureAndTheClampedBudget() {
  var report = ObjectSwapBatchReport()
  report.attempted = swapBatchExecutionLimit()
  report.swapped = swapBatchExecutionLimit()
  #expect(objectSwapBatchWorkRemains(report, budget: swapBatchExecutionLimit()) == true)
  #expect(objectSwapBatchWorkRemains(report, budget: swapBatchExecutionLimit() + 1) == true)
  report.exhaustedCandidates = true
  #expect(objectSwapBatchWorkRemains(report, budget: swapBatchExecutionLimit()) == false)
  report.exhaustedCandidates = false
  report.failed = 1
  #expect(objectSwapBatchWorkRemains(report, budget: swapBatchExecutionLimit()) == false)
}
