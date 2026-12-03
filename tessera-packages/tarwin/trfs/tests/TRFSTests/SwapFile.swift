import Foundation
import TarwinMM
import XCTest

@testable import TRFS

/// Reserved extents and the swap file that lives in one (TRFS.md "Reserved
/// extents", Tarwin section 13.7).
final class SwapFileTests: XCTestCase {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let out = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  override func tearDown() {
    scratch.deallocate()
    out.deallocate()
  }
  private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
  private func open(
    _ v: inout TrfsVolume<IndexDisk>, _ name: String = "swap", sectors: UInt64
  ) -> TrfsExtent? {
    bytes(name).withUnsafeBytes { v.openExtent(in: 1, nameBytes: $0, sectors: sectors) }
  }
  private func fill(_ value: UInt8) -> Data { Data(repeating: value, count: 4096) }

  /// An extent is the same answer from the index and from the record chain,
  /// for the head, for older snapshots and after a fresh mount; a file that
  /// reserved nothing has none.
  func testIndexAndChainAgreeOnExtents() throws {
    for chain in [false, true] {
      let disk = IndexDisk(blocks: 4096)
      var v = TrfsVolume(media: disk, scratch: scratch)!
      XCTAssertTrue(v.formatBlank())
      v.chainOnly = chain
      let plain = try XCTUnwrap(v.create(1, name: bytes("plain"), kind: .file))
      let directory = try XCTUnwrap(v.create(1, name: bytes("d"), kind: .directory))
      let before = try XCTUnwrap(v.snapshot)
      let extent = try XCTUnwrap(open(&v, sectors: 300))
      XCTAssertEqual(extent.sectors, 300)
      let file = try XCTUnwrap(
        { if case .file(let id) = v.lookup(1, name: bytes("swap"), in: v.snapshot!) { id } else { nil } }())
      XCTAssertNotNil(v.create(1, name: bytes("later"), kind: .file))
      let head = try XCTUnwrap(v.snapshot)

      var m = TrfsVolume(media: disk, scratch: scratch)!
      XCTAssertTrue(m.mount())
      for answerFromChain in [false, true] {
        m.chainOnly = answerFromChain
        guard case .extent(let found) = m.extent(of: file, in: head) else {
          return XCTFail("the reserved extent is missing")
        }
        XCTAssertEqual(found.first, extent.first)
        XCTAssertEqual(found.sectors, extent.sectors)
        XCTAssertEqual(m.extent(of: plain, in: head), .absent)
        XCTAssertEqual(m.extent(of: directory, in: head), .absent)
        XCTAssertEqual(m.extent(of: file, in: before), .damaged, "the file did not exist yet")
        XCTAssertEqual(m.extent(of: plain, in: before), .absent)
        // To the namespace it is an ordinary empty file.
        XCTAssertEqual(m.length(file, in: head), 0)
      }
    }
  }

  /// Nothing a later transaction allocates lies inside an extent, whatever
  /// is written in the extent stays out of every file, and a branch back to
  /// a snapshot older than the reservation still allocates past it.
  func testLaterTransactionsNeverAllocateInsideAnExtent() throws {
    let disk = IndexDisk(blocks: 4096)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let early = try XCTUnwrap(v.create(1, name: bytes("early"), kind: .file))
    XCTAssertTrue(fill(1).withUnsafeBytes { v.writePage(early, index: 0, bytes: $0) })
    let old = try XCTUnwrap(v.snapshot)
    let extent = try XCTUnwrap(open(&v, sectors: 64))
    let range = extent.first..<(extent.first + extent.sectors)
    XCTAssertTrue(disk.cells.keys.allSatisfy { !range.contains($0) }, "reserving writes nothing")

    for sector in 0..<extent.sectors {
      XCTAssertTrue(fill(0xee).withUnsafeBytes { v.writeExtent(extent, sector: sector, from: $0) })
    }
    var files = [UInt64]()
    for i in 0..<20 {
      let id = try XCTUnwrap(v.create(1, name: bytes("f\(i)"), kind: .file))
      XCTAssertTrue(fill(UInt8(i + 2)).withUnsafeBytes { v.writePage(id, index: 3, bytes: $0) })
      files.append(id)
    }
    XCTAssertTrue(v.branch(from: old))
    let again = try XCTUnwrap(v.create(1, name: bytes("after-branch"), kind: .file))
    XCTAssertTrue(fill(0x55).withUnsafeBytes { v.writePage(again, index: 0, bytes: $0) })

    for sector in range { XCTAssertEqual(disk.cells[sector], fill(0xee)) }
    for sector in 0..<extent.sectors {
      XCTAssertTrue(fill(0x11).withUnsafeBytes { v.writeExtent(extent, sector: sector, from: $0) })
    }
    var m = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(m.mount())
    let head = try XCTUnwrap(m.snapshot)
    XCTAssertEqual(m.readPage(again, index: 0, in: head, into: out), 4096)
    XCTAssertEqual(Data(out), fill(0x55))
    XCTAssertEqual(m.readPage(early, index: 0, in: head, into: out), 4096)
    XCTAssertEqual(Data(out), fill(1))
    XCTAssertEqual(m.lookup(1, name: bytes("swap"), in: head), .absent)
    XCTAssertTrue(m.branch(from: v.snapshot!))
  }

