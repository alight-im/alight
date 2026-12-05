import TarwinMM
import TarwinMMReclaim
import Testing

private func rungCompressibleInput(_ memory: UnsafeMutablePointer<UInt8>) -> UnsafeRawBufferPointer {
  for i in 0..<4096 { memory[i] = i % 512 == 0 ? UInt8(i / 512) : 0x51 }
  return UnsafeRawBufferPointer(start: memory, count: 4096)
}

/// A compression assignment larger than one 32-page mechanism quantum is
/// still compression work. The runner spends repeated bounded batches on it
/// instead of letting the quantum cutoff masquerade as underproduction that
/// the ladder inherits into swap.
@Test func compressionRungDrainsRepeatedBoundedBatchesBeforeUnderproduction() {
  let count = Int(compressionBatchExecutionLimit()) + 8
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: count)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: count)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: count)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: count * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: count * 4096)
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
                    identity: 1701, storage: storage, slots: slotBuffer,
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
                  let input = rungCompressibleInput(inputMemory)
                  for _ in 0..<count {
                    guard let object = space.create(kind: .anonymous, pages: 1),
                      space.write(object, offset: 0, from: input)
                    else { Issue.record("populate"); return }
                  }
                  for _ in 0..<5 { executeResidentAgingEpoch(space: space) }

                  var revocations = 0
                  var table = ReclaimTestTable()
                  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
                  let report = executePoolCompressionRung(
                    space: space, directory: &directory,
                    coldThreshold: machineColdnessThresholds().cold,
                    pages: UInt64(count), frameScratch: scratch, table: &table,
                    withPoolSegment: { index, body in
                      guard index == poolIndex else { return false }
                      body(&pool)
                      return true
                    },
                    revokeTranslations: { _, _ in
                      revocations += 1
                      return true
                    })

                  #expect(report.assigned == UInt64(count))
                  #expect(report.compressed == UInt64(count))
                  #expect(report.batches == 2)
                  #expect(report.complete)
                  #expect(!report.failed)
                  #expect(!report.poolCapacityExhausted)
                  #expect(revocations == count)
                  #expect(memoryIndex.compressionCandidateCount == 0)
                  #expect(directory.totalPages == UInt64(count))
                  #expect(directory.record(poolIndex)?.pageCount == UInt32(count))
                  #expect(directory.record(poolIndex)?.liveBytes == UInt32(pool.usedBytes))
                }
              }
            }
          }
        }
      }
    }
  }
}

private func makeSwapRungDirectory(
  records: UnsafeMutableBufferPointer<SegmentRecord>, coldPages: UInt32
) -> CompressedPoolDirectory? {
  var directory = CompressedPoolDirectory(records: records)
  guard let victim = directory.register(capacity: 4 * 4096) else { return nil }
  directory.noteStored(victim, liveBytes: coldPages * 128, pageCount: coldPages)
  directory.noteColdestAge(victim, age: 0)
  return directory
}

/// The swap victim pass's 32-conversion quantum is repeated for a larger
/// ladder assignment. The second quantum receives only the deficit still
/// owed, so the rung neither stops at 32 nor overshoots its assignment.
@Test func swapVictimRungRepeatsBoundedPassesOnlyForTheDeficitOwed() {
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
  records.withUnsafeMutableBufferPointer { buffer in
    guard var directory = makeSwapRungDirectory(records: buffer, coldPages: 40)
    else { Issue.record("directory"); return }
    var remaining: UInt32 = 40
    var budgets: [UInt32] = []
    let report = executeSwapVictimRung(
      directory: &directory, thresholds: machineColdnessThresholds(), pages: 40,
      step: { _, _, budget in
        budgets.append(budget)
        let converted = min(budget, remaining)
        remaining -= converted
        var batch = ObjectSwapBatchReport()
        batch.attempted = converted
        batch.swapped = converted
        batch.exhaustedCandidates = remaining == 0
        return SwapVictimBatchEvidence(
          report: batch, liveBytes: remaining * 128, pageCount: remaining,
          coldestAge: remaining == 0 ? 255 : 0)
      })

    #expect(budgets == [32, 8])
    #expect(report.passes == 2)
    #expect(report.attempted == 40)
    #expect(report.swapped == 40)
    #expect(report.complete)
    #expect(report.failed == 0)
    #expect(!report.victimRepeated)
    #expect(!report.victimMissing)
  }
}

