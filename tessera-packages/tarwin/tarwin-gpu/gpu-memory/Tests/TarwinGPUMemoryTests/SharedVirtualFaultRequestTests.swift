import TarwinDevice
import TarwinGPUMemory
import TarwinMM
import XCTest

final class SharedVirtualFaultRequestTests: XCTestCase {
  private func bind(_ host: SharedHost, process: UInt64) -> UInt32 {
    XCTAssertTrue(host.occupyDomain(process: process))
    guard let binding = host.domain.pointee.binding(forProcess: process) else {
      XCTFail("the domain did not retain the test binding")
      return 0
    }
    return binding.pasid
  }

  /// The fault request crosses exactly once from the domain's object-process
  /// namespace into the memory manager's address-space namespace, carrying
  /// the domain-selected PASID, nonzero table epoch and exact access bits.
  func testRequestConstructionKeepsTheTwoProcessNamespacesExact() {
    let host = SharedHost()
    let process: UInt64 = 91
    let memorySpace = host.memorySpace(forObjectProcess: process)
    let pasid = bind(host, process: process)
    let address = sharedBase + UInt64(pageBytes)

    let request = GpuSharedVirtualFaultRequest.make(
      domain: host.domain.pointee, objectProcess: process, memorySpace: memorySpace,
      pageTableEpoch: 77, address: address, access: [.read, .write],
      kind: .pageRequestInterface)

    XCTAssertNotEqual(memorySpace, process)
    XCTAssertEqual(request?.kind, .pageRequestInterface)
    XCTAssertEqual(request?.device, sharedGroup)
    XCTAssertEqual(request?.pasid, pasid)
    XCTAssertEqual(request?.process, memorySpace)
    XCTAssertEqual(request?.address, address)
    XCTAssertEqual(request?.write, true)
    XCTAssertEqual(request?.execute, false)
    XCTAssertEqual(request?.pageTableEpoch, 77)
  }

  /// ATS uses the same identity and epoch authentication as PRI; zero is not
  /// reserved as an invalid device address here because request construction
  /// must not invent memory-policy restrictions the mapping owner already has.
  func testAtsRequestAndAddressZeroRemainExactInputs() {
    let host = SharedHost()
    let process: UInt64 = 92
    let memorySpace = host.memorySpace(forObjectProcess: process)
    let pasid = bind(host, process: process)

    let request = GpuSharedVirtualFaultRequest.make(
      domain: host.domain.pointee, objectProcess: process, memorySpace: memorySpace,
      pageTableEpoch: 4, address: 0, access: .execute,
      kind: .addressTranslationServices)

    XCTAssertEqual(request?.kind, .addressTranslationServices)
    XCTAssertEqual(request?.pasid, pasid)
    XCTAssertEqual(request?.address, 0)
    XCTAssertEqual(request?.write, false)
    XCTAssertEqual(request?.execute, true)
  }

  /// Every malformed or unauthenticated input fails before the memory owner:
  /// no live binding, no memory-space name, no nonzero epoch, no valid access,
  /// unknown permission bits, or write and execute together.
  func testMalformedAndUnauthenticatedRequestsFailClosed() {
    let host = SharedHost()
    let process: UInt64 = 93
    let memorySpace = host.memorySpace(forObjectProcess: process)
    let access: SvaPagePermissions = .read
    func make(
      objectProcess: UInt64 = process, memorySpace: UInt64 = memorySpace,
      epoch: UInt64? = 3, access: SvaPagePermissions = access
    ) -> DevicePageRequest? {
      GpuSharedVirtualFaultRequest.make(
        domain: host.domain.pointee, objectProcess: objectProcess, memorySpace: memorySpace,
        pageTableEpoch: epoch, address: sharedBase, access: access,
        kind: .pageRequestInterface)
    }

    XCTAssertNil(make(), "a process with no binding was serviced")
    _ = bind(host, process: process)
    XCTAssertNotNil(make())
    XCTAssertNil(make(objectProcess: 0), "object process zero was serviced")
    XCTAssertNil(make(memorySpace: 0), "memory-space zero was serviced")
    XCTAssertNil(make(epoch: nil), "a missing table epoch was serviced")
    XCTAssertNil(make(epoch: 0), "table epoch zero was serviced")
    XCTAssertNil(make(access: []), "an empty access was serviced")
    XCTAssertNil(make(access: SvaPagePermissions(rawValue: 8)), "an unknown access bit was serviced")
    XCTAssertNil(make(access: [.write, .execute]), "write-and-execute was serviced")
  }

  /// A binding quarantined anywhere in retirement is not live evidence for a
  /// fresh page request even though its PASID still occupies the domain.
  func testRetiringBindingIsNotServiceEvidence() {
    let host = SharedHost()
    let process: UInt64 = 94
    let pasid = bind(host, process: process)
    XCTAssertFalse(
      host.domain.pointee.retire(
        pasid: pasid,
        stopRequests: { _, _ in .uncertain },
        detach: { _, _ in .complete },
        invalidateIotlb: { _, _ in .complete },
        invalidateAtc: { _, _ in .complete },
        drainWrites: { _, _ in .complete },
        releasePageTables: { _, _ in .complete }))

    let request = GpuSharedVirtualFaultRequest.make(
      domain: host.domain.pointee, objectProcess: process,
      memorySpace: host.memorySpace(forObjectProcess: process), pageTableEpoch: 8,
      address: sharedBase, access: .read, kind: .pageRequestInterface)

    XCTAssertNil(request)
  }
}
