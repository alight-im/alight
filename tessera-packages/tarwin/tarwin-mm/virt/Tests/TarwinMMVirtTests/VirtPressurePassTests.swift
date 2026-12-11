import TarwinMM
import TarwinMMReclaim
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

// End-to-end measured-pressure-pass evidence: the virt-joined pass
// composition drives the real memory owner through aging, ladder ordering,
// underproduction inheritance and swap write-out, and compressed-then-
// swapped pages restore byte-exactly through the restoration handoff. The
// fixtures use production memory-owner, pool, ledger, encryption and
// coordination storage; only the backing bytes and the swap image are test
// memory.

/// Heap-pinned production storage of one pressure-pass fixture. Every
/// buffer outlives the composition exactly as the kernel's pinned memory
/// does, so the pass runs against the same ownership shape it has in the
/// kernel rather than borrowed stack arrays.
private final class PressurePassHarness {
  static let objectCount = 3
  static let pageCapacity = 8
  static let frameCount = 16
  static let pageSize = 4096
  static let swapSlotCount = 8
  static let swapStride = 4096
  static let maximumPoolShards = 3

  let objectRecords = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: objectCount)
  let entryRecords = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(
    capacity: objectCount * pageCapacity)
  let pageRecords = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: frameCount)
  let memoryBytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: frameCount * pageSize, alignment: pageSize)
  let memoryIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)

  // A compressed segment's frame granularity is the shard size itself: a
  // 4096-byte memory owner composes with 4096-byte shards exactly as the
  // kernel's pool does, because the segment's store contract measures logical
  // frames in units of its own shard storage. The normal fixture keeps one
  // shard, while evacuation tests provision the same production segment as
  // fixed multi-shard geometry.
  let poolBytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: maximumPoolShards * pageSize, alignment: 16)
  let compressedSlots = UnsafeMutableBufferPointer<CompressedSlot>.allocate(
    capacity: maximumPoolShards * 64)
  let shardRecords = UnsafeMutableBufferPointer<CompressedSegmentShard>.allocate(
    capacity: maximumPoolShards)
  let shardPositions = UnsafeMutableBufferPointer<Int>.allocate(capacity: maximumPoolShards)
  let directoryRecords = UnsafeMutableBufferPointer<SegmentRecord>.allocate(capacity: 1)
  let swapSlots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: swapSlotCount)
  let swapImage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: swapSlotCount * swapStride, alignment: 16)
  let keyBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 32)
  let frameScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096 + 512)
  let compressedScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096)
  let nonceScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 24)
  let tableEntries = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 4096)
  let backingScratch = UnsafeMutableBufferPointer<MemoryBackingIdentity?>.allocate(capacity: 8)

  let shareRecords = UnsafeMutableBufferPointer<VirtShareRecord>.allocate(capacity: 64)
  let shareState = UnsafeMutablePointer<VirtShareIndexState>.allocate(capacity: 1)
  let handoffRecords = UnsafeMutableBufferPointer<VirtHandoffRecord>.allocate(capacity: 16)
  let handoffState = UnsafeMutablePointer<VirtHandoffIndexState>.allocate(capacity: 1)
  let transactionRecords = UnsafeMutableBufferPointer<VirtFaultTransactionRecord>.allocate(capacity: 4)
  let transactionState = UnsafeMutablePointer<VirtFaultTransactionIndexState>.allocate(capacity: 1)

  let poolPointer = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
  let ledgerPointer = UnsafeMutablePointer<SwapLedger>.allocate(capacity: 1)
  let keyPointer = UnsafeMutablePointer<BootSwapKey>.allocate(capacity: 1)
  let tablePointer = UnsafeMutablePointer<PageMatchTable>.allocate(capacity: 1)
  let workspacePointer = UnsafeMutablePointer<ZstdWorkspace>.allocate(capacity: 1)
  let directoryPointer = UnsafeMutablePointer<CompressedPoolDirectory>.allocate(capacity: 1)
  let bindings = UnsafeMutableBufferPointer<MemoryComposition.Binding>.allocate(capacity: 1)
  let internalObjects = UnsafeMutableBufferPointer<MemoryComposition.InternalObject>.allocate(capacity: 1)
  let compositionPointer = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)

  private(set) var poolSegment = -1

  var memory: MemoryComposition {
    _read { yield compositionPointer.pointee }
  }

  var space: MemoryObjectSpace {
    _read { yield compositionPointer.pointee.objects }
  }

  init?(poolShardCount: Int = 1, publishedSwapSlots: Int? = nil) {
    guard poolShardCount > 0, poolShardCount <= PressurePassHarness.maximumPoolShards
    else { return nil }
    objectRecords.initialize(repeating: MemoryObjectRecord())
    entryRecords.initialize(repeating: MemoryObjectPage())
    pageRecords.initialize(repeating: MemoryPageSlot())
    memoryBytes.initializeMemory(as: UInt8.self, repeating: 0)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    poolBytes.initializeMemory(as: UInt8.self, repeating: 0)
    compressedSlots.initialize(repeating: CompressedSlot())
    shardRecords.initialize(repeating: CompressedSegmentShard())
    shardPositions.initialize(repeating: 0)
    directoryRecords.initialize(repeating: SegmentRecord())
    swapSlots.initialize(repeating: SwapSlot())
    swapImage.initializeMemory(as: UInt8.self, repeating: 0)
    keyBytes.initialize(repeating: 0x53)
    frameScratch.initialize(repeating: 0)
    compressedScratch.initialize(repeating: 0)
    nonceScratch.initialize(repeating: 0)
    tableEntries.initialize(repeating: 0)
    backingScratch.initialize(repeating: nil)
    shareRecords.initialize(repeating: VirtShareRecord())
    shareState.initialize(to: VirtShareIndexState())
    handoffRecords.initialize(repeating: VirtHandoffRecord())
    handoffState.initialize(to: VirtHandoffIndexState())
    transactionRecords.initialize(repeating: VirtFaultTransactionRecord())
    transactionState.initialize(to: VirtFaultTransactionIndexState())
    bindings.initialize(repeating: MemoryComposition.Binding())
    internalObjects.initialize(repeating: MemoryComposition.InternalObject())

    let poolStorage = UnsafeMutableBufferPointer(
      start: poolBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
      count: poolShardCount * PressurePassHarness.pageSize)
    let poolSlotStorage = UnsafeMutableBufferPointer(
      start: compressedSlots.baseAddress, count: poolShardCount * 64)
    let poolShardRecords = UnsafeMutableBufferPointer(
      start: shardRecords.baseAddress, count: poolShardCount)
    let poolShardPositions = UnsafeMutableBufferPointer(
      start: shardPositions.baseAddress, count: poolShardCount)
    guard let space = MemoryObjectSpace(
      objects: objectRecords, entries: entryRecords, pages: pageRecords,
      bytes: memoryBytes, index: memoryIndex,
      pageCapacity: PressurePassHarness.pageCapacity, pageSize: PressurePassHarness.pageSize),
      let key = BootSwapKey(key: keyBytes),
      let table = PageMatchTable(tableEntries)
    else { return nil }
    if poolShardCount == 1 {
      guard let pool = CompressedSegment(
        identity: 3101, storage: poolStorage, slots: poolSlotStorage)
      else { return nil }
      poolPointer.initialize(to: consume pool)
    } else {
      guard let pool = CompressedSegment(
        identity: 3101, storage: poolStorage, slots: poolSlotStorage,
        shards: poolShardRecords, shardPositions: poolShardPositions)
      else { return nil }
      poolPointer.initialize(to: consume pool)
    }
    ledgerPointer.initialize(to: SwapLedger(
      slots: swapSlots, publishedSlots: publishedSwapSlots))
    keyPointer.initialize(to: consume key)
    tablePointer.initialize(to: table)
    workspacePointer.initialize(to: ZstdWorkspace())
    var directory = CompressedPoolDirectory(records: directoryRecords)
    guard let segment = directory.register(
      capacity: UInt32(poolShardCount * PressurePassHarness.pageSize))
    else { return nil }
    poolSegment = segment
    directoryPointer.initialize(to: consume directory)

    let ledger = ledgerPointer
    let image = swapImage
    let stride = PressurePassHarness.swapStride
    let slotCount = PressurePassHarness.swapSlotCount
    let providers = MemoryBackingProviders(
      compressedPool: poolPointer, swapLedger: ledgerPointer,
      swapKey: UnsafePointer(keyPointer),
      frameScratch: frameScratch, compressedScratch: compressedScratch,
      nonceScratch: nonceScratch,
      swapInput: { slot in
        guard slot >= 0, slot < slotCount, let metadata = ledger.pointee.metadata(slot),
          let base = image.baseAddress
        else { return nil }
        return UnsafeRawBufferPointer(
          start: base + slot * stride, count: metadata.compressedBytes)
      },
      swapOutput: { slot in
        guard slot >= 0, slot < slotCount, let base = image.baseAddress else { return nil }
        return UnsafeMutableBufferPointer(
          start: (base + slot * stride).assumingMemoryBound(to: UInt8.self), count: stride)
      },
      matchTable: tablePointer, zstdWorkspace: workspacePointer)
    compositionPointer.initialize(to: MemoryComposition(
      objects: consume space, bindings: bindings,
      internalObjects: internalObjects, backingProviders: providers))
  }

  deinit {
    compositionPointer.deinitialize(count: 1)
    compositionPointer.deallocate()
    internalObjects.deinitialize()
    internalObjects.deallocate()
    bindings.deinitialize()
    bindings.deallocate()
    directoryPointer.deinitialize(count: 1)
    directoryPointer.deallocate()
    workspacePointer.deinitialize(count: 1)
    workspacePointer.deallocate()
    tablePointer.deinitialize(count: 1)
    tablePointer.deallocate()
    keyPointer.deinitialize(count: 1)
    keyPointer.deallocate()
    ledgerPointer.deinitialize(count: 1)
    ledgerPointer.deallocate()
    poolPointer.deinitialize(count: 1)
    poolPointer.deallocate()
    transactionState.deinitialize(count: 1)
    transactionState.deallocate()
    transactionRecords.deinitialize()
    transactionRecords.deallocate()
    handoffState.deinitialize(count: 1)
    handoffState.deallocate()
    handoffRecords.deinitialize()
    handoffRecords.deallocate()
    shareState.deinitialize(count: 1)
    shareState.deallocate()
    shareRecords.deinitialize()
    shareRecords.deallocate()
    backingScratch.deinitialize()
    backingScratch.deallocate()
    tableEntries.deinitialize()
    tableEntries.deallocate()
    nonceScratch.deinitialize()
    nonceScratch.deallocate()
    compressedScratch.deinitialize()
    compressedScratch.deallocate()
    frameScratch.deinitialize()
    frameScratch.deallocate()
    keyBytes.deinitialize()
    keyBytes.deallocate()
    swapImage.deallocate()
    swapSlots.deinitialize()
    swapSlots.deallocate()
    directoryRecords.deinitialize()
    directoryRecords.deallocate()
    shardPositions.deinitialize()
    shardPositions.deallocate()
    shardRecords.deinitialize()
    shardRecords.deallocate()
    compressedSlots.deinitialize()
    compressedSlots.deallocate()
    poolBytes.deallocate()
    memoryIndex.deinitialize(count: 1)
    memoryIndex.deallocate()
    memoryBytes.deallocate()
    pageRecords.deinitialize()
    pageRecords.deallocate()
    entryRecords.deinitialize()
    entryRecords.deallocate()
    objectRecords.deinitialize()
    objectRecords.deallocate()
  }

  /// Sparse compressible content distinct per page: one marker byte every
  /// 512 bytes, zero elsewhere, so compression always fits the pool while
  /// the bytes remain exact evidence after a round trip.
  func writePage(_ object: MemoryObjectHandle, page: Int, marker: UInt8) -> Bool {
    let memory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { memory.deallocate() }
    for i in 0..<4096 { memory[i] = i % 512 == 0 ? marker : 0 }
    return compositionPointer.pointee.objects.write(
      object, offset: page * 4096,
      from: UnsafeRawBufferPointer(start: memory, count: 4096))
  }

  /// Read one resident page and verify its marker pattern survived exactly.
  func pageMatches(_ object: MemoryObjectHandle, page: Int, marker: UInt8) -> Bool {
    let output = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { output.deallocate() }
    let read = compositionPointer.pointee.objects.read(
      object, offset: page * 4096,
      into: UnsafeMutableRawBufferPointer(start: output, count: 4096))
    guard read else { return false }
    for i in 0..<4096 {
      let expected: UInt8 = i % 512 == 0 ? marker : 0
      if output[i] != expected { return false }
    }
    return true
  }

  /// Run one measured pressure pass against this fixture's real memory owner.
  /// No translations are ever published in these tests, so invalidation
  /// trivially acknowledges every target the reverse index may hold.
  func runPass(
    clock: inout AgingClock,
    freePages: UInt64,
    watermarks: ReclaimWatermarks,
    freePagesAfter: UInt64,
    swapFileGovernor: UnsafeMutablePointer<SwapFileGovernor>? = nil,
    extendSwapFile: ((UInt64, UInt64) -> Bool)? = nil,
    swapPublisher: SwapSlotPublisher? = nil
  ) -> ReclaimPassReport {
    withDirectorResult { director in
      executeVirtPressurePass(
        clock: &clock, freePages: freePages, watermarks: watermarks,
        swapEnabled: true,
        space: compositionPointer.pointee.objects,
        directory: &directoryPointer.pointee,
        thresholds: machineColdnessThresholds(),
        frameScratch: frameScratch,
        compressedScratch: compressedScratch,
        nonceScratch: nonceScratch,
        table: &tablePointer.pointee,
        ledger: &ledgerPointer.pointee,
        key: keyPointer.pointee,
        swapOutput: { slot in
          guard slot >= 0, slot < PressurePassHarness.swapSlotCount,
            let base = swapImage.baseAddress
          else { return nil }
          return UnsafeMutableBufferPointer(
            start: (base + slot * PressurePassHarness.swapStride).assumingMemoryBound(to: UInt8.self),
            count: PressurePassHarness.swapStride)
        },
        purgePool: &poolPointer.pointee,
        purgePoolSegment: poolSegment,
        backingScratch: backingScratch,
        unpinFilePage: { _, _ in },
        withPoolSegment: { index, body in
          guard index == poolSegment else { return false }
          body(&poolPointer.pointee)
          return true
        },
        director: director,
        invalidate: { _ in true },
        swapFileGovernor: swapFileGovernor,
        extendSwapFile: extendSwapFile,
        swapPublisher: swapPublisher,
        measureFreePages: { freePagesAfter })
    }
  }

  /// Run one unified pressure/recompression turn. The turn uses the same
  /// production memory owner and director shape as `runPass`, with the
  /// recompression quantum limited by the caller so continuation behavior is
  /// exercised deterministically.
  func runMaintenancePass(
    state: inout VirtPressureMaintenanceState,
    freePages: UInt64,
    watermarks: ReclaimWatermarks,
    freePagesAfter: UInt64,
    recompressionBlocks: UInt32
  ) -> VirtPressureMaintenanceReport {
    withDirectorResult { director in
      var revocationCursor = VirtTranslationRevocationCursor()
      return executeVirtPressureMaintenancePass(
        state: &state, freePages: freePages, watermarks: watermarks,
        swapEnabled: true,
        space: compositionPointer.pointee.objects,
        directory: &directoryPointer.pointee,
        thresholds: machineColdnessThresholds(),
        frameScratch: frameScratch,
        compressedScratch: compressedScratch,
        nonceScratch: nonceScratch,
        table: &tablePointer.pointee,
        ledger: &ledgerPointer.pointee,
        key: keyPointer.pointee,
        swapOutput: { slot in
          guard slot >= 0, slot < PressurePassHarness.swapSlotCount,
            let base = swapImage.baseAddress
          else { return nil }
          return UnsafeMutableBufferPointer(
            start: (base + slot * PressurePassHarness.swapStride).assumingMemoryBound(to: UInt8.self),
            count: PressurePassHarness.swapStride)
        },
        purgePool: &poolPointer.pointee,
        purgePoolSegment: poolSegment,
        backingScratch: backingScratch,
        unpinFilePage: { _, _ in },
        withPoolSegment: { index, body in
          guard index == poolSegment else { return false }
          body(&poolPointer.pointee)
          return true
        },
        director: director,
        revocationCursor: &revocationCursor,
        invalidate: { _ in true },
        recompressionWorkspace: &workspacePointer.pointee,
        recompressionBlocks: recompressionBlocks,
        measureFreePages: { freePagesAfter })
    }
  }

  private func withDirectorResult<T>(_ body: (borrowing VirtFaultDirector) -> T) -> T {
    let shares = VirtShareIndex(records: shareRecords, state: shareState)
    let handoffs = VirtHandoffLedger(records: handoffRecords, state: handoffState)
    let director = VirtFaultDirector(
      transactions: transactionRecords, transactionState: transactionState,
      shares: shares, handoffs: handoffs)
    return body(director)
  }
}

