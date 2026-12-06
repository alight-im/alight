import TarwinMM
import TarwinMMVirt
import TarwinMemoryKernel
import XCTest

/// Composition of the section 13.5 reverse translation index with the real
/// kernel translation owner: publication, permission revocation, removal and
/// capacity failure must leave the index and the tables describing the same
/// CPU consumer relations.
final class VirtTranslationReverseIndexTests: XCTestCase {
  private typealias IndexedTranslations = VirtTranslationReverseIndex<HostTranslations, HostLock>

  private let base: UInt64 = 0x800_0040_0000
  private let page: UInt64 = 4096

  private func withIndexedTranslations<R>(
    _ host: Host, records count: Int = 16,
    _ body: (IndexedTranslations) -> R
  ) -> R? {
    var records = [VirtShareRecord](repeating: VirtShareRecord(), count: count)
    var state = VirtShareIndexState()
    let indexStorage = UnsafeMutableBufferPointer<VirtShareIndex>.allocate(capacity: 1)
    defer { indexStorage.deallocate() }
    return records.withUnsafeMutableBufferPointer { recordBuffer in
      guard let indexed = VirtTranslationReverseIndex(
        wrapping: host.translations,
        memory: UnsafePointer(host.memory),
        records: recordBuffer,
        state: &state,
        indexStorage: indexStorage)
      else { return nil }
      return body(indexed)
    }
  }

  private func entries(
    _ host: Host, _ indexed: IndexedTranslations, slot: Int
  ) -> [VirtShareEntry] {
    var found: [VirtShareEntry] = []
    guard let name = host.memory.pointee.addressSpaceName(slot: slot) else { return found }
    indexed.withShareIndex { index in
      _ = index.forEachConsumer(.cpu(addressSpace: name)) { entry in
        found.append(entry)
      }
    }
    return found
  }

  private func faultThroughIndexedTranslations(
    _ host: Host, _ client: Client, _ indexed: IndexedTranslations,
    address: UInt64, access: PageFaultAccess
  ) -> PageFaultDisposition {
    host.memory.pointee.pageFault(
      PageFault(address: address, access: access, origin: .user, cause: .translation),
      in: client.process.pointee.initialMap ?? 0,
      translations: indexed
    ) { device, pasid, base, size in
      host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
    }
  }

  /// The production composition initializes the fault director first and
  /// then attaches the translation decorator as a second veneer of the same
  /// pinned records. The continuing initializer must not reset those records:
  /// a relation the director already published is visible through the
  /// decorator's CPU-consumer view immediately.
  func testContinuingInitializerPreservesDirectorOwnedRelations() {
    let host = Host()
    let client = Client(host)
    guard let map = client.process.pointee.initialMap,
      let slot = host.memory.pointee.slot(ofAddressSpace: map)
    else { return XCTFail("the process has no live address space") }
    let identity = VirtBackingIdentity(object: 71, page: 2, backing: 71002)
    var records = [VirtShareRecord](repeating: VirtShareRecord(), count: 4)
    var state = VirtShareIndexState()
    let indexStorage = UnsafeMutableBufferPointer<VirtShareIndex>.allocate(capacity: 1)
    defer { indexStorage.deallocate() }

    let completed: Bool? = records.withUnsafeMutableBufferPointer { recordBuffer in
      let owner = VirtShareIndex(records: recordBuffer, state: &state)
      guard owner.insert(
        identity, consumer: .cpu(addressSpace: map), virtualAddress: base,
        write: true, execute: false) != nil
      else { return nil }
      guard let indexed = VirtTranslationReverseIndex(
        wrapping: host.translations,
        memory: UnsafePointer(host.memory),
        continuingShareRecords: recordBuffer,
        state: &state,
        indexStorage: indexStorage)
      else { return nil }
      let relation = indexed.shareEntry(slot: slot, identity: identity, virtualAddress: base)
      XCTAssertEqual(relation?.consumer, .cpu(addressSpace: map))
      XCTAssertEqual(relation?.writePublished, true)
      return relation != nil
    }
    XCTAssertEqual(completed, true)
  }