/// A conversion refusal is genuine underproduction, not a quantum boundary:
/// the runner returns after the first blocked pass so the ladder can inherit
/// what swap could not produce instead of spinning on the same victim.
@Test func swapVictimRungStopsAtConversionFailureRatherThanSpinning() {
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
  records.withUnsafeMutableBufferPointer { buffer in
    guard var directory = makeSwapRungDirectory(records: buffer, coldPages: 40)
    else { Issue.record("directory"); return }
    var calls = 0
    let report = executeSwapVictimRung(
      directory: &directory, thresholds: machineColdnessThresholds(), pages: 40,
      step: { _, _, _ in
        calls += 1
        var batch = ObjectSwapBatchReport()
        batch.attempted = 1
        batch.failed = 1
        return SwapVictimBatchEvidence(
          report: batch, liveBytes: 40 * 128, pageCount: 40, coldestAge: 0)
      })

    #expect(calls == 1)
    #expect(report.passes == 1)
    #expect(report.swapped == 0)
    #expect(report.failed == 1)
    #expect(!report.complete)
  }
}

/// Coordination-blocked revocation is real bounded work but not swap
/// production. The rung must preserve that evidence and stop rather than
/// treating the pass boundary as a reason to spend another revocation quantum
/// immediately.
@Test func swapVictimRungStopsAtCoordinationBlockedVictim() {
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
  records.withUnsafeMutableBufferPointer { buffer in
    guard var directory = makeSwapRungDirectory(records: buffer, coldPages: 40)
    else { Issue.record("directory"); return }
    var calls = 0
    let report = executeSwapVictimRung(
      directory: &directory, thresholds: machineColdnessThresholds(), pages: 40,
      step: { _, _, _ in
        calls += 1
        var batch = ObjectSwapBatchReport()
        batch.attempted = 1
        return SwapVictimBatchEvidence(
          report: batch, liveBytes: 40 * 128, pageCount: 40, coldestAge: 0,
          blocked: 1)
      })

    #expect(calls == 1)
    #expect(report.passes == 1)
    #expect(report.attempted == 1)
    #expect(report.swapped == 0)
    #expect(report.blocked == 1)
    #expect(report.transferFinishRefusals == 0)
    #expect(!report.complete)
  }
}

/// Transfer-edge refusal evidence survives aggregation into the ladder rung
/// even when the object conversion produced a swapped page, and it stops any
/// further pass beside untrusted backing ownership.
@Test func swapVictimRungStopsAtTransferFinishRefusal() {
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
  records.withUnsafeMutableBufferPointer { buffer in
    guard var directory = makeSwapRungDirectory(records: buffer, coldPages: 40)
    else { Issue.record("directory"); return }
    var calls = 0
    let report = executeSwapVictimRung(
      directory: &directory, thresholds: machineColdnessThresholds(), pages: 40,
      step: { _, _, _ in
        calls += 1
        var batch = ObjectSwapBatchReport()
        batch.attempted = 1
        batch.swapped = 1
        return SwapVictimBatchEvidence(
          report: batch, liveBytes: 39 * 128, pageCount: 39, coldestAge: 0,
          transferFinishRefusals: 1)
      })

    #expect(calls == 1)
    #expect(report.passes == 1)
    #expect(report.swapped == 1)
    #expect(report.failed == 0)
    #expect(report.transferFinishRefusals == 1)
    #expect(!report.complete)
  }
}
