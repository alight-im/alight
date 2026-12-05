import TarwinMM
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

/// Fixed production backing-provider storage for backing-operation tests,
/// with a mock pager whose cache frame is ordinary pinned memory. The swap
/// image is test backing store bytes; compression, authentication, ledger
/// generations, lease validation and object resolution are the production
/// components.
private final class BackingProviderHarness {
  final class Pager {
    var cacheFrame = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    var nextToken: UInt64 = 11
    var leases: [UInt64: Bool] = [:]  // token -> writable
    var physical: UInt64 {
      UInt64(UInt(bitPattern: cacheFrame.baseAddress!))
    }

    func pin(
      object: UInt64, offset: UInt64, validBytes: UInt64, pageSize: UInt64, write: Bool
    ) -> FilePageLease {
      guard object == 7, offset == 0, validBytes != 0, pageSize == 4096 else {
        return FilePageLease(token: 0, physical: 0)
      }
      let token = nextToken
      nextToken += 1
      leases[token] = write
      return FilePageLease(token: token, physical: physical)
    }

    func upgrade(token: UInt64) -> FilePageLease {
      guard leases[token] == false else { return FilePageLease(token: 0, physical: 0) }
      leases[token] = true
      return FilePageLease(token: token, physical: physical)
    }

    func unpin(token: UInt64, dirty: Bool) {
      leases.removeValue(forKey: token)
    }

    deinit { cacheFrame.deallocate() }
  }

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
  let pager = Pager()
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
    pager.cacheFrame.initializeMemory(as: UInt8.self, repeating: 0)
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
    let pager = self.pager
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
      pinFilePage: { object, offset, validBytes, pageSize, write in
        pager.pin(
          object: object, offset: offset, validBytes: validBytes, pageSize: pageSize,
          write: write)
      },
      unpinFilePage: { token, dirty in pager.unpin(token: token, dirty: dirty) },
      upgradeFilePage: { token in pager.upgrade(token: token) })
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