  func testFaultPublicationAndScopedRevocationMaintainTheReverseIndex() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 2).first
    XCTAssertEqual(client.write(object, [41]), 0)
    XCTAssertEqual(client.map(object, pages: 2, at: base).status, 0)
    guard let map = client.process.pointee.initialMap,
      let slot = host.memory.pointee.slot(ofAddressSpace: map)
    else { return XCTFail("the process has no live address space") }

    let completed: Bool? = withIndexedTranslations(host) { indexed in
      XCTAssertEqual(
        faultThroughIndexedTranslations(host, client, indexed, address: base, access: .write),
        .resume)
      var relations = entries(host, indexed, slot: slot)
      guard relations.count == 1 else {
        XCTFail("publication did not insert exactly one relation")
        return false
      }
      XCTAssertEqual(relations[0].virtualAddress, base)
      XCTAssertEqual(relations[0].consumer, .cpu(addressSpace: map))
      XCTAssertTrue(relations[0].writePublished)
      XCTAssertFalse(relations[0].executePublished)
      XCTAssertTrue(relations[0].identity.valid)

      XCTAssertTrue(
        host.memory.pointee.serialized {
          indexed.revokeWrite(slot: slot, base: base, size: page)
        } == true)
      relations = entries(host, indexed, slot: slot)
      guard relations.count == 1 else {
        XCTFail("write revocation must not erase the backing relation")
        return false
      }
      XCTAssertFalse(relations[0].writePublished)
      XCTAssertEqual(relations[0].virtualAddress, base)

      XCTAssertTrue(
        host.memory.pointee.serialized {
          indexed.remove(slot: slot, base: base, size: page)
        } == true)
      XCTAssertTrue(entries(host, indexed, slot: slot).isEmpty)
      return true
    }
    XCTAssertEqual(completed, true)
  }

  func testPublicationIsRefusedWhenNoReverseIndexCapacityExists() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [7]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    let completed: Bool? = withIndexedTranslations(host, records: 0) { indexed in
      XCTAssertEqual(
        faultThroughIndexedTranslations(host, client, indexed, address: base, access: .read),
        .tablesRefused)
      XCTAssertNil(host.translation(client.process, base))
      return true
    }
    XCTAssertEqual(completed, true)
  }

  func testAResumeWithoutAPublishedTranslationCommitsNoReverseRelation() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap,
      let slot = host.memory.pointee.slot(ofAddressSpace: map),
      let mapped = host.memory.pointee.mappedPage(at: base, in: map)
    else { return XCTFail("the process has no live address space") }

    let completed: Bool? = withIndexedTranslations(host, records: 1) { indexed in
      // A stale or incorrectly composed publication outcome can legitimately
      // end in `.resume` without a store: the access faults again and is
      // classified afresh. Demand-zero backing makes that exact case here
      // because no frame exists for `UserTranslations` to publish. Repeating
      // it in an index with capacity for exactly one relation also proves the
      // reservation is given back: leaked capacity would refuse the second
      // retry before publication was even attempted.
      let outcome = PageFaultOutcome.publish(
        PageFaultPublication(
          pageBase: base, object: mapped.object, objectPage: mapped.page,
          writable: false, executable: false, cachePolicy: .writeBack, largePage: nil))
      for _ in 0..<2 {
        let disposition: PageFaultDisposition? = host.memory.pointee.serialized {
          indexed.settle(slot: slot, outcome, objects: host.composition.pointee.objects)
        }
        XCTAssertEqual(disposition, .resume)
      }
      XCTAssertNil(host.translation(client.process, base))
      XCTAssertTrue(entries(host, indexed, slot: slot).isEmpty)
      return true
    }
    XCTAssertEqual(completed, true)
  }
}
