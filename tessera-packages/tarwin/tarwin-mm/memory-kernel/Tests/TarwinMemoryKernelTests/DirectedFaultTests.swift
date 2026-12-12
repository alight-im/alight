import TarwinABI
import TarwinMM
import TarwinMMVirt
import TarwinObject
@testable import TarwinMemoryKernel
import TarwinSyscall
import XCTest

private func withDirectedFaultDirector(
  shares: Int = 16, handoffs: Int = 16, _ body: (borrowing VirtFaultDirector) -> Void
) {
  var shareRecords = [VirtShareRecord](repeating: VirtShareRecord(), count: shares)
  var shareState = VirtShareIndexState()
  var handoffRecords = [VirtHandoffRecord](repeating: VirtHandoffRecord(), count: handoffs)
  var handoffState = VirtHandoffIndexState()
  var transactions = [VirtFaultTransactionRecord](repeating: VirtFaultTransactionRecord(), count: 4)
  var transactionState = VirtFaultTransactionIndexState()
  shareRecords.withUnsafeMutableBufferPointer { shareBuffer in
    handoffRecords.withUnsafeMutableBufferPointer { handoffBuffer in
      transactions.withUnsafeMutableBufferPointer { transactionBuffer in
        let director = VirtFaultDirector(
          transactions: transactionBuffer, transactionState: &transactionState,
          shares: VirtShareIndex(records: shareBuffer, state: &shareState),
          handoffs: VirtHandoffLedger(records: handoffBuffer, state: &handoffState))
        body(director)
      }
    }
  }
}

