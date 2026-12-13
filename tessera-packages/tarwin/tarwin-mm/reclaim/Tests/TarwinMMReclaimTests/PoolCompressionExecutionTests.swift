import TarwinMM
import TarwinMMReclaim
import Testing

// Pool-wide compression execution over a real object space and live
// compressed segments. The fixtures write compressible pages, age them cold
// and let the batch place them through the directory, so segment choice is
// exact evidence rather than a restated constant. Every segment's shards are
// one machine page: a compressed segment accepts frames of its shard size,
// so a larger pool segment is the multi-shard form over 4096-byte shards.

private let poolCompressibleFill: UInt8 = 0x47

private func makeColdCompressibleObjects(
  space: borrowing MemoryObjectSpace, count: Int, input: UnsafeRawBufferPointer
) -> [MemoryObjectHandle]? {
  var handles = [MemoryObjectHandle]()
  for _ in 0..<count {
    guard let object = space.create(kind: .anonymous, pages: 1) else { return nil }
    guard space.write(object, offset: 0, from: input) else { return nil }
    handles.append(object)
  }
  for _ in 0..<5 { executeResidentAgingEpoch(space: space) }
  return handles
}

private func makeBatchInput(_ memory: UnsafeMutablePointer<UInt8>) -> UnsafeRawBufferPointer {
  for i in 0..<4096 { memory[i] = i % 512 == 0 ? UInt8(i / 512) : poolCompressibleFill }
  return UnsafeRawBufferPointer(start: memory, count: 4096)
}

