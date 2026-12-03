import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Whole host pages for a test, zeroed, freed with the value.
private final class Pages {
  let base: UnsafeMutableRawPointer
  let pageBytes: Int
  init(_ count: Int) {
    pageBytes = hostPageBytes()
    base = UnsafeMutableRawPointer.allocate(byteCount: count * pageBytes, alignment: pageBytes)
    base.initializeMemory(as: UInt8.self, repeating: 0, count: count * pageBytes)
  }
  deinit { base.deallocate() }
  func page(_ index: Int) -> UnsafeMutableRawPointer { base + index * pageBytes }
  func byte(_ offset: Int) -> UInt8 { base.load(fromByteOffset: offset, as: UInt8.self) }
}

private final class Word: @unchecked Sendable {
  private let word = KernelAtomicUInt64(0)
  var value: UInt64 { word.loadAcquire() }
  func set(_ value: UInt64) { word.storeRelease(value) }
}

/// Peer-to-peer DMA (section 19.4 item 4).
final class PeerApertureTests: XCTestCase {
  private let storage: UInt64 = 1
  private let gpu: UInt64 = 2
  /// Where the GPU's aperture sits on the bus.
  private func bus(_ unit: HostedIOMMU) -> UInt64 { 1024 * UInt64(unit.pageBytes) }

  private func write(_ unit: HostedIOMMU, _ device: UInt64, _ address: UInt64, _ bytes: [UInt8]) -> Int {
    bytes.withUnsafeBytes { unit.deviceWrite(device: device, address: address, from: $0) }
  }

