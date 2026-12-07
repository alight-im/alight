import XCTest
@testable import TarwinVirtioFS

/// Descriptor-level device model for virtio-fs queue zero. It proves that the
/// production transport publishes exactly one readonly descriptor, and it
/// completes that descriptor through the same split-ring ownership edge a real
/// device uses to retire DMA.
private final class MiniVirtioFSHiprioQueue {
  struct Desc { var address: UInt64 = 0; var bytes: UInt32 = 0; var flags: UInt16 = 0; var next: UInt16 = 0 }
  let requestIova = UInt64(0x3_0000_0000)
  let requestBytes = 64 * 1024
  let requestMemory = UnsafeMutableRawPointer.allocate(byteCount: 64 * 1024, alignment: 4096)
  var descriptors: [Int: Desc] = [:]
  var available: [(slot: Int, head: UInt16)] = []
  var used: [(cookie: UInt32, bytes: UInt32)?] = Array(repeating: nil, count: 4)
  var usedIndex: UInt16 = 0
  var frames: [[UInt8]] = []
  var events: [String] = []
  var completionOverride: Int?

  init() {
    requestMemory.initializeMemory(as: UInt8.self, repeating: 0, count: requestBytes)
  }
  deinit { requestMemory.deallocate() }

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
    guard let first = descriptors[Int(item.head)], first.flags == 0,
      first.address == requestIova, Int(first.bytes) <= requestBytes
    else { return }
    frames.append(Array(UnsafeRawBufferPointer(start: requestMemory, count: Int(first.bytes))))
    used[Int(usedIndex) % 4] = (UInt32(item.head), UInt32(completionOverride ?? 0))
    usedIndex &+= 1
  }

  func wait() -> Bool {
    events.append("wait")
    return false
  }

  func makeTransport() -> VirtioFSHighPriorityTransport {
    let access = VirtioFSQueueAccess(
      descriptor: { [self] in descriptor($0, $1, $2, $3, $4) },
      available: { [self] in putAvailable($0, $1) },
      publish: { [self] in publish($0) },
      acquireUsed: { [self] in acquireUsed() },
      usedID: { [self] in usedID($0) },
      usedLength: { [self] in usedLength($0) },
      notify: { [self] in notify() },
      waitForCompletion: { [self] in wait() })
    let dma = VirtioFSOneWayDmaBoundary(
      prepareOutput: { [self] bytes in
        events.append("prepare-output")
        return bytes.baseAddress == UnsafeRawPointer(requestMemory) && bytes.count <= requestBytes
      },
      completeOutput: { [self] bytes in
        events.append("complete-output")
        return bytes.baseAddress == UnsafeRawPointer(requestMemory) && bytes.count <= requestBytes
      })
    return VirtioFSHighPriorityTransport(
      descriptorCount: 4,
      requestPin: UnsafeMutableRawBufferPointer(start: requestMemory, count: requestBytes),
      requestIova: requestIova, access: access, dma: dma)!
  }
}

private final class RecordingLane: FuseMessageTransport {
  var invalidated = false
  func invalidate() { invalidated = true }
  var ordinaryFrames: [[UInt8]] = []
  var hiprioFrames: [[UInt8]] = []
  func exchange(_ frame: [UInt8], highPriority: Bool, replyCapacity: Int) -> [UInt8]? {
    guard !invalidated else { return nil }
    if highPriority {
      hiprioFrames.append(frame)
      return []
    }
    ordinaryFrames.append(frame)
    return []
  }
}

final class HighPriorityTransportTests: XCTestCase {
  private func ordinaryFrame() -> [UInt8] {
    var frame = FuseWire.u32(40) + FuseWire.u32(FuseWire.getattr) + FuseWire.u64(1) + FuseWire.u64(1)
    frame += FuseWire.u32(0) + FuseWire.u32(0) + FuseWire.u32(0)
    return frame
  }

