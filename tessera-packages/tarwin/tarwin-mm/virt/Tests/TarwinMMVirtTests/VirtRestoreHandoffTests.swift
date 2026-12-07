import TarwinMM
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

private final class CompressedPoolAccountingRecorder {
  var publications: [(segment: UInt64, liveBytes: UInt64, liveBlocks: UInt64)] = []
}

/// Fixed production backing-provider storage for restoration tests. The swap
/// image is test backing store bytes; compression, authentication, ledger
/// generations and object restoration are the production components.
private final class RestoreBackingProviderHarness {
  let poolBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
  let compressedSlots = UnsafeMutableBufferPointer<CompressedSlot>.allocate(capacity: 4)
  let swapSlots = UnsafeMutableBufferPointer<SwapSlot>.allocate(capacity: 4)
  let swapImage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 4096, alignment: 16)
  let keyBytes = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 32)
  let frameScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096 + 512)
  let compressedScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4096)
  let nonceScratch = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 24)
  let tableEntries = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 4096)
  let poolPointer = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
  let ledgerPointer = UnsafeMutablePointer<SwapLedger>.allocate(capacity: 1)
  let keyPointer = UnsafeMutablePointer<BootSwapKey>.allocate(capacity: 1)
  let tablePointer = UnsafeMutablePointer<PageMatchTable>.allocate(capacity: 1)
  let workspacePointer = UnsafeMutablePointer<ZstdWorkspace>.allocate(capacity: 1)
  let accounting: CompressedPoolAccountingRecorder
  let providers: MemoryBackingProviders

  init?() {
    poolBytes.initializeMemory(as: UInt8.self, repeating: 0)
    compressedSlots.initialize(repeating: CompressedSlot())
    swapSlots.initialize(repeating: SwapSlot())
    swapImage.initializeMemory(as: UInt8.self, repeating: 0)
    keyBytes.initialize(repeating: 0x53)
    frameScratch.initialize(repeating: 0)
    compressedScratch.initialize(repeating: 0)
    nonceScratch.initialize(repeating: 0)
    tableEntries.initialize(repeating: 0)
    let poolStorage = UnsafeMutableBufferPointer(
      start: poolBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), count: poolBytes.count)
    guard let pool = CompressedSegment(
      identity: 41, storage: poolStorage, slots: compressedSlots),
      let key = BootSwapKey(key: keyBytes),
      let table = PageMatchTable(tableEntries)
    else { return nil }
    poolPointer.initialize(to: consume pool)
    ledgerPointer.initialize(to: SwapLedger(slots: swapSlots))
    keyPointer.initialize(to: consume key)
    tablePointer.initialize(to: table)
    workspacePointer.initialize(to: ZstdWorkspace())
    let ledger = ledgerPointer
    let image = swapImage
    let stride = 4096
    let recorder = CompressedPoolAccountingRecorder()
    accounting = recorder
    providers = MemoryBackingProviders(
      compressedPool: poolPointer, swapLedger: ledgerPointer,
      swapKey: UnsafePointer(keyPointer),
      frameScratch: frameScratch, compressedScratch: compressedScratch,
      nonceScratch: nonceScratch,
      swapInput: { slot in
        guard slot >= 0, slot < 4, let metadata = ledger.pointee.metadata(slot),
          let base = image.baseAddress
        else { return nil }
        return UnsafeRawBufferPointer(
          start: base + slot * stride, count: metadata.compressedBytes)
      },
      swapOutput: { slot in
        guard slot >= 0, slot < 4, let base = image.baseAddress else { return nil }
        return UnsafeMutableBufferPointer(
          start: (base + slot * stride).assumingMemoryBound(to: UInt8.self), count: stride)
      },
      matchTable: tablePointer, zstdWorkspace: workspacePointer,
      compressedPoolAccounting: { segment, liveBytes, liveBlocks in
        recorder.publications.append((segment: segment, liveBytes: liveBytes, liveBlocks: liveBlocks))
      })
  }

  deinit {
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
    compressedSlots.deinitialize()
    compressedSlots.deallocate()
    poolBytes.deallocate()
  }
}