  /// Extent I/O belongs to the writable mount that looked the extent up. A
  /// remount, a pinned read-only mount and a sector outside the extent are
  /// refused, and a file takes one extent only.
  func testExtentAccessIsBoundToItsWritableMount() throws {
    let disk = IndexDisk(blocks: 512)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let extent = try XCTUnwrap(open(&v, sectors: 8))
    let head = try XCTUnwrap(v.snapshot)
    guard case .file(let file) = v.lookup(1, name: bytes("swap"), in: head) else {
      return XCTFail("no swap file")
    }
    XCTAssertTrue(fill(7).withUnsafeBytes { v.writeExtent(extent, sector: 7, from: $0) })
    XCTAssertTrue(v.readExtent(extent, sector: 7, into: out))
    XCTAssertEqual(Data(out), fill(7))
    XCTAssertFalse(fill(7).withUnsafeBytes { v.writeExtent(extent, sector: 8, from: $0) })
    XCTAssertFalse(v.readExtent(extent, sector: 8, into: out))
    XCTAssertNil(v.reserveExtent(file, sectors: 4))
    XCTAssertEqual(v.snapshot, head)

    var pinned = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(pinned.mount(expected: head.digest))
    guard case .extent(let seen) = pinned.extent(of: file, in: head) else {
      return XCTFail("a read-only mount still describes the extent")
    }
    XCTAssertFalse(pinned.readExtent(seen, sector: 0, into: out))
    XCTAssertFalse(fill(9).withUnsafeBytes { pinned.writeExtent(seen, sector: 0, from: $0) })
    XCTAssertNil(open(&pinned, sectors: 8))

  }

  /// A writer fenced by a failed publication keeps its extent; mounting again
  /// ends the binding, and the extent is found again under the new one.
  func testAFencedWriterKeepsItsExtentUntilItMountsAgain() throws {
    let disk = FailingDisk(IndexDisk(blocks: 512))
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let extent = try XCTUnwrap(
      bytes("swap").withUnsafeBytes { v.openExtent(in: 1, nameBytes: $0, sectors: 8) })
    XCTAssertTrue(fill(4).withUnsafeBytes { v.writeExtent(extent, sector: 2, from: $0) })
    disk.failFlush = true
    XCTAssertNil(v.create(1, name: bytes("lost"), kind: .file))
    disk.failFlush = false
    XCTAssertNil(v.create(1, name: bytes("fenced"), kind: .file))
    XCTAssertTrue(v.readExtent(extent, sector: 2, into: out))
    XCTAssertEqual(Data(out), fill(4))
    XCTAssertTrue(fill(5).withUnsafeBytes { v.writeExtent(extent, sector: 2, from: $0) })

    XCTAssertTrue(v.mount())
    XCTAssertFalse(v.readExtent(extent, sector: 2, into: out))
    XCTAssertFalse(fill(6).withUnsafeBytes { v.writeExtent(extent, sector: 2, from: $0) })
    let again = try XCTUnwrap(
      bytes("swap").withUnsafeBytes { v.openExtent(in: 1, nameBytes: $0, sectors: 8) })
    XCTAssertEqual(again.first, extent.first)
    XCTAssertTrue(v.readExtent(again, sector: 2, into: out))
    XCTAssertNotNil(v.create(1, name: bytes("after"), kind: .file))
  }

