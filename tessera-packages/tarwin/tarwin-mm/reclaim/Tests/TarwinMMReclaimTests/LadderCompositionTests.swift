import TarwinMM
import TarwinMMReclaim
import Testing

// The reclamation ladder over real memory-owner mechanisms. The planner,
// executor and pass ordering are proven against synthetic ports elsewhere;
// this suite composes one pass with a real memory object space, a real
// compressed pool and the real compression rung, so the exact availability
// counts, deficit arithmetic and free-memory measurement are checked against
// memory that actually moves.

private func ladderCompressibleInput(_ memory: UnsafeMutablePointer<UInt8>) -> UnsafeRawBufferPointer {
  for i in 0..<4096 { memory[i] = i % 512 == 0 ? UInt8(i / 512) : 0x51 }
  return UnsafeRawBufferPointer(start: memory, count: 4096)
}

/// A critical pass over forty cold compressible pages: the availability the
/// compress rung reports is the memory owner's exact constant-time count,
/// the plan assigns no more than the deficit to the target, the bounded rung
/// produces exactly the assignment, and free memory measured afterwards is
/// the frames compression genuinely released.
@Test func reclaimPassCompressesExactlyTheDeficitOverRealMemory() {
  let objectCount = 40
  let frameCount = 64
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: frameCount)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: frameCount * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: frameCount * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { Issue.record("space"); return }

        var poolBytes = [UInt8](repeating: 0, count: 4 * 4096)
        var slots = [CompressedSlot](repeating: CompressedSlot(), count: 4 * 64)
        var shardRecords = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: 4)
        var shardPositions = [Int](repeating: 0, count: 4)
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
        poolBytes.withUnsafeMutableBufferPointer { storage in
          slots.withUnsafeMutableBufferPointer { slotBuffer in
            shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
              shardPositions.withUnsafeMutableBufferPointer { positions in
                directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                  guard var pool = CompressedSegment(
                    identity: 4401, storage: storage, slots: slotBuffer,
                    shards: shardBuffer, shardPositions: positions)
                  else { Issue.record("pool"); return }
                  var directory = CompressedPoolDirectory(records: directoryBuffer)
                  guard let poolIndex = directory.register(capacity: 4 * 4096)
                  else { Issue.record("register"); return }

                  let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                  let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
                  defer {
                    inputMemory.deallocate()
                    scratchMemory.deallocate()
                  }
                  let input = ladderCompressibleInput(inputMemory)
                  for _ in 0..<objectCount {
                    guard let object = space.create(kind: .anonymous, pages: 1),
                      space.write(object, offset: 0, from: input)
                    else { Issue.record("populate"); return }
                  }
                  for _ in 0..<5 { executeResidentAgingEpoch(space: space) }

                  // Forty resident pages of sixty-four frames leaves
                  // twenty-four free: exactly the critical watermark. The
                  // pass owes the deficit to the fifty-six-page target and
                  // no more, however many candidates exist.
                  #expect(space.freeOrdinaryPages() == frameCount - objectCount)
                  #expect(space.compressionReclaimCandidateCount() == objectCount)
                  guard let marks = ReclaimWatermarks(critical: 24, warning: 32, target: 56)
                  else { Issue.record("watermarks"); return }

                  var clock = AgingClock()
                  var table = ReclaimTestTable()
                  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
                  let cold = machineColdnessThresholds().cold
                  let report = executeReclaimPass(
                    clock: &clock,
                    freePages: UInt64(frameCount - objectCount),
                    watermarks: marks,
                    availability: {
                      ReclaimAvailability(
                        purgeVolatile: RungState(candidates: 0),
                        evictCleanFile: RungState(candidates: 0),
                        compressAnonymous: RungState(
                          candidates: UInt64(space.compressionReclaimCandidateCount())),
                        swapCompressed: RungState(candidates: 0),
                        swapEnabled: false)
                    },
                    runAgingEpoch: { executeResidentAgingEpoch(space: space) },
                    measureFreePages: { UInt64(space.freeOrdinaryPages()) },
                    step: { rung, owed in
                      guard rung == .compressAnonymous else { return 0 }
                      let rungReport = executePoolCompressionRung(
                        space: space, directory: &directory, coldThreshold: cold,
                        pages: owed, frameScratch: scratch, table: &table,
                        withPoolSegment: { index, body in
                          guard index == poolIndex else { return false }
                          body(&pool)
                          return true
                        },
                        revokeTranslations: { _, _ in true })
                      return rungReport.compressed
                    })

                  // The deficit to target is thirty-two pages; forty cold
                  // candidates were available, so the assignment is the
                  // deficit, never the whole candidate class.
                  #expect(report.plan.goal == 32)
                  #expect(report.plan.count == 1)
                  #expect(report.plan.assignment(0) == RungAssignment(rung: .compressAnonymous, pages: 32))
                  #expect(report.outcome.compressed == 32)
                  #expect(report.outcome.produced == 32)
                  // Every compressed page released exactly one frame: free
                  // memory measured through the real allocator reaches the
                  // target and the pass never escalates toward jetsam.
                  #expect(report.freePagesAfter == 56)
                  #expect(report.escalation == .keepReclaiming)
                  #expect(space.compressionReclaimCandidateCount() == objectCount - 32)
                  let observedNoncopyable129 = directory.totalPages == 32
                  #expect(observedNoncopyable129)
                  let observedNoncopyable130 = directory.record(poolIndex)?.pageCount == 32
                  #expect(observedNoncopyable130)
                }
              }
            }
          }
        }
      }
    }
  }
}

