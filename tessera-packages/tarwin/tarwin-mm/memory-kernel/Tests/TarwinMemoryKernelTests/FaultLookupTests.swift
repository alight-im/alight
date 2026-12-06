import TarwinMM
import TarwinMMVirt
import TarwinMemoryKernel
import XCTest

/// The kernel memory owner's serialized fault snapshot is the input the
/// virtual-memory coordinator plans from: mapping, protection, backing and
/// epoch evidence must all describe the same instant.
final class FaultLookupTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000
  private let page: UInt64 = 4096

  private func lookup(
    _ host: Host, _ client: Client, _ address: UInt64
  ) -> VirtMappingLookup? {
    host.memory.pointee.faultLookup(
      at: address, in: client.process.pointee.initialMap ?? 0)
  }

  func testFaultLookupJoinsDemandZeroMappingEvidenceInOneSnapshot() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 2).first
    XCTAssertEqual(client.map(object, pages: 2, at: base).status, 0)

    guard case .mapping(let snapshot)? = lookup(host, client, base) else {
      return XCTFail("a mapped demand-zero page did not produce mapping evidence")
    }
    XCTAssertEqual(snapshot.base, base)
    XCTAssertEqual(snapshot.size, 2 * page)
    XCTAssertTrue(snapshot.readable)
    XCTAssertTrue(snapshot.writable)
    XCTAssertFalse(snapshot.executable)
    XCTAssertEqual(snapshot.backing.kind, .demandZero)
    XCTAssertTrue(snapshot.backing.identity.valid)
    XCTAssertEqual(snapshot.backing.identity.backing.kind, .legacy)
    XCTAssertFalse(snapshot.backing.exclusive)
    XCTAssertNil(snapshot.backing.lease)
    XCTAssertNotEqual(snapshot.mappingEpoch, 0)
    XCTAssertEqual(lookup(host, client, base), .mapping(snapshot))
    XCTAssertEqual(lookup(host, client, base + 2 * page), .unmapped)
  }

  func testFaultLookupFollowsBackingReplacementAndMappingEpoch() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 2).first
    XCTAssertEqual(client.map(object, pages: 2, at: base).status, 0)
    guard case .mapping(let demandZero)? = lookup(host, client, base) else {
      return XCTFail("the initial demand-zero snapshot is absent")
    }

    XCTAssertEqual(host.fault(client.process, base, .write), .resume)
    guard case .mapping(let resident)? = lookup(host, client, base) else {
      return XCTFail("the resolved page did not produce mapping evidence")
    }
    XCTAssertEqual(resident.backing.kind, .resident)
    XCTAssertEqual(resident.backing.identity.backing.kind, .residentFrame)
    XCTAssertNotEqual(resident.backing.identity.backing, demandZero.backing.identity.backing)
    XCTAssertTrue(resident.backing.exclusive)
    XCTAssertEqual(resident.mappingEpoch, demandZero.mappingEpoch)

    XCTAssertEqual(client.unmap(base, pages: 1), 0)
    XCTAssertEqual(lookup(host, client, base), .unmapped)
    guard case .mapping(let remaining)? = lookup(host, client, base + page) else {
      return XCTFail("the remaining mapping half is absent")
    }
    XCTAssertNotEqual(remaining.mappingEpoch, resident.mappingEpoch)
  }

  /// Directed publication reacquires logical backing ownership through the
  /// generation-qualified evidence carried by the fault snapshot. A live
  /// object reconstructs exactly; zero-generation compatibility evidence and
  /// malformed object evidence are refused before any object entry is read.
  func testBackingEvidenceReacquiresTheLiveObjectGeneration() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [9]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap,
      case .mapping(let snapshot)? = lookup(host, client, base),
      let mapped = host.memory.pointee.mappedPage(at: base, in: map)
    else { return XCTFail("setup") }

    let identity = snapshot.backing.identity
    XCTAssertNotEqual(identity.objectGeneration, 0)
    XCTAssertEqual(
      host.memory.pointee.reacquireObject(forBacking: identity), mapped.object)
    let ungenerated = VirtBackingIdentity(
      object: identity.object, page: identity.page, backing: identity.backing)
    XCTAssertNil(host.memory.pointee.reacquireObject(forBacking: ungenerated))
    let malformed = VirtBackingIdentity(
      object: 0, page: identity.page, backing: identity.backing,
      objectGeneration: identity.objectGeneration)
    XCTAssertNil(host.memory.pointee.reacquireObject(forBacking: malformed))
  }

  func testFaultLookupNamesOnlyALiveAddressSpace() {
    let host = Host()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertNotNil(lookup(host, client, base))
    XCTAssertNil(host.memory.pointee.faultLookup(at: base, in: 0xdead_beef))

    client.exit()
    host.tick()
    XCTAssertNil(lookup(host, client, base))
  }
}