  /// A boot finds the extent the last boot reserved and spends no sectors;
  /// a file left without one by a crash gets one; a request for more replaces
  /// the file; a name that is not a file, or a full volume, is refused and
  /// the volume stays usable.
  func testOpeningReusesReplacesAndRefuses() throws {
    let disk = IndexDisk(blocks: 256)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let first = try XCTUnwrap(open(&v, sectors: 32))
    let head = try XCTUnwrap(v.snapshot)

    var boot = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(boot.mount())
    let reused = try XCTUnwrap(open(&boot, sectors: 32))
    XCTAssertEqual(reused.first, first.first)
    XCTAssertEqual(boot.snapshot, head, "reuse publishes nothing")
    let smaller = try XCTUnwrap(open(&boot, sectors: 16))
    XCTAssertEqual(smaller.first, first.first)
    XCTAssertEqual(smaller.sectors, 32)

    XCTAssertNotNil(boot.create(1, name: bytes("bare"), kind: .file))
    let bare = try XCTUnwrap(open(&boot, "bare", sectors: 4))
    XCTAssertGreaterThanOrEqual(bare.first, first.first + 32)

    let larger = try XCTUnwrap(open(&boot, sectors: 48))
    XCTAssertEqual(larger.sectors, 48)
    XCTAssertGreaterThanOrEqual(larger.first, bare.first + 4)

    XCTAssertNotNil(boot.create(1, name: bytes("dir"), kind: .directory))
    XCTAssertNil(open(&boot, "dir", sectors: 4))
    guard case .directory(let dir) = boot.lookup(1, name: bytes("dir"), in: boot.snapshot!) else {
      return XCTFail("no directory")
    }
    XCTAssertNil(boot.reserveExtent(dir, sectors: 4), "only a regular file reserves an extent")
    let before = try XCTUnwrap(boot.snapshot)
    XCTAssertNil(open(&boot, "huge", sectors: 100_000))
    XCTAssertEqual(boot.lastFailure, .spaceExhausted)
    XCTAssertNotNil(boot.create(1, name: bytes("still-writable"), kind: .file))
    XCTAssertNotEqual(boot.snapshot, before)
  }

  /// A power cut anywhere while an extent is reserved leaves a volume that
  /// mounts with the old state or the new one, and opening the extent again
  /// succeeds either way.
  func testAPowerCutWhileReservingLeavesAMountableVolume() throws {
    let disk = IndexDisk(blocks: 512)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    XCTAssertNotNil(v.create(1, name: bytes("other"), kind: .file))
    disk.trace = true
    XCTAssertNotNil(open(&v, sectors: 40))
    disk.trace = false
    XCTAssertFalse(disk.cuts.isEmpty)
    for image in disk.cuts {
      var r = TrfsVolume(media: IndexDisk(image: image, blocks: 512), scratch: scratch)!
      XCTAssertTrue(r.mount())
      let extent = try XCTUnwrap(open(&r, sectors: 40))
      XCTAssertEqual(extent.sectors, 40)
      XCTAssertTrue(fill(3).withUnsafeBytes { r.writeExtent(extent, sector: 39, from: $0) })
      XCTAssertEqual(r.lookup(1, name: bytes("other"), in: r.snapshot!).self != .damaged, true)
    }
  }

  /// A malformed reservation record (an extent that reaches the record
  /// itself) fails the mount of its head rather than exposing the sectors.
  func testAnExtentThatOverlapsItsRecordIsMalformed() throws {
    let disk = IndexDisk(blocks: 512)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    v.chainOnly = true
    XCTAssertNotNil(open(&v, sectors: 8))
    let head = try XCTUnwrap(v.snapshot)
    var record = try XCTUnwrap(disk.cells[head.block])
    // value (sector count) at 24: one more sector reaches the record.
    record.withUnsafeMutableBytes { $0.storeBytes(of: UInt64(9).littleEndian, toByteOffset: 24, as: UInt64.self) }
    var digest = TrfsSnapshot.empty
    record.withUnsafeBytes { digest = TrfsSnapshot(head.block, TrfsSHA256.hash($0)) }
    disk.cells[head.block] = record
    // Republish the forged head through a valid anchor.
    var anchor = try XCTUnwrap(disk.cells[v.state!.generation & 1])
    anchor.withUnsafeMutableBytes { bytes in
      digest.put(bytes, 32)
      TrfsSHA256.hash(UnsafeRawBufferPointer(rebasing: bytes[..<4064])).put(bytes, 4064)
    }
    disk.cells[v.state!.generation & 1] = anchor
    var forged = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertFalse(forged.mount())
  }

