import TarwinABI
import TarwinMM
import TarwinMMVirt
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

private func withCachePolicyFaultDirector(_ body: (borrowing VirtFaultDirector) -> Void) {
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

final class CachePolicyTests: XCTestCase {
  /// A cache-policy mutation of a mapped object is behavioral, not mapping
  /// history: the published processor translation is withdrawn first, the
  /// object attribute changes, and a later fault publishes the new policy.
  func testMappedCachePolicyChangeRevokesAndRepublishesNewPolicy() {
    let host = Host()
    host.entitlements = TarwinEntitlement.driver
    var client = Client(host)
    let memory = client.create(pages: 1)
    XCTAssertEqual(memory.status, 0)
    let base = Host.mappingBase
    XCTAssertEqual(client.map(memory.first, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeBack)

    let changed = client.memory.call(TarwinCall.memorySetCachePolicy, [memory.first, 1])
    XCTAssertEqual(changed.status, 0)
    XCTAssertNil(host.translation(client.process, base))
    guard let slot = client.process.pointee.initialMap.flatMap({ host.memory.pointee.slot(ofAddressSpace: $0) })
    else {
      XCTFail("address space slot")
      return
    }
    XCTAssertTrue(
      host.tableFrames.invalidations.contains { invalidation in
        invalidation.context == slot && invalidation.base == base
          && invalidation.size == Host.pageSize
      })

    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeCombining)
  }

  /// A failed shootdown is a refusal boundary: policy and backing ownership
  /// stay unchanged even though CPU translations already revoked by the
  /// partial attempt may legitimately fault again.
  func testFailedCachePolicyRevocationLeavesTranslationAndPolicy() {
    let host = Host()
    host.entitlements = TarwinEntitlement.driver
    var client = Client(host)
    let memory = client.create(pages: 1)
    XCTAssertEqual(memory.status, 0)
    let base = Host.mappingBase
    XCTAssertEqual(client.map(memory.first, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    host.deviceInvalidationFails = true
    // Bind the process and prove the object operation consults the exact
    // joint CPU/device revocation edge before mutation: a device-refused
    // invalidation refuses the whole mutation.
    XCTAssertNotNil(
      host.memory.pointee.bindDeviceMemory(
        device: 7, pasid: 3, ofAddressSpace: client.process.pointee.initialMap!))
    let changed = client.memory.call(TarwinCall.memorySetCachePolicy, [memory.first, 1])
    XCTAssertEqual(changed.status, status(30))
    XCTAssertTrue(host.deviceInvalidationCount() > 0)
    XCTAssertTrue(
      host.deviceInvalidations.contains { invalidation in
        invalidation.device == 7 && invalidation.pasid == 3 && invalidation.base == base
          && invalidation.size == Host.pageSize
      })
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeBack)
  }

  /// The revocation domain is backing sharing, not the caller's address
  /// space. Two processes publishing the same object both lose the old
  /// caching attribute before the mutation completes, then independently
  /// fault back with the object's new policy.
  func testCachePolicyChangeRevokesConsumersAcrossAddressSpaces() {
    let host = Host()
    host.entitlements = TarwinEntitlement.driver
    var first = Client(host)
    var second = Client(host)
    let memory = first.create(pages: 1)
    XCTAssertEqual(memory.status, 0)
    let received = second.receive(memory.first, from: &first)
    XCTAssertNotEqual(received, 0)
    let firstBase = Host.mappingBase
    let secondBase = Host.mappingBase + 2 * Host.pageSize
    XCTAssertEqual(first.map(memory.first, pages: 1, at: firstBase).status, 0)
    XCTAssertEqual(second.map(received, pages: 1, at: secondBase).status, 0)
    XCTAssertEqual(host.fault(first.process, firstBase, .read), .resume)
    XCTAssertEqual(host.fault(second.process, secondBase, .read), .resume)
    XCTAssertNotNil(host.translation(first.process, firstBase))
    XCTAssertNotNil(host.translation(second.process, secondBase))

    XCTAssertEqual(first.memory.call(TarwinCall.memorySetCachePolicy, [memory.first, 1]).status, 0)
    XCTAssertNil(host.translation(first.process, firstBase))
    XCTAssertNil(host.translation(second.process, secondBase))
    XCTAssertEqual(host.fault(first.process, firstBase, .read), .resume)
    XCTAssertEqual(host.fault(second.process, secondBase, .read), .resume)
    XCTAssertEqual(host.translation(first.process, firstBase)?.cachePolicy, .writeCombining)
    XCTAssertEqual(host.translation(second.process, secondBase)?.cachePolicy, .writeCombining)
  }

  /// A shared window is a naming view of the cache-policy domain, not the
  /// domain itself. Mutating through a one-page window of a two-page object
  /// withdraws consumers of the whole backing object, including the page
  /// outside the window, before either fault may republish the new policy.
  func testSharedWindowCachePolicyChangeRevokesWholeBackingDomain() {
    let host = Host()
    host.entitlements = TarwinEntitlement.driver
    var client = Client(host)
    let memory = client.create(pages: 2)
    XCTAssertEqual(memory.status, 0)
    let base = Host.mappingBase
    let secondPage = base + Host.pageSize
    XCTAssertEqual(client.map(memory.first, pages: 2, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.fault(client.process, secondPage, .read), .resume)
    XCTAssertNotNil(host.translation(client.process, base))
    XCTAssertNotNil(host.translation(client.process, secondPage))
    let slice = client.memory.call(
      TarwinCall.memorySlice, [memory.first, 0, Host.pageSize, 0])
    XCTAssertEqual(slice.status, 0)

    XCTAssertEqual(
      client.memory.call(TarwinCall.memorySetCachePolicy, [slice.first, 1]).status, 0)
    XCTAssertNil(host.translation(client.process, base))
    XCTAssertNil(host.translation(client.process, secondPage))
    XCTAssertEqual(host.fault(client.process, base, .read), .resume)
    XCTAssertEqual(host.fault(client.process, secondPage, .read), .resume)
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeCombining)
    XCTAssertEqual(host.translation(client.process, secondPage)?.cachePolicy, .writeCombining)
  }

  /// Directed backing work can re-enter publication after object metadata
  /// changed. The transaction's stored policy is therefore only plan history:
  /// when it still says write-back but the serialized object now says
  /// write-combining, the table entry must carry the live object policy.
  func testDirectedPublicationUsesLiveCachePolicyRatherThanStalePlan() {
    let host = Host()
    var client = Client(host)
    let memory = client.create(pages: 1)
    XCTAssertEqual(memory.status, 0)
    XCTAssertEqual(client.write(memory.first, [1]), 0)
    let base = Host.mappingBase
    XCTAssertEqual(client.map(memory.first, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap else {
      XCTFail("address space")
      return
    }

    withCachePolicyFaultDirector { director in
      guard let lookup = host.memory.pointee.faultLookup(at: base, in: map),
        case .mapping(let snapshot) = lookup
      else {
        XCTFail("fault lookup")
        return
      }
      let consumer = VirtConsumer.cpu(addressSpace: map)
      let request = VirtFaultRequest(
        consumer: consumer, address: base, access: .write, origin: .user,
        cause: .translation, userBits: 47, pageSize: Host.pageSize, architecture: .x64)
      guard case .transaction(let transaction, .restoreBacking(let operation, _)) = director.begin(
        request, lookup: lookup), operation == .none
      else {
        XCTFail("resident backing must reach its no-op backing operation")
        return
      }
      XCTAssertTrue(director.backingOperationStarted(transaction))
      let advanced = director.finishBacking(
        transaction, completion: .resolvedUnchanged, mappingEpoch: snapshot.mappingEpoch)
      guard case .publish(let backing, let publication) = advanced.step else {
        XCTFail("resident backing must publish")
        return
      }
      XCTAssertEqual(publication.cachePolicy, .writeBack)
      guard let object = host.memory.pointee.reacquireObject(forBacking: backing) else {
        XCTFail("backing object reacquisition")
        return
      }
      // The deterministic interleaving under test: backing resolution has
      // completed, publication has not run, and the object's serialized cache
      // policy changes before publication re-enters the memory owner.
      XCTAssertTrue(
        host.composition.pointee.objects.setCachePolicy(object, policy: .writeCombining))
      let finished = host.memory.pointee.settleDirectedPublication(
        transaction: transaction, backing: backing, publication: publication,
        pageBase: base, consumer: consumer, translations: host.translations,
        director: director)
      XCTAssertEqual(finished, .completed)
    }
    XCTAssertEqual(host.translation(client.process, base)?.cachePolicy, .writeCombining)
  }
}