final class VirtPressurePassTests: XCTestCase {
  private func passWatermarks() -> ReclaimWatermarks? {
    ReclaimWatermarks(critical: 1, warning: 2, target: 10)
  }

  /// A critical pass compresses exactly the cold resident memory it owes:
  /// aging runs before availability, compression is the first productive
  /// rung with candidates, and production stops at the pass goal rather
  /// than draining memory beyond it.
  func testPressurePassCompressesColdMemoryUpToItsGoal() {
    guard let harness = PressurePassHarness(), let marks = passWatermarks() else {
      return XCTFail("fixture")
    }
    guard let object = harness.space.create(kind: .anonymous, pages: 8) else {
      return XCTFail("create")
    }
    for page in 0..<8 {
      XCTAssertTrue(harness.writePage(object, page: page, marker: UInt8(page + 1)))
    }
    for _ in 0..<5 { executeResidentAgingEpoch(space: harness.space) }
    XCTAssertEqual(harness.space.compressionReclaimCandidateCount(), 8)

    var clock = AgingClock()
    let report = harness.runPass(
      clock: &clock, freePages: 2, watermarks: marks, freePagesAfter: 10)

    XCTAssertTrue(report.ranAgingEpoch)
    XCTAssertEqual(report.plan.goal, 8)
    XCTAssertEqual(report.outcome.compressed, 8)
    XCTAssertEqual(report.outcome.purged, 0)
    XCTAssertEqual(report.outcome.swapped, 0)
    for page in 0..<8 {
      XCTAssertEqual(harness.space.pageCompressed(object, page: page), true)
    }
    XCTAssertEqual(harness.space.compressionReclaimCandidateCount(), 0)
    let record = harness.directoryPointer.pointee.record(harness.poolSegment)
    XCTAssertEqual(record?.pageCount, 8)
  }

