import TarwinNetFS
import TarwinReadOnlyFS
import TarwinVirtioNineP
import VirtioGuest
import XCTest

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A QEMU-shaped virtio-9p device model for host evidence. It owns real
/// split-ring memory, interprets descriptors by their device IOVAs and copies
/// request and reply bytes through the staging pins. It is deliberately
/// stricter than a general device model in one way: it accepts exactly the
/// two-segment transaction shape `VirtioNinePSynchronousTransport` publishes.
/// That makes descriptor order, DMA direction and completion length visible
/// in every test rather than letting an accidental third segment pass
/// silently.
private final class VirtioNinePModel {
  let descriptorCount = 8
  let requestIova = UInt64(0x1_0000_0000)
  let replyIova = UInt64(0x2_0000_0000)
  let queueMemory: UnsafeMutableRawPointer
  let requestMemory: UnsafeMutableRawPointer
  let replyMemory: UnsafeMutableRawPointer
  let requestBytes: Int
  let replyBytes: Int
  var frameHandler: ([UInt8]) -> [UInt8]?
  var events: [String] = []
  var completionWrittenOverride: Int?
  var corruptReplyLength = false
  var dropCompletion = false
  private var availableConsumed: UInt16 = 0
  private var usedProduced: UInt16 = 0
  private var waits = 0

  init(
    requestBytes: Int = 128 * 1024,
    replyBytes: Int = 128 * 1024,
    frameHandler: @escaping ([UInt8]) -> [UInt8]?
  ) {
    self.requestBytes = requestBytes
    self.replyBytes = replyBytes
    self.frameHandler = frameHandler
    queueMemory = UnsafeMutableRawPointer.allocate(byteCount: 3 * 4096, alignment: 4096)
    requestMemory = UnsafeMutableRawPointer.allocate(byteCount: requestBytes, alignment: 4096)
    replyMemory = UnsafeMutableRawPointer.allocate(byteCount: replyBytes, alignment: 4096)
    queueMemory.initializeMemory(as: UInt8.self, repeating: 0, count: 3 * 4096)
    requestMemory.initializeMemory(as: UInt8.self, repeating: 0, count: requestBytes)
    replyMemory.initializeMemory(as: UInt8.self, repeating: 0, count: replyBytes)
  }

  deinit {
    queueMemory.deallocate()
    requestMemory.deallocate()
    replyMemory.deallocate()
  }

  private func store16(_ pointer: UnsafeMutableRawPointer, _ value: UInt16) {
    pointer.storeBytes(of: UInt8(truncatingIfNeeded: value), toByteOffset: 0, as: UInt8.self)
    pointer.storeBytes(of: UInt8(truncatingIfNeeded: value >> 8), toByteOffset: 1, as: UInt8.self)
  }