  func testLaneRouterNeverCrossesOrdinaryAndQueueZeroAuthority() throws {
    let ordinary = RecordingLane()
    let hiprio = RecordingLane()
    let router = VirtioFSLaneRouter(ordinary: ordinary, hiprio: hiprio)
    let client = FuseClient(transport: router)
    try client.forget(node: 88, lookups: 1)
    XCTAssertEqual(hiprio.hiprioFrames.count, 1)
    XCTAssertTrue(hiprio.ordinaryFrames.isEmpty)
    XCTAssertTrue(ordinary.hiprioFrames.isEmpty)
    XCTAssertTrue(ordinary.ordinaryFrames.isEmpty)

    let ordinaryReply = router.exchange(ordinaryFrame(), highPriority: false, replyCapacity: 16)
    XCTAssertEqual(ordinaryReply?.count, 0)
    XCTAssertEqual(ordinary.ordinaryFrames.count, 1)
    XCTAssertTrue(ordinary.hiprioFrames.isEmpty)
    XCTAssertEqual(hiprio.hiprioFrames.count, 1)

    router.invalidate()
    XCTAssertTrue(ordinary.invalidated)
    XCTAssertTrue(hiprio.invalidated)
    XCTAssertNil(router.exchange(ordinaryFrame(), highPriority: false, replyCapacity: 16))
  }

  func testForgetBatchAndInterruptCrossQueueZeroAsOneWayFrames() throws {
    let queue = MiniVirtioFSHiprioQueue()
    let client = FuseClient(transport: queue.makeTransport())

    try client.forget(node: 77, lookups: 3)
    XCTAssertEqual(queue.frames.count, 1)
    let forget = queue.frames[0]
    XCTAssertEqual(FuseWire.readU32(forget, 4), FuseWire.forget)
    XCTAssertEqual(FuseWire.readU64(forget, 16), 77)
    XCTAssertEqual(FuseWire.readU64(forget, 40), 3)

    try client.batchForget([(node: 80, lookups: 1), (node: 81, lookups: 2)])
    XCTAssertEqual(queue.frames.count, 2)
    let batch = queue.frames[1]
    XCTAssertEqual(FuseWire.readU32(batch, 4), FuseWire.batchForget)
    XCTAssertEqual(FuseWire.readU32(batch, 40), 2)
    XCTAssertEqual(FuseWire.readU32(batch, 44), 0)
    XCTAssertEqual(FuseWire.readU64(batch, 48), 80)
    XCTAssertEqual(FuseWire.readU64(batch, 56), 1)
    XCTAssertEqual(FuseWire.readU64(batch, 64), 81)
    XCTAssertEqual(FuseWire.readU64(batch, 72), 2)

    try client.interrupt(unique: 991)
    XCTAssertEqual(queue.frames.count, 3)
    let interrupt = queue.frames[2]
    XCTAssertEqual(FuseWire.readU32(interrupt, 4), FuseWire.interrupt)
    XCTAssertEqual(FuseWire.readU64(interrupt, 40), 991)
    XCTAssertEqual(queue.events.filter { $0 == "complete-output" }.count, 3)
  }

  func testWritableCompletionOrOrdinaryTrafficTerminatesQueueZero() {
    let queue = MiniVirtioFSHiprioQueue()
    queue.completionOverride = 1
    let transport = queue.makeTransport()
    let client = FuseClient(transport: transport)
    XCTAssertThrowsError(try client.forget(node: 4, lookups: 1))
    XCTAssertThrowsError(try client.forget(node: 4, lookups: 1))

    let wrongOpcode = MiniVirtioFSHiprioQueue()
    let wrongOpcodeTransport = wrongOpcode.makeTransport()
    XCTAssertNil(wrongOpcodeTransport.exchange(ordinaryFrame(), highPriority: true, replyCapacity: 0))
    XCTAssertTrue(wrongOpcode.frames.isEmpty)

    let wrongQueue = MiniVirtioFSHiprioQueue()
    let wrongQueueTransport = wrongQueue.makeTransport()
    XCTAssertNil(wrongQueueTransport.exchange(ordinaryFrame(), highPriority: false, replyCapacity: 16))
    XCTAssertTrue(wrongQueue.frames.isEmpty)
  }

  func testInvalidOneWayInputIsRefusedBeforePublication() {
    let queue = MiniVirtioFSHiprioQueue()
    let client = FuseClient(transport: queue.makeTransport())
    XCTAssertThrowsError(try client.forget(node: 0, lookups: 1))
    XCTAssertThrowsError(try client.forget(node: 4, lookups: 0))
    XCTAssertThrowsError(try client.batchForget([]))
    XCTAssertThrowsError(try client.interrupt(unique: 0))
    XCTAssertTrue(queue.frames.isEmpty)
  }

  func testOneWayTransactionsAtScale() {
    let queue = MiniVirtioFSHiprioQueue()
    let client = FuseClient(transport: queue.makeTransport())
    measure {
      do {
        for index in 1...128 {
          try client.batchForget([(node: UInt64(index), lookups: 1)])
        }
      } catch {
        XCTFail("hiprio scale loop failed: \(error)")
      }
    }
  }
}
