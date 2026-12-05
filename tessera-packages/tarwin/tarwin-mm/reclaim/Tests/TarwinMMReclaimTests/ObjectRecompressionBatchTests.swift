import TarwinMM
import TarwinMMReclaim
import Testing

/// End-to-end owner-aware recompression: clone-shared and independently owned
/// cold LZ4 blocks are converted through object memory in one bounded batch.
/// Every owner remains compressed, now names zstd storage, and the replacement
/// inherits the source block's cold age rather than becoming hot maintenance
/// traffic.
@Test func objectRecompressionBatchConvertsCloneSharedAndIndependentOwners() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 3)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 3)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 3)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 3 * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 3 * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { Issue.record("space"); return }

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 8)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
              guard var pool = CompressedSegment(
                identity: 1601, storage: poolStorage, slots: compressedSlotBuffer)
              else { Issue.record("pool"); return }
              var ledger = SwapLedger(slots: swapSlotBuffer)
              guard let parent = space.create(kind: .anonymous, pages: 1),
                let independent = space.create(kind: .anonymous, pages: 1)
              else { Issue.record("create"); return }

              let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              defer {
                inputMemory.deallocate()
                scratchMemory.deallocate()
              }
              for i in 0..<4096 { inputMemory[i] = i % 512 == 0 ? UInt8(i / 512) : 0x62 }
              let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
              let parentWritten = space.write(parent, offset: 0, from: input)
              let independentWritten = space.write(independent, offset: 0, from: input)
              #expect(parentWritten)
              #expect(independentWritten)
              var table = ReclaimTestTable()
              let parentCompressed = space.compressPage(
                parent, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
              let independentCompressed = space.compressPage(
                independent, page: 0, tagged: false, scratch: scratch, pool: &pool,
                table: &table)
              #expect(parentCompressed)
              #expect(independentCompressed)
              guard let clone = space.clone(parent, compressedPool: &pool, swapLedger: &ledger)
              else { Issue.record("clone"); return }
              #expect(memoryIndex.compressedEntryCount == 3)
              for _ in 0..<6 { pool.ageCompressedBlocks() }

              var workspace = ZstdWorkspace()
              let report = executeObjectRecompressionBatch(
                space: space, pool: &pool,
                coldThreshold: machineColdnessThresholds().coldest,
                blocks: recompressionExecutionLimit(), scratch: scratch,
                table: &table, workspace: &workspace)

              // The clone-shared source contributes two owner conversions and
              // the independent source one. Every conversion is a real retarget;
              // no compressed owner is left pointing at reclaim-path LZ4 storage.
              #expect(report.attempted == 3)
              #expect(report.recompressed == 3)
              #expect(report.failed == 0)
              #expect(report.exhaustedCandidates)
              #expect(!objectRecompressionBatchWorkRemains(
                report, budget: recompressionExecutionLimit()))
              #expect(memoryIndex.compressedEntryCount == 3)
              for object in [parent, clone, independent] {
                guard let reference = space.compressedReference(object, page: 0)
                else { Issue.record("compressed reference"); return }
                let codec = pool.codec(reference)
                let age = pool.accessAge(reference) ?? 255
                #expect(codec == .zstdLevel1Background)
                #expect(age <= machineColdnessThresholds().coldest)
              }
              let candidateAfterBatch = space.zstdRecompressionCandidate(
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

/// A conversion refusal stops the batch. The failed owner is still compressed
/// in its original LZ4 block, and immediate repetition is not claimed as
/// useful work because owner-aware selection would return it again.
@Test func objectRecompressionBatchStopsAtFailedConversion() {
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
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { Issue.record("space"); return }

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            guard var pool = CompressedSegment(
              identity: 1602, storage: poolStorage, slots: compressedSlotBuffer)
            else { Issue.record("pool"); return }
            guard let object = space.create(kind: .anonymous, pages: 1)
            else { Issue.record("create"); return }
            var byte: UInt8 = 0x4d
            let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
            #expect(written)
            var table = ReclaimTestTable()
            var compressionScratchBytes = [UInt8](repeating: 0, count: 4096)
            let compressed = compressionScratchBytes.withUnsafeMutableBufferPointer { scratch in
              space.compressPage(
                object, page: 0, tagged: false, scratch: scratch,
                pool: &pool, table: &table)
            }
            #expect(compressed)
            guard let source = space.compressedReference(object, page: 0)
            else { Issue.record("source"); return }
            let sourceCodec = pool.codec(source)
            #expect(sourceCodec == .lz4Reclaim)
            for _ in 0..<6 { pool.ageCompressedBlocks() }

            var badScratch = [UInt8](repeating: 0, count: 32)
            var workspace = ZstdWorkspace()
            let report = badScratch.withUnsafeMutableBufferPointer { scratch in
              executeObjectRecompressionBatch(
                space: space, pool: &pool,
                coldThreshold: machineColdnessThresholds().coldest,
                blocks: recompressionExecutionLimit(), scratch: scratch,
                table: &table, workspace: &workspace)
            }

            #expect(report.attempted == 1)
            #expect(report.recompressed == 0)
            #expect(report.failed == 1)
            #expect(!report.exhaustedCandidates)
            #expect(!objectRecompressionBatchWorkRemains(
              report, budget: recompressionExecutionLimit()))
            guard let after = space.compressedReference(object, page: 0)
            else { Issue.record("after"); return }
            #expect(after == source)
            let afterCodec = pool.codec(after)
            #expect(afterCodec == .lz4Reclaim)
          }
        }
      }
    }
  }
}

@Test func objectRecompressionBatchWorkRemainsHonorsFailureAndTheClampedBudget() {
  var report = ObjectRecompressionBatchReport()
  report.attempted = recompressionExecutionLimit()
  report.recompressed = recompressionExecutionLimit()
  #expect(objectRecompressionBatchWorkRemains(report, budget: recompressionExecutionLimit()))
  #expect(objectRecompressionBatchWorkRemains(report, budget: recompressionExecutionLimit() + 1))
  report.exhaustedCandidates = true
  #expect(!objectRecompressionBatchWorkRemains(report, budget: recompressionExecutionLimit()))
  report.exhaustedCandidates = false
  report.failed = 1
  #expect(!objectRecompressionBatchWorkRemains(report, budget: recompressionExecutionLimit()))
}
