import TRFS
import TRFSKernel
import TarwinMM
import TarwinMMVirt
import TarwinMMVirtReclaim
import XCTest

private func withProviderTestFileSpace(
  fileObject: UInt64,
  fileSize: UInt64,
  _ body: (borrowing MemoryObjectSpace, MemoryObjectHandle) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 2)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 2, pageSize: 4096)
        else { XCTFail("memory object space"); return }
        guard let file = space.create(
          kind: .file, pages: 2, fileObject: fileObject, fileSize: fileSize)
        else { XCTFail("file object"); return }
        body(space, file)
      }
    }
  }
}

private func resolveProviderTestFileFault(
  _ space: borrowing MemoryObjectSpace,
  _ file: MemoryObjectHandle,
  pin: @escaping FilePagePin,
  unpin: @escaping FilePageUnpin,
  upgrade: @escaping FilePageUpgrade,
  writable: Bool = false,
  page: Int = 0
) -> ObjectFaultResolution? {
  var compressedBytes = [UInt8](repeating: 0, count: 4096)
  var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 2)
  var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
  let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
  let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
  let frameMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
  let compressedMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
  defer {
    keyMemory.deallocate()
    nonceMemory.deallocate()
    frameMemory.deallocate()
    compressedMemory.deallocate()
  }
  keyMemory.initialize(repeating: 0x4b, count: 32)
  return compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
    compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
      swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer -> ObjectFaultResolution? in
        guard var pool = CompressedSegment(
          identity: 91, storage: poolStorage, slots: compressedSlotBuffer)
        else { XCTFail("compressed pool"); return nil }
        var ledger = SwapLedger(slots: swapSlotBuffer)
        let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
        guard let key = BootSwapKey(key: keyBuffer)
        else { XCTFail("swap key"); return nil }
        let frameScratch = UnsafeMutableBufferPointer(start: frameMemory, count: 4224)
        let compressedScratch = UnsafeMutableBufferPointer(start: compressedMemory, count: 4224)
        let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
        return space.resolveFault(
          file, page: page, writable: writable, frameScratch: frameScratch,
          compressedPool: &pool, ledger: &ledger, key: key,
          swapInput: { _ in nil }, compressedScratch: compressedScratch,
          nonceScratch: nonceScratch, pinFilePage: pin, unpinFilePage: unpin,
          upgradeFilePage: upgrade)
      }
    }
  }
}

private func admitProviderTestTranslation(
  _ director: borrowing VirtFaultDirector,
  identity: VirtBackingIdentity,
  lease: VirtPagerLease
) -> Bool {
  guard let handoff = director.handoffs.openForPublication(
    identity, kind: .fileShared, lease: lease),
    director.handoffs.publish(handoff, write: false),
    director.shares.insert(
      identity, consumer: .cpu(addressSpace: 730), virtualAddress: 0x40_0000,
      write: false, execute: false) != nil
  else { return false }
  return true
}