/// Heap-owned memory composition fixture. The composition and all memory-owner
/// storage outlive the initializer, matching the ownership shape of the
/// production memory composition rather than borrowing stack arrays across a
/// restoration operation.
private final class RestoreCompositionHarness {
  let backing: RestoreBackingProviderHarness
  let objectRecords = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: 2)
  let entryRecords = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(capacity: 2)
  let pageRecords = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: 4)
  let memoryBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 4096, alignment: 4096)
  let memoryIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
  let bindings = UnsafeMutableBufferPointer<MemoryComposition.Binding>.allocate(capacity: 1)
  let internalObjects = UnsafeMutableBufferPointer<MemoryComposition.InternalObject>.allocate(capacity: 1)
  let compositionPointer = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)
  private(set) var object: MemoryObjectHandle?
  private(set) var expectedIdentity = VirtBackingIdentity.inactive

  var memory: MemoryComposition {
    _read { yield compositionPointer.pointee }
  }

  init?(swapped: Bool) {
    guard let backing = RestoreBackingProviderHarness() else { return nil }
    self.backing = backing
    objectRecords.initialize(repeating: MemoryObjectRecord())
    entryRecords.initialize(repeating: MemoryObjectPage())
    pageRecords.initialize(repeating: MemoryPageSlot())
    memoryBytes.initializeMemory(as: UInt8.self, repeating: 0)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    bindings.initialize(repeating: MemoryComposition.Binding())
    internalObjects.initialize(repeating: MemoryComposition.InternalObject())

    guard let objectSpace = MemoryObjectSpace(
      objects: objectRecords, entries: entryRecords, pages: pageRecords,
      bytes: memoryBytes, index: memoryIndex, pageCapacity: 1, pageSize: 4096),
      let created = objectSpace.create(kind: .anonymous, pages: 1)
    else { return nil }
    object = created
    var first: UInt8 = 0x33
    guard withUnsafeBytes(of: &first, { objectSpace.write(created, offset: 0, from: $0) }),
      objectSpace.compressPage(
        created, page: 0, tagged: false, scratch: backing.compressedScratch,
        pool: &backing.poolPointer.pointee, table: &backing.tablePointer.pointee)
    else { return nil }
    if swapped {
      guard objectSpace.swapOutCompressedPage(
        created, page: 0, ledger: &backing.ledgerPointer.pointee,
        key: backing.keyPointer.pointee, pool: &backing.poolPointer.pointee,
        compressedScratch: backing.compressedScratch,
        swapOutput: backing.providers.swapOutput,
        nonceScratch: backing.nonceScratch)
      else { return nil }
    }
    guard let before = objectSpace.backingIdentity(of: created, page: 0) else { return nil }
    expectedIdentity = virtBackingIdentity(of: before, object: created, page: 0)
    let composition = MemoryComposition(
      objects: objectSpace, bindings: bindings, internalObjects: internalObjects,
      backingProviders: backing.providers)
    compositionPointer.initialize(to: composition)
  }

  deinit {
    compositionPointer.deinitialize(count: 1)
    compositionPointer.deallocate()
    internalObjects.deinitialize()
    internalObjects.deallocate()
    bindings.deinitialize()
    bindings.deallocate()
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
}

private func withRestoreDirector(
  _ body: (borrowing VirtFaultDirector) -> Void
) {
  var shareRecords = [VirtShareRecord](repeating: VirtShareRecord(), count: 8)
  var shareState = VirtShareIndexState()
  var handoffRecords = [VirtHandoffRecord](repeating: VirtHandoffRecord(), count: 8)
  var handoffState = VirtHandoffIndexState()
  var transactions = [VirtFaultTransactionRecord](repeating: VirtFaultTransactionRecord(), count: 4)
  var transactionState = VirtFaultTransactionIndexState()
  shareRecords.withUnsafeMutableBufferPointer { shareBuffer in
    handoffRecords.withUnsafeMutableBufferPointer { handoffBuffer in
      transactions.withUnsafeMutableBufferPointer { transactionBuffer in
        let shares = VirtShareIndex(records: shareBuffer, state: &shareState)
        let handoffs = VirtHandoffLedger(records: handoffBuffer, state: &handoffState)
        let director = VirtFaultDirector(
          transactions: transactionBuffer, transactionState: &transactionState,
          shares: shares, handoffs: handoffs)
        body(director)
      }
    }
  }
}

final class VirtRestoreHandoffTests: XCTestCase {
  private func assertRestoredByte(_ composition: borrowing MemoryComposition, object: MemoryObjectHandle) {
    XCTAssertEqual(composition.objects.faultBacking(object, page: 0), .resident)
    var output: UInt8 = 0
    let read = withUnsafeMutableBytes(of: &output) {
      composition.objects.read(object, offset: 0, into: $0)
    }
    XCTAssertTrue(read)
    XCTAssertEqual(output, 0x33)
  }