  private func store32(_ pointer: UnsafeMutableRawPointer, _ value: UInt32) {
    for index in 0..<4 {
      pointer.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt32(index * 8)),
        toByteOffset: index, as: UInt8.self)
    }
  }

  private func store64(_ pointer: UnsafeMutableRawPointer, _ value: UInt64) {
    for index in 0..<8 {
      pointer.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt64(index * 8)),
        toByteOffset: index, as: UInt8.self)
    }
  }

  private func load16(_ pointer: UnsafeMutableRawPointer) -> UInt16 {
    UInt16(pointer.load(fromByteOffset: 0, as: UInt8.self))
      | UInt16(pointer.load(fromByteOffset: 1, as: UInt8.self)) << 8
  }

  private func load32(_ pointer: UnsafeMutableRawPointer) -> UInt32 {
    var value = UInt32(0)
    for index in 0..<4 {
      value |= UInt32(pointer.load(fromByteOffset: index, as: UInt8.self)) << UInt32(index * 8)
    }
    return value
  }

  private func load64(_ pointer: UnsafeMutableRawPointer) -> UInt64 {
    var value = UInt64(0)
    for index in 0..<8 {
      value |= UInt64(pointer.load(fromByteOffset: index, as: UInt8.self)) << UInt64(index * 8)
    }
    return value
  }

  private var descriptors: UnsafeMutableRawPointer { queueMemory }
  private var available: UnsafeMutableRawPointer { queueMemory + 4096 }
  private var used: UnsafeMutableRawPointer { queueMemory + 8192 }

  private func descriptor(_ index: Int, _ address: UInt64, _ bytes: UInt32, _ flags: UInt16, _ next: UInt16) {
    let at = descriptors + index * 16
    store64(at, address)
    store32(at + 8, bytes)
    store16(at + 12, flags)
    store16(at + 14, next)
  }

  private func putAvailable(_ index: Int, _ head: UInt16) {
    store16(available + 4 + index * 2, head)
  }

  private func publishAvailable(_ index: UInt16) {
    store16(available + 2, index)
  }

  private func acquireUsed() -> UInt16 { load16(used + 2) }
  private func usedID(_ index: Int) -> UInt32 { load32(used + 4 + index * 8) }
  private func usedLength(_ index: Int) -> UInt32 { load32(used + 8 + index * 8) }

  private func readDescriptor(_ index: Int) -> (
    address: UInt64, bytes: UInt32, flags: UInt16, next: UInt16
  ) {
    let at = descriptors + index * 16
    return (
      load64(at), load32(at + 8), load16(at + 12), load16(at + 14)
    )
  }

  /// Consume newly available request chains and complete them. The model's
  /// DMA visibility proof is exact: any host address, reversed direction,
  /// missing writable reply segment or unexpected IOVA is device damage and
  /// produces no completion rather than being interpreted approximately.
  private func notifyDevice() {
    events.append("notify")
    while availableConsumed != load16(available + 2) {
      let availableSlot = Int(availableConsumed) % descriptorCount
      let head = Int(load16(available + 4 + availableSlot * 2))
      availableConsumed &+= 1
      guard head >= 0, head < descriptorCount else { continue }
      let first = readDescriptor(head)
      guard first.flags == 1, first.next < UInt16(descriptorCount),
        first.address == requestIova, Int(first.bytes) <= requestBytes
      else { continue }
      let second = readDescriptor(Int(first.next))
      guard second.flags == 2, second.next == 0,
        second.address == replyIova, Int(second.bytes) <= replyBytes
      else { continue }
      let frame = Array(
        UnsafeRawBufferPointer(start: requestMemory, count: Int(first.bytes)))
      guard var reply = frameHandler(frame), reply.count >= 7,
        reply.count <= Int(second.bytes), !dropCompletion
      else { continue }
      if corruptReplyLength, reply.count >= 4 { reply[0] ^= 1 }
      reply.withUnsafeBytes { bytes in
        UnsafeMutableRawBufferPointer(start: replyMemory, count: reply.count)
          .copyMemory(from: bytes)
      }
      let written = completionWrittenOverride ?? reply.count
      let usedSlot = Int(usedProduced) % descriptorCount
      store32(used + 4 + usedSlot * 8, UInt32(head))
      store32(used + 8 + usedSlot * 8, UInt32(written))
      usedProduced &+= 1
      store16(used + 2, usedProduced)
    }
  }

  private func waitForCompletion() -> Bool {
    waits += 1
    events.append("wait")
    return waits < 2
  }

  func makeTransport() -> VirtioNinePSynchronousTransport? {
    waits = 0
    let access = VirtioNinePQueueAccess(
      descriptor: { [self] in descriptor($0, $1, $2, $3, $4) },
      available: { [self] in putAvailable($0, $1) },
      publish: { [self] in publishAvailable($0) },
      acquireUsed: { [self] in acquireUsed() },
      usedID: { [self] in usedID($0) },
      usedLength: { [self] in usedLength($0) },
      notify: { [self] in notifyDevice() },
      waitForCompletion: { [self] in waitForCompletion() })
    let dma = VirtioNinePDmaBoundary(
      prepareOutput: { [self] bytes in
        events.append("prepare-output:\(bytes.count)")
        return bytes.baseAddress == UnsafeRawPointer(requestMemory) && bytes.count <= requestBytes
      },
      prepareInput: { [self] bytes in
        events.append("prepare-input:\(bytes.count)")
        return bytes.baseAddress == replyMemory && bytes.count == replyBytes
      },
      completeOutput: { [self] bytes in
        events.append("complete-output:\(bytes.count)")
        return bytes.baseAddress == UnsafeRawPointer(requestMemory) && bytes.count <= requestBytes
      },
      completeInput: { [self] bytes, written in
        events.append("complete-input:\(bytes.count):\(written)")
        return bytes.baseAddress == replyMemory && bytes.count == replyBytes
          && written >= 0 && written <= bytes.count
      })
    return VirtioNinePSynchronousTransport(
      descriptorCount: descriptorCount,
      requestPin: UnsafeMutableRawBufferPointer(start: requestMemory, count: requestBytes),
      requestIova: requestIova,
      replyPin: UnsafeMutableRawBufferPointer(start: replyMemory, count: replyBytes),
      replyIova: replyIova,
      access: access, dma: dma)
  }

  static func replyThroughFakeServer(_ server: FakeNinePServerTransport) -> ([UInt8]) -> [UInt8]? {
    { frame in
      guard server.writeAll(frame), let head = server.readAll(4), head.count == 4 else {
        return nil
      }
      let size = Int(NinePWire.readU32(head, 0))
      guard size >= 7, let rest = server.readAll(size - 4), rest.count == size - 4 else {
        return nil
      }
      return head + rest
    }
  }
}

