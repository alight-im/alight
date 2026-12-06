import TarwinMM
import TarwinMMVirt
import TarwinMemoryKernel
import XCTest

private func withDirectedFaultDirector(
  _ body: (borrowing VirtFaultDirector) -> Void
) {
  var shareRecords = [VirtShareRecord](repeating: VirtShareRecord(), count: 16)
  var shareState = VirtShareIndexState()
  var handoffRecords = [VirtHandoffRecord](repeating: VirtHandoffRecord(), count: 16)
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

  private func directed(
    _ host: Host, _ client: Client, _ address: UInt64, _ access: PageFaultAccess,
    director: borrowing VirtFaultDirector
  ) -> PageFaultDisposition {
    host.memory.pointee.directedPageFault(
      PageFault(address: address, access: access, origin: .user, cause: .translation),
      in: client.process.pointee.initialMap ?? 0, translations: host.translations,
      director: director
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

  private func backing(_ host: Host, _ client: Client) -> FaultBacking? {
    guard let map = client.process.pointee.initialMap,
      let mapped = host.memory.pointee.mappedPage(at: base, in: map)
    else { return nil }
    return host.composition.pointee.objects.faultBacking(mapped.object, page: mapped.page)
  }

  private func reclaim(_ host: Host) -> ReclaimMechanism? {
    host.memory.pointee.reclaimStep(
      device: .laptop, coldThreshold: .max, translations: host.translations,
      invalidateDevice: { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(
          device: device, pasid: pasid, base: base, size: size)
      })
  }

  /// Compress the one mapped anonymous page through the memory owner's real
  /// reclamation path. The loop is bounded by reclamation evidence rather
  /// than by a guessed aging count: every step must either move the page or
  /// report exhaustion.
  private func compressResidentPage(_ host: Host, _ client: Client) -> Bool {
    for _ in 0..<8 where backing(host, client) == .resident {
      guard let step = reclaim(host), step != .exhausted else { return false }
    }
    return backing(host, client) == .compressed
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
