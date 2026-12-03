import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Whole host pages for a test, zeroed, freed with the value.
private final class Pages {
  let base: UnsafeMutableRawPointer
  let pageBytes: Int
  let count: Int
  init(_ count: Int) {
    pageBytes = hostPageBytes()
    self.count = count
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

final class IOMMUTests: XCTestCase {
  private func write(_ unit: HostedIOMMU, _ device: UInt64, _ address: UInt64, _ bytes: [UInt8]) -> Int {
    bytes.withUnsafeBytes { unit.deviceWrite(device: device, address: address, from: $0) }
  }

  private func read(_ unit: HostedIOMMU, _ device: UInt64, _ address: UInt64, _ count: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0xEE, count: count)
    let got = bytes.withUnsafeMutableBytes { unit.deviceRead(device: device, address: address, into: $0) }
    return Array(bytes[0..<got])
  }

  func testADeviceReachesOnlyWhatItsOwnDomainMaps() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let page = UInt64(unit.pageBytes)
    let memory = Pages(2)
    let first = try XCTUnwrap(unit.createDomain())
    let second = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: first))
    XCTAssertTrue(unit.attach(device: 2, to: second))
    XCTAssertTrue(
      unit.map(first, address: 16 * page, host: memory.page(0), pageCount: 1, access: [.deviceRead, .deviceWrite]))

    XCTAssertEqual(write(unit, 1, 16 * page + 5, [7, 8, 9]), 3)
    XCTAssertEqual(memory.byte(5), 7)
    XCTAssertEqual(read(unit, 1, 16 * page + 6, 2), [8, 9])
    XCTAssertNil(unit.takeFault())

    // The same address in another domain, and a device in no domain.
    XCTAssertEqual(write(unit, 2, 16 * page + 5, [1]), 0)
    XCTAssertEqual(
      unit.takeFault(),
      HostedDMAFault(device: 2, address: 16 * page + 5, write: true, reason: .notMapped))
    XCTAssertEqual(read(unit, 3, 16 * page, 4), [])
    XCTAssertEqual(
      unit.takeFault(), HostedDMAFault(device: 3, address: 16 * page, write: false, reason: .noDomain))
    XCTAssertEqual(memory.byte(5), 7)
    XCTAssertNil(unit.takeFault())
  }

  func testATransferEndsAtTheFirstRefusedPage() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let page = UInt64(unit.pageBytes)
    let memory = Pages(3)
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 9, to: domain))
    // Two adjacent I/O pages onto host pages 2 and 0, then a hole.
    XCTAssertTrue(unit.map(domain, address: 4 * page, host: memory.page(2), pageCount: 1, access: .deviceWrite))
    XCTAssertTrue(unit.map(domain, address: 5 * page, host: memory.page(0), pageCount: 1, access: .deviceWrite))
    let bytes = [UInt8](repeating: 0x5A, count: unit.pageBytes + 100)
    XCTAssertEqual(write(unit, 9, 5 * page - 20, bytes), unit.pageBytes + 20)
    XCTAssertEqual(memory.byte(3 * unit.pageBytes - 20), 0x5A)
    XCTAssertEqual(memory.byte(3 * unit.pageBytes - 21), 0)
    XCTAssertEqual(memory.byte(unit.pageBytes - 1), 0x5A)
    XCTAssertEqual(memory.byte(unit.pageBytes), 0)
    XCTAssertEqual(
      unit.takeFault(), HostedDMAFault(device: 9, address: 6 * page, write: true, reason: .notMapped))
  }

  func testDirectionIsEnforcedPerPage() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let page = UInt64(unit.pageBytes)
    let memory = Pages(2)
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 4, to: domain))
    XCTAssertTrue(unit.map(domain, address: 0, host: memory.page(0), pageCount: 1, access: .deviceRead))
    XCTAssertTrue(unit.map(domain, address: page, host: memory.page(1), pageCount: 1, access: .deviceWrite))
    XCTAssertEqual(read(unit, 4, 0, 8).count, 8)
    XCTAssertEqual(write(unit, 4, 0, [1]), 0)
    XCTAssertEqual(unit.takeFault(), HostedDMAFault(device: 4, address: 0, write: true, reason: .permission))
    XCTAssertEqual(write(unit, 4, page, [1]), 1)
    XCTAssertEqual(read(unit, 4, page, 1), [])
    XCTAssertEqual(unit.takeFault(), HostedDMAFault(device: 4, address: page, write: false, reason: .permission))
    XCTAssertEqual(memory.byte(0), 0)
  }

  func testAnUnmappedPageStaysReachableUntilTheCacheIsInvalidated() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let page = UInt64(unit.pageBytes)
    let memory = Pages(2)
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: domain))
    XCTAssertTrue(unit.map(domain, address: 8 * page, host: memory.page(0), pageCount: 2, access: .deviceWrite))
    // Only the first page is ever touched, so only it is cached.
    XCTAssertEqual(write(unit, 1, 8 * page, [1]), 1)
    XCTAssertEqual(unit.staleTranslationCount(in: domain), 0)
    XCTAssertEqual(unit.unmap(domain, address: 8 * page, pageCount: 2), 2)
    XCTAssertEqual(unit.mappedPageCount(in: domain), 0)
    XCTAssertEqual(unit.staleTranslationCount(in: domain), 1)

    // The device still reaches the cached page, and not the uncached one.
    XCTAssertEqual(write(unit, 1, 8 * page, [2]), 1)
    XCTAssertEqual(memory.byte(0), 2)
    XCTAssertEqual(write(unit, 1, 9 * page, [2]), 0)
    XCTAssertEqual(unit.takeFault()?.reason, .notMapped)

    XCTAssertTrue(unit.invalidate(domain, address: 8 * page, pageCount: 2))
    XCTAssertEqual(unit.staleTranslationCount(in: domain), 0)
    XCTAssertEqual(write(unit, 1, 8 * page, [3]), 0)
    XCTAssertEqual(memory.byte(0), 2)
    XCTAssertEqual(
      unit.takeFault(), HostedDMAFault(device: 1, address: 8 * page, write: true, reason: .notMapped))
  }

  func testAStaleTranslationOutlivesARemapOfTheAddress() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let memory = Pages(2)
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: domain))
    XCTAssertTrue(unit.map(domain, address: 0, host: memory.page(0), pageCount: 1, access: .deviceWrite))
    XCTAssertEqual(write(unit, 1, 0, [1]), 1)
    XCTAssertEqual(unit.unmap(domain, address: 0, pageCount: 1), 1)
    XCTAssertTrue(unit.map(domain, address: 0, host: memory.page(1), pageCount: 1, access: .deviceWrite))
    XCTAssertEqual(write(unit, 1, 0, [9]), 1)
    XCTAssertEqual(memory.byte(0), 9, "the old page is still what the device reaches")
    XCTAssertEqual(memory.byte(unit.pageBytes), 0)
    XCTAssertTrue(unit.invalidateAll(domain))
    XCTAssertEqual(unit.staleTranslationCount(in: domain), 0)
    XCTAssertEqual(write(unit, 1, 0, [4]), 1)
    XCTAssertEqual(memory.byte(unit.pageBytes), 4)
    XCTAssertEqual(memory.byte(0), 9)
  }

  func testADeviceCacheNeedsItsOwnInvalidation() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let page = UInt64(unit.pageBytes)
    let memory = Pages(1)
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: domain, translationCache: true))
    XCTAssertTrue(unit.attach(device: 2, to: domain))
    XCTAssertTrue(unit.map(domain, address: 3 * page, host: memory.page(0), pageCount: 1, access: .deviceWrite))
    XCTAssertEqual(write(unit, 1, 3 * page, [1]), 1)
    XCTAssertEqual(unit.unmap(domain, address: 3 * page, pageCount: 1), 1)
    XCTAssertEqual(unit.staleTranslationCount(in: domain), 2)
    XCTAssertTrue(unit.invalidate(domain, address: 3 * page, pageCount: 1))
    XCTAssertEqual(unit.staleTranslationCount(in: domain), 1)

    // The unit forgot; the caching device did not, the other one has nothing.
    XCTAssertEqual(write(unit, 2, 3 * page, [5]), 0)
    XCTAssertEqual(unit.takeFault()?.device, 2)
    XCTAssertEqual(write(unit, 1, 3 * page, [6]), 1)
    XCTAssertEqual(memory.byte(0), 6)

    XCTAssertTrue(unit.invalidateDevice(1, address: 3 * page, pageCount: 1))
    XCTAssertEqual(unit.staleTranslationCount(in: domain), 0)
    XCTAssertEqual(write(unit, 1, 3 * page, [7]), 0)
    XCTAssertEqual(memory.byte(0), 6)
    XCTAssertFalse(unit.invalidateDevice(77, address: 3 * page, pageCount: 1))
  }

  func testDetachBlocksTheDeviceAndForgetsItsCache() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let memory = Pages(1)
    let domain = try XCTUnwrap(unit.createDomain())
    let other = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: domain, translationCache: true))
    XCTAssertFalse(unit.attach(device: 1, to: other), "one domain at a time")
    XCTAssertTrue(unit.map(domain, address: 0, host: memory.page(0), pageCount: 1, access: .deviceWrite))
    XCTAssertEqual(write(unit, 1, 0, [1]), 1)
    XCTAssertFalse(unit.destroyDomain(domain), "a device is attached")
    XCTAssertTrue(unit.detach(device: 1))
    XCTAssertFalse(unit.detach(device: 1))
    XCTAssertEqual(write(unit, 1, 0, [2]), 0)
    XCTAssertEqual(unit.takeFault()?.reason, .noDomain)
    XCTAssertEqual(memory.byte(0), 1)

    // In its next domain it starts with nothing cached.
    XCTAssertTrue(unit.attach(device: 1, to: other, translationCache: true))
    XCTAssertEqual(write(unit, 1, 0, [3]), 0)
    XCTAssertEqual(unit.takeFault()?.reason, .notMapped)
  }

  func testADestroyedDomainIsNotNamedByItsOldValue() throws {
    let unit = try XCTUnwrap(HostedIOMMU(domainCapacity: 1))
    let memory = Pages(1)
    let old = try XCTUnwrap(unit.createDomain())
    XCTAssertNil(unit.createDomain(), "the unit has one domain")
    XCTAssertTrue(unit.map(old, address: 0, host: memory.page(0), pageCount: 1, access: .deviceRead))
    XCTAssertTrue(unit.destroyDomain(old))
    XCTAssertFalse(unit.destroyDomain(old))
    let new = try XCTUnwrap(unit.createDomain())
    XCTAssertNotEqual(old, new)
    XCTAssertEqual(unit.mappedPageCount(in: new), 0)
    XCTAssertNil(unit.mappedPageCount(in: old))
    XCTAssertFalse(unit.map(old, address: 0, host: memory.page(0), pageCount: 1, access: .deviceRead))
    XCTAssertFalse(unit.attach(device: 1, to: old))
    XCTAssertNil(unit.unmap(old, address: 0, pageCount: 1))
    XCTAssertFalse(unit.invalidateAll(old))
  }

  func testMappingsAreWholeAlignedPagesInsideTheAddressWidthAndNeverOverlap() throws {
    let unit = try XCTUnwrap(HostedIOMMU(addressBits: 32))
    let page = UInt64(unit.pageBytes)
    let memory = Pages(4)
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: domain))
    XCTAssertFalse(unit.map(domain, address: 1, host: memory.page(0), pageCount: 1, access: .deviceRead))
    XCTAssertFalse(unit.map(domain, address: 0, host: memory.page(0) + 8, pageCount: 1, access: .deviceRead))
    XCTAssertFalse(unit.map(domain, address: 0, host: memory.page(0), pageCount: 0, access: .deviceRead))
    XCTAssertFalse(unit.map(domain, address: 0, host: memory.page(0), pageCount: 1, access: []))
    XCTAssertFalse(unit.map(domain, address: 1 << 32, host: memory.page(0), pageCount: 1, access: .deviceRead))
    XCTAssertFalse(
      unit.map(domain, address: (1 << 32) - page, host: memory.page(0), pageCount: 2, access: .deviceRead))
    XCTAssertTrue(
      unit.map(domain, address: (1 << 32) - page, host: memory.page(0), pageCount: 1, access: .deviceRead))
    XCTAssertTrue(unit.map(domain, address: 2 * page, host: memory.page(1), pageCount: 1, access: .deviceRead))
    // An overlap maps nothing, not even the free pages before it.
    XCTAssertFalse(unit.map(domain, address: page, host: memory.page(2), pageCount: 2, access: .deviceRead))
    XCTAssertEqual(unit.mappedPageCount(in: domain), 2)

    // A read running off the top of the address width stops there.
    XCTAssertEqual(read(unit, 1, (1 << 32) - 4, 16).count, 4)
    XCTAssertEqual(
      unit.takeFault(), HostedDMAFault(device: 1, address: 1 << 32, write: false, reason: .addressSize))
  }

  func testFaultsAreRecordedInOrderRaiseTheLineAndOverflowIsCounted() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 4))
    XCTAssertNil(HostedIOMMU(machine: machine), "a machine needs a line")
    let unit = try XCTUnwrap(HostedIOMMU(faultCapacity: 2, machine: machine, faultLine: 3))
    let delivered = Word()
    machine.setInterruptHandler { interrupt in
      delivered.set(delivered.value + 1)
      _ = machine.completeLine(3, sequence: interrupt.sequence)
    }
    machine.enableLine(3, target: 0)
    for address in UInt64(1)...3 { XCTAssertEqual(read(unit, 5, address, 1), []) }
    _ = machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertGreaterThanOrEqual(delivered.value, 1)
    XCTAssertEqual(unit.takeFault()?.address, 1)
    XCTAssertEqual(unit.takeFault()?.address, 2)
    XCTAssertNil(unit.takeFault())
    XCTAssertEqual(unit.lostFaultCount, 1)
  }

  func testInvalidationWaitsOutAccessesSoThePageCanBeReused() throws {
    let unit = try XCTUnwrap(HostedIOMMU())
    let memory = Pages(1)
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: domain, translationCache: true))
    let stop = Word()
    let device = try XCTUnwrap(
      HostThreadHandle(stack: nil) {
        let bytes = [UInt8](repeating: 0xD0, count: 64)
        while stop.value == 0 {
          _ = bytes.withUnsafeBytes { unit.deviceWrite(device: 1, address: 0, from: $0) }
        }
      })
    for _ in 0..<2_000 {
      XCTAssertTrue(unit.map(domain, address: 0, host: memory.page(0), pageCount: 1, access: .deviceWrite))
      XCTAssertEqual(unit.unmap(domain, address: 0, pageCount: 1), 1)
      XCTAssertTrue(unit.invalidate(domain, address: 0, pageCount: 1))
      XCTAssertTrue(unit.invalidateDevice(1, address: 0, pageCount: 1))
      // The page is the kernel's again: nothing the device does lands in it.
      memory.page(0).initializeMemory(as: UInt8.self, repeating: 0, count: 64)
      for _ in 0..<4 {
        for offset in 0..<64 where memory.byte(offset) != 0 {
          return XCTFail("a device write landed after invalidation")
        }
      }
      while unit.takeFault() != nil {}
    }
    stop.set(1)
    device.join()
  }
}