  /// Volatile purge is object-granular and opportunistic: the two pages of
  /// one purgeable object are genuinely reclaimed first, and the deficit
  /// they cannot cover inherits into compression inside the same serialized
  /// pass rather than waiting for a replan.
  func testPressurePassInheritsVolatileUnderproductionIntoCompression() {
    guard let harness = PressurePassHarness(), let marks = passWatermarks() else {
      return XCTFail("fixture")
    }
    guard let volatileObject = harness.space.create(kind: .anonymous, pages: 2),
      let coldObject = harness.space.create(kind: .anonymous, pages: 6)
    else { return XCTFail("create") }
    for page in 0..<2 {
      XCTAssertTrue(harness.writePage(volatileObject, page: page, marker: 0x71))
    }
    for page in 0..<6 {
      XCTAssertTrue(harness.writePage(coldObject, page: page, marker: UInt8(page + 1)))
    }
    guard let marked = harness.space.markPurgeable(volatileObject, volatile: true) else {
      return XCTFail("purgeable mark refused")
    }
    XCTAssertTrue(marked)
    for _ in 0..<5 { executeResidentAgingEpoch(space: harness.space) }

    var clock = AgingClock()
    let report = harness.runPass(
      clock: &clock, freePages: 2, watermarks: marks, freePagesAfter: 10)

    XCTAssertEqual(report.plan.goal, 8)
    XCTAssertEqual(report.outcome.purged, 2)
    XCTAssertEqual(report.outcome.compressed, 6)
    XCTAssertEqual(report.outcome.produced, 8)
    // Ladder order held exactly: purge before compression, in one pass.
    let purgeIndex = report.plan.assignment(0)?.rung
    XCTAssertEqual(purgeIndex, .purgeVolatile)
    XCTAssertEqual(report.plan.assignment(1)?.rung, .compressAnonymous)
    for page in 0..<6 {
      XCTAssertEqual(harness.space.pageCompressed(coldObject, page: page), true)
    }
  }