/// Heap-owned memory composition fixture with four object slots of one page
/// each over six ordinary frames. The composition and all memory-owner
/// storage outlive the initializer, matching the ownership shape of the
/// production memory composition.
private final class OperationCompositionHarness {
  let backing: BackingProviderHarness
  let objectRecords = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: 8)
  let entryRecords = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(capacity: 8)
  let pageRecords = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: 6)
  let memoryBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 6 * 4096, alignment: 4096)
  let memoryIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
  let bindings = UnsafeMutableBufferPointer<MemoryComposition.Binding>.allocate(capacity: 1)
  let internalObjects = UnsafeMutableBufferPointer<MemoryComposition.InternalObject>.allocate(capacity: 1)
  let compositionPointer = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)

  var memory: MemoryComposition {
    _read { yield compositionPointer.pointee }
  }

  init?() {
    guard let backing = BackingProviderHarness() else { return nil }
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
      bytes: memoryBytes, index: memoryIndex, pageCapacity: 1, pageSize: 4096)
    else { return nil }
    let composition = MemoryComposition(
      objects: objectSpace, bindings: bindings, internalObjects: internalObjects,
      backingProviders: backing.providers)
    compositionPointer.initialize(to: composition)
  }

  func identity(of object: MemoryObjectHandle, page: Int = 0) -> VirtBackingIdentity? {
    guard let backing = memory.objects.backingIdentity(of: object, page: page) else { return nil }
    return virtBackingIdentity(of: backing, object: object, page: page)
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

private func withOperationDirector(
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

final class VirtBackingOperationTests: XCTestCase {
  private func makeAnonymous(
    in fixture: OperationCompositionHarness, initialize byte: UInt8? = nil
  ) -> MemoryObjectHandle? {
    guard let created = fixture.memory.objects.create(kind: .anonymous, pages: 1) else {
      return nil
    }
    if let byte {
      var value = byte
      guard withUnsafeBytes(of: &value, { fixture.memory.objects.write(created, offset: 0, from: $0) })
      else { return nil }
    }
    return created
  }

  func testDemandZeroFillProducesExclusiveResidentReplacement() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let object = makeAnonymous(in: fixture) else { return XCTFail("object") }
    guard let expected = fixture.identity(of: object) else { return XCTFail("identity") }
    XCTAssertEqual(expected.backing.kind, .legacy)  // a hole keys into the placeholder namespace
    XCTAssertEqual(fixture.memory.objects.faultBacking(object, page: 0), .demandZero)
    let completion = executeVirtBackingOperationCompletion(
      composition: fixture.memory, object: object, page: 0,
      expectedIdentity: expected, operation: .zeroFill, writable: false, tagged: false)
    guard case .resolvedWithoutLease(let replacement, false) = completion else {
      return XCTFail("zero fill must resolve without a pager lease: \(completion)")
    }
    XCTAssertEqual(replacement.backing.kind, .residentFrame)
    XCTAssertEqual(replacement.object, expected.object)
    XCTAssertEqual(replacement.page, expected.page)
    XCTAssertNotEqual(replacement, expected)
    XCTAssertEqual(fixture.memory.objects.faultBacking(object, page: 0), .resident)
  }

  func testCopyOnWriteCarriesBytesToAPrivateFrame() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let object = makeAnonymous(in: fixture, initialize: 0x41) else {
      return XCTFail("object")
    }
    guard let clone = fixture.memory.objects.clone(object) else { return XCTFail("clone") }
    guard let expected = fixture.identity(of: object) else { return XCTFail("identity") }
    XCTAssertEqual(fixture.memory.objects.faultBacking(object, page: 0), .copyOnWrite)
    let completion = executeVirtBackingOperationCompletion(
      composition: fixture.memory, object: object, page: 0,
      expectedIdentity: expected, operation: .copyOnWrite, writable: true, tagged: false)
    guard case .resolvedWithoutLease(let replacement, false) = completion else {
      return XCTFail("copy-on-write must resolve without a pager lease: \(completion)")
    }
    XCTAssertEqual(replacement.backing.kind, .residentFrame)
    XCTAssertNotEqual(replacement, expected)
    // The copy carries the byte; the clone still reads it from the original
    // frame that was never mutated. With the copy made the clone is that
    // frame's only remaining owner, so copy-on-write ownership is spent:
    // exclusivity is ownership evidence, not a permanent write barrier.
    var output: UInt8 = 0
    XCTAssertTrue(withUnsafeMutableBytes(of: &output) {
      fixture.memory.objects.read(object, offset: 0, into: $0)
    })
    XCTAssertEqual(output, 0x41)
    XCTAssertEqual(fixture.memory.objects.faultBacking(object, page: 0), .resident)
    XCTAssertEqual(fixture.memory.objects.faultBacking(clone, page: 0), .resident)
  }

  func testCopyOnWriteRequiresSharedBackingAndTheWriteAccess() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let object = makeAnonymous(in: fixture, initialize: 0x41) else {
      return XCTFail("object")
    }
    guard fixture.memory.objects.clone(object) != nil else { return XCTFail("clone") }
    guard let expected = fixture.identity(of: object) else { return XCTFail("identity") }
    // A copy operation can only ever answer a write fault.
    XCTAssertEqual(
      executeVirtBackingOperationCompletion(
        composition: fixture.memory, object: object, page: 0,
        expectedIdentity: expected, operation: .copyOnWrite, writable: false, tagged: false),
      .failed)
    XCTAssertEqual(fixture.memory.objects.faultBacking(object, page: 0), .copyOnWrite)
  }

  func testPagerReadInstallsTheCacheLease() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let file = fixture.memory.objects.create(
      kind: .file, pages: 1, fileObject: 7, fileSize: 4096)
    else { return XCTFail("file object") }
    guard let expected = fixture.identity(of: file) else { return XCTFail("identity") }
    XCTAssertEqual(fixture.memory.objects.faultBacking(file, page: 0), .file)
    let completion = executeVirtBackingOperationCompletion(
      composition: fixture.memory, object: file, page: 0,
      expectedIdentity: expected, operation: .pagerRead, writable: false, tagged: false)
    guard case .resolvedWithLease(let replacement, let lease, false) = completion else {
      return XCTFail("pager read must resolve with a pager lease: \(completion)")
    }
    XCTAssertTrue(lease.valid)
    XCTAssertFalse(lease.write)
    XCTAssertEqual(replacement.backing.kind, .pagerLease)
    XCTAssertEqual(fixture.memory.objects.faultBacking(file, page: 0), .resident)
  }

  func testWriteUpgradeKeepsBackingIdentityAndGainsWritableAuthority() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let file = fixture.memory.objects.create(
      kind: .file, pages: 1, fileObject: 7, fileSize: 4096)
    else { return XCTFail("file object") }
    guard let holeIdentity = fixture.identity(of: file) else { return XCTFail("identity") }
    // Install the read lease through the production read resolution first.
    guard case .resolvedWithLease = executeVirtBackingOperationCompletion(
      composition: fixture.memory, object: file, page: 0,
      expectedIdentity: holeIdentity, operation: .pagerRead, writable: false, tagged: false)
    else { return XCTFail("read lease installation") }
    guard let leased = fixture.identity(of: file) else { return XCTFail("leased identity") }
    let completion = executeVirtBackingOperationCompletion(
      composition: fixture.memory, object: file, page: 0,
      expectedIdentity: leased, operation: .pagerWriteUpgrade, writable: true, tagged: false)
    guard case .resolvedWithLease(let replacement, let lease, false) = completion else {
      return XCTFail("write upgrade must resolve with a pager lease: \(completion)")
    }
    XCTAssertTrue(lease.write)
    XCTAssertEqual(replacement, leased)
    XCTAssertEqual(fixture.memory.objects.faultBacking(file, page: 0), .resident)
  }

  func testWriteOnFileHoleIsSuppliedAsAWritableLeaseArrival() {
    // The fault-write-on-hole shape is the lease arrival, not an in-place
    // upgrade: no read lease exists for the pager to retarget atomically,
    // so the fresh pin is minted writable and completes as a read.
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let file = fixture.memory.objects.create(
      kind: .file, pages: 1, fileObject: 7, fileSize: 4096)
    else { return XCTFail("file object") }
    guard let expected = fixture.identity(of: file) else { return XCTFail("identity") }
    let completion = executeVirtBackingOperationCompletion(
      composition: fixture.memory, object: file, page: 0,
      expectedIdentity: expected, operation: .pagerRead, writable: true, tagged: false)
    guard case .resolvedWithLease(_, let lease, false) = completion else {
      return XCTFail("write-on-hole must resolve with a pager lease: \(completion)")
    }
    XCTAssertTrue(lease.write)
  }

  func testPlannerClassifiesWriteOnHoleAsPagerReadNotWriteUpgrade() {
    let request = VirtFaultRequest(
      consumer: .cpu(addressSpace: 7), address: 0x2000, access: .write, origin: .user,
      cause: .translation, userBits: 47, pageSize: 4096, architecture: .x64)
    let identity = VirtBackingIdentity(object: 3, page: 0, backing: VirtBackingKey(kind: .legacy, primary: 99))
    let lookup = VirtMappingLookup.mapping(
      VirtMappingSnapshot(
        base: 0x2000, size: 4096, readable: true, writable: true, executable: false,
        backing: VirtBackingSnapshot(
          identity: identity, kind: .fileShared, exclusive: false),
        mappingEpoch: 4))
    guard case .resolve(let resolution) = planVirtFault(request, lookup: lookup) else {
      return XCTFail("write on a shared file hole must resolve")
    }
    XCTAssertEqual(resolution.operation, .pagerRead)
    XCTAssertEqual(resolution.revocation, .none)
    XCTAssertEqual(resolution.publication.permission, .writable)
  }

  func testPrivateFileWriteCopiesTheCachePageIntoAnonymousMemory() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let file = fixture.memory.objects.create(
      kind: .file, pages: 1, fileObject: 7, fileSize: 4096)
    else { return XCTFail("file object") }
    guard let clone = fixture.memory.objects.clone(file) else { return XCTFail("clone") }
    guard let expected = fixture.identity(of: clone) else { return XCTFail("identity") }
    fixture.backing.pager.cacheFrame[0] = 0x5a
    let completion = executeVirtBackingOperationCompletion(
      composition: fixture.memory, object: clone, page: 0,
      expectedIdentity: expected, operation: .copyPrivateFile, writable: true, tagged: false)
    guard case .resolvedWithoutLease(let replacement, false) = completion else {
      return XCTFail("private copy must resolve without a pager lease: \(completion)")
    }
    XCTAssertEqual(replacement.backing.kind, .residentFrame)
    XCTAssertNotEqual(replacement, expected)
    var output: UInt8 = 0
    XCTAssertTrue(withUnsafeMutableBytes(of: &output) {
      fixture.memory.objects.read(clone, offset: 0, into: $0)
    })
    XCTAssertEqual(output, 0x5a)
    // The shared file object keeps its own backing: the copy is private.
    XCTAssertEqual(fixture.memory.objects.faultBacking(file, page: 0), .file)
  }

  func testStaleBackingIdentityRefusesWithoutMutation() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let object = makeAnonymous(in: fixture) else { return XCTFail("object") }
    guard let expected = fixture.identity(of: object) else { return XCTFail("identity") }
    let wrong = VirtBackingIdentity(
      object: expected.object, page: expected.page,
      backing: VirtBackingKey(kind: .legacy, primary: 0xdead))
    XCTAssertEqual(
      executeVirtBackingOperationCompletion(
        composition: fixture.memory, object: object, page: 0,
        expectedIdentity: wrong, operation: .zeroFill, writable: false, tagged: false),
      .failed)
    // No mutation happened: the page is still a demand-zero hole.
    XCTAssertEqual(fixture.memory.objects.faultBacking(object, page: 0), .demandZero)
  }

  func testReplacementOperationsReportNoMemoryWhenFramesAreSpent() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    // `last` is the object whose fill must later wait for reclamation; the
    // fillers spend every ordinary frame the fixture's six-frame pool holds.
    guard let last = makeAnonymous(in: fixture) else { return XCTFail("last object") }
    var fillers = 0
    while fixture.memory.objects.freeOrdinaryPages() != 0 {
      guard let filler = makeAnonymous(in: fixture) else {
        return XCTFail("filler object \(fillers)")
      }
      guard let expected = fixture.identity(of: filler) else { return XCTFail("filler identity") }
      guard case .resolvedWithoutLease = executeVirtBackingOperationCompletion(
        composition: fixture.memory, object: filler, page: 0,
        expectedIdentity: expected, operation: .zeroFill, writable: false, tagged: false)
      else { return XCTFail("filler zero fill \(fillers)") }
      fillers += 1
      guard fillers < 8 else { return XCTFail("frame drain must terminate inside the fixture") }
    }
    guard fillers != 0 else { return XCTFail("fixture frames must be fillable at all") }
    guard let expected = fixture.identity(of: last) else { return XCTFail("identity") }
    XCTAssertEqual(
      executeVirtBackingOperationCompletion(
        composition: fixture.memory, object: last, page: 0,
        expectedIdentity: expected, operation: .zeroFill, writable: false, tagged: false),
      .noMemory)
    // Nothing was consumed: the page is still the hole it was.
    XCTAssertEqual(fixture.memory.objects.faultBacking(last, page: 0), .demandZero)
  }

  func testNoneOperationValidatesPresentBackingWithoutTouchingIt() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let object = makeAnonymous(in: fixture, initialize: 0x41) else {
      return XCTFail("object")
    }
    guard let expected = fixture.identity(of: object) else { return XCTFail("identity") }
    XCTAssertEqual(
      executeVirtBackingOperationCompletion(
        composition: fixture.memory, object: object, page: 0,
        expectedIdentity: expected, operation: .none, writable: false, tagged: false),
      .resolvedUnchanged)
    // A hole can never have been classified as already-present backing.
    guard let holeObject = makeAnonymous(in: fixture) else { return XCTFail("hole object") }
    guard let hole = fixture.identity(of: holeObject) else { return XCTFail("hole identity") }
    XCTAssertEqual(
      executeVirtBackingOperationCompletion(
        composition: fixture.memory, object: holeObject, page: 0,
        expectedIdentity: hole, operation: .none, writable: false, tagged: false),
      .failed)
    XCTAssertEqual(fixture.memory.objects.faultBacking(holeObject, page: 0), .demandZero)
  }

  func testRestorationOperationsAreRefusedByThisJoin() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let object = makeAnonymous(in: fixture) else { return XCTFail("object") }
    guard let expected = fixture.identity(of: object) else { return XCTFail("identity") }
    XCTAssertEqual(
      executeVirtBackingOperationCompletion(
        composition: fixture.memory, object: object, page: 0,
        expectedIdentity: expected, operation: .decompress, writable: false, tagged: false),
      .failed)
    XCTAssertEqual(
      executeVirtBackingOperationCompletion(
        composition: fixture.memory, object: object, page: 0,
        expectedIdentity: expected, operation: .swapIn, writable: false, tagged: false),
      .failed)
  }

  func testDirectorZeroFillCompletesBackingEpochAndOffersPublication() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let object = makeAnonymous(in: fixture) else { return XCTFail("object") }
    guard let expected = fixture.identity(of: object) else { return XCTFail("identity") }
    withOperationDirector { director in
      let consumer = VirtConsumer.cpu(addressSpace: 91)
      let lookup = VirtMappingLookup.mapping(
        VirtMappingSnapshot(
          base: 0x1000, size: 4096, readable: true, writable: true, executable: false,
          backing: VirtBackingSnapshot(
            identity: expected, kind: .demandZero, exclusive: false), mappingEpoch: 1))
      let request = VirtFaultRequest(
        consumer: consumer, address: 0x1000, access: .write, origin: .user,
        cause: .translation, userBits: 47, pageSize: 4096, architecture: .x64)
      guard case .transaction(let transaction, .restoreBacking(.zeroFill, expected)) = director.begin(
        request, lookup: lookup)
      else { return XCTFail("demand-zero fault must offer zero fill") }
      guard let advance = performVirtBackingOperation(
        director: director, transaction: transaction, composition: fixture.memory,
        object: object, page: 0, expectedIdentity: expected, operation: .zeroFill,
        writable: true, tagged: false, mappingEpoch: 1)
      else { return XCTFail("backing operation must start and finish") }
      guard case .publish(let published, let publication) = advance.step else {
        return XCTFail("successful zero fill must offer publication: \(advance.step)")
      }
      XCTAssertEqual(published.backing.kind, .residentFrame)
      XCTAssertEqual(publication.permission, .writable)
      XCTAssertEqual(fixture.memory.objects.faultBacking(object, page: 0), .resident)
    }
  }

  func testDirectorPrivateCopyCompletesTheMutationTransfer() {
    guard let fixture = OperationCompositionHarness() else { return XCTFail("fixture") }
    guard let object = makeAnonymous(in: fixture, initialize: 0x41) else {
      return XCTFail("object")
    }
    guard fixture.memory.objects.clone(object) != nil else { return XCTFail("clone") }
    guard let expected = fixture.identity(of: object) else { return XCTFail("identity") }
    withOperationDirector { director in
      let consumer = VirtConsumer.cpu(addressSpace: 91)
      let lookup = VirtMappingLookup.mapping(
        VirtMappingSnapshot(
          base: 0x1000, size: 4096, readable: true, writable: true, executable: false,
          backing: VirtBackingSnapshot(
            identity: expected, kind: .copyOnWrite, exclusive: false), mappingEpoch: 1))
      let request = VirtFaultRequest(
        consumer: consumer, address: 0x1000, access: .write, origin: .user,
        cause: .translation, userBits: 47, pageSize: 4096, architecture: .x64)
      guard case .transaction(let transaction, .revokeTranslations(_, let scope)) = director.begin(
        request, lookup: lookup)
      else { return XCTFail("copy-on-write write must revoke translations first") }
      XCTAssertEqual(scope, .allConsumers)
      // No consumers were ever published, so revocation completes at once.
      guard case .restoreBacking(.copyOnWrite, expected) = director.finishRevocation(
        transaction, complete: true)
      else { return XCTFail("revocation completion must offer the copy") }
      XCTAssertEqual(
        director.handoffs.snapshot(of: expected)?.mutation, .copyOnWrite)
      guard let advance = performVirtBackingOperation(
        director: director, transaction: transaction, composition: fixture.memory,
        object: object, page: 0, expectedIdentity: expected, operation: .copyOnWrite,
        writable: true, tagged: false, mappingEpoch: 1)
      else { return XCTFail("copy must start and finish") }
      guard case .publish = advance.step else {
        return XCTFail("successful copy must offer publication: \(advance.step)")
      }
      // The mutation transfer completed: the old shared frame's handoff is
      // the caller's release evidence, never silently dropped.
      XCTAssertNotNil(advance.handoff)
    }
  }
}
