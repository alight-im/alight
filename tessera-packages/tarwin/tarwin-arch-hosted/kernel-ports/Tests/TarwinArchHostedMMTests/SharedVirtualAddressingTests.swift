import Dispatch
import TarwinArchHostedMachine
import TarwinMM
import XCTest

@testable import TarwinArchHostedMM

// The boundary between tarwin-mm's fixed shared-virtual-addressing table
// and the hosted IOMMU's PASID/PRI model. These tests use real device DMA
// through the machine: a passing bind is only real when bytes move through
// the process page table and a failing one is a hardware fault or an
// answered page request.
final class SharedVirtualAddressingTests: XCTestCase {
  private var allocations: [UnsafeMutableRawPointer] = []

  override func tearDown() {
    for allocation in allocations { allocation.deallocate() }
    allocations = []
  }

  private func makeHardware(
    outstanding: Int = 4
  ) throws -> (
    machine: HostedMachine, unit: HostedIOMMU, table: HostedTranslationTable,
    port: HostedSharedVirtualAddressing, domain: HostedDMADomain
  ) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let unit = try XCTUnwrap(
      HostedIOMMU(
        addressBits: 48, domainCapacity: 4, translationCacheEntries: 16,
        machine: machine, faultLine: 8, pageRequestLine: 9))
    let translationUnit = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let table = translationUnit.makeTable()
    let port = try XCTUnwrap(
      HostedSharedVirtualAddressing(unit: unit, bindingCapacity: 8, processCapacity: 4))
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 0x20, to: domain, translationCache: true))
    XCTAssertTrue(port.enableDevice(0x20, pasidBits: 8, outstandingPageRequests: outstanding))
    return (machine, unit, table, port, domain)
  }

  private func hostFrame(pageBytes: Int, fill: UInt8) -> UnsafeMutableRawPointer {
    let memory = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: pageBytes)
    memory.initializeMemory(as: UInt8.self, repeating: fill, count: pageBytes)
    allocations.append(memory)
    return memory
  }

  /// Build one production user space with one read-only anonymous mapping
  /// at `base`, then run `body` while all of the fixed backing storage is
  /// unquestionably alive.
  private func withReadOnlyUserSpace<Result>(
    base: UInt64, _ body: (borrowing UserAddressSpace) -> Result
  ) -> Result? {
    var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
    var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 1)
    var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
    var memoryIndex = MemoryObjectSpaceIndex()
    let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { backing.deallocate() }
    return objectSlots.withUnsafeMutableBufferPointer { objects in
      entrySlots.withUnsafeMutableBufferPointer { entries in
        pageSlots.withUnsafeMutableBufferPointer { pages in
          let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
          guard let memory = MemoryObjectSpace(
            objects: objects, entries: entries, pages: pages, bytes: bytes,
            index: &memoryIndex,
            pageCapacity: 1, pageSize: 4096),
            let object = memory.create(kind: .anonymous, pages: 1)
          else { return nil }
          var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 1)
          var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
          return mappingSlots.withUnsafeMutableBufferPointer { mappings in
            reservationSlots.withUnsafeMutableBufferPointer { reservations in
              var addressIndex = UserAddressSpaceIndex()
              guard let user = UserAddressSpace(
                mappings: mappings, reservations: reservations, index: &addressIndex,
                architecture: .x64, userBits: 47),
                user.map(
                  space: memory, object: object, objectOffset: 0, size: 4096,
                  fixedBase: nil, dynamicBase: base, protection: .read,
                  writeRight: true, executeRight: false) == base
              else { return nil }
              return body(user)
            }
          }
        }
      }
    }
  }

  func testBoundProcessReachesRealMemoryAndWrongPASIDDoesNot() throws {
    let (_, unit, table, port, _) = try makeHardware()
    XCTAssertTrue(port.registerProcess(77, table: table))
    let page = unit.pageBytes
    let base = UInt64(1) << 32
    let frame = hostFrame(pageBytes: page, fill: 0xA5)
    XCTAssertTrue(table.map(base, host: frame, pageCount: 1, access: [.read, .write]))
    guard let handle = port.bind(device: 0x20, pasid: 7, process: 77) else {
      return XCTFail("the two-sided bind was refused")
    }

    let readBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 1)
    defer { readBuffer.deallocate() }
    readBuffer.initializeMemory(as: UInt8.self, repeating: 0)
    let read = unit.deviceRead(device: 0x20, pasid: 7, address: base + 3, into: readBuffer)
    XCTAssertEqual(read.end, .complete)
    XCTAssertEqual(Array(readBuffer.prefix(8)), [UInt8](repeating: 0xA5, count: 8))

    let bytes: [UInt8] = [1, 2, 3, 4]
    let write = bytes.withUnsafeBytes {
      unit.deviceWrite(device: 0x20, pasid: 7, address: base + 16, from: $0)
    }
    XCTAssertEqual(write.end, .complete)
    XCTAssertEqual(frame.load(fromByteOffset: 16, as: UInt8.self), 1)
    XCTAssertEqual(frame.load(fromByteOffset: 19, as: UInt8.self), 4)

    let wrong = unit.deviceRead(device: 0x20, pasid: 8, address: base, into: readBuffer)
    XCTAssertEqual(wrong.end, .blocked)
    let fault = try XCTUnwrap(unit.takeFault())
    XCTAssertEqual(fault.reason, .noPASID)
    XCTAssertEqual(fault.pasid, 8)

    XCTAssertFalse(port.unregisterProcess(77))
    XCTAssertFalse(port.disableDevice(0x20))
    XCTAssertTrue(port.unbind(handle))
    XCTAssertEqual(port.activeBindingCount, 0)
    XCTAssertTrue(port.unregisterProcess(77))
    XCTAssertTrue(port.disableDevice(0x20))
  }

  func testHardwareRefusalRollsBackProductionBinding() throws {
    let (_, unit, table, port, _) = try makeHardware()
    XCTAssertTrue(port.registerProcess(77, table: table))
    // PASID 300 is outside the eight bits enabled on the device. The hosted
    // half must refuse and no production binding may remain behind.
    XCTAssertNil(port.bind(device: 0x20, pasid: 300, process: 77))
    XCTAssertEqual(port.activeBindingCount, 0)
    // The same production tuple is still available after rollback, proving
    // the failed hardware publication did not consume the fixed record.
    XCTAssertNotNil(port.bind(device: 0x20, pasid: 7, process: 77))
    _ = unit
  }

  func testPageRequestCarriesExactEpochAndPermissionAnswer() throws {
    let (_, unit, table, port, _) = try makeHardware()
    XCTAssertTrue(port.registerProcess(77, table: table))
    guard let handle = port.bind(device: 0x20, pasid: 7, process: 77) else {
      return XCTFail("the bind was refused")
    }
    let page = unit.pageBytes
    let base = UInt64(1) << 32
    let frame = hostFrame(pageBytes: page, fill: 0)
    XCTAssertTrue(table.map(base, host: frame, pageCount: 1, access: [.read]))

    let serviceResult = withReadOnlyUserSpace(base: base) { user in
      // Write is not installed in the hosted table, so the device asks.
      let byte: [UInt8] = [9]
      let attempted = byte.withUnsafeBytes {
        unit.deviceWrite(device: 0x20, pasid: 7, address: base, from: $0)
      }
      guard case .pageRequested(_) = attempted.end else { return false }
      // A second, distinct unmapped page leaves one request for the
      // service convenience path after the first has been inspected.
      let secondAttempt = byte.withUnsafeBytes {
        unit.deviceWrite(device: 0x20, pasid: 7, address: base + UInt64(page), from: $0)
      }
      guard case .pageRequested(_) = secondAttempt.end else { return false }
      guard let request = port.takePageRequest() else { return false }
      guard request.request.device == 0x20, request.request.pasid == 7,
        request.request.process == 77, request.request.write,
        request.request.pageTableEpoch != 0
      else { return false }
      guard port.answer(request, .invalid),
        port.serviceNextPageRequest(space: user) == .invalid
      else { return false }
      return true
    }
    XCTAssertEqual(serviceResult, true)
    for _ in 0..<2 {
      let answered = try XCTUnwrap(unit.takePageResponse(device: 0x20))
      XCTAssertEqual(answered.response, .invalid)
    }
    XCTAssertTrue(port.unbind(handle))
  }

  func testQueuedRequestOfRetiredBindingIsAnsweredInvalidAndCounted() throws {
    let (_, unit, table, port, _) = try makeHardware()
    XCTAssertTrue(port.registerProcess(77, table: table))
    guard let handle = port.bind(device: 0x20, pasid: 7, process: 77) else {
      return XCTFail("the bind was refused")
    }
    let base = UInt64(1) << 32
    // Nothing is installed, so the read queues a PRI request.
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1, alignment: 1)
    defer { buffer.deallocate() }
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
    let attempted = unit.deviceRead(device: 0x20, pasid: 7, address: base, into: buffer)
    guard case .pageRequested(_) = attempted.end else {
      return XCTFail("an unmapped readable access did not produce a page request")
    }
    XCTAssertTrue(port.unbind(handle))
    XCTAssertNil(port.takePageRequest())
    XCTAssertEqual(port.staleRequestCount, 1)
    let answered = try XCTUnwrap(unit.takePageResponse(device: 0x20))
    XCTAssertEqual(answered.response, .invalid)
  }

  func testBindAndInvalidateCostDoesNotGrowWithActiveBindings() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let unit = try XCTUnwrap(
      HostedIOMMU(domainCapacity: 2, translationCacheEntries: 64, machine: machine, faultLine: 8))
    let translationUnit = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let capacity = 512
    let port = try XCTUnwrap(
      HostedSharedVirtualAddressing(
        unit: unit, bindingCapacity: capacity, processCapacity: capacity))
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 0x20, to: domain))
    XCTAssertTrue(port.enableDevice(0x20, pasidBits: 10, outstandingPageRequests: 1))

    var tables: [HostedTranslationTable] = []
    for process in 1...capacity {
      let table = translationUnit.makeTable()
      tables.append(table)
      XCTAssertTrue(port.registerProcess(UInt64(process), table: table))
    }

    func bindRange(_ startIndex: Int, _ count: Int) -> [SharedVirtualBindingHandle] {
      var handles: [SharedVirtualBindingHandle] = []
      handles.reserveCapacity(count)
      for offset in 0..<count {
        let index = startIndex + offset
        if let handle = port.bind(
          device: 0x20, pasid: UInt32(index + 1), process: UInt64(index + 1))
        {
          handles.append(handle)
        }
      }
      return handles
    }

    func measureBatch(at startIndex: Int, count: Int) -> UInt64 {
      let start = DispatchTime.now().uptimeNanoseconds
      let handles = bindRange(startIndex, count)
      for handle in handles { _ = port.unbind(handle) }
      return DispatchTime.now().uptimeNanoseconds - start
    }

    let cold = measureBatch(at: 0, count: 32)
    // Keep a large live population in both fixed indexes, then measure the
    // same batch again. The operation must follow the binding's hash chain,
    // not scan the population.
    let population = bindRange(32, 320)
    XCTAssertEqual(population.count, 320)
    let crowded = measureBatch(at: 352, count: 32)
    for handle in population { _ = port.unbind(handle) }
    print(
      "shared virtual addressing bind/unbind:",
      "\(cold) ns empty, \(crowded) ns with 320 live bindings")
    XCTAssertLessThan(crowded, cold * 4 + 1_000_000)
    XCTAssertEqual(port.activeBindingCount, 0)
    _ = tables
  }
}
