import TarwinArchHostedMachine
import TarwinBlock
import TarwinBlockWire
import TarwinIPC
import XCTest

@testable import TarwinBlockHosted

/// Client memory whose only device visibility is the hosted IOMMU's domain
/// translation. The driver still receives exact range evidence through its
/// validation hook, but every byte it moves crosses the unit as device DMA.
private final class IommuLoopbackMemory {
  private struct Region {
    let host: UnsafeMutableRawBufferPointer
    let iova: UInt64
  }

  private let iommu: HostedIOMMU
  private let domain: HostedDMADomain
  private var regions: [Region] = []
  private var nextIova: UInt64 = 0x1_0000_0000

  init(iommu: HostedIOMMU, domain: HostedDMADomain) {
    self.iommu = iommu
    self.domain = domain
  }

  func allocate(
    bytes requested: Int, access: HostedDMAAccess
  ) -> (iova: UInt64, host: UnsafeMutableRawBufferPointer)? {
    let pageCount = max(1, (requested + 4095) / 4096)
    let bytes = pageCount * 4096
    let host = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    host.initializeMemory(as: UInt8.self, repeating: 0)
    let iova = nextIova
    guard let base = host.baseAddress,
      iommu.map(domain, address: iova, host: base, pageCount: pageCount, access: access)
    else {
      host.deallocate()
      return nil
    }
    regions.append(Region(host: host, iova: iova))
    nextIova += UInt64(bytes)
    return (iova, host)
  }

  func writeVectorList(
    _ host: UnsafeMutableRawBufferPointer, vectors: [(address: UInt64, bytes: UInt32)]
  ) {
    for (index, vector) in vectors.enumerated() {
      let at = index * 16
      for byte in 0..<8 {
        host[at + byte] = UInt8(truncatingIfNeeded: vector.address >> (byte * 8))
      }
      for byte in 0..<4 {
        host[at + 8 + byte] = UInt8(truncatingIfNeeded: vector.bytes >> (byte * 8))
        host[at + 12 + byte] = 0
      }
    }
  }

  /// The validation hook's exact pinned-range evidence. It deliberately
  /// grants no access of its own: direction is the IOMMU's business, which
  /// is what the loopback proves.
  func evidence(_ address: UInt64, _ bytes: UInt64, _ deviceWrites: Bool)
    -> UnsafeMutableRawBufferPointer?
  {
    guard bytes <= UInt64(Int.max) else { return nil }
    for region in regions {
      guard address >= region.iova else { continue }
      let offset = address - region.iova
      guard offset <= UInt64(region.host.count), bytes <= UInt64(region.host.count) - offset,
        let base = region.host.baseAddress
      else { continue }
      return UnsafeMutableRawBufferPointer(start: base + Int(offset), count: Int(bytes))
    }
    return nil
  }

  deinit {
    for region in regions {
      let pageCount = region.host.count / 4096
      _ = iommu.unmap(domain, address: region.iova, pageCount: pageCount)
      _ = iommu.invalidate(domain, address: region.iova, pageCount: pageCount)
      region.host.deallocate()
    }
  }
}

