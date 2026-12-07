import Darwin
import NVMeDriver
import TarwinArchHostedMachine
import TarwinArchHostedNVMe
import TarwinBlockWire
import XCTest

/// The production NVMe driver running against the hosted controller rather
/// than a doorbell-scripted model. Every completion in these tests exists
/// because machine time executed the controller's own command engine and
/// the controller moved the bytes through the hosted IOMMU.
final class HostedNVMeAccessTests: XCTestCase {
  private func makeComposition(
    blocks: UInt64 = 256, queueCapacity: Int = 4, windowPages: Int = 64
  ) throws -> HostedNVMeDriverComposition {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 10_000)))
    let namespace = try XCTUnwrap(HostedNVMeNamespaceDescription(blocks: blocks))
    return try XCTUnwrap(
      HostedNVMeDriverComposition(
        machine: machine,
        namespaces: [namespace],
        nvmePageCount: windowPages,
        queueCapacity: queueCapacity))
  }

  private func fill(
    _ composition: HostedNVMeDriverComposition, page: Int, byteCount: Int, firstByte: UInt8
  ) throws {
    let iova = try XCTUnwrap(composition.window.iova(page: page))
    let memory = try XCTUnwrap(composition.window.hostPointer(forIOVA: iova, byteCount: byteCount))
    for byte in 0..<byteCount {
      memory.storeBytes(
        of: firstByte &+ UInt8(truncatingIfNeeded: byte), toByteOffset: byte, as: UInt8.self)
    }
  }

  private func fill(_ composition: HostedNVMeDriverComposition, page: Int, firstByte: UInt8) throws {
    try fill(
      composition, page: page, byteCount: hostedNVMeControllerPageBytes, firstByte: firstByte)
  }

  private func bytesEqual(
    _ composition: HostedNVMeDriverComposition, firstPage: Int, secondPage: Int,
    byteCount: Int = hostedNVMeControllerPageBytes
  ) throws -> Bool {
    let firstIOVA = try XCTUnwrap(composition.window.iova(page: firstPage))
    let secondIOVA = try XCTUnwrap(composition.window.iova(page: secondPage))
    let first = try XCTUnwrap(
      composition.window.hostPointer(
        forIOVA: firstIOVA, byteCount: byteCount))
    let second = try XCTUnwrap(
      composition.window.hostPointer(
        forIOVA: secondIOVA, byteCount: byteCount))
    return memcmp(first, second, byteCount) == 0
  }

  private func submitData(
    _ driver: inout NVMeController,
    window: HostedNVMeDmaWindow,
    id: UInt64,
    lba: UInt64,
    op: BlockOp,
    vectorIOVA: UInt64,
    listIOVA: UInt64,
    blocks: UInt64 = 1,
    vectorBytes: UInt32 = UInt32(hostedNVMeControllerPageBytes)
  ) throws {
    let request = try XCTUnwrap(
      BlockRequest(
        id: id, epoch: 1, lba: lba, blocks: op == .flush ? 0 : blocks, queue: 0,
        op: op, qos: .standard,
        payload: op == .flush ? BlockPayload() : BlockPayload(list: listIOVA, vectors: 1)))
    try driver.submit(
      request.record(),
      allows: { address, bytes, _ in
        guard let count = Int(exactly: bytes) else { return false }
        return window.hostPointer(forIOVA: address, byteCount: count) != nil
      },
      readVector: { address in
        guard address == listIOVA else { return nil }
        return BlockDmaVector(address: vectorIOVA, bytes: vectorBytes)
      })
  }

  private func settle(_ composition: HostedNVMeDriverComposition) {
    XCTAssertTrue(composition.machine.advanceCounter(by: 1_000))
  }

  func testProductionDriverStartsAgainstTheHostedController() throws {
    let composition = try makeComposition(blocks: 512)
    let layout = try XCTUnwrap(composition.makeQueueLayout())
    var driver = try NVMeController.start(
      composition.access, pages: layout.pages, depth: 8, epoch: 1
    ) { $0.first }

    XCTAssertEqual(driver.limits.capacity, 512)
    XCTAssertEqual(driver.limits.blockBytes, UInt32(hostedNVMeControllerPageBytes))
    XCTAssertEqual(driver.queueCount, 1)
    XCTAssertTrue(driver.limits.flush)
    XCTAssertTrue(driver.limits.zero)
    XCTAssertEqual(composition.access.strayAccessCount, 0)

    try driver.shutdown(timeoutNs: 1_000_000)
    XCTAssertTrue(composition.teardown())
  }

  func testWriteReadAndWriteZeroesRoundTripThroughTheHostedMedium() throws {
    let composition = try makeComposition()
    let layout = try XCTUnwrap(composition.makeQueueLayout(listPagesPerQueue: 1))
    var driver = try NVMeController.start(
      composition.access, pages: layout.pages, depth: 8, epoch: 1
    ) { $0.first }
    let listPage = layout.firstDataPage
    let writePage = listPage + 1
    let readPage = listPage + 5
    let dataBytes = hostedNVMeControllerPageBytes * 3
    try fill(composition, page: writePage, byteCount: dataBytes, firstByte: 17)
    let listIOVA = try XCTUnwrap(composition.window.iova(page: listPage))
    let writeIOVA = try XCTUnwrap(composition.window.iova(page: writePage))
    let readIOVA = try XCTUnwrap(composition.window.iova(page: readPage))

    try submitData(
      &driver, window: composition.window, id: 21, lba: 7, op: .write,
      vectorIOVA: writeIOVA, listIOVA: listIOVA, blocks: 3, vectorBytes: UInt32(dataBytes))
    settle(composition)
    let writeCompletion = try XCTUnwrap(try driver.poll())
    XCTAssertEqual(writeCompletion.id, 21)
    XCTAssertEqual(writeCompletion.status, .ok)

    try submitData(
      &driver, window: composition.window, id: 22, lba: 7, op: .read,
      vectorIOVA: readIOVA, listIOVA: listIOVA, blocks: 3, vectorBytes: UInt32(dataBytes))
    settle(composition)
    let readCompletion = try XCTUnwrap(try driver.poll())
    XCTAssertEqual(readCompletion.id, 22)
    XCTAssertEqual(readCompletion.status, .ok)
    XCTAssertTrue(
      try bytesEqual(composition, firstPage: writePage, secondPage: readPage, byteCount: dataBytes))

    let zero = try XCTUnwrap(
      BlockRequest(
        id: 23, epoch: 1, lba: 7, blocks: 3, queue: 0, op: .zero, qos: .standard,
        payload: BlockPayload()))
    try driver.submit(zero.record(), allows: { _, _, _ in true }, readVector: { _ in nil })
    settle(composition)
    let zeroCompletion = try XCTUnwrap(try driver.poll())
    XCTAssertEqual(zeroCompletion.id, 23)
    XCTAssertEqual(zeroCompletion.status, .ok)
    XCTAssertEqual(composition.controller.mediumByte(nsid: 1, block: 7, byte: 0), 0)
    XCTAssertEqual(composition.controller.mediumByte(nsid: 1, block: 9, byte: 4095), 0)

    try submitData(
      &driver, window: composition.window, id: 24, lba: 7, op: .write,
      vectorIOVA: writeIOVA, listIOVA: listIOVA, blocks: 3, vectorBytes: UInt32(dataBytes))
    settle(composition)
    let rewriteCompletion = try XCTUnwrap(try driver.poll())
    XCTAssertEqual(rewriteCompletion.id, 24)
    XCTAssertEqual(rewriteCompletion.status, .ok)

    try submitData(
      &driver, window: composition.window, id: 25, lba: 0, op: .flush,
      vectorIOVA: writeIOVA, listIOVA: listIOVA)
    settle(composition)
    let flushCompletion = try XCTUnwrap(try driver.poll())
    XCTAssertEqual(flushCompletion.id, 25)
    XCTAssertEqual(flushCompletion.status, .ok)

    let discard = try XCTUnwrap(
      BlockRequest(
        id: 26, epoch: 1, lba: 8, blocks: 1, queue: 0, op: .discard, qos: .standard,
        payload: BlockPayload()))
    try driver.submit(discard.record(), allows: { _, _, _ in true }, readVector: { _ in nil })
    settle(composition)
    let discardCompletion = try XCTUnwrap(try driver.poll())
    XCTAssertEqual(discardCompletion.id, 26)
    XCTAssertEqual(discardCompletion.status, .ok)
    XCTAssertEqual(composition.controller.mediumBlocks(nsid: 1), 2)
    XCTAssertEqual(composition.access.strayAccessCount, 0)

    try driver.shutdown(timeoutNs: 1_000_000)
    XCTAssertTrue(composition.teardown())
  }

  func testProductionMultiQueueStartupAndCompletionRouting() throws {
    let composition = try makeComposition(queueCapacity: 4, windowPages: 96)
    let layout = try XCTUnwrap(
      composition.makeQueueLayout(additionalQueuePairs: 2, listPagesPerQueue: 1))
    var driver = try NVMeController.start(
      composition.access, pages: layout.pages, depth: 8, epoch: 1
    ) { $0.first }
    XCTAssertEqual(driver.queueCount, 3)

    for queue in 0..<3 {
      let listPage = layout.firstDataPage + queue * 2
      let dataPage = listPage + 1
      try fill(composition, page: dataPage, firstByte: UInt8(40 + queue))
      let listIOVA = try XCTUnwrap(composition.window.iova(page: listPage))
      let dataIOVA = try XCTUnwrap(composition.window.iova(page: dataPage))
      let request = try XCTUnwrap(
        BlockRequest(
          id: UInt64(31 + queue), epoch: 1, lba: UInt64(10 + queue), blocks: 1,
          queue: UInt32(queue), op: .write, qos: .standard,
          payload: BlockPayload(list: listIOVA, vectors: 1)))
      try driver.submit(
        request.record(),
        allows: { address, bytes, _ in
          guard let count = Int(exactly: bytes) else { return false }
          return composition.window.hostPointer(forIOVA: address, byteCount: count) != nil
        },
        readVector: { address in
          guard address == listIOVA else { return nil }
          return BlockDmaVector(address: dataIOVA, bytes: UInt32(hostedNVMeControllerPageBytes))
        })
    }
    settle(composition)
    for queue in 0..<3 {
      let completion = try XCTUnwrap(try driver.poll(queue: UInt32(queue)))
      XCTAssertEqual(completion.id, UInt64(31 + queue))
      XCTAssertEqual(completion.queue, UInt32(queue))
      XCTAssertEqual(completion.status, .ok)
      XCTAssertEqual(
        composition.controller.mediumByte(nsid: 1, block: UInt64(10 + queue), byte: 0),
        UInt8(40 + queue))
    }
    XCTAssertEqual(composition.access.strayAccessCount, 0)

    try driver.shutdown(timeoutNs: 1_000_000)
    XCTAssertTrue(composition.teardown())
  }

  func testCompletionIsMachineTimeEvidenceNotRegisterPolling() throws {
    let composition = try makeComposition()
    let layout = try XCTUnwrap(composition.makeQueueLayout(listPagesPerQueue: 1))
    var driver = try NVMeController.start(
      composition.access, pages: layout.pages, depth: 8, epoch: 1
    ) { $0.first }
    let listPage = layout.firstDataPage
    let dataPage = listPage + 1
    try fill(composition, page: dataPage, firstByte: 91)
    let listIOVA = try XCTUnwrap(composition.window.iova(page: listPage))
    let dataIOVA = try XCTUnwrap(composition.window.iova(page: dataPage))

    try submitData(
      &driver, window: composition.window, id: 41, lba: 3, op: .write,
      vectorIOVA: dataIOVA, listIOVA: listIOVA)
    let beforeTime = try driver.poll()
    XCTAssertNil(beforeTime)
    XCTAssertTrue(composition.machine.advanceCounter(by: 99))
    let beforeDeadline = try driver.poll()
    XCTAssertNil(beforeDeadline)
    XCTAssertTrue(composition.machine.advanceCounter(by: 1))
    let completion = try XCTUnwrap(try driver.poll())
    XCTAssertEqual(completion.id, 41)
    XCTAssertEqual(completion.status, .ok)

    try driver.shutdown(timeoutNs: 1_000_000)
    XCTAssertTrue(composition.teardown())
  }

  func testOutOfWindowDmaIsRefusedRatherThanRedirected() throws {
    let composition = try makeComposition()
    let first = try XCTUnwrap(composition.window.iova(page: 0))
    let before = composition.access.load(first)
    composition.access.store(first - 4, 0xA5A5_5A5A)
    XCTAssertEqual(composition.access.load(first - 4), UInt32.max)
    XCTAssertEqual(composition.access.load(first), before)
    XCTAssertEqual(composition.access.strayAccessCount, 2)
    XCTAssertNil(composition.window.hostPointer(forIOVA: first + UInt64(composition.window.byteCount)))
    XCTAssertTrue(composition.teardown())

    let unit = try XCTUnwrap(HostedIOMMU(pageBytes: 16_384, addressBits: 40, domainCapacity: 1))
    let domain = try XCTUnwrap(unit.createDomain())
    let rounded = try XCTUnwrap(
      HostedNVMeDmaWindow(
        unit: unit, domain: domain, device: 0x20, iovaBase: 0x100_0000,
        nvmePageCount: 3))
    let exposedEnd = rounded.iovaBase + UInt64(rounded.exposedByteCount)
    XCTAssertNotNil(rounded.hostPointer(forIOVA: exposedEnd - 1))
    XCTAssertNil(rounded.hostPointer(forIOVA: exposedEnd))
  }

  func testWindowAndLayoutRefuseOutOfShapeMemoryWithoutPublishingIt() throws {
    let unit = try XCTUnwrap(HostedIOMMU(pageBytes: 4096, addressBits: 40, domainCapacity: 1))
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertNil(
      HostedNVMeDmaWindow(
        unit: unit, domain: domain, device: 0x20, iovaBase: 4096, nvmePageCount: 0))

    let composition = try makeComposition(windowPages: 8)
    XCTAssertNil(composition.makeQueueLayout(additionalQueuePairs: 3))
    XCTAssertNil(composition.makeQueueLayout(additionalQueuePairs: 1, listPagesPerQueue: 3))
    XCTAssertEqual(composition.unit.mappedPageCount(in: composition.domain), 8)

    let roomy = try makeComposition(windowPages: 64)
    XCTAssertNotNil(roomy.makeQueueLayout(additionalQueuePairs: 3))
    XCTAssertNil(roomy.makeQueueLayout(additionalQueuePairs: 4))
  }

  func testBenchmarkCoherentAccessAndQueueLayoutAtScale() throws {
    let small = try makeComposition(windowPages: 16)
    let large = try makeComposition(windowPages: 256)
    func measure(_ composition: HostedNVMeDriverComposition, repeats: Int) -> UInt64 {
      var total: UInt32 = 0
      let begin = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
      for index in 0..<repeats {
        let page = index % max(composition.window.nvmePageCount - 1, 1)
        if let iova = composition.window.iova(page: page) {
          total &+= composition.access.load(iova)
          composition.access.store(iova, total)
        }
      }
      let cost = (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - begin) / UInt64(repeats)
      print("benchmark hosted NVMe coherent access total \(total) over \(repeats) operations")
      return cost
    }
    // The first run pays for touching the window; it is not measured.
    _ = measure(small, repeats: 512)
    _ = measure(large, repeats: 512)
    let smallCost = measure(small, repeats: 2_048)
    let largeCost = measure(large, repeats: 2_048)
    print(
      "benchmark hosted NVMe coherent access: \(smallCost) ns at 16 pages,",
      "\(largeCost) ns at 256 pages")
    XCTAssertLessThan(largeCost, smallCost * 4 + 1_000)
    XCTAssertNotNil(small.makeQueueLayout())
    XCTAssertNotNil(large.makeQueueLayout(additionalQueuePairs: 3, listPagesPerQueue: 2))
  }
}
