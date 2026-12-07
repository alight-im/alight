import XCTest
@testable import TarwinVirtioFS

private func notifyFrame(_ code: UInt32, _ payload: [UInt8]) -> [UInt8] {
  FuseWire.u32(UInt32(16 + payload.count)) + FuseWire.u32(code) + FuseWire.u64(0) + payload
}

/// Descriptor-memory model of virtio-fs queue one. The device receives only
/// writable IOVA authority, consumes complete notification receptacles and
/// sees them again only after the production owner has decoded and reposted
/// the exact same pinned buffer.
private final class MiniVirtioFSNotificationDevice {
  struct Desc { var address: UInt64 = 0; var bytes: UInt32 = 0; var flags: UInt16 = 0; var next: UInt16 = 0 }
  let byteCount = 256
  let iova = UInt64(0x4_0000_0000)
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 4096)
  var descriptors: [Int: Desc] = [:]
  var available: [(slot: Int, head: UInt16)] = []
  var used: [(cookie: UInt32, bytes: UInt32)?] = Array(repeating: nil, count: 4)
  var usedIndex: UInt16 = 0
  var events: [String] = []
  var failPrepareInput = false
  var failCompleteInput = false

  init() { memory.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount) }
  deinit { memory.deallocate() }

  func descriptor(_ index: Int, _ address: UInt64, _ bytes: UInt32, _ flags: UInt16, _ next: UInt16) {
    events.append("descriptor")
    descriptors[index] = Desc(address: address, bytes: bytes, flags: flags, next: next)
  }
  func putAvailable(_ index: Int, _ head: UInt16) {
    events.append("available")
    available.append((index, head))
  }
  func publish(_ index: UInt16) { events.append("publish") }
  func acquireUsed() -> UInt16 { usedIndex }
  func usedID(_ index: Int) -> UInt32 { used[index]?.cookie ?? 0 }
  func usedLength(_ index: Int) -> UInt32 { used[index]?.bytes ?? 0 }
  func notify() { events.append("notify") }

  func consumeNext(frame: [UInt8]) -> Bool {
    guard let item = available.first else { return false }
    available.removeFirst()
    guard let desc = descriptors[Int(item.head)], desc.flags == 2, desc.next == 0,
      desc.address == iova, Int(desc.bytes) == byteCount, frame.count <= byteCount
    else { return false }
    frame.withUnsafeBytes {
      UnsafeMutableRawBufferPointer(start: memory, count: frame.count).copyMemory(from: $0)
    }
    used[Int(usedIndex) % 4] = (UInt32(item.head), UInt32(frame.count))
    usedIndex &+= 1
    return true
  }

  func makeQueue() -> VirtioFSNotificationQueue? {
    let access = VirtioFSNotificationQueueAccess(
      descriptor: { [self] in descriptor($0, $1, $2, $3, $4) },
      available: { [self] in putAvailable($0, $1) },
      publish: { [self] in publish($0) },
      acquireUsed: { [self] in acquireUsed() },
      usedID: { [self] in usedID($0) },
      usedLength: { [self] in usedLength($0) },
      notify: { [self] in notify() })
    let dma = VirtioFSDmaBoundary(
      prepareOutput: { _ in false },
      prepareInput: { [self] bytes in
        events.append("prepare-input")
        return !failPrepareInput && bytes.baseAddress == memory && bytes.count == byteCount
      },
      completeOutput: { _ in false },
      completeInput: { [self] bytes, written in
        events.append("complete-input")
        return !failCompleteInput && bytes.baseAddress == memory && bytes.count == byteCount && written <= byteCount
      })
    return VirtioFSNotificationQueue(
      descriptorCount: 4,
      buffers: [VirtioFSNotificationBuffer(
        pin: UnsafeMutableRawBufferPointer(start: memory, count: byteCount), iova: iova)],
      minimumBytes: 128, access: access, dma: dma)
  }
}