/// The other half of section 13.10 rule 3 over real memory: a pass whose
/// compress rung drains every candidate while incompressible memory holds
/// free memory below critical must refresh availability and escalate to
/// jetsam — killing a victim is correct exactly when the means of
/// reclamation are truly empty, and the compressed pages the pass produced
/// are real released frames, not accounting.
@Test func reclaimPassEscalatesOnlyWhenRealRungsAreDrained() {
  let compressibleObjects = 8
  let pinnedObjects = 30
  let objectCount = compressibleObjects + pinnedObjects
  let frameCount = 64
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: frameCount)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: frameCount * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: frameCount * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { Issue.record("space"); return }

        var poolBytes = [UInt8](repeating: 0, count: 4 * 4096)
        var slots = [CompressedSlot](repeating: CompressedSlot(), count: 4 * 64)
        var shardRecords = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: 4)
        var shardPositions = [Int](repeating: 0, count: 4)
        var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
        poolBytes.withUnsafeMutableBufferPointer { storage in
          slots.withUnsafeMutableBufferPointer { slotBuffer in
            shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
              shardPositions.withUnsafeMutableBufferPointer { positions in
                directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                  guard var pool = CompressedSegment(
                    identity: 4402, storage: storage, slots: slotBuffer,
                    shards: shardBuffer, shardPositions: positions)
                  else { Issue.record("pool"); return }
                  var directory = CompressedPoolDirectory(records: directoryBuffer)
                  guard let poolIndex = directory.register(capacity: 4 * 4096)
                  else { Issue.record("register"); return }

                  let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                  let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
                  defer {
                    inputMemory.deallocate()
                    scratchMemory.deallocate()
                  }
                  let input = ladderCompressibleInput(inputMemory)
                  for _ in 0..<compressibleObjects {
                    guard let object = space.create(kind: .anonymous, pages: 1),
                      space.write(object, offset: 0, from: input)
                    else { Issue.record("compressible populate"); return }
                  }
                  for _ in 0..<5 { executeResidentAgingEpoch(space: space) }
                  // Thirty pinned pages are memory the rungs can never
                  // produce: resident, occupied and ineligible for every
                  // mechanism.
                  for _ in 0..<pinnedObjects {
                    guard let object = space.create(kind: .anonymous, pages: 1),
                      space.write(object, offset: 0, from: input),
                      space.pin(object, pageRange: 0..<1)
                    else { Issue.record("pinned populate"); return }
                  }

                  let resident = compressibleObjects + pinnedObjects
                  let freeInitially = frameCount - resident
                  #expect(space.freeOrdinaryPages() == freeInitially)
                  #expect(space.compressionReclaimCandidateCount() == compressibleObjects)
                  guard let marks = ReclaimWatermarks(critical: 34, warning: 40, target: 56)
                  else { Issue.record("watermarks"); return }

                  var clock = AgingClock()
                  var table = ReclaimTestTable()
                  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
                  let cold = machineColdnessThresholds().cold
                  let report = executeReclaimPass(
                    clock: &clock,
                    freePages: UInt64(freeInitially),
                    watermarks: marks,
                    availability: {
                      ReclaimAvailability(
                        purgeVolatile: RungState(candidates: 0),
                        evictCleanFile: RungState(candidates: 0),
                        compressAnonymous: RungState(
                          candidates: UInt64(space.compressionReclaimCandidateCount())),
                        swapCompressed: RungState(candidates: 0),
                        swapEnabled: false)
                    },
                    runAgingEpoch: { executeResidentAgingEpoch(space: space) },
                    measureFreePages: { UInt64(space.freeOrdinaryPages()) },
                    step: { rung, owed in
                      guard rung == .compressAnonymous else { return 0 }
                      let rungReport = executePoolCompressionRung(
                        space: space, directory: &directory, coldThreshold: cold,
                        pages: owed, frameScratch: scratch, table: &table,
                        withPoolSegment: { index, body in
                          guard index == poolIndex else { return false }
                          body(&pool)
                          return true
                        },
                        revokeTranslations: { _, _ in true })
                      return rungReport.compressed
                    })

                  // The pass owes thirty pages but only eight candidates
                  // exist: it compresses all eight, free memory stays below
                  // critical, and the refreshed availability proves the
                  // rungs empty, so the decision is jetsam — never earlier.
                  #expect(report.plan.goal == 30)
                  #expect(report.outcome.compressed == UInt64(compressibleObjects))
                  #expect(report.freePagesAfter == UInt64(freeInitially + compressibleObjects))
                  #expect(report.freePagesAfter == 34)
                  #expect(report.escalation == .escalateToJetsam)
                  #expect(space.compressionReclaimCandidateCount() == 0)
                  let observedNoncopyable259 = directory.totalPages == UInt64(compressibleObjects)
                  #expect(observedNoncopyable259)
                }
              }
            }
          }
        }
      }
    }
  }
}
