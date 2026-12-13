import Foundation
import TarwinMM
import TarwinMMReclaim
import XCTest

/// Scale evidence for the reclaim executors. A pass may cost the pages it
/// touches, never the number of compressed blocks or swap publications that
/// happen to exist elsewhere in memory. Both measurements use the fastest of
/// repeated batches so host preemption does not become a false scaling signal.
final class ReclaimScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func compressibleFrame(_ seed: UInt8) -> ReclaimTestBytes {
    var frame = reclaimTestBuffer(4096)
    for i in frame.data.indices {
      // Long runs make the frame genuinely compressible, so even the small
      // pool is limited by the population it is asked to hold rather than by
      // shard byte capacity. A few position-dependent bytes keep the input
      // from being one degenerate repeated byte.
      frame.data[i] = i % 512 == 0 ? UInt8((i / 512) & 0xff) : seed
    }
    return frame
  }

  /// Fill a multi-shard compressed pool with cold blocks, then recompress
  /// the whole population. Setup is outside the timed region; the result is
  /// nanoseconds per bounded pass.
  private func measureRecompression(population: Int, shards: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      var storage = [UInt8](repeating: 0, count: shards * 4096)
      var slots = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
      var shardRecords = [CompressedSegmentShard](
        repeating: CompressedSegmentShard(), count: shards)
      var positions = [Int](repeating: 0, count: shards)
      var elapsed: UInt64?
      var passCount = 0
      storage.withUnsafeMutableBufferPointer { storageBuffer in
        slots.withUnsafeMutableBufferPointer { slotBuffer in
          shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
            positions.withUnsafeMutableBufferPointer { positionBuffer in
              guard
                var segment = CompressedSegment(
                  identity: 9700 + UInt64(shards), storage: storageBuffer,
                  slots: slotBuffer, shards: shardBuffer,
                  shardPositions: positionBuffer)
              else {
                XCTFail("multi-shard pool refused fixed storage")
                return
              }
              var table = ReclaimTestTable()
              let frame = compressibleFrame(UInt8(0x40 + shards))
              for _ in 0..<population {
                guard segment.store(frame, tagged: false, table: &table) != nil else {
                  XCTFail("benchmark pool capacity is too small for its population")
                  return
                }
              }
              for _ in 0..<6 { segment.ageCompressedBlocks() }
              var scratch = reclaimTestBuffer(4096)
              var workspace = ZstdWorkspace()
              let start = Self.nanoseconds()
              while true {
                let report = executeRecompressionPass(
                  segment: &segment,
                  coldThreshold: machineColdnessThresholds().coldest,
                  blocks: compactorPassBudget(), scratch: &scratch, table: &table,
                  workspace: &workspace)
                passCount += 1
                if report.exhaustedCandidates { break }
                if report.attempted == 0 {
                  XCTFail("a pass neither made progress nor reached the candidate end")
                  return
                }
              }
              elapsed = Self.nanoseconds() - start
            }
          }
        }
      }
      guard let elapsed, passCount != 0 else { return .infinity }
      best = min(best, elapsed / UInt64(passCount))
    }
    return Double(best)
  }

  func testRecompressionPassCostDoesNotGrowWithUnrelatedCompressedMemory() {
    _ = measureRecompression(population: 100, shards: 4)
    let small = measureRecompression(population: 100, shards: 4)
    let large = measureRecompression(population: 800, shards: 32)
    print(
      "recompression pass: \(small) ns beside 100 cold blocks, "
        + "\(large) ns beside 800")
    XCTAssertLessThan(large, small * 6)
  }

  /// Populate object memory with independently owned compressed pages and
  /// measure one owner-aware recompression batch of exactly 32 conversions.
  /// Creation, compression and aging are outside the timed region; the batch
  /// itself must cost the owner references it converts, never the compressed
  /// history that happens to exist elsewhere in the pool.
  private func measureObjectRecompressionBatch(population: Int, shards: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: population)
      var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: population)
      var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
      var memoryIndex = MemoryObjectSpaceIndex()
      let backingMemory = UnsafeMutableRawPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
      defer { backingMemory.deallocate() }
      var elapsed: UInt64?
      var converted: UInt32 = 0
      objectSlots.withUnsafeMutableBufferPointer { objects in
        entrySlots.withUnsafeMutableBufferPointer { entries in
          pageSlots.withUnsafeMutableBufferPointer { pages in
            let bytes = UnsafeMutableRawBufferPointer(start: backingMemory, count: 4 * 4096)
            guard let space = MemoryObjectSpace(
              objects: objects, entries: entries, pages: pages, bytes: bytes,
              index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
            else {
              XCTFail("object space")
              return
            }
            var storage = [UInt8](repeating: 0, count: shards * 4096)
            var slots = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
            var shardRecords = [CompressedSegmentShard](
              repeating: CompressedSegmentShard(), count: shards)
            var positions = [Int](repeating: 0, count: shards)
            storage.withUnsafeMutableBufferPointer { storageBuffer in
              slots.withUnsafeMutableBufferPointer { slotBuffer in
                shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
                  positions.withUnsafeMutableBufferPointer { positionBuffer in
                    guard
                      var pool = CompressedSegment(
                        identity: 11100 + UInt64(shards), storage: storageBuffer,
                        slots: slotBuffer, shards: shardBuffer,
                        shardPositions: positionBuffer)
                    else {
                      XCTFail("compressed pool")
                      return
                    }
                    var table = ReclaimTestTable()
                    var scratchArray = [UInt8](repeating: 0, count: 4096)
                    let populated = scratchArray.withUnsafeMutableBufferPointer { scratch -> Bool in
                      for index in 0..<population {
                        guard let object = space.create(kind: .anonymous, pages: 1)
                        else {
                          XCTFail("object creation")
                          return false
                        }
                        var byte = UInt8(index & 0xff)
                        let written = withUnsafeBytes(of: &byte) {
                          space.write(object, offset: 0, from: $0)
                        }
                        guard written else {
                          XCTFail("object write")
                          return false
                        }
                        guard space.compressPage(
                          object, page: 0, tagged: false, scratch: scratch,
                          pool: &pool, table: &table)
                        else {
                          XCTFail("object compression")
                          return false
                        }
                      }
                      return true
                    }
                    guard populated else { return }
                    for _ in 0..<6 { pool.ageCompressedBlocks() }

                    var workspace = ZstdWorkspace()
                    scratchArray.withUnsafeMutableBufferPointer { scratch in
                      let start = Self.nanoseconds()
                      let report = executeObjectRecompressionBatch(
                        space: space, pool: &pool,
                        coldThreshold: machineColdnessThresholds().coldest,
                        blocks: recompressionExecutionLimit(), scratch: scratch,
                        table: &table, workspace: &workspace)
                      elapsed = Self.nanoseconds() - start
                      converted = report.recompressed
                    }
                  }
                }
              }
            }
          }
        }
      }
      guard let elapsed, converted == recompressionExecutionLimit() else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  func testOwnerAwareRecompressionBatchCostDoesNotGrowWithUnrelatedCompressedMemory() {
    _ = measureObjectRecompressionBatch(population: 100, shards: 4)
    let small = measureObjectRecompressionBatch(population: 100, shards: 4)
    let large = measureObjectRecompressionBatch(population: 400, shards: 16)
    print(
      "owner-aware recompression batch of 32: \(small) ns beside 100 compressed pages, "
        + "\(large) ns beside 400")
    XCTAssertLessThan(large, small * 6)
  }

  /// Populate object memory with independently owned compressed pages and
  /// measure one owner-aware batch of exactly 32 complete conversions. Object
  /// creation, compression and aging are outside the timed region. Physical
  /// backing is deliberately small because compression releases each resident
  /// frame before the next object is populated.
  private func measureObjectSwapBatch(population: Int, shards: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: population)
      var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: population)
      var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
      var memoryIndex = MemoryObjectSpaceIndex()
      let backingMemory = UnsafeMutableRawPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
      defer { backingMemory.deallocate() }
      var elapsed: UInt64?
      var swapped: UInt32 = 0
      objectSlots.withUnsafeMutableBufferPointer { objects in
        entrySlots.withUnsafeMutableBufferPointer { entries in
          pageSlots.withUnsafeMutableBufferPointer { pages in
            let bytes = UnsafeMutableRawBufferPointer(start: backingMemory, count: 4 * 4096)
            guard let space = MemoryObjectSpace(
              objects: objects, entries: entries, pages: pages, bytes: bytes,
              index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
            else {
              XCTFail("object space")
              return
            }
            var storage = [UInt8](repeating: 0, count: shards * 4096)
            var slots = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
            var shardRecords = [CompressedSegmentShard](
              repeating: CompressedSegmentShard(), count: shards)
            var positions = [Int](repeating: 0, count: shards)
            storage.withUnsafeMutableBufferPointer { storageBuffer in
              slots.withUnsafeMutableBufferPointer { slotBuffer in
                shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
                  positions.withUnsafeMutableBufferPointer { positionBuffer in
                    guard
                      var pool = CompressedSegment(
                        identity: 10100 + UInt64(shards), storage: storageBuffer,
                        slots: slotBuffer, shards: shardBuffer,
                        shardPositions: positionBuffer)
                    else {
                      XCTFail("compressed pool")
                              return
                    }
                    var table = ReclaimTestTable()
                    var scratchArray = [UInt8](repeating: 0, count: 4096)
                    let populated = scratchArray.withUnsafeMutableBufferPointer { scratch -> Bool in
                      for index in 0..<population {
                        guard let object = space.create(kind: .anonymous, pages: 1)
                        else {
                          XCTFail("object creation")
                          return false
                        }
                        var byte = UInt8(index & 0xff)
                        let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
                        guard written else {
                          XCTFail("object write")
                          return false
                        }
                        guard space.compressPage(
                          object, page: 0, tagged: false, scratch: scratch,
                          pool: &pool, table: &table)
                        else {
                          XCTFail("object compression")
                          return false
                        }
                      }
                      return true
                    }
                    guard populated else {
                              return
                    }
                    for _ in 0..<6 { pool.ageCompressedBlocks() }

                    let batchSlots = Int(swapBatchExecutionLimit())
                    var ledgerSlots = [SwapSlot](repeating: SwapSlot(), count: batchSlots)
                    ledgerSlots.withUnsafeMutableBufferPointer { ledgerBuffer in
                      var ledger = SwapLedger(slots: ledgerBuffer)
                      var keyBytes = [UInt8](repeating: 0, count: 32)
                      for i in keyBytes.indices { keyBytes[i] = UInt8(i * 5 + 1) }
                      keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
                        guard let key = BootSwapKey(key: keyBuffer) else {
                          XCTFail("key")
                                      return
                        }
                        guard let geometry = SwapFileGeometry(
                          stride: 4096, slots: UInt64(batchSlots), ceiling: UInt64(batchSlots))
                        else {
                          XCTFail("geometry")
                                      return
                        }
                        var image = [UInt8](repeating: 0, count: batchSlots * 4096)
                        var nonceBytes = [UInt8](repeating: 0, count: 24)
                        let report = scratchArray.withUnsafeMutableBufferPointer { scratch in
                          nonceBytes.withUnsafeMutableBufferPointer { nonce in
                            image.withUnsafeMutableBufferPointer { imageBuffer in
                              let start = Self.nanoseconds()
                              let report = executeObjectSwapBatch(
                                space: space, pool: &pool,
                                coldThreshold: machineColdnessThresholds().coldest,
                                blocks: swapBatchExecutionLimit(), ledger: &ledger,
                                key: key, compressedScratch: scratch,
                                swapOutput: { slot in
                                  swapSlotWriteWindow(
                                    backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                                }, nonceScratch: nonce)
                              elapsed = Self.nanoseconds() - start
                              return report
                            }
                          }
                        }
                        swapped = report.swapped
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
      guard let elapsed, swapped == swapBatchExecutionLimit() else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  func testOwnerAwareSwapBatchCostDoesNotGrowWithUnrelatedCompressedMemory() {
    _ = measureObjectSwapBatch(population: 100, shards: 4)
    let small = measureObjectSwapBatch(population: 100, shards: 4)
    let large = measureObjectSwapBatch(population: 400, shards: 16)
    print(
      "owner-aware swap batch of 32: \(small) ns beside 100 compressed pages, "
        + "\(large) ns beside 400")
    XCTAssertLessThan(large, small * 6)
  }

  /// Fill a multi-shard compressed pool, age every block cold, and measure
  /// one bounded swap batch. Setup is outside the timed region; the batch
  /// publishes exactly 32 blocks in both populations, so growth in unrelated
  /// cold compressed memory must not appear in selection cost.
  private func measureSwapBatch(population: Int, shards: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      var storage = [UInt8](repeating: 0, count: shards * 4096)
      var slots = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
      var shardRecords = [CompressedSegmentShard](
        repeating: CompressedSegmentShard(), count: shards)
      var positions = [Int](repeating: 0, count: shards)
      var elapsed: UInt64?
      var published: UInt32 = 0
      storage.withUnsafeMutableBufferPointer { storageBuffer in
        slots.withUnsafeMutableBufferPointer { slotBuffer in
          shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
            positions.withUnsafeMutableBufferPointer { positionBuffer in
              guard
                var segment = CompressedSegment(
                  identity: 9900 + UInt64(shards), storage: storageBuffer,
                  slots: slotBuffer, shards: shardBuffer,
                  shardPositions: positionBuffer)
              else {
                XCTFail("multi-shard pool refused fixed storage")
                return
              }
              var table = ReclaimTestTable()
              let frame = compressibleFrame(0x70)
              for _ in 0..<population {
                guard segment.store(frame, tagged: false, table: &table) != nil else {
                  XCTFail("benchmark pool capacity is too small for its population")
                  return
                }
              }
              for _ in 0..<6 { segment.ageCompressedBlocks() }

              let batchSlots = Int(swapBatchExecutionLimit())
              var ledgerSlots = [SwapSlot](repeating: SwapSlot(), count: batchSlots)
              ledgerSlots.withUnsafeMutableBufferPointer { ledgerBuffer in
                var ledger = SwapLedger(slots: ledgerBuffer)
                var keyBytes = [UInt8](repeating: 0, count: 32)
                for i in keyBytes.indices { keyBytes[i] = UInt8(truncatingIfNeeded: i * 11 + 1) }
                keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
                  guard let key = BootSwapKey(key: keyBuffer) else {
                    XCTFail("key")
                    return
                  }
                  guard let geometry = SwapFileGeometry(
                    stride: 4096, slots: UInt64(batchSlots), ceiling: UInt64(batchSlots))
                  else {
                    XCTFail("geometry")
                    return
                  }
                  var image = [UInt8](repeating: 0, count: batchSlots * 4096)
                  var scratch = [UInt8](repeating: 0, count: 4096)
                  var nonceBytes = [UInt8](repeating: 0, count: 24)
                  let report = nonceBytes.withUnsafeMutableBufferPointer { nonce in
                    scratch.withUnsafeMutableBufferPointer { scratchBuffer in
                      image.withUnsafeMutableBufferPointer { imageBuffer in
                        let start = Self.nanoseconds()
                        let report = executeSwapBatch(
                          segment: segment,
                          coldThreshold: machineColdnessThresholds().coldest,
                          blocks: swapBatchExecutionLimit(),
                          metadata: { _ in SwapFrameMetadata(logicalBytes: 4096, tagged: false) },
                          ledger: &ledger, key: key, scratch: scratchBuffer,
                          swapOutput: { slot in
                            swapSlotWriteWindow(
                              backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                          }, nonceScratch: nonce)
                        elapsed = Self.nanoseconds() - start
                        return report
                      }
                    }
                  }
                  published = report.published
                }
              }
            }
          }
        }
      }
      guard let elapsed, published == swapBatchExecutionLimit() else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  func testSwapBatchCostDoesNotGrowWithUnrelatedCompressedMemory() {
    _ = measureSwapBatch(population: 100, shards: 4)
    let small = measureSwapBatch(population: 100, shards: 4)
    let large = measureSwapBatch(population: 800, shards: 32)
    print(
      "swap batch of 32: \(small) ns beside 100 cold blocks, "
        + "\(large) ns beside 800")
    XCTAssertLessThan(large, small * 6)
  }

  /// Publish and release the same compressed frame while a chosen number of
  /// unrelated slots remains active. The timed operation is the public
  /// high-level transfer: copy from compressed storage, encrypt, publish,
  /// then release the restored owner's reference. `staged` selects the
  /// backing-specific durable-commit form rather than the fixed memory image,
  /// so both publication shapes carry the same scale evidence.
  private func measureSwapPublication(activePopulation: Int, staged: Bool = false) -> Double {
    var compressedBacking = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
    var result = Double.infinity
    compressedBacking.withUnsafeMutableBufferPointer { segmentStorage in
      compressedSlots.withUnsafeMutableBufferPointer { segmentSlots in
        guard
          var segment = CompressedSegment(
            identity: 9800 + UInt64(activePopulation), storage: segmentStorage,
            slots: segmentSlots)
        else {
          XCTFail("segment")
          return
        }
        var table = ReclaimTestTable()
        let frame = compressibleFrame(0x66)
        guard let compressed = segment.store(frame, tagged: false, table: &table)
        else {
          XCTFail("store")
          return
        }
        var ledgerSlots = [SwapSlot](
          repeating: SwapSlot(), count: activePopulation + 1)
        ledgerSlots.withUnsafeMutableBufferPointer { ledgerBuffer in
          var ledger = SwapLedger(slots: ledgerBuffer)
          for _ in 0..<activePopulation {
            guard
              ledger.publish(
                compressedBytes: 64, logicalBytes: 4096, tagged: false,
                codec: .lz4Reclaim) != nil
            else {
              XCTFail("population publication refused a fixed slot")
              return
            }
          }
          var keyBytes = [UInt8](repeating: 0, count: 32)
          for i in keyBytes.indices { keyBytes[i] = UInt8(i * 7 + 3) }
          keyBytes.withUnsafeMutableBufferPointer { keyBuffer in
            guard let key = BootSwapKey(key: keyBuffer) else {
              XCTFail("key")
              return
            }
            var nonceBytes = [UInt8](repeating: 0, count: 24)
            nonceBytes.withUnsafeMutableBufferPointer { nonce in
              var scratch = [UInt8](repeating: 0, count: 4096)
              let slots = UInt64(activePopulation + 1)
              guard let geometry = SwapFileGeometry(
                stride: swapSlotStride(pageBytes: 4096, tagged: true),
                slots: slots, ceiling: slots)
              else {
                XCTFail("geometry")
                return
              }
              var image = [UInt8](
                repeating: 0, count: Int(geometry.byteCount()))
              var staging = [UInt8](repeating: 0, count: 4096)
              var best = UInt64.max
              let rounds = 200
              for _ in 0..<10 {
                let start = Self.nanoseconds()
                var completed = 0
                scratch.withUnsafeMutableBufferPointer { scratchBuffer in
                  image.withUnsafeMutableBufferPointer { imageBuffer in
                    for _ in 0..<rounds {
                      let outcome: SwapPublicationOutcome
                      if staged {
                        outcome = staging.withUnsafeMutableBufferPointer { stagingBuffer in
                          publishCompressedPageToStagedSwap(
                            segment: segment, page: compressed, logicalBytes: 4096,
                            tagged: false, ledger: &ledger, key: key,
                            nonceScratch: nonce, staging: stagingBuffer,
                            commit: { publication, ciphertext in
                              guard let window = swapSlotWriteWindow(
                                backing: imageBuffer, geometry: geometry,
                                slot: UInt64(publication.slot)),
                                ciphertext.count <= window.count,
                                let target = window.baseAddress,
                                let source = ciphertext.baseAddress
                              else { return false }
                              UnsafeMutableRawPointer(target).copyMemory(
                                from: source, byteCount: ciphertext.count)
                              return true
                            },
                            scratch: scratchBuffer)
                        }
                      } else {
                        outcome = publishCompressedPageToSwap(
                          segment: segment, page: compressed, logicalBytes: 4096,
                          tagged: false, ledger: &ledger, key: key,
                          scratch: scratchBuffer,
                          swapOutput: { slot in
                            swapSlotWriteWindow(
                              backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                          }, nonceScratch: nonce)
                      }
                      guard case .published(let publication) = outcome,
                        releaseSwapSlotAfterRestore(
                          ledger: &ledger, slot: publication.slot)
                      else {
                        XCTFail("publication transaction failed")
                        return
                      }
                      completed += 1
                    }
                  }
                }
                if completed == rounds {
                  best = min(best, (Self.nanoseconds() - start) / UInt64(rounds))
                }
              }
              result = Double(best)
            }
          }
        }
      }
    }
    return result
  }

  func testSwapPublicationCostDoesNotGrowWithUnrelatedActiveSlots() {
    _ = measureSwapPublication(activePopulation: 16)
    let small = measureSwapPublication(activePopulation: 16)
    let large = measureSwapPublication(activePopulation: 4096)
    print(
      "swap publication+release: \(small) ns beside 16 active slots, "
        + "\(large) ns beside 4096")
    XCTAssertLessThan(large, small * 6)
  }

  func testStagedSwapPublicationCostDoesNotGrowWithUnrelatedActiveSlots() {
    _ = measureSwapPublication(activePopulation: 16, staged: true)
    let small = measureSwapPublication(activePopulation: 16, staged: true)
    let large = measureSwapPublication(activePopulation: 4096, staged: true)
    print(
      "staged swap publication+release: \(small) ns beside 16 active slots, "
        + "\(large) ns beside 4096")
    XCTAssertLessThan(large, small * 6)
  }

  /// Populate resident nonvolatile objects, then discard one indexed volatile
  /// object. Setup is outside the timed region; the batch must cost the victim
  /// object's own pages, never a scan of unrelated nonvolatile object history.
  private func measureVolatilePurgeBatch(nonvolatilePopulation: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      let objectCount = nonvolatilePopulation + 1
      var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
      var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount)
      var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: objectCount)
      var memoryIndex = MemoryObjectSpaceIndex()
      let backingMemory = UnsafeMutableRawPointer.allocate(
        byteCount: objectCount * 4096, alignment: 4096)
      defer { backingMemory.deallocate() }
      var elapsed: UInt64?
      var discardedPages: UInt64 = 0
      objectSlots.withUnsafeMutableBufferPointer { objects in
        entrySlots.withUnsafeMutableBufferPointer { entries in
          pageSlots.withUnsafeMutableBufferPointer { pages in
            let bytes = UnsafeMutableRawBufferPointer(
              start: backingMemory, count: objectCount * 4096)
            guard let space = MemoryObjectSpace(
              objects: objects, entries: entries, pages: pages, bytes: bytes,
              index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
            else {
              XCTFail("object space")
              return
            }
            for index in 0..<nonvolatilePopulation {
              guard let object = space.create(kind: .anonymous, pages: 1)
              else {
                XCTFail("nonvolatile object creation")
                return
              }
              var byte = UInt8(index & 0xff)
              guard withUnsafeBytes(of: &byte, { space.write(object, offset: 0, from: $0) })
              else {
                XCTFail("nonvolatile object write")
                return
              }
            }
            guard let victim = space.create(kind: .anonymous, pages: 1)
            else {
              XCTFail("volatile object creation")
              return
            }
            var byte = UInt8(0xa5)
            guard withUnsafeBytes(of: &byte, { space.write(victim, offset: 0, from: $0) }),
              space.markPurgeable(victim, volatile: true) == true
            else {
              XCTFail("volatile object setup")
              return
            }

            var compressedBytes = [UInt8](repeating: 0, count: 4096)
            var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 64)
            var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
            var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 4)
            compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
              compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
                directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                  swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
                    guard var pool = CompressedSegment(
                      identity: 9950 + UInt64(nonvolatilePopulation), storage: poolStorage,
                      slots: compressedSlotBuffer)
                    else {
                      XCTFail("compressed pool")
                      return
                    }
                    var directory = CompressedPoolDirectory(records: directoryBuffer)
                    guard let poolSegment = directory.register(capacity: 4096)
                    else {
                      XCTFail("pool registration")
                      return
                    }
                    var ledger = SwapLedger(slots: swapSlotBuffer)
                    let start = Self.nanoseconds()
                    let report = executeVolatilePurgeBatch(
                      space: space, pages: 1, pool: &pool, poolSegment: poolSegment,
                      directory: &directory, ledger: &ledger, unpinFilePage: nil
                    ) { _, _ in true }
                    elapsed = Self.nanoseconds() - start
                    discardedPages = report.pagesDiscarded
                  }
                }
              }
            }
          }
        }
      }
      guard let elapsed, discardedPages == 1 else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  /// Populate unrelated resident memory, then purge one volatile object whose
  /// compressed backing belongs to the second segment of a two-segment pool.
  /// Setup is outside the timed region. Exact segment routing must cost only
  /// the fixed pool population and the victim object, never unrelated object
  /// history.
  private func measureRoutedVolatilePurgeBatch(nonvolatilePopulation: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      let objectCount = nonvolatilePopulation + 1
      var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
      var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount)
      var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: objectCount + 1)
      var memoryIndex = MemoryObjectSpaceIndex()
      let backingMemory = UnsafeMutableRawPointer.allocate(
        byteCount: (objectCount + 1) * 4096, alignment: 4096)
      defer { backingMemory.deallocate() }
      var elapsed: UInt64?
      var discardedPages: UInt64 = 0
      objectSlots.withUnsafeMutableBufferPointer { objects in
        entrySlots.withUnsafeMutableBufferPointer { entries in
          pageSlots.withUnsafeMutableBufferPointer { pages in
            let bytes = UnsafeMutableRawBufferPointer(
              start: backingMemory, count: (objectCount + 1) * 4096)
            guard let space = MemoryObjectSpace(
              objects: objects, entries: entries, pages: pages, bytes: bytes,
              index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
            else {
              XCTFail("object space")
              return
            }
            for index in 0..<nonvolatilePopulation {
              guard let object = space.create(kind: .anonymous, pages: 1)
              else {
                XCTFail("nonvolatile object creation")
                return
              }
              var byte = UInt8(index & 0xff)
              guard withUnsafeBytes(of: &byte, { space.write(object, offset: 0, from: $0) })
              else {
                XCTFail("nonvolatile object write")
                return
              }
            }
            guard let victim = space.create(kind: .anonymous, pages: 1)
            else {
              XCTFail("volatile object creation")
              return
            }
            var victimByte = UInt8(0x5c)
            guard withUnsafeBytes(of: &victimByte, { space.write(victim, offset: 0, from: $0) }),
              space.markPurgeable(victim, volatile: true) == true
            else {
              XCTFail("volatile object setup")
              return
            }

            var primaryBytes = [UInt8](repeating: 0, count: 4096)
            var secondaryBytes = [UInt8](repeating: 0, count: 4096)
            var primarySlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
            var secondarySlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
            var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 2)
            var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
            primaryBytes.withUnsafeMutableBufferPointer { primaryStorage in
              secondaryBytes.withUnsafeMutableBufferPointer { secondaryStorage in
                primarySlots.withUnsafeMutableBufferPointer { primarySlotBuffer in
                  secondarySlots.withUnsafeMutableBufferPointer { secondarySlotBuffer in
                    directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                      swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
                        let primaryPointer = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
                        let secondaryPointer = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
                        guard let primaryValue = CompressedSegment(
                          identity: 10_100 + UInt64(nonvolatilePopulation),
                          storage: primaryStorage, slots: primarySlotBuffer),
                          let secondaryValue = CompressedSegment(
                            identity: 20_200 + UInt64(nonvolatilePopulation),
                            storage: secondaryStorage, slots: secondarySlotBuffer)
                        else {
                          primaryPointer.deallocate()
                          secondaryPointer.deallocate()
                          XCTFail("compressed pool segments")
                          return
                        }
                        primaryPointer.initialize(to: primaryValue)
                        secondaryPointer.initialize(to: secondaryValue)
                        defer {
                          primaryPointer.deinitialize(count: 1)
                          secondaryPointer.deinitialize(count: 1)
                          primaryPointer.deallocate()
                          secondaryPointer.deallocate()
                        }
                        var directory = CompressedPoolDirectory(records: directoryBuffer)
                        guard let primaryIndex = directory.register(capacity: 4096),
                          let secondaryIndex = directory.register(capacity: 4096)
                        else {
                          XCTFail("pool registration")
                          return
                        }
                        var scratchArray = [UInt8](repeating: 0, count: 4096)
                        var table = ReclaimTestTable()
                        let victimCompressed = scratchArray.withUnsafeMutableBufferPointer { scratch in
                          space.compressPage(
                            victim, page: 0, tagged: false, scratch: scratch,
                            pool: &secondaryPointer.pointee, table: &table)
                        }
                        guard victimCompressed else {
                          XCTFail("secondary-segment compression")
                          return
                        }
                        var references = [
                          CompressedPoolReference(
                            directoryIndex: primaryIndex, segment: primaryPointer),
                          CompressedPoolReference(
                            directoryIndex: secondaryIndex, segment: secondaryPointer),
                        ]
                        references.withUnsafeMutableBufferPointer { referenceBuffer in
                          guard let population = CompressedPoolReferences(
                            references: referenceBuffer)
                          else {
                            XCTFail("pool population")
                            return
                          }
                          var ledger = SwapLedger(slots: swapSlotBuffer)
                          let start = Self.nanoseconds()
                          let report = executeVolatilePurgeBatch(
                            space: space, pages: 1, pool: &primaryPointer.pointee,
                            poolSegment: primaryIndex,
                            directory: &directory, ledger: &ledger,
                            compressedPools: population, unpinFilePage: nil
                          ) { _, _ in true }
                          elapsed = Self.nanoseconds() - start
                          discardedPages = report.pagesDiscarded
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
      guard let elapsed, discardedPages == 1 else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  func testRoutedVolatilePurgeCostDoesNotGrowWithUnrelatedNonvolatileMemory() {
    _ = measureRoutedVolatilePurgeBatch(nonvolatilePopulation: 100)
    let small = measureRoutedVolatilePurgeBatch(nonvolatilePopulation: 100)
    let large = measureRoutedVolatilePurgeBatch(nonvolatilePopulation: 400)
    print(
      "routed volatile purge batch: \(small) ns beside 100 nonvolatile objects, "
        + "\(large) ns beside 400")
    XCTAssertLessThan(large, small * 6)
  }

  func testVolatilePurgeBatchCostDoesNotGrowWithUnrelatedNonvolatileMemory() {
    _ = measureVolatilePurgeBatch(nonvolatilePopulation: 100)
    let small = measureVolatilePurgeBatch(nonvolatilePopulation: 100)
    let large = measureVolatilePurgeBatch(nonvolatilePopulation: 400)
    print(
      "volatile purge batch: \(small) ns beside 100 nonvolatile objects, "
        + "\(large) ns beside 400")
    XCTAssertLessThan(large, small * 6)
  }

  /// Run idle passes as history outside the timed region, then measure the
  /// per-pass cost of critical ordered passes. The composition's own cost is
  /// its fixed clock, plan and report arithmetic: mechanism closures here are
  /// constant-time ports, so any growth would be history retained by the
  /// composition itself rather than work inside a mechanism.
  private func measureOrderedReclaimPass(passHistory: Int) -> Double {
    guard let marks = ReclaimWatermarks(critical: 100, warning: 200, target: 400)
    else { return .infinity }
    var best = UInt64.max
    for _ in 0..<3 {
      var clock = AgingClock()
      var agingRuns = 0
      var stepPages: UInt64 = 0
      let idleAvailability = ReclaimAvailability(
        purgeVolatile: RungState(candidates: 0), evictCleanFile: RungState(candidates: 0),
        compressAnonymous: RungState(candidates: 0), swapCompressed: RungState(candidates: 0),
        swapEnabled: false)
      for _ in 0..<passHistory {
        _ = executeReclaimPass(
          clock: &clock, freePages: 1000, watermarks: marks,
          availability: { idleAvailability }, runAgingEpoch: { agingRuns += 1 },
          measureFreePages: { 1000 }, step: { _, _ in 0 })
      }
      let criticalAvailability = ReclaimAvailability(
        purgeVolatile: RungState(candidates: 0), evictCleanFile: RungState(candidates: 0),
        compressAnonymous: RungState(candidates: 1), swapCompressed: RungState(candidates: 0),
        swapEnabled: false)
      let iterations = 128
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        let report = executeReclaimPass(
          clock: &clock, freePages: 50, watermarks: marks,
          availability: { criticalAvailability }, runAgingEpoch: { agingRuns += 1 },
          measureFreePages: { 400 },
          step: { rung, pages in
            if rung == .compressAnonymous { stepPages += pages }
            return pages
          })
        if report.outcome.produced == 0 {
          XCTFail("ordered pass produced nothing")
          return .infinity
        }
      }
      let elapsed = Self.nanoseconds() - start
      if stepPages == 0 { return .infinity }
      best = min(best, elapsed / UInt64(iterations))
    }
    return Double(best)
  }

  func testOrderedReclaimPassCostDoesNotGrowWithPassHistory() {
    _ = measureOrderedReclaimPass(passHistory: 100)
    let small = measureOrderedReclaimPass(passHistory: 100)
    let large = measureOrderedReclaimPass(passHistory: 400)
    print(
      "ordered reclaim pass: \(small) ns after 100 passes, "
        + "\(large) ns after 400")
    XCTAssertLessThan(large, small * 6)
  }

  /// Measure best-fit target selection as compressed population grows inside
  /// one fixed shard geometry. Selection is allowed to inspect the shard
  /// records themselves; it must never walk the blocks occupying them.
  private func measureCompactionTargetSelection(population: Int) -> Double {
    let shards = 8
    var best = UInt64.max
    for _ in 0..<3 {
      var storage = [UInt8](repeating: 0, count: shards * 4096)
      var slots = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
      var shardRecords = [CompressedSegmentShard](
        repeating: CompressedSegmentShard(), count: shards)
      var positions = [Int](repeating: 0, count: shards)
      var elapsed: UInt64?
      var checksum = 0
      storage.withUnsafeMutableBufferPointer { storageBuffer in
        slots.withUnsafeMutableBufferPointer { slotBuffer in
          shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
            positions.withUnsafeMutableBufferPointer { positionBuffer in
              guard
                var segment = CompressedSegment(
                  identity: 9800 + UInt64(population), storage: storageBuffer,
                  slots: slotBuffer, shards: shardBuffer,
                  shardPositions: positionBuffer)
              else {
                XCTFail("target-selection pool refused fixed storage")
                return
              }
              var table = ReclaimTestTable()
              let frame = compressibleFrame(UInt8(0x60 + UInt8(population & 0xf)))
              for _ in 0..<population {
                guard segment.store(frame, tagged: false, table: &table) != nil else {
                  XCTFail("target-selection pool capacity is too small")
                  return
                }
              }
              let iterations = 4096
              let start = Self.nanoseconds()
              for iteration in 0..<iterations {
                let blockBytes = UInt64(1 + iteration % 17)
                if let target = pickCompactionTarget(
                  segment: segment, victim: 0, blockBytes: blockBytes)
                {
                  checksum &+= target
                } else {
                  checksum &+= 1
                }
              }
              elapsed = (Self.nanoseconds() - start) / UInt64(iterations)
            }
          }
        }
      }
      guard let elapsed, checksum != Int.min else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  func testCompactionTargetSelectionCostDoesNotGrowWithCompressedPopulation() {
    _ = measureCompactionTargetSelection(population: 64)
    let small = measureCompactionTargetSelection(population: 64)
    let large = measureCompactionTargetSelection(population: 512)
    print(
      "compaction target selection: \(small) ns beside 64 compressed blocks, "
        + "\(large) ns beside 512")
    XCTAssertLessThan(large, small * 6)
  }

  /// Measure one full indexed best-fit evacuation quantum as the pool's shard
  /// geometry grows. Setup fills enough compressed memory to place 32 movable
  /// occupants in shard zero; the timed pass moves exactly those 32. Byte
  /// movement is constant across the two geometries, so any scaling signal is
  /// target selection rather than compressed population or copy size.
  private func measureIndexedBestFitEvacuation(shards: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      var storage = [UInt8](repeating: 0, count: shards * 4096)
      var slots = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
      var shardRecords = [CompressedSegmentShard](
        repeating: CompressedSegmentShard(), count: shards)
      var positions = [Int](repeating: 0, count: shards)
      var targetHeads = [Int](repeating: -1, count: 4097)
      var elapsed: UInt64?
      var moved: UInt32 = 0
      storage.withUnsafeMutableBufferPointer { storageBuffer in
        slots.withUnsafeMutableBufferPointer { slotBuffer in
          shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
            positions.withUnsafeMutableBufferPointer { positionBuffer in
              targetHeads.withUnsafeMutableBufferPointer { targetHeadBuffer in
                guard
                  var segment = CompressedSegment(
                    identity: 9950 + UInt64(shards), storage: storageBuffer,
                    slots: slotBuffer, shards: shardBuffer,
                    shardPositions: positionBuffer, targetHeads: targetHeadBuffer)
                else {
                  XCTFail("indexed evacuation pool refused fixed storage")
                  return
                }
                var table = ReclaimTestTable()
                let frame = compressibleFrame(UInt8(0x30 + UInt8(shards & 0xf)))
                let population = max(96, shards * 3)
                var references: [CompressedPage] = []
                for _ in 0..<population {
                  guard let stored = segment.store(frame, tagged: false, table: &table)
                  else {
                    XCTFail("indexed evacuation pool capacity is too small")
                    return
                  }
                  references.append(stored)
                }

                var victimOccupants = references.filter { segment.storageShard(of: $0) == 0 }.count
                for reference in references where victimOccupants < 32 {
                  guard segment.storageShard(of: reference) != 0 else { continue }
                  if segment.moveCompressedBlock(reference, toShard: 0) {
                    victimOccupants += 1
                  }
                }
                guard victimOccupants == 32, segment.hasEvacuationTargetIndex() else {
                  XCTFail("indexed evacuation setup did not produce a full victim quantum")
                  return
                }

                let start = Self.nanoseconds()
                let report = executeBestFitCompactionPass(
                  segment: &segment, victim: 0, blocks: compactorPassBudget())
                elapsed = Self.nanoseconds() - start
                moved = report.moved
              }
            }
          }
        }
      }
      guard let elapsed, moved == compactorPassBudget() else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  func testIndexedBestFitEvacuationCostDoesNotGrowWithShardCount() {
    _ = measureIndexedBestFitEvacuation(shards: 8)
    let small = measureIndexedBestFitEvacuation(shards: 8)
    let large = measureIndexedBestFitEvacuation(shards: 64)
    print(
      "indexed best-fit evacuation of one quantum: \(small) ns in 8 shards, "
        + "\(large) ns in 64")
    XCTAssertLessThan(large, small * 4)
  }

  /// Measure victim selection through the occupied-shard heap as compressed
  /// population grows. Setup creates one fragmented victim outside the timed
  /// region; selection itself must cost the heap root, never live-block
  /// history. The fixed shard count is intentionally unchanged.
  private func measureEvacuationVictimSelection(population: Int) -> Double {
    let shards = 8
    var best = UInt64.max
    for _ in 0..<3 {
      var storage = [UInt8](repeating: 0, count: shards * 4096)
      var slots = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
      var shardRecords = [CompressedSegmentShard](
        repeating: CompressedSegmentShard(), count: shards)
      var positions = [Int](repeating: 0, count: shards)
      var victimPositions = [Int](repeating: 0, count: shards)
      var elapsed: UInt64?
      var checksum = 0
      storage.withUnsafeMutableBufferPointer { storageBuffer in
        slots.withUnsafeMutableBufferPointer { slotBuffer in
          shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
            positions.withUnsafeMutableBufferPointer { positionBuffer in
              victimPositions.withUnsafeMutableBufferPointer { victimPositionBuffer in
                guard
                  var segment = CompressedSegment(
                    identity: 9900 + UInt64(population), storage: storageBuffer,
                    slots: slotBuffer, shards: shardBuffer,
                    shardPositions: positionBuffer, victimPositions: victimPositionBuffer)
                else {
                  XCTFail("victim-selection pool refused fixed storage")
                  return
                }
                var table = ReclaimTestTable()
                let frame = compressibleFrame(UInt8(0x70 + UInt8(population & 0xf)))
                var references: [CompressedPage] = []
                for _ in 0..<population {
                  guard let stored = segment.store(frame, tagged: false, table: &table)
                  else {
                    XCTFail("victim-selection pool capacity is too small")
                    return
                  }
                  references.append(stored)
                }
                let victimShard = references.filter { segment.storageShard(of: $0) == 0 }
                for reference in victimShard.dropFirst() {
                  if !segment.discard(reference) {
                    XCTFail("victim-selection setup could not fragment shard zero")
                    return
                  }
                }
                guard selectCompressedPoolEvacuationVictim(segment: segment).victim != nil
                else {
                  XCTFail("victim-selection setup produced no eligible victim")
                  return
                }
                let iterations = 8192
                let start = Self.nanoseconds()
                for _ in 0..<iterations {
                  let selection = selectCompressedPoolEvacuationVictim(segment: segment)
                  checksum &+= selection.victim ?? 1
                  checksum &+= Int(selection.shardsExamined)
                }
                elapsed = (Self.nanoseconds() - start) / UInt64(iterations)
              }
            }
          }
        }
      }
      guard let elapsed, checksum != Int.min else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  func testEvacuationVictimSelectionCostDoesNotGrowWithCompressedPopulation() {
    _ = measureEvacuationVictimSelection(population: 64)
    let small = measureEvacuationVictimSelection(population: 64)
    let large = measureEvacuationVictimSelection(population: 512)
    print(
      "evacuation victim selection: \(small) ns beside 64 compressed blocks, "
        + "\(large) ns beside 512")
    XCTAssertLessThan(large, small * 6)
  }

  /// Measure pool-wide compressed aging with the same live population held in
  /// a small and a much larger shard geometry. Aging must visit live blocks
  /// through their age lists; free shard bytes and free slot capacity are not
  /// work. Setup is outside the timed region and each timed epoch republishes
  /// the same one-segment directory record.
  private func measurePoolCompressedAging(population: Int, shards: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      var storage = [UInt8](repeating: 0, count: shards * 4096)
      var slots = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
      var shardRecords = [CompressedSegmentShard](
        repeating: CompressedSegmentShard(), count: shards)
      var positions = [Int](repeating: 0, count: shards)
      var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
      var elapsed: UInt64?
      var agedPages: UInt64 = 0
      storage.withUnsafeMutableBufferPointer { storageBuffer in
        slots.withUnsafeMutableBufferPointer { slotBuffer in
          shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
            positions.withUnsafeMutableBufferPointer { positionBuffer in
              directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                guard
                  var segment = CompressedSegment(
                    identity: 12100 + UInt64(shards), storage: storageBuffer,
                    slots: slotBuffer, shards: shardBuffer,
                    shardPositions: positionBuffer)
                else {
                  XCTFail("pool-aging pool refused fixed storage")
                  return
                }
                var directory = CompressedPoolDirectory(records: directoryBuffer)
                guard let segmentIndex = directory.register(capacity: UInt32(shards * 4096))
                else {
                  XCTFail("pool-aging directory refused registration")
                  return
                }
                var table = ReclaimTestTable()
                let frame = compressibleFrame(UInt8(0x40 + UInt8(shards & 0xf)))
                for _ in 0..<population {
                  guard segment.store(frame, tagged: false, table: &table) != nil else {
                    XCTFail("pool-aging benchmark capacity is too small for its population")
                    return
                  }
                }

                let iterations = 24
                var finalReport = PoolCompressedAgingReport()
                let start = Self.nanoseconds()
                for _ in 0..<iterations {
                  finalReport = executeCompressedPoolAgingEpoch(
                    directory: &directory,
                    withPoolSegment: { index, body in
                      guard index == segmentIndex else { return false }
                      body(&segment)
                      return true
                    })
                }
                elapsed = (Self.nanoseconds() - start) / UInt64(iterations)
                agedPages = finalReport.compressedPagesAged
              }
            }
          }
        }
      }
      guard let elapsed, agedPages == UInt64(population) else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  func testPoolCompressedAgingCostDoesNotGrowWithFreeShardCapacity() {
    _ = measurePoolCompressedAging(population: 200, shards: 4)
    let small = measurePoolCompressedAging(population: 200, shards: 4)
    let large = measurePoolCompressedAging(population: 200, shards: 32)
    print(
      "pool compressed aging of 200 live blocks: \(small) ns in 4 shards, "
        + "\(large) ns in 32")
    XCTAssertLessThan(large, small * 4)
  }

  /// One real object space of `population` cold compressible anonymous
  /// pages, fixed for the length of the closure. Setup is the caller's;
  /// nothing here is timed.
  private func withColdObjectSpace<Result>(
    population: Int,
    _ body: (borrowing MemoryObjectSpace) -> Result?
  ) -> Result? {
    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: population)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: population)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: population)
    var memoryIndex = MemoryObjectSpaceIndex()
    let backing = UnsafeMutableRawPointer.allocate(byteCount: population * 4096, alignment: 4096)
    defer { backing.deallocate() }
    return objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages in
          let bytes = UnsafeMutableRawBufferPointer(start: backing, count: population * 4096)
          guard let space = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
          else {
            XCTFail("scale object space refused fixed storage")
            return nil
          }
          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
          defer { inputMemory.deallocate() }
          for i in 0..<4096 { inputMemory[i] = i % 512 == 0 ? UInt8(i / 512) : 0x53 }
          let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
          for _ in 0..<population {
            guard let object = space.create(kind: .anonymous, pages: 1),
              space.write(object, offset: 0, from: input)
            else {
              XCTFail("scale object space capacity is too small for its population")
              return nil
            }
          }
          for _ in 0..<5 { executeResidentAgingEpoch(space: space) }
          return body(space)
        }
      }
    }
  }

  /// Drain a cold resident population through single-segment compression
  /// batches of exactly 32 pages against one fixed pool geometry, and answer
  /// nanoseconds per batch. The pool is identical at every population so the
  /// comparison isolates the population the candidate index and pool already
  /// hold, never the geometry.
  private func measureCompressionBatchDrain(population: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      let shards = 64
      var storage = [UInt8](repeating: 0, count: shards * 4096)
      var slots = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
      var shardRecords = [CompressedSegmentShard](
        repeating: CompressedSegmentShard(), count: shards)
      var positions = [Int](repeating: 0, count: shards)
      var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
      var elapsed: UInt64?
      var batchCount = 0
      let result: Bool?? = storage.withUnsafeMutableBufferPointer { storageBuffer in
        slots.withUnsafeMutableBufferPointer { slotBuffer in
          shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
            positions.withUnsafeMutableBufferPointer { positionBuffer in
              directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                withColdObjectSpace(population: population) { space in
                  guard var pool = CompressedSegment(
                    identity: 9900 + UInt64(population), storage: storageBuffer,
                    slots: slotBuffer, shards: shardBuffer,
                    shardPositions: positionBuffer)
                  else {
                    XCTFail("compression scale pool refused fixed storage")
                    return false
                  }
                  var directory = CompressedPoolDirectory(records: directoryBuffer)
                  guard let poolSegment = directory.register(capacity: UInt32(shards * 4096))
                  else {
                    XCTFail("compression scale directory refused registration")
                    return false
                  }
                  let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
                  defer { scratchMemory.deallocate() }
                  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
                  var table = ReclaimTestTable()
                  let start = Self.nanoseconds()
                  while true {
                    let report = executeCompressionBatch(
                      space: space, pool: &pool, poolSegment: poolSegment,
                      directory: &directory,
                      coldThreshold: machineColdnessThresholds().cold,
                      blocks: compressionBatchExecutionLimit(), frameScratch: scratch,
                      table: &table,
                      revokeTranslations: { _, _ in true })
                    if report.failed != 0 {
                      XCTFail("compression drain stopped at a failed candidate")
                      return false
                    }
                    if report.attempted == 0 && !report.exhaustedCandidates {
                      XCTFail("compression drain neither progressed nor exhausted")
                      return false
                    }
                    if report.attempted != 0 { batchCount += 1 }
                    if report.exhaustedCandidates { break }
                  }
                  elapsed = Self.nanoseconds() - start
                  return true
                }
              }
            }
          }
        }
      }
      guard result == true, let elapsed, batchCount != 0 else { return .infinity }
      best = min(best, elapsed / UInt64(batchCount))
    }
    return Double(best)
  }

  func testCompressionBatchCostDoesNotGrowWithResidentPopulation() {
    _ = measureCompressionBatchDrain(population: 96)
    let small = measureCompressionBatchDrain(population: 96)
    let large = measureCompressionBatchDrain(population: 768)
    print(
      "compression batch of 32 pages: \(small) ns among 96 resident, "
        + "\(large) ns among 768")
    XCTAssertLessThan(large, small * 6)
  }

  /// Drain a cold resident population through pool-wide compression batches
  /// against two fixed multi-shard segments under one directory. Same
  /// isolation as the single-segment drain: geometries are identical at
  /// every population, so any growth is cost the compressed population or
  /// the resident candidate index adds to one bounded batch.
  private func measurePoolCompressionBatchDrain(population: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      let shards = 32
      var storageA = [UInt8](repeating: 0, count: shards * 4096)
      var storageB = [UInt8](repeating: 0, count: shards * 4096)
      var slotsA = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
      var slotsB = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
      var shardRecordsA = [CompressedSegmentShard](
        repeating: CompressedSegmentShard(), count: shards)
      var shardRecordsB = [CompressedSegmentShard](
        repeating: CompressedSegmentShard(), count: shards)
      var positionsA = [Int](repeating: 0, count: shards)
      var positionsB = [Int](repeating: 0, count: shards)
      var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 2)
      var elapsed: UInt64?
      var batchCount = 0
      let result: Bool?? = storageA.withUnsafeMutableBufferPointer { storageBufferA in
        storageB.withUnsafeMutableBufferPointer { storageBufferB in
          slotsA.withUnsafeMutableBufferPointer { slotBufferA in
            slotsB.withUnsafeMutableBufferPointer { slotBufferB in
              shardRecordsA.withUnsafeMutableBufferPointer { shardBufferA in
                shardRecordsB.withUnsafeMutableBufferPointer { shardBufferB in
                  positionsA.withUnsafeMutableBufferPointer { positionBufferA in
                    positionsB.withUnsafeMutableBufferPointer { positionBufferB in
                      directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                        withColdObjectSpace(population: population) { space in
                          guard var poolA = CompressedSegment(
                            identity: 9950 + UInt64(population), storage: storageBufferA,
                            slots: slotBufferA, shards: shardBufferA,
                            shardPositions: positionBufferA),
                            var poolB = CompressedSegment(
                              identity: 9960 + UInt64(population), storage: storageBufferB,
                              slots: slotBufferB, shards: shardBufferB,
                              shardPositions: positionBufferB)
                          else {
                            XCTFail("pool-wide scale pool refused fixed storage")
                            return false
                          }
                          var directory = CompressedPoolDirectory(records: directoryBuffer)
                          guard let indexA = directory.register(capacity: UInt32(shards * 4096)),
                            let indexB = directory.register(capacity: UInt32(shards * 4096))
                          else {
                            XCTFail("pool-wide scale directory refused registration")
                            return false
                          }
                          let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
                          defer { scratchMemory.deallocate() }
                          let scratch = UnsafeMutableBufferPointer(
                            start: scratchMemory, count: 4224)
                          var table = ReclaimTestTable()
                          let start = Self.nanoseconds()
                          while true {
                            let report = executePoolCompressionBatch(
                              space: space, directory: &directory,
                              coldThreshold: machineColdnessThresholds().cold,
                              blocks: compressionBatchExecutionLimit(),
                              frameScratch: scratch,
                              table: &table,
                              withPoolSegment: { index, body in
                                if index == indexA { body(&poolA); return true }
                                if index == indexB { body(&poolB); return true }
                                return false
                              },
                              revokeTranslations: { _, _ in true })
                            if report.failed != 0 || report.poolCapacityExhausted
                              || report.segmentMissing
                            {
                              XCTFail("pool-wide compression drain stopped early")
                              return false
                            }
                            if report.attempted == 0 && !report.exhaustedCandidates {
                              XCTFail("pool-wide drain neither progressed nor exhausted")
                              return false
                            }
                            if report.attempted != 0 { batchCount += 1 }
                            if report.exhaustedCandidates { break }
                          }
                          elapsed = Self.nanoseconds() - start
                          return true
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
      guard result == true, let elapsed, batchCount != 0 else { return .infinity }
      best = min(best, elapsed / UInt64(batchCount))
    }
    return Double(best)
  }

  func testPoolCompressionBatchCostDoesNotGrowWithResidentPopulation() {
    _ = measurePoolCompressionBatchDrain(population: 96)
    let small = measurePoolCompressionBatchDrain(population: 96)
    let large = measurePoolCompressionBatchDrain(population: 768)
    print(
      "pool-wide compression batch of 32 pages: \(small) ns among 96 resident, "
        + "\(large) ns among 768")
    XCTAssertLessThan(large, small * 6)
  }

  /// Drain a whole ladder assignment through `executePoolCompressionRung`
  /// and answer nanoseconds per bounded batch inside it. The runner's own
  /// repetition is the operation under test: its cost may follow the batches
  /// it executes, never the compressed or resident population already
  /// present outside those batches. Geometry is identical at both sizes.
  private func measureCompressionRungDrain(population: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      let shards = 64
      var storage = [UInt8](repeating: 0, count: shards * 4096)
      var slots = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
      var shardRecords = [CompressedSegmentShard](
        repeating: CompressedSegmentShard(), count: shards)
      var positions = [Int](repeating: 0, count: shards)
      var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
      var elapsed: UInt64?
      var batchCount: UInt64 = 0
      var compressed: UInt64 = 0
      let result: Bool?? = storage.withUnsafeMutableBufferPointer { storageBuffer in
        slots.withUnsafeMutableBufferPointer { slotBuffer in
          shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
            positions.withUnsafeMutableBufferPointer { positionBuffer in
              directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                withColdObjectSpace(population: population) { space in
                  guard var pool = CompressedSegment(
                    identity: 9970 + UInt64(population), storage: storageBuffer,
                    slots: slotBuffer, shards: shardBuffer,
                    shardPositions: positionBuffer)
                  else {
                    XCTFail("compression rung pool refused fixed storage")
                    return false
                  }
                  var directory = CompressedPoolDirectory(records: directoryBuffer)
                  guard let poolIndex = directory.register(capacity: UInt32(shards * 4096))
                  else {
                    XCTFail("compression rung directory refused registration")
                    return false
                  }
                  let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
                  defer { scratchMemory.deallocate() }
                  let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
                  var table = ReclaimTestTable()
                  let start = Self.nanoseconds()
                  let report = executePoolCompressionRung(
                    space: space, directory: &directory,
                    coldThreshold: machineColdnessThresholds().cold,
                    pages: UInt64(population), frameScratch: scratch, table: &table,
                    withPoolSegment: { index, body in
                      guard index == poolIndex else { return false }
                      body(&pool)
                      return true
                    },
                    revokeTranslations: { _, _ in true })
                  elapsed = Self.nanoseconds() - start
                  batchCount = report.batches
                  compressed = report.compressed
                  if !report.complete || report.failed || report.poolCapacityExhausted
                    || report.segmentMissing
                  {
                    XCTFail("compression rung stopped before producing its assignment")
                    return false
                  }
                  return true
                }
              }
            }
          }
        }
      }
      guard result == true, let elapsed, batchCount != 0,
        compressed == UInt64(population)
      else { return .infinity }
      best = min(best, elapsed / batchCount)
    }
    return Double(best)
  }

  func testCompressionRungBatchCostDoesNotGrowWithResidentPopulation() {
    _ = measureCompressionRungDrain(population: 96)
    let small = measureCompressionRungDrain(population: 96)
    let large = measureCompressionRungDrain(population: 768)
    print(
      "compression rung batch of 32 pages: \(small) ns among 96 resident, "
        + "\(large) ns among 768")
    XCTAssertLessThan(large, small * 6)
  }

  /// Measure the swap victim runner itself with a constant-time victim batch
  /// port. The real owner-aware conversion mechanism has its own scale
  /// evidence above; here the port converts exactly the quantum it is given
  /// so any per-pass growth is repetition or accounting retained by the
  /// rung runner rather than mechanism work. Repeating the drain also keeps
  /// timer noise from dwarfing one fixed-directory composition step.
  private func measureSwapVictimRungDrain(assignment: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
      var elapsed: UInt64?
      var passCount: UInt64 = 0
      var complete = false
      records.withUnsafeMutableBufferPointer { buffer in
        var directory = CompressedPoolDirectory(records: buffer)
        let iterations = 128
        var remaining = UInt32(assignment * iterations)
        guard let victim = directory.register(capacity: remaining * 128) else {
          XCTFail("swap victim rung directory refused registration")
          return
        }
        directory.noteStored(victim, liveBytes: remaining * 128, pageCount: remaining)
        directory.noteColdestAge(victim, age: 0)
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          let report = executeSwapVictimRung(
            directory: &directory, thresholds: machineColdnessThresholds(),
            pages: UInt64(assignment),
            step: { _, _, budget in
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
          passCount += report.passes
          if !report.complete || report.failed != 0 || report.victimRepeated
            || report.victimMissing
          {
            XCTFail("swap victim rung stopped before producing its assignment")
            return
          }
        }
        elapsed = Self.nanoseconds() - start
        complete = true
      }
      guard let elapsed, passCount != 0, complete else { return .infinity }
      best = min(best, elapsed / passCount)
    }
    return Double(best)
  }

  func testSwapVictimRungPassCostDoesNotGrowWithAssignmentSize() {
    _ = measureSwapVictimRungDrain(assignment: 96)
    let small = measureSwapVictimRungDrain(assignment: 96)
    let large = measureSwapVictimRungDrain(assignment: 768)
    print(
      "swap victim rung pass of 32 pages: \(small) ns for assignment 96, "
        + "\(large) ns for assignment 768")
    XCTAssertLessThan(large, small * 6)
  }

  /// Measure the governed victim runner with a constant-time victim batch
  /// port. Geometry preparation and ledger occupancy are the new work under
  /// test; the conversion port is deliberately unchanged so growth in cost
  /// would come from the governor or runner composition itself.
  private func measureGovernedSwapVictimRungDrain(assignment: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
      var slots = [SwapSlot](repeating: SwapSlot(), count: assignment)
      var elapsed: UInt64?
      var passCount: UInt64 = 0
      var complete = false
      records.withUnsafeMutableBufferPointer { recordBuffer in
        slots.withUnsafeMutableBufferPointer { slotBuffer in
          var directory = CompressedPoolDirectory(records: recordBuffer)
          var ledger = SwapLedger(slots: slotBuffer)
          guard let geometry = SwapFileGeometry(
            stride: 4096, slots: UInt64(assignment), ceiling: UInt64(assignment)),
            var governor = SwapFileGovernor(device: .server, geometry: geometry)
          else {
            XCTFail("governed swap scale fixture refused geometry")
            return
          }
          let iterations = 128
          var remaining = UInt32(assignment * iterations)
          guard let victim = directory.register(capacity: remaining * 128) else {
            XCTFail("governed swap victim rung directory refused registration")
            return
          }
          directory.noteStored(victim, liveBytes: remaining * 128, pageCount: remaining)
          directory.noteColdestAge(victim, age: 0)
          let start = Self.nanoseconds()
          for _ in 0..<iterations {
            let report = executeGovernedSwapVictimRung(
              governor: &governor, ledger: &ledger, directory: &directory,
              thresholds: machineColdnessThresholds(), pages: UInt64(assignment),
              extendFile: { _, _ in false },
              step: { _, _, budget in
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
            passCount += report.rung.passes
            if !report.rung.complete || report.rung.failed != 0
              || report.rung.victimRepeated || report.rung.victimMissing
              || report.geometryBlocked
            {
              XCTFail("governed swap victim rung stopped before producing its assignment")
              return
            }
          }
          elapsed = Self.nanoseconds() - start
          complete = true
        }
      }
      guard let elapsed, passCount != 0, complete else { return .infinity }
      best = min(best, elapsed / passCount)
    }
    return Double(best)
  }

  func testGovernedSwapVictimRungPassCostDoesNotGrowWithAssignmentSize() {
    _ = measureGovernedSwapVictimRungDrain(assignment: 96)
    let small = measureGovernedSwapVictimRungDrain(assignment: 96)
    let large = measureGovernedSwapVictimRungDrain(assignment: 768)
    print(
      "governed swap victim rung pass of 32 pages: \(small) ns for assignment 96, "
        + "\(large) ns for assignment 768")
    XCTAssertLessThan(large, small * 6)
  }

  /// Measure one volatile purge batch beside increasingly long volatile
  /// history. Object creation and backing writes are outside the timed region;
  /// the batch must cost only its fixed object quantum, never the number of
  /// volatile objects that happen to exist behind the candidates it selects.
  private func measureVolatilePurgeBatch(population: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: population)
      var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: population)
      var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: population)
      var memoryIndex = MemoryObjectSpaceIndex()
      let backingMemory = UnsafeMutableRawPointer.allocate(
        byteCount: population * 4096, alignment: 4096)
      defer { backingMemory.deallocate() }
      var elapsed: UInt64?
      var attempted: UInt64 = 0
      var discarded: UInt64 = 0
      objectSlots.withUnsafeMutableBufferPointer { objects in
        entrySlots.withUnsafeMutableBufferPointer { entries in
          pageSlots.withUnsafeMutableBufferPointer { pages in
            let bytes = UnsafeMutableRawBufferPointer(
              start: backingMemory, count: population * 4096)
            guard let space = MemoryObjectSpace(
              objects: objects, entries: entries, pages: pages, bytes: bytes,
              index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
            else {
              XCTFail("volatile purge scale object space")
              return
            }
            var populated = true
            for index in 0..<population {
              guard let object = space.create(kind: .anonymous, pages: 1) else {
                XCTFail("volatile purge scale object creation")
                populated = false
                break
              }
              var byte = UInt8(truncatingIfNeeded: index)
              let written = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
              let marked = space.markPurgeable(object, volatile: true)
              guard written, marked == true else {
                XCTFail("volatile purge scale backing population")
                populated = false
                break
              }
            }
            guard populated else { return }

            var compressedBytes = [UInt8](repeating: 0, count: 4096)
            var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 64)
            var directorySlots = [SegmentRecord](repeating: SegmentRecord(), count: 1)
            var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 4)
            compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
              compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
                directorySlots.withUnsafeMutableBufferPointer { directoryBuffer in
                  swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
                    guard var pool = CompressedSegment(
                      identity: 12900 + UInt64(population), storage: poolStorage,
                      slots: compressedSlotBuffer)
                    else {
                      XCTFail("volatile purge scale compressed pool")
                      return
                    }
                    var directory = CompressedPoolDirectory(records: directoryBuffer)
                    guard let poolSegment = directory.register(capacity: 4096) else {
                      XCTFail("volatile purge scale pool registration")
                      return
                    }
                    var ledger = SwapLedger(slots: swapSlotBuffer)
                    let start = Self.nanoseconds()
                    let report = executeVolatilePurgeBatch(
                      space: space, pages: UInt64(population * 2), pool: &pool,
                      poolSegment: poolSegment, directory: &directory, ledger: &ledger,
                      unpinFilePage: nil) { _, _ in true }
                    elapsed = Self.nanoseconds() - start
                    attempted = report.objectsAttempted
                    discarded = report.pagesDiscarded
                  }
                }
              }
            }
          }
        }
      }
      let quantum = UInt64(volatilePurgeBatchExecutionLimit())
      guard let elapsed, attempted == quantum, discarded == quantum else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  func testVolatilePurgeBatchCostDoesNotGrowWithVolatilePopulation() {
    _ = measureVolatilePurgeBatch(population: 128)
    let small = measureVolatilePurgeBatch(population: 128)
    let large = measureVolatilePurgeBatch(population: 1024)
    print(
      "volatile purge batch object quantum: \(small) ns beside 128 volatile objects, "
        + "\(large) ns beside 1024")
    XCTAssertLessThan(large, small * 6)
  }


  /// Measure the same bounded owner-aware batch when ownership spans two
  /// fixed compressed-pool segments. Population, compression and aging are
  /// outside the timed region. The measured join may scan the fixed segment
  /// population, but never the number of unrelated compressed owners beside
  /// the 32 conversions it performs.
  private func measureRoutedObjectRecompressionBatch(population: Int, shards: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: population)
      var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: population)
      var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 4)
      var memoryIndex = MemoryObjectSpaceIndex()
      let backingMemory = UnsafeMutableRawPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
      defer { backingMemory.deallocate() }
      var elapsed: UInt64?
      var converted: UInt32 = 0
      objectSlots.withUnsafeMutableBufferPointer { objects in
        entrySlots.withUnsafeMutableBufferPointer { entries in
          pageSlots.withUnsafeMutableBufferPointer { pages in
            let bytes = UnsafeMutableRawBufferPointer(start: backingMemory, count: 4 * 4096)
            guard let space = MemoryObjectSpace(
              objects: objects, entries: entries, pages: pages, bytes: bytes,
              index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
            else { XCTFail("object space"); return }
            var primaryStorageArray = [UInt8](repeating: 0, count: shards * 4096)
            var secondaryStorageArray = [UInt8](repeating: 0, count: shards * 4096)
            var primarySlotArray = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
            var secondarySlotArray = [CompressedSlot](repeating: CompressedSlot(), count: shards * 64)
            var primaryShardArray = [CompressedSegmentShard](
              repeating: CompressedSegmentShard(), count: shards)
            var secondaryShardArray = [CompressedSegmentShard](
              repeating: CompressedSegmentShard(), count: shards)
            var primaryPositionArray = [Int](repeating: 0, count: shards)
            var secondaryPositionArray = [Int](repeating: 0, count: shards)
            let primaryPointer = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
            let secondaryPointer = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
            var primaryInitialized = false
            var secondaryInitialized = false
            defer {
              if primaryInitialized { primaryPointer.deinitialize(count: 1) }
              if secondaryInitialized { secondaryPointer.deinitialize(count: 1) }
              primaryPointer.deallocate()
              secondaryPointer.deallocate()
            }
            primaryStorageArray.withUnsafeMutableBufferPointer { primaryStorage in
              secondaryStorageArray.withUnsafeMutableBufferPointer { secondaryStorage in
                primarySlotArray.withUnsafeMutableBufferPointer { primarySlots in
                  secondarySlotArray.withUnsafeMutableBufferPointer { secondarySlots in
                    primaryShardArray.withUnsafeMutableBufferPointer { primaryShards in
                      secondaryShardArray.withUnsafeMutableBufferPointer { secondaryShards in
                        primaryPositionArray.withUnsafeMutableBufferPointer { primaryPositions in
                          secondaryPositionArray.withUnsafeMutableBufferPointer { secondaryPositions in
                            guard let primaryValue = CompressedSegment(
                              identity: 11300, storage: primaryStorage, slots: primarySlots,
                              shards: primaryShards, shardPositions: primaryPositions),
                              let secondaryValue = CompressedSegment(
                                identity: 11301, storage: secondaryStorage, slots: secondarySlots,
                                shards: secondaryShards, shardPositions: secondaryPositions)
                            else { XCTFail("segments"); return }
                    primaryPointer.initialize(to: primaryValue)
                    primaryInitialized = true
                    secondaryPointer.initialize(to: secondaryValue)
                    secondaryInitialized = true
                    var referenceArray = [
                      CompressedPoolReference(directoryIndex: 0, segment: primaryPointer),
                      CompressedPoolReference(directoryIndex: 1, segment: secondaryPointer),
                    ]
                    referenceArray.withUnsafeMutableBufferPointer { references in
                      guard let populationReferences = CompressedPoolReferences(references: references)
                      else { XCTFail("population"); return }
                      var table = ReclaimTestTable()
                      var scratchArray = [UInt8](repeating: 0, count: 4096)
                      let populated = scratchArray.withUnsafeMutableBufferPointer { scratch -> Bool in
                        for index in 0..<population {
                          guard let object = space.create(kind: .anonymous, pages: 1)
                          else { XCTFail("object creation"); return false }
                          var byte = UInt8(index & 0xff)
                          let written = withUnsafeBytes(of: &byte) {
                            space.write(object, offset: 0, from: $0)
                          }
                          guard written else { XCTFail("object write"); return false }
                          let compressed: Bool
                          if index & 1 == 0 {
                            compressed = space.compressPage(
                              object, page: 0, tagged: false, scratch: scratch,
                              pool: &primaryPointer.pointee, table: &table)
                          } else {
                            compressed = space.compressPage(
                              object, page: 0, tagged: false, scratch: scratch,
                              pool: &secondaryPointer.pointee, table: &table)
                          }
                          guard compressed else { XCTFail("object compression"); return false }
                        }
                        return true
                      }
                      guard populated else { return }
                      for _ in 0..<6 {
                        primaryPointer.pointee.ageCompressedBlocks()
                        secondaryPointer.pointee.ageCompressedBlocks()
                      }
                      var workspace = ZstdWorkspace()
                      scratchArray.withUnsafeMutableBufferPointer { scratch in
                        let start = Self.nanoseconds()
                        let report = executeObjectRecompressionBatch(
                          space: space, pool: &primaryPointer.pointee,
                          coldThreshold: machineColdnessThresholds().coldest,
                          blocks: recompressionExecutionLimit(), scratch: scratch,
                          table: &table, workspace: &workspace,
                          compressedPools: populationReferences)
                        elapsed = Self.nanoseconds() - start
                        converted = report.recompressed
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
        }
      }
      guard let elapsed, converted == recompressionExecutionLimit() else { return .infinity }
      best = min(best, elapsed)
    }
    return Double(best)
  }

  func testRoutedOwnerAwareRecompressionBatchCostDoesNotGrowWithUnrelatedCompressedMemory() {
    _ = measureRoutedObjectRecompressionBatch(population: 100, shards: 4)
    let small = measureRoutedObjectRecompressionBatch(population: 100, shards: 4)
    let large = measureRoutedObjectRecompressionBatch(population: 400, shards: 16)
    print(
      "routed owner-aware recompression batch of 32: \(small) ns beside 100 compressed pages, "
        + "\(large) ns beside 400")
    XCTAssertLessThan(large, small * 6)
  }


}