/// Best-fit placement across the pool: the first store lands in the smaller
/// adequate segment, later stores migrate to the larger one as the smaller
/// segment's free space drops below the worst-case frame bound, and the
/// directory's absolute per-segment accounting exactly matches the segments.
@Test func poolCompressionBatchPlacesBestFitAcrossSegmentsAndPublishesAccounting() {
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

        // The untagged frame bound is 4096. Segment A is one shard of
        // exactly one bound; segment B is the four-shard form.
        var poolBytesA = [UInt8](repeating: 0, count: 4096)
        var poolBytesB = [UInt8](repeating: 0, count: 4 * 4096)
        var slotsA = [CompressedSlot](repeating: CompressedSlot(), count: 8)
        var slotsB = [CompressedSlot](repeating: CompressedSlot(), count: 4 * 64)
        var shardRecordsB = [CompressedSegmentShard](
          repeating: CompressedSegmentShard(), count: 4)
        var shardPositionsB = [Int](repeating: 0, count: 4)
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 2)
        poolBytesA.withUnsafeMutableBufferPointer { storageA in
          poolBytesB.withUnsafeMutableBufferPointer { storageB in
            slotsA.withUnsafeMutableBufferPointer { slotBufferA in
              slotsB.withUnsafeMutableBufferPointer { slotBufferB in
                shardRecordsB.withUnsafeMutableBufferPointer { shardBufferB in
                  shardPositionsB.withUnsafeMutableBufferPointer { positionsB in
                    directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                      guard var poolA = CompressedSegment(
                        identity: 1601, storage: storageA, slots: slotBufferA),
                        var poolB = CompressedSegment(
                          identity: 1602, storage: storageB, slots: slotBufferB,
                          shards: shardBufferB, shardPositions: positionsB)
                      else { Issue.record("pool"); return }
                      var directory = CompressedPoolDirectory(records: directoryBuffer)
                      guard let indexA = directory.register(capacity: 4096),
                        let indexB = directory.register(capacity: 4 * 4096)
                      else { Issue.record("register"); return }

                      let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                      let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
                      defer {
                        inputMemory.deallocate()
                        scratchMemory.deallocate()
                      }
                      let input = makeBatchInput(inputMemory)
                      let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
                      guard makeColdCompressibleObjects(space: space, count: 3, input: input) != nil
                      else { Issue.record("objects"); return }

                      var revokedPages = 0
                      var table = ReclaimTestTable()
                      let report = executePoolCompressionBatch(
                        space: space, directory: &directory,
                        coldThreshold: machineColdnessThresholds().cold,
                        blocks: compressionBatchExecutionLimit(), frameScratch: scratch,
                        table: &table,
                        withPoolSegment: { index, body in
                          if index == indexA { body(&poolA); return true }
                          if index == indexB { body(&poolB); return true }
                          return false
                        },
                        revokeTranslations: { _, range in
                          if range.count == 1 { revokedPages += 1 }
                          return true
                        })

                      #expect(report.attempted == 3)
                      #expect(report.compressed == 3)
                      #expect(report.failed == 0)
                      #expect(report.exhaustedCandidates)
                      #expect(!report.poolCapacityExhausted)
                      #expect(revokedPages == 3)
                      #expect(report.segmentsStored == 2)
                      #expect(report.overflowStores == 0)
                      // Best-fit evidence: the first page packed into the
                      // small adequate segment; once its free space fell
                      // below the worst-case bound the rest went to the
                      // large one.
                      let observedNoncopyable121 = directory.record(indexA)?.pageCount == 1
                      #expect(observedNoncopyable121)
                      let observedNoncopyable122 = directory.record(indexB)?.pageCount == 2
                      #expect(observedNoncopyable122)
                      // Absolute accounting exactly matches segment reality.
                      let observedNoncopyable124 = directory.record(indexA)?.liveBytes == UInt32(poolA.usedBytes)
                      #expect(observedNoncopyable124)
                      let observedNoncopyable125 = directory.record(indexB)?.liveBytes == UInt32(poolB.usedBytes)
                      #expect(observedNoncopyable125)
                      let observedNoncopyable126 = directory.totalPages == 3
                      #expect(observedNoncopyable126)
                      #expect(
                        directory.totalLiveBytes
                          == UInt64(poolA.usedBytes) + UInt64(poolB.usedBytes))
                      #expect(memoryIndex.compressionCandidateCount == 0)
                      #expect(
                        poolCompressionBatchWorkRemains(
                          report, budget: compressionBatchExecutionLimit()) == false)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

/// Overflow fallback: once every segment's free space sits below the
/// worst-case frame bound, best-fit can prove nothing, and the store lands
/// in the fullest-free active segment instead.
@Test func poolCompressionBatchFallsBackToOverflowSegmentBelowWorstCaseBound() {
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

        var poolBytesA = [UInt8](repeating: 0, count: 4096)
        var poolBytesB = [UInt8](repeating: 0, count: 4096)
        var slotsA = [CompressedSlot](repeating: CompressedSlot(), count: 8)
        var slotsB = [CompressedSlot](repeating: CompressedSlot(), count: 8)
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 2)
        poolBytesA.withUnsafeMutableBufferPointer { storageA in
          poolBytesB.withUnsafeMutableBufferPointer { storageB in
            slotsA.withUnsafeMutableBufferPointer { slotBufferA in
              slotsB.withUnsafeMutableBufferPointer { slotBufferB in
                directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                  guard var poolA = CompressedSegment(
                    identity: 1603, storage: storageA, slots: slotBufferA),
                    var poolB = CompressedSegment(
                      identity: 1604, storage: storageB, slots: slotBufferB)
                  else { Issue.record("pool"); return }
                  var directory = CompressedPoolDirectory(records: directoryBuffer)
                  guard let indexA = directory.register(capacity: 4096),
                    let indexB = directory.register(capacity: 4096)
                  else { Issue.record("register"); return }

                  let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                  let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
                  defer {
                    inputMemory.deallocate()
                    scratchMemory.deallocate()
                  }
                  for i in 0..<4096 { inputMemory[i] = poolCompressibleFill }
                  let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
                  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
                  let untaggedScratch = UnsafeMutableBufferPointer(
                    start: scratchMemory, count: 4096)

                  // Prefill: compressible objects stored directly. Any store
                  // at all drops free space below the 4096-byte worst-case
                  // bound, so best-fit can prove neither segment adequate
                  // afterwards. A receives two blocks so B is fuller-free.
                  var table = ReclaimTestTable()
                  guard let handles = makeColdCompressibleObjects(space: space, count: 4, input: input)
                  else { Issue.record("objects"); return }
                  #expect(
                    space.compressPage(
                      handles[0], page: 0, tagged: false, scratch: untaggedScratch,
                      pool: &poolA, table: &table))
                  #expect(
                    space.compressPage(
                      handles[1], page: 0, tagged: false, scratch: untaggedScratch,
                      pool: &poolA, table: &table))
                  #expect(
                    space.compressPage(
                      handles[2], page: 0, tagged: false, scratch: untaggedScratch,
                      pool: &poolB, table: &table))
                  directory.noteStored(
                    indexA, liveBytes: UInt32(poolA.usedBytes),
                    pageCount: compressedSegmentPageCount(poolA))
                  directory.noteStored(
                    indexB, liveBytes: UInt32(poolB.usedBytes),
                    pageCount: compressedSegmentPageCount(poolB))
                  let observedNoncopyable223 = directory.pickStoreSegment(pageBytes: 4096) == nil
                  #expect(observedNoncopyable223)
                  let observedNoncopyable224 = directory.pickOverflowStoreSegment() == indexB
                  #expect(observedNoncopyable224)

                  let report = executePoolCompressionBatch(
                    space: space, directory: &directory,
                    coldThreshold: machineColdnessThresholds().cold,
                    blocks: compressionBatchExecutionLimit(), frameScratch: scratch,
                    table: &table,
                    withPoolSegment: { index, body in
                      if index == indexA { body(&poolA); return true }
                      if index == indexB { body(&poolB); return true }
                      return false
                    },
                    revokeTranslations: { _, _ in true })

                  #expect(report.compressed == 1)
                  #expect(report.failed == 0)
                  #expect(report.overflowStores == 1)
                  #expect(!report.poolCapacityExhausted)
                  // The fullest-free segment received the page.
                  let observedNoncopyable243 = directory.record(indexB)?.pageCount == 2
                  #expect(observedNoncopyable243)
                  let observedNoncopyable244 = directory.record(indexA)?.pageCount == 2
                  #expect(observedNoncopyable244)
                  let observedNoncopyable245 = directory.record(indexB)?.liveBytes == UInt32(poolB.usedBytes)
                  #expect(observedNoncopyable245)
                }
              }
            }
          }
        }
      }
    }
  }
}

