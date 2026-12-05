import TarwinArchHostedMachine
import TarwinDevice
import XCTest

@testable import TarwinArchHostedDevice

// The hosted unit driven through tarwin-device's `DmaTranslation` protocol:
// the kernel-facing translation semantics of section 19.4 rule 1, with the
// machine's own DMA as the evidence of what was installed.
final class DmaTranslationTests: XCTestCase {
  private var allocations: [UnsafeMutableRawPointer] = []

  override func tearDown() {
    for allocation in allocations { allocation.deallocate() }
    allocations = []
  }

  private func makeUnit(
    addressBits: Int = 48, domainCapacity: Int = 256, cacheEntries: Int = 64
  ) throws -> HostedIOMMU {
    try XCTUnwrap(
      HostedIOMMU(
        addressBits: addressBits, domainCapacity: domainCapacity,
        translationCacheEntries: cacheEntries))
  }

  /// One zeroed page of the unit's size, its host address being the frame
  /// the kernel's pin would name on the hosted machine.
  private func frame(_ unit: HostedIOMMU, fill: UInt8 = 0) -> UInt64 {
    let page = unit.pageBytes
    let memory = UnsafeMutableRawPointer.allocate(byteCount: page, alignment: page)
    memory.initializeMemory(as: UInt8.self, repeating: fill, count: page)
    allocations.append(memory)
    return UInt64(UInt(bitPattern: memory))
  }

  private func frameMemory(_ frame: UInt64) -> UnsafeMutableRawPointer {
    UnsafeMutableRawPointer(bitPattern: UInt(frame))!
  }