final class VirtioNinePDeviceTests: XCTestCase {
  /// Mount-tag parsing is byte exact and generation disciplined. Truncated,
  /// empty, zero-containing or changing configuration is damage rather than
  /// an empty export or a silently truncated name.
  func testMountTagSnapshotValidation() {
    let tag = Array("root-export".utf8)
    var generation = UInt32(10)
    var config = [UInt8(UInt8(tag.count & 0xff)), UInt8(UInt8(tag.count >> 8))] + tag
    let stable = VirtioNinePDevice.mountTag(
      features: VirtioNinePDevice.mountTagFeature,
      configBytes: UInt64(config.count), maximumTagBytes: 4096,
      generation: { generation }, read: { config[$0] })
    XCTAssertEqual(stable, tag)

    XCTAssertNil(VirtioNinePDevice.mountTag(
      features: 0, configBytes: UInt64(config.count), maximumTagBytes: 4096,
      generation: { generation }, read: { config[$0] }))
    XCTAssertNil(VirtioNinePDevice.mountTag(
      features: VirtioNinePDevice.mountTagFeature,
      configBytes: UInt64(config.count - 1), maximumTagBytes: 4096,
      generation: { generation }, read: { config[$0] }))
    XCTAssertNil(VirtioNinePDevice.mountTag(
      features: VirtioNinePDevice.mountTagFeature,
      configBytes: UInt64(config.count), maximumTagBytes: tag.count - 1,
      generation: { generation }, read: { config[$0] }))

    config[2] = 0
    XCTAssertNil(VirtioNinePDevice.mountTag(
      features: VirtioNinePDevice.mountTagFeature,
      configBytes: UInt64(config.count), maximumTagBytes: 4096,
      generation: { generation }, read: { config[$0] }))

    generation = 20
    let unstable = VirtioNinePDevice.mountTag(
      features: VirtioNinePDevice.mountTagFeature,
      configBytes: UInt64(config.count), maximumTagBytes: 4096,
      generation: {
        generation &+= 1
        return generation
      }, read: { config[$0] })
    XCTAssertNil(unstable)
  }