  private func read(_ unit: HostedIOMMU, _ device: UInt64, _ address: UInt64, _ count: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0xEE, count: count)
    let got = bytes.withUnsafeMutableBytes { unit.deviceRead(device: device, address: address, into: $0) }
    return Array(bytes[0..<got])
  }

  func testADeviceReachesAPeersApertureOnlyWhereItsDomainMapsIt() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let page = UInt64(unit.pageBytes)
    let vram = Pages(4)
    let first = try XCTUnwrap(unit.createDomain())
    let second = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: storage, to: first))
    XCTAssertTrue(unit.attach(device: gpu, to: second))
    XCTAssertTrue(unit.connect(devices: [storage, gpu], redirects: true))
    XCTAssertFalse(unit.reachesDirectly(storage, gpu))
    let aperture = try XCTUnwrap(
      unit.addAperture(device: gpu, busAddress: bus(unit), host: vram.page(0), pageCount: 4))

    // Not by its bus address, and not anywhere before it is mapped.
    XCTAssertEqual(write(unit, storage, bus(unit), [1]), 0)
    XCTAssertEqual(unit.takeFault()?.reason, .notMapped)

    // Two of its pages, for the storage device to write only.
    XCTAssertTrue(
      unit.mapAperture(first, address: 64 * page, aperture: aperture, firstPage: 1, pageCount: 2, access: .deviceWrite))
    XCTAssertEqual(write(unit, storage, 65 * page - 2, [1, 2, 3, 4]), 4)
    XCTAssertEqual(vram.byte(2 * Int(page) - 1), 2)
    XCTAssertEqual(vram.byte(2 * Int(page)), 3)
    XCTAssertEqual(read(unit, storage, 64 * page, 1), [])
    XCTAssertEqual(unit.takeFault()?.reason, .permission)
    // The pages on either side stay out of reach.
    XCTAssertEqual(write(unit, storage, 66 * page - 1, [5, 6]), 1)
    XCTAssertEqual(unit.takeFault()?.address, 66 * page)
    XCTAssertEqual(vram.byte(3 * Int(page)), 0)
    XCTAssertEqual(write(unit, storage, 63 * page, [5]), 0)
    XCTAssertNotNil(unit.takeFault())
    XCTAssertEqual(vram.byte(0), 0)
    XCTAssertEqual(unit.directPeerTransferCount, 0)

    // Pages the aperture does not have cannot be mapped.
    XCTAssertFalse(
      unit.mapAperture(first, address: 80 * page, aperture: aperture, firstPage: 3, pageCount: 2, access: .deviceWrite))
    XCTAssertFalse(
      unit.mapAperture(first, address: 80 * page, aperture: aperture, firstPage: -1, pageCount: 1, access: .deviceWrite))
    XCTAssertEqual(unit.mappedPageCount(in: first), 2)
  }

  func testAnUnmappedAperturePageStaysReachableUntilInvalidated() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let page = UInt64(unit.pageBytes)
    let vram = Pages(1)
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: storage, to: domain, translationCache: true))
    let aperture = try XCTUnwrap(
      unit.addAperture(device: gpu, busAddress: bus(unit), host: vram.page(0), pageCount: 1))
    XCTAssertTrue(unit.mapAperture(domain, address: page, aperture: aperture, pageCount: 1, access: .deviceWrite))
    XCTAssertEqual(write(unit, storage, page, [1]), 1)

    XCTAssertEqual(unit.unmap(domain, address: page, pageCount: 1), 1)
    XCTAssertEqual(unit.staleTranslationCount(in: domain), 2)
    XCTAssertEqual(write(unit, storage, page, [2]), 1)
    XCTAssertEqual(vram.byte(0), 2)
    XCTAssertTrue(unit.invalidate(domain, address: page, pageCount: 1))
    XCTAssertTrue(unit.invalidateDevice(storage, address: page, pageCount: 1))
    XCTAssertEqual(unit.staleTranslationCount(in: domain), 0)
    XCTAssertEqual(write(unit, storage, page, [3]), 0)
    XCTAssertEqual(vram.byte(0), 2)
  }

  func testAnApertureThatIsGoneRefusesEveryTransfer() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let page = UInt64(unit.pageBytes)
    let vram = Pages(1)
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: storage, to: domain))
    let aperture = try XCTUnwrap(
      unit.addAperture(device: gpu, busAddress: bus(unit), host: vram.page(0), pageCount: 1))
    XCTAssertTrue(
      unit.mapAperture(domain, address: page, aperture: aperture, pageCount: 1, access: [.deviceRead, .deviceWrite]))
    XCTAssertEqual(write(unit, storage, page, [1]), 1)

    // The mapping and the cached translation both still name it.
    XCTAssertTrue(unit.removeAperture(aperture))
    XCTAssertFalse(unit.removeAperture(aperture))
    XCTAssertFalse(aperture.isDecoding)
    XCTAssertEqual(write(unit, storage, page, [2]), 0)
    XCTAssertEqual(
      unit.takeFault(), HostedDMAFault(device: storage, address: page, write: true, reason: .peerAbsent))
    XCTAssertEqual(read(unit, storage, page, 1), [])
    XCTAssertEqual(unit.takeFault()?.reason, .peerAbsent)
    XCTAssertEqual(vram.byte(0), 1)
    XCTAssertFalse(unit.mapAperture(domain, address: 2 * page, aperture: aperture, pageCount: 1, access: .deviceRead))

    // The device's memory back at the same bus address is another
    // aperture: the old mapping does not reach it.
    let again = try XCTUnwrap(
      unit.addAperture(device: gpu, busAddress: bus(unit), host: vram.page(0), pageCount: 1))
    XCTAssertEqual(write(unit, storage, page, [3]), 0)
    XCTAssertEqual(unit.takeFault()?.reason, .peerAbsent)
    XCTAssertTrue(again.isDecoding)
  }

  func testASwitchThatDoesNotRedirectLetsPeersReachEachOtherWhateverIsMapped() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let page = UInt64(unit.pageBytes)
    let vram = Pages(2)
    let ram = Pages(1)
    let other: UInt64 = 3
    let first = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: storage, to: first))
    let aperture = try XCTUnwrap(
      unit.addAperture(device: gpu, busAddress: bus(unit), host: vram.page(0), pageCount: 2))
    XCTAssertTrue(unit.connect(devices: [storage, gpu], redirects: false))
    XCTAssertTrue(unit.reachesDirectly(storage, gpu))
    XCTAssertTrue(unit.reachesDirectly(gpu, storage))
    XCTAssertFalse(unit.reachesDirectly(storage, other))
    XCTAssertFalse(unit.reachesDirectly(storage, storage))

    // Nothing is mapped, and the write lands in the peer all the same.
    XCTAssertEqual(write(unit, storage, bus(unit) + 3, [7, 8]), 2)
    XCTAssertEqual(vram.byte(3), 7)
    XCTAssertEqual(read(unit, storage, bus(unit) + 4, 1), [8])
    XCTAssertNil(unit.takeFault())
    XCTAssertEqual(unit.directPeerTransferCount, 2)

    // Even where the domain maps the same address onto memory of its
    // own, the switch routes the request before the unit sees it.
    XCTAssertTrue(
      unit.map(first, address: bus(unit) + page, host: ram.page(0), pageCount: 1, access: .deviceWrite))
    XCTAssertEqual(write(unit, storage, bus(unit) + page, [9]), 1)
    XCTAssertEqual(vram.byte(Int(page)), 9)
    XCTAssertEqual(ram.byte(0), 0)

    // A transfer that runs off the aperture goes on through the unit.
    XCTAssertEqual(write(unit, storage, bus(unit) + 2 * page - 1, [4, 5]), 1)
    XCTAssertEqual(vram.byte(2 * Int(page) - 1), 4)
    XCTAssertEqual(unit.takeFault()?.address, bus(unit) + 2 * page)

    // A device attached to no domain at all is not held back either.
    XCTAssertTrue(unit.detach(device: storage))
    XCTAssertEqual(write(unit, storage, bus(unit), [6]), 1)
    XCTAssertEqual(vram.byte(0), 6)
    // Its own aperture is not a peer's, and a device elsewhere on the
    // bus is not below this switch.
    XCTAssertEqual(write(unit, gpu, bus(unit), [1]), 0)
    XCTAssertEqual(unit.takeFault()?.reason, .noDomain)
    XCTAssertEqual(write(unit, other, bus(unit), [1]), 0)
    XCTAssertEqual(unit.takeFault()?.reason, .noDomain)
    XCTAssertEqual(vram.byte(0), 6)

    // Once the peer stops decoding, the address is nobody's.
    XCTAssertTrue(unit.removeAperture(aperture))
    XCTAssertEqual(write(unit, storage, bus(unit), [2]), 0)
    XCTAssertEqual(unit.takeFault()?.reason, .noDomain)
    XCTAssertEqual(vram.byte(0), 6)
  }

  func testTheBusRefusesWhatItCannotBe() throws {
    let unit = try XCTUnwrap(HostedIOMMU(addressBits: 40))
    let page = UInt64(unit.pageBytes)
    let memory = Pages(4)
    XCTAssertFalse(unit.connect(devices: [1], redirects: true))
    XCTAssertFalse(unit.connect(devices: [1, 1], redirects: true))
    XCTAssertFalse(unit.connect(devices: Array(0...UInt64(HostedIOMMU.maximumSwitchDevices)), redirects: true))
    XCTAssertTrue(unit.connect(devices: [1, 2], redirects: false))
    XCTAssertFalse(unit.connect(devices: [2, 3], redirects: false), "a device is below one switch")
    XCTAssertFalse(unit.reachesDirectly(2, 3))

    XCTAssertNil(unit.addAperture(device: 1, busAddress: page + 1, host: memory.page(0), pageCount: 1))
    XCTAssertNil(unit.addAperture(device: 1, busAddress: page, host: memory.page(0) + 8, pageCount: 1))
    XCTAssertNil(unit.addAperture(device: 1, busAddress: page, host: memory.page(0), pageCount: 0))
    XCTAssertNil(unit.addAperture(device: 1, busAddress: 1 << 40, host: memory.page(0), pageCount: 1))
    XCTAssertNil(unit.addAperture(device: 1, busAddress: (1 << 40) - page, host: memory.page(0), pageCount: 2))
    XCTAssertNotNil(unit.addAperture(device: 1, busAddress: 4 * page, host: memory.page(0), pageCount: 2))
    // Two devices below one switch cannot decode the same bus address.
    XCTAssertNil(unit.addAperture(device: 2, busAddress: 5 * page, host: memory.page(2), pageCount: 1))
    XCTAssertNil(unit.addAperture(device: 2, busAddress: 3 * page, host: memory.page(2), pageCount: 2))
    XCTAssertNotNil(unit.addAperture(device: 2, busAddress: 6 * page, host: memory.page(2), pageCount: 1))
    XCTAssertNotNil(unit.addAperture(device: 2, busAddress: 3 * page, host: memory.page(3), pageCount: 1))

    // Nor can devices that already do be put below one.
    XCTAssertNotNil(unit.addAperture(device: 5, busAddress: 0, host: memory.page(0), pageCount: 2))
    XCTAssertNotNil(unit.addAperture(device: 6, busAddress: page, host: memory.page(2), pageCount: 1))
    XCTAssertFalse(unit.connect(devices: [5, 6], redirects: true))
    XCTAssertTrue(unit.connect(devices: [5, 7], redirects: true))
  }

  func testRemovingAnApertureWaitsOutTransfersSoItsMemoryCanBeReused() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let vram = Pages(1)
    XCTAssertTrue(unit.connect(devices: [storage, gpu], redirects: false))
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 9, to: domain))
    let page = UInt64(unit.pageBytes)
    let base = bus(unit)
    let stop = Word()
    // One device reaches it across the switch, one through its domain.
    let direct = try XCTUnwrap(
      HostThreadHandle(stack: nil) {
        let bytes = [UInt8](repeating: 0xD0, count: 64)
        while stop.value == 0 {
          _ = bytes.withUnsafeBytes { unit.deviceWrite(device: 1, address: base, from: $0) }
          while unit.takeFault() != nil {}
        }
      })
    let mapped = try XCTUnwrap(
      HostThreadHandle(stack: nil) {
        let bytes = [UInt8](repeating: 0xD1, count: 64)
        while stop.value == 0 {
          _ = bytes.withUnsafeBytes { unit.deviceWrite(device: 9, address: page, from: $0) }
        }
      })
    for _ in 0..<1_000 {
      let aperture = try XCTUnwrap(
        unit.addAperture(device: gpu, busAddress: base, host: vram.page(0), pageCount: 1))
      XCTAssertTrue(unit.mapAperture(domain, address: page, aperture: aperture, pageCount: 1, access: .deviceWrite))
      XCTAssertTrue(unit.removeAperture(aperture))
      // The memory is the device model's again.
      vram.page(0).initializeMemory(as: UInt8.self, repeating: 0, count: 64)
      for _ in 0..<4 {
        for offset in 0..<64 where vram.byte(offset) != 0 {
          return XCTFail("a transfer landed after the aperture was removed")
        }
      }
      XCTAssertEqual(unit.unmap(domain, address: page, pageCount: 1), 1)
      XCTAssertTrue(unit.invalidate(domain, address: page, pageCount: 1))
    }
    stop.set(1)
    direct.join()
    mapped.join()
  }
}
