import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// `KernelMemorySpace.queryRange` is the composition's own form of
/// `Memory.query`: one serialized answer for the live mapping/reservation
/// indexes and the object backing state they name. These tests hold the
/// lookup to the caller operation's exact precedence and geometry while
/// proving that the query itself neither materializes backing nor transfers
/// object ownership.
final class DirectQueryTests: XCTestCase {
  private let base: UInt64 = 0x800_0070_0000

  /// Create a composition-owned anonymous object of `pages` pages.
  private func createObject(_ host: Host, pages: Int) -> MemoryObjectHandle? {
    KernelMemorySpace<HostLock>.createObject(
      UnsafePointer(host.memory), kind: .anonymous, pages: pages) ?? nil
  }

  /// Map `pages` of `object` from byte `offset` at `address` through the
  /// composition map path.
  private func map(
    _ host: Host, _ client: inout Client, _ object: MemoryObjectHandle,
    offset: UInt64 = 0, pages: UInt64, protection: UInt64 = Client.readWrite,
    rights: UInt64 = TarwinRights.read | TarwinRights.write,
    at address: UInt64
  ) -> UInt64? {
    guard let map = client.process.pointee.initialMap else { return nil }
    _ = host.memory.pointee.reserveRange(base: address, size: pages * Host.pageSize, in: map)
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory),
      object: object, offset: offset, size: pages * Host.pageSize,
      protection: protection, rights: rights,
      at: address, in: map, machine: host.machine())
    return placed ?? nil
  }

  private func query(_ host: Host, _ map: UInt64, _ address: UInt64) -> KernelMemoryRangeQuery? {
    host.memory.pointee.queryRange(at: address, in: map) ?? nil
  }

  private func mapping(_ result: KernelMemoryRangeQuery?) -> KernelMemoryMappingQuery? {
    guard case .mapping(let mapping)? = result else { return nil }
    return mapping
  }

  /// An interior byte answers the exact mapping extent, object geometry,
  /// authority and options of one serialized mapping record.
  func testMappingQueryAnswersExactGeometryAndAuthority() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 4),
      let mapName = client.process.pointee.initialMap
    else { return XCTFail("fixture creation refused") }

    XCTAssertEqual(
      (map(host, &client, object, offset: Host.pageSize, pages: 2,
        protection: Client.read, rights: TarwinRights.read | TarwinRights.write,
        at: base) ?? nil),
      base)

    guard let found = mapping(query(host, mapName, base + 37)) else {
      return XCTFail("the mapping query found no mapping")
    }
    XCTAssertEqual(found.base, base)
    XCTAssertEqual(found.size, 2 * Host.pageSize)
    XCTAssertEqual(found.object, object)
    XCTAssertEqual(found.objectOffset, Host.pageSize)
    XCTAssertEqual(found.protection, .read)
    XCTAssertEqual(found.options, UInt32(MemoryCallConstants.mapFixed))
    XCTAssertEqual(found.objectKoid, 0)
    XCTAssertTrue(found.readRight)
    XCTAssertTrue(found.writeRight)
    XCTAssertFalse(found.executeRight)

    // Addresses just outside the extent are neither this mapping nor part
    // of the one fixed reservation interval that mapping placement used.
    XCTAssertNil(query(host, mapName, base - 1))
    XCTAssertNil(mapping(query(host, mapName, base + 2 * Host.pageSize)))
  }

  /// Mapping evidence wins over reservation evidence, while an unoccupied
  /// byte of the same fixed interval still answers the exact reservation.
  func testMappingTakesPrecedenceOverItsReservation() {
    let host = Host()
    let client = Client(host)
    guard let object = createObject(host, pages: 1),
      let mapName = client.process.pointee.initialMap
    else { return XCTFail("fixture creation refused") }

    XCTAssertEqual(
      host.memory.pointee.reserveRange(base: base, size: 4 * Host.pageSize, in: mapName),
      true)

    // A second overlapping reservation is refused, but the broad fixed
    // reservation is exactly the authority the inner mapping needs. The
    // broad reservation remains reservation evidence outside the mapping.
    XCTAssertEqual(
      host.memory.pointee.reserveRange(
        base: base + Host.pageSize, size: Host.pageSize, in: mapName),
      false,
      "the broad reservation already occupies the inner extent")
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.mapObject(
        UnsafePointer(host.memory), object: object, offset: 0, size: Host.pageSize,
        protection: Client.readWrite, rights: TarwinRights.read | TarwinRights.write,
        at: base + Host.pageSize, in: mapName, machine: host.machine()) ?? nil,
      base + Host.pageSize)

    guard case .reservation(let reservationBase, let reservationSize)? =
      query(host, mapName, base)
    else { return XCTFail("the outer reservation did not answer its first page") }
    XCTAssertEqual(reservationBase, base)
    XCTAssertEqual(reservationSize, 4 * Host.pageSize)
    XCTAssertNotNil(mapping(query(host, mapName, base + Host.pageSize)))
    guard case .reservation(let tailBase, let tailSize)? =
      query(host, mapName, base + 2 * Host.pageSize)
    else { return XCTFail("the outer reservation did not answer its tail") }
    XCTAssertEqual(tailBase, base)
    XCTAssertEqual(tailSize, 4 * Host.pageSize)
  }

  /// Committed-byte evidence follows backing residency exactly and the
  /// query itself does not fault storage into existence.
  func testCommittedBytesTrackBackingWithoutMaterializingIt() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 2),
      let mapName = client.process.pointee.initialMap
    else { return XCTFail("fixture creation refused") }
    XCTAssertEqual((map(host, &client, object, pages: 2, at: base) ?? nil), base)

    guard let initial = mapping(query(host, mapName, base)) else {
      return XCTFail("the initial mapping query found no mapping")
    }
    XCTAssertEqual(initial.committedBytes, 0)
    XCTAssertNil(host.translation(client.process, base),
      "the query published a translation without a fault")

    XCTAssertEqual(
      KernelMemorySpace<HostLock>.commitRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize,
        in: mapName, machine: host.machine()),
      true)
    XCTAssertNil(host.translation(client.process, base),
      "backing commitment is not user translation publication")

    guard let committed = mapping(query(host, mapName, base)) else {
      return XCTFail("the committed mapping query found no mapping")
    }
    XCTAssertEqual(committed.committedBytes, Host.pageSize)

    XCTAssertEqual(
      KernelMemorySpace<HostLock>.decommitRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize,
        in: mapName, machine: host.machine()),
      true)
    guard let decommitted = mapping(query(host, mapName, base)) else {
      return XCTFail("the decommitted mapping query found no mapping")
    }
    XCTAssertEqual(decommitted.committedBytes, 0)
  }

  /// Partial unmap splits the mapping index, and queries of the fragments
  /// answer their exact adjusted object offsets rather than the original
  /// extent's geometry. Reprotection is visible in the same serialized
  /// record a later operation reads.
  func testQueryFollowsProtectionAndMappingSplits() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 3),
      let mapName = client.process.pointee.initialMap
    else { return XCTFail("fixture creation refused") }
    XCTAssertEqual((map(host, &client, object, pages: 3, at: base) ?? nil), base)

    XCTAssertEqual(
      KernelMemorySpace<HostLock>.protectRange(
        UnsafePointer(host.memory), base: base, size: 3 * Host.pageSize,
        protection: Client.read, in: mapName, machine: host.machine()),
      true)
    guard let reprotected = mapping(query(host, mapName, base)) else {
      return XCTFail("the reprotected mapping query found no mapping")
    }
    XCTAssertEqual(reprotected.protection, .read)

    XCTAssertEqual(
      KernelMemorySpace<HostLock>.unmapRange(
        UnsafePointer(host.memory), base: base + Host.pageSize, size: Host.pageSize,
        in: mapName, machine: host.machine()),
      true)

    guard let first = mapping(query(host, mapName, base)) else {
      return XCTFail("the leading split fragment did not query as a mapping")
    }
    XCTAssertEqual(first.base, base)
    XCTAssertEqual(first.size, Host.pageSize)
    XCTAssertEqual(first.objectOffset, 0)
    XCTAssertNil(mapping(query(host, mapName, base + Host.pageSize)))
    guard let last = mapping(query(host, mapName, base + 2 * Host.pageSize)) else {
      return XCTFail("the trailing split fragment did not query as a mapping")
    }
    XCTAssertEqual(last.base, base + 2 * Host.pageSize)
    XCTAssertEqual(last.size, Host.pageSize)
    XCTAssertEqual(last.objectOffset, 2 * Host.pageSize)
  }

  /// A process-visible Memory object reports the same kernel object
  /// identity `Memory.query` would put on the wire, while the returned
  /// object handle remains internal evidence rather than a new reference.
  func testCallerCreatedMappingReportsItsQueryKoid() {
    let host = Host()
    var client = Client(host)
    guard let mapName = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    let created = client.create(pages: 1)
    XCTAssertEqual(created.status, 0)
    let handle = created.first
    var expectedKoid: UInt64 = 0
    _ = client.calls.withObject(named: handle, need: 0) { header in
      expectedKoid = header.pointee.koid
    }
    XCTAssertNotEqual(expectedKoid, 0)
    XCTAssertEqual(
      host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: mapName),
      true)
    XCTAssertEqual(
      client.map(handle, pages: 1, at: base, options: MemoryCallConstants.mapFixed).status, 0)

    guard let found = mapping(query(host, mapName, base)) else {
      return XCTFail("the caller-created mapping query found no mapping")
    }
    XCTAssertEqual(found.objectKoid, expectedKoid)
    XCTAssertEqual(found.base, base)
    XCTAssertEqual(found.size, Host.pageSize)

    // Querying does not consume or mint ownership: the caller's handle
    // still writes the object after the query.
    XCTAssertEqual(client.write(handle, [0x1122_3344_5566_7788]), 0)
    XCTAssertEqual(client.read(handle, count: 1), [0x1122_3344_5566_7788])
  }

  /// Unmapping removes exactly the mapping answer and releases the fixed
  /// reservation fragment the range covered, while an explicitly
  /// unreserved empty interval is the composition's rollback edge. Dead or
  /// unnamed spaces have no memory answer.
  func testUnmappedUnreservedAndDeadRangesAnswerNoMapping() {
    let host = Host()
    var client = Client(host)
    guard let object = createObject(host, pages: 1),
      let mapName = client.process.pointee.initialMap
    else { return XCTFail("fixture creation refused") }
    XCTAssertEqual((map(host, &client, object, pages: 1, at: base) ?? nil), base)
    XCTAssertNotNil(mapping(query(host, mapName, base)))

    XCTAssertEqual(
      KernelMemorySpace<HostLock>.unmapRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize,
        in: mapName, machine: host.machine()),
      true)
    XCTAssertNil(query(host, mapName, base),
      "unmapping released the one fixed reservation fragment it covered")

    let rollbackBase = base + 4 * Host.pageSize
    XCTAssertEqual(
      host.memory.pointee.reserveRange(base: rollbackBase, size: Host.pageSize, in: mapName),
      true)
    guard case .reservation(let reservationBase, let reservationSize)? =
      query(host, mapName, rollbackBase)
    else { return XCTFail("the rollback reservation did not answer before release") }
    XCTAssertEqual(reservationBase, rollbackBase)
    XCTAssertEqual(reservationSize, Host.pageSize)
    XCTAssertEqual(host.memory.pointee.unreserveRange(base: rollbackBase, in: mapName), true)
    XCTAssertNil(query(host, mapName, rollbackBase))

    XCTAssertNil(query(host, 0xdead_beef, base))
  }
}