  func testCompressedRestorationConsumesExactBackingAndReturnsResidentReplacement() {
    guard let fixture = RestoreCompositionHarness(swapped: false) else {
      return XCTFail("compressed restoration fixture")
    }
    guard let object = fixture.object else { return XCTFail("fixture object") }
    let expected = fixture.expectedIdentity
    guard expected.backing.kind == .compressedBlock else {
      return XCTFail("fixture must begin compressed")
    }
    let completion = executeVirtRestoreCompletion(
      composition: fixture.memory, object: object, page: 0,
      expectedIdentity: expected, operation: .decompress)
    guard case .resolvedWithoutLease(let replacement, false) = completion else {
      return XCTFail("compressed restoration must resolve without a pager lease")
    }
    XCTAssertEqual(replacement.backing.kind, .residentFrame)
    XCTAssertEqual(replacement.object, expected.object)
    XCTAssertEqual(replacement.page, expected.page)
    assertRestoredByte(fixture.memory, object: object)
    // Restoration went through composition ownership, so the compressed-pool
    // accounting edge observed the block leaving the pool instead of keeping
    // a stale live-block total for reclaim victim selection.
    guard let publication = fixture.backing.accounting.publications.last else {
      return XCTFail("restoration never republished compressed-pool accounting")
    }
    XCTAssertEqual(publication.segment, 41)
    XCTAssertEqual(publication.liveBlocks, 0)
    XCTAssertEqual(publication.liveBytes, 0)
  }

  func testDirectorRestorationCompletesTheCompressedBackingEpoch() {
    guard let fixture = RestoreCompositionHarness(swapped: false) else {
      return XCTFail("compressed restoration fixture")
    }
    guard let object = fixture.object else { return XCTFail("fixture object") }
    let expected = fixture.expectedIdentity
    withRestoreDirector { director in
      let consumer = VirtConsumer.cpu(addressSpace: 91)
      let lookup = VirtMappingLookup.mapping(
        VirtMappingSnapshot(
          base: 0x1000, size: 4096, readable: true, writable: true, executable: false,
          backing: VirtBackingSnapshot(
            identity: expected, kind: .compressed, exclusive: false), mappingEpoch: 1))
      let request = VirtFaultRequest(
        consumer: consumer, address: 0x1000, access: .read, origin: .user,
        cause: .translation, userBits: 47, pageSize: 4096, architecture: .x64)
      guard case .transaction(let transaction, .restoreBacking(.decompress, expected)) = director.begin(
        request, lookup: lookup)
      else { return XCTFail("compressed fault must offer decompression") }
      XCTAssertEqual(director.handoffs.snapshot(of: expected)?.mutation, .decompressionRestore)

      guard let advance = performVirtBackingRestoration(
        director: director, transaction: transaction, composition: fixture.memory,
        object: object, page: 0, expectedIdentity: expected, operation: .decompress,
        mappingEpoch: 1)
      else { return XCTFail("started restoration must finish through the director") }
      XCTAssertEqual(advance.handoff?.identity, expected)
      guard case .publish(let replacement, let publication) = advance.step else {
        return XCTFail("completed decompression must offer resident publication")
      }
      XCTAssertEqual(replacement.backing.kind, .residentFrame)
      XCTAssertEqual(publication.permission, .readOnly)
      XCTAssertNil(director.handoffs.snapshot(of: expected))
      assertRestoredByte(fixture.memory, object: object)
    }
  }

  func testSwapRestorationConsumesExactGenerationAndReturnsResidentReplacement() {
    guard let fixture = RestoreCompositionHarness(swapped: true) else {
      return XCTFail("swap restoration fixture")
    }
    guard let object = fixture.object else { return XCTFail("fixture object") }
    let expected = fixture.expectedIdentity
    guard expected.backing.kind == .swapSlot else {
      return XCTFail("fixture must begin swapped")
    }
    let completion = executeVirtRestoreCompletion(
      composition: fixture.memory, object: object, page: 0,
      expectedIdentity: expected, operation: .swapIn)
    guard case .resolvedWithoutLease(let replacement, false) = completion else {
      return XCTFail("swap restoration must resolve without a pager lease")
    }
    XCTAssertEqual(replacement.backing.kind, .residentFrame)
    assertRestoredByte(fixture.memory, object: object)
  }

  func testStaleBackingEntryEvidenceFailsWithoutConsumingStorage() {
    guard let fixture = RestoreCompositionHarness(swapped: false) else {
      return XCTFail("stale restoration fixture")
    }
    guard let object = fixture.object else { return XCTFail("fixture object") }
    let expected = fixture.expectedIdentity
    let stale = VirtBackingIdentity(
      object: expected.object + 1, page: expected.page, backing: expected.backing)
    XCTAssertEqual(
      executeVirtRestoreCompletion(
        composition: fixture.memory, object: object, page: 0,
        expectedIdentity: stale, operation: .decompress),
      .failed)
    XCTAssertEqual(fixture.memory.objects.faultBacking(object, page: 0), .compressed)
  }
}