  private func read(
    _ unit: HostedIOMMU, _ device: UInt64, _ address: UInt64, _ count: Int
  ) -> (bytes: [UInt8], moved: Int) {
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 1)
    defer { buffer.deallocate() }
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
    let moved = unit.deviceRead(device: device, address: address, into: buffer)
    return (Array(buffer), moved)
  }

  @discardableResult
  private func write(
    _ unit: HostedIOMMU, _ device: UInt64, _ address: UInt64, _ bytes: [UInt8]
  ) -> Int {
    bytes.withUnsafeBytes { unit.deviceWrite(device: device, address: address, from: $0) }
  }

  func testUnitShapeFollowsTheMachine() throws {
    let unit = try makeUnit(addressBits: 39, domainCapacity: 4)
    let translation = HostedDmaTranslation(unit: unit)
    XCTAssertEqual(translation.pageBytes, UInt64(unit.pageBytes))
    XCTAssertEqual(translation.aperture.base, UInt64(unit.pageBytes))
    XCTAssertEqual(
      translation.aperture.length, (UInt64(1) << 39) - UInt64(unit.pageBytes))
    XCTAssertEqual(translation.domainLimit, 4)
    XCTAssertTrue(translation.deviceCaches)
  }

  func testDomainIdentifiersAreKernelChoseAndNonzero() throws {
    let unit = try makeUnit(domainCapacity: 1)
    var translation = HostedDmaTranslation(unit: unit)
    if case .some = translation.makeDomain(id: 0) { XCTFail("identifier zero is no domain") }
    if case .some = translation.makeDomain(id: 2) {
      XCTFail("beyond the unit's limit is no domain")
    }
    let domain = translation.makeDomain(id: 1)!
    XCTAssertEqual(domain.id, 1)
  }

  func testBlockedBindingReachesNothingBeforeActivation() throws {
    let unit = try makeUnit()
    var translation = HostedDmaTranslation(unit: unit)
    let domain = translation.makeDomain(id: 1)!
    var binding = translation.bind(domain, requester: 0x20, deviceCache: false)!
    let frame = frame(unit, fill: 0x5a)
    let iova = translation.aperture.base
    XCTAssertTrue(
      translation.mapPage(domain, iova: iova, frame: frame, access: .both, memoryReadable: true))
    let (bytes, moved) = read(unit, 0x20, iova, 8)
    XCTAssertEqual(moved, 0)
    XCTAssertEqual(bytes, [UInt8](repeating: 0, count: 8))
    let fault = try XCTUnwrap(unit.takeFault())
    XCTAssertEqual(fault.reason, .noDomain)
    XCTAssertTrue(translation.activate(&binding))
    XCTAssertEqual(read(unit, 0x20, iova, 8).moved, 8)
    XCTAssertTrue(translation.retire(&binding))
    _ = domain
  }

  func testExactAccessIsInstalledAndEnforced() throws {
    let unit = try makeUnit()
    var translation = HostedDmaTranslation(unit: unit)
    let domain = translation.makeDomain(id: 1)!
    var binding = translation.bind(domain, requester: 0x20, deviceCache: false)!
    XCTAssertTrue(translation.activate(&binding))
    let readFrame = frame(unit, fill: 0x11)
    let writeOnlyFrame = frame(unit, fill: 0)
    let base = translation.aperture.base
    let page = UInt64(unit.pageBytes)
    XCTAssertTrue(
      translation.mapPage(
        domain, iova: base, frame: readFrame, access: .deviceRead, memoryReadable: true))
    // A write-only page without read authority is exact on this unit, not
    // widened and not refused.
    XCTAssertTrue(
      translation.mapPage(
        domain, iova: base + page, frame: writeOnlyFrame, access: .deviceWrite,
        memoryReadable: false))

    // deviceRead reads the readable page byte for byte.
    let (bytes, moved) = read(unit, 0x20, base, 16)
    XCTAssertEqual(moved, 16)
    XCTAssertEqual(bytes, [UInt8](repeating: 0x11, count: 16))
    // ... but writing it faults with the access refusal.
    XCTAssertEqual(write(unit, 0x20, base, [0xff]), 0)
    XCTAssertEqual(unit.takeFault()?.reason, .permission)

    // The write-only page accepts the write and refuses the read.
    XCTAssertEqual(write(unit, 0x20, base + page, [0xac, 0xdc]), 2)
    XCTAssertEqual(frameMemory(writeOnlyFrame).load(as: UInt8.self), 0xac)
    XCTAssertEqual(frameMemory(writeOnlyFrame).load(fromByteOffset: 1, as: UInt8.self), 0xdc)
    XCTAssertEqual(read(unit, 0x20, base + page, 4).moved, 0)
    XCTAssertEqual(unit.takeFault()?.reason, .permission)
    XCTAssertNil(unit.takeFault())
  }

  func testOccupiedAndQuarantinedPagesAreNeverOverwritten() throws {
    let unit = try makeUnit()
    var translation = HostedDmaTranslation(unit: unit)
    let domain = translation.makeDomain(id: 1)!
    let first = frame(unit)
    let second = frame(unit)
    let iova = translation.aperture.base
    XCTAssertTrue(
      translation.mapPage(domain, iova: iova, frame: first, access: .both, memoryReadable: true))
    XCTAssertFalse(
      translation.mapPage(domain, iova: iova, frame: second, access: .both, memoryReadable: true))
    XCTAssertEqual(translation.leaf(domain, iova: iova), .live(first))
    XCTAssertTrue(translation.detach(domain, iova: iova, frame: first))
    XCTAssertEqual(translation.leaf(domain, iova: iova), .detached(first))
    XCTAssertFalse(
      translation.mapPage(domain, iova: iova, frame: second, access: .both, memoryReadable: true))
    XCTAssertTrue(translation.drainDetached(domain, iova: iova, frame: first))
    XCTAssertEqual(translation.leaf(domain, iova: iova), .vacant)
    XCTAssertTrue(
      translation.mapPage(domain, iova: iova, frame: second, access: .both, memoryReadable: true))
  }

  func testDetachRequiresTheInstalledFrameAndDrainRequiresTheMarker() throws {
    let unit = try makeUnit()
    var translation = HostedDmaTranslation(unit: unit)
    let domain = translation.makeDomain(id: 1)!
    let installed = frame(unit)
    let other = frame(unit)
    let iova = translation.aperture.base
    XCTAssertFalse(translation.detach(domain, iova: iova, frame: installed))
    XCTAssertTrue(
      translation.mapPage(domain, iova: iova, frame: installed, access: .both,
        memoryReadable: true))
    XCTAssertFalse(translation.detach(domain, iova: iova, frame: other))
    XCTAssertFalse(translation.drainDetached(domain, iova: iova, frame: installed))
    XCTAssertTrue(translation.detach(domain, iova: iova, frame: installed))
    XCTAssertFalse(translation.drainDetached(domain, iova: iova, frame: other))
    XCTAssertEqual(translation.leaf(domain, iova: iova), .detached(installed))
  }

  func testMisalignedAndOutsideAddressesAreRefused() throws {
    let unit = try makeUnit(addressBits: 39)
    var translation = HostedDmaTranslation(unit: unit)
    let domain = translation.makeDomain(id: 1)!
    let good = frame(unit)
    let page = UInt64(unit.pageBytes)
    XCTAssertFalse(
      translation.mapPage(domain, iova: 0, frame: good, access: .both, memoryReadable: true))
    XCTAssertFalse(
      translation.mapPage(
        domain, iova: page + 1, frame: good, access: .both, memoryReadable: true))
    XCTAssertFalse(
      translation.mapPage(
        domain, iova: UInt64(1) << 39, frame: good, access: .both, memoryReadable: true))
    let unaligned = UInt64(UInt(bitPattern: frameMemory(good))) + 1
    XCTAssertFalse(
      translation.mapPage(
        domain, iova: page, frame: unaligned, access: .both, memoryReadable: true))
    XCTAssertEqual(translation.leaf(domain, iova: page + 1), .damaged)
    XCTAssertEqual(translation.leaf(domain, iova: 0), .damaged)
    XCTAssertEqual(translation.leaf(domain, iova: page), .vacant)
  }

  /// The retirement hazard of rule 1: detach drops the table entry, yet a
  /// device holding the translation in its own cache still reaches the page
  /// until the kernel's device-cache invalidation; only then does the
  /// machine fault the address. This is why the kernel sequence detach,
  /// unit invalidation, device-cache invalidation, write drain is ordered.
  func testStaleDeviceCacheSurvivesDetachUntilInvalidated() throws {
    let unit = try makeUnit()
    var translation = HostedDmaTranslation(unit: unit)
    let domain = translation.makeDomain(id: 1)!
    var binding = translation.bind(domain, requester: 0x20, deviceCache: true)!
    XCTAssertTrue(translation.activate(&binding))
    let cached = frame(unit, fill: 0x77)
    let iova = translation.aperture.base
    XCTAssertTrue(
      translation.mapPage(domain, iova: iova, frame: cached, access: .both, memoryReadable: true))
    // The first access fills the device's own translation cache.
    XCTAssertEqual(read(unit, 0x20, iova, 8).moved, 8)

    XCTAssertTrue(translation.detach(domain, iova: iova, frame: cached))
    XCTAssertTrue(translation.drainDetached(domain, iova: iova, frame: cached))
    XCTAssertEqual(translation.leaf(domain, iova: iova), .vacant)
    // The table entry is gone and the unit's cache is drained, but the
    // device cache still answers: the page cannot be reused yet.
    let (staleBytes, staleMoved) = read(unit, 0x20, iova, 8)
    XCTAssertEqual(staleMoved, 8)
    XCTAssertEqual(staleBytes, [UInt8](repeating: 0x77, count: 8))
    XCTAssertNotEqual(unit.staleTranslationCount(in: domain.handle), 0)

    XCTAssertTrue(translation.invalidateDeviceCache(requester: 0x20, address: iova, span: 0))
    XCTAssertEqual(read(unit, 0x20, iova, 8).moved, 0)
    XCTAssertEqual(unit.takeFault()?.reason, .notMapped)
    XCTAssertEqual(unit.staleTranslationCount(in: domain.handle), 0)
  }

  func testRetiredRequesterIsBlockedAndCannotRebindWhileAttached() throws {
    let unit = try makeUnit()
    var translation = HostedDmaTranslation(unit: unit)
    let domain = translation.makeDomain(id: 1)!
    var binding = translation.bind(domain, requester: 0x20, deviceCache: false)!
    XCTAssertTrue(translation.activate(&binding))
    let memory = frame(unit, fill: 0x42)
    let iova = translation.aperture.base
    XCTAssertTrue(
      translation.mapPage(domain, iova: iova, frame: memory, access: .both, memoryReadable: true))
    XCTAssertTrue(translation.retire(&binding))
    XCTAssertEqual(read(unit, 0x20, iova, 8).moved, 0)
    XCTAssertEqual(unit.takeFault()?.reason, .noDomain)
    // A second retirement is no success, and the binding cannot reactivate
    // the device while another domain holds it; after a fresh bind the same
    // requester attaches cleanly.
    XCTAssertFalse(translation.retire(&binding))
    let other = translation.makeDomain(id: 2)!
    var rebinding = translation.bind(other, requester: 0x20, deviceCache: false)!
    XCTAssertTrue(translation.activate(&rebinding))
    XCTAssertEqual(read(unit, 0x20, iova, 8).moved, 0)
    XCTAssertEqual(unit.takeFault()?.reason, .notMapped)
  }

  func testIsolatedDomainsDoNotShareTranslations() throws {
    let unit = try makeUnit()
    var translation = HostedDmaTranslation(unit: unit)
    let first = translation.makeDomain(id: 1)!
    let second = translation.makeDomain(id: 2)!
    var firstBinding = translation.bind(first, requester: 0x20, deviceCache: false)!
    var secondBinding = translation.bind(second, requester: 0x28, deviceCache: false)!
    XCTAssertTrue(translation.activate(&firstBinding))
    XCTAssertTrue(translation.activate(&secondBinding))
    let memory = frame(unit, fill: 0x33)
    let iova = translation.aperture.base
    XCTAssertTrue(
      translation.mapPage(first, iova: iova, frame: memory, access: .both, memoryReadable: true))
    XCTAssertEqual(read(unit, 0x20, iova, 8).moved, 8)
    // The second slot's device cannot reach the first's mapping at the same
    // I/O virtual address: its own domain is empty there.
    XCTAssertEqual(read(unit, 0x28, iova, 8).moved, 0)
    XCTAssertEqual(unit.takeFault()?.reason, .notMapped)
    XCTAssertNil(unit.takeFault())
  }

  func testDestroyedDomainReleasesItsLeafRecords() throws {
    let unit = try makeUnit()
    var translation = HostedDmaTranslation(unit: unit)
    let domain = translation.makeDomain(id: 1)!
    let memory = frame(unit)
    let iova = translation.aperture.base
    let mapped = translation.mapPage(
      domain, iova: iova, frame: memory, access: .both, memoryReadable: true)
    XCTAssertTrue(mapped)
    let destroyed = translation.destroyDomain(domain)
    XCTAssertTrue(destroyed)
    // The handle is dead: mapping or reading through it cannot install or
    // report anything any more, and the unit hands out a fresh domain.
    let successor = translation.makeDomain(id: 1)!
    XCTAssertEqual(translation.leaf(successor, iova: iova), .vacant)
  }
}
