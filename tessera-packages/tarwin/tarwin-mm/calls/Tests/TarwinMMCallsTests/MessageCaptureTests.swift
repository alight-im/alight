import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import XCTest

@testable import TarwinMM
@testable import TarwinMMCalls
@testable import TarwinMMChannelTransfers

private let page = 4096

/// A sender's address space over a 64-page object space, and a capture table.
private final class CaptureHarness {
  let objects = UnsafeMutableBufferPointer<MemoryObjectRecord>.allocate(capacity: 16)
  let entries = UnsafeMutableBufferPointer<MemoryObjectPage>.allocate(capacity: 256)
  let pages = UnsafeMutableBufferPointer<MemoryPageSlot>.allocate(capacity: 64)
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 64 * page, alignment: page)
  let mappings = UnsafeMutableBufferPointer<MappingRecord>.allocate(capacity: 16)
  let reservations = UnsafeMutableBufferPointer<ReservationRecord>.allocate(capacity: 4)
  let bindings = UnsafeMutableBufferPointer<MemoryComposition.Binding>.allocate(capacity: 16)
  let internalObjects = UnsafeMutableBufferPointer<MemoryComposition.InternalObject>.allocate(
    capacity: 8)
  let reserveWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
  let records: UnsafeMutableBufferPointer<MessageCaptureRecord>
  let table = UnsafeMutablePointer<MessageCaptureTable>.allocate(capacity: 1)
  let context = MockMemoryContext()
  let cpuNodeBuffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 1)
  let distanceBuffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4)
  let nodeRangeBuffer = UnsafeMutableBufferPointer<MemoryNodeRange>.allocate(capacity: 2)
  let nodeRankingBuffer = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 4)
  let nodeCPUBuffer = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 1)
  let nodeCPUStartBuffer = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 3)

  /// `memoryNodes` installs a two-node firmware topology over the harness's
  /// 64 frame slots: frames 0...31 are node zero and frames 32...63 node
  /// one. The addresses are object-space frame identity only; the host-test
  /// backing bytes remain the flat pinned allocation above.
  init(captures: Int = 4, memoryNodes: Bool = false) {
    records = .allocate(capacity: captures)
    reserveWords[0] = 0
    cpuNodeBuffer.initialize(repeating: 0)
    distanceBuffer.initialize(repeating: 0)
    nodeRangeBuffer.initialize(repeating: MemoryNodeRange(base: 0, length: 0, node: 0))
    nodeRankingBuffer.initialize(repeating: 0)
    nodeCPUBuffer.initialize(repeating: 0)
    nodeCPUStartBuffer.initialize(repeating: 0)
    var topology: MemoryNodeTopology? = nil
    let frameBase = UInt64(0x20_0000)
    if memoryNodes {
      cpuNodeBuffer[0] = 0
      distanceBuffer[0] = MemoryNodeTopology.localDistance
      distanceBuffer[1] = 20
      distanceBuffer[2] = 20
      distanceBuffer[3] = MemoryNodeTopology.localDistance
      let half = UInt64(32 * page)
      nodeRangeBuffer[0] = MemoryNodeRange(base: frameBase, length: half, node: 0)
      nodeRangeBuffer[1] = MemoryNodeRange(base: frameBase + half, length: half, node: 1)
      nodeCPUBuffer[0] = 0
      topology = MemoryNodeTopology(
        nodeCount: 2, cpuCount: 1,
        cpuNode: cpuNodeBuffer, distances: distanceBuffer, ranges: nodeRangeBuffer,
        rankings: nodeRankingBuffer, nodeCPUs: nodeCPUBuffer, nodeCPUStart: nodeCPUStartBuffer)
    }
    let memoryIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    let addressIndex = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    addressIndex.initialize(to: UserAddressSpaceIndex())
    let space = MemoryObjectSpace(
      objects: objects, entries: entries, pages: pages, bytes: bytes,
      index: memoryIndex, pageCapacity: 16, pageSize: page,
      contiguousReserve: UnsafeBufferPointer(reserveWords), physicalMemory: nil,
      nodeTopology: topology, frameBase: memoryNodes ? frameBase : 0)!
    let address = UserAddressSpace(
      mappings: mappings, reservations: reservations, index: addressIndex,
      architecture: .x64, userBits: 47)!
    let composition = UnsafeMutablePointer<MemoryComposition>.allocate(capacity: 1)
    composition.initialize(
      to: MemoryComposition(
        objects: space, bindings: bindings, internalObjects: internalObjects,
        backingProviders: nil))
    let addressPointer = UnsafeMutablePointer<UserAddressSpace>.allocate(capacity: 1)
    addressPointer.initialize(to: consume address)
    context.compositionPtr = composition
    context.spacePtr = addressPointer
    context.memoryIndexPtr = memoryIndex
    context.addressIndexPtr = addressIndex
    context.setup()
    table.initialize(to: MessageCaptureTable(storage: records)!)
  }

  var captures: MemoryMessageCaptures<MockMemoryContext> {
    MemoryMessageCaptures(context: context, table: table)
  }

  /// An anonymous object of `count` pages whose byte i is `fill(i)`, mapped
  /// at `base`.
  @discardableResult
  func map(
    at base: UInt64, pages count: Int, protection: MemoryProtection = .readWrite,
    fill: (Int) -> UInt8
  ) -> MemoryObjectHandle {
    let object = context.memory.objects.create(kind: .anonymous, pages: count)!
    let content = (0..<count * page).map(fill)
    XCTAssertTrue(content.withUnsafeBytes { context.memory.writeObject(object, offset: 0, from: $0) })
    let mapped = context.withCallerSpace {
      $0.map(
        space: context.memory.objects, object: object, objectOffset: 0,
        size: UInt64(count * page), fixedBase: nil, dynamicBase: base, protection: protection,
        writeRight: true, executeRight: false)
    }
    XCTAssertEqual(mapped, base)
    return object
  }

  /// What the user copy routine reads at `base`.
  func userBytes(at base: UInt64, _ bytes: [UInt8]) {
    for (index, byte) in bytes.enumerated() {
      context.flatMemoryBox.bytes[base + UInt64(index)] = byte
    }
  }

  func read(_ token: UInt64, _ count: Int) -> [UInt8]? {
    var output = [UInt8](repeating: 0xcc, count: count)
    let ok = output.withUnsafeMutableBytes { captures.read(token, byteCount: count, into: $0) }
    return ok ? output : nil
  }

  var freeFrames: Int { context.memory.objects.freeOrdinaryPages() }
}

