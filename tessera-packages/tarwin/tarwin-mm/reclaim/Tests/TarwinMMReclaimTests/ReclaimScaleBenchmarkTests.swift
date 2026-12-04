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
}
