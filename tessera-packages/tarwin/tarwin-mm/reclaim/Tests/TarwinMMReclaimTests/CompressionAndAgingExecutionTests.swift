import TarwinMM
import TarwinMMReclaim
import Testing

/// End-to-end resident compression batching: cold resident pages are revoked,
/// compressed coldest-first, removed from the resident candidate class, and
/// the pool directory receives absolute segment accounting.
@Test func compressionBatchCompressesColdResidentPagesAndPublishesAccounting() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 2)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 2)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 2)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 2 * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 2 * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { Issue.record("space"); return }

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 64)
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
              guard var pool = CompressedSegment(
                identity: 1501, storage: poolStorage, slots: compressedSlotBuffer)
              else { Issue.record("pool"); return }
              var directory = CompressedPoolDirectory(records: directoryBuffer)
              guard let poolSegment = directory.register(capacity: 4096)
              else { Issue.record("register"); return }
              guard let first = space.create(kind: .anonymous, pages: 1),
                let second = space.create(kind: .anonymous, pages: 1)
              else { Issue.record("create"); return }

              let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
              defer {
                inputMemory.deallocate()
                scratchMemory.deallocate()
              }
              for i in 0..<4096 { inputMemory[i] = i % 512 == 0 ? UInt8(i / 512) : 0x43 }
              let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
              let firstWritten = space.write(first, offset: 0, from: input)
              let secondWritten = space.write(second, offset: 0, from: input)
              #expect(firstWritten)
              #expect(secondWritten)

              for _ in 0..<5 { executeResidentAgingEpoch(space: space) }
              var revokedPages = 0
              var table = ReclaimTestTable()
              let report = executeCompressionBatch(
                space: space, pool: &pool, poolSegment: poolSegment,
                directory: &directory,
                coldThreshold: machineColdnessThresholds().cold,
                blocks: compressionBatchExecutionLimit(), frameScratch: scratch,
                table: &table,
                revokeTranslations: { _, range in
                  if range.count == 1 { revokedPages += 1 }
                  return true
                })

              #expect(report.attempted == 2)
              #expect(report.compressed == 2)
              #expect(report.failed == 0)
              #expect(report.exhaustedCandidates)
              #expect(revokedPages == 2)
              let firstCompressed = space.pageCompressed(first, page: 0)
              let secondCompressed = space.pageCompressed(second, page: 0)
              #expect(firstCompressed == true)
              #expect(secondCompressed == true)
              #expect(memoryIndex.compressionCandidateCount == 0)
              let record = directory.record(poolSegment)
              #expect(record?.pageCount == 2)
              #expect(record?.liveBytes != 0)
              #expect(record?.liveBytes == UInt32(pool.usedBytes))
              #expect(compressionBatchWorkRemains(report, budget: compressionBatchExecutionLimit()) == false)
            }
          }
        }
      }
    }
  }
}

/// Compression failure stops the batch rather than reselecting the same
/// still-resident candidate forever. Here revocation refuses every page, so
/// no candidate is consumed and the directory remains empty.
@Test func compressionBatchStopsAtFailedCandidate() {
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
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 64)
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
              guard var pool = CompressedSegment(
                identity: 1502, storage: poolStorage, slots: compressedSlotBuffer)
              else { Issue.record("pool"); return }
              var directory = CompressedPoolDirectory(records: directoryBuffer)
              guard let poolSegment = directory.register(capacity: 4096),
                let object = space.create(kind: .anonymous, pages: 1)
              else { Issue.record("setup"); return }
              var byte: UInt8 = 0x55
              let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
              #expect(written)
              for _ in 0..<5 { executeResidentAgingEpoch(space: space) }
              var scratchBytes = [UInt8](repeating: 0, count: 4224)
              var table = ReclaimTestTable()
              let report = scratchBytes.withUnsafeMutableBufferPointer { scratch in
                executeCompressionBatch(
                  space: space, pool: &pool, poolSegment: poolSegment,
                  directory: &directory,
                  coldThreshold: machineColdnessThresholds().cold,
                  blocks: compressionBatchExecutionLimit(), frameScratch: scratch,
                  table: &table,
                  revokeTranslations: { _, _ in false })
              }
              #expect(report.attempted == 1)
              #expect(report.compressed == 0)
              #expect(report.failed == 1)
              #expect(!report.exhaustedCandidates)
              let stillResident = space.pageCompressed(object, page: 0)
              #expect(stillResident != true)
              let observedNoncopyable145 = directory.record(poolSegment)?.pageCount == 0
              #expect(observedNoncopyable145)
              #expect(compressionBatchWorkRemains(report, budget: compressionBatchExecutionLimit()) == false)
            }
          }
        }
      }
    }
  }
}

/// One aging epoch halves resident and compressed ages once, then publishes
/// the compressed segment's coldest-age summary into the pool directory.
@Test func agingEpochHalvesCompressedBlocksAndPublishesDirectoryColdness() {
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
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 64)
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
              guard var pool = CompressedSegment(
                identity: 1503, storage: poolStorage, slots: compressedSlotBuffer)
              else { Issue.record("pool"); return }
              var directory = CompressedPoolDirectory(records: directoryBuffer)
              guard let poolSegment = directory.register(capacity: 4096)
              else { Issue.record("register"); return }
              let frame = reclaimTestBuffer(4096, fill: 0x61)
              var table = ReclaimTestTable()
              guard pool.store(frame, tagged: false, table: &table) != nil
              else { Issue.record("store"); return }
              _ = noteCompressedSegmentAccounting(
                directory: &directory, segmentIndex: poolSegment, segment: pool)

              let first = executeAgingEpoch(
                space: space, segment: &pool, segmentIndex: poolSegment,
                directory: &directory)
              #expect(first.pageCount == 1)
              #expect(first.coldestAge == 127)
              let observedNoncopyable197 = directory.record(poolSegment)?.coldestAge == 127
              #expect(observedNoncopyable197)
              let second = executeAgingEpoch(
                space: space, segment: &pool, segmentIndex: poolSegment,
                directory: &directory)
              #expect(second.coldestAge == 63)
              let observedNoncopyable202 = directory.record(poolSegment)?.coldestAge == 63
              #expect(observedNoncopyable202)
            }
          }
        }
      }
    }
  }
}