private func pattern(_ index: Int) -> UInt8 { UInt8(truncatingIfNeeded: index &* 31 &+ index / page) }

final class MessageCaptureTests: XCTestCase {
  private let base = ordinaryMappingRegionBase + 0x40_0000

  /// §16.1: a large page-aligned message is transferred copy-on-write. No
  /// byte is copied at the write, the sender's later write does not reach the
  /// message, and the release gives the pages back.
  func testAMessageInOneMappingIsSharedAndTheSendersLaterWriteDoesNotReachIt() {
    let harness = CaptureHarness()
    let object = harness.map(at: base, pages: 8, fill: pattern)
    let framesBefore = harness.freeFrames
    let length = 4 * page + 100
    // The user copy routine has nothing at this address, so a capture can
    // only have come from the mapping's own pages.
    guard case .captured(let token) = harness.captures.capture(
      address: base + UInt64(page), byteCount: length)
    else { return XCTFail("capture") }
    XCTAssertNotEqual(token, 0)
    XCTAssertEqual(harness.freeFrames, framesBefore)
    // The sender's writable translations of exactly those pages were taken
    // away before its frames were shared.
    XCTAssertEqual(harness.context.revokedWritableRanges.count, 1)
    XCTAssertEqual(harness.context.revokedWritableRanges.first?.object, object)
    XCTAssertEqual(harness.context.revokedWritableRanges.first?.offset, UInt64(page))
    XCTAssertEqual(harness.context.revokedWritableRanges.first?.length, UInt64(5 * page))

    let overwrite = [UInt8](repeating: 0xee, count: 8 * page)
    XCTAssertTrue(
      overwrite.withUnsafeBytes { harness.context.memory.writeObject(object, offset: 0, from: $0) })
    let expected = (page..<page + length).map(pattern)
    XCTAssertEqual(harness.read(token, length), expected)
    // A prefix read leaves the capture as it was.
    XCTAssertEqual(harness.read(token, 10), Array(expected.prefix(10)))
    XCTAssertEqual(harness.read(token, length), expected)
    XCTAssertNil(harness.read(token, length + 1))

    let framesHeld = harness.freeFrames
    harness.captures.release(token)
    XCTAssertEqual(harness.freeFrames, framesHeld + 5)
    XCTAssertNil(harness.read(token, 1))
    XCTAssertEqual(harness.table.pointee.held, 0)
  }