  /// Swap frames written through the store come back under the boot key, a
  /// retired slot is used again, and neither the frame nor its compressed
  /// form is ever on the media.
  func testSwapFramesRoundTripAndNoPlaintextReachesTheMedia() throws {
    let disk = IndexDisk(blocks: 1024)
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let slotBytes = Int(frameBytes(16384, tagged: true))
    let extent = try XCTUnwrap(open(&v, sectors: 5 * 20))
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 5 * 4096, alignment: 4096)
    let keyBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 32)
    let nonce = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 24)
    let slots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: 64)
    defer {
      staging.deallocate()
      keyBytes.deallocate()
      nonce.deallocate()
      slots.deallocate()
    }
    for i in 0..<32 { keyBytes[i] = UInt8(i &* 7 &+ 3) }
    guard let key = BootSwapKey(key: keyBytes) else { return XCTFail("no swap key") }
    var ledger = SwapLedger(slots: slots)
    let store = try XCTUnwrap(TrfsSwapStore(extent: extent, slotBytes: slotBytes, staging: staging))
    XCTAssertEqual(store.slots, 20)
    XCTAssertEqual(store.stride, 5)

    var frames = [Int: Data]()
    for i in 0..<20 {
      let length = [1, 4095, 4096, 4097, 9000, slotBytes][i % 6]
      let frame = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ i) })
      let slot = try XCTUnwrap(
        frame.withUnsafeBytes {
          trfsSwapOut(
            volume: v, store: store, ledger: &ledger, key: key, compressed: $0,
            logicalBytes: Int(frameBytes(16384, tagged: true)), tagged: true, codec: .lz4Reclaim,
            nonceScratch: nonce)
        })
      XCTAssertNil(frames[slot])
      frames[slot] = frame
    }
    // The store is full: the ledger has slots left, the swap file has none.
    XCTAssertNil(
      Data([1, 2, 3]).withUnsafeBytes {
        trfsSwapOut(
          volume: v, store: store, ledger: &ledger, key: key, compressed: $0,
          logicalBytes: 4096, tagged: false, codec: .lz4Reclaim, nonceScratch: nonce)
      })
    for (_, frame) in frames where frame.count >= 64 {
      let probe = frame.prefix(64)
      for cell in disk.cells.values { XCTAssertNil(cell.range(of: probe)) }
    }
    for (slot, frame) in frames {
      let output = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: frame.count)
      defer { output.deallocate() }
      let restored = try XCTUnwrap(
        trfsSwapIn(
          volume: v, store: store, ledger: ledger, key: key, slot: slot, output: output,
          nonceScratch: nonce))
      XCTAssertTrue(restored.tagged)
      XCTAssertEqual(Data(output), frame)
    }
    // A retired slot takes the next frame, in the sectors it had.
    let victim = try XCTUnwrap(frames.first { $0.value.count == slotBytes }?.key)
    XCTAssertTrue(ledger.retire(victim))
    let writes = disk.cells.count
    let replacement = Data(repeating: 0x42, count: 5000)
    let slot = try XCTUnwrap(
      replacement.withUnsafeBytes {
        trfsSwapOut(
          volume: v, store: store, ledger: &ledger, key: key, compressed: $0,
          logicalBytes: 4096, tagged: false, codec: .lz4Reclaim, nonceScratch: nonce)
      })
    XCTAssertEqual(slot, victim)
    XCTAssertEqual(disk.cells.count, writes, "swap reuses its sectors")
    // The tail of the last sector written is zeros, not the earlier frame.
    let last = try XCTUnwrap(disk.cells[extent.first + UInt64(slot) * 5 + 1])
    XCTAssertTrue(last.dropFirst(5000 - 4096).allSatisfy { $0 == 0 })
    // Swap frames are in no snapshot: the head did not move and still mounts.
    var m = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(m.mount())
    XCTAssertEqual(m.snapshot, v.snapshot)
  }

  /// A failed device write retires the slot, so the frame stays the memory
  /// manager's; a failed read returns nothing and leaves the slot active.
  func testAFailedSwapWriteKeepsTheSlotFree() throws {
    let disk = FailingDisk(IndexDisk(blocks: 256))
    var v = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(v.formatBlank())
    let extent = try XCTUnwrap(
      bytes("swap").withUnsafeBytes { v.openExtent(in: 1, nameBytes: $0, sectors: 8) })
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let keyBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 32)
    let nonce = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 24)
    let slots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: 8)
    defer {
      staging.deallocate()
      keyBytes.deallocate()
      nonce.deallocate()
      slots.deallocate()
    }
    keyBytes.initialize(repeating: 9)
    guard let key = BootSwapKey(key: keyBytes) else { return XCTFail("no swap key") }
    var ledger = SwapLedger(slots: slots)
    let store = try XCTUnwrap(TrfsSwapStore(extent: extent, slotBytes: 4096, staging: staging))
    let frame = Data(repeating: 0x33, count: 700)
    func swapOut() -> Int? {
      frame.withUnsafeBytes {
        trfsSwapOut(
          volume: v, store: store, ledger: &ledger, key: key, compressed: $0, logicalBytes: 4096,
          tagged: false, codec: .lz4Reclaim, nonceScratch: nonce)
      }
    }
    disk.failWrites = true
    XCTAssertNil(swapOut())
    disk.failWrites = false
    let slot = try XCTUnwrap(swapOut())
    XCTAssertEqual(slot, 0, "the slot of the failed write-out was given back")
    let output = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: frame.count)
    defer { output.deallocate() }
    disk.failReads = true
    XCTAssertNil(
      trfsSwapIn(
        volume: v, store: store, ledger: ledger, key: key, slot: slot, output: output,
        nonceScratch: nonce))
    disk.failReads = false
    XCTAssertNotNil(
      trfsSwapIn(
        volume: v, store: store, ledger: ledger, key: key, slot: slot, output: output,
        nonceScratch: nonce))
    XCTAssertEqual(Data(output), frame)
  }
}

