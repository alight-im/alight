import XCTest
@testable import TarwinVirtioFS

/// A descriptor-level host model of one virtio-fs request queue. It checks
/// the exact two-segment shape, DMA directions and device IOVAs the production
/// transport publishes, then completes through an independent frame handler.
private final class MiniVirtioFSQueue {
  struct Desc { var address: UInt64 = 0; var bytes: UInt32 = 0; var flags: UInt16 = 0; var next: UInt16 = 0 }
  let requestIova = UInt64(0x1_0000_0000)
  let replyIova = UInt64(0x2_0000_0000)
  let requestBytes = 128 * 1024
  let replyBytes = 128 * 1024
  let requestMemory = UnsafeMutableRawPointer.allocate(byteCount: 128 * 1024, alignment: 4096)
  let replyMemory = UnsafeMutableRawPointer.allocate(byteCount: 128 * 1024, alignment: 4096)
  var descriptors: [Int: Desc] = [:]
  var available: [(slot: Int, head: UInt16)] = []
  var used: [(cookie: UInt32, bytes: UInt32)?] = Array(repeating: nil, count: 8)
  var usedIndex: UInt16 = 0
  var frameHandler: ([UInt8]) -> [UInt8]?
  var events: [String] = []
  var completionOverride: Int?
  var corruptLength = false
  var failNextPrepareInput = false

  init(frameHandler: @escaping ([UInt8]) -> [UInt8]?) {
    self.frameHandler = frameHandler
    requestMemory.initializeMemory(as: UInt8.self, repeating: 0, count: requestBytes)
    replyMemory.initializeMemory(as: UInt8.self, repeating: 0, count: replyBytes)
  }
  deinit {
    requestMemory.deallocate()
    replyMemory.deallocate()
  }

  func descriptor(_ index: Int, _ address: UInt64, _ bytes: UInt32, _ flags: UInt16, _ next: UInt16) {
    descriptors[index] = Desc(address: address, bytes: bytes, flags: flags, next: next)
  }
  func putAvailable(_ index: Int, _ head: UInt16) { available.append((index, head)) }
  func publish(_ index: UInt16) { events.append("publish") }
  func acquireUsed() -> UInt16 { usedIndex }
  func usedID(_ index: Int) -> UInt32 { used[index]?.cookie ?? 0 }
  func usedLength(_ index: Int) -> UInt32 { used[index]?.bytes ?? 0 }

  func notify() {
    events.append("notify")
    guard let item = available.first else { return }
    available.removeFirst()
    guard let first = descriptors[Int(item.head)], first.flags == 1,
      first.address == requestIova, Int(first.bytes) <= requestBytes,
      let second = descriptors[Int(first.next)], second.flags == 2, second.next == 0,
      second.address == replyIova, Int(second.bytes) <= replyBytes
    else { return }
    let frame = Array(UnsafeRawBufferPointer(start: requestMemory, count: Int(first.bytes)))
    guard var reply = frameHandler(frame), reply.count >= 16, reply.count <= Int(second.bytes)
    else { return }
    if corruptLength { reply[0] ^= 1 }
    reply.withUnsafeBytes {
      UnsafeMutableRawBufferPointer(start: replyMemory, count: reply.count).copyMemory(from: $0)
    }
    used[Int(usedIndex) % 8] = (UInt32(item.head), UInt32(completionOverride ?? reply.count))
    usedIndex &+= 1
  }

  func wait() -> Bool {
    events.append("wait")
    return false
  }

  func makeTransport() -> VirtioFSSynchronousTransport {
    let access = VirtioFSQueueAccess(
      descriptor: { [self] in descriptor($0, $1, $2, $3, $4) },
      available: { [self] in putAvailable($0, $1) },
      publish: { [self] in publish($0) },
      acquireUsed: { [self] in acquireUsed() },
      usedID: { [self] in usedID($0) },
      usedLength: { [self] in usedLength($0) },
      notify: { [self] in notify() },
      waitForCompletion: { [self] in wait() })
    let dma = VirtioFSDmaBoundary(
      prepareOutput: { [self] bytes in
        events.append("prepare-output")
        return bytes.baseAddress == UnsafeRawPointer(requestMemory) && bytes.count <= requestBytes
      },
      prepareInput: { [self] bytes in
        events.append("prepare-input")
        if failNextPrepareInput {
          failNextPrepareInput = false
          return false
        }
        return bytes.baseAddress == replyMemory && bytes.count == replyBytes
      },
      completeOutput: { [self] bytes in
        events.append("complete-output")
        return bytes.baseAddress == UnsafeRawPointer(requestMemory) && bytes.count <= requestBytes
      },
      completeInput: { [self] bytes, written in
        events.append("complete-input")
        return bytes.baseAddress == replyMemory && bytes.count == replyBytes && written <= bytes.count
      })
    return VirtioFSSynchronousTransport(
      descriptorCount: 8,
      requestPin: UnsafeMutableRawBufferPointer(start: requestMemory, count: requestBytes),
      requestIova: requestIova,
      replyPin: UnsafeMutableRawBufferPointer(start: replyMemory, count: replyBytes),
      replyIova: replyIova,
      access: access, dma: dma)!
  }
}

final class VirtioFSTransportTests: XCTestCase {
  private func initFrame(unique: UInt64 = 1) -> [UInt8] {
    var frame = FuseWire.u32(56) + FuseWire.u32(26) + FuseWire.u64(unique) + FuseWire.u64(1)
    frame += FuseWire.u32(0) + FuseWire.u32(0) + FuseWire.u32(0)
    frame += FuseWire.u32(7) + FuseWire.u32(34) + FuseWire.u32(0) + FuseWire.u32(0)
    return frame
  }