  /// The device-specific MMIO helper acknowledges exactly the mandatory
  /// split-ring evidence plus the mount-tag bit, never unrelated device or
  /// transport bits. Queue installation is on the sole architected queue.
  func testMmioNegotiationAndQueueInstallation() {
    var status = UInt32(0)
    var featureSelect = UInt32(0)
    var driverSelect = UInt32(0)
    var acceptedLow = UInt32(0)
    var acceptedHigh = UInt32(0)
    var queueSelected = UInt32.max
    var queueReady = UInt32(0)
    let read: (UInt32) -> UInt32 = { register in
      switch register {
      case 0: return 0x7472_6976
      case 4: return 2
      case 8: return VirtioNinePDevice.deviceID
      case 0x10: return featureSelect == 0 ? UInt32(VirtioNinePDevice.mountTagFeature) : 3
      case 0x34: return 8
      case 0x44: return queueReady
      case 0x70: return status
      default: return 0
      }
    }
    let write: (UInt32, UInt32) -> Void = { register, value in
      switch register {
      case 0x14: featureSelect = value
      case 0x24: driverSelect = value
      case 0x20:
        if driverSelect == 0 { acceptedLow = value } else { acceptedHigh = value }
      case 0x30: queueSelected = value
      case 0x44: queueReady = value
      case 0x70: status = value
      default: break
      }
    }
    guard case .negotiated(let features) = VirtioNinePDevice.negotiateMmio(
      read: read, write: write, resetTimedOut: { false })
    else { return XCTFail("virtio-9p feature negotiation failed") }
    XCTAssertEqual(features, 0x3_0000_0000 | VirtioNinePDevice.mountTagFeature)
    XCTAssertEqual(
      UInt64(acceptedHigh) << 32 | UInt64(acceptedLow),
      0x3_0000_0000 | VirtioNinePDevice.mountTagFeature)

    let memory = QueueMemory(
      count: 8, descriptors: 0x1000, available: 0x2000, used: 0x3000)
    XCTAssertTrue(VirtioNinePDevice.installQueue(memory: memory, read: read, write: write))
    XCTAssertEqual(queueSelected, VirtioNinePDevice.queueIndex)
    XCTAssertTrue(VirtioNinePDevice.driverReady(read: read, write: write))
    XCTAssertEqual(status, 15)
  }

