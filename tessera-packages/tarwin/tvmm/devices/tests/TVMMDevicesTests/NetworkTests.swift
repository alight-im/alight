import XCTest
@testable import TVMMDevices

private final class NetworkBackend: VirtioNetworkBackend, @unchecked Sendable {
  var packets: [(Int, VirtioNetworkTxPacket)] = []
  var frames: [(Int, [UInt8])] { packets.map { ($0.0, $0.1.frame) } }
  var link: [Bool] = []
  func transmitNetworkPacket(_ packet: VirtioNetworkTxPacket, queuePair: Int) {
    packets.append((queuePair, packet))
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
    hostTso4: Bool = false, hostTso6: Bool = false, hostEcn: Bool = false,
    guestHeaderLength: Bool = false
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
      | VirtioNetworkFeature.controlVLAN | VirtioNetworkFeature.controlReceiveExtra
      | VirtioNetworkFeature.guestAnnounce | VirtioNetworkFeature.multiQueue
      | VirtioNetworkFeature.controlMACAddress
    if guestChecksum { accepted |= VirtioNetworkFeature.guestChecksum }
    if guestTso4 { accepted |= VirtioNetworkFeature.guestTso4 }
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
  private func largeTcpPacket(payloadBytes: Int = 250, segmentSize: UInt16 = 100)
    -> VirtioNetworkRxPacket
  {
    var frame: [UInt8] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x08, 0x00]
    let total = 20 + 20 + payloadBytes
    frame += [0x45, 0]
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
    _ = try XCTUnwrap(device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.frames.count, 1)
    XCTAssertEqual(backend.frames[0].0, 0)
    XCTAssertNotEqual(backend.frames[0].1[24...25], ArraySlice([0, 0]))
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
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

    _ = try XCTUnwrap(
      device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend))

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

    _ = try XCTUnwrap(
      device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend))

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
}