  func testFramedTransactionCrossesSplitDescriptorsAndDmaBoundary() {
    let queue = MiniVirtioFSQueue { frame in
      XCTAssertEqual(frame, self.initFrame())
      var payload = FuseWire.u32(7) + FuseWire.u32(34) + FuseWire.u32(0) + FuseWire.u32(0)
      payload += [UInt8](repeating: 0, count: 48)
      return FuseWire.u32(UInt32(16 + payload.count)) + FuseWire.u32(0) + FuseWire.u64(1) + payload
    }
    let transport = queue.makeTransport()
    let reply = transport.exchange(initFrame(), highPriority: false, replyCapacity: queue.replyBytes)
    XCTAssertNotNil(reply)
    XCTAssertEqual(reply.map { FuseWire.readU64($0, 8) }, 1)
    XCTAssertTrue(queue.events.contains("prepare-output"))
    XCTAssertTrue(queue.events.contains("prepare-input"))
    XCTAssertTrue(queue.events.contains("complete-output"))
    XCTAssertTrue(queue.events.contains("complete-input"))
  }

  func testMalformedReplyLengthAndWritableOverrunAreTerminal() {
    let queue = MiniVirtioFSQueue { _ in
      FuseWire.u32(16) + FuseWire.u32(0) + FuseWire.u64(1)
    }
    queue.corruptLength = true
    let transport = queue.makeTransport()
    XCTAssertNil(transport.exchange(initFrame(), highPriority: false, replyCapacity: queue.replyBytes))
    XCTAssertNil(transport.exchange(initFrame(), highPriority: false, replyCapacity: queue.replyBytes))

    let overrun = MiniVirtioFSQueue { _ in
      FuseWire.u32(16) + FuseWire.u32(0) + FuseWire.u64(1)
    }
    overrun.completionOverride = overrun.replyBytes + 1
    let second = overrun.makeTransport()
    XCTAssertNil(second.exchange(initFrame(), highPriority: false, replyCapacity: overrun.replyBytes))
  }

  func testFailedInputPrepareUnwindsUnpublishedOutputOwnership() {
    let queue = MiniVirtioFSQueue { _ in
      FuseWire.u32(16) + FuseWire.u32(0) + FuseWire.u64(1)
    }
    queue.failNextPrepareInput = true
    let transport = queue.makeTransport()
    XCTAssertNil(transport.exchange(initFrame(), highPriority: false, replyCapacity: queue.replyBytes))
    XCTAssertEqual(
      queue.events,
      ["prepare-output", "prepare-input", "complete-output"])
    XCTAssertNil(transport.exchange(initFrame(), highPriority: false, replyCapacity: queue.replyBytes))
  }

  func testDeviceConfigurationRequiresConsistentUtf8TagAndRequestQueue() {
    var bytes = [UInt8](repeating: 0, count: 40)
    bytes.replaceSubrange(0..<3, with: Array("tag".utf8))
    bytes[36] = 1
    let config = VirtioFSDevice.configuration(generation: { 7 }, read: { bytes[$0] })
    XCTAssertEqual(config?.tag, Array("tag".utf8))
    XCTAssertEqual(config?.requestQueues, 1)

    // A tag using all 36 bytes is architecturally complete without a NUL
    // terminator; padding exists only for shorter tags.
    let fullTag = [UInt8](repeating: 120, count: 36)
    bytes.replaceSubrange(0..<36, with: fullTag)
    XCTAssertEqual(
      VirtioFSDevice.configuration(generation: { 7 }, read: { bytes[$0] })?.tag,
      fullTag)

    bytes[1] = 0
    XCTAssertNil(VirtioFSDevice.configuration(generation: { 7 }, read: { bytes[$0] }))
  }

  /// Request/reply IOVA validation is hostile-geometry arithmetic. A range
  /// that wraps the machine address space is rejected as malformed rather
  /// than trapping in host addition or becoming aliased DMA authority.
  func testTransportIovaRangeOverflowIsRejectedAsMalformedGeometry() {
    let request = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    let reply = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    defer {
      request.deallocate()
      reply.deallocate()
    }
    let access = VirtioFSQueueAccess(
      descriptor: { _, _, _, _, _ in }, available: { _, _ in }, publish: { _ in },
      acquireUsed: { 0 }, usedID: { _ in 0 }, usedLength: { _ in 0 }, notify: {},
      waitForCompletion: { false })
    let dma = VirtioFSDmaBoundary(
      prepareOutput: { _ in true }, prepareInput: { _ in true },
      completeOutput: { _ in true }, completeInput: { _, _ in true })
    XCTAssertNil(VirtioFSSynchronousTransport(
      descriptorCount: 8,
      requestPin: UnsafeMutableRawBufferPointer(start: request, count: 4096),
      requestIova: 0x1_0000_0000,
      replyPin: UnsafeMutableRawBufferPointer(start: reply, count: 4096),
      replyIova: UInt64.max - 15,
      access: access, dma: dma))
  }

  func testSerializedTransactionsAtScale() {
    let queue = MiniVirtioFSQueue { frame in
      FuseWire.u32(16) + FuseWire.u32(0) + FuseWire.u64(FuseWire.readU64(frame, 8))
    }
    let transport = queue.makeTransport()
    measure {
      for unique in 1...100 {
        XCTAssertNotNil(
          transport.exchange(
            initFrame(unique: UInt64(unique)), highPriority: false,
            replyCapacity: queue.replyBytes))
      }
    }
  }
}