  /// Compressed memory written out to swap through the pass restores
  /// byte-exactly: the write-out retires the compressed backing under its
  /// transfer edge, and the restoration handoff consumes exactly the swap
  /// generation the fault admitted.
  func testPressurePassSwapRoundTripRestoresByteExactPages() {
    guard let harness = PressurePassHarness(), let marks = passWatermarks() else {
      return XCTFail("fixture")
    }
    guard let object = harness.space.create(kind: .anonymous, pages: 4) else {
      return XCTFail("create")
    }
    for page in 0..<4 {
      XCTAssertTrue(harness.writePage(object, page: page, marker: UInt8(0x40 + page)))
    }
    for _ in 0..<5 { executeResidentAgingEpoch(space: harness.space) }

    // First pass: compress every page.
    var clock = AgingClock()
    let compression = harness.runPass(
      clock: &clock, freePages: 2, watermarks: marks, freePagesAfter: 10)
    XCTAssertEqual(compression.outcome.compressed, 4)

    // Age the compressed blocks into the coldest class, then verify the
    // directory's swap candidacy is the exact four pages.
    for _ in 0..<7 {
      _ = executePoolAgingEpoch(
        space: harness.space, directory: &harness.directoryPointer.pointee,
        withPoolSegment: { index, body in
          guard index == harness.poolSegment else { return false }
          body(&harness.poolPointer.pointee)
          return true
        })
    }
    XCTAssertEqual(
      harness.directoryPointer.pointee.swappablePages(thresholds: machineColdnessThresholds()), 4)

    // Second pass: no resident compression candidates remain, so the whole
    // goal inherits into swap write-out of the coldest pool memory.
    let swap = harness.runPass(
      clock: &clock, freePages: 2, watermarks: marks, freePagesAfter: 10)
    XCTAssertEqual(swap.outcome.compressed, 0)
    XCTAssertEqual(swap.outcome.swapped, 4)
    for page in 0..<4 {
      XCTAssertEqual(harness.space.faultBacking(object, page: page), .swapped)
    }

    // Restoration consumes each exact backing and returns the byte pattern
    // the page carried before compression.
    for page in 0..<4 {
      guard let backing = harness.compositionPointer.pointee.objects.backingIdentity(
        of: object, page: page)
      else { return XCTFail("backing identity") }
      let expected = virtBackingIdentity(of: backing, object: object, page: page)
      XCTAssertEqual(expected.backing.kind, .swapSlot)
      let completion = executeVirtRestoreCompletion(
        composition: harness.compositionPointer.pointee, object: object, page: page,
        expectedIdentity: expected, operation: .swapIn)
      guard case .resolvedWithoutLease = completion else {
        return XCTFail("swap restoration must resolve")
      }
      XCTAssertEqual(harness.space.faultBacking(object, page: page), .resident)
      XCTAssertTrue(
        harness.pageMatches(object, page: page, marker: UInt8(0x40 + page)),
        "page \(page) bytes must survive compression and swap exactly")
    }
  }