  /// QEMU normally exposes virtio-9p as a modern PCI device. Discovery
  /// follows the vendor capability list, negotiation acknowledges only the
  /// mount-tag device bit plus mandatory ring evidence, and queue zero is
  /// enabled only after memory and its MSI-X vector are published.
  func testPciDiscoveryNegotiationAndQueueInstallation() throws {
    func put16(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
      bytes[at] = UInt8(truncatingIfNeeded: value)
      bytes[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }
    func put32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
      for index in 0..<4 {
        bytes[at + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
      }
    }
    func capability(
      _ bytes: inout [UInt8], at: Int, next: Int, kind: Int, length: Int,
      offset: UInt32, size: UInt32, multiplier: UInt32 = 0
    ) {
      bytes[at] = 9
      bytes[at + 1] = UInt8(next)
      bytes[at + 2] = UInt8(length)
      bytes[at + 3] = UInt8(kind)
      bytes[at + 4] = 0
      put32(&bytes, at + 8, offset)
      put32(&bytes, at + 12, size)
      if kind == 2 { put32(&bytes, at + 16, multiplier) }
    }

    var config = [UInt8](repeating: 0, count: 256)
    put16(&config, 0, 0x1af4)
    put16(&config, 2, 0x1040 + UInt32(VirtioNinePDevice.deviceID))
    config[6] = 16
    config[0x34] = 0x40
    capability(&config, at: 0x40, next: 0x50, kind: 1, length: 16, offset: 0, size: 56)
    capability(&config, at: 0x50, next: 0x64, kind: 2, length: 20, offset: 0x100, size: 0x100, multiplier: 4)
    capability(&config, at: 0x64, next: 0x74, kind: 3, length: 16, offset: 0x200, size: 4)
    capability(&config, at: 0x74, next: 0, kind: 4, length: 16, offset: 0x300, size: 0x100)

    guard case .found(let transport) = VirtioNinePDevice.discoverPci(
      configBytes: config, bars: [0x1000, 0, 0, 0, 0, 0])
    else { return XCTFail("virtio-9p PCI capability discovery failed") }
    XCTAssertEqual(transport.common.length, 56)
    XCTAssertEqual(transport.notify.length, 0x100)
    XCTAssertEqual(transport.config.length, 0x100)
    XCTAssertEqual(transport.multiplier, 4)

    var wrongDevice = config
    put16(&wrongDevice, 2, 0x1040 + UInt32(VirtioNinePDevice.deviceID + 1))
    XCTAssertEqual(
      VirtioNinePDevice.discoverPci(configBytes: wrongDevice, bars: [0x1000, 0, 0, 0, 0, 0]),
      .invalid)
    var noDeviceConfig = config
    noDeviceConfig[0x65] = 0
    for index in 0x74..<0x84 { noDeviceConfig[index] = 0 }
    XCTAssertEqual(
      VirtioNinePDevice.discoverPci(configBytes: noDeviceConfig, bars: [0x1000, 0, 0, 0, 0, 0]),
      .invalid)

    var status = UInt32(0)
    var featureSelect = UInt32(0)
    var driverSelect = UInt32(0)
    var acceptedLow = UInt32(0)
    var acceptedHigh = UInt32(0)
    let read: (UInt32, UInt32) -> UInt32 = { offset, width in
      switch (offset, width) {
      case (20, 1): return status
      case (4, 4): return featureSelect == 0 ? UInt32(VirtioNinePDevice.mountTagFeature) : 3
      case (18, 2): return 1
      case (24, 2): return 8
      case (26, 2): return 0
      case (28, 2): return 0
      case (30, 2): return 2
      default: return 0
      }
    }
    var events: [String] = []
    var selected = UInt32.max
    var enabled = UInt32(0)
    var vector = UInt32(0xffff)
    var programmedSize = UInt32(0)
    let write: (UInt32, UInt32, UInt32) -> Void = { offset, width, value in
      events.append("write:\(offset)")
      switch (offset, width) {
      case (0, 4): featureSelect = value
      case (8, 4): driverSelect = value
      case (12, 4):
        if driverSelect == 0 { acceptedLow = value } else { acceptedHigh = value }
      case (20, 1): status = value
      case (22, 2): selected = value
      case (24, 2): programmedSize = value
      case (26, 2): vector = value
      case (28, 2): enabled = value
      default: break
      }
    }
    guard case .negotiated(let features) = VirtioNinePDevice.negotiatePci(
      read: read, write: write, resetTimedOut: { false })
    else { return XCTFail("virtio-9p PCI negotiation failed") }
    XCTAssertEqual(features, 0x3_0000_0000 | VirtioNinePDevice.mountTagFeature)
    XCTAssertEqual(
      UInt64(acceptedHigh) << 32 | UInt64(acceptedLow),
      0x3_0000_0000 | VirtioNinePDevice.mountTagFeature)

    // Replace the negotiation-time read closure with queue state that follows
    // the common-configuration selector. The device rejects no valid write;
    // invalid behavior is therefore visible in the returned queue state.
    var queueEvents: [String] = []
    let queueRead: (UInt32, UInt32) -> UInt32 = { offset, width in
      switch (offset, width) {
      case (20, 1): return status
      case (18, 2): return 1
      case (24, 2): return programmedSize == 0 ? 8 : programmedSize
      case (26, 2): return vector
      case (28, 2): return enabled
      case (30, 2): return 2
      default: return 0
      }
    }
    let queueWrite: (UInt32, UInt32, UInt32) -> Void = { offset, width, value in
      queueEvents.append("write:\(offset)")
      switch (offset, width) {
      case (22, 2): selected = value
      case (24, 2): programmedSize = value
      case (26, 2): vector = value
      case (28, 2): enabled = value
      default: break
      }
    }
    let memory = QueueMemory(
      count: 8, descriptors: 0x1000, available: 0x2000, used: 0x3000)
    guard case .offset(let doorbell) = VirtioNinePDevice.installPciQueue(
      memory: memory, transport: transport, read: queueRead, write: queueWrite, vector: 0)
    else { return XCTFail("virtio-9p PCI queue installation failed") }
    XCTAssertEqual(doorbell, transport.notify.offset + 8)
    XCTAssertEqual(selected, UInt32(VirtioNinePDevice.queueIndex))
    XCTAssertEqual(programmedSize, 8)
    XCTAssertEqual(vector, 0)
    XCTAssertEqual(enabled, 1)
    let vectorWrite = try XCTUnwrap(queueEvents.firstIndex(of: "write:26"))
    let enableWrite = try XCTUnwrap(queueEvents.firstIndex(of: "write:28"))
    XCTAssertLessThan(vectorWrite, enableWrite)
  }
}

final class VirtioNinePTransportTests: XCTestCase {
  private func echoModel() -> VirtioNinePModel {
    VirtioNinePModel { frame in frame }
  }

