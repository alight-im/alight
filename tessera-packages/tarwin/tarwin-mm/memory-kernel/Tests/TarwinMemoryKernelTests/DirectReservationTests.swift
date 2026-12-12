import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

/// `KernelMemorySpace.reserveRange` and `unreserveRange` are the
/// composition's fixed-address reservation and rollback paths. They are
/// what makes the composition-direct fixed map operation real: a loader
/// cannot make a Memory reserve call for a process it is still building.
final class DirectReservationTests: XCTestCase {
  private let base: UInt64 = 0x800_00a0_0000

  /// Create a composition-owned anonymous object of `pages` pages.
  private func createObject(_ host: Host, pages: Int) -> MemoryObjectHandle? {
    let created: MemoryObjectHandle?? = host.memory.pointee.serialized {
      host.composition.pointee.objects.create(kind: .anonymous, pages: pages)
    }
    return created ?? nil
  }

  /// Map `object` at the exact address through the composition-direct
  /// path. Unlike the test helpers that predate direct reservations, this
  /// helper deliberately does not make a Memory reserve call first.
  private func mapFixed(
    _ host: Host, _ client: inout Client, _ object: MemoryObjectHandle,
    at address: UInt64
  ) -> UInt64? {
    guard let map = client.process.pointee.initialMap else { return nil }
    let placed: UInt64?? = KernelMemorySpace<HostLock>.mapObject(
      UnsafePointer(host.memory), object: object, offset: 0, size: Host.pageSize,
      protection: Client.readWrite, rights: TarwinRights.read | TarwinRights.write,
      at: address, in: map, machine: host.machine())
    return placed ?? nil
  }

  func testAFixedCompositionMappingNeedsTheCompositionReservation() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap,
      let object = createObject(host, pages: 1)
    else { return XCTFail("fixture setup failed") }

    // The fixed-placement rule is exact: no reservation, no fixed mapping.
    XCTAssertEqual(mapFixed(host, &client, object, at: base), nil)
    XCTAssertEqual(host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: map), true)
    XCTAssertEqual(mapFixed(host, &client, object, at: base), base)
    XCTAssertEqual(host.fault(client.process, base, .write), .resume)

    // While the mapping exists the reservation is not rollbackable empty
    // storage; unmapping owns the reservation fragments from here on.
    XCTAssertEqual(host.memory.pointee.unreserveRange(base: base, in: map), false)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.unmapRange(
        UnsafePointer(host.memory), base: base, size: Host.pageSize,
        in: map, machine: host.machine()),
      true)
  }

  func testUnreserveRollsBackAnEmptyReservationExactlyOnce() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap,
      let object = createObject(host, pages: 1)
    else { return XCTFail("fixture setup failed") }

    XCTAssertEqual(host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: map), true)
    XCTAssertEqual(host.memory.pointee.unreserveRange(base: base, in: map), true)
    // Rollback restored the pre-reservation state: fixed placement is
    // refused again and a second release finds no reservation.
    XCTAssertEqual(mapFixed(host, &client, object, at: base), nil)
    XCTAssertEqual(host.memory.pointee.unreserveRange(base: base, in: map), false)

    // The same interval can be reserved again after exact rollback.
    XCTAssertEqual(host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: map), true)
    XCTAssertEqual(mapFixed(host, &client, object, at: base), base)
  }

  func testAReservationExcludesDynamicPlacementUntilReleased() {
    let host = Host()
    var client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    XCTAssertEqual(host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: map), true)

    let first = client.create(pages: 1).first
    let placedWhileReserved = client.map(first, pages: 1, at: base)
    XCTAssertEqual(placedWhileReserved.status, 0)
    XCTAssertNotEqual(placedWhileReserved.first, base)

    XCTAssertEqual(host.memory.pointee.unreserveRange(base: base, in: map), true)
    let second = client.create(pages: 1).first
    let placedAfterRelease = client.map(second, pages: 1, at: base)
    XCTAssertEqual(placedAfterRelease.status, 0)
    XCTAssertEqual(placedAfterRelease.first, base)
  }

  func testValidationOverlapAndCapacityRefusals() {
    let host = Host()
    let client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }

    XCTAssertEqual(host.memory.pointee.reserveRange(base: base, size: 0, in: map), false)
    XCTAssertEqual(host.memory.pointee.reserveRange(base: base + 1, size: Host.pageSize, in: map), false)
    XCTAssertEqual(host.memory.pointee.reserveRange(base: base, size: Host.pageSize + 1, in: map), false)
    XCTAssertEqual(
      host.memory.pointee.reserveRange(
        base: UInt64.max - 4095, size: 8192, in: map),
      false)

    // Overlap is refused even when the candidate does not start at an
    // existing reservation's base: this range reaches the reservation two
    // pages above `base`.
    XCTAssertEqual(
      host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: map),
      true)
    XCTAssertEqual(
      host.memory.pointee.reserveRange(
        base: base + 2 * Host.pageSize, size: Host.pageSize, in: map),
      true)
    XCTAssertEqual(
      host.memory.pointee.reserveRange(
        base: base + Host.pageSize, size: 2 * Host.pageSize, in: map),
      false)

    // The fixture gives an address space four reservation records. Two
    // more disjoint exact intervals fill it; the fifth fails rather than
    // allocating or overwriting another record.
    for index in 2..<UInt64(4) {
      XCTAssertEqual(
        host.memory.pointee.reserveRange(
          base: base + index * 2 * Host.pageSize, size: Host.pageSize, in: map),
        true)
    }
    XCTAssertEqual(
      host.memory.pointee.reserveRange(base: base + 8 * Host.pageSize, size: Host.pageSize, in: map),
      false)
    for index in 0..<UInt64(4) {
      XCTAssertEqual(
        host.memory.pointee.unreserveRange(base: base + index * 2 * Host.pageSize, in: map),
        true)
    }
  }

  func testEndedProcessReservationsAreRefused() {
    let host = Host()
    let client = Client(host)
    guard let map = client.process.pointee.initialMap else {
      return XCTFail("the client has no address space")
    }
    XCTAssertEqual(host.memory.pointee.reserveRange(base: base, size: Host.pageSize, in: map), true)
    client.exit()
    host.tick()

    XCTAssertEqual(host.memory.pointee.reserveRange(base: base + 4096, size: Host.pageSize, in: map), false)
    XCTAssertEqual(host.memory.pointee.unreserveRange(base: base, in: map), false)
  }
}