  /// A backing-specific publication edge threads through the full measured
  /// pass: the same victim selection and adoption machinery runs, but every
  /// frame reaches swap through the caller's commit port rather than the
  /// memory-image convenience edge. The port receives the boot key and nonce
  /// scratch as invocation arguments, so it does not capture the noncopyable
  /// key owner.
  func testPressurePassThreadsBackingSpecificSwapPublisher() {
    guard let harness = PressurePassHarness(), let marks = passWatermarks() else {
      return XCTFail("fixture")
    }
    guard let object = harness.space.create(kind: .anonymous, pages: 4) else {
      return XCTFail("create")
    }
    for page in 0..<4 {
      XCTAssertTrue(harness.writePage(object, page: page, marker: UInt8(0x51 + page)))
    }
    for _ in 0..<5 { executeResidentAgingEpoch(space: harness.space) }

    var clock = AgingClock()
    let compression = harness.runPass(
      clock: &clock, freePages: 2, watermarks: marks, freePagesAfter: 10)
    XCTAssertEqual(compression.outcome.compressed, 4)
    for _ in 0..<7 {
      _ = executePoolAgingEpoch(
        space: harness.space, directory: &harness.directoryPointer.pointee,
        withPoolSegment: { index, body in
          guard index == harness.poolSegment else { return false }
          body(&harness.poolPointer.pointee)
          return true
        })
    }

    var publishedFrames = 0
    let publisher: SwapSlotPublisher = {
      input, logical, tagged, codec, writeLedger, writeKey, writeNonce in
      let slot = swapWriteFrame(
        ledger: &writeLedger, key: writeKey, compressed: input,
        logicalBytes: logical, tagged: tagged, codec: codec,
        swapOutput: { slot in
          guard slot >= 0, slot < PressurePassHarness.swapSlotCount,
            let base = harness.swapImage.baseAddress
          else { return nil }
          return UnsafeMutableBufferPointer(
            start: (base + slot * PressurePassHarness.swapStride).assumingMemoryBound(to: UInt8.self),
            count: PressurePassHarness.swapStride)
        },
        nonceScratch: writeNonce)
      if slot != nil { publishedFrames += 1 }
      return slot
    }
    let swap = harness.runPass(
      clock: &clock, freePages: 2, watermarks: marks, freePagesAfter: 10,
      swapPublisher: publisher)
    XCTAssertEqual(publishedFrames, 4)
    XCTAssertEqual(swap.outcome.swapped, 4)
    for page in 0..<4 {
      XCTAssertEqual(harness.space.faultBacking(object, page: page), .swapped)
    }
  }

