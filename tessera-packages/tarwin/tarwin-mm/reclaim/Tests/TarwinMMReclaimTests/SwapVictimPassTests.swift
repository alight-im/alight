import TarwinMM
import TarwinMMReclaim
import Testing

// Victim-pass behavior over a real object space, two live compressed
// segments and a real encrypted-swap ledger. The fixtures compress objects
// into chosen segments and age the segments independently so victim order is
// exact evidence rather than a restated constant.

private func withVictimDirectory(
  _ body: (inout CompressedPoolDirectory, Int, Int) -> Void
) {
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 4)
  records.withUnsafeMutableBufferPointer { buffer in
    var directory = CompressedPoolDirectory(records: buffer)
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 4096)
    else { Issue.record("register"); return }
    body(&directory, a, b)
  }
}

@Test func swapVictimPassDrainsColdestVictimBeforeRotatingWithinOnePass() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 8)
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
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { Issue.record("space"); return }

        var poolBytesA = [UInt8](repeating: 0, count: 4096)
        var poolBytesB = [UInt8](repeating: 0, count: 4096)
        var slotsA = [CompressedSlot](repeating: CompressedSlot(), count: 4)
        var slotsB = [CompressedSlot](repeating: CompressedSlot(), count: 4)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 8)
        poolBytesA.withUnsafeMutableBufferPointer { storageA in
          poolBytesB.withUnsafeMutableBufferPointer { storageB in
            slotsA.withUnsafeMutableBufferPointer { slotBufferA in
              slotsB.withUnsafeMutableBufferPointer { slotBufferB in
                swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
                  guard var poolA = CompressedSegment(
                    identity: 1501, storage: storageA, slots: slotBufferA),
                    var poolB = CompressedSegment(
                      identity: 1502, storage: storageB, slots: slotBufferB)
                  else { Issue.record("pool"); return }
                  var ledger = SwapLedger(slots: swapSlotBuffer)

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
                  var table = ReclaimTestTable()

                  // Two cold objects compressed into victim A, two into
                  // victim B. A is aged one epoch further so it is the
                  // strictly colder victim.
                  var objectsA = [MemoryObjectHandle]()
                  var objectsB = [MemoryObjectHandle]()
                  for _ in 0..<2 {
                    guard let object = space.create(kind: .anonymous, pages: 1)
                    else { Issue.record("create"); return }
                    #expect(space.write(object, offset: 0, from: input) == true)
                    #expect(
                      space.compressPage(
                        object, page: 0, tagged: false, scratch: scratch,
                        pool: &poolA, table: &table))
                    objectsA.append(object)
                  }
                  for _ in 0..<2 {
                    guard let object = space.create(kind: .anonymous, pages: 1)
                    else { Issue.record("create"); return }
                    #expect(space.write(object, offset: 0, from: input) == true)
                    #expect(
                      space.compressPage(
                        object, page: 0, tagged: false, scratch: scratch,
                        pool: &poolB, table: &table))
                    objectsB.append(object)
                  }
                  for _ in 0..<7 { poolA.ageCompressedBlocks() }
                  for _ in 0..<6 { poolB.ageCompressedBlocks() }

                  withVictimDirectory { directory, indexA, indexB in
                    directory.noteStored(
                      indexA, liveBytes: UInt32(poolA.usedBytes),
                      pageCount: compressedSegmentPageCount(poolA))
                    directory.noteColdestAge(indexA, age: compressedSegmentColdestAge(poolA))
                    directory.noteStored(
                      indexB, liveBytes: UInt32(poolB.usedBytes),
                      pageCount: compressedSegmentPageCount(poolB))
                    directory.noteColdestAge(indexB, age: compressedSegmentColdestAge(poolB))
                    let ageA = compressedSegmentColdestAge(poolA)
                    let ageB = compressedSegmentColdestAge(poolB)
                    #expect(ageA < ageB)

                    guard let geometry = SwapFileGeometry(stride: 4096, slots: 8, ceiling: 8)
                    else { Issue.record("geometry"); return }
                    var image = [UInt8](repeating: 0, count: 8 * 4096)
                    let thresholds = machineColdnessThresholds()
                    // A budget of three blocks: exact victim order decides
                    // which object is left compressed. Correct order
                    // converts both of the colder victim's blocks first.
                    let report = image.withUnsafeMutableBufferPointer { imageBuffer in
                      executeSwapVictimPass(
                        directory: &directory, thresholds: thresholds, blocks: 3
                      ) { victim, cold, budget in
                        if victim == indexA {
                          let batch = executeObjectSwapBatch(
                            space: space, pool: &poolA, coldThreshold: cold, blocks: budget,
                            ledger: &ledger, key: key, compressedScratch: scratch,
                            swapOutput: { slot in
                              swapSlotWriteWindow(
                                backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                            }, nonceScratch: nonceScratch)
                          return SwapVictimBatchEvidence(
                            report: batch, liveBytes: UInt32(poolA.usedBytes),
                            pageCount: compressedSegmentPageCount(poolA),
                            coldestAge: compressedSegmentColdestAge(poolA))
                        }
                        if victim == indexB {
                          let batch = executeObjectSwapBatch(
                            space: space, pool: &poolB, coldThreshold: cold, blocks: budget,
                            ledger: &ledger, key: key, compressedScratch: scratch,
                            swapOutput: { slot in
                              swapSlotWriteWindow(
                                backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                            }, nonceScratch: nonceScratch)
                          return SwapVictimBatchEvidence(
                            report: batch, liveBytes: UInt32(poolB.usedBytes),
                            pageCount: compressedSegmentPageCount(poolB),
                            coldestAge: compressedSegmentColdestAge(poolB))
                        }
                        return nil
                      }
                    }

                    #expect(report.victimsAttempted == 2)
                    #expect(report.attempted == 3)
                    #expect(report.swapped == 3)
                    #expect(report.failed == 0)
                    #expect(report.victimRepeated == false)
                    #expect(report.victimMissing == false)
                    // Both blocks of the strictly colder victim converted;
                    // exactly one block of the warmer victim remains
                    // compressed. Any wrong victim order would invert this.
                    for object in objectsA {
                      #expect(space.pageSwapped(object, page: 0) == true)
                    }
                    let swappedB = objectsB.filter { space.pageSwapped($0, page: 0) == true }.count
                    #expect(swappedB == 1)
                    // The first victim drained inside the pass and rotation
                    // reached the second without a new pressure pass.
                    #expect(report.victimsDrained == 1)
                    #expect(swapVictimPassWorkRemains(report, budget: 3) == true)
                    // Victim accounting republished exact after the pass:
                    // the drained victim reads empty, and the directory's
                    // totals are the segments' real post-pass contents.
                    let observedNoncopyable179 = directory.record(indexA)?.pageCount == 0
                    #expect(observedNoncopyable179)
                    let totalPages = directory.totalPages
                    #expect(totalPages == 1)

                    for object in objectsA + objectsB {
                      #expect((space.destroy(object, compressedPool: &poolA, swapLedger: &ledger)
                        || space.destroy(object, compressedPool: &poolB, swapLedger: &ledger)) == true)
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

@Test func swapVictimPassEndsAtConversionFailureWithoutAttemptingColderVictims() {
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
        var slotsA = [CompressedSlot](repeating: CompressedSlot(), count: 4)
        var slotsB = [CompressedSlot](repeating: CompressedSlot(), count: 4)
        // One ledger slot: the first conversion succeeds, the second fails
        // for lack of slot space, which is pass-global evidence.
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
        poolBytesA.withUnsafeMutableBufferPointer { storageA in
          poolBytesB.withUnsafeMutableBufferPointer { storageB in
            slotsA.withUnsafeMutableBufferPointer { slotBufferA in
              slotsB.withUnsafeMutableBufferPointer { slotBufferB in
                swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
                  guard var poolA = CompressedSegment(
                    identity: 1503, storage: storageA, slots: slotBufferA),
                    var poolB = CompressedSegment(
                      identity: 1504, storage: storageB, slots: slotBufferB)
                  else { Issue.record("pool"); return }
                  var ledger = SwapLedger(slots: swapSlotBuffer)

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
                  var table = ReclaimTestTable()

                  // Two cold blocks in the first victim, one in the second:
                  // the first victim's own batch fills the only ledger slot
                  // and then fails, which must end the pass before the
                  // second victim is ever attempted.
                  var keptObjects = [MemoryObjectHandle]()
                  for pool in 0..<3 {
                    guard let object = space.create(kind: .anonymous, pages: 1)
                    else { Issue.record("create"); return }
                    #expect(space.write(object, offset: 0, from: input) == true)
                    if pool < 2 {
                      #expect(
                        space.compressPage(
                          object, page: 0, tagged: false, scratch: scratch,
                          pool: &poolA, table: &table) == true)
                    } else {
                      #expect(
                        space.compressPage(
                          object, page: 0, tagged: false, scratch: scratch,
                          pool: &poolB, table: &table) == true)
                    }
                    keptObjects.append(object)
                  }
                  // Victim A strictly colder than victim B, so the first
                  // batch is unambiguously A's.
                  for _ in 0..<7 { poolA.ageCompressedBlocks() }
                  for _ in 0..<6 { poolB.ageCompressedBlocks() }

                  withVictimDirectory { directory, indexA, indexB in
                    directory.noteStored(
                      indexA, liveBytes: UInt32(poolA.usedBytes),
                      pageCount: compressedSegmentPageCount(poolA))
                    directory.noteColdestAge(indexA, age: compressedSegmentColdestAge(poolA))
                    directory.noteStored(
                      indexB, liveBytes: UInt32(poolB.usedBytes),
                      pageCount: compressedSegmentPageCount(poolB))
                    directory.noteColdestAge(indexB, age: compressedSegmentColdestAge(poolB))

                    guard let geometry = SwapFileGeometry(stride: 4096, slots: 1, ceiling: 1)
                    else { Issue.record("geometry"); return }
                    var image = [UInt8](repeating: 0, count: 4096)
                    let thresholds = machineColdnessThresholds()
                    let report = image.withUnsafeMutableBufferPointer { imageBuffer in
                      executeSwapVictimPass(
                        directory: &directory, thresholds: thresholds, blocks: 8
                      ) { victim, cold, budget in
                        if victim == indexA {
                          let batch = executeObjectSwapBatch(
                            space: space, pool: &poolA, coldThreshold: cold, blocks: budget,
                            ledger: &ledger, key: key, compressedScratch: scratch,
                            swapOutput: { slot in
                              swapSlotWriteWindow(
                                backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                            }, nonceScratch: nonceScratch)
                          return SwapVictimBatchEvidence(
                            report: batch, liveBytes: UInt32(poolA.usedBytes),
                            pageCount: compressedSegmentPageCount(poolA),
                            coldestAge: compressedSegmentColdestAge(poolA))
                        }
                        if victim == indexB {
                          let batch = executeObjectSwapBatch(
                            space: space, pool: &poolB, coldThreshold: cold, blocks: budget,
                            ledger: &ledger, key: key, compressedScratch: scratch,
                            swapOutput: { slot in
                              swapSlotWriteWindow(
                                backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                            }, nonceScratch: nonceScratch)
                          return SwapVictimBatchEvidence(
                            report: batch, liveBytes: UInt32(poolB.usedBytes),
                            pageCount: compressedSegmentPageCount(poolB),
                            coldestAge: compressedSegmentColdestAge(poolB))
                        }
                        return nil
                      }
                    }

                    // One victim attempted: its first conversion filled the
                    // only slot, its second failed, and pass-global failure
                    // ended the pass before the second victim was touched.
                    #expect(report.victimsAttempted == 1)
                    #expect(report.swapped == 1)
                    #expect(report.failed == 1)
                    #expect(report.victimsDrained == 0)
                    #expect(swapVictimPassWorkRemains(report, budget: 8) == false)
                    let swappedCount = keptObjects.filter { space.pageSwapped($0, page: 0) == true }.count
                    #expect(swappedCount == 1)

                    for object in keptObjects {
                      #expect((space.destroy(object, compressedPool: &poolA, swapLedger: &ledger)
                        || space.destroy(object, compressedPool: &poolB, swapLedger: &ledger)) == true)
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

@Test func swapVictimPassReportsPoolExhaustionAndSkipsWarmSegments() {
  withVictimDirectory { directory, indexA, indexB in
    // Both segments hold pages but neither reaches the swap coldness
    // threshold: the rung's honest exhaustion evidence is pool-wide.
    directory.noteStored(indexA, liveBytes: 1000, pageCount: 2)
    directory.noteColdestAge(indexA, age: 15)
    directory.noteStored(indexB, liveBytes: 1000, pageCount: 2)
    directory.noteColdestAge(indexB, age: 31)
    var steps = 0
    let report = executeSwapVictimPass(
      directory: &directory, thresholds: machineColdnessThresholds(), blocks: 8
    ) { _, _, _ in
      steps += 1
      return nil
    }
    #expect(report.exhaustedVictims == true)
    #expect(report.victimsAttempted == 0)
    #expect(report.attempted == 0)
    #expect(steps == 0)
    #expect(swapVictimPassWorkRemains(report, budget: 8) == false)
  }
}

@Test func swapVictimPassNeverReselectsAVictimWithinOnePass() {
  // A victim whose evidence never changes is reselected by the directory on
  // every iteration. The pass must end on the repetition rather than
  // spinning its budget: reselection inside one serialized pass is
  // zero-progress evidence.
  withVictimDirectory { directory, indexA, _ in
    directory.noteStored(indexA, liveBytes: 1000, pageCount: 2)
    directory.noteColdestAge(indexA, age: 1)
    var report = ObjectSwapBatchReport()
    report.exhaustedCandidates = true
    var steps = 0
    let pass = executeSwapVictimPass(
      directory: &directory, thresholds: machineColdnessThresholds(), blocks: 8
    ) { _, _, _ in
      steps += 1
      return SwapVictimBatchEvidence(
        report: report, liveBytes: 1000, pageCount: 2, coldestAge: 1)
    }
    #expect(steps == 1)
    #expect(pass.victimRepeated == true)
    #expect(pass.swapped == 0)
    #expect(swapVictimPassWorkRemains(pass, budget: 8) == false)
  }
}

/// A coordination-blocked victim has already spent its bounded revocation
/// work. Even though swap counts that selected candidate inside `attempted`,
/// the pass must stop rather than rotate to another victim and spend a second
/// revocation quantum inside the same serialized maintenance pass.
@Test func swapVictimPassStopsAtCoordinationBlockedVictim() {
  withVictimDirectory { directory, indexA, indexB in
    directory.noteStored(indexA, liveBytes: 1000, pageCount: 2)
    directory.noteColdestAge(indexA, age: 1)
    directory.noteStored(indexB, liveBytes: 1000, pageCount: 2)
    directory.noteColdestAge(indexB, age: 2)
    var batch = ObjectSwapBatchReport()
    batch.attempted = 1
    var victims: [Int] = []
    let pass = executeSwapVictimPass(
      directory: &directory, thresholds: machineColdnessThresholds(), blocks: 8
    ) { victim, _, _ in
      victims.append(victim)
      return SwapVictimBatchEvidence(
        report: batch, liveBytes: 1000, pageCount: 2, coldestAge: victim == indexA ? 1 : 2,
        blocked: 1)
    }

    #expect(victims == [indexA])
    #expect(pass.victimsAttempted == 1)
    #expect(pass.attempted == 1)
    #expect(pass.swapped == 0)
    #expect(pass.blocked == 1)
    #expect(!pass.victimRepeated)
    #expect(swapVictimPassWorkRemains(pass, budget: 8) == false)
  }
}

/// A backing-transfer edge refusal is coordination-invariant evidence even
/// when the object conversion itself succeeded. The pass stops at that victim
/// rather than letting later conversions run beside ownership state it can no
/// longer trust.
@Test func swapVictimPassStopsAtTransferFinishRefusal() {
  withVictimDirectory { directory, indexA, indexB in
    directory.noteStored(indexA, liveBytes: 1000, pageCount: 2)
    directory.noteColdestAge(indexA, age: 1)
    directory.noteStored(indexB, liveBytes: 1000, pageCount: 2)
    directory.noteColdestAge(indexB, age: 2)
    var batch = ObjectSwapBatchReport()
    batch.attempted = 1
    batch.swapped = 1
    var victims: [Int] = []
    let pass = executeSwapVictimPass(
      directory: &directory, thresholds: machineColdnessThresholds(), blocks: 8
    ) { victim, _, _ in
      victims.append(victim)
      return SwapVictimBatchEvidence(
        report: batch, liveBytes: 800, pageCount: 1, coldestAge: 2,
        transferFinishRefusals: 1)
    }

    #expect(victims == [indexA])
    #expect(pass.swapped == 1)
    #expect(pass.failed == 0)
    #expect(pass.transferFinishRefusals == 1)
    #expect(swapVictimPassWorkRemains(pass, budget: 8) == false)
  }
}