/// Pool-capacity exhaustion is not a candidate failure: with no segment in
/// the pool at all, the batch ends before revocation, the page stays
/// resident and indexed, and nothing is charged against it.
@Test func poolCompressionBatchReportsCapacityExhaustedWithoutConsumingCandidate() {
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
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 2)
        directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
          var directory = CompressedPoolDirectory(records: directoryBuffer)
          // No segment is ever registered: the pool holds nothing.
          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
          let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
          defer {
            inputMemory.deallocate()
            scratchMemory.deallocate()
          }
          for i in 0..<4096 { inputMemory[i] = poolCompressibleFill }
          let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          guard let handles = makeColdCompressibleObjects(space: space, count: 1, input: input),
            let object = handles.first
          else { Issue.record("objects"); return }

          var revocations = 0
          var table = ReclaimTestTable()
          let report = executePoolCompressionBatch(
            space: space, directory: &directory,
            coldThreshold: machineColdnessThresholds().cold,
            blocks: compressionBatchExecutionLimit(), frameScratch: scratch,
            table: &table,
            withPoolSegment: { _, _ in false },
            revokeTranslations: { _, _ in
              revocations += 1
              return true
            })

          #expect(report.attempted == 0)
          #expect(report.compressed == 0)
          #expect(report.failed == 0)
          #expect(report.poolCapacityExhausted)
          #expect(!report.exhaustedCandidates)
          #expect(revocations == 0)
          #expect(space.pageCompressed(object, page: 0) != true)
          #expect(memoryIndex.compressionCandidateCount == 1)
          #expect(
            poolCompressionBatchWorkRemains(
              report, budget: compressionBatchExecutionLimit()) == false)
        }
      }
    }
  }
}