  /// The measured pressure pass composes swap-file growth with write-out in
  /// the same rung: occupied initial capacity triggers extension before the
  /// victim batch, and the newly published slots carry compressed pages whose
  /// ownership still changes through the virt transfer edge.
  func testPressurePassGrowsSwapFileBeforeInheritingIntoSwap() {
    guard let harness = PressurePassHarness(publishedSwapSlots: 4),
      let marks = passWatermarks(),
      let geometry = SwapFileGeometry(stride: 4096, slots: 4, ceiling: 8),
      var governor = SwapFileGovernor(device: .server, geometry: geometry)
    else { return XCTFail("fixture") }
    guard let object = harness.space.create(kind: .anonymous, pages: 4) else {
      return XCTFail("create")
    }
    for page in 0..<4 {
      XCTAssertTrue(harness.writePage(object, page: page, marker: UInt8(0x70 + page)))
    }
    for _ in 0..<5 { executeResidentAgingEpoch(space: harness.space) }

    var clock = AgingClock()
    let compression = harness.runPass(
      clock: &clock, freePages: 2, watermarks: marks, freePagesAfter: 10)
    XCTAssertEqual(compression.outcome.compressed, 4)
    for _ in 0..<7 {
      _ = executePoolAgingEpoch(
        space: harness.space, directory: &harness.directoryPointer.pointee,
        withPoolSegment: { index, body in
          guard index == harness.poolSegment else { return false }
          body(&harness.poolPointer.pointee)
          return true
        })
    }

    // Every initially published slot is already backing other compressed
    // memory. Growth therefore has to happen before this pass's write-out can
    // produce anything, not after conversion has already selected slots.
    for _ in 0..<4 {
      XCTAssertNotNil(harness.ledgerPointer.pointee.publish(
        compressedBytes: 16, logicalBytes: 4096, tagged: false, codec: .lz4Reclaim))
    }
    var growth: [(slots: UInt64, bytes: UInt64)] = []
    let swap = withUnsafeMutablePointer(to: &governor) { governorPointer in
      harness.runPass(
        clock: &clock, freePages: 2, watermarks: marks, freePagesAfter: 10,
        swapFileGovernor: governorPointer,
        extendSwapFile: { slots, bytes in
          growth.append((slots, bytes))
          return true
        })
    }
    XCTAssertEqual(growth.count, 1)
    XCTAssertEqual(growth.first?.slots, 8)
    XCTAssertEqual(swap.outcome.compressed, 0)
    XCTAssertEqual(swap.outcome.swapped, 4)
    for page in 0..<4 {
      XCTAssertEqual(harness.space.faultBacking(object, page: page), .swapped)
    }
    XCTAssertEqual(harness.ledgerPointer.pointee.publishedSlotCount(), 8)
    XCTAssertEqual(governor.geometry.slots, 8)
  }