private func withProviderTestDirector(
  _ body: (borrowing VirtFaultDirector) -> Void
) {
  var shareRecords = [VirtShareRecord](repeating: VirtShareRecord(), count: 16)
  var shareState = VirtShareIndexState()
  var handoffRecords = [VirtHandoffRecord](repeating: VirtHandoffRecord(), count: 4)
  var handoffState = VirtHandoffIndexState()
  var transactions = [VirtFaultTransactionRecord](repeating: VirtFaultTransactionRecord(), count: 1)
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

final class FilePagerProviderTests: XCTestCase {
  private typealias PagerState = KernelTrfsFilePagerProviderState<Mapper.Store>

  /// Make a real TRFS file of two pages behind the kernel pager and acquire
  /// its exact file-memory version. Returning the object ID separately lets
  /// the memory-object fixture patch the ID into its file object: object
  /// creation records file backing immutably, so the fixture cannot invent a
  /// different identity after creation.
  private func makePagerFixture()
    -> (host: CallHost, mapper: Mapper, memory: FileMemory, object: UInt64,
      state: PagerState, providers: KernelTrfsFilePagerProviders, expected: [UInt8])?
  {
    let host = CallHost()
    let mapper = Mapper(host)
    let merge = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { merge.deallocate() }
    guard let object = host.mounted?.volume.create(1, name: [112], kind: .file)
    else { return nil }
    let expected = (0..<8192).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
    let written = expected.withUnsafeBufferPointer { bytes in
      TrfsFileData.write(
        volume: &host.mounted!.volume, file: object, offset: 0,
        bytes: UnsafeRawBufferPointer(bytes), mergePage: merge)
    }
    guard written == 8192, let root = host.mounted?.volume.snapshot,
      let memory = host.memory.pointee.acquire(
        volume: CallHost.volume, mount: CallHost.mount, object: object,
        root: root, size: 8192, writable: true)
    else { return nil }
    let state = unsafe KernelTrfsFilePagerProviderState(pager: mapper.state)
    let providers = unsafe kernelTrfsFilePagerProviders(state: state)
    return (host, mapper, memory, object, state, providers, expected)
  }

  private func finish(_ mapper: Mapper, _ memory: FileMemory) {
    mapper.unmap(memory)
  }

  /// The retainable provider closures are the production pager itself: a
  /// fault through object memory loads TRFS bytes into the cache, eviction
  /// releases the exact lease back to that cache, and a later fault repins
  /// the same file contents as a file-backed hole. No mock pager or parallel
  /// lease implementation participates.
  func testProviderWiredEvictionReturnsRealTrfsLeaseAndRefaults() {
    guard let fixture = makePagerFixture() else { return XCTFail("pager fixture") }
    defer { finish(fixture.mapper, fixture.memory) }
    withProviderTestFileSpace(fileObject: fixture.memory.id, fileSize: fixture.memory.size) { space, realFile in

      XCTAssertEqual(
        resolveProviderTestFileFault(
          space, realFile, pin: fixture.providers.pin,
          unpin: fixture.providers.unpin, upgrade: fixture.providers.upgrade),
        .mapReadOnly)
      guard let before = space.backingIdentity(of: realFile, page: 0)
      else { return XCTFail("lease backing") }
      XCTAssertEqual(before.storage, .fileLease)
      XCTAssertEqual(space.cleanFileReclaimCandidateCount(), 1)

      var revocations: [(object: MemoryObjectHandle, pages: Range<Int>)] = []
      let report = executeKernelTrfsCleanFileEvictionBatch(
        space: space, pages: 1, pager: fixture.state,
        revokeTranslations: { object, pages in
          revocations.append((object: object, pages: pages))
          return true
        })
      XCTAssertEqual(report.invocations, 1)
      XCTAssertEqual(report.evicted, 1)
      XCTAssertEqual(report.candidatesBefore, 1)
      XCTAssertEqual(report.candidatesAfter, 0)
      XCTAssertFalse(report.blocked)
      XCTAssertEqual(revocations.count, 1)
      XCTAssertEqual(revocations.first?.object, realFile)
      XCTAssertEqual(revocations.first?.pages, 0..<1)
      XCTAssertEqual(space.backingIdentity(of: realFile, page: 0)?.storage, .fileHole)
      XCTAssertEqual(space.cleanFileReclaimCandidateCount(), 0)

      XCTAssertEqual(
        resolveProviderTestFileFault(
          space, realFile, pin: fixture.providers.pin,
          unpin: fixture.providers.unpin, upgrade: fixture.providers.upgrade),
        .mapReadOnly)
      guard let after = space.backingIdentity(of: realFile, page: 0)
      else { return XCTFail("repinned backing") }
      XCTAssertEqual(after.storage, .fileLease)
      XCTAssertNotEqual(after.leaseToken, before.leaseToken)
      guard let frame = fixture.mapper.frames.mapping(after.leasePhysical)
      else { return XCTFail("cache frame") }
      XCTAssertEqual([UInt8](frame), Array(fixture.expected[0..<4096]))
      XCTAssertTrue(space.destroy(realFile, unpinFilePage: fixture.providers.unpin))
    }
  }

  /// A nonzero object page reaches the production pager as the matching
  /// nonzero file offset. This is the integration boundary at which object
  /// memory's page-number arithmetic is handed to TRFS; the bytes prove no
  /// zero-offset or page-index substitution occurred in the retainable
  /// provider closure.
  func testProviderPinPreservesNonzeroFilePageOffset() {
    guard let fixture = makePagerFixture() else { return XCTFail("pager fixture") }
    defer { finish(fixture.mapper, fixture.memory) }
    withProviderTestFileSpace(fileObject: fixture.memory.id, fileSize: fixture.memory.size) { space, realFile in
      XCTAssertEqual(
        resolveProviderTestFileFault(
          space, realFile, pin: fixture.providers.pin,
          unpin: fixture.providers.unpin, upgrade: fixture.providers.upgrade,
          page: 1),
        .mapReadOnly)
      guard let backing = space.backingIdentity(of: realFile, page: 1)
      else { return XCTFail("second-page backing") }
      XCTAssertEqual(backing.storage, .fileLease)
      guard let frame = fixture.mapper.frames.mapping(backing.leasePhysical)
      else { return XCTFail("second cache frame") }
      XCTAssertEqual([UInt8](frame), Array(fixture.expected[4096..<8192]))
      XCTAssertTrue(space.destroy(realFile, unpinFilePage: fixture.providers.unpin))
    }
  }

  /// A write fault through the same provider table atomically upgrades the
  /// exact read lease rather than dropping and repinning it. The memory
  /// object's conservative dirty evidence reaches the production pager at
  /// object destruction, and the pager's ordinary writeback stores those
  /// exact cache-frame bytes into the TRFS file.
  func testProviderWriteFaultUpgradesRealLeaseAndWritesBackDirtyFrame() {
    guard let fixture = makePagerFixture() else { return XCTFail("pager fixture") }
    defer { finish(fixture.mapper, fixture.memory) }
    withProviderTestFileSpace(fileObject: fixture.memory.id, fileSize: fixture.memory.size) { space, realFile in
      XCTAssertEqual(
        resolveProviderTestFileFault(
          space, realFile, pin: fixture.providers.pin,
          unpin: fixture.providers.unpin, upgrade: fixture.providers.upgrade),
        .mapReadOnly)
      guard let readLease = space.backingIdentity(of: realFile, page: 0)
      else { return XCTFail("read lease") }

      XCTAssertEqual(
        resolveProviderTestFileFault(
          space, realFile, pin: fixture.providers.pin,
          unpin: fixture.providers.unpin, upgrade: fixture.providers.upgrade,
          writable: true),
        .mapWritable)
      guard let writeLease = space.backingIdentity(of: realFile, page: 0)
      else { return XCTFail("write lease") }
      XCTAssertEqual(writeLease.storage, .fileLease)
      XCTAssertEqual(writeLease.leaseToken, readLease.leaseToken)
      XCTAssertEqual(writeLease.leasePhysical, readLease.leasePhysical)
      XCTAssertTrue(writeLease.leaseWritable)
      XCTAssertTrue(writeLease.leaseDirty)
      XCTAssertEqual(space.cleanFileReclaimCandidateCount(), 0)

      guard let frame = fixture.mapper.frames.mapping(writeLease.leasePhysical)
      else { return XCTFail("cache frame") }
      frame[17] = 0xd4
      XCTAssertTrue(space.destroy(realFile, unpinFilePage: fixture.providers.unpin))
      XCTAssertTrue(fixture.mapper.pager.flush(object: fixture.memory.id))

      let merge = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
      defer { merge.deallocate() }
      var output = [UInt8](repeating: 0, count: 4096)
      guard let snapshot = fixture.host.mounted?.volume.snapshot else {
        return XCTFail("writeback snapshot")
      }
      let read = output.withUnsafeMutableBufferPointer { bytes in
        TrfsFileData.read(
          volume: fixture.host.mounted!.volume, file: fixture.object, offset: 0,
          into: UnsafeMutableRawBufferPointer(bytes), mergePage: merge, in: snapshot)
      }
      XCTAssertEqual(read, 4096)
      var expected = Array(fixture.expected[0..<4096])
      expected[17] = 0xd4
      XCTAssertEqual(output, expected)
    }
  }

  /// The virt-joined adapter keeps the same production pager below the
  /// backing-transfer machine: a published translation consumer is revoked
  /// first, eviction closes the backing epoch before the pager release, and
  /// the object again becomes the exact file-backed hole it can fault in.
  func testVirtProviderEvictionRevokesAndReleasesRealTrfsLease() {
    guard let fixture = makePagerFixture() else { return XCTFail("pager fixture") }
    defer { finish(fixture.mapper, fixture.memory) }
    withProviderTestFileSpace(fileObject: fixture.memory.id, fileSize: fixture.memory.size) { space, realFile in
      XCTAssertEqual(
        resolveProviderTestFileFault(
          space, realFile, pin: fixture.providers.pin,
          unpin: fixture.providers.unpin, upgrade: fixture.providers.upgrade),
        .mapReadOnly)
      guard let before = space.backingIdentity(of: realFile, page: 0)
      else { return XCTFail("lease backing") }
      let identity = virtBackingIdentity(of: before, object: realFile, page: 0)
      let lease = VirtPagerLease(
        token: before.leaseToken, physical: before.leasePhysical,
        write: before.leaseWritable, dirty: before.leaseDirty)

      withProviderTestDirector { director in
        XCTAssertTrue(admitProviderTestTranslation(director, identity: identity, lease: lease))
        var cursor = VirtTranslationRevocationCursor()
        var invalidated = 0
        let report = executeVirtKernelTrfsCleanFileEvictionBatch(
          space: space, pages: 1, pager: fixture.state,
          director: director, revocationCursor: &cursor,
          invalidate: { entry in
            invalidated += 1
            XCTAssertEqual(entry.consumer, .cpu(addressSpace: 730))
            XCTAssertEqual(entry.virtualAddress, 0x40_0000)
            return true
          })
        XCTAssertEqual(report.invocations, 1)
        XCTAssertEqual(report.evicted, 1)
        XCTAssertEqual(report.candidatesBefore, 1)
        XCTAssertEqual(report.candidatesAfter, 0)
        XCTAssertFalse(report.blocked)
        XCTAssertEqual(report.revocationNotReady, 0)
        XCTAssertEqual(report.transferRefusals, 0)
        XCTAssertEqual(report.transferFinishRefusals, 0)
        XCTAssertEqual(report.leasesReleased, 1)
        XCTAssertEqual(invalidated, 1)
        XCTAssertEqual(space.backingIdentity(of: realFile, page: 0)?.storage, .fileHole)
        XCTAssertNil(director.handoffs.snapshot(of: identity))
        XCTAssertEqual(director.shares.activeCount(), 0)
      }

      XCTAssertEqual(
        resolveProviderTestFileFault(
          space, realFile, pin: fixture.providers.pin,
          unpin: fixture.providers.unpin, upgrade: fixture.providers.upgrade),
        .mapReadOnly)
      guard let after = space.backingIdentity(of: realFile, page: 0)
      else { return XCTFail("repinned backing") }
      XCTAssertNotEqual(after.leaseToken, before.leaseToken)
      XCTAssertTrue(space.destroy(realFile, unpinFilePage: fixture.providers.unpin))
    }
  }
}
