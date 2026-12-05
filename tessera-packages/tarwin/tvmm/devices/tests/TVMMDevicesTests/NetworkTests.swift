import XCTest
@testable import TVMMDevices

private final class NetworkBackend: VirtioNetworkBackend, @unchecked Sendable {
  var packets: [(Int, VirtioNetworkTxPacket)] = []
  var frames: [(Int, [UInt8])] { packets.map { ($0.0, $0.1.frame) } }
  var attempts: [(Int, VirtioNetworkTxPacket)] = []
  var answers: [VirtioNetworkTransmitAnswer] = []
  var link: [Bool] = []
  func transmitNetworkPacket(_ packet: VirtioNetworkTxPacket, queuePair: Int)
    -> VirtioNetworkTransmitAnswer
  {
    attempts.append((queuePair, packet))
    let answer = answers.isEmpty ? .completed : answers.removeFirst()
    if answer == .completed { packets.append((queuePair, packet)) }
    return answer
  }
  func networkLinkStatusDidChange(up: Bool) { link.append(up) }
}

final class NetworkTests: XCTestCase {
  private func layout(driverArea: UInt64 = 0x2000, deviceArea: UInt64 = 0x3000) -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: 0x1000, driverArea: driverArea, deviceArea: deviceArea)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func descriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    flags: UInt16, next: UInt16 = 0
  ) throws {
    try memory.writeBytes(
      at: 0x1000 + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  private func device(
    pairs: Int = 2, mergeable: Bool = false,
    guestChecksum: Bool = true, guestTso4: Bool = false,
    guestTso6: Bool = false, guestEcn: Bool = false,
    hostTso4: Bool = false, hostTso6: Bool = false, hostEcn: Bool = false,
    guestHeaderLength: Bool = false, controlVLAN: Bool = true
  ) throws -> VirtioNetworkDevice {
    var device = VirtioNetworkDevice(
      mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: pairs, mtu: 1500)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    var accepted = VirtioFeature.version1 | VirtioNetworkFeature.checksum
      | VirtioNetworkFeature.mtu
      | VirtioNetworkFeature.mac | VirtioNetworkFeature.status
      | VirtioNetworkFeature.controlQueue | VirtioNetworkFeature.controlReceive
      | VirtioNetworkFeature.controlReceiveExtra
      | VirtioNetworkFeature.guestAnnounce | VirtioNetworkFeature.multiQueue
      | VirtioNetworkFeature.controlMACAddress
    if controlVLAN { accepted |= VirtioNetworkFeature.controlVLAN }
    if guestChecksum { accepted |= VirtioNetworkFeature.guestChecksum }
    if guestTso4 { accepted |= VirtioNetworkFeature.guestTso4 }
    if guestTso6 { accepted |= VirtioNetworkFeature.guestTso6 }
    if guestEcn { accepted |= VirtioNetworkFeature.guestEcn }
    if hostTso4 { accepted |= VirtioNetworkFeature.hostTso4 }
    if hostTso6 { accepted |= VirtioNetworkFeature.hostTso6 }
    if hostEcn { accepted |= VirtioNetworkFeature.hostEcn }
    if guestHeaderLength { accepted |= VirtioNetworkFeature.guestHeaderLength }
    if mergeable { accepted |= VirtioNetworkFeature.mergeableReceiveBuffers }
    try device.selectFeatures(accepted)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func publish(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, readable: [UInt8], writable: Int = 0
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: readable)
    if writable == 0 {
      try descriptor(memory, index: 0, address: 0x4000, length: UInt32(readable.count), flags: 0)
    } else {
      try descriptor(
        memory, index: 0, address: 0x4000, length: UInt32(readable.count), flags: 1, next: 1)
      try descriptor(memory, index: 1, address: 0x5000, length: UInt32(writable), flags: 2)
    }
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
  }

  private func frame() -> [UInt8] {
    [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x08, 0]
      + [UInt8](repeating: 0x55, count: 46)
  }

  private func checksumSum(_ bytes: ArraySlice<UInt8>) -> UInt32 {
    var sum: UInt64 = 0
    var index = bytes.startIndex
    while index + 1 < bytes.endIndex {
      sum += UInt64(bytes[index]) << 8 | UInt64(bytes[index + 1])
      index += 2
    }
    if index < bytes.endIndex { sum += UInt64(bytes[index]) << 8 }
    while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
    return UInt32(sum)
  }

  private func putNetwork16(_ bytes: inout [UInt8], _ at: Int, _ value: UInt16) {
    bytes[at] = UInt8(value >> 8)
    bytes[at + 1] = UInt8(truncatingIfNeeded: value)
  }

  private func transportChecksumValid(_ frame: [UInt8]) -> Bool {
    let internet = Int(frame[14] & 15) * 4
    let transport = 14 + internet
    let length = frame.count - transport
    var sum = UInt64(checksumSum(frame[26..<34]))
    sum += UInt64(6) + UInt64(length)
    sum += UInt64(checksumSum(frame[transport...]))
    while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
    return sum == 0xffff
  }

  private func receiveBuffer(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout,
    index: Int, address: UInt64, length: UInt32
  ) throws {
    try descriptor(memory, index: index, address: address, length: length, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(index), value: UInt16(index))
    try memory.writeUInt16(at: layout.availableIndexAddress, value: UInt16(index + 1))
  }

  /// A legal Ethernet/IPv4/TCP large receive packet. Its TCP checksum field has
  /// only the pseudo-header sum, as virtio receive offload defines.
  private func largeTcpPacket(
    payloadBytes: Int = 250, segmentSize: UInt16 = 100, ecn: Bool = false
  ) -> VirtioNetworkRxPacket {
    var frame: [UInt8] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x08, 0x00]
    let total = 20 + 20 + payloadBytes
    frame += [0x45, ecn ? 2 : 0]
    frame += [UInt8(total >> 8), UInt8(truncatingIfNeeded: total)]
    frame += [0x12, 0x34, 0, 0, 64, 6, 0, 0]
    frame += [10, 0, 2, 2, 10, 0, 2, 15]
    frame += [0x30, 0x39, 0x00, 0x50]
    frame += [0x01, 0x02, 0x03, 0x04, 0, 0, 0, 0]
    frame += [0x50, 0x18, 0x20, 0x00, 0, 0, 0, 0]
    putNetwork16(&frame, 24, ~UInt16(checksumSum(frame[14..<34]) & 0xffff))
    frame += (0..<payloadBytes).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }

    // Fold the pseudo-header sum into the field without complementing it.
    var pseudo = UInt64(10 << 8 | 0) + UInt64(2 << 8 | 2)
    pseudo += UInt64(10 << 8 | 0) + UInt64(2 << 8 | 15)
    pseudo += UInt64(6) + UInt64(20 + payloadBytes)
    while pseudo > 0xffff { pseudo = (pseudo & 0xffff) + (pseudo >> 16) }
    putNetwork16(&frame, 34 + 16, UInt16(pseudo))
    return VirtioNetworkRxPacket(
      frame: frame, checksumStart: 34, checksumOffset: 16,
      headerLength: 54, segmentSize: segmentSize)
  }

  /// Ethernet/IPv6/TCP with one eight-byte destination-options header. The
  /// payload length is the ordinary unsegmented length; the device must use
  /// the segmentation metadata rather than trusting or rejecting that field.
  private func tcp6Frame(payloadBytes: Int = 250) -> [UInt8] {
    var frame: [UInt8] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x86, 0xdd]
    let payload = 8 + 20 + payloadBytes
    frame += [0x60, 0, 0, 0, UInt8(payload >> 8), UInt8(truncatingIfNeeded: payload), 60, 64]
    frame += (0..<16).map { UInt8(truncatingIfNeeded: 0x20 + $0) }
    frame += (0..<16).map { UInt8(truncatingIfNeeded: 0x50 + $0) }
    frame += [6, 0, 0, 0, 0, 0, 0, 0]
    frame += [0x30, 0x39, 0x00, 0x50]
    frame += [0x01, 0x02, 0x03, 0x04, 0, 0, 0, 0]
    frame += [0x50, 0x18, 0x20, 0x00, 0, 0, 0, 0]
    frame += (0..<payloadBytes).map { UInt8(truncatingIfNeeded: $0 * 19 + 7) }
    return frame
  }

  /// A legal Ethernet/IPv6/TCP large receive packet with one eight-byte
  /// destination-options header. Its TCP checksum field has only the
  /// pseudo-header sum, as virtio receive offload defines.
  private func largeTcp6Packet(
    payloadBytes: Int = 250, segmentSize: UInt16 = 100, ecn: Bool = false
  ) -> VirtioNetworkRxPacket {
    var frame = tcp6Frame(payloadBytes: payloadBytes)
    // The traffic class low bits sit in the high nibble of the second byte:
    // ECT(0) is traffic class 2, which is bit pattern 0010 in that nibble.
    if ecn { frame[15] = (frame[15] & 0x0f) | 0x20 }
    // Network at 14, fixed header 40, extension header 8: transport at 62,
    // header bytes through the 20-byte TCP header make 82.
    var pseudo = UInt64(checksumSum(frame[22..<54]))
    pseudo += UInt64(6) + UInt64(20 + payloadBytes)
    while pseudo > 0xffff { pseudo = (pseudo & 0xffff) + (pseudo >> 16) }
    putNetwork16(&frame, 62 + 16, UInt16(pseudo))
    return VirtioNetworkRxPacket(
      frame: frame, checksumStart: 62, checksumOffset: 16,
      headerLength: 82, segmentSize: segmentSize)
  }

  private func tcp6ChecksumValid(_ frame: [UInt8]) -> Bool {
    // Walk the fixed header and extension headers exactly as the device does.
    var next = frame[14 + 6]
    var cursor = 14 + 40
    while next == 0 || next == 43 || next == 51 || next == 60 || next == 135 || next == 139 || next == 140 {
      let length = next == 51
        ? (Int(frame[cursor + 1]) + 2) * 4
        : (Int(frame[cursor + 1]) + 1) * 8
      next = frame[cursor]
      cursor += length
    }
    guard next == 6 else { return false }
    var sum = UInt64(checksumSum(frame[22..<54]))
    sum += UInt64(6) + UInt64(frame.count - cursor)
    sum += UInt64(checksumSum(frame[cursor...]))
    while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
    return sum == 0xffff
  }

  private func transmitHeader(
    flags: UInt8 = 1, gso: UInt8, headerLength: UInt16,
    segmentSize: UInt16, checksumStart: UInt16, checksumOffset: UInt16 = 16
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 12)
    bytes[0] = flags
    bytes[1] = gso
    bytes[2] = UInt8(truncatingIfNeeded: headerLength)
    bytes[3] = UInt8(headerLength >> 8)
    bytes[4] = UInt8(truncatingIfNeeded: segmentSize)
    bytes[5] = UInt8(segmentSize >> 8)
    bytes[6] = UInt8(truncatingIfNeeded: checksumStart)
    bytes[7] = UInt8(checksumStart >> 8)
    bytes[8] = UInt8(truncatingIfNeeded: checksumOffset)
    bytes[9] = UInt8(checksumOffset >> 8)
    return bytes
  }

  func testTransmitConsumesFrameAndCompletesChecksum() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device()
    var frame = frame()
    // Pretend the transport checksum field is ten bytes after offset 14.
    frame += [0, 0]
    var header = [UInt8](repeating: 0, count: 12)
    header[0] = 1
    header[6] = 14; header[8] = 10
    try publish(memory, layout: layout, readable: header + frame)
    _ = try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(backend.frames.count, 1)
    XCTAssertEqual(backend.frames[0].0, 0)
    XCTAssertNotEqual(backend.frames[0].1[24...25], ArraySlice([0, 0]))
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
  }

  func testTransmitWaitRetainsExactPacketAheadOfYoungerWork() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device()
    let firstFrame = frame()
    var secondFrame = frame()
    secondFrame[14] = 0xa5
    let header = [UInt8](repeating: 0, count: 12)
    let first = header + firstFrame
    let second = header + secondFrame
    try memory.writeBytes(at: 0x4000, bytes: first)
    try memory.writeBytes(at: 0x4100, bytes: second)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(first.count), flags: 0)
    try descriptor(memory, index: 1, address: 0x4100, length: UInt32(second.count), flags: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 1)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)

    backend.answers = [.wait]
    let initial = try device.processTransmit(
      queuePair: 0, layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(initial, .waiting)
    XCTAssertEqual(backend.attempts.count, 1)
    XCTAssertTrue(backend.packets.isEmpty)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    // Even if the driver wrongly mutates the still-uncompleted memory, the
    // retry is the exact packet snapshot the link already refused.
    try memory.writeBytes(
      at: 0x4000 + 12, bytes: [UInt8](repeating: 0xff, count: firstFrame.count))
    let retried = try device.processTransmit(
      queuePair: 0, layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(retried, .completed(interrupt: true))
    XCTAssertEqual(backend.attempts.count, 2)
    XCTAssertEqual(backend.attempts[0].1, backend.attempts[1].1)
    XCTAssertEqual(backend.packets.count, 1)
    XCTAssertEqual(backend.packets[0].1.frame, firstFrame)

    // Only after the retained head completes may the younger chain move.
    let younger = try device.processTransmit(
      queuePair: 0, layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(younger, .completed(interrupt: true))
    XCTAssertEqual(backend.frames.map { $0.1 }, [firstFrame, secondFrame])
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 2)
  }

  func testTransmitResetCancelsRetainedHostWait() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device()
    try publish(memory, layout: layout, readable: [UInt8](repeating: 0, count: 12) + frame())
    backend.answers = [.wait]

    let initial = try device.processTransmit(
      queuePair: 0, layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(initial, .waiting)
    try device.writeStatus(0)

    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
    XCTAssertEqual(backend.attempts.count, 1)
    XCTAssertTrue(backend.packets.isEmpty)
    XCTAssertEqual(device.transmitQueues[0].nextAvailableIndex, 0)
  }

  func testMalformedTransmitBreaksQueueUntilReset() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device()
    try publish(memory, layout: layout, readable: [UInt8](repeating: 0, count: 12), writable: 1)

    XCTAssertThrowsError(
      try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioNetworkError, .transmitContainsWritableBuffer)
    }
    XCTAssertTrue(device.transmitQueues[0].broken)
    XCTAssertThrowsError(
      try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? SplitVirtqueueError, .descriptorLoop)
    }
    try device.writeStatus(0)
    XCTAssertFalse(device.transmitQueues[0].broken)
  }

  func testHostTso4PublishesWholeSuperframeAndParsedHeaderLength() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device(hostTso4: true)
    let frame = largeTcpPacket(payloadBytes: 250).frame
    // The supplied hdr_len is only a hint without GUEST_HDRLEN. The device
    // parses Ethernet/IPv4/TCP itself and publishes the exact 54 bytes.
    let header = transmitHeader(
      gso: 1, headerLength: 40, segmentSize: 100, checksumStart: 34)
    try publish(memory, layout: layout, readable: header + frame)

    _ = try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)

    let packet = try XCTUnwrap(backend.packets.first?.1)
    XCTAssertEqual(packet.frame, frame)
    XCTAssertEqual(packet.gsoType, 1)
    XCTAssertEqual(packet.headerLength, 54)
    XCTAssertEqual(packet.segmentSize, 100)
    XCTAssertEqual(packet.checksumStart, 34)
    XCTAssertEqual(packet.checksumOffset, 16)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
  }

  func testGuestHeaderLengthFeatureMakesHintContractual() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device(hostTso4: true, guestHeaderLength: true)
    let frame = largeTcpPacket(payloadBytes: 250).frame
    let header = transmitHeader(
      gso: 1, headerLength: 40, segmentSize: 100, checksumStart: 34)
    try publish(memory, layout: layout, readable: header + frame)

    XCTAssertThrowsError(
      try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioNetworkError, .transmitFrameMalformed)
    }
    XCTAssertTrue(backend.packets.isEmpty)
  }

  func testHostTso6WalksIPv6ExtensionsAndPublishesEcn() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device(hostTso6: true, hostEcn: true)
    let frame = tcp6Frame(payloadBytes: 250)
    // Ethernet 14 + IPv6 40 + destination options 8 + TCP 20 = 82.
    let header = transmitHeader(
      gso: 0x84, headerLength: 82, segmentSize: 120, checksumStart: 62)
    try publish(memory, layout: layout, readable: header + frame)

    _ = try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)

    let packet = try XCTUnwrap(backend.packets.first?.1)
    XCTAssertEqual(packet.gsoType, 0x84)
    XCTAssertEqual(packet.headerLength, 82)
    XCTAssertEqual(packet.segmentSize, 120)
    XCTAssertEqual(packet.checksumStart, 62)
  }

  func testTransmitGsoRejectsUnnegotiatedFamilyAndEcn() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device(hostTso4: true)
    let frame = tcp6Frame(payloadBytes: 250)
    let header = transmitHeader(
      gso: 4, headerLength: 82, segmentSize: 120, checksumStart: 62)
    try publish(memory, layout: layout, readable: header + frame)

    XCTAssertThrowsError(
      try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioNetworkError, .transmitGsoUnsupported)
    }
    XCTAssertTrue(backend.packets.isEmpty)
  }

  func testHostSegmentationFeatureDependenciesAreEnforced() throws {
    var device = VirtioNetworkDevice(mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: 1, mtu: 1500)
    XCTAssertThrowsError(
      try device.selectFeatures(VirtioFeature.version1 | VirtioNetworkFeature.hostTso4))
    XCTAssertThrowsError(
      try device.selectFeatures(
        VirtioFeature.version1 | VirtioNetworkFeature.checksum | VirtioNetworkFeature.hostEcn))
  }

  func testReceiveWritesModernHeaderPacketAndDataValidFlag() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let frame = frame()
    device.enqueueReceive(VirtioNetworkRxPacket(frame: frame, checksumValid: true), queuePair: 0)
    try descriptor(memory, index: 0, address: 0x5000, length: 1600, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))
    let written = try memory.readBytes(at: 0x5000, count: 12 + frame.count)
    XCTAssertEqual(Array(written[0..<12])[0], 2)
    XCTAssertEqual(Array(written[0..<12])[10], 1)
    XCTAssertEqual(Array(written.dropFirst(12)), frame)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), UInt32(12 + frame.count))
  }

  func testReceiveWithoutMergeableBuffersUsesOneScatteredBuffer() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let frame = frame()
    device.enqueueReceive(VirtioNetworkRxPacket(frame: frame), queuePair: 0)
    try descriptor(memory, index: 0, address: 0x5000, length: 20, flags: 3, next: 1)
    try descriptor(memory, index: 1, address: 0x6000, length: 1600, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let first = try memory.readBytes(at: 0x5000, count: 20)
    let rest = try memory.readBytes(at: 0x6000, count: 12 + frame.count - 20)
    let written = first + rest
    XCTAssertEqual(Array(written[0..<12])[10], 1)
    XCTAssertEqual(Array(written.dropFirst(12)), frame)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), UInt32(12 + frame.count))
  }

  func testMergeableReceiveHoldsPartialBuffersThenPublishesOneAtomicPacket() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device(mergeable: true)
    let frame = frame()
    device.enqueueReceive(VirtioNetworkRxPacket(frame: frame, checksumValid: true), queuePair: 0)
    try descriptor(memory, index: 0, address: 0x5000, length: 24, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    XCTAssertNil(try device.processReceive(queuePair: 0, layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    try descriptor(memory, index: 1, address: 0x6000, length: 32, flags: 2)
    try descriptor(memory, index: 2, address: 0x7000, length: 24, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 1)
    try memory.writeUInt16(at: layout.availableRingAddress(2), value: 2)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 3)
    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let first = try memory.readBytes(at: 0x5000, count: 24)
    let second = try memory.readBytes(at: 0x6000, count: 32)
    let third = try memory.readBytes(at: 0x7000, count: 16)
    XCTAssertEqual(Array(first[0..<12])[0], 2)
    XCTAssertEqual(Array(first[0..<12])[10], 3)
    XCTAssertEqual(Array(first[0..<12])[11], 0)
    XCTAssertEqual(Array(first.dropFirst(12)) + second + third, frame)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 3)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 24)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(1) + 4), 32)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(2) + 4), 16)
  }

  func testGuestTso4RequiresGuestChecksumNegotiation() throws {
    var device = VirtioNetworkDevice(mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: 1, mtu: 1500)
    XCTAssertThrowsError(
      try device.selectFeatures(VirtioFeature.version1 | VirtioNetworkFeature.guestTso4))
  }

  func testReceiveLargeTcpPacketUsesNegotiatedTsoHeader() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device(guestTso4: true)
    let packet = largeTcpPacket()
    device.enqueueReceive(packet, queuePair: 0)
    try receiveBuffer(memory, layout: layout, index: 0, address: 0x5000, length: 1600)

    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let written = try memory.readBytes(at: 0x5000, count: 12 + packet.frame.count)
    XCTAssertEqual(Array(written[0..<2]), [1, 1])
    XCTAssertEqual(le16(written[2..<4]), 54)
    XCTAssertEqual(le16(written[4..<6]), 100)
    XCTAssertEqual(le16(written[6..<8]), 34)
    XCTAssertEqual(le16(written[8..<10]), 16)
    XCTAssertEqual(le16(written[10..<12]), 1)
    XCTAssertEqual(Array(written.dropFirst(12)), packet.frame)
  }

  func testLargeTcpPacketDividesIntoChecksummedFramesWithoutGuestTso() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let packet = largeTcpPacket()
    device.enqueueReceive(packet, queuePair: 0)

    var segments: [[UInt8]] = []
    for index in 0..<3 {
      try receiveBuffer(
        memory, layout: layout, index: index,
        address: 0x5000 + UInt64(index) * 0x800, length: 1600)
      _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))
      let count = Int(try memory.readUInt32(at: layout.usedRingAddress(index) + 4))
      let written = try memory.readBytes(at: 0x5000 + UInt64(index) * 0x800, count: count)
      XCTAssertEqual(written[0], 0)
      XCTAssertEqual(written[1], 0)
      segments.append(Array(written.dropFirst(12)))
    }

    XCTAssertEqual(segments.map(\.count), [154, 154, 104])
    XCTAssertEqual(segments.map { Array($0[54...]) }.flatMap { $0 }, Array(packet.frame[54...]))
    XCTAssertTrue(segments.allSatisfy(transportChecksumValid))
    let sequences = segments.map {
      UInt32($0[38]) << 24 | UInt32($0[39]) << 16 | UInt32($0[40]) << 8 | UInt32($0[41])
    }
    XCTAssertEqual(sequences, [0x0102_0304, 0x0102_0368, 0x0102_03cc])
  }

  func testPartialChecksumIsCompletedWhenGuestDidNotTakeChecksumOffload() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device(guestChecksum: false)
    var packet = largeTcpPacket(payloadBytes: 40, segmentSize: 100)
    packet.segmentSize = 0
    device.enqueueReceive(packet, queuePair: 0)
    try receiveBuffer(memory, layout: layout, index: 0, address: 0x5000, length: 1600)

    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let written = try memory.readBytes(at: 0x5000, count: 12 + packet.frame.count)
    XCTAssertEqual(written[0], 0)
    XCTAssertTrue(transportChecksumValid(Array(written.dropFirst(12))))
  }

  func testControlEnablesSecondQueuePairAndMacFilterDropsOtherUnicast() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    try publish(memory, layout: layout, readable: [4, 0] + bytesLE16(2), writable: 1)
    _ = try XCTUnwrap(device.processControl(layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), 0)
    XCTAssertEqual(device.activeQueuePairs, 2)

    var foreign = frame(); foreign[0] = 9
    device.enqueueReceive(VirtioNetworkRxPacket(frame: foreign), queuePair: 1)
    XCTAssertNil(try device.processReceive(queuePair: 1, layout: layout, memory: memory))
    device.enqueueReceive(VirtioNetworkRxPacket(frame: frame()), queuePair: 1)
    try descriptor(memory, index: 0, address: 0x5000, length: 1600, flags: 2)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    XCTAssertNotNil(try device.processReceive(queuePair: 1, layout: layout, memory: memory))
  }

  func testControlRejectsInvalidCommandWithErrorAck() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device()
    try publish(memory, layout: layout, readable: [99, 1], writable: 1)
    _ = try XCTUnwrap(device.processControl(layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), 1)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 1)
  }

  func testAnnounceSetAndAcknowledgeClearConfigurationStatus() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device()
    device.requestAnnounce()
    XCTAssertEqual(le16(Array(device.configurationBytes()[6..<8])[...]), 3)
    try publish(memory, layout: layout, readable: [3, 0], writable: 1)
    _ = try XCTUnwrap(device.processControl(layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), 0)
    XCTAssertEqual(le16(Array(device.configurationBytes()[6..<8])[...]), 1)
  }

  func testGuestTso6AndEcnRequireTheirDependencies() throws {
    var device = VirtioNetworkDevice(mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: 1, mtu: 1500)
    XCTAssertThrowsError(
      try device.selectFeatures(VirtioFeature.version1 | VirtioNetworkFeature.guestTso6))
    XCTAssertThrowsError(
      try device.selectFeatures(
        VirtioFeature.version1 | VirtioNetworkFeature.guestChecksum
          | VirtioNetworkFeature.guestEcn))
    // ECN rides with either TSO family.
    XCTAssertNoThrow(
      try device.selectFeatures(
        VirtioFeature.version1 | VirtioNetworkFeature.guestChecksum
          | VirtioNetworkFeature.guestTso6 | VirtioNetworkFeature.guestEcn))
  }

  func testReceiveLargeTcp6PacketUsesNegotiatedTso6Header() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device(guestTso6: true)
    let packet = largeTcp6Packet()
    device.enqueueReceive(packet, queuePair: 0)
    try receiveBuffer(memory, layout: layout, index: 0, address: 0x5000, length: 1600)

    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let written = try memory.readBytes(at: 0x5000, count: 12 + packet.frame.count)
    XCTAssertEqual(Array(written[0..<2]), [1, 4])
    XCTAssertEqual(le16(written[2..<4]), 82)
    XCTAssertEqual(le16(written[4..<6]), 100)
    XCTAssertEqual(le16(written[6..<8]), 62)
    XCTAssertEqual(le16(written[8..<10]), 16)
    XCTAssertEqual(le16(written[10..<12]), 1)
    XCTAssertEqual(Array(written.dropFirst(12)), packet.frame)
  }

  func testTcp6DividesIntoChecksummedFramesWithoutGuestTso6() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let packet = largeTcp6Packet()
    device.enqueueReceive(packet, queuePair: 0)

    var segments: [[UInt8]] = []
    for index in 0..<3 {
      try receiveBuffer(
        memory, layout: layout, index: index,
        address: 0x5000 + UInt64(index) * 0x800, length: 1600)
      _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))
      let count = Int(try memory.readUInt32(at: layout.usedRingAddress(index) + 4))
      let written = try memory.readBytes(at: 0x5000 + UInt64(index) * 0x800, count: count)
      XCTAssertEqual(written[0], 0)
      XCTAssertEqual(written[1], 0)
      segments.append(Array(written.dropFirst(12)))
    }

    // Headers are 82 bytes through the extension header walk; payloads are
    // 100, 100 and 50 in sequence order.
    XCTAssertEqual(segments.map(\.count), [182, 182, 132])
    XCTAssertEqual(segments.map { Array($0[82...]) }.flatMap { $0 }, Array(packet.frame[82...]))
    XCTAssertTrue(segments.allSatisfy(tcp6ChecksumValid))
    // Each segment's payload length counts the extension header with its TCP
    // bytes: 8 + 20 + segment payload.
    XCTAssertEqual(segments.map { Int($0[18]) << 8 | Int($0[19]) }, [128, 128, 78])
    let sequences = segments.map {
      UInt32($0[66]) << 24 | UInt32($0[67]) << 16 | UInt32($0[68]) << 8 | UInt32($0[69])
    }
    XCTAssertEqual(sequences, [0x0102_0304, 0x0102_0368, 0x0102_03cc])
    // FIN and PSH belong to the last segment alone.
    XCTAssertEqual(segments.map { $0[75] & 0x09 }, [0, 0, 0x08])
    // IPv6 has no header checksum and no identification to rewrite: the fixed
    // header is the prototype's own apart from the payload length.
    for segment in segments {
      XCTAssertEqual(Array(segment[20..<62]), Array(packet.frame[20..<62]))
    }
  }

  func testReceiveEcnLargePacketPublishesEcnBitOnlyWhenNegotiated() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device(guestTso4: true, guestEcn: true)
    let packet = largeTcpPacket(ecn: true)
    device.enqueueReceive(packet, queuePair: 0)
    try receiveBuffer(memory, layout: layout, index: 0, address: 0x5000, length: 1600)

    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let written = try memory.readBytes(at: 0x5000, count: 12)
    XCTAssertEqual(Array(written[0..<2]), [1, 0x81])
  }

  func testEcnLargePacketSegmentsWhenGuestDidNotNegotiateEcn() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device(guestTso4: true)
    let packet = largeTcpPacket(ecn: true)
    device.enqueueReceive(packet, queuePair: 0)
    try receiveBuffer(memory, layout: layout, index: 0, address: 0x5000, length: 1600)

    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    // The device segmented the packet itself: the first wire frame is one
    // segment with a clear GSO type rather than the whole superframe.
    let count = Int(try memory.readUInt32(at: layout.usedRingAddress(0) + 4))
    let written = try memory.readBytes(at: 0x5000, count: count)
    XCTAssertEqual(written[1], 0)
    XCTAssertEqual(count, 12 + 154)
    // Every segment header keeps the prototype's ECN marks exactly.
    XCTAssertEqual(written[12 + 15] & 3, 2)
    XCTAssertTrue(transportChecksumValid(Array(written.dropFirst(12))))
  }

  func testVlanTaggedLargeTcpPacketSegmentsWithTagsIntact() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    // Without the VLAN control the tag is no filter input: the frame is
    // for the device's own address and the parser walks the tag.
    var device = try device(controlVLAN: false)
    var packet = largeTcpPacket()
    // Retag the prototype with one 802.1Q header: the network header moves
    // four bytes and every derived offset moves with it.
    var frame = Array(packet.frame[0..<12])
    frame += [0x81, 0x00, 0x00, 100, 0x08, 0x00]
    frame += packet.frame[14...]
    // The moved header no longer has a valid IPv4 header checksum; recompute it.
    frame[28] = 0
    frame[29] = 0
    putNetwork16(&frame, 28, ~UInt16(checksumSum(frame[18..<38]) & 0xffff))
    packet.frame = frame
    packet.checksumStart = 38
    packet.headerLength = 58
    device.enqueueReceive(packet, queuePair: 0)

    var segments: [[UInt8]] = []
    for index in 0..<3 {
      try receiveBuffer(
        memory, layout: layout, index: index,
        address: 0x5000 + UInt64(index) * 0x800, length: 1600)
      _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))
      let count = Int(try memory.readUInt32(at: layout.usedRingAddress(index) + 4))
      segments.append(
        Array(try memory.readBytes(at: 0x5000 + UInt64(index) * 0x800, count: count).dropFirst(12)))
    }

    XCTAssertEqual(segments.map(\.count), [158, 158, 108])
    for segment in segments {
      XCTAssertEqual(Array(segment[12..<18]), [0x81, 0x00, 0x00, 100, 0x08, 0x00])
    }
  }
}