  /// Reclamation and background recompression are both aging consumers, but
  /// they are not two aging epochs. The first unified turn halve-ages cold
  /// compressed memory once before availability and victim selection; the next
  /// turn continues the full one-owner conversion quantum without aging again,
  /// so the second replacement carries the same inherited age as the first.
  func testPressureMaintenanceSharesOneAgingEpochAndContinuationDoesNotAgeAgain() {
    guard let harness = PressurePassHarness(), let marks = passWatermarks() else {
      return XCTFail("fixture")
    }
    guard let object = harness.space.create(kind: .anonymous, pages: 2) else {
      return XCTFail("create")
    }
    for page in 0..<2 {
      XCTAssertTrue(harness.writePage(object, page: page, marker: UInt8(0x60 + page)))
    }

    let compressionMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { compressionMemory.deallocate() }
    let compressionScratch = UnsafeMutableBufferPointer(start: compressionMemory, count: 4096)
    for page in 0..<2 {
      XCTAssertTrue(
        harness.space.compressPage(
          object, page: page, tagged: false, scratch: compressionScratch,
          pool: &harness.poolPointer.pointee, table: &harness.tablePointer.pointee))
    }
    guard let source0 = harness.space.compressedReference(object, page: 0),
      let source1 = harness.space.compressedReference(object, page: 1)
    else { return XCTFail("compressed sources") }

    for _ in 0..<6 {
      _ = executeCompressedSegmentAgingEpoch(
        segment: &harness.poolPointer.pointee,
        segmentIndex: harness.poolSegment,
        directory: &harness.directoryPointer.pointee)
    }
    guard let ageBefore0 = harness.poolPointer.pointee.accessAge(source0),
      let ageBefore1 = harness.poolPointer.pointee.accessAge(source1)
    else { return XCTFail("source ages") }
    XCTAssertEqual(ageBefore0, ageBefore1)

    var state = VirtPressureMaintenanceState()
    let first = harness.runMaintenancePass(
      state: &state, freePages: 10, watermarks: marks,
      freePagesAfter: 10, recompressionBlocks: 1)

    XCTAssertTrue(first.reclaim.ranAgingEpoch)
    XCTAssertEqual(first.reclaim.plan.goal, 0)
    XCTAssertEqual(first.reclaim.outcome.produced, 0)
    XCTAssertEqual(first.recompression?.cause, .agingEpoch)
    XCTAssertEqual(first.recompression?.aging?.segmentsAged, 1)
    XCTAssertEqual(first.recompression?.pass.recompressed, 1)
    XCTAssertTrue(state.recompressionContinuationPending)

    let second = harness.runMaintenancePass(
      state: &state, freePages: 10, watermarks: marks,
      freePagesAfter: 10, recompressionBlocks: 1)

    XCTAssertFalse(second.reclaim.ranAgingEpoch)
    XCTAssertEqual(second.recompression?.cause, .continuation)
    XCTAssertNil(second.recompression?.aging)
    XCTAssertEqual(second.recompression?.pass.recompressed, 1)

    guard let replacement0 = harness.space.compressedReference(object, page: 0),
      let replacement1 = harness.space.compressedReference(object, page: 1)
    else { return XCTFail("replacements") }
    XCTAssertNotEqual(replacement0, source0)
    XCTAssertNotEqual(replacement1, source1)
    XCTAssertEqual(harness.poolPointer.pointee.codec(replacement0), .zstdLevel1Background)
    XCTAssertEqual(harness.poolPointer.pointee.codec(replacement1), .zstdLevel1Background)

    // Six pre-pass epochs left both sources at the same age. The unified
    // pass's one additional epoch halves that age once; continuation of the
    // conversion debt is not another epoch, so both replacements inherit the
    // same age. A second halving here would be observable as a lower age.
    let expectedAge = ageBefore0 / 2
    XCTAssertEqual(harness.poolPointer.pointee.accessAge(replacement0), expectedAge)
    XCTAssertEqual(harness.poolPointer.pointee.accessAge(replacement1), expectedAge)
  }

