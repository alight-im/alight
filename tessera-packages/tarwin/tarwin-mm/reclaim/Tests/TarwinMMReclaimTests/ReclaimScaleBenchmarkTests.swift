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
  /// then release the restored owner's reference.
  private func measureSwapPublication(activePopulation: Int) -> Double {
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
              var best = UInt64.max
              let rounds = 200
              for _ in 0..<10 {
                let start = Self.nanoseconds()
                var completed = 0
                scratch.withUnsafeMutableBufferPointer { scratchBuffer in
                  image.withUnsafeMutableBufferPointer { imageBuffer in
                    for _ in 0..<rounds {
                      let outcome = publishCompressedPageToSwap(
                        segment: segment, page: compressed, logicalBytes: 4096,
                        tagged: false, ledger: &ledger, key: key,
                        scratch: scratchBuffer,
                        swapOutput: { slot in
                          swapSlotWriteWindow(
                            backing: imageBuffer, geometry: geometry, slot: UInt64(slot))
                        }, nonceScratch: nonce)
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

}