final class VirtioFSNotificationTests: XCTestCase {
  func testNotificationWireDecoderUsesUniqueZeroPositiveCodeAndExactPayloads() {
    let name = Array("child".utf8)
    var payload = FuseWire.u64(91) + FuseWire.u32(UInt32(name.count)) + FuseWire.u32(1)
    payload += name
    let frame = notifyFrame(3, payload)
    XCTAssertEqual(
      fuseNotification(bytes: frame),
      .invalidateEntry(parent: 91, name: name, expireOnly: true))

    // Namelen is exact wire data rather than a C string or Tarwin's
    // creatable-name limit: a host-only long name still decodes and the
    // volume invalidates conservatively instead of losing coherence.
    let longName = [UInt8](repeating: 120, count: 300)
    var longPayload = FuseWire.u64(91) + FuseWire.u32(UInt32(longName.count)) + FuseWire.u32(0)
    longPayload += longName
    XCTAssertEqual(
      fuseNotification(bytes: notifyFrame(3, longPayload)),
      .invalidateEntry(parent: 91, name: longName, expireOnly: false))

    var notANotification = frame
    notANotification[8] = 1
    XCTAssertNil(fuseNotification(bytes: notANotification))
    XCTAssertNil(fuseNotification(bytes: Array(frame.dropLast())))
    XCTAssertNil(fuseNotification(bytes: frame + [0]))

    let deletePayload = FuseWire.u64(91) + FuseWire.u64(92) + FuseWire.u32(1) + FuseWire.u32(0) + [120]
    XCTAssertEqual(
      fuseNotification(bytes: notifyFrame(6, deletePayload)),
      .delete(parent: 91, child: 92, name: [120]))

    let storePayload = FuseWire.u64(91) + FuseWire.u64(7) + FuseWire.u32(2) + FuseWire.u32(0) + [8, 9]
    XCTAssertEqual(
      fuseNotification(bytes: notifyFrame(4, storePayload)),
      .store(node: 91, offset: 7, bytes: [8, 9]))
    var shiftedStore = storePayload
    shiftedStore[20] = 1
    XCTAssertNil(fuseNotification(bytes: notifyFrame(4, shiftedStore)))
    XCTAssertEqual(fuseNotification(bytes: notifyFrame(8, [])), .incrementEpoch)
    XCTAssertEqual(
      fuseNotification(bytes: notifyFrame(99, [1, 2])),
      .unknown(code: 99, payload: [1, 2]))
  }


  func testNotificationConfigurationAndQueueNumberingAreDistinctFromLegacyShape() {
    var bytes = [UInt8](repeating: 0, count: 44)
    bytes.replaceSubrange(0..<3, with: Array("tag".utf8))
    bytes[36] = 1
    bytes[40] = 128
    let config = VirtioFSDevice.configuration(
      notification: true, generation: { 9 }, read: { bytes[$0] })
    XCTAssertEqual(config?.notifyBufferBytes, 128)
    XCTAssertEqual(VirtioFSDevice.firstRequestQueue(notification: true), 2)
    XCTAssertEqual(VirtioFSDevice.firstRequestQueue(notification: false), 1)
    XCTAssertEqual(VirtioFSDevice.deviceBits(notification: true) & 1, 1)
    XCTAssertEqual(VirtioFSDevice.deviceBits(), 0)

    bytes[40] = 0
    XCTAssertNil(
      VirtioFSDevice.configuration(notification: true, generation: { 9 }, read: { bytes[$0] }))
    XCTAssertEqual(
      VirtioFSDevice.configuration(generation: { 9 }, read: { bytes[$0] })?.notifyBufferBytes,
      nil)
  }

  func testNotificationQueuePublishesWritableBuffersDecodesAndReplenishesThem() {
    let device = MiniVirtioFSNotificationDevice()
    guard let queue = device.makeQueue() else { return XCTFail("queue construction failed") }
    XCTAssertEqual(device.available.count, 1)
    XCTAssertEqual(device.events.filter { $0 == "prepare-input" }.count, 1)
    XCTAssertEqual(device.events.last, "notify")

    let payload = FuseWire.u64(1) + FuseWire.u32(1) + FuseWire.u32(0) + [103]
    XCTAssertTrue(device.consumeNext(frame: notifyFrame(3, payload)))
    XCTAssertTrue(queue.serviceNotifications())
    XCTAssertEqual(
      queue.pollNotifications(),
      [.invalidateEntry(parent: 1, name: [103], expireOnly: false)])
    XCTAssertEqual(device.available.count, 1, "the same receptacle must be posted again")
    XCTAssertEqual(device.events.filter { $0 == "complete-input" }.count, 1)
    XCTAssertEqual(device.events.filter { $0 == "prepare-input" }.count, 2)
    XCTAssertEqual(queue.pollNotifications(), [])
  }