/// Scale: what swap costs must not follow the size of the swap file, the
/// number of frames in it or the history of the volume around it.
final class SwapFileScaleBenchmarkTests: XCTestCase {
  func testReservingAndSwappingDoNotGrowWithTheExtentOrTheVolumeHistory() throws {
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      scratch.deallocate()
      staging.deallocate()
    }
    final class Counting: TrfsMedia {
      let inner: IndexDisk
      var transfers = 0
      init(_ inner: IndexDisk) { self.inner = inner }
      var blocks: UInt64 { inner.blocks }
      func read(_ b: UInt64, into d: UnsafeMutableRawBufferPointer) -> Bool {
        transfers += 1
        return inner.read(b, into: d)
      }
      func write(_ b: UInt64, from s: UnsafeRawBufferPointer) -> Bool {
        transfers += 1
        return inner.write(b, from: s)
      }
      func flush() -> Bool { true }
    }
    /// Sector transfers of one reservation of `sectors` behind `history`
    /// earlier transactions, then of one slot write and read.
    func measure(sectors: UInt64, history: Int) throws -> (reserve: Int, slot: Int) {
      let disk = Counting(IndexDisk(blocks: sectors + UInt64(history) * 16 + 64))
      var v = TrfsVolume(media: disk, scratch: scratch)!
      XCTAssertTrue(v.formatBlank())
      for i in 0..<history {
        XCTAssertNotNil(v.create(1, name: Array("h\(i)".utf8), kind: .file))
      }
      disk.transfers = 0
      let extent = try XCTUnwrap(
        Array("swap".utf8).withUnsafeBytes { v.openExtent(in: 1, nameBytes: $0, sectors: sectors) })
      let reserve = disk.transfers
      let store = try XCTUnwrap(TrfsSwapStore(extent: extent, slotBytes: 4096, staging: staging))
      disk.transfers = 0
      staging.initializeMemory(as: UInt8.self, repeating: 0x5a)
      XCTAssertTrue(store.commit(store.slots - 1, bytes: 4096, to: v))
      XCTAssertTrue(store.load(store.slots - 1, into: staging, from: v))
      return (reserve, disk.transfers)
    }
    let small = try measure(sectors: 16, history: 64)
    let large = try measure(sectors: 1 << 32, history: 64)
    let aged = try measure(sectors: 16, history: 2048)
    print("swap file: reserve \(small.reserve) transfers, \(aged.reserve) behind 32x the history; slot \(small.slot)")
    XCTAssertEqual(large.reserve, small.reserve, "a 16 TiB swap file costs what a 64 KiB one does")
    XCTAssertEqual(large.slot, small.slot)
    XCTAssertEqual(small.slot, 2, "one sector write and one sector read")
    // History may deepen the index, never make the reservation walk it.
    XCTAssertLessThan(aged.reserve, small.reserve * 2)
    XCTAssertEqual(aged.slot, small.slot)
  }
}

private final class FailingDisk: TrfsMedia {
  let inner: IndexDisk
  var failWrites = false, failReads = false, failFlush = false
  init(_ inner: IndexDisk) { self.inner = inner }
  var blocks: UInt64 { inner.blocks }
  func read(_ b: UInt64, into d: UnsafeMutableRawBufferPointer) -> Bool {
    !failReads && inner.read(b, into: d)
  }
  func write(_ b: UInt64, from s: UnsafeRawBufferPointer) -> Bool {
    !failWrites && inner.write(b, from: s)
  }
  func flush() -> Bool { !failFlush }
}