final class HostedIommuLoopbackTests: XCTestCase {
  var dir = ""
  override func setUp() {
    var t = Array("/tmp/h4iommu.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }
  override func tearDown() { removeTree(dir) }

  private func serveOne(
    _ queue: inout BlockQueue, service: HostedBlockService, rings: inout LoopbackRings,
    memory: IommuLoopbackMemory
  ) -> (id: UInt64, status: BlockStatus)? {
    for _ in 0..<64 {
      _ = service.pump(
        epoch: queue.epoch, queue: 0, requests: &rings.requestReader,
        replies: &rings.replyWriter, map: memory.evidence)
      var record = RingRecord()
      guard case .transferred = rings.replyReader.pop(into: &record) else { continue }
      var accepted: (UInt64, BlockStatus)?
      let finished = queue.finish(queue: 0, record: record) { id, status in
        accepted = (id, status)
      }
      return finished ? accepted : (0, .media)
    }
    return nil
  }

  func testSchedulerWireAndHostedDiskMoveMemoryThroughTheIommu() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var rings = LoopbackRings(memory: ringMemory) else {
      return XCTFail("ring mapping rejected")
    }
    guard let iommu = HostedIOMMU(
      pageBytes: 4096, addressBits: 48, domainCapacity: 2, translationCacheEntries: 4)
    else { return XCTFail("hosted IOMMU rejected its geometry") }
    guard let domain = iommu.createDomain() else { return XCTFail("hosted IOMMU has no domain") }
    let deviceIdentity: UInt64 = 19
    XCTAssertTrue(iommu.attach(device: deviceIdentity, to: domain))

    let dma = HostedBlockDma(
      deviceRead: { address, buffer in
        iommu.deviceRead(device: deviceIdentity, address: address, into: buffer)
      },
      deviceWrite: { address, bytes in
        iommu.deviceWrite(device: deviceIdentity, address: address, from: bytes)
      })
    let memory = IommuLoopbackMemory(iommu: iommu, domain: domain)
    let device = try HostedBlockDevice.create(path: dir + "/iommu.img", blocks: 16)
    let driver = HostedBlockDriver(device: device, dma: dma)
    let service = HostedBlockService(driver: driver)
    let slots = makeSlots(8)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    var queue = makeRegisteredQueue(
      driver: driver, queueCount: 1, pendingLimit: 8, depth: 4,
      slots: slots)!

    guard let source = memory.allocate(bytes: 8192, access: .deviceRead),
      let writeList = memory.allocate(bytes: 4096, access: .deviceRead)
    else { return XCTFail("write DMA pages were not mapped") }
    for index in 0..<8192 { source.host[index] = UInt8(truncatingIfNeeded: index / 97 + 11) }
    memory.writeVectorList(writeList.host, vectors: [(address: source.iova, bytes: 8192)])

    let writeId = queue.enqueue(
      BlockCommand(op: .write, lba: 2, blocks: 2, qos: .standard, queue: 0))
    XCTAssertNotEqual(writeId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0,
      payload: { _, _ in BlockPayload(list: writeList.iova, vectors: 1) },
      ring: &rings.requestWriter)
    else { return XCTFail("write publication did not reach the ring") }
    let writeResult = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(writeResult?.id, writeId)
    XCTAssertEqual(writeResult?.status, .ok)
    let diskBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
    defer { diskBytes.deallocate() }
    XCTAssertTrue(device.read(2, into: diskBytes))
    XCTAssertEqual(Array(diskBytes), Array(source.host.prefix(8192)))

    // The same page is device-readable only. A block read needs the device
    // to write client memory, so the wire request is refused by the unit
    // after the image read and before one byte of client memory changes.
    let refusedReadId = queue.enqueue(
      BlockCommand(op: .read, lba: 2, blocks: 2, qos: .standard, queue: 0))
    XCTAssertNotEqual(refusedReadId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0,
      payload: { _, _ in BlockPayload(list: writeList.iova, vectors: 1) },
      ring: &rings.requestWriter)
    else { return XCTFail("read publication did not reach the ring") }
    let refusedResult = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(refusedResult?.id, refusedReadId)
    XCTAssertEqual(refusedResult?.status, .unsupported)
    XCTAssertEqual(Array(source.host.prefix(8192)), Array(diskBytes))
    let fault = iommu.takeFault()
    XCTAssertEqual(fault?.device, deviceIdentity)
    XCTAssertEqual(fault?.write, true)
    if case .some(.permission) = fault?.reason {} else {
      XCTFail("the refused device write did not raise a permission fault")
    }

    guard let destination = memory.allocate(bytes: 8192, access: .deviceWrite),
      let readList = memory.allocate(bytes: 4096, access: .deviceRead)
    else { return XCTFail("read DMA pages were not mapped") }
    memory.writeVectorList(readList.host, vectors: [(address: destination.iova, bytes: 8192)])
    let readId = queue.enqueue(
      BlockCommand(op: .read, lba: 2, blocks: 2, qos: .standard, queue: 0))
    XCTAssertNotEqual(readId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0,
      payload: { _, _ in BlockPayload(list: readList.iova, vectors: 1) },
      ring: &rings.requestWriter)
    else { return XCTFail("read publication did not reach the ring") }
    let readResult = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(readResult?.id, readId)
    XCTAssertEqual(readResult?.status, .ok)
    XCTAssertEqual(Array(destination.host.prefix(8192)), Array(diskBytes))
  }

  func testSplitAndAtomicWritesGatherThroughTheIommu() throws {
    guard let iommu = HostedIOMMU(
      pageBytes: 4096, addressBits: 48, domainCapacity: 2, translationCacheEntries: 4)
    else { return XCTFail("hosted IOMMU rejected its geometry") }
    guard let domain = iommu.createDomain() else { return XCTFail("hosted IOMMU has no domain") }
    let deviceIdentity: UInt64 = 23
    XCTAssertTrue(iommu.attach(device: deviceIdentity, to: domain))
    let dma = HostedBlockDma(
      deviceRead: { address, buffer in
        iommu.deviceRead(device: deviceIdentity, address: address, into: buffer)
      },
      deviceWrite: { address, bytes in
        iommu.deviceWrite(device: deviceIdentity, address: address, from: bytes)
      })
    let memory = IommuLoopbackMemory(iommu: iommu, domain: domain)
    let device = try HostedBlockDevice.create(path: dir + "/atomic.img", blocks: 16, atomicUnit: 2)
    let driver = HostedBlockDriver(device: device, dma: dma)
    guard let list = memory.allocate(bytes: 4096, access: .deviceRead),
      let split = memory.allocate(bytes: 4096, access: .deviceRead),
      let atomic = memory.allocate(bytes: 8192, access: .deviceRead)
    else { return XCTFail("DMA pages were not mapped") }

    for index in 0..<1000 { split.host[index] = 0xA0 + UInt8(truncatingIfNeeded: index % 7) }
    for index in 1000..<4096 { split.host[index] = 0x30 + UInt8(truncatingIfNeeded: index % 11) }
    memory.writeVectorList(list.host, vectors: [
      (address: split.iova, bytes: 1000),
      (address: split.iova + 1000, bytes: 3096),
    ])
    let splitVectors = [
      BlockDmaVector(address: split.iova, bytes: 1000),
      BlockDmaVector(address: split.iova + 1000, bytes: 3096),
    ]
    let splitRequest = BlockRequest(
      id: 4, epoch: 1, lba: 4, blocks: 1, queue: 0, op: .write, qos: .standard,
      payload: BlockPayload(list: list.iova, vectors: 2))!
    let splitCompletion = splitVectors.withUnsafeBufferPointer {
      driver.serve(splitRequest, vectors: $0, map: memory.evidence)
    }
    XCTAssertEqual(splitCompletion.status, .ok)
    let splitOnDisk = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { splitOnDisk.deallocate() }
    XCTAssertTrue(device.read(4, into: splitOnDisk))
    XCTAssertEqual(Array(splitOnDisk), Array(split.host.prefix(4096)))

    for index in 0..<8192 { atomic.host[index] = UInt8(truncatingIfNeeded: index / 31 + 17) }
    memory.writeVectorList(list.host, vectors: [(address: atomic.iova, bytes: 8192)])
    let atomicVectors = [BlockDmaVector(address: atomic.iova, bytes: 8192)]
    let atomicRequest = BlockRequest(
      id: 5, epoch: 1, lba: 8, blocks: 2, queue: 0, op: .atomic, qos: .standard,
      payload: BlockPayload(list: list.iova, vectors: 1))!
    let atomicCompletion = atomicVectors.withUnsafeBufferPointer {
      driver.serve(atomicRequest, vectors: $0, map: memory.evidence)
    }
    XCTAssertEqual(atomicCompletion.status, .ok)
    let atomicOnDisk = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
    defer { atomicOnDisk.deallocate() }
    XCTAssertTrue(device.read(8, into: atomicOnDisk))
    XCTAssertEqual(Array(atomicOnDisk), Array(atomic.host.prefix(8192)))
  }
}