  /// Replenishment is ring ownership transfer, not a scan of session
  /// history: the device-memory operation count of the first notification
  /// cycle is the same after hundreds of cycles have already passed.
  func testNotificationReplenishmentAtScale() {
    let device = MiniVirtioFSNotificationDevice()
    guard let queue = device.makeQueue() else { return XCTFail("queue construction failed") }
    let frame = notifyFrame(1, FuseWire.u64(77))
    func cycle() -> [String: Int] {
      let before = Dictionary(grouping: device.events, by: { $0 }).mapValues(\.count)
      XCTAssertTrue(device.consumeNext(frame: frame))
      XCTAssertEqual(queue.pollNotifications(), [.poll(cookie: 77)])
      let after = Dictionary(grouping: device.events, by: { $0 }).mapValues(\.count)
      return after.reduce(into: [String: Int]()) { counts, item in
        let delta = item.value - (before[item.key] ?? 0)
        if delta != 0 { counts[item.key] = delta }
      }
    }
    let first = cycle()
    for _ in 0..<512 {
      XCTAssertTrue(device.consumeNext(frame: frame))
      XCTAssertEqual(queue.pollNotifications(), [.poll(cookie: 77)])
    }
    XCTAssertEqual(cycle(), first)
  }

  /// A device that reports bytes beyond the writable receptacle, or an
  /// unknown descriptor owner, is ring damage rather than a malformed FUSE
  /// payload to drop while continuing with possibly missed coherence facts.
  func testNotificationRingOwnershipDamageIsTerminal() {
    for unknownOwner in [false, true] {
      let device = MiniVirtioFSNotificationDevice()
      guard let queue = device.makeQueue() else { return XCTFail("queue construction failed") }
      XCTAssertTrue(device.consumeNext(frame: notifyFrame(1, FuseWire.u64(77))))
      let slot = Int(device.usedIndex &- 1) % 4
      if unknownOwner {
        device.used[slot] = (99, 16)
      } else {
        device.used[slot] = (0, UInt32(device.byteCount + 1))
      }
      XCTAssertFalse(queue.serviceNotifications())
      XCTAssertTrue(queue.broken)
      XCTAssertNil(queue.pollNotifications())
    }
  }

  /// Cache maintenance is part of DMA ownership. Failure while returning a
  /// completed receptacle is terminal, and failure while first publishing it
  /// means no notification queue exists at all.
  func testNotificationDmaMaintenanceFailureIsTerminal() {
    let initial = MiniVirtioFSNotificationDevice()
    initial.failPrepareInput = true
    XCTAssertNil(initial.makeQueue())

    let device = MiniVirtioFSNotificationDevice()
    guard let queue = device.makeQueue() else { return XCTFail("queue construction failed") }
    XCTAssertTrue(device.consumeNext(frame: notifyFrame(1, FuseWire.u64(77))))
    device.failCompleteInput = true
    XCTAssertFalse(queue.serviceNotifications())
    XCTAssertTrue(queue.broken)
  }