/// Behavioral composition of the production directed CPU fault pipeline. The
/// director owns the reverse-index publication while the kernel memory owner
/// performs backing resolution in the same serialized critical section.
final class DirectedFaultTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000
  private let page: UInt64 = 4096

  private func directed(
    _ host: Host, _ client: Client, _ address: UInt64, _ access: PageFaultAccess,
    cause: PageFaultCause = .translation, preferredNode: Int? = nil,
    firstTouchCPU: Int? = nil, director: borrowing VirtFaultDirector
  ) -> PageFaultDisposition {
    host.memory.pointee.directedPageFault(
      PageFault(address: address, access: access, origin: .user, cause: cause),
      in: client.process.pointee.initialMap ?? 0, translations: host.translations,
      director: director, preferredNode: preferredNode, firstTouchCPU: firstTouchCPU
    ) { device, pasid, base, size in
      host.machine().invalidateDeviceTranslations(
        device: device, pasid: pasid, base: base, size: size)
    }
  }

  func testDirectedDemandZeroFaultResolvesAndPublishesATranslation() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    withDirectedFaultDirector { director in
      XCTAssertEqual(directed(host, client, base, .write, director: director), .resume)
    }

    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the directed fault did not publish the faulting page")
    }
    XCTAssertTrue(leaf.writable)
    XCTAssertFalse(leaf.executable)
  }

  func testDirectedDemandZeroFaultAllocatesInTheFaultingMemoryNode() {
    let host = Host(pages: 32, twoMemoryNodes: true)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    withDirectedFaultDirector { director in
      XCTAssertEqual(
        directed(host, client, base, .write, preferredNode: 1, director: director), .resume)
    }

    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the directed fault did not publish the faulting page")
    }
    let frame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(frame), 1)
  }

  /// The directed production path derives the same first-touch node from
  /// the logical processor when the trap entry supplies CPU evidence rather
  /// than a precomputed memory node.
  func testDirectedFaultDerivesMemoryNodeFromFirstTouchCPU() {
    let host = Host(pages: 32, twoMemoryNodes: true)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    withDirectedFaultDirector { director in
      XCTAssertEqual(
        directed(host, client, base, .write, firstTouchCPU: 7, director: director), .resume)
    }

    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the directed fault did not publish the faulting page")
    }
    let frame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(frame), 1)
  }

  func testDirectedFaultKeepsUnmappedAndPermissionFailuresAsExceptions() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(
      client.map(object, pages: 1, protection: Client.read, at: base).status, 0)

    withDirectedFaultDirector { director in
      guard case .exception(let unmapped) = directed(
        host, client, base + Host.pageSize, .read, director: director)
      else { return XCTFail("an unmapped directed fault must remain an exception") }
      XCTAssertEqual(unmapped.kind, .pageNotMapped)
      guard case .exception(let permission) = directed(
        host, client, base, .write, director: director)
      else { return XCTFail("a forbidden write must remain an exception") }
      XCTAssertEqual(permission.kind, .permission)
    }
    XCTAssertNil(host.translation(client.process, base))
  }

  private func slice(_ client: inout Client, _ object: UInt64, pages: UInt64, snapshot: Bool)
    -> UInt64
  {
    let made = client.memory.call(
      TarwinCall.memorySlice, [object, 0, pages * page, snapshot ? 1 : 0])
    XCTAssertEqual(made.status, 0)
    return made.first
  }

  /// Store a word the way a processor that holds a writable translation
  /// does: straight into the frame.
  private func store(_ host: Host, _ leaf: TranslationLeaf, _ value: UInt64) {
    XCTAssertTrue(leaf.writable)
    host.frameBytes.storeBytes(
      of: value, toByteOffset: Int(leaf.physical - Host.frameBase), as: UInt64.self)
  }

  private func backing(_ host: Host, _ client: Client) -> FaultBacking? {
    guard let map = client.process.pointee.initialMap,
      let mapped = host.memory.pointee.mappedPage(at: base, in: map)
    else { return nil }
    return host.composition.pointee.objects.faultBacking(mapped.object, page: mapped.page)
  }

  private func reclaim(
    _ host: Host, director: UnsafePointer<VirtFaultDirector>? = nil
  ) -> ReclaimMechanism? {
    host.memory.pointee.reclaimStep(
      device: .laptop, coldThreshold: .max, translations: host.translations,
      director: director,
      invalidateDevice: { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(
          device: device, pasid: pasid, base: base, size: size)
      })
  }

  /// Create a one-page file object bound to a pager object identity. The
  /// memory call layer's File-handle acquisition is intentionally outside
  /// this fixture; these tests exercise the memory owner's directed fault,
  /// pager-lease completion and translation publication edges directly.
  private func createFileObject(_ host: Host, object: UInt64 = 77, bytes: [UInt8])
    -> MemoryObjectHandle?
  {
    let created: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.create(
        kind: .file, pages: 1, fileObject: object, fileSize: UInt64(bytes.count))
    }
    return created ?? nil
  }

  /// Clone a file object as a private file mapping does.
  private func cloneObject(_ host: Host, _ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    let cloned: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.clone(object)
    }
    return cloned ?? nil
  }

  /// Map one object directly in the client's address space with exact rights.
  private func mapObjectDirect(
    _ host: Host, _ client: Client, _ object: MemoryObjectHandle, at address: UInt64,
    protection: MemoryProtection, writeRight: Bool, options: UInt32 = 0
  ) -> Bool {
    guard let name = client.process.pointee.initialMap,
      let slot = host.memory.pointee.slot(ofAddressSpace: name)
    else { return false }
    let placed: UInt64?? = host.memory.pointee.serialized {
      host.memory.pointee.withAddressSpace(slot) {
        $0.map(
          space: host.composition.pointee.objects, object: object, objectOffset: 0,
          size: Host.pageSize, fixedBase: nil, dynamicBase: address,
          protection: protection, writeRight: writeRight, executeRight: false, options: options)
      }
    }
    return (placed ?? nil) == address
  }

  /// Read one byte through the backing-transparent object operation.
  private func readObjectByte(_ host: Host, _ object: MemoryObjectHandle, offset: Int) -> UInt8? {
    var byte: UInt8 = 0
    let read: Bool?? = withUnsafeMutableBytes(of: &byte) { buffer in
      host.memory.pointee.serialized {
        host.composition.pointee.readObject(object, offset: offset, into: buffer)
      }
    }
    guard (read ?? nil) == true else { return nil }
    return byte
  }

  /// Load or store one byte at the host memory a published translation names.
  /// Object frames use the fixture's artificial frame physical base; pager
  /// leases are already genuine host allocation addresses.
  private func translatedBytePointer(_ host: Host, _ leaf: TranslationLeaf, offset: Int)
    -> UnsafeMutableRawPointer?
  {
    let physical = leaf.physical + UInt64(offset)
    if physical >= Host.frameBase,
      physical < Host.frameBase + UInt64(host.frameBytes.count)
    {
      return host.frameBytes.baseAddress?.advanced(by: Int(physical - Host.frameBase))
    }
    return UnsafeMutableRawPointer(bitPattern: UInt(physical))
  }

  private func storeTranslatedByte(_ host: Host, _ leaf: TranslationLeaf, offset: Int, _ byte: UInt8) {
    guard let pointer = translatedBytePointer(host, leaf, offset: offset) else {
      return XCTFail("published physical address is not host memory")
    }
    pointer.storeBytes(of: byte, as: UInt8.self)
  }

  private func loadTranslatedByte(_ host: Host, _ leaf: TranslationLeaf, offset: Int) -> UInt8? {
    translatedBytePointer(host, leaf, offset: offset)?.load(as: UInt8.self)
  }

  /// Compress the one mapped anonymous page through the memory owner's real
  /// reclamation path. The loop is bounded by reclamation evidence rather
  /// than by a guessed aging count: every step must either move the page or
  /// report exhaustion.
  private func compressResidentPage(
    _ host: Host, _ client: Client, director: UnsafePointer<VirtFaultDirector>? = nil
  ) -> Bool {
    for _ in 0..<8 where backing(host, client) == .resident {
      guard let step = reclaim(host, director: director), step != .exhausted else { return false }
    }
    return backing(host, client) == .compressed
  }

  /// Copy-on-write replacement must revoke every consumer of the frame being
  /// left behind, including read-only consumers in another address space.
  /// This is the behavior that prevents a stale translation from continuing
  /// to read snapshot bytes after the mutable object moved to its copy.
  func testDirectedCopyOnWriteRevokesStaleSharingTranslations() {
    let host = Host()
    var first = Client(host)
    var second = Client(host)
    let object = first.create(pages: 1).first
    let shared = second.receive(object, from: &first)
    XCTAssertEqual(first.write(object, [5]), 0)
    XCTAssertEqual(first.map(object, pages: 1, at: base).status, 0)
    let secondBase = base + 16 * page
    XCTAssertEqual(second.map(shared, pages: 1, at: secondBase).status, 0)
    _ = slice(&first, object, pages: 1, snapshot: true)

    withDirectedFaultDirector { director in
      XCTAssertEqual(directed(host, first, base, .read, director: director), .resume)
      XCTAssertEqual(directed(host, second, secondBase, .read, director: director), .resume)
      XCTAssertEqual(
        directed(host, first, base, .write, cause: .permission, director: director), .resume)
      guard let leaf = host.translation(first.process, base) else {
        XCTFail("the directed copy-on-write fault published nothing")
        return
      }
      store(host, leaf, 99)
      XCTAssertNil(
        host.translation(second.process, secondBase),
        "copy-on-write replacement left a stale translation of the abandoned frame")
      XCTAssertEqual(directed(host, second, secondBase, .read, director: director), .resume)
      XCTAssertEqual(host.translation(second.process, secondBase).map(host.load), 99)
    }
  }

  /// Directed restoration is not a demand-zero-only path: a compressed block
  /// is restored through the backing handoff and only then published. The
  /// frame visible to the processor must contain the bytes written before
  /// reclamation, proving that decompression, publication and backing
  /// retargeting are one exact transaction.
  func testDirectedFaultRestoresACompressedPageAndPublishesItsBytes() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertTrue(compressResidentPage(host, client))
    XCTAssertNil(host.translation(client.process, base))

    withDirectedFaultDirector { director in
      XCTAssertEqual(directed(host, client, base, .read, director: director), .resume)
    }
    XCTAssertEqual(backing(host, client), .resident)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the directed compressed-page restoration published nothing")
    }
    XCTAssertEqual(host.load(leaf), 5)
  }

  /// Swap-in exercises the storage-generation side of restoration. The
  /// ciphertext slot must be consumed exactly once, the object retargeted to
  /// resident backing and the processor translation published only after the
  /// plaintext frame exists.
  func testDirectedFaultRestoresASwappedPageAndPublishesItsBytes() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertTrue(compressResidentPage(host, client))
    XCTAssertEqual(reclaim(host), .swap)
    XCTAssertEqual(backing(host, client), .swapped)

    withDirectedFaultDirector { director in
      XCTAssertEqual(directed(host, client, base, .read, director: director), .resume)
    }
    XCTAssertEqual(backing(host, client), .resident)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the directed swap-in restoration published nothing")
    }
    XCTAssertEqual(host.load(leaf), 5)
  }

  /// Directed publication does not stop at the base page when the fault being
  /// resolved completes a transparent extent. The backing operation must place
  /// the final frame inside the object's contiguous reservation and the
  /// publication edge must re-prove the full span after that mutation; proving
  /// only from the pre-operation lookup can never promote the completing fault.
  func testDirectedFaultCompletingExtentPublishesLargeTranslation() {
    let large = UInt64(2 * 1024 * 1024)
    let extentPages = Int(large / page)
    let host = Host(
      objects: 2, pages: extentPages + 8, pagesPerObject: extentPages, processes: 1,
      shares: extentPages + 8)
    var client = Client(host)
    let object = client.create(pages: UInt64(extentPages)).first
    let mapped = client.map(object, pages: UInt64(extentPages), at: base)
    XCTAssertEqual(mapped.status, 0)
    let extentBase = mapped.first
    XCTAssertEqual(extentBase % large, 0, "the extent is not aligned for a large page")

    withDirectedFaultDirector(shares: extentPages + 8, handoffs: extentPages + 8) { director in
      for index in 0..<extentPages {
        XCTAssertEqual(
          directed(
            host, client, extentBase + UInt64(index) * page, .write, director: director),
          .resume, "directed fault of page \(index)")
      }
    }
    for index in [0, extentPages / 2, extentPages - 1] {
      XCTAssertEqual(
        host.translationLookup(client.process, extentBase + UInt64(index) * page)?.size,
        large, "page \(index) is not covered by one large directed translation")
    }
  }

  /// A file hole is file content, never a demand-zero page. Without pager
  /// binding the directed fault is a backing failure and publishes nothing.
  func testDirectedFileFaultWithoutPagerNeverFabricatesZeroes() {
    let host = Host()
    guard let file = createFileObject(host, bytes: [UInt8](repeating: 0x5a, count: 4096))
    else { return XCTFail("file object") }
    let client = Client(host)
    XCTAssertTrue(
      mapObjectDirect(host, client, file, at: base, protection: .read, writeRight: false))

    withDirectedFaultDirector { director in
      guard case .exception(let failure) = directed(host, client, base, .read, director: director)
      else { return XCTFail("a file fault without a pager must not resume") }
      XCTAssertEqual(failure.kind, .backingFailure)
    }
    XCTAssertNil(host.translation(client.process, base))
  }

  /// The pager receives the file's exact valid-byte count. A read translation
  /// of a short final page still covers the whole page, with every byte after
  /// EOF zero-filled by the pager before publication.
  func testDirectedFileReadPublishesZeroFilledTail() {
    var fileBytes = [UInt8](repeating: 0, count: 17)
    for index in fileBytes.indices { fileBytes[index] = UInt8(0x40 + index) }
    let pager = TestFilePager(object: 77, bytes: fileBytes)
    let host = Host(filePager: pager)
    guard let file = createFileObject(host, bytes: fileBytes) else {
      return XCTFail("file object")
    }
    let client = Client(host)
    XCTAssertTrue(
      mapObjectDirect(host, client, file, at: base, protection: .read, writeRight: false))

    withDirectedFaultDirector { director in
      XCTAssertEqual(directed(host, client, base, .read, director: director), .resume)
    }
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("directed short-file read published no translation")
    }
    XCTAssertEqual(loadTranslatedByte(host, leaf, offset: 0), 0x40)
    XCTAssertEqual(loadTranslatedByte(host, leaf, offset: 16), 0x50)
    XCTAssertEqual(loadTranslatedByte(host, leaf, offset: 17), 0)
    XCTAssertEqual(loadTranslatedByte(host, leaf, offset: 4095), 0)
  }

  /// Cache-policy mutation is the object-range edge: it scans every frame
  /// sharer and mapping rather than only the caller's virtual range. The same
  /// directed machine property must therefore retire the reverse-index
  /// relation with the object operation before the caching attribute changes.
  func testDirectedCachePolicyObjectRevocationDropsReverseRelation() {
    let host = Host()
    host.entitlements = TarwinEntitlement.driver
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    withDirectedFaultDirector { director in
      withUnsafePointer(to: director) { directorPointer in
        host.faultDirector = directorPointer
        defer { host.faultDirector = nil }
        XCTAssertEqual(directed(host, client, base, .write, director: director), .resume)
        XCTAssertEqual(director.shares.activeCount(), 1)

        XCTAssertEqual(
          client.memory.call(TarwinCall.memorySetCachePolicy, [object, 1]).status, 0)

        XCTAssertEqual(director.shares.activeCount(), 0)
        XCTAssertNil(host.translation(client.process, base))
        XCTAssertEqual(directed(host, client, base, .read, director: director), .resume)
        XCTAssertEqual(director.shares.activeCount(), 1)
        XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeCombining)
      }
    }
  }

  /// The legacy reclamation fallback is still a possible composition when no
  /// measured pressure pass owns the ladder. In a directed composition its
  /// compression revocation is the same memory-owner operation as the backing
  /// move, so the reverse-index consumer of the compressed frame leaves with
  /// the translation rather than making the storage handoff permanently
  /// unready.
  func testDirectedLegacyReclaimDropsReverseRelation() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    withDirectedFaultDirector { director in
      withUnsafePointer(to: director) { directorPointer in
        XCTAssertEqual(directed(host, client, base, .write, director: director), .resume)
        XCTAssertEqual(director.shares.activeCount(), 1)

        XCTAssertTrue(compressResidentPage(host, client, director: directorPointer))

        XCTAssertEqual(director.shares.activeCount(), 0)
        XCTAssertNil(host.translation(client.process, base))
        XCTAssertEqual(backing(host, client), .compressed)
      }
    }
  }

  /// Decommit is the caller-range object mutation edge: the memory call first
  /// withdraws the translation through the exact caller range and only then
  /// releases the resident backing. The same directed machine property must
  /// retire the reverse-index consumer before the backing becomes demand-zero
  /// again; otherwise fixed handoff storage would count a consumer for backing
  /// the object no longer owns.
  func testDirectedDecommitDropsReverseRelationBeforeBackingRelease() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    withDirectedFaultDirector { director in
      withUnsafePointer(to: director) { directorPointer in
        host.faultDirector = directorPointer
        defer { host.faultDirector = nil }
        XCTAssertEqual(directed(host, client, base, .write, director: director), .resume)
        XCTAssertEqual(director.shares.activeCount(), 1)
        XCTAssertEqual(backing(host, client), .resident)

        XCTAssertEqual(client.memory.call(TarwinCall.memoryDecommit, [base, page]).status, 0)

        XCTAssertEqual(director.shares.activeCount(), 0)
        XCTAssertNil(host.translation(client.process, base))
        XCTAssertEqual(backing(host, client), .demandZero)
      }
    }
  }

  /// Uncorrectable memory-error retirement is another object-range
  /// revocation outside the fault machine. The platform health path may run
  /// after the original faulting context is gone, so the translation owner
  /// must carry the director with the memory operation itself rather than
  /// depending on fault-machine state. The poisoned backing's consumer leaves
  /// the reverse index with the CPU translation before victim termination is
  /// reported.
  func testDirectedUncorrectableMemoryErrorDropsReverseRelation() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    withDirectedFaultDirector { director in
      withUnsafePointer(to: director) { directorPointer in
        XCTAssertEqual(directed(host, client, base, .write, director: director), .resume)
        XCTAssertEqual(director.shares.activeCount(), 1)
        guard let leaf = host.translation(client.process, base) else {
          return XCTFail("the directed fault did not publish the frame being retired")
        }
        let frame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
        var victimStorage = [UInt64](repeating: 0, count: 4)
        var terminated = 0

        let retirement = victimStorage.withUnsafeMutableBufferPointer { victims in
          host.memory.pointee.retireUncorrectableUserFrame(
            frame, physicalPage: leaf.physical,
            victims: victims, translations: host.translations,
            director: directorPointer,
            invalidateDevice: { device, pasid, base, size in
              host.machine().invalidateDeviceTranslations(
                device: device, pasid: pasid, base: base, size: size)
            },
            terminateVictim: { _, _ in
              terminated += 1
              return true
            })
        }

        guard case .retired? = retirement else {
          return XCTFail("the user frame was not retired")
        }
        XCTAssertEqual(terminated, 1)
        XCTAssertEqual(director.shares.activeCount(), 0)
        XCTAssertNil(host.translation(client.process, base))
      }
    }
  }

  /// Unmap is memory-owner revocation outside the fault machine. After the
  /// shared table edit and device invalidation complete, the same serialized
  /// operation must drop the device consumer and its CPU companion from the
  /// director; otherwise fixed backing-consumer storage would keep counting
  /// translations whose range no longer exists.
  func testDirectedUnmapDropsDeviceAndCPUReverseRelations() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap,
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map) != nil
    else { return XCTFail("bind") }

    withDirectedFaultDirector { director in
      withUnsafePointer(to: director) { directorPointer in
        host.faultDirector = directorPointer
        defer { host.faultDirector = nil }
        let attempt = directedDevice(
          host, process: map, address: base, write: true, director: director)
        XCTAssertEqual(attempt?.resolution, .mapWritable)
        XCTAssertEqual(director.shares.activeCount(), 2)

        XCTAssertEqual(client.unmap(base, pages: 1), 0)

        XCTAssertEqual(director.shares.activeCount(), 0)
        XCTAssertNil(host.translation(client.process, base))
      }
    }
  }

  /// Scoped protection revocation is authority narrowing, not translation
  /// removal: the read translation remains indexed as a backing consumer,
  /// while its write count is withdrawn exactly. A later storage mutation
  /// can therefore reason about the authority the consumer really retains.
  func testDirectedProtectWriteNarrowsReverseIndexAuthority() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    withDirectedFaultDirector { director in
      withUnsafePointer(to: director) { directorPointer in
        host.faultDirector = directorPointer
        defer { host.faultDirector = nil }
        XCTAssertEqual(directed(host, client, base, .write, director: director), .resume)
        guard let map = client.process.pointee.initialMap,
          let mapped = host.memory.pointee.mappedPage(at: base, in: map),
          let backing = host.composition.pointee.objects.backingIdentity(
            of: mapped.object, page: mapped.page)
        else { return XCTFail("directed backing identity") }
        let identity = virtBackingIdentity(of: backing, object: mapped.object, page: mapped.page)
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.consumers, 1)
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.writeConsumers, 1)

        XCTAssertEqual(
          client.memory.call(TarwinCall.memoryProtect, [base, page, Client.read]).status, 0)

        XCTAssertEqual(director.shares.activeCount(), 1)
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.consumers, 1)
        XCTAssertEqual(director.handoffs.snapshot(of: identity)?.writeConsumers, 0)
        XCTAssertEqual(host.translation(client.process, base)?.writable, false)
      }
    }
  }

  /// MM-246 for a shared file page: the read fault's lease is the backing
  /// the reverse index admits; the later write fault atomically upgrades
  /// that same pager lease, keeps its frame identity and publishes writable
  /// authority only after the backing completion has proved the upgrade.
  func testDirectedSharedFileWriteUpgradesTheSameLease() {
    var fileBytes = [UInt8](repeating: 0, count: 4096)
    fileBytes[0] = 0x42
    let pager = TestFilePager(object: 77, bytes: fileBytes)
    let host = Host(filePager: pager)
    guard let file = createFileObject(host, bytes: fileBytes) else {
      return XCTFail("file object")
    }
    let client = Client(host)
    XCTAssertTrue(
      mapObjectDirect(
        host, client, file, at: base, protection: .readWrite, writeRight: true))

    var readPhysical: UInt64 = 0
    withDirectedFaultDirector { director in
      XCTAssertEqual(directed(host, client, base, .read, director: director), .resume)
      guard let readLeaf = host.translation(client.process, base) else {
        return XCTFail("directed file read published no translation")
      }
      XCTAssertFalse(readLeaf.writable)
      readPhysical = readLeaf.physical
      XCTAssertEqual(pager.pins, 1)
      XCTAssertEqual(pager.upgrades, 0)
      XCTAssertTrue(pager.unpins.isEmpty)

      XCTAssertEqual(
        directed(host, client, base, .write, cause: .permission, director: director), .resume)
      guard let writeLeaf = host.translation(client.process, base) else {
        return XCTFail("directed file write upgrade published no translation")
      }
      XCTAssertTrue(writeLeaf.writable)
      XCTAssertEqual(writeLeaf.physical, readPhysical)
      XCTAssertEqual(pager.pins, 1)
      XCTAssertEqual(pager.upgrades, 1)
      XCTAssertTrue(pager.unpins.isEmpty)
    }

    storeTranslatedByte(host, host.translation(client.process, base)!, offset: 0, 0x99)
    XCTAssertEqual(readObjectByte(host, file, offset: 0), 0x99)
    let dirty: Bool?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.backingIdentity(of: file, page: 0)?.leaseDirty
    }
    XCTAssertEqual(dirty ?? nil, true)
  }

  /// MM-246 for a private file mapping: the write fault copies the cache
  /// page into anonymous memory before publication, revokes the old lease's
  /// consumers and releases exactly the clean read lease. The writable
  /// translation names the replacement frame, never the shared cache frame.
  func testDirectedPrivateFileCopyReplacesTheCacheLease() {
    var fileBytes = [UInt8](repeating: 0, count: 4096)
    fileBytes[0] = 0x42
    let pager = TestFilePager(object: 77, bytes: fileBytes)
    let host = Host(filePager: pager)
    guard let file = createFileObject(host, bytes: fileBytes),
      let privateFile = cloneObject(host, file)
    else { return XCTFail("private file object") }
    let client = Client(host)
    XCTAssertTrue(
      mapObjectDirect(
        host, client, privateFile, at: base, protection: .readWrite, writeRight: true,
        options: UInt32(MemoryCallConstants.mapPrivate)))

    var cachePhysical: UInt64 = 0
    withDirectedFaultDirector { director in
      XCTAssertEqual(directed(host, client, base, .read, director: director), .resume)
      guard let readLeaf = host.translation(client.process, base) else {
        return XCTFail("directed private file read published no translation")
      }
      XCTAssertFalse(readLeaf.writable)
      cachePhysical = readLeaf.physical
      XCTAssertEqual(pager.pins, 1)
      XCTAssertTrue(pager.unpins.isEmpty)

      XCTAssertEqual(
        directed(host, client, base, .write, cause: .permission, director: director), .resume)
      guard let writeLeaf = host.translation(client.process, base) else {
        return XCTFail("directed private file copy published no translation")
      }
      XCTAssertTrue(writeLeaf.writable)
      XCTAssertNotEqual(writeLeaf.physical, cachePhysical)
      XCTAssertGreaterThanOrEqual(writeLeaf.physical, Host.frameBase)
      XCTAssertLessThan(writeLeaf.physical, Host.frameBase + 32 * Host.pageSize)
      XCTAssertEqual(pager.pins, 1)
      XCTAssertEqual(pager.upgrades, 0)
      XCTAssertEqual(pager.unpins.count, 1)
      XCTAssertEqual(pager.unpins.first?.dirty, false)
    }

    storeTranslatedByte(host, host.translation(client.process, base)!, offset: 0, 0x99)
    XCTAssertEqual(readObjectByte(host, privateFile, offset: 0), 0x99)
    XCTAssertEqual(readObjectByte(host, file, offset: 0), 0x42)
    XCTAssertEqual(pager.byte(object: 77, at: 0), 0x42)
  }

  /// Service one directed device request with the test IOMMU's exact joint
  /// publication operation: the shared process table closure must succeed
  /// before the owner returns proof of the device-visible publication.
  private func directedDevice(
    _ host: Host, device: UInt64 = 9, pasid: UInt32 = 4, process: UInt64,
    address: UInt64, write: Bool, execute: Bool = false,
    kind: DevicePageRequestKind = .pageRequestInterface,
    epochOverride: UInt64? = nil,
    director: borrowing VirtFaultDirector
  ) -> DeviceFaultServiceAttempt? {
    let epoch = epochOverride
      ?? host.memory.pointee.devicePageTableEpoch(device: device, pasid: pasid, process: process)
      ?? 0
    return host.memory.pointee.directedDeviceFault(
      DevicePageRequest(
        kind: kind, device: device, pasid: pasid, process: process,
        address: address, write: write, execute: execute, pageTableEpoch: epoch),
      translations: host.translations,
      director: director,
      publishDevice: { publication, publishSharedTable in
        guard publishSharedTable() else { return nil }
        return DirectedDevicePublicationProof(
          consumer: publication.consumer, pageBase: publication.pageBase,
          permission: publication.permission)
      },
      invalidateDevice: { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(
          device: device, pasid: pasid, base: base, size: size)
      })
  }

  /// A PRI write fault of a bound process is resolved through the director,
  /// publishes the shared process page table entry and answers with exactly
  /// the writable permission. The table entry is directly observable because
  /// shared virtual addressing binds the process's own tables rather than a
  /// device-private shadow mapping.
  func testDirectedDeviceFaultPublishesSharedProcessTranslation() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap,
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map) != nil
    else { return XCTFail("bind") }

    withDirectedFaultDirector { director in
      let attempt = directedDevice(
        host, process: map, address: base, write: true, director: director)
      XCTAssertEqual(attempt?.resolution.permission, .mapWritable)
      XCTAssertFalse(attempt?.waitForMemory ?? true)
      let stale = directedDevice(
        host, process: map, address: base, write: false,
        epochOverride: 0, director: director)
      XCTAssertEqual(stale?.resolution.permission, .exception)
      let execute = directedDevice(
        host, process: map, address: base, write: false, execute: true,
        director: director)
      XCTAssertEqual(execute?.resolution.permission, .exception)
    }
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("directed device publication wrote no shared-table entry")
    }
    XCTAssertTrue(leaf.writable)
    store(host, leaf, 77)
    XCTAssertEqual(client.read(object, count: 1), [77])
  }

  /// Proof returned by a device owner that never ran the shared-table
  /// closure — or ran it twice — is malformed evidence, not a publication.
  /// The director must fail closed: no reverse-index relation is committed
  /// for a translation that was never written, and a second well-formed
  /// attempt still resolves the same backing afterward.
  func testDirectedDeviceProofWithoutExactlyOneTableEditIsRefused() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap,
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map) != nil
    else { return XCTFail("bind") }

    withDirectedFaultDirector { director in
      let epoch = host.memory.pointee.devicePageTableEpoch(device: 9, pasid: 4, process: map) ?? 0
      func request() -> DevicePageRequest {
        DevicePageRequest(
          kind: .pageRequestInterface, device: 9, pasid: 4, process: map,
          address: base, write: true, execute: false, pageTableEpoch: epoch)
      }
      // Proof without the table edit: nothing may be indexed or written.
      let skipped = host.memory.pointee.directedDeviceFault(
        request(), translations: host.translations, director: director,
        publishDevice: { publication, _ in
          DirectedDevicePublicationProof(
            consumer: publication.consumer, pageBase: publication.pageBase,
            permission: publication.permission)
        },
        invalidateDevice: { device, pasid, base, size in
          host.machine().invalidateDeviceTranslations(
            device: device, pasid: pasid, base: base, size: size)
        })
      XCTAssertEqual(skipped?.resolution, .exception)
      XCTAssertNil(
        host.translation(client.process, base),
        "proof without the shared-table edit committed a translation")
      // Proof after two table edits is not the exactly-once joint operation.
      let doubled = host.memory.pointee.directedDeviceFault(
        request(), translations: host.translations, director: director,
        publishDevice: { publication, publishSharedTable in
          guard publishSharedTable() else { return nil }
          _ = publishSharedTable()
          return DirectedDevicePublicationProof(
            consumer: publication.consumer, pageBase: publication.pageBase,
            permission: publication.permission)
        },
        invalidateDevice: { device, pasid, base, size in
          host.machine().invalidateDeviceTranslations(
            device: device, pasid: pasid, base: base, size: size)
        })
      XCTAssertEqual(doubled?.resolution, .exception)
      // The refused attempts consumed neither backing nor reverse-index
      // capacity permanently: a well-formed joint publication still resolves.
      let attempt = directedDevice(
        host, process: map, address: base, write: true, director: director)
      XCTAssertEqual(attempt?.resolution, .mapWritable)
    }
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the well-formed device publication wrote no shared-table entry")
    }
    XCTAssertTrue(leaf.writable)
  }

  /// Device restoration uses the same backing transaction as a CPU fault:
  /// the compressed frame returns before publication and the bytes visible
  /// through the shared table are exactly those written before reclamation.
  func testDirectedDeviceFaultRestoresCompressedBackingBeforePublication() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [5]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    XCTAssertTrue(compressResidentPage(host, client))
    XCTAssertNil(host.translation(client.process, base))
    guard let map = client.process.pointee.initialMap,
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map) != nil
    else { return XCTFail("bind") }

    withDirectedFaultDirector { director in
      let attempt = directedDevice(
        host, process: map, address: base, write: false, director: director)
      XCTAssertEqual(attempt?.resolution.permission, .mapReadOnly)
    }
    XCTAssertEqual(backing(host, client), .resident)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("directed device restoration published nothing")
    }
    XCTAssertEqual(host.load(leaf), 5)
  }

  /// MM-242 at the unbind edge: once the joint device publication is live,
  /// the reverse index counts exactly the device consumer and its CPU
  /// companion. Unbinding through the director cancels in-flight faults,
  /// invalidates and drops the device consumer — but the CPU companion
  /// relation survives, because the shared process table entry belongs to
  /// the processor's own translation lifetime.
  func testDirectedUnbindDropsDeviceRelationAndKeepsCPUCompanion() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap,
      let binding = host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map)
    else { return XCTFail("bind") }

    withDirectedFaultDirector { director in
      let attempt = directedDevice(
        host, process: map, address: base, write: true, director: director)
      XCTAssertEqual(attempt?.resolution, .mapWritable)
      XCTAssertEqual(
        director.shares.activeCount(), 2,
        "device publication must index the device consumer and its CPU companion")
      withUnsafePointer(to: director) { directorPointer in
        XCTAssertTrue(
          host.memory.pointee.unbindDeviceMemory(
            binding, director: directorPointer
          ) { device, pasid, process in
            host.machine().invalidateDeviceTranslations(
              device: device, pasid: pasid, base: 0, size: UInt64(1) << 47)
          })
      }
      XCTAssertEqual(
        director.shares.activeCount(), 1,
        "unbind dropped more than the device consumer, or nothing at all")
    }
    XCTAssertNotNil(
      host.translation(client.process, base),
      "the CPU companion translation must survive the device unbind")
  }

  /// MM-242 at process teardown: the dying space's in-flight faults are
  /// cancelled before the wholesale table and PASID invalidation, and every
  /// consumer's reverse-index relations — CPU companion included — are
  /// dropped with the same serialization, so frames being reused never
  /// count a dead process's translations as backing consumers.
  func testDirectedProcessTeardownDropsEveryConsumerRelation() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap,
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map) != nil
    else { return XCTFail("bind") }

    withDirectedFaultDirector { director in
      let attempt = directedDevice(
        host, process: map, address: base, write: true, director: director)
      XCTAssertEqual(attempt?.resolution, .mapWritable)
      XCTAssertEqual(director.shares.activeCount(), 2)
      XCTAssertTrue(host.memory.pointee.releaseAddressSpace(map))
      withUnsafePointer(to: director) { directorPointer in
        KernelMemorySpace.settleDirected(
          UnsafePointer(host.memory), machine: host.machine(), director: directorPointer)
      }
      XCTAssertEqual(
        director.shares.activeCount(), 0,
        "process teardown left reverse-index relations of the dead consumers")
    }
    XCTAssertNil(host.translation(client.process, base))
  }

  /// MM-247's composition unmap is exactly as much backing ownership
  /// evidence as the call layer's unmap: the same serialized operation that
  /// removes the mapping retires the CPU consumer's reverse-index relation,
  /// so fixed handoff storage never counts a translation the unmap withdrew.
  func testDirectedCompositionUnmapDropsReverseRelation() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    withDirectedFaultDirector { director in
      withUnsafePointer(to: director) { directorPointer in
        host.faultDirector = directorPointer
        defer { host.faultDirector = nil }
        XCTAssertEqual(directed(host, client, base, .write, director: director), .resume)
        XCTAssertEqual(director.shares.activeCount(), 1)

        guard let map = client.process.pointee.initialMap else {
          return XCTFail("the client has no address space")
        }
        XCTAssertEqual(
          KernelMemorySpace<HostLock>.unmapRange(UnsafePointer(host.memory), 
            base: base, size: Host.pageSize, in: map, machine: host.machine()),
          true)

        XCTAssertEqual(
          director.shares.activeCount(), 0,
          "the composition unmap left a reverse-index relation of a translation it withdrew")
        XCTAssertNil(host.translation(client.process, base))
      }
    }
  }

  /// The device consumers of the same unmap: every active binding's PRI and
  /// ATS relations drop with the whole-range device invalidation even though
  /// the CPU companion's relation is the one the range names. A device fault
  /// must re-enter and republish rather than keeping cached access.
  func testDirectedCompositionUnmapDropsDeviceConsumerRelations() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap,
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map) != nil
    else { return XCTFail("bind") }

    withDirectedFaultDirector { director in
      withUnsafePointer(to: director) { directorPointer in
        host.faultDirector = directorPointer
        defer { host.faultDirector = nil }
        let attempt = directedDevice(
          host, process: map, address: base, write: true, director: director)
        XCTAssertEqual(attempt?.resolution, .mapWritable)
        XCTAssertEqual(director.shares.activeCount(), 2)

        XCTAssertEqual(
          KernelMemorySpace<HostLock>.unmapRange(UnsafePointer(host.memory), 
            base: base, size: Host.pageSize, in: map, machine: host.machine()),
          true)

        XCTAssertEqual(
          director.shares.activeCount(), 0,
          "the composition unmap left device consumer relations of a range it invalidated")
        XCTAssertNil(host.translation(client.process, base))
      }
    }
  }

  /// Scale behavior of the synchronous composition: repeated faults through
  /// the same fixed director storage neither consume transaction slots nor
  /// leak handoff admissions. Each successful first fault publishes once;
  /// repeat access then uses the present translation rather than a fault.
  func testDirectedFaultsReleaseFixedTransactionCapacityAtScale() {
    let host = Host(pages: 24, pagesPerObject: 12)
    var client = Client(host)
    let object = client.create(pages: 12).first
    XCTAssertEqual(client.map(object, pages: 12, at: base).status, 0)

    withDirectedFaultDirector { director in
      for page in 0..<12 {
        XCTAssertEqual(
          directed(host, client, base + UInt64(page) * Host.pageSize, .write,
            director: director), .resume)
      }
    }
    for page in 0..<12 {
      XCTAssertNotNil(
        host.translation(client.process, base + UInt64(page) * Host.pageSize))
    }
  }
}