  /// Background shard evacuation shares the unified maintenance turn: one
  /// aging epoch leaves the hot noise blocks below the recompression threshold,
  /// so recompression proves its victim class empty and the unused fixed
  /// quantum begins packing the fragmented victim shard. One-block quanta
  /// continue on later non-aging turns against exactly the same victim; the
  /// final move cannot itself prove exhaustion because the fixed scan ended,
  /// so one empty-victim confirmation quantum clears the continuation.
  /// Compressed identities remain valid without any backing retargeting.
  func testPressureMaintenanceEvacuatesFragmentedShardInSharedQuantum() {
    guard let harness = PressurePassHarness(poolShardCount: 3), let marks = passWatermarks()
    else { return XCTFail("fixture") }

    let frame = makeEvacuationNoiseFrame(seed: 41)
    var references: [CompressedPage] = []
    for _ in 0..<12 {
      guard let stored = harness.poolPointer.pointee.store(
        frame, tagged: false, table: &harness.tablePointer.pointee)
      else { return XCTFail("store compressed noise") }
      references.append(stored)
    }
    let victimOccupants = references.filter {
      harness.poolPointer.pointee.storageShard(of: $0) == 0
    }
    guard victimOccupants.count >= 2 else {
      return XCTFail("fixed geometry did not populate victim shard")
    }
    let keptVictimOccupants = Array(victimOccupants.prefix(2))
    for reference in victimOccupants.dropFirst(2) {
      XCTAssertTrue(harness.poolPointer.pointee.discard(reference))
    }
    XCTAssertTrue(
      noteCompressedSegmentAccounting(
        directory: &harness.directoryPointer.pointee,
        segmentIndex: harness.poolSegment,
        segment: harness.poolPointer.pointee))

    var state = VirtPressureMaintenanceState()
    let first = harness.runMaintenancePass(
      state: &state, freePages: 10, watermarks: marks,
      freePagesAfter: 10, recompressionBlocks: 1)

    XCTAssertTrue(first.reclaim.ranAgingEpoch)
    XCTAssertEqual(first.reclaim.plan.goal, 0)
    XCTAssertEqual(first.recompression?.cause, .agingEpoch)
    XCTAssertEqual(first.recompression?.pass.attempted, 0)
    XCTAssertEqual(first.evacuation?.segment, harness.poolSegment)
    XCTAssertEqual(first.evacuation?.pass.victim, 0)
    XCTAssertEqual(first.evacuation?.pass.movement.failed, 0)
    XCTAssertEqual(first.evacuation?.pass.movement.moved, 1)
    XCTAssertEqual(first.evacuation?.pass.movement.exhaustedVictim, false)
    XCTAssertEqual(first.evacuation?.continuationPending, true)
    XCTAssertTrue(state.evacuationContinuationPending)
    XCTAssertNotEqual(harness.poolPointer.pointee.shardUsedBytes(0), 0)

    let second = harness.runMaintenancePass(
      state: &state, freePages: 10, watermarks: marks,
      freePagesAfter: 10, recompressionBlocks: 1)

    XCTAssertFalse(second.reclaim.ranAgingEpoch)
    XCTAssertNil(second.recompression)
    XCTAssertEqual(second.evacuation?.continued, true)
    XCTAssertEqual(second.evacuation?.segment, harness.poolSegment)
    XCTAssertEqual(second.evacuation?.pass.victim, 0)
    XCTAssertEqual(second.evacuation?.pass.movement.moved, 1)
    XCTAssertEqual(second.evacuation?.pass.movement.exhaustedVictim, false)
    XCTAssertEqual(second.evacuation?.continuationPending, true)
    XCTAssertTrue(state.evacuationContinuationPending)
    XCTAssertEqual(harness.poolPointer.pointee.shardUsedBytes(0), 0)

    let third = harness.runMaintenancePass(
      state: &state, freePages: 10, watermarks: marks,
      freePagesAfter: 10, recompressionBlocks: 1)

    XCTAssertFalse(third.reclaim.ranAgingEpoch)
    XCTAssertNil(third.recompression)
    XCTAssertEqual(third.evacuation?.continued, true)
    XCTAssertEqual(third.evacuation?.pass.victim, 0)
    XCTAssertEqual(third.evacuation?.pass.movement.attempted, 0)
    XCTAssertEqual(third.evacuation?.pass.movement.exhaustedVictim, true)
    XCTAssertEqual(third.evacuation?.continuationPending, false)
    XCTAssertFalse(state.evacuationContinuationPending)
    for reference in keptVictimOccupants {
      XCTAssertNotNil(harness.poolPointer.pointee.references(reference))
      XCTAssertNotEqual(harness.poolPointer.pointee.storageShard(of: reference), 0)
    }
  }

  /// An idle pass above the target owes nothing: no aging-independent work,
  /// no mechanism invocation, no production.
  func testIdlePassAboveTargetReclaimsNothing() {
    guard let harness = PressurePassHarness(), let marks = passWatermarks() else {
      return XCTFail("fixture")
    }
    guard let object = harness.space.create(kind: .anonymous, pages: 2) else {
      return XCTFail("create")
    }
    for page in 0..<2 {
      XCTAssertTrue(harness.writePage(object, page: page, marker: 0x21))
    }
    for _ in 0..<5 { executeResidentAgingEpoch(space: harness.space) }

    var clock = AgingClock()
    let report = harness.runPass(
      clock: &clock, freePages: 10, watermarks: marks, freePagesAfter: 10)

    XCTAssertEqual(report.plan.goal, 0)
    XCTAssertEqual(report.plan.count, 0)
    XCTAssertEqual(report.outcome.produced, 0)
    XCTAssertEqual(harness.space.compressionReclaimCandidateCount(), 2)
  }
}