  /// Initial population is atomic across several receptacles. If a later
  /// cache-preparation operation fails, no earlier descriptor may be left
  /// visible to the device merely because construction returned nil.
  func testFailedInitialNotificationPopulationPublishesNoDeviceOwnership() {
    let first = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 4096)
    let second = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 4096)
    defer {
      first.deallocate()
      second.deallocate()
    }
    first.initializeMemory(as: UInt8.self, repeating: 0, count: 256)
    second.initializeMemory(as: UInt8.self, repeating: 0, count: 256)
    var descriptorWrites = 0
    var availableWrites = 0
    var prepares = 0
    var completes = 0
    let access = VirtioFSNotificationQueueAccess(
      descriptor: { _, _, _, _, _ in descriptorWrites += 1 },
      available: { _, _ in availableWrites += 1 },
      publish: { _ in },
      acquireUsed: { 0 },
      usedID: { _ in 0 },
      usedLength: { _ in 0 },
      notify: {})
    let dma = VirtioFSDmaBoundary(
      prepareOutput: { _ in false },
      prepareInput: { _ in
        prepares += 1
        return prepares == 1
      },
      completeOutput: { _ in false },
      completeInput: { _, _ in
        completes += 1
        return true
      })
    XCTAssertNil(VirtioFSNotificationQueue(
      descriptorCount: 4,
      buffers: [
        VirtioFSNotificationBuffer(
          pin: UnsafeMutableRawBufferPointer(start: first, count: 256), iova: 0x1_0000_0000),
        VirtioFSNotificationBuffer(
          pin: UnsafeMutableRawBufferPointer(start: second, count: 256), iova: 0x2_0000_0000),
      ],
      minimumBytes: 128, access: access, dma: dma))
    XCTAssertEqual(prepares, 2)
    XCTAssertEqual(completes, 1)
    XCTAssertEqual(descriptorWrites, 0)
    XCTAssertEqual(availableWrites, 0)
  }

  func testOverlappingNotificationBuffersAreNotDistinctDmaAuthority() {
    let device = MiniVirtioFSNotificationDevice()
    let buffer = VirtioFSNotificationBuffer(
      pin: UnsafeMutableRawBufferPointer(start: device.memory, count: device.byteCount),
      iova: device.iova)
    let access = VirtioFSNotificationQueueAccess(
      descriptor: { _, _, _, _, _ in }, available: { _, _ in }, publish: { _ in },
      acquireUsed: { 0 }, usedID: { _ in 0 }, usedLength: { _ in 0 }, notify: {})
    let dma = VirtioFSDmaBoundary(
      prepareOutput: { _ in true }, prepareInput: { _ in true },
      completeOutput: { _ in true }, completeInput: { _, _ in true })
    XCTAssertNil(VirtioFSNotificationQueue(
      descriptorCount: 4, buffers: [buffer, buffer], minimumBytes: 128,
      access: access, dma: dma))
  }

  /// IOVA arithmetic is hostile device geometry, not a trapping host
  /// integer operation. A receptacle whose writable range cannot fit in the
  /// machine's address space is rejected before any descriptor is published.
  func testNotificationIovaRangeOverflowIsRejectedAsMalformedGeometry() {
    let device = MiniVirtioFSNotificationDevice()
    let access = VirtioFSNotificationQueueAccess(
      descriptor: { _, _, _, _, _ in }, available: { _, _ in }, publish: { _ in },
      acquireUsed: { 0 }, usedID: { _ in 0 }, usedLength: { _ in 0 }, notify: {})
    let dma = VirtioFSDmaBoundary(
      prepareOutput: { _ in true }, prepareInput: { _ in true },
      completeOutput: { _ in true }, completeInput: { _, _ in true })
    XCTAssertNil(VirtioFSNotificationQueue(
      descriptorCount: 4,
      buffers: [VirtioFSNotificationBuffer(
        pin: UnsafeMutableRawBufferPointer(start: device.memory, count: device.byteCount),
        iova: UInt64.max - 15)],
      minimumBytes: 128, access: access, dma: dma))
  }

  func testMalformedNotificationMakesQueueTerminal() {
    let device = MiniVirtioFSNotificationDevice()
    guard let queue = device.makeQueue() else { return XCTFail("queue construction failed") }
    var frame = notifyFrame(3, FuseWire.u64(1) + FuseWire.u32(1) + FuseWire.u32(0) + [103])
    frame[8] = 1
    XCTAssertTrue(device.consumeNext(frame: frame))
    XCTAssertNil(queue.pollNotifications())
    XCTAssertTrue(queue.broken)
    XCTAssertNil(queue.pollNotifications())
  }
}