/// Revocation refusal keeps the single-segment discipline exactly: the batch
/// stops at the first refused candidate rather than reselecting it forever.
@Test func poolCompressionBatchStopsAtRevocationRefusal() {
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
        var poolBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 8)
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
        poolBytes.withUnsafeMutableBufferPointer { storage in
          compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
            directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
              guard var pool = CompressedSegment(
                identity: 1605, storage: storage, slots: slotBuffer)
              else { Issue.record("pool"); return }
              var directory = CompressedPoolDirectory(records: directoryBuffer)
              guard let segment = directory.register(capacity: 4096)
              else { Issue.record("register"); return }

              let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
              let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
              defer {
                inputMemory.deallocate()
                scratchMemory.deallocate()
              }
              for i in 0..<4096 { inputMemory[i] = poolCompressibleFill }
              let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
              let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
              guard let handles = makeColdCompressibleObjects(space: space, count: 1, input: input),
                let object = handles.first
              else { Issue.record("objects"); return }

              var table = ReclaimTestTable()
              let report = executePoolCompressionBatch(
                space: space, directory: &directory,
                coldThreshold: machineColdnessThresholds().cold,
                blocks: compressionBatchExecutionLimit(), frameScratch: scratch,
                table: &table,
                withPoolSegment: { index, body in
                  if index == segment { body(&pool); return true }
                  return false
                },
                revokeTranslations: { _, _ in false })

              #expect(report.attempted == 1)
              #expect(report.compressed == 0)
              #expect(report.failed == 1)
              #expect(!report.exhaustedCandidates)
              #expect(!report.poolCapacityExhausted)
              #expect(space.pageCompressed(object, page: 0) != true)
              let observedNoncopyable384 = directory.record(segment)?.pageCount == 0
              #expect(observedNoncopyable384)
            }
          }
        }
      }
    }
  }
}

/// A directory record naming a segment the composition does not hold is
/// composition-invariant evidence, never the candidate's failure.
@Test func poolCompressionBatchReportsMissingSegmentSeparatelyFromFailure() {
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
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
        directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
          var directory = CompressedPoolDirectory(records: directoryBuffer)
          guard directory.register(capacity: 4096) != nil
          else { Issue.record("register"); return }

          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
          let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
          defer {
            inputMemory.deallocate()
            scratchMemory.deallocate()
          }
          for i in 0..<4096 { inputMemory[i] = poolCompressibleFill }
          let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          guard let handles = makeColdCompressibleObjects(space: space, count: 1, input: input),
            let object = handles.first
          else { Issue.record("objects"); return }

          var table = ReclaimTestTable()
          let report = executePoolCompressionBatch(
            space: space, directory: &directory,
            coldThreshold: machineColdnessThresholds().cold,
            blocks: compressionBatchExecutionLimit(), frameScratch: scratch,
            table: &table,
            withPoolSegment: { _, _ in false },
            revokeTranslations: { _, _ in true })

          #expect(report.attempted == 1)
          #expect(report.compressed == 0)
          #expect(report.failed == 0)
          #expect(report.segmentMissing)
          #expect(!report.poolCapacityExhausted)
          #expect(space.pageCompressed(object, page: 0) != true)
          #expect(memoryIndex.compressionCandidateCount == 1)
          #expect(
            poolCompressionBatchWorkRemains(
              report, budget: compressionBatchExecutionLimit()) == false)
        }
      }
    }
  }
}
