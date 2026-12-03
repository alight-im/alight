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

/// Shared virtual addressing (sections 13.12 and 19.4 item 5).
final class SharedAddressingTests: XCTestCase {
  private struct Rig {
    let machine: HostedMachine
    let translation: HostedTranslationUnit
    let unit: HostedIOMMU
    let domain: HostedDMADomain
    var page: UInt64 { UInt64(unit.pageBytes) }
  }

  private func rig(
    requests: Int = 8, deviceCache: Bool = false, queue: Int = 64, line: Int = -1
  ) throws -> Rig {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, lineCount: 4))
    let translation = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let unit = try XCTUnwrap(
      HostedIOMMU(
        machine: machine, faultLine: 0, pageRequestCapacity: queue, pageRequestLine: line))
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: domain, translationCache: deviceCache))
    XCTAssertTrue(unit.enableSharedAddressing(device: 1, pasidBits: 8, outstandingPageRequests: requests))
    return Rig(machine: machine, translation: translation, unit: unit, domain: domain)
  }

  private func write(
    _ unit: HostedIOMMU, pasid: UInt32, _ address: UInt64, _ bytes: [UInt8], device: UInt64 = 1
  ) -> HostedSharedTransfer {
    bytes.withUnsafeBytes { unit.deviceWrite(device: device, pasid: pasid, address: address, from: $0) }
  }

  private func read(
    _ unit: HostedIOMMU, pasid: UInt32, _ address: UInt64, _ count: Int, device: UInt64 = 1
  ) -> (HostedSharedTransfer, [UInt8]) {
    var bytes = [UInt8](repeating: 0xEE, count: count)
    let got = bytes.withUnsafeMutableBytes {
      unit.deviceRead(device: device, pasid: pasid, address: address, into: $0)
    }
    return (got, Array(bytes[0..<got.byteCount]))
  }

  func testADeviceReachesTheAddressSpaceBoundToThePASIDItNames() throws {
    let rig = try rig()
    let unit = rig.unit
    let page = rig.page
    let memory = Pages(2)
    let first = rig.translation.makeTable()
    let second = rig.translation.makeTable()
    XCTAssertTrue(first.map(8 * page, host: memory.page(0), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(second.map(8 * page, host: memory.page(1), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(unit.bind(device: 1, pasid: 3, table: first))
    XCTAssertTrue(unit.bind(device: 1, pasid: 4, table: second))

    // The same address is another page under another PASID.
    XCTAssertEqual(write(unit, pasid: 3, 8 * page + 2, [5, 6]), HostedSharedTransfer(byteCount: 2, end: .complete))
    XCTAssertEqual(write(unit, pasid: 4, 8 * page + 2, [9]), HostedSharedTransfer(byteCount: 1, end: .complete))
    XCTAssertEqual(memory.byte(2), 5)
    XCTAssertEqual(memory.byte(Int(page) + 2), 9)
    XCTAssertEqual(read(unit, pasid: 3, 8 * page + 3, 1).1, [6])

    // What the kernel maps for the process afterwards is reached too.
    XCTAssertTrue(first.map(9 * page, host: memory.page(1), pageCount: 1, access: .read))
    XCTAssertEqual(read(unit, pasid: 3, 9 * page + 2, 1).1, [9])
    XCTAssertNil(unit.takeFault())
    XCTAssertNil(unit.takePageRequest())
  }

  func testAccessWithoutABindingIsBlockedAndRecorded() throws {
    let rig = try rig()
    let unit = rig.unit
    let page = rig.page
    let memory = Pages(1)
    let table = rig.translation.makeTable()
    XCTAssertTrue(table.map(8 * page, host: memory.page(0), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(unit.map(rig.domain, address: 8 * page, host: memory.page(0), pageCount: 1, access: .deviceWrite))

    // A PASID nothing is bound to, though the domain maps the address.
    XCTAssertEqual(write(unit, pasid: 7, 8 * page, [1]), HostedSharedTransfer(byteCount: 0, end: .blocked))
    XCTAssertEqual(
      unit.takeFault(),
      HostedDMAFault(device: 1, address: 8 * page, write: true, reason: .noPASID, pasid: 7))
    XCTAssertNil(unit.takePageRequest())

    // A PASID the device does not have cannot be bound; one that is
    // bound cannot be bound again.
    XCTAssertFalse(unit.bind(device: 1, pasid: 256, table: table))
    XCTAssertTrue(unit.bind(device: 1, pasid: 7, table: table))
    XCTAssertFalse(unit.bind(device: 1, pasid: 7, table: rig.translation.makeTable()))

    // A device without shared addressing, and one that is not attached.
    XCTAssertTrue(unit.attach(device: 2, to: rig.domain))
    XCTAssertFalse(unit.bind(device: 2, pasid: 7, table: table))
    XCTAssertEqual(write(unit, pasid: 7, 8 * page, [1], device: 2).end, .blocked)
    XCTAssertEqual(unit.takeFault()?.reason, .noPASID)
    XCTAssertEqual(write(unit, pasid: 7, 8 * page, [1], device: 3).end, .blocked)
    XCTAssertEqual(unit.takeFault()?.reason, .noDomain)
    XCTAssertFalse(unit.enableSharedAddressing(device: 3))
    XCTAssertEqual(memory.byte(0), 0)

    // Beyond the user address range.
    let limit = UInt64(HostedAddressSpace.userLimit)
    XCTAssertEqual(write(unit, pasid: 7, limit, [1]).end, .blocked)
    XCTAssertEqual(
      unit.takeFault(),
      HostedDMAFault(device: 1, address: limit, write: true, reason: .addressSize, pasid: 7))
  }

  func testTheDeviceHasTheProcesssPermissions() throws {
    let rig = try rig(requests: 0)
    let unit = rig.unit
    let page = rig.page
    let memory = Pages(2)
    memory.page(0).storeBytes(of: 0x42, as: UInt8.self)
    let table = rig.translation.makeTable()
    XCTAssertTrue(table.map(8 * page, host: memory.page(0), pageCount: 1, access: .read))
    XCTAssertTrue(table.map(9 * page, host: memory.page(1), pageCount: 1, access: [.read, .shadowStack]))
    XCTAssertTrue(unit.bind(device: 1, pasid: 1, table: table))

    XCTAssertEqual(read(unit, pasid: 1, 8 * page, 1).1, [0x42])
    XCTAssertEqual(write(unit, pasid: 1, 8 * page, [1]), HostedSharedTransfer(byteCount: 0, end: .blocked))
    XCTAssertEqual(
      unit.takeFault(),
      HostedDMAFault(device: 1, address: 8 * page, write: true, reason: .permission, pasid: 1))
    // A shadow-stack page is no more writable by the device than by an
    // ordinary user store.
    XCTAssertEqual(write(unit, pasid: 1, 9 * page, [1]).end, .blocked)
    XCTAssertEqual(unit.takeFault()?.reason, .permission)
    XCTAssertEqual(memory.byte(0), 0x42)
    XCTAssertEqual(memory.byte(Int(page)), 0)

    // Once the kernel allows the write, the read-only translation the
    // unit cached does not stand in the way.
    XCTAssertTrue(table.protect(8 * page, pageCount: 1, access: [.read, .write]))
    XCTAssertEqual(write(unit, pasid: 1, 8 * page, [7]).end, .complete)
    XCTAssertEqual(memory.byte(0), 7)
  }

  func testAnUnreachablePageIsRequestedAnsweredAndRetried() throws {
    let rig = try rig(line: 1)
    let unit = rig.unit
    let machine = rig.machine
    let page = rig.page
    let memory = Pages(2)
    let table = rig.translation.makeTable()
    XCTAssertTrue(table.map(8 * page, host: memory.page(0), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(unit.bind(device: 1, pasid: 5, table: table))

    let seen = Word()
    machine.setInterruptHandler { interrupt in
      if case .line(1) = interrupt.source {
        seen.set(seen.value + 1)
        _ = machine.completeLine(1, sequence: interrupt.sequence)
      }
    }
    machine.enableLine(1, target: 0)

    // The write crosses into a page the process has not been given.
    let bytes = [UInt8](repeating: 3, count: 8)
    let stopped = write(unit, pasid: 5, 9 * page - 4, bytes)
    guard case .pageRequested(let group) = stopped.end else { return XCTFail("\(stopped)") }
    XCTAssertEqual(stopped.byteCount, 4)
    XCTAssertNil(unit.takeFault())
    _ = machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.pollInterrupts()
    }
    XCTAssertEqual(seen.value, 1)

    // Asking again while the answer is awaited is the same request.
    XCTAssertEqual(write(unit, pasid: 5, 9 * page, [3]).end, .pageRequested(group: group))
    let request = try XCTUnwrap(unit.takePageRequest())
    XCTAssertEqual(
      request, HostedPageRequest(device: 1, pasid: 5, address: 9 * page, write: true, group: group))
    XCTAssertNil(unit.takePageRequest())
    XCTAssertNil(unit.takePageResponse(device: 1))

    // The kernel serves it as it would the process's own fault.
    XCTAssertTrue(table.map(9 * page, host: memory.page(1), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(unit.respond(to: request, .success))
    XCTAssertFalse(unit.respond(to: request, .success))
    let answer = try XCTUnwrap(unit.takePageResponse(device: 1))
    XCTAssertEqual(answer.request, request)
    XCTAssertEqual(answer.response, .success)
    XCTAssertNil(unit.takePageResponse(device: 1))
    XCTAssertEqual(
      write(unit, pasid: 5, 9 * page, Array(bytes[4...])), HostedSharedTransfer(byteCount: 4, end: .complete))
    XCTAssertEqual(memory.byte(Int(page) - 1), 3)
    XCTAssertEqual(memory.byte(Int(page) + 3), 3)
  }

  func testARequestTheKernelRefusesIsAnsweredInvalid() throws {
    let rig = try rig()
    let unit = rig.unit
    let page = rig.page
    let memory = Pages(1)
    let table = rig.translation.makeTable()
    XCTAssertTrue(table.map(8 * page, host: memory.page(0), pageCount: 1, access: .read))
    XCTAssertTrue(unit.bind(device: 1, pasid: 5, table: table))

    // A write to a page the process may only read: the same request a
    // CPU's permission fault would be, and refused the same way.
    guard case .pageRequested = write(unit, pasid: 5, 8 * page, [1]).end else { return XCTFail() }
    let request = try XCTUnwrap(unit.takePageRequest())
    XCTAssertTrue(request.write)
    XCTAssertTrue(unit.respond(to: request, .invalid))
    XCTAssertEqual(unit.takePageResponse(device: 1)?.response, .invalid)
    XCTAssertEqual(memory.byte(0), 0)
    // Reading it needs no request at all.
    XCTAssertEqual(read(unit, pasid: 5, 8 * page, 1).0.end, .complete)
    XCTAssertNil(unit.takePageRequest())
  }

  func testADeviceIsHeldToItsOutstandingRequestsAndTheQueueToItsSize() throws {
    let rig = try rig(requests: 2, queue: 3)
    let unit = rig.unit
    let page = rig.page
    let table = rig.translation.makeTable()
    XCTAssertTrue(unit.bind(device: 1, pasid: 1, table: table))
    XCTAssertTrue(unit.attach(device: 2, to: rig.domain))
    XCTAssertTrue(unit.enableSharedAddressing(device: 2, outstandingPageRequests: 4))
    XCTAssertTrue(unit.bind(device: 2, pasid: 1, table: table))

    var groups: Set<UInt16> = []
    for index in 0..<2 {
      guard case .pageRequested(let group) = read(unit, pasid: 1, UInt64(index) * page, 1).0.end else {
        return XCTFail()
      }
      groups.insert(group)
    }
    XCTAssertEqual(groups.count, 2)
    XCTAssertEqual(read(unit, pasid: 1, 2 * page, 1).0.end, .throttled)
    XCTAssertEqual(unit.lostPageRequestCount, 0)

    // An answer the device has received frees the request for another.
    let first = try XCTUnwrap(unit.takePageRequest())
    XCTAssertTrue(unit.respond(to: first, .failure))
    XCTAssertEqual(read(unit, pasid: 1, 2 * page, 1).0.end, .throttled)
    XCTAssertEqual(unit.takePageResponse(device: 1)?.response, .failure)
    guard case .pageRequested = read(unit, pasid: 1, 2 * page, 1).0.end else { return XCTFail() }

    // The unit's queue holds three: two are in it now.
    guard case .pageRequested = read(unit, pasid: 1, 0, 1, device: 2).0.end else { return XCTFail() }
    XCTAssertEqual(read(unit, pasid: 1, page, 1, device: 2).0.end, .throttled)
    XCTAssertEqual(unit.lostPageRequestCount, 1)
    XCTAssertNil(unit.takeFault())

    // Requests leave in the order they were made, each device's own.
    XCTAssertEqual(unit.takePageRequest()?.address, page)
    XCTAssertEqual(unit.takePageRequest()?.address, 2 * page)
    let last = try XCTUnwrap(unit.takePageRequest())
    XCTAssertEqual(last.device, 2)
    XCTAssertNil(unit.takePageRequest())

    // A request outlives the device's shared addressing in the queue,
    // but there is then nobody to answer.
    XCTAssertTrue(unit.disableSharedAddressing(device: 2))
    XCTAssertFalse(unit.respond(to: last, .success))
    XCTAssertNil(unit.takePageResponse(device: 2))
  }

  func testUnmappedAndUnboundPagesStayReachableUntilInvalidated() throws {
    let rig = try rig(requests: 0, deviceCache: true)
    let unit = rig.unit
    let page = rig.page
    let memory = Pages(2)
    let table = rig.translation.makeTable()
    XCTAssertTrue(table.map(8 * page, host: memory.page(0), pageCount: 2, access: [.read, .write]))
    XCTAssertTrue(unit.bind(device: 1, pasid: 2, table: table))
    XCTAssertEqual(write(unit, pasid: 2, 8 * page, [1]).end, .complete)
    XCTAssertEqual(write(unit, pasid: 2, 9 * page, [1]).end, .complete)
    XCTAssertEqual(unit.staleSharedTranslationCount(device: 1), 0)

    // The process unmaps a page: the unit and the device both still
    // hold its translation.
    XCTAssertEqual(table.unmap(8 * page, pageCount: 1), 1)
    XCTAssertEqual(unit.staleSharedTranslationCount(device: 1), 2)
    XCTAssertEqual(write(unit, pasid: 2, 8 * page, [9]).end, .complete)
    XCTAssertEqual(memory.byte(0), 9)

    // Dropping the unit's is not enough for a device that keeps its own.
    XCTAssertTrue(unit.invalidateShared(device: 1, pasid: 2, address: 8 * page, pageCount: 1))
    XCTAssertEqual(unit.staleSharedTranslationCount(device: 1), 1)
    XCTAssertEqual(write(unit, pasid: 2, 8 * page, [10]).end, .complete)
    XCTAssertTrue(unit.invalidateDeviceShared(device: 1, pasid: 2, address: 8 * page, pageCount: 1))
    XCTAssertEqual(unit.staleSharedTranslationCount(device: 1), 0)
    XCTAssertEqual(write(unit, pasid: 2, 8 * page, [11]).end, .blocked)
    XCTAssertEqual(unit.takeFault()?.reason, .notMapped)
    XCTAssertEqual(memory.byte(0), 10)

    // Unbinding leaves the other page cached under the PASID as well.
    XCTAssertTrue(unit.unbind(device: 1, pasid: 2))
    XCTAssertFalse(unit.unbind(device: 1, pasid: 2))
    XCTAssertEqual(unit.staleSharedTranslationCount(device: 1), 2)
    XCTAssertEqual(write(unit, pasid: 2, 9 * page, [12]).end, .complete)
    XCTAssertEqual(memory.byte(Int(page)), 12)
    // Another PASID's invalidation does not touch it.
    XCTAssertTrue(unit.invalidateShared(device: 1, pasid: 3))
    XCTAssertTrue(unit.invalidateDeviceShared(device: 1, pasid: 3))
    XCTAssertEqual(unit.staleSharedTranslationCount(device: 1), 2)
    XCTAssertTrue(unit.invalidateShared(device: 1, pasid: 2))
    XCTAssertTrue(unit.invalidateDeviceShared(device: 1, pasid: 2))
    XCTAssertEqual(unit.staleSharedTranslationCount(device: 1), 0)
    XCTAssertEqual(write(unit, pasid: 2, 9 * page, [13]).end, .blocked)
    XCTAssertEqual(unit.takeFault()?.reason, .noPASID)
    XCTAssertEqual(memory.byte(Int(page)), 12)

    // The PASID bound to another process does not reach the first one's
    // pages through anything left behind.
    let other = rig.translation.makeTable()
    XCTAssertTrue(unit.bind(device: 1, pasid: 2, table: other))
    XCTAssertEqual(write(unit, pasid: 2, 9 * page, [14]).end, .blocked)
    XCTAssertEqual(memory.byte(Int(page)), 12)
  }

  func testDetachingEndsSharedAddressing() throws {
    let rig = try rig()
    let unit = rig.unit
    let page = rig.page
    let memory = Pages(1)
    let table = rig.translation.makeTable()
    XCTAssertTrue(table.map(8 * page, host: memory.page(0), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(unit.bind(device: 1, pasid: 2, table: table))
    XCTAssertEqual(write(unit, pasid: 2, 8 * page, [1]).end, .complete)
    guard case .pageRequested = write(unit, pasid: 2, 9 * page, [1]).end else { return XCTFail() }
    let request = try XCTUnwrap(unit.takePageRequest())

    XCTAssertTrue(unit.detach(device: 1))
    XCTAssertEqual(write(unit, pasid: 2, 8 * page, [2]).end, .blocked)
    XCTAssertEqual(unit.takeFault()?.reason, .noDomain)
    XCTAssertFalse(unit.respond(to: request, .success))
    XCTAssertNil(unit.staleSharedTranslationCount(device: 1))

    // Attached again, it starts with nothing.
    XCTAssertTrue(unit.attach(device: 1, to: rig.domain))
    XCTAssertEqual(write(unit, pasid: 2, 8 * page, [2]).end, .blocked)
    XCTAssertEqual(unit.takeFault()?.reason, .noPASID)
    XCTAssertEqual(memory.byte(0), 1)
  }

  func testDevicesAccessWhileTheKernelEditsAndInvalidates() throws {
    let rig = try rig(requests: 0, deviceCache: true)
    let unit = rig.unit
    let page = rig.page
    let memory = Pages(2)
    let table = rig.translation.makeTable()
    XCTAssertTrue(table.map(0, host: memory.page(0), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(unit.bind(device: 1, pasid: 1, table: table))
    let stop = Word()
    let device = try XCTUnwrap(
      HostThreadHandle(stack: nil) {
        var value: UInt8 = 1
        while stop.value == 0 {
          _ = withUnsafeBytes(of: &value) {
            unit.deviceWrite(device: 1, pasid: 1, address: page, from: $0)
          }
          while unit.takeFault() != nil {}
        }
      })
    for _ in 0..<2_000 {
      XCTAssertTrue(table.map(page, host: memory.page(1), pageCount: 1, access: [.read, .write]))
      XCTAssertEqual(table.unmap(page, pageCount: 1), 1)
      XCTAssertTrue(unit.invalidateShared(device: 1, pasid: 1, address: page, pageCount: 1))
      XCTAssertTrue(unit.invalidateDeviceShared(device: 1, pasid: 1, address: page, pageCount: 1))
      // Invalidation has returned: the page is not reachable any more.
      XCTAssertEqual(unit.staleSharedTranslationCount(device: 1), 0)
      memory.page(1).storeBytes(of: 0, as: UInt8.self)
      for _ in 0..<4 where memory.byte(Int(page)) != 0 {
        return XCTFail("a device write landed after invalidation")
      }
    }
    stop.set(1)
    device.join()
  }
}