  private func frame(tag: UInt16 = 1, payloadBytes: Int = 13) throws -> [UInt8] {
    try NinePWire.frame(
      .tClunk, tag: tag, payload: [UInt8](repeating: 0x5a, count: payloadBytes))
  }

  /// The complete production client and volume stack crosses a real split
  /// ring. The device model sees only IOVAs and descriptor chains; plaintext
  /// host pointers never appear in device-visible queue memory.
  func testVolumeOperationsCrossVirtioQueue() throws {
    let server = FakeNinePServerTransport()
    server.linux = true
    let model = VirtioNinePModel(frameHandler: VirtioNinePModel.replyThroughFakeServer(server))
    let transport = try XCTUnwrap(model.makeTransport())
    let volume = try NinePVolume(
      client: NinePClient(transport: transport), user: Array("tarwin".utf8))

    let directory = try volume.create(parent: volume.root, name: Array("virtio".utf8), directory: true)
    let file = try volume.create(parent: directory, name: Array("file".utf8), directory: false)
    let payload = (0..<20_000).map { UInt8(truncatingIfNeeded: $0 * 11 + 7) }
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: payload), payload.count)
    XCTAssertEqual(try volume.read(file, offset: 512, count: 9_000), Array(payload[512..<9_512]))
    try volume.rename(
      parent: directory, name: Array("file".utf8), to: directory,
      newName: Array("renamed".utf8), mode: .replace)
    XCTAssertEqual(try volume.lookup(parent: directory, name: Array("renamed".utf8)), file)
    try volume.setXattr(file, name: Array("user.virtio".utf8), value: [1, 3, 9])
    XCTAssertEqual(try volume.getXattr(file, name: Array("user.virtio".utf8)), [1, 3, 9])
    XCTAssertNoThrow(try volume.sync())

