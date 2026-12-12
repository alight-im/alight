import TRFS
import TRFSKernel
import TarwinMM
import XCTest

/// Scale: the kernel swap ciphertext source must cost by the fixed slot it
/// answers, never by the slot's position or the volume history around the
/// reserved extent.
final class KernelSwapFileScaleBenchmarkTests: XCTestCase {
  func testCiphertextSourceReadsDoNotGrowWithSlotPositionOrVolumeHistory() throws {
    let slotCount = 1024
    let sectorsPerSlot = 4
    let slotBytes = sectorsPerSlot * 4096
    let volumeScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: slotBytes, alignment: 4096)
    defer {
      volumeScratch.deallocate()
      staging.deallocate()
    }

    /// Reads for one exact ciphertext load of `target` in a volume with
    /// `history` prior file-creation transactions. Setup cost is deliberately
    /// outside the measurement: the source is the operation whose cost must
    /// stay fixed at scale.
    func measure(target: Int, history: Int) throws -> (direct: Int, source: Int) {
      let disk = MemoryDisk(blocks: UInt64(slotCount * sectorsPerSlot + history * 16 + 64))
      guard var volume = TrfsVolume(media: disk, scratch: volumeScratch) else {
        throw KernelSwapBenchmarkSetupFailure()
      }
      XCTAssertTrue(volume.formatBlank())
      for index in 0..<history {
        XCTAssertNotNil(volume.create(1, name: Array("history\(index)".utf8), kind: .file))
      }
      let extent = try XCTUnwrap(
        Array("swap".utf8).withUnsafeBytes {
          volume.openExtent(in: 1, nameBytes: $0, sectors: UInt64(slotCount * sectorsPerSlot))
        })
      let slots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: slotCount)
      defer { slots.deallocate() }
      var ledger = SwapLedger(slots: slots)
      guard let store = TrfsSwapStore(extent: extent, slotBytes: slotBytes, staging: staging) else {
        throw KernelSwapBenchmarkSetupFailure()
      }

      // The measured operation is indexed ciphertext loading, not write-out or
      // authentication. Publishing ledger evidence directly keeps the scale
      // setup itself bounded; the media read still has to find and transfer
      // exactly the target slot's reserved extent sector.
      var published: [Int] = []
      for _ in 0...target {
        let slot = try XCTUnwrap(ledger.publish(
          compressedBytes: 700, logicalBytes: slotBytes, tagged: false, codec: .lz4Reclaim))
        published.append(slot)
      }
      for slot in published.dropLast() { XCTAssertTrue(ledger.retire(slot)) }
      let slot = try XCTUnwrap(published.last)
      XCTAssertEqual(slot, target)

      disk.reads = 0
      let directCount = loadKernelTrfsSwapCiphertext(
        volume: volume, store: store, ledger: ledger, slot: slot)?.count
      XCTAssertEqual(directCount, ledger.metadata(slot)?.compressedBytes)
      let directReads = disk.reads

      disk.reads = 0
      let sourceCount = withKernelTrfsSwapFrameSource(
        volume: volume, store: store, ledger: ledger
      ) { source in
        source(slot)?.count
      }
      XCTAssertEqual(sourceCount, directCount)
      return (directReads, disk.reads)
    }

    let first = try measure(target: 0, history: 64)
    let last = try measure(target: slotCount - 1, history: 64)
    let aged = try measure(target: slotCount - 1, history: 512)
    print(
      "kernel swap ciphertext source: slot 0 \(first.direct)/\(first.source) reads, " +
        "slot \(slotCount - 1) \(last.direct)/\(last.source), aged \(aged.direct)/\(aged.source)")
    XCTAssertEqual(last.direct, first.direct, "slot position must not change the read")
    XCTAssertEqual(last.source, first.source, "the memory-owner source adds no IO")
    XCTAssertEqual(aged.direct, first.direct, "volume history must not change the read")
    XCTAssertEqual(aged.source, first.source)
    XCTAssertEqual(first.direct, 1, "a sub-sector ciphertext reads its one extent sector")
    XCTAssertEqual(first.source, first.direct)
  }
}

private struct KernelSwapBenchmarkSetupFailure: Error {}