  func testAMessageAcrossTwoMappingsIsCopiedThroughTheUserCopyRoutine() {
    let harness = CaptureHarness()
    harness.map(at: base, pages: 2, fill: pattern)
    harness.map(at: base + UInt64(2 * page), pages: 2, fill: pattern)
    let length = 4 * page
    let message = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 7) }
    harness.userBytes(at: base, message)
    guard case .captured(let token) = harness.captures.capture(address: base, byteCount: length)
    else { return XCTFail("capture") }
    XCTAssertTrue(harness.context.revokedWritableRanges.isEmpty)
    // The copy is the snapshot: what the sender's memory holds later is not
    // the message.
    harness.userBytes(at: base, [UInt8](repeating: 0, count: length))
    XCTAssertEqual(harness.read(token, length), message)
    harness.captures.release(token)
    XCTAssertEqual(harness.table.pointee.held, 0)
  }

  func testAMessageTheSenderCannotReadIsAUserFaultAndHoldsNothing() {
    let harness = CaptureHarness()
    harness.map(at: base, pages: 4, protection: .none, fill: pattern)
    let framesBefore = harness.freeFrames
    // Unreadable where it is mapped, and unmapped beyond.
    for address in [base, base + UInt64(64 * page)] {
      XCTAssertEqual(
        harness.captures.capture(address: address, byteCount: 4 * page), .invalidUser)
    }
    XCTAssertEqual(harness.freeFrames, framesBefore)
    XCTAssertEqual(harness.table.pointee.held, 0)
    XCTAssertTrue(harness.context.revokedWritableRanges.isEmpty)
  }

  /// Translations that cannot be made read-only mean the frames cannot be
  /// shared; the message is then copied, never shared with a writer.
  func testAMessageWhoseWritersCannotBeStoppedIsCopied() {
    let harness = CaptureHarness()
    let object = harness.map(at: base, pages: 4, fill: pattern)
    harness.context.writableRevocationSucceeds = false
    let message = [UInt8](repeating: 0x5a, count: 4 * page)
    harness.userBytes(at: base, message)
    guard case .captured(let token) = harness.captures.capture(address: base, byteCount: 4 * page)
    else { return XCTFail("capture") }
    let overwrite = [UInt8](repeating: 0xee, count: 4 * page)
    XCTAssertTrue(
      overwrite.withUnsafeBytes { harness.context.memory.writeObject(object, offset: 0, from: $0) })
    XCTAssertEqual(harness.read(token, 4 * page), message)
    harness.captures.release(token)
  }

  func testAFullTableRefusesAndAReleasedTokenNamesNothing() {
    let harness = CaptureHarness(captures: 2)
    harness.map(at: base, pages: 4, fill: pattern)
    var tokens: [UInt64] = []
    for _ in 0..<2 {
      guard case .captured(let token) = harness.captures.capture(address: base, byteCount: 4 * page)
      else { return XCTFail("capture") }
      tokens.append(token)
    }
    XCTAssertNotEqual(tokens[0], tokens[1])
    XCTAssertEqual(harness.captures.capture(address: base, byteCount: 4 * page), .internalFailure)

    harness.captures.release(tokens[0])
    harness.captures.release(tokens[0])
    XCTAssertEqual(harness.table.pointee.held, 1)
    guard case .captured(let next) = harness.captures.capture(address: base, byteCount: 4 * page)
    else { return XCTFail("capture after release") }
    // The slot is in use again, and the old token still names nothing.
    XCTAssertNil(harness.read(tokens[0], 1))
    XCTAssertNotNil(harness.read(next, 1))
    XCTAssertNotNil(harness.read(tokens[1], 1))
  }

  func testAReleaseWhoseObjectCannotBeDestroyedYetIsFinishedLater() {
    let harness = CaptureHarness(captures: 1)
    harness.map(at: base, pages: 4, fill: pattern)
    guard case .captured(let token) = harness.captures.capture(address: base, byteCount: 4 * page)
    else { return XCTFail("capture") }
    harness.context.destroyFailuresRemaining = 1
    harness.captures.release(token)
    XCTAssertNil(harness.read(token, 1))
    XCTAssertEqual(harness.table.pointee.held, 1)
    // The next capture first finishes the release, which frees the only slot.
    guard case .captured(let next) = harness.captures.capture(address: base, byteCount: 4 * page)
    else { return XCTFail("capture after deferred release") }
    XCTAssertEqual(harness.table.pointee.held, 1)
    harness.captures.release(next)
    XCTAssertEqual(harness.table.pointee.held, 0)
  }

  /// The whole path a channel takes: a large aligned write queues the pages,
  /// the read returns the bytes as they were at the write, and the capture is
  /// released with the message.
  func testAChannelQueuesALargeAlignedMessageAsPages() {
    let harness = CaptureHarness()
    let object = harness.map(at: base, pages: 8, fill: pattern)
    var transfers = MemoryChannelTransfers(context: harness.context, table: harness.table)
    let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 4)
    let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 65_536, alignment: 8)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 4 * 64)
    let slots = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    let sendCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
    let receiveCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
    lengths.initialize(repeating: ChannelSize())
    slots.initialize(repeating: 0)
    var sender = HandleTable(storage: sendCells, salt: 9)!
    var receiver = HandleTable(storage: receiveCells, salt: 10)!
    var queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants, transfers: slots)!
    defer {
      queue.closeReceiver(transfers: &transfers) { _ in XCTFail("no handles were sent") }
      sender.drain { _ in XCTFail() }
      receiver.drain { _ in XCTFail() }
    }

    let length = 5 * page
    let none = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    // The user copy routine has nothing at this address: the message is
    // queued only because its pages are.
    XCTAssertEqual(
      queue.writeCopyOnWrite(
        address: base, byteCount: length, names: none, transfers: &transfers, from: &sender,
        invalidate: { _ in }, retire: { _ in }),
      .ok)
    XCTAssertEqual(harness.table.pointee.held, 1)
    let overwrite = [UInt8](repeating: 0xee, count: 8 * page)
    XCTAssertTrue(
      overwrite.withUnsafeBytes { harness.context.memory.writeObject(object, offset: 0, from: $0) })

    var output = [UInt8](repeating: 0, count: length)
    var size = ChannelSize()
    let status = output.withUnsafeMutableBytes { bytes in
      queue.read(
        into: bytes, names: UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0),
        to: &receiver, size: &size, transfers: &transfers)
    }
    XCTAssertEqual(status, .ok)
    XCTAssertEqual(output, (0..<length).map(pattern))
    XCTAssertEqual(harness.table.pointee.held, 0)

    // A message left unread is released when the receiving end closes.
    XCTAssertEqual(
      queue.writeCopyOnWrite(
        address: base, byteCount: length, names: none, transfers: &transfers, from: &sender,
        invalidate: { _ in }, retire: { _ in }),
      .ok)
    XCTAssertEqual(harness.table.pointee.held, 1)
    queue.closeReceiver(transfers: &transfers) { _ in XCTFail("no handles were sent") }
    XCTAssertEqual(harness.table.pointee.held, 0)
  }

  /// Copy capture is outside the Memory provider's whole-call placement
  /// scope, but the sending thread is still the thread that first touches the
  /// copied backing. Firmware topology placement therefore follows the
  /// capture context, and the scoped hint is restored when capture returns.
  func testCopiedCaptureBackingUsesTheSendersFirstTouchMemoryNode() {
    let harness = CaptureHarness(memoryNodes: true)
    harness.context.firstTouchNode = 1
    let length = 4 * page
    harness.userBytes(at: base, [UInt8](repeating: 0x5a, count: length))
    guard case .captured(let token) = harness.captures.capture(address: base, byteCount: length)
    else { return XCTFail("capture") }
    guard let capture = harness.table.pointee.capture(token),
      case .frame(let frame)? = harness.context.memory.objects.translationFrame(
        capture.object, page: 0)?.location
    else { return XCTFail("copied capture backing is not resident") }
    XCTAssertEqual(harness.context.memory.objects.frameMemoryNode(frame), 1)
    XCTAssertEqual(harness.context.memoryIndexPtr!.pointee.allocationNode, -1)
    harness.captures.release(token)
  }

  /// Restoration performed while the receiver reads a captured message is the
  /// receiver's first touch. The object operation must therefore execute
  /// inside the receiver context's node scope rather than inheriting either
  /// no locality or the sender's placement evidence.
  func testCaptureReadRestoresBackingInTheReceiversFirstTouchMemoryNode() {
    let harness = CaptureHarness(memoryNodes: true)
    let length = 4 * page
    harness.userBytes(at: base, [UInt8](repeating: 0x5a, count: length))
    guard case .captured(let token) = harness.captures.capture(address: base, byteCount: length)
    else { return XCTFail("capture") }
    var observedNodes: [Int?] = []
    harness.context.readAction = { object, offset, output in
      observedNodes.append(harness.context.memoryIndexPtr!.pointee.allocationNode)
      return harness.context.memory.readObject(object, offset: offset, into: output)
    }
    harness.context.firstTouchNode = 0
    XCTAssertNotNil(harness.read(token, page))
    XCTAssertEqual(observedNodes.count, 1)
    XCTAssertEqual(observedNodes[0], 0)
    XCTAssertEqual(harness.context.memoryIndexPtr!.pointee.allocationNode, -1)
    harness.captures.release(token)
  }

  /// The table's cost does not grow with the captures it holds: a million
  /// live captures are published, found and released in one pass each.
  func testCapturesAtScaleStayDistinctAndAreAllReturned() {
    let count = 1_000_000
    let records = UnsafeMutableBufferPointer<MessageCaptureRecord>.allocate(capacity: count)
    defer { records.deallocate() }
    var table = MessageCaptureTable(storage: records)!
    var tokens = [UInt64](repeating: 0, count: count)
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      for index in 0..<count {
        let slot = table.reserve()!
        tokens[index] = table.publish(
          slot, object: MemoryObjectHandle(slot: index, generation: 1), byteCount: index + 1)!
      }
      XCTAssertNil(table.reserve())
      for index in 0..<count {
        let capture = table.capture(tokens[index])
        XCTAssertEqual(capture?.object.slot, index)
        XCTAssertEqual(capture?.byteCount, index + 1)
      }
      for index in 0..<count {
        XCTAssertTrue(table.release(tokens[index]))
        XCTAssertEqual(table.nextRetiring()?.slot, index)
        table.finishRetiring()
      }
    }
    print("message captures: \(count) published, read and released in \(elapsed)")
    XCTAssertEqual(table.held, 0)
    // Every slot is free again and no old token names its next use.
    let slot = table.reserve()!
    let fresh = table.publish(slot, object: MemoryObjectHandle(slot: 0, generation: 1), byteCount: 1)!
    XCTAssertFalse(tokens.contains(fresh))
    XCTAssertNil(table.capture(tokens[slot]))
  }
}