    XCTAssertTrue(model.events.contains("notify"))
    XCTAssertTrue(model.events.contains { $0.hasPrefix("prepare-output:") })
    XCTAssertTrue(model.events.contains { $0.hasPrefix("complete-input:") })
    XCTAssertGreaterThan(server.framesSeen, 20)
  }

  /// DMA maintenance brackets publication and completion in order. The
  /// device never receives the whole request pin when a frame is shorter,
  /// while the writable reply pin is prepared as a whole before publication.
  func testDmaBoundaryOrderAndExactSpans() throws {
    let model = echoModel()
    let transport = try XCTUnwrap(model.makeTransport())
    let request = try frame(payloadBytes: 21)
    XCTAssertTrue(transport.writeAll(request))
    XCTAssertEqual(transport.readAll(4), Array(request.prefix(4)))
    XCTAssertEqual(transport.readAll(request.count - 4), Array(request.dropFirst(4)))

    let prepareOutput = try XCTUnwrap(model.events.firstIndex(of: "prepare-output:\(request.count)"))
    let prepareInput = try XCTUnwrap(model.events.firstIndex(of: "prepare-input:\(model.replyBytes)"))
    let notify = try XCTUnwrap(model.events.firstIndex(of: "notify"))
    let completeOutput = try XCTUnwrap(model.events.firstIndex(of: "complete-output:\(request.count)"))
    let completeInput = try XCTUnwrap(model.events.firstIndex {
      $0.hasPrefix("complete-input:\(model.replyBytes):\(request.count)")
    })
    XCTAssertLessThan(prepareOutput, prepareInput)
    XCTAssertLessThan(prepareInput, notify)
    XCTAssertLessThan(notify, completeOutput)
    XCTAssertLessThan(completeOutput, completeInput)
  }

  /// Virtio preserves frame boundaries. Leaving part of a reply unread is
  /// therefore not permission to begin another transaction on the same
  /// synchronous staging pins; the adapter fails closed rather than mixing
  /// two frames in one byte stream.
  func testUnreadReplyPreventsAnotherTransaction() throws {
    let model = echoModel()
    let transport = try XCTUnwrap(model.makeTransport())
    let request = try frame(payloadBytes: 31)
    XCTAssertTrue(transport.writeAll(request))
    XCTAssertEqual(transport.readAll(4), Array(request.prefix(4)))
    XCTAssertFalse(transport.writeAll(request))
    XCTAssertNil(transport.readAll(1))
  }

  /// A device completion shorter than the fixed frame header is queue
  /// damage. It cannot become an empty reply, a short read or a later
  /// resynchronisation point.
  func testShortCompletionBreaksTransport() throws {
    let model = echoModel()
    model.completionWrittenOverride = 4
    let transport = try XCTUnwrap(model.makeTransport())
    XCTAssertFalse(transport.writeAll(try frame()))
    XCTAssertNil(transport.readAll(1))
  }

  /// The virtio used length and the 9P length word describe the same reply
  /// frame. A device that disagrees is malformed even when both values are
  /// individually inside the writable pin.
  func testReplyLengthMismatchBreaksTransport() throws {
    let model = echoModel()
    model.corruptReplyLength = true
    let transport = try XCTUnwrap(model.makeTransport())
    XCTAssertFalse(transport.writeAll(try frame()))
    XCTAssertNil(transport.readAll(1))
  }

  /// A device that claims to have written beyond its writable grant is
  /// rejected by the split-ring ownership check before any bytes are copied.
  func testWritableOverrunBreaksTransport() throws {
    let model = echoModel()
    model.completionWrittenOverride = model.replyBytes + 1
    let transport = try XCTUnwrap(model.makeTransport())
    XCTAssertFalse(transport.writeAll(try frame()))
  }

  /// A missing completion reaches the composition-controlled wait boundary.
  /// When that boundary refuses further waiting the transport is terminal;
  /// it does not guess that the request failed or retry it.
  func testMissingCompletionIsTerminalAfterWaitPolicyRefuses() throws {
    let model = echoModel()
    model.dropCompletion = true
    let transport = try XCTUnwrap(model.makeTransport())
    XCTAssertFalse(transport.writeAll(try frame()))
    XCTAssertTrue(model.events.contains("wait"))
    XCTAssertFalse(transport.writeAll(try frame(tag: 2)))
  }

  /// Requests that are partial frames or whose length word disagrees with
  /// their byte count are never published to the device.
  func testMalformedRequestFrameIsNeverPublished() throws {
    let model = echoModel()
    let transport = try XCTUnwrap(model.makeTransport())
    XCTAssertFalse(transport.writeAll([1, 2, 3, 4, 5, 6]))
    let secondModel = echoModel()
    let second = try XCTUnwrap(secondModel.makeTransport())
    var frame = try frame()
    frame[0] ^= 1
    XCTAssertFalse(second.writeAll(frame))
    XCTAssertFalse(secondModel.events.contains("notify"))
  }

  /// Queue publication, waiting, DMA maintenance and reply copying all have
  /// fixed cost per transaction. The benchmark uses whole batches so one
  /// scheduling disturbance cannot dominate, and compares the best early and
  /// late windows rather than wall-clock throughput.
  func testRoundTripCostDoesNotGrowWithSessionHistory() throws {
    func nanoseconds() -> UInt64 {
      var time = timespec()
      clock_gettime(CLOCK_MONOTONIC, &time)
      return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
    }
    let model = echoModel()
    let transport = try XCTUnwrap(model.makeTransport())
    let request = try frame(payloadBytes: 101)
    var times: [UInt64] = []
    var start = nanoseconds()
    let iterations = 1_200
    let batch = 200
    for iteration in 0..<iterations {
      XCTAssertTrue(transport.writeAll(request))
      XCTAssertEqual(transport.readAll(4), Array(request.prefix(4)))
      XCTAssertEqual(transport.readAll(request.count - 4), Array(request.dropFirst(4)))
      if (iteration + 1) % batch == 0 {
        let end = nanoseconds()
        times.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(times.count, iterations / batch)
    let window = max(1, times.count / 3)
    let first = try XCTUnwrap(times.prefix(window).min())
    let last = try XCTUnwrap(times.suffix(window).min())
    if let final = times.last {
      print("virtio-9p round trip: \(Double(final) / Double(batch)) ns per operation in final batch")
    }
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "virtio-9p transaction cost grew from \(first) to \(last) ns per batch over \(iterations) operations")
  }
}
