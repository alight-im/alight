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

private final class PackedNetworkQueue {
  let memory: ByteMemory
  let layout: PackedVirtqueueLayout
  private var nextIndex = 0
  private var wrap = true

  init(
    memory: ByteMemory, queueSize: Int = 8, descriptorRing: UInt64,
    driverArea: UInt64, deviceArea: UInt64
  ) {
    self.memory = memory
    guard let layout = PackedVirtqueueLayout(
      queueSize: queueSize, descriptorRing: descriptorRing,
      driverArea: driverArea, deviceArea: deviceArea)
    else { fatalError("test layout is architectural") }
    self.layout = layout
  }

  private func writeDescriptor(
    index: Int, address: UInt64, length: Int, id: UInt16, flags: UInt16
  ) throws {
    try memory.writeBytes(
      at: layout.descriptorAddress(index),
      bytes: bytesLE64(address) + bytesLE32(UInt32(length))
        + bytesLE16(id) + bytesLE16(flags))
  }

  private func advance(_ count: Int) {
    for _ in 0..<count {
      nextIndex += 1
      if nextIndex == layout.queueSize {
        nextIndex = 0
        wrap.toggle()
      }
    }
  }

  @discardableResult
  func publish(
    readable: [UInt8] = [], writable: Int = 0,
    readableAddress: UInt64 = 0x4000, writableAddress: UInt64 = 0x5000
  ) throws -> (index: Int, wrap: Bool, id: UInt16) {
    if !readable.isEmpty { try memory.writeBytes(at: readableAddress, bytes: readable) }
    let start = nextIndex
    let startWrap = wrap
    let polarity = startWrap
      ? VirtioPackedDescriptorFlag.available : VirtioPackedDescriptorFlag.used
    let id = UInt16(0x40 + start)
    if writable == 0 || readable.isEmpty {
      let address = readable.isEmpty ? writableAddress : readableAddress
      let length = readable.isEmpty ? writable : readable.count
      let flags = polarity | (readable.isEmpty ? VirtioPackedDescriptorFlag.write : 0)
      try writeDescriptor(
        index: start, address: address, length: length, id: id, flags: flags)
      advance(1)
    } else {
      try writeDescriptor(
        index: start, address: readableAddress, length: readable.count,
        id: 0, flags: polarity | VirtioPackedDescriptorFlag.next)
      try writeDescriptor(
        index: start + 1, address: writableAddress, length: writable,
        id: id, flags: polarity | VirtioPackedDescriptorFlag.write)
      advance(2)
    }
    return (index: start, wrap: startWrap, id: id)
  }
}

final class NetworkTests: XCTestCase {
  private func layout(
    driverArea: UInt64 = 0x2000, deviceArea: UInt64 = 0x3000,
    descriptorTable: UInt64 = 0x1000
  ) -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: descriptorTable,
      driverArea: driverArea, deviceArea: deviceArea)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func descriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    flags: UInt16, next: UInt16 = 0, table: UInt64 = 0x1000
  ) throws {
    try memory.writeBytes(
      at: table + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  private func device(
    pairs: Int = 2, mergeable: Bool = false,
    guestChecksum: Bool = true, guestTso4: Bool = false,
    guestTso6: Bool = false, guestEcn: Bool = false,
    hostTso4: Bool = false, hostTso6: Bool = false, hostEcn: Bool = false,
    guestUso4: Bool = false, guestUso6: Bool = false, hostUso: Bool = false,
    guestHeaderLength: Bool = false, controlVLAN: Bool = true,
    multiQueue: Bool = true, rss: Bool = false, hashReport: Bool = false,
    controlGuestOffloads: Bool = false, notificationCoalescing: Bool = false,
    virtqueueNotificationCoalescing: Bool = false, ringEventIndex: Bool = false,
    packed: Bool = false
  ) throws -> VirtioNetworkDevice {
    var commonFeatures = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
    if packed { commonFeatures |= VirtioFeature.ringPacked }
    var device = VirtioNetworkDevice(
      mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: pairs, mtu: 1500,
      commonFeatures: commonFeatures)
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
    if guestUso4 { accepted |= VirtioNetworkFeature.guestUso4 }
    if guestUso6 { accepted |= VirtioNetworkFeature.guestUso6 }
    if hostUso { accepted |= VirtioNetworkFeature.hostUso }
    if guestHeaderLength { accepted |= VirtioNetworkFeature.guestHeaderLength }
    if mergeable { accepted |= VirtioNetworkFeature.mergeableReceiveBuffers }
    if !multiQueue { accepted &= ~VirtioNetworkFeature.multiQueue }
    if rss { accepted |= VirtioNetworkFeature.rss }
    if hashReport { accepted |= VirtioNetworkFeature.hashReport }
    if controlGuestOffloads { accepted |= VirtioNetworkFeature.controlGuestOffloads }
    if notificationCoalescing { accepted |= VirtioNetworkFeature.notificationCoalescing }
    if virtqueueNotificationCoalescing {
      accepted |= VirtioNetworkFeature.virtqueueNotificationCoalescing
    }
    if ringEventIndex { accepted |= VirtioFeature.ringEventIndex }
    if packed { accepted |= VirtioFeature.ringPacked }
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
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, readable: [UInt8],
    writable: Int = 0, slot: Int = 0
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: readable)
    if writable == 0 {
      try descriptor(
        memory, index: 0, address: 0x4000, length: UInt32(readable.count), flags: 0,
        table: layout.descriptorTable)
    } else {
      try descriptor(
        memory, index: 0, address: 0x4000, length: UInt32(readable.count), flags: 1, next: 1,
        table: layout.descriptorTable)
      try descriptor(
        memory, index: 1, address: 0x5000, length: UInt32(writable), flags: 2,
        table: layout.descriptorTable)
    }
    try memory.writeUInt16(at: layout.availableRingAddress(slot), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: UInt16(slot + 1))
  }

  private func frame() -> [UInt8] {
    [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x08, 0]
      + [UInt8](repeating: 0x55, count: 46)
  }

  private var rssVectorKey: [UInt8] {
    [
      0x6d, 0x5a, 0x56, 0xda, 0x25, 0x5b, 0x0e, 0xc2,
      0x41, 0x67, 0x25, 0x3d, 0x43, 0xa3, 0x8f, 0xb0,
      0xd0, 0xca, 0x2b, 0xcb, 0xae, 0x7b, 0x30, 0xb4,
      0x77, 0xcb, 0x2d, 0xa3, 0x80, 0x30, 0xf2, 0x0c,
      0x6a, 0x42, 0xb7, 0x3b, 0xbe, 0xac, 0x01, 0xfa,
    ]
  }

  /// The IPv4/TCP frame of the first Intel 82599 RSS verification vector,
  /// carried as an Ethernet frame to this device's station address.
  private func rssVectorFrame(mark: UInt8 = 0) -> [UInt8] {
    var frame: [UInt8] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x08, 0x00]
    frame += [0x45, 0, 0, 48, 0, 0, 0, 0, 64, 6, 0, 0]
    frame += [66, 9, 149, 187, 161, 142, 100, 80]
    frame += [UInt8(2794 >> 8), UInt8(2794 & 255), UInt8(1766 >> 8), UInt8(1766 & 255)]
    frame += [UInt8](repeating: 0, count: 8)
    frame += [0x50, 0x10, 0x20, 0, 0, 0, 0, 0]
    frame += [UInt8](repeating: mark, count: 8)
    return frame
  }

  private func appendControlWord(_ bytes: inout [UInt8], _ value: Int, _ width: Int) {
    for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
  }

  /// Canonical little-endian VIRTIO_NET_CTRL_MQ_RSS_CONFIG data. Receive
  /// queue ids are bits 1...16 of the virtqueue index. Receive pair n is
  /// virtqueue index 2n, so its wire id is n.
  private func rssPayload(
    hashTypes: UInt32 = 2, entries: [Int] = [1, 0], unclassified: Int = 0,
    maximumTransmit: Int = 2, key: [UInt8]? = nil
  ) -> [UInt8] {
    let key = key ?? rssVectorKey
    var bytes: [UInt8] = []
    appendControlWord(&bytes, Int(hashTypes), 4)
    appendControlWord(&bytes, entries.count - 1, 2)
    appendControlWord(&bytes, unclassified, 2)
    for pair in entries { appendControlWord(&bytes, pair, 2) }
    appendControlWord(&bytes, maximumTransmit, 2)
    bytes.append(UInt8(key.count))
    bytes += key
    return bytes
  }

  private func controlAck(
    _ device: inout VirtioNetworkDevice, memory: ByteMemory,
    layout: SplitVirtqueueLayout, controlClass: UInt8 = 4,
    command: UInt8, payload: [UInt8], slot: Int,
    nowMicroseconds: UInt64 = 0
  ) throws -> UInt8 {
    try publish(
      memory, layout: layout, readable: [controlClass, command] + payload,
      writable: 1, slot: slot)
    _ = try XCTUnwrap(
      device.processControl(layout: layout, memory: memory, nowMicroseconds: nowMicroseconds))
    return try memory.readUInt8(at: 0x5000)
  }

  private func controlResult(
    _ device: inout VirtioNetworkDevice, memory: ByteMemory,
    layout: SplitVirtqueueLayout, controlClass: UInt8 = 6,
    command: UInt8, payload: [UInt8], slot: Int,
    nowMicroseconds: UInt64 = 0
  ) throws -> (ack: UInt8, result: VirtioNetworkControlResult) {
    try publish(
      memory, layout: layout, readable: [controlClass, command] + payload,
      writable: 1, slot: slot)
    let result = try XCTUnwrap(
      device.processControlDetailed(
        layout: layout, memory: memory, nowMicroseconds: nowMicroseconds))
    return (try memory.readUInt8(at: 0x5000), result)
  }

  /// Run a control command whose device-visible answer is data followed by
  /// the ack byte, the shape of VIRTIO_NET_CTRL_NOTF_COAL_VQ_GET.
  private func controlResponse(
    _ device: inout VirtioNetworkDevice, memory: ByteMemory,
    layout: SplitVirtqueueLayout, controlClass: UInt8 = 6,
    command: UInt8, payload: [UInt8], slot: Int, responseBytes: Int
  ) throws -> (bytes: [UInt8], ack: UInt8) {
    try publish(
      memory, layout: layout, readable: [controlClass, command] + payload,
      writable: responseBytes + 1, slot: slot)
    _ = try XCTUnwrap(device.processControl(layout: layout, memory: memory))
    return (
      try memory.readBytes(at: 0x5000, count: responseBytes),
      try memory.readUInt8(at: 0x5000 + UInt64(responseBytes)))
  }

  private func rssReceiveLayouts() -> (
    zero: SplitVirtqueueLayout, one: SplitVirtqueueLayout
  ) {
    (
      layout(driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000),
      layout(driverArea: 0xb000, deviceArea: 0xc000, descriptorTable: 0xa000)
    )
  }

  private func checksumSum(_ bytes: ArraySlice<UInt8>, initial: UInt32 = 0) -> UInt32 {
    var sum = UInt64(initial)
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
    try descriptor(
      memory, index: index, address: address, length: length, flags: 2,
      table: layout.descriptorTable)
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

  /// A legal Ethernet/IPv4/UDP large receive packet. The prototype's UDP
  /// length is the length of one segment-sized datagram; segmentation
  /// metadata, not that length field, describes the whole superframe.
  private func udp4Frame(payloadBytes: Int = 250, segmentSize: UInt16 = 100) -> [UInt8] {
    var frame: [UInt8] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x08, 0x00]
    let total = 20 + 8 + Int(segmentSize)
    frame += [0x45, 0]
    frame += [UInt8(total >> 8), UInt8(truncatingIfNeeded: total)]
    frame += [0x12, 0x34, 0, 0, 64, 17, 0, 0]
    frame += [10, 0, 2, 2, 10, 0, 2, 15]
    putNetwork16(&frame, 24, ~UInt16(checksumSum(frame[14..<34]) & 0xffff))
    let udpLength = 8 + Int(segmentSize)
    frame += [0x30, 0x39, 0, 80]
    frame += [UInt8(udpLength >> 8), UInt8(truncatingIfNeeded: udpLength), 0, 0]
    frame += (0..<payloadBytes).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) }
    return frame
  }

  private func largeUdpPacket(
    payloadBytes: Int = 250, segmentSize: UInt16 = 100, checksumOffset: UInt16 = 6
  ) -> VirtioNetworkRxPacket {
    var frame = udp4Frame(payloadBytes: payloadBytes, segmentSize: segmentSize)
    var pseudo = UInt64(checksumSum(frame[26..<34]))
    pseudo += 17 + UInt64(8 + payloadBytes)
    while pseudo > 0xffff { pseudo = (pseudo & 0xffff) + (pseudo >> 16) }
    putNetwork16(&frame, 34 + 6, UInt16(pseudo))
    return VirtioNetworkRxPacket(
      frame: frame, checksumStart: 34, checksumOffset: checksumOffset,
      headerLength: 42, segmentSize: segmentSize)
  }

  private func udp4ChecksumValid(_ frame: [UInt8]) -> Bool {
    guard frame.count >= 42, frame[14] >> 4 == 4, frame[23] == 17 else { return false }
    let internet = Int(frame[14] & 15) * 4
    let transport = 14 + internet
    guard internet == 20, checksumSum(frame[14..<34]) == 0xffff,
      Int(frame[16]) << 8 | Int(frame[17]) == frame.count - 14,
      Int(frame[transport + 4]) << 8 | Int(frame[transport + 5]) == frame.count - transport,
      frame[transport + 6] != 0 || frame[transport + 7] != 0
    else { return false }
    let length = UInt32(frame.count - transport)
    let initial = checksumSum(frame[26..<34], initial: 17 + length)
    return checksumSum(frame[transport...], initial: initial) == 0xffff
  }

  /// Ethernet/IPv6/UDP with one eight-byte destination-options header.
  private func udp6Frame(payloadBytes: Int = 250, segmentSize: UInt16 = 100) -> [UInt8] {
    var frame: [UInt8] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x86, 0xdd]
    let payload = 8 + 8 + Int(segmentSize)
    frame += [0x60, 0, 0, 0, UInt8(payload >> 8), UInt8(truncatingIfNeeded: payload), 60, 64]
    frame += (0..<16).map { UInt8(truncatingIfNeeded: 0x20 + $0) }
    frame += (0..<16).map { UInt8(truncatingIfNeeded: 0x50 + $0) }
    frame += [17, 0, 0, 0, 0, 0, 0, 0]
    let udpLength = 8 + Int(segmentSize)
    frame += [0x30, 0x39, 0, 80]
    frame += [UInt8(udpLength >> 8), UInt8(truncatingIfNeeded: udpLength), 0, 0]
    frame += (0..<payloadBytes).map { UInt8(truncatingIfNeeded: $0 * 19 + 7) }
    return frame
  }

  private func largeUdp6Packet(
    payloadBytes: Int = 250, segmentSize: UInt16 = 100, checksumOffset: UInt16 = 6
  ) -> VirtioNetworkRxPacket {
    var frame = udp6Frame(payloadBytes: payloadBytes, segmentSize: segmentSize)
    var pseudo = UInt64(checksumSum(frame[22..<54]))
    pseudo += 17 + UInt64(8 + payloadBytes)
    while pseudo > 0xffff { pseudo = (pseudo & 0xffff) + (pseudo >> 16) }
    putNetwork16(&frame, 62 + 6, UInt16(pseudo))
    return VirtioNetworkRxPacket(
      frame: frame, checksumStart: 62, checksumOffset: checksumOffset,
      headerLength: 70, segmentSize: segmentSize)
  }

  private func udp6ChecksumValid(_ frame: [UInt8]) -> Bool {
    guard frame.count >= 70 else { return false }
    var next = frame[14 + 6]
    var cursor = 14 + 40
    while next == 0 || next == 43 || next == 51 || next == 60 || next == 135 || next == 139 || next == 140 {
      let length = next == 51
        ? (Int(frame[cursor + 1]) + 2) * 4
        : (Int(frame[cursor + 1]) + 1) * 8
      next = frame[cursor]
      cursor += length
    }
    guard next == 17, frame[cursor + 6] != 0 || frame[cursor + 7] != 0,
      Int(frame[cursor + 4]) << 8 | Int(frame[cursor + 5]) == frame.count - cursor,
      Int(frame[18]) << 8 | Int(frame[19]) == frame.count - 14 - 40
    else { return false }
    let length = UInt32(frame.count - cursor)
    let initial = checksumSum(frame[22..<54], initial: 17 + length)
    return checksumSum(frame[cursor...], initial: initial) == 0xffff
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


  func testTransmitRejectsReservedFlagsAndReceiveBufferCount() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device()

    var header = transmitHeader(flags: 2, gso: 0, headerLength: 0, segmentSize: 0, checksumStart: 0)
    try publish(memory, layout: layout, readable: header + frame())
    XCTAssertThrowsError(
      try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioNetworkError, .transmitFrameMalformed)
    }
    XCTAssertTrue(backend.packets.isEmpty)

    try device.writeStatus(0)
    device = try self.device()
    header = transmitHeader(flags: 0, gso: 0, headerLength: 0, segmentSize: 0, checksumStart: 0)
    header[10] = 1
    try publish(memory, layout: layout, readable: header + frame(), slot: 1)
    XCTAssertThrowsError(
      try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioNetworkError, .transmitFrameMalformed)
    }
    XCTAssertTrue(backend.packets.isEmpty)
  }


  func testTransmitIgnoresUnrecognizedFutureFlagBits() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device()
    let header = transmitHeader(flags: 0x08, gso: 0, headerLength: 0, segmentSize: 0, checksumStart: 0)
    try publish(memory, layout: layout, readable: header + frame())
    let result = try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(result, .completed(interrupt: true))
    XCTAssertEqual(backend.frames.map { $0.1 }, [frame()])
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


  private func offloadPayload(_ offloads: UInt64) -> [UInt8] {
    bytesLE64(offloads)
  }

  private func setGuestOffloads(
    _ device: inout VirtioNetworkDevice, memory: ByteMemory,
    layout: SplitVirtqueueLayout, offloads: UInt64, slot: Int,
    bytes: [UInt8]? = nil
  ) throws -> UInt8 {
    try controlAck(
      &device, memory: memory, layout: layout, controlClass: 5,
      command: 0, payload: bytes ?? offloadPayload(offloads), slot: slot)
  }

  func testGuestOffloadControlStartsNegotiatedOffloadsEnabledAndValidatesCommands() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    var device = try device(
      guestChecksum: true, guestTso4: true, controlGuestOffloads: true)
    let initial = VirtioNetworkFeature.guestChecksum | VirtioNetworkFeature.guestTso4
    XCTAssertEqual(device.enabledGuestOffloads, initial)

    // Wrong shape, non-configurable feature bits, unnegotiated offload bits
    // and the unimplemented UFO bit are definite control errors. None of
    // them partially replaces the current offload state.
    XCTAssertEqual(
      try setGuestOffloads(
        &device, memory: memory, layout: layout, offloads: 0, slot: 0,
        bytes: Array(offloadPayload(0).dropLast())), 1)
    XCTAssertEqual(
      try setGuestOffloads(
        &device, memory: memory, layout: layout,
        offloads: VirtioNetworkFeature.hostTso4, slot: 1), 1)
    XCTAssertEqual(
      try setGuestOffloads(
        &device, memory: memory, layout: layout,
        offloads: VirtioNetworkFeature.guestTso6, slot: 2), 1)
    XCTAssertEqual(
      try setGuestOffloads(
        &device, memory: memory, layout: layout, offloads: 1 << 10, slot: 3), 1)
    XCTAssertEqual(device.enabledGuestOffloads, initial)

    XCTAssertEqual(
      try setGuestOffloads(
        &device, memory: memory, layout: layout,
        offloads: VirtioNetworkFeature.guestChecksum, slot: 4), 0)
    XCTAssertEqual(device.enabledGuestOffloads, VirtioNetworkFeature.guestChecksum)
    XCTAssertEqual(
      try setGuestOffloads(&device, memory: memory, layout: layout, offloads: 0, slot: 5), 0)
    XCTAssertEqual(device.enabledGuestOffloads, 0)
    device.reset()
    XCTAssertEqual(device.enabledGuestOffloads, 0)
  }

  func testControlSurfaceFeaturesRequireControlQueue() throws {
    var device = VirtioNetworkDevice(mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: 2, mtu: 1500)
    for feature in [
      VirtioNetworkFeature.controlGuestOffloads, VirtioNetworkFeature.controlReceiveExtra,
    ] {
      XCTAssertThrowsError(try device.selectFeatures(VirtioFeature.version1 | feature)) { error in
        XCTAssertEqual(error as? VirtioDeviceStateError, .unofferedFeature)
      }
    }
  }


  func testGuestOffloadCommandRequiresItsFeature() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    var device = try device()
    XCTAssertEqual(
      try setGuestOffloads(
        &device, memory: memory, layout: layout,
        offloads: VirtioNetworkFeature.guestChecksum, slot: 0), 1)
    XCTAssertEqual(device.enabledGuestOffloads, VirtioNetworkFeature.guestChecksum)
  }


  func testDisabledGuestChecksumSuppressesDataValidUntilReenabled() throws {
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let receiveLayout = self.layout(
      driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000)
    var device = try device(controlGuestOffloads: true)
    XCTAssertEqual(
      try setGuestOffloads(&device, memory: memory, layout: controlLayout, offloads: 0, slot: 0), 0)

    device.enqueueReceive(.plain(frame(), checksumValid: true), queuePair: 0)
    try receiveBuffer(memory, layout: receiveLayout, index: 0, address: 0x9000, length: 1600)
    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
    XCTAssertEqual(try memory.readBytes(at: 0x9000, count: 1)[0], 0)

    XCTAssertEqual(
      try setGuestOffloads(
        &device, memory: memory, layout: controlLayout,
        offloads: VirtioNetworkFeature.guestChecksum, slot: 1), 0)
    device.enqueueReceive(.plain(frame(), checksumValid: true), queuePair: 0)
    try receiveBuffer(memory, layout: receiveLayout, index: 1, address: 0xa000, length: 1600)
    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
    XCTAssertEqual(try memory.readBytes(at: 0xa000, count: 1)[0], 2)
  }

  func testDisabledGuestChecksumCompletesPartialChecksumAndReenableDefersIt() throws {
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let receiveLayout = self.layout(
      driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000)
    var device = try device(controlGuestOffloads: true)
    XCTAssertEqual(
      try setGuestOffloads(&device, memory: memory, layout: controlLayout, offloads: 0, slot: 0), 0)

    var partial = largeTcpPacket(payloadBytes: 40, segmentSize: 100)
    partial.segmentSize = 0
    device.enqueueReceive(partial, queuePair: 0)
    try receiveBuffer(memory, layout: receiveLayout, index: 0, address: 0x9000, length: 1600)
    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
    var written = try memory.readBytes(at: 0x9000, count: 12 + partial.frame.count)
    XCTAssertEqual(written[0], 0)
    XCTAssertTrue(transportChecksumValid(Array(written.dropFirst(12))))

    XCTAssertEqual(
      try setGuestOffloads(
        &device, memory: memory, layout: controlLayout,
        offloads: VirtioNetworkFeature.guestChecksum, slot: 1), 0)
    device.enqueueReceive(partial, queuePair: 0)
    try receiveBuffer(memory, layout: receiveLayout, index: 1, address: 0xa000, length: 1600)
    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
    written = try memory.readBytes(at: 0xa000, count: 12 + partial.frame.count)
    XCTAssertEqual(written[0], 1)
    XCTAssertEqual(le16(written[6..<8]), 34)
    XCTAssertEqual(le16(written[8..<10]), 16)
    XCTAssertEqual(Array(written.dropFirst(12)), partial.frame)
  }

  func testDisabledGuestTsoSegmentsAndReenabledTsoPublishesWholePacket() throws {
    let memory = ByteMemory(size: 0x18000)
    let controlLayout = layout()
    let receiveLayout = self.layout(
      driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000)
    var device = try device(guestTso4: true, controlGuestOffloads: true)
    let tsoAndChecksum = VirtioNetworkFeature.guestChecksum | VirtioNetworkFeature.guestTso4
    XCTAssertEqual(device.enabledGuestOffloads, tsoAndChecksum)
    XCTAssertEqual(
      try setGuestOffloads(
        &device, memory: memory, layout: controlLayout,
        offloads: VirtioNetworkFeature.guestChecksum, slot: 0), 0)

    let packet = largeTcpPacket()
    device.enqueueReceive(packet, queuePair: 0)
    var segments: [[UInt8]] = []
    for index in 0..<3 {
      try receiveBuffer(
        memory, layout: receiveLayout, index: index,
        address: 0x9000 + UInt64(index) * 0x800, length: 1600)
      _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
      let count = Int(try memory.readUInt32(at: receiveLayout.usedRingAddress(index) + 4))
      let written = try memory.readBytes(
        at: 0x9000 + UInt64(index) * 0x800, count: count)
      segments.append(Array(written.dropFirst(12)))
    }
    XCTAssertEqual(segments.map(\.count), [154, 154, 104])
    XCTAssertTrue(segments.allSatisfy(transportChecksumValid))

    XCTAssertEqual(
      try setGuestOffloads(
        &device, memory: memory, layout: controlLayout, offloads: tsoAndChecksum, slot: 1), 0)
    device.enqueueReceive(packet, queuePair: 0)
    try receiveBuffer(memory, layout: receiveLayout, index: 3, address: 0xc000, length: 1600)
    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
    let count = Int(try memory.readUInt32(at: receiveLayout.usedRingAddress(3) + 4))
    XCTAssertEqual(count, packet.frame.count + 12)
    let written = try memory.readBytes(at: 0xc000, count: count)
    XCTAssertEqual(Array(written[0..<2]), [1, 1])
    XCTAssertEqual(Array(written.dropFirst(12)), packet.frame)
  }

  private func macTablePayload(unicastCount: Int, multicastCount: Int) -> [UInt8] {
    var bytes: [UInt8] = []
    appendControlWord(&bytes, unicastCount, 4)
    for index in 0..<unicastCount {
      bytes += [0x02, 0x20, 0, 0, UInt8(index >> 8), UInt8(index & 0xff)]
    }
    appendControlWord(&bytes, multicastCount, 4)
    for index in 0..<multicastCount {
      bytes += [0x03, 0x30, 0, 0, UInt8(index >> 8), UInt8(index & 0xff)]
    }
    return bytes
  }

  func testReceiveFilterOverflowAdmitsEveryAddressOfThatKind() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    var device = try device()

    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: layout, controlClass: 1,
        command: 0, payload: macTablePayload(unicastCount: 257, multicastCount: 0), slot: 0), 0)
    XCTAssertTrue(device.unicastOverflow)
    XCTAssertFalse(device.multicastOverflow)
    XCTAssertTrue(device.unicastFilter.isEmpty)
    var foreignUnicast = frame()
    foreignUnicast[0] = 0x22
    XCTAssertTrue(device.acceptsForReceive(foreignUnicast))
    var foreignMulticast = frame()
    foreignMulticast[0] = 0x23
    XCTAssertFalse(device.acceptsForReceive(foreignMulticast))

    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: layout, controlClass: 1,
        command: 0, payload: macTablePayload(unicastCount: 0, multicastCount: 257), slot: 1), 0)
    XCTAssertFalse(device.unicastOverflow)
    XCTAssertTrue(device.multicastOverflow)
    XCTAssertTrue(device.multicastFilter.isEmpty)
    XCTAssertFalse(device.acceptsForReceive(foreignUnicast))
    XCTAssertTrue(device.acceptsForReceive(foreignMulticast))
  }

  func testReceiveFilterAtDeviceLimitRemainsAnExactFilterAndMalformedTablesRefuse() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    var device = try device()
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: layout, controlClass: 1,
        command: 0, payload: macTablePayload(unicastCount: 256, multicastCount: 0), slot: 0), 0)
    XCTAssertFalse(device.unicastOverflow)
    XCTAssertEqual(device.unicastFilter.count, 256)
    var listed = frame()
    listed[0..<6] = [0x02, 0x20, 0, 0, 0, 255]
    XCTAssertTrue(device.acceptsForReceive(listed))
    var foreign = frame()
    foreign[0] = 0x22
    XCTAssertFalse(device.acceptsForReceive(foreign))

    // A table count beyond its bytes is malformed, not an overflow table:
    // the command errors and the prior exact filter remains in force.
    var malformed = macTablePayload(unicastCount: 256, multicastCount: 0)
    malformed[0] = 255
    malformed[1] = 1
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: layout, controlClass: 1,
        command: 0, payload: malformed, slot: 1), 1)
    XCTAssertEqual(device.unicastFilter.count, 256)
    XCTAssertFalse(device.unicastOverflow)
  }

  func testStationAddressRejectsGroupAddressesAndVlanCommandsAreExactTwelveBits() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    var device = try device()
    let original = device.mac
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: layout, controlClass: 1,
        command: 1, payload: [3, 4, 5, 6, 7, 8], slot: 0), 1)
    XCTAssertEqual(device.mac, original)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: layout, controlClass: 1,
        command: 1, payload: [2, 4, 5, 6, 7, 8], slot: 1), 0)
    XCTAssertEqual(device.mac, [2, 4, 5, 6, 7, 8])

    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: layout, controlClass: 2,
        command: 0, payload: [0x34, 0x12], slot: 2), 1)
    XCTAssertTrue(device.vlanFilter.isEmpty)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: layout, controlClass: 2,
        command: 0, payload: [0x34, 0x02], slot: 3), 0)
    XCTAssertEqual(device.vlanFilter, [0x234])
  }

  func testProviderTaggedFramesUseTheSameVlanFilter() throws {
    let deviceStatic = try device()
    var device = deviceStatic
    var tagged = frame()
    tagged[12] = 0x88
    tagged[13] = 0xa8
    tagged.insert(contentsOf: [0x02, 0x34], at: 14)
    XCTAssertFalse(device.acceptsForReceive(tagged))
    // Exercise the exact public insertion state through the control path:
    // empty filtering rejects, adding 0x234 admits the outer 802.1ad tag.
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: layout, controlClass: 2,
        command: 0, payload: [0x34, 0x02], slot: 0), 0)
    XCTAssertTrue(device.acceptsForReceive(tagged))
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

  func testHostUsoPublishesWholeUdpSuperframeAndParsedHeaderLength() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device(hostUso: true)
    let frame = largeUdpPacket(payloadBytes: 250).frame
    // UDP_L4 is the family-neutral host transmit offload. Its checksum field
    // is UDP's at offset six and its hdr_len hint is not authoritative.
    let header = transmitHeader(
      gso: 5, headerLength: 30, segmentSize: 100,
      checksumStart: 34, checksumOffset: 6)
    try publish(memory, layout: layout, readable: header + frame)

    _ = try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)

    let packet = try XCTUnwrap(backend.packets.first?.1)
    XCTAssertEqual(packet.frame, frame)
    XCTAssertEqual(packet.gsoType, 5)
    XCTAssertEqual(packet.headerLength, 42)
    XCTAssertEqual(packet.segmentSize, 100)
    XCTAssertEqual(packet.checksumStart, 34)
    XCTAssertEqual(packet.checksumOffset, 6)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
  }

  func testHostUsoWalksIPv6ExtensionsUnderTheSameFamilyNeutralFeature() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device(hostUso: true)
    let frame = largeUdp6Packet(payloadBytes: 250).frame
    let header = transmitHeader(
      gso: 5, headerLength: 60, segmentSize: 100,
      checksumStart: 62, checksumOffset: 6)
    try publish(memory, layout: layout, readable: header + frame)

    _ = try device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)

    let packet = try XCTUnwrap(backend.packets.first?.1)
    XCTAssertEqual(packet.gsoType, 5)
    XCTAssertEqual(packet.headerLength, 70)
    XCTAssertEqual(packet.segmentSize, 100)
    XCTAssertEqual(packet.checksumStart, 62)
    XCTAssertEqual(packet.checksumOffset, 6)
  }

  func testHostUsoRejectsUnnegotiatedFeatureAndEcnModifier() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    let backend = NetworkBackend()
    var unnegotiatedDevice = try device()
    let frame = largeUdpPacket(payloadBytes: 250).frame
    let header = transmitHeader(
      gso: 5, headerLength: 42, segmentSize: 100,
      checksumStart: 34, checksumOffset: 6)
    try publish(memory, layout: layout, readable: header + frame)

    XCTAssertThrowsError(
      try unnegotiatedDevice.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioNetworkError, .transmitGsoUnsupported)
    }
    XCTAssertTrue(backend.packets.isEmpty)

    let ecnMemory = ByteMemory(size: 0x10000)
    let ecnBackend = NetworkBackend()
    var ecnDevice = try device(hostUso: true)
    try publish(
      ecnMemory, layout: layout,
      readable: transmitHeader(
        gso: 0x85, headerLength: 42, segmentSize: 100,
        checksumStart: 34, checksumOffset: 6) + frame)
    XCTAssertThrowsError(
      try ecnDevice.processTransmit(
        queuePair: 0, layout: layout, memory: ecnMemory, backend: ecnBackend)
    ) { error in
      XCTAssertEqual(error as? VirtioNetworkError, .transmitGsoUnsupported)
    }
    XCTAssertTrue(ecnBackend.packets.isEmpty)
  }

  func testUdpFeatureDependenciesAreEnforced() throws {
    var device = VirtioNetworkDevice(mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: 1, mtu: 1500)
    XCTAssertThrowsError(
      try device.selectFeatures(VirtioFeature.version1 | VirtioNetworkFeature.guestUso4))
    XCTAssertThrowsError(
      try device.selectFeatures(VirtioFeature.version1 | VirtioNetworkFeature.guestUso6))
    XCTAssertThrowsError(
      try device.selectFeatures(VirtioFeature.version1 | VirtioNetworkFeature.hostUso))
    XCTAssertNoThrow(
      try device.selectFeatures(
        VirtioFeature.version1 | VirtioNetworkFeature.checksum
          | VirtioNetworkFeature.guestChecksum | VirtioNetworkFeature.guestUso4
          | VirtioNetworkFeature.guestUso6 | VirtioNetworkFeature.hostUso))
  }

  func testTransmitUdpPacketPlainFramesAreIndependentChecksummedDatagrams() throws {
    let packet = largeUdpPacket(payloadBytes: 250, segmentSize: 100)
    let transmit = VirtioNetworkTxPacket(
      frame: packet.frame, checksumStart: packet.checksumStart,
      checksumOffset: packet.checksumOffset, gsoType: 5,
      headerLength: packet.headerLength, segmentSize: packet.segmentSize)

    let frames = try XCTUnwrap(transmit.plainFrames())

    XCTAssertEqual(frames.map(\.count), [142, 142, 92])
    XCTAssertTrue(frames.allSatisfy(udp4ChecksumValid))
    XCTAssertEqual(frames.map { Array($0[42...]) }.flatMap { $0 }, Array(packet.frame[42...]))
    XCTAssertEqual(Set(frames.map { Int($0[18]) << 8 | Int($0[19]) }).count, 3)
    // The fragment field remains clear: these are UDP datagrams, not IP
    // fragments, and every one can be routed and delivered independently.
    XCTAssertTrue(frames.allSatisfy { $0[20] & 0x3f == 0 && $0[21] == 0 })

    var ecn = transmit
    ecn.gsoType = 0x85
    XCTAssertNil(ecn.plainFrames())
  }

  func testReceiveLargeUdpPacketUsesNegotiatedUso4Header() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device(guestUso4: true)
    let packet = largeUdpPacket()
    device.enqueueReceive(packet, queuePair: 0)
    try receiveBuffer(memory, layout: layout, index: 0, address: 0x5000, length: 1600)

    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let written = try memory.readBytes(at: 0x5000, count: 12 + packet.frame.count)
    XCTAssertEqual(Array(written[0..<2]), [1, 5])
    XCTAssertEqual(le16(written[2..<4]), 42)
    XCTAssertEqual(le16(written[4..<6]), 100)
    XCTAssertEqual(le16(written[6..<8]), 34)
    XCTAssertEqual(le16(written[8..<10]), 6)
    XCTAssertEqual(le16(written[10..<12]), 1)
    XCTAssertEqual(Array(written.dropFirst(12)), packet.frame)
  }

  func testReceiveLargeUdp6PacketUsesNegotiatedUso6Header() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device(guestUso6: true)
    let packet = largeUdp6Packet()
    device.enqueueReceive(packet, queuePair: 0)
    try receiveBuffer(memory, layout: layout, index: 0, address: 0x5000, length: 1600)

    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let written = try memory.readBytes(at: 0x5000, count: 12 + packet.frame.count)
    XCTAssertEqual(Array(written[0..<2]), [1, 5])
    XCTAssertEqual(le16(written[2..<4]), 70)
    XCTAssertEqual(le16(written[4..<6]), 100)
    XCTAssertEqual(le16(written[6..<8]), 62)
    XCTAssertEqual(le16(written[8..<10]), 6)
    XCTAssertEqual(Array(written.dropFirst(12)), packet.frame)
  }

  func testUdpPacketDividesIntoChecksummedDatagramsWithoutGuestUso() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let packet = largeUdpPacket()
    device.enqueueReceive(packet, queuePair: 0)

    var datagrams: [[UInt8]] = []
    for index in 0..<3 {
      try receiveBuffer(
        memory, layout: layout, index: index,
        address: 0x5000 + UInt64(index) * 0x800, length: 1600)
      _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))
      let count = Int(try memory.readUInt32(at: layout.usedRingAddress(index) + 4))
      let written = try memory.readBytes(at: 0x5000 + UInt64(index) * 0x800, count: count)
      XCTAssertEqual(written[0], 0)
      XCTAssertEqual(written[1], 0)
      datagrams.append(Array(written.dropFirst(12)))
    }

    XCTAssertEqual(datagrams.map(\.count), [142, 142, 92])
    XCTAssertEqual(datagrams.map { Array($0[42...]) }.flatMap { $0 }, Array(packet.frame[42...]))
    XCTAssertTrue(datagrams.allSatisfy(udp4ChecksumValid))
    XCTAssertEqual(Set(datagrams.map { Int($0[18]) << 8 | Int($0[19]) }).count, 3)
  }

  func testGuestUsoAuthorityIsSplitExactlyByIPFamily() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    // IPv4 does not borrow authority from GUEST_USO6 even though UDP_L4 is
    // one family-neutral GSO type in the virtio header.
    var ipv4Device = try device(guestUso6: true)
    ipv4Device.enqueueReceive(largeUdpPacket(), queuePair: 0)
    try receiveBuffer(memory, layout: layout, index: 0, address: 0x5000, length: 1600)
    _ = try XCTUnwrap(ipv4Device.processReceive(queuePair: 0, layout: layout, memory: memory))
    let ipv4Written = try memory.readBytes(at: 0x5000, count: 12)
    XCTAssertEqual(ipv4Written[1], 0)

    let memory6 = ByteMemory(size: 0x9000)
    var ipv6Device = try device(guestUso4: true)
    ipv6Device.enqueueReceive(largeUdp6Packet(), queuePair: 0)
    try receiveBuffer(memory6, layout: layout, index: 0, address: 0x5000, length: 1600)
    _ = try XCTUnwrap(ipv6Device.processReceive(queuePair: 0, layout: layout, memory: memory6))
    let ipv6Written = try memory6.readBytes(at: 0x5000, count: 12)
    XCTAssertEqual(ipv6Written[1], 0)
  }

  func testUdp6DividesIntoChecksummedDatagramsWalkingExtensionHeaders() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let packet = largeUdp6Packet()
    device.enqueueReceive(packet, queuePair: 0)

    var datagrams: [[UInt8]] = []
    for index in 0..<3 {
      try receiveBuffer(
        memory, layout: layout, index: index,
        address: 0x5000 + UInt64(index) * 0x800, length: 1600)
      _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))
      let count = Int(try memory.readUInt32(at: layout.usedRingAddress(index) + 4))
      let written = try memory.readBytes(at: 0x5000 + UInt64(index) * 0x800, count: count)
      XCTAssertEqual(written[0], 0)
      XCTAssertEqual(written[1], 0)
      datagrams.append(Array(written.dropFirst(12)))
    }

    XCTAssertEqual(datagrams.map(\.count), [170, 170, 120])
    XCTAssertEqual(datagrams.map { Array($0[70...]) }.flatMap { $0 }, Array(packet.frame[70...]))
    XCTAssertTrue(datagrams.allSatisfy(udp6ChecksumValid))
    // IPv6 payload length counts the extension header as well as UDP.
    XCTAssertEqual(datagrams.map { Int($0[18]) << 8 | Int($0[19]) }, [116, 116, 66])
    for datagram in datagrams {
      // Addresses, extension bytes and ports are the prototype's. UDP length
      // and checksum are datagram-specific and are checked by the validator.
      XCTAssertEqual(Array(datagram[20..<66]), Array(packet.frame[20..<66]))
    }
  }

  func testMalformedUdpLargePacketIsConsumedByLinkNotDeliveredPlain() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    // Exactly one segment is not a large packet, and a TCP checksum offset is
    // not UDP's checksum field. Neither may silently become an ordinary frame.
    device.enqueueReceive(
      largeUdpPacket(payloadBytes: 100, segmentSize: 100), queuePair: 0)
    device.enqueueReceive(
      largeUdpPacket(payloadBytes: 250, segmentSize: 100, checksumOffset: 16), queuePair: 0)
    try receiveBuffer(memory, layout: layout, index: 0, address: 0x5000, length: 1600)

    XCTAssertNil(try device.processReceive(queuePair: 0, layout: layout, memory: memory))
  }

  func testToeplitzHashMatchesIntelRssVerificationVectors() {
    let keyBits = VirtioNetworkRssState.keyBits(rssVectorKey)
    let addresses: [UInt8] = [66, 9, 149, 187, 161, 142, 100, 80]
    let ports: [UInt8] = [
      UInt8(2794 >> 8), UInt8(2794 & 255), UInt8(1766 >> 8), UInt8(1766 & 255),
    ]

    XCTAssertEqual(VirtioNetworkToeplitz.hash(addresses, keyBits: keyBits), 0x323e8fc2)
    XCTAssertEqual(VirtioNetworkToeplitz.hash(addresses + ports, keyBits: keyBits), 0x51ccc178)
    XCTAssertEqual(
      VirtioNetworkToeplitz.classify(rssVectorFrame(), enabled: 2, keyBits: keyBits),
      VirtioNetworkRssHash(value: 0x51ccc178, report: 2))
  }

  func testToeplitzByteTableMatchesReferenceCompression() {
    let keyBits = VirtioNetworkRssState.keyBits(rssVectorKey)
    let table = VirtioNetworkToeplitz.byteTable(keyBits)
    var state: UInt32 = 0x9e37_79b9
    for length in [8, 12, 36] {
      for _ in 0..<40 {
        var input: [UInt8] = []
        for _ in 0..<length {
          state ^= state << 13
          state ^= state >> 17
          state ^= state << 5
          input.append(UInt8(truncatingIfNeeded: state))
        }
        XCTAssertEqual(
          VirtioNetworkToeplitz.hash(input, keyBits: keyBits, hashTable: table),
          VirtioNetworkToeplitz.hash(input, keyBits: keyBits))
      }
    }
  }

  func testRssCapabilitiesAndExactControlValidation() throws {
    var rejectingDevice = try device(rss: true)
    let configuration = rejectingDevice.configurationBytes()
    XCTAssertEqual(configuration.count, 28)
    XCTAssertEqual(configuration[17], UInt8(VirtioNetworkRssState.keyByteLimit))
    XCTAssertEqual(
      le16(configuration[18..<20]), UInt16(VirtioNetworkRssState.indirectionLimit))
    XCTAssertEqual(le32(configuration[20..<24]), VirtioNetworkRssState.supportedHashTypes)
    XCTAssertEqual(le32(configuration[24..<28]), 0)

    let memory = ByteMemory(size: 0x8000)
    let controlLayout = layout()
    XCTAssertEqual(
      try controlAck(
        &rejectingDevice, memory: memory, layout: controlLayout,
        command: 1, payload: rssPayload(hashTypes: 0x40), slot: 0), 1)
    XCTAssertEqual(
      try controlAck(
        &rejectingDevice, memory: memory, layout: controlLayout,
        command: 1, payload: rssPayload(entries: [0, 1, 0]), slot: 1), 1)
    var reservedUnclassified = rssPayload()
    reservedUnclassified[7] = 0x80
    XCTAssertEqual(
      try controlAck(
        &rejectingDevice, memory: memory, layout: controlLayout,
        command: 1, payload: reservedUnclassified, slot: 2), 1)
    XCTAssertEqual(
      try controlAck(
        &rejectingDevice, memory: memory, layout: controlLayout,
        command: 1, payload: rssPayload(entries: [2, 0]), slot: 3), 1)

    var device = try device(rss: true)
    var longKey = rssPayload()
    longKey[14] = 41
    longKey += [0]
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 1, payload: longKey, slot: 0), 1)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 1, payload: Array(rssPayload().dropLast()), slot: 1), 1)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 1, payload: rssPayload(), slot: 2), 0)
    XCTAssertEqual(device.rss?.hashTypes, 2)
    XCTAssertEqual(device.activeTransmitPairs, 2)

    // A later malformed command leaves the working configuration untouched.
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 1, payload: rssPayload(hashTypes: 0x40), slot: 3), 1)
    XCTAssertEqual(device.rss?.hashTypes, 2)
  }

  func testRssFeatureRequiresControlQueue() throws {
    var device = VirtioNetworkDevice(mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: 2, mtu: 1500)
    XCTAssertThrowsError(
      try device.selectFeatures(VirtioFeature.version1 | VirtioNetworkFeature.rss)
    ) { error in
      XCTAssertEqual(error as? VirtioDeviceStateError, .unofferedFeature)
    }
  }

  func testRssSteersClassifiedAndUnclassifiedFramesAndLastCommandWins() throws {
    var device = try device(rss: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let receiveLayouts = rssReceiveLayouts()
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 1, payload: rssPayload(), slot: 0), 0)

    // The vector's low hash bit is zero, so indirection entry zero selects
    // pair one. ARP has no enabled IP tuple and uses the unclassified pair.
    let vector = rssVectorFrame(mark: 8)
    try receiveBuffer(
      memory, layout: receiveLayouts.one, index: 0, address: 0xd000, length: 1600)
    device.enqueueReceive(.plain(vector))
    XCTAssertNotNil(
      try device.processReceive(queuePair: 1, layout: receiveLayouts.one, memory: memory))
    var count = Int(try memory.readUInt32(at: receiveLayouts.one.usedRingAddress(0) + 4))
    var written = try memory.readBytes(at: 0xd000, count: count)
    XCTAssertEqual(Array(written.dropFirst(12)), vector)

    let arp: [UInt8] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x08, 0x06]
      + [UInt8](repeating: 3, count: 28)
    try receiveBuffer(
      memory, layout: receiveLayouts.zero, index: 0, address: 0x9000, length: 1600)
    device.enqueueReceive(.plain(arp))
    XCTAssertNotNil(
      try device.processReceive(queuePair: 0, layout: receiveLayouts.zero, memory: memory))
    count = Int(try memory.readUInt32(at: receiveLayouts.zero.usedRingAddress(0) + 4))
    written = try memory.readBytes(at: 0x9000, count: count)
    XCTAssertEqual(Array(written.dropFirst(12)), arp)

    // VQ_PAIRS_SET returns steering to automatic mode. The same flow has no
    // transmit evidence in this test, so automatic steering uses pair zero.
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 0, payload: bytesLE16(2), slot: 1), 0)
    try receiveBuffer(
      memory, layout: receiveLayouts.zero, index: 1, address: 0x9800, length: 1600)
    device.enqueueReceive(.plain(vector))
    XCTAssertNotNil(
      try device.processReceive(queuePair: 0, layout: receiveLayouts.zero, memory: memory))
    count = Int(try memory.readUInt32(at: receiveLayouts.zero.usedRingAddress(1) + 4))
    written = try memory.readBytes(at: 0x9800, count: count)
    XCTAssertEqual(Array(written.dropFirst(12)), vector)

    // A later RSS command selects configurable steering again and replaces
    // the retained wire state atomically.
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 1, payload: rssPayload(), slot: 2), 0)
    try receiveBuffer(
      memory, layout: receiveLayouts.one, index: 1, address: 0xd800, length: 1600)
    device.enqueueReceive(.plain(vector))
    XCTAssertNotNil(
      try device.processReceive(queuePair: 1, layout: receiveLayouts.one, memory: memory))
    count = Int(try memory.readUInt32(at: receiveLayouts.one.usedRingAddress(1) + 4))
    written = try memory.readBytes(at: 0xd800, count: count)
    XCTAssertEqual(Array(written.dropFirst(12)), vector)
  }

  func testAutomaticSteeringFollowsTheFlowsLastTransmitPair() throws {
    var device = try device()
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let receiveLayouts = rssReceiveLayouts()
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 0, payload: bytesLE16(2), slot: 0), 0)
    XCTAssertEqual(device.activeTransmitPairs, 2)

    let backend = NetworkBackend()
    let frame = [UInt8](repeating: 0, count: 12) + rssVectorFrame(mark: 19)
    try publish(memory, layout: controlLayout, readable: frame)
    _ = try device.processTransmit(
      queuePair: 1, layout: controlLayout, memory: memory, backend: backend)
    XCTAssertEqual(backend.frames.first?.0, 1)

    try receiveBuffer(
      memory, layout: receiveLayouts.one, index: 0, address: 0xd000, length: 1600)
    device.enqueueReceive(.plain(rssVectorFrame(mark: 20)))
    XCTAssertNotNil(
      try device.processReceive(queuePair: 1, layout: receiveLayouts.one, memory: memory))
    let count = Int(try memory.readUInt32(at: receiveLayouts.one.usedRingAddress(0) + 4))
    let written = try memory.readBytes(at: 0xd000, count: count)
    XCTAssertEqual(Array(written.dropFirst(12)), rssVectorFrame(mark: 20))
  }

  func testRssDoesNotDependOnAutomaticMultiqueueAndResetDiscardsIt() throws {
    var device = try device(multiQueue: false, rss: true)
    let memory = ByteMemory(size: 0x8000)
    let controlLayout = layout()

    // VQ_PAIRS_SET belongs to automatic steering and is refused, while the
    // RSS command still selects among the receive queues the transport has.
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 0, payload: bytesLE16(2), slot: 0), 1)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 1, payload: rssPayload(), slot: 1), 0)
    XCTAssertEqual(device.activeQueuePairs, 1)
    XCTAssertEqual(device.activeTransmitPairs, 2)

    device.reset()
    XCTAssertNil(device.rss)
    XCTAssertEqual(device.activeQueuePairs, 1)
    XCTAssertEqual(device.activeTransmitPairs, 1)
  }

  /// Canonical VIRTIO_NET_CTRL_MQ_HASH_CONFIG command-specific data: the
  /// hash type mask, eight reserved zero bytes, the key length and key.
  private func hashPayload(
    hashTypes: UInt32 = 2, key: [UInt8]? = nil, reservedByte: Int? = nil
  ) -> [UInt8] {
    let key = key ?? rssVectorKey
    var bytes: [UInt8] = []
    appendControlWord(&bytes, Int(hashTypes), 4)
    appendControlWord(&bytes, 0, 8)
    if let reservedByte { bytes[reservedByte] = 1 }
    bytes.append(UInt8(key.count))
    bytes += key
    return bytes
  }

  private func hashEvidence(_ written: [UInt8]) -> (value: UInt32, report: UInt16, padding: UInt16) {
    (
      le32(written[12..<16]), le16(written[16..<18]), le16(written[18..<20])
    )
  }

  func testHashReportValidationAndExactExtendedReceiveHeader() throws {
    var device = try device(hashReport: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let receiveLayout = self.layout(
      driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000)

    // Before configuration every hash type is disabled: even a classified
    // TCP flow is REPORT_NONE with a zero value in a twenty-byte header.
    let vector = rssVectorFrame(mark: 1)
    try receiveBuffer(memory, layout: receiveLayout, index: 0, address: 0x9000, length: 1600)
    device.enqueueReceive(.plain(vector))
    XCTAssertNotNil(try device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
    var count = Int(try memory.readUInt32(at: receiveLayout.usedRingAddress(0) + 4))
    XCTAssertEqual(count, vector.count + 20)
    var written = try memory.readBytes(at: 0x9000, count: count)
    XCTAssertEqual(Array(written.dropFirst(20)), vector)
    XCTAssertTrue(hashEvidence(written) == (0, 0, 0))

    // Malformed shapes, unsupported types, nonzero reserved bytes, a
    // missing key for enabled types and a trailing-length mismatch are all
    // definite control errors.
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: hashPayload(hashTypes: 0x40), slot: 0), 1)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: hashPayload(reservedByte: 4), slot: 1), 1)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: hashPayload(key: []), slot: 2), 1)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: Array(hashPayload().dropLast()), slot: 3), 1)
    var longKey = hashPayload()
    longKey[12] = 41
    longKey += [0]
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: longKey, slot: 4), 1)
    XCTAssertNil(device.hashParameters)

    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: hashPayload(), slot: 5), 0)
    XCTAssertEqual(device.hashParameters?.hashTypes, 2)
    try receiveBuffer(memory, layout: receiveLayout, index: 1, address: 0x9800, length: 1600)
    device.enqueueReceive(.plain(vector))
    XCTAssertNotNil(try device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
    count = Int(try memory.readUInt32(at: receiveLayout.usedRingAddress(1) + 4))
    XCTAssertEqual(count, vector.count + 20)
    written = try memory.readBytes(at: 0x9800, count: count)
    XCTAssertEqual(Array(written.dropFirst(20)), vector)
    // The first Intel 82599 RSS verification vector's TCP/IPv4 hash.
    XCTAssertTrue(hashEvidence(written) == (0x51cc_c178, 2, 0))

    // A frame outside every enabled hash type is explicitly REPORT_NONE,
    // not a stale or zero-key classification.
    let arp: [UInt8] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x08, 0x06]
      + [UInt8](repeating: 5, count: 28)
    try receiveBuffer(memory, layout: receiveLayout, index: 2, address: 0xa000, length: 1600)
    device.enqueueReceive(.plain(arp))
    XCTAssertNotNil(try device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
    count = Int(try memory.readUInt32(at: receiveLayout.usedRingAddress(2) + 4))
    written = try memory.readBytes(at: 0xa000, count: count)
    XCTAssertTrue(hashEvidence(written) == (0, 0, 0))

    // An empty mask with an empty key returns to the initial state.
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: hashPayload(hashTypes: 0, key: []), slot: 6), 0)
    XCTAssertNil(device.hashParameters)
  }

  func testHashReportFeatureRequiresControlQueue() throws {
    var device = VirtioNetworkDevice(mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: 2, mtu: 1500)
    XCTAssertThrowsError(
      try device.selectFeatures(VirtioFeature.version1 | VirtioNetworkFeature.hashReport)
    ) { error in
      XCTAssertEqual(error as? VirtioDeviceStateError, .unofferedFeature)
    }
  }

  func testHashConfigRefusedWithRssAndRssPrecedesInReports() throws {
    var steered = try device(rss: true, hashReport: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let receiveLayouts = rssReceiveLayouts()

    // HASH_CONFIG belongs to a device without RSS: it is a definite
    // control error here even when well formed.
    XCTAssertEqual(
      try controlAck(
        &steered, memory: memory, layout: controlLayout,
        command: 2, payload: hashPayload(), slot: 0), 1)
    XCTAssertNil(steered.hashParameters)

    // With RSS negotiated the accepted RSS configuration supplies the
    // reported hash: the vector classifies as TCP/IPv4 exactly as with
    // HASH_CONFIG, but queue indirection follows the table.
    XCTAssertEqual(
      try controlAck(
        &steered, memory: memory, layout: controlLayout,
        command: 1, payload: rssPayload(), slot: 1), 0)
    let vector = rssVectorFrame(mark: 8)
    try receiveBuffer(
      memory, layout: receiveLayouts.one, index: 0, address: 0xd000, length: 1600)
    steered.enqueueReceive(.plain(vector))
    XCTAssertNotNil(
      try steered.processReceive(queuePair: 1, layout: receiveLayouts.one, memory: memory))
    let count = Int(try memory.readUInt32(at: receiveLayouts.one.usedRingAddress(0) + 4))
    XCTAssertEqual(count, vector.count + 20)
    let written = try memory.readBytes(at: 0xd000, count: count)
    XCTAssertEqual(Array(written.dropFirst(20)), vector)
    XCTAssertTrue(hashEvidence(written) == (0x51cc_c178, 2, 0))

    // Before any RSS command is accepted at all there is no classification
    // source: the report is NONE even though the feature is negotiated.
    var fresh = try device(rss: true, hashReport: true)
    try receiveBuffer(
      memory, layout: receiveLayouts.zero, index: 0, address: 0x9000, length: 1600)
    fresh.enqueueReceive(.plain(vector))
    XCTAssertNotNil(
      try fresh.processReceive(queuePair: 0, layout: receiveLayouts.zero, memory: memory))
    let freshCount = Int(try memory.readUInt32(at: receiveLayouts.zero.usedRingAddress(0) + 4))
    let freshWritten = try memory.readBytes(at: 0x9000, count: freshCount)
    XCTAssertTrue(hashEvidence(freshWritten) == (0, 0, 0))
  }

  func testHashReportExtendsTheTransmitHeaderAndResetDiscardsParameters() throws {
    var device = try device(hashReport: true)
    let memory = ByteMemory(size: 0x10000)
    let transmitLayout = layout()
    let controlLayout = layout(
      driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000)
    let backend = NetworkBackend()

    // The one virtio-net header layout grows in both directions: a frame
    // after a twenty-byte transmit header is the same transmit.
    let frame = [UInt8](repeating: 0, count: 20) + rssVectorFrame(mark: 19)
    try publish(memory, layout: transmitLayout, readable: frame)
    _ = try device.processTransmit(
      queuePair: 0, layout: transmitLayout, memory: memory, backend: backend)
    XCTAssertEqual(backend.frames.first?.1, rssVectorFrame(mark: 19))

    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: hashPayload(), slot: 0), 0)
    XCTAssertNotNil(device.hashParameters)
    device.reset()
    XCTAssertNil(device.hashParameters)
    XCTAssertNil(device.rss)
  }

  func testHashReportMergeableReceiveSpreadsTheExtendedHeader() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    var device = try device(mergeable: true, hashReport: true)
    let controlLayout = self.layout(
      driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: hashPayload(), slot: 0), 0)

    let vector = rssVectorFrame(mark: 3)
    device.enqueueReceive(.plain(vector), queuePair: 0)
    // Buffers smaller than the packet: the twenty-byte header leads the
    // first exactly as the twelve-byte one does without the feature.
    try descriptor(memory, index: 0, address: 0x9000, length: 24, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
    XCTAssertNil(try device.processReceive(queuePair: 0, layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    try descriptor(memory, index: 1, address: 0x9800, length: 1600, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 1)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let first = try memory.readBytes(at: 0x9000, count: 24)
    let secondCount = vector.count - 4
    let second = try memory.readBytes(at: 0x9800, count: secondCount)
    XCTAssertEqual(le16(first[10..<12]), 2)  // two buffers carry the packet
    XCTAssertTrue(hashEvidence(Array(first[0..<20])) == (0x51cc_c178, 2, 0))
    XCTAssertEqual(Array(first.dropFirst(20)) + second, vector)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 2)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 24)
  }

  /// A mergeable buffer below the architectural minimum of one extended
  /// virtio-net header breaks the queue exactly as a short plain buffer does.
  func testHashReportMergeableReceiveRejectsSubHeaderBuffers() throws {
    let memory = ByteMemory(size: 0x10000)
    let layout = layout()
    var device = try device(mergeable: true, hashReport: true)
    device.enqueueReceive(.plain(rssVectorFrame(mark: 3)), queuePair: 0)
    try descriptor(memory, index: 0, address: 0x9000, length: 19, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
    XCTAssertThrowsError(try device.processReceive(queuePair: 0, layout: layout, memory: memory)) { error in
      XCTAssertEqual(error as? VirtioNetworkError, .receiveBufferTooSmall)
    }
  }

  private func hashIPv4Frame(protocolNumber: UInt8) -> [UInt8] {
    var frame: [UInt8] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x08, 0x00]
    frame += [0x45, 0, 0, 32, 0, 0, 0, 0, 64, protocolNumber, 0, 0]
    frame += [66, 9, 149, 187, 161, 142, 100, 80]
    frame += [UInt8(2794 >> 8), UInt8(2794 & 255), UInt8(1766 >> 8), UInt8(1766 & 255)]
    frame += [UInt8](repeating: 7, count: 8)
    return frame
  }

  private func hashIPv6Frame(protocolNumber: UInt8) -> [UInt8] {
    var frame: [UInt8] = [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x86, 0xdd]
    frame += [0x60, 0, 0, 0, 0, 12, protocolNumber, 64]
    frame += (0..<16).map { UInt8(0x20 + $0) }
    frame += (0..<16).map { UInt8(0x50 + $0) }
    if protocolNumber == 6 || protocolNumber == 17 {
      frame += [UInt8(2794 >> 8), UInt8(2794 & 255), UInt8(1766 >> 8), UInt8(1766 & 255)]
      frame += [UInt8](repeating: 9, count: 8)
    } else {
      frame += [UInt8](repeating: 11, count: 12)
    }
    return frame
  }

  func testHashReportPublishesEveryUntunneledReportType() throws {
    var device = try device(hashReport: true)
    let memory = ByteMemory(size: 0x20000)
    let controlLayout = layout()
    let receiveLayout = self.layout(
      driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000)
    let hashTypes = VirtioNetworkRssState.supportedHashTypes
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: hashPayload(hashTypes: hashTypes), slot: 0), 0)

    let frames = [
      rssVectorFrame(mark: 5), hashIPv4Frame(protocolNumber: 17), hashIPv4Frame(protocolNumber: 1),
      hashIPv6Frame(protocolNumber: 6), hashIPv6Frame(protocolNumber: 17),
      hashIPv6Frame(protocolNumber: 58),
    ]
    let reports: [UInt16] = [2, 3, 1, 5, 6, 4]
    for (position, frame) in frames.enumerated() {
      let index = position % 4
      try receiveBuffer(
        memory, layout: receiveLayout, index: index,
        address: 0x9000 + UInt64(position) * 0x800, length: 1600)
      try memory.writeUInt16(at: receiveLayout.availableIndexAddress, value: UInt16(position + 1))
      device.enqueueReceive(.plain(frame), queuePair: 0)
      _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
      let count = Int(try memory.readUInt32(at: receiveLayout.usedRingAddress(position % 4) + 4))
      XCTAssertEqual(count, frame.count + 20)
      let written = try memory.readBytes(at: 0x9000 + UInt64(position) * 0x800, count: count)
      XCTAssertEqual(Array(written.dropFirst(20)), frame)
      let evidence = hashEvidence(written)
      let parameters = try XCTUnwrap(
        VirtioNetworkHashParameters(hashTypes: hashTypes, key: rssVectorKey))
      XCTAssertEqual(evidence.value, parameters.hash(for: frame)?.value ?? 0)
      XCTAssertEqual(evidence.report, reports[position])
      XCTAssertEqual(evidence.padding, 0)
    }
  }

  func testHashReportDoesNotReadTransportPortsFromEthernetPadding() throws {
    var device = try device(hashReport: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let receiveLayout = self.layout(
      driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000)
    // Only transport hashes are enabled, so falling back to address bits
    // is not an answer: bytes outside the IP payload must be REPORT_NONE.
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 2, payload: hashPayload(hashTypes: 0x12), slot: 0), 0)

    var tcp4 = rssVectorFrame(mark: 8)
    tcp4[16] = 0
    tcp4[17] = 20  // IPv4 header alone; the ports remain only as padding.
    var tcp6 = hashIPv6Frame(protocolNumber: 6)
    tcp6[18] = 0
    tcp6[19] = 0  // No IPv6 payload at all.
    for (index, frame) in [tcp4, tcp6].enumerated() {
      try receiveBuffer(
        memory, layout: receiveLayout, index: index,
        address: 0x9000 + UInt64(index) * 0x800, length: 1600)
      device.enqueueReceive(.plain(frame), queuePair: 0)
      _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: receiveLayout, memory: memory))
      let count = Int(try memory.readUInt32(at: receiveLayout.usedRingAddress(index) + 4))
      let written = try memory.readBytes(at: 0x9000 + UInt64(index) * 0x800, count: count)
      XCTAssertTrue(hashEvidence(written) == (0, 0, 0))
    }
  }

  private func coalescingPayload(maxPackets: UInt32, maxMicroseconds: UInt32) -> [UInt8] {
    var bytes: [UInt8] = []
    appendControlWord(&bytes, Int(maxPackets), 4)
    appendControlWord(&bytes, Int(maxMicroseconds), 4)
    return bytes
  }

  private func virtqueueCoalescingPayload(
    index: UInt16, reserved: UInt16 = 0,
    maxPackets: UInt32? = nil, maxMicroseconds: UInt32 = 0
  ) -> [UInt8] {
    var bytes: [UInt8] = []
    appendControlWord(&bytes, Int(index), 2)
    appendControlWord(&bytes, Int(reserved), 2)
    if let maxPackets {
      appendControlWord(&bytes, Int(maxPackets), 4)
      appendControlWord(&bytes, Int(maxMicroseconds), 4)
    }
    return bytes
  }

  private func transmitLayout() -> SplitVirtqueueLayout {
    layout(driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000)
  }

  private func transmitOne(
    _ device: inout VirtioNetworkDevice, memory: ByteMemory,
    layout: SplitVirtqueueLayout, backend: NetworkBackend,
    slot: Int, nowMicroseconds: UInt64
  ) throws -> VirtioNetworkQueueResult {
    try publish(
      memory, layout: layout, readable: [UInt8](repeating: 0, count: 12) + frame(),
      slot: slot)
    return try device.processTransmit(
      queuePair: 0, layout: layout, memory: memory, backend: backend,
      nowMicroseconds: nowMicroseconds)
  }

  func testNotificationCoalescingFeaturesRequireControlQueue() {
    var device = VirtioNetworkDevice(mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: 2, mtu: 1500)
    XCTAssertThrowsError(
      try device.selectFeatures(
        VirtioFeature.version1 | VirtioNetworkFeature.notificationCoalescing)
    ) { error in
      XCTAssertEqual(error as? VirtioDeviceStateError, .unofferedFeature)
    }
    XCTAssertThrowsError(
      try device.selectFeatures(
        VirtioFeature.version1 | VirtioNetworkFeature.virtqueueNotificationCoalescing)
    ) { error in
      XCTAssertEqual(error as? VirtioDeviceStateError, .unofferedFeature)
    }
  }

  func testNotificationCoalescingControlIsLastCommandWinsPerVirtqueue() throws {
    var device = try device(
      notificationCoalescing: true, virtqueueNotificationCoalescing: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let transmitClass = coalescingPayload(maxPackets: 3, maxMicroseconds: 40)
    let receiveClass = coalescingPayload(maxPackets: 4, maxMicroseconds: 50)

    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 0, payload: transmitClass, slot: 0), 0)
    XCTAssertEqual(
      device.notificationCoalescingParameters(receive: false, queuePair: 0),
      VirtioNetworkCoalescingParameters(maxPackets: 3, maxMicroseconds: 40))
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 1, payload: receiveClass, slot: 1), 0)
    XCTAssertEqual(
      device.notificationCoalescingParameters(receive: true, queuePair: 1),
      VirtioNetworkCoalescingParameters(maxPackets: 4, maxMicroseconds: 50))

    // Receive pair one (virtqueue index two) is not enabled while the driver
    // uses one pair, even though the device has two pairs of rings.
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 2,
        payload: virtqueueCoalescingPayload(index: 2, maxPackets: 2, maxMicroseconds: 20),
        slot: 2), 1)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 0, payload: [2, 0], slot: 3), 0)

    // The reserved field is ignored, and GET returns exactly the live
    // per-queue override in virtio's little-endian wire order.
    let receiveOverride = virtqueueCoalescingPayload(
      index: 2, reserved: 0xffff, maxPackets: 2, maxMicroseconds: 20)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 2, payload: receiveOverride, slot: 4), 0)
    var response = try controlResponse(
      &device, memory: memory, layout: controlLayout,
      command: 3, payload: virtqueueCoalescingPayload(index: 2, reserved: 0xffff),
      slot: 5, responseBytes: 8)
    XCTAssertEqual(response.bytes, coalescingPayload(maxPackets: 2, maxMicroseconds: 20))
    XCTAssertEqual(response.ack, 0)

    // A later class command overrides the earlier per-queue command for that
    // queue, exactly as virtio's last-command-wins example requires.
    let replacement = coalescingPayload(maxPackets: 5, maxMicroseconds: 60)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 1, payload: replacement, slot: 6), 0)
    response = try controlResponse(
      &device, memory: memory, layout: controlLayout,
      command: 3, payload: virtqueueCoalescingPayload(index: 2),
      slot: 7, responseBytes: 8)
    XCTAssertEqual(response.bytes, replacement)
    XCTAssertEqual(response.ack, 0)
  }

  func testNotificationCoalescingSuppressesTransmitInterruptsUntilPacketCount() throws {
    var device = try device(notificationCoalescing: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let transmitLayout = self.transmitLayout()
    let backend = NetworkBackend()
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 0, payload: coalescingPayload(maxPackets: 3, maxMicroseconds: 1_000),
        slot: 0), 0)

    for index in 0..<4 {
      let result = try transmitOne(
        &device, memory: memory, layout: transmitLayout, backend: backend,
        slot: index, nowMicroseconds: UInt64(100 + index))
      XCTAssertEqual(result, .completed(interrupt: index == 2))
    }
  }

  func testNotificationCoalescingTimerExpiresAndSuppressionConsumesTheGroup() throws {
    var device = try device(notificationCoalescing: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let transmitLayout = self.transmitLayout()
    let backend = NetworkBackend()
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 0, payload: coalescingPayload(maxPackets: 3, maxMicroseconds: 50),
        slot: 0), 0)
    XCTAssertEqual(
      try transmitOne(
        &device, memory: memory, layout: transmitLayout, backend: backend,
        slot: 0, nowMicroseconds: 100),
      .completed(interrupt: false))
    XCTAssertTrue(device.notificationCoalescingTimerArmed(receive: false, queuePair: 0))
    XCTAssertEqual(
      device.notificationCoalescingTimerDeadline(receive: false, queuePair: 0), 150)

    XCTAssertFalse(
      try device.serviceNotificationCoalescingTimer(
        receive: false, queuePair: 0, layout: transmitLayout, memory: memory,
        nowMicroseconds: 149))
    XCTAssertTrue(
      try device.serviceNotificationCoalescingTimer(
        receive: false, queuePair: 0, layout: transmitLayout, memory: memory,
        nowMicroseconds: 150))
    XCTAssertFalse(
      try device.serviceNotificationCoalescingTimer(
        receive: false, queuePair: 0, layout: transmitLayout, memory: memory,
        nowMicroseconds: 160))

    // Driver suppression decides whether the interrupt is generated, not
    // whether the met condition ends the group: the group is consumed even
    // when the flags byte suppresses this notification.
    XCTAssertEqual(
      try transmitOne(
        &device, memory: memory, layout: transmitLayout, backend: backend,
        slot: 1, nowMicroseconds: 200),
      .completed(interrupt: false))
    try memory.writeUInt16(at: transmitLayout.availableFlagsAddress, value: 1)
    XCTAssertFalse(
      try device.serviceNotificationCoalescingTimer(
        receive: false, queuePair: 0, layout: transmitLayout, memory: memory,
        nowMicroseconds: 250))
    try memory.writeUInt16(at: transmitLayout.availableFlagsAddress, value: 0)
    XCTAssertFalse(
      try device.serviceNotificationCoalescingTimer(
        receive: false, queuePair: 0, layout: transmitLayout, memory: memory,
        nowMicroseconds: 300))
  }

  func testNotificationCoalescingReceiveCountsWholePackets() throws {
    var device = try device(notificationCoalescing: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let receiveLayout = self.layout(
      driverArea: 0x7000, deviceArea: 0x8000, descriptorTable: 0x6000)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 1, payload: coalescingPayload(maxPackets: 2, maxMicroseconds: 100),
        slot: 0), 0)

    for index in 0..<2 {
      try receiveBuffer(
        memory, layout: receiveLayout, index: index,
        address: 0x9000 + UInt64(index) * 0x800, length: 1600)
      device.enqueueReceive(.plain(frame()), queuePair: 0)
      let interrupt = try XCTUnwrap(
        device.processReceive(
          queuePair: 0, layout: receiveLayout, memory: memory,
          nowMicroseconds: UInt64(500 + index)))
      XCTAssertEqual(interrupt, index == 1)
    }
  }

  func testNotificationCoalescingParameterChangePendsADueNotification() throws {
    var device = try device(notificationCoalescing: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let transmitLayout = self.transmitLayout()
    let backend = NetworkBackend()
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 0, payload: coalescingPayload(maxPackets: 3, maxMicroseconds: 100),
        slot: 0), 0)
    XCTAssertEqual(
      try transmitOne(
        &device, memory: memory, layout: transmitLayout, backend: backend,
        slot: 0, nowMicroseconds: 100),
      .completed(interrupt: false))

    // One packet is already in the group. Lowering max_packets to one makes
    // the condition met immediately: detailed control processing names the
    // queue at once, and timer service converts that due edge into the data
    // queue's interrupt decision even though the time half has not expired.
    let change = try controlResult(
      &device, memory: memory, layout: controlLayout, controlClass: 6,
      command: 0, payload: coalescingPayload(maxPackets: 1, maxMicroseconds: 100),
      slot: 1, nowMicroseconds: 101)
    XCTAssertEqual(change.ack, 0)
    XCTAssertEqual(
      change.result.dueCoalescingNotifications,
      [VirtioNetworkQueueSelector(receive: false, pair: 0)])
    XCTAssertTrue(
      try device.serviceNotificationCoalescingTimer(
        receive: false, queuePair: 0, layout: transmitLayout, memory: memory,
        nowMicroseconds: 101))
  }



  func testNotificationCoalescingPendingParameterChangeDoesNotSwallowNextPacket() throws {
    var device = try device(notificationCoalescing: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let transmitLayout = self.transmitLayout()
    let backend = NetworkBackend()
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 0, payload: coalescingPayload(maxPackets: 3, maxMicroseconds: 100),
        slot: 0), 0)
    XCTAssertEqual(
      try transmitOne(
        &device, memory: memory, layout: transmitLayout, backend: backend,
        slot: 0, nowMicroseconds: 100),
      .completed(interrupt: false))

    // At 160 the fifty-microsecond replacement is already satisfied by the
    // packet timestamped at 100. The next packet both reports that older edge
    // and opens the next moderation group; it is not absorbed into the older
    // group's notification.
    let change = try controlResult(
      &device, memory: memory, layout: controlLayout, controlClass: 6,
      command: 0, payload: coalescingPayload(maxPackets: 3, maxMicroseconds: 50),
      slot: 1, nowMicroseconds: 160)
    XCTAssertEqual(change.ack, 0)
    XCTAssertEqual(
      change.result.dueCoalescingNotifications,
      [VirtioNetworkQueueSelector(receive: false, pair: 0)])
    XCTAssertEqual(
      try transmitOne(
        &device, memory: memory, layout: transmitLayout, backend: backend,
        slot: 1, nowMicroseconds: 170),
      .completed(interrupt: true))
    XCTAssertEqual(
      device.notificationCoalescingTimerDeadline(receive: false, queuePair: 0), 220)
    XCTAssertFalse(
      try device.serviceNotificationCoalescingTimer(
        receive: false, queuePair: 0, layout: transmitLayout, memory: memory,
        nowMicroseconds: 219))
    XCTAssertTrue(
      try device.serviceNotificationCoalescingTimer(
        receive: false, queuePair: 0, layout: transmitLayout, memory: memory,
        nowMicroseconds: 220))
  }

  func testNotificationCoalescingDeferredTimerUsesTheWholeEventInterval() throws {
    var device = try device(notificationCoalescing: true, ringEventIndex: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let transmitLayout = self.transmitLayout()
    let backend = NetworkBackend()
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 0, payload: coalescingPayload(maxPackets: 3, maxMicroseconds: 50),
        slot: 0), 0)

    // The first completion crosses event index zero, but coalescing holds its
    // notification. At expiry the device must still see that crossing even
    // though there is no fresh publication: using only the next hypothetical
    // used index would lose this interrupt permanently.
    try memory.writeUInt16(at: transmitLayout.usedEventAddress, value: 0)
    XCTAssertEqual(
      try transmitOne(
        &device, memory: memory, layout: transmitLayout, backend: backend,
        slot: 0, nowMicroseconds: 100),
      .completed(interrupt: false))
    XCTAssertTrue(
      try device.serviceNotificationCoalescingTimer(
        receive: false, queuePair: 0, layout: transmitLayout, memory: memory,
        nowMicroseconds: 150))

    // An event beyond the whole deferred interval really is suppressed. The
    // timer consumes the group without manufacturing an interrupt.
    XCTAssertEqual(
      try transmitOne(
        &device, memory: memory, layout: transmitLayout, backend: backend,
        slot: 1, nowMicroseconds: 200),
      .completed(interrupt: false))
    try memory.writeUInt16(at: transmitLayout.usedEventAddress, value: 3)
    XCTAssertFalse(
      try device.serviceNotificationCoalescingTimer(
        receive: false, queuePair: 0, layout: transmitLayout, memory: memory,
        nowMicroseconds: 250))
  }


  func testNotificationCoalescingPacketCountUsesTheWholeEventInterval() throws {
    var device = try device(notificationCoalescing: true, ringEventIndex: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let transmitLayout = self.transmitLayout()
    let backend = NetworkBackend()
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 0, payload: coalescingPayload(maxPackets: 2, maxMicroseconds: 1_000),
        slot: 0), 0)
    try memory.writeUInt16(at: transmitLayout.usedEventAddress, value: 0)

    // Event index zero is crossed by the first, coalesced completion. The
    // second completion meets max_packets; although its one-publication
    // interval no longer crosses zero, the completed group's whole interval
    // does, so the notification is due rather than lost.
    XCTAssertEqual(
      try transmitOne(
        &device, memory: memory, layout: transmitLayout, backend: backend,
        slot: 0, nowMicroseconds: 100),
      .completed(interrupt: false))
    XCTAssertEqual(
      try transmitOne(
        &device, memory: memory, layout: transmitLayout, backend: backend,
        slot: 1, nowMicroseconds: 101),
      .completed(interrupt: true))
  }

  func testNotificationCoalescingReenabledQueueUsesClassParameters() throws {
    var device = try device(
      notificationCoalescing: true, virtqueueNotificationCoalescing: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    let classParameters = coalescingPayload(maxPackets: 7, maxMicroseconds: 70)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 0, payload: [2, 0], slot: 0), 0)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 0, payload: classParameters, slot: 1), 0)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout, controlClass: 6,
        command: 2,
        payload: virtqueueCoalescingPayload(index: 3, maxPackets: 2, maxMicroseconds: 20),
        slot: 2), 0)

    // Dropping to one pair and returning to two re-enables transmit pair one.
    // Its per-queue override is gone; the class command's parameters are the
    // power-on state virtio requires for a re-enabled queue.
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 0, payload: [1, 0], slot: 3), 0)
    XCTAssertEqual(
      try controlAck(
        &device, memory: memory, layout: controlLayout,
        command: 0, payload: [2, 0], slot: 4), 0)
    let response = try controlResponse(
      &device, memory: memory, layout: controlLayout,
      command: 3, payload: virtqueueCoalescingPayload(index: 3),
      slot: 5, responseBytes: 8)
    XCTAssertEqual(response.bytes, classParameters)
    XCTAssertEqual(response.ack, 0)
  }

  func testNotificationCoalescingCommandsAreFeatureGatedAndResetClearsState() throws {
    var classOnly = try device(notificationCoalescing: true)
    let memory = ByteMemory(size: 0x10000)
    let controlLayout = layout()
    XCTAssertEqual(
      try controlAck(
        &classOnly, memory: memory, layout: controlLayout, controlClass: 6,
        command: 2,
        payload: virtqueueCoalescingPayload(index: 1, maxPackets: 2, maxMicroseconds: 20),
        slot: 0), 1)

    var queueOnly = try device(virtqueueNotificationCoalescing: true)
    let queueOnlyMemory = ByteMemory(size: 0x10000)
    XCTAssertEqual(
      try controlAck(
        &queueOnly, memory: queueOnlyMemory, layout: controlLayout, controlClass: 6,
        command: 0, payload: coalescingPayload(maxPackets: 2, maxMicroseconds: 20),
        slot: 0), 1)

    var device = try device(
      notificationCoalescing: true, virtqueueNotificationCoalescing: true)
    let bothMemory = ByteMemory(size: 0x10000)
    XCTAssertEqual(
      try controlAck(
        &device, memory: bothMemory, layout: controlLayout, controlClass: 6,
        command: 0, payload: coalescingPayload(maxPackets: 2, maxMicroseconds: 20),
        slot: 0), 0)
    XCTAssertEqual(
      device.notificationCoalescingParameters(receive: false, queuePair: 0),
      VirtioNetworkCoalescingParameters(maxPackets: 2, maxMicroseconds: 20))
    device.reset()
    XCTAssertEqual(
      device.notificationCoalescingParameters(receive: false, queuePair: 0),
      VirtioNetworkCoalescingParameters())
  }

  func testPackedTransmitRetainsBackpressureAndPublishesOneUsedDescriptor() throws {
    var device = try device(packed: true)
    let memory = ByteMemory(size: 0x10000)
    let queue = PackedNetworkQueue(
      memory: memory, descriptorRing: 0x1000, driverArea: 0x2000, deviceArea: 0x2004)
    let backend = NetworkBackend()
    backend.answers = [.wait, .completed]
    let packetBytes = [UInt8](repeating: 0, count: 12) + frame()
    let published = try queue.publish(readable: packetBytes)

    XCTAssertEqual(
      try device.processTransmitPacked(
        queuePair: 0, layout: queue.layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.attempts.count, 1)
    try memory.writeBytes(
      at: 0x4000, bytes: [UInt8](repeating: 0xaa, count: packetBytes.count))

    XCTAssertEqual(
      try device.processTransmitPacked(
        queuePair: 0, layout: queue.layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.attempts.count, 2)
    XCTAssertEqual(backend.attempts.map { $0.1.frame }, [frame(), frame()])
    XCTAssertEqual(backend.frames.map(\.1), [frame()])

    let usedAddress = queue.layout.descriptorAddress(published.index)
    XCTAssertEqual(try memory.readUInt32(at: usedAddress + 8), 0)
    XCTAssertEqual(try memory.readUInt16(at: usedAddress + 12), published.id)
    XCTAssertEqual(
      try memory.readUInt16(at: usedAddress + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used)
  }

  func testPackedMergeableReceivePublishesEveryBufferOfOnePacket() throws {
    var device = try device(mergeable: true, packed: true)
    let memory = ByteMemory(size: 0x10000)
    let queue = PackedNetworkQueue(
      memory: memory, descriptorRing: 0x3000, driverArea: 0x4000, deviceArea: 0x4004)
    let frame = frame()
    device.enqueueReceive(.plain(frame), queuePair: 0)
    _ = try queue.publish(writable: 20, writableAddress: 0x5000)
    _ = try queue.publish(writable: 200, writableAddress: 0x5100)

    XCTAssertTrue(
      try XCTUnwrap(
        device.processReceivePacked(queuePair: 0, layout: queue.layout, memory: memory)))

    let firstPayloadCount = 20 - 12
    let header = try memory.readBytes(at: 0x5000, count: 12)
    XCTAssertEqual(le16(header[10..<12]), 2)
    XCTAssertEqual(
      try memory.readBytes(at: 0x500c, count: firstPayloadCount),
      Array(frame.prefix(firstPayloadCount)))
    XCTAssertEqual(
      try memory.readBytes(at: 0x5100, count: frame.count - firstPayloadCount),
      Array(frame.dropFirst(firstPayloadCount)))

    for (index, length) in [(0, 20), (1, frame.count - firstPayloadCount)] {
      let usedAddress = queue.layout.descriptorAddress(index)
      XCTAssertEqual(try memory.readUInt32(at: usedAddress + 8), UInt32(length))
      XCTAssertEqual(try memory.readUInt16(at: usedAddress + 12), UInt16(0x40 + index))
      XCTAssertEqual(
        try memory.readUInt16(at: usedAddress + 14),
        VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
          | VirtioPackedDescriptorFlag.write)
    }
  }

  func testPackedControlUsesTheSameCommandStateMachineAndExactUsedLength() throws {
    var device = try device(packed: true)
    let memory = ByteMemory(size: 0x10000)
    let queue = PackedNetworkQueue(
      memory: memory, descriptorRing: 0x6000, driverArea: 0x7000, deviceArea: 0x7004)
    var foreignFrame = [UInt8](repeating: 0, count: 14)
    foreignFrame.replaceSubrange(0..<6, with: [8, 8, 8, 8, 8, 8])
    XCTAssertFalse(device.acceptsForReceive(foreignFrame))

    let published = try queue.publish(readable: [0, 0, 1], writable: 1)
    let result = try XCTUnwrap(
      device.processControlDetailedPacked(layout: queue.layout, memory: memory))
    XCTAssertTrue(result.completionInterrupt)
    XCTAssertTrue(result.dueCoalescingNotifications.isEmpty)
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), 0)
    XCTAssertTrue(device.acceptsForReceive(foreignFrame))

    let usedAddress = queue.layout.descriptorAddress(published.index)
    XCTAssertEqual(try memory.readUInt32(at: usedAddress + 8), 1)
    XCTAssertEqual(try memory.readUInt16(at: usedAddress + 12), published.id)
    XCTAssertEqual(
      try memory.readUInt16(at: usedAddress + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
        | VirtioPackedDescriptorFlag.write)
  }

  func testPackedCoalescingUsesEveryCompletionPositionForEventSuppression() throws {
    var device = try device(
      notificationCoalescing: true, ringEventIndex: true, packed: true)
    let memory = ByteMemory(size: 0x10000)
    let controlQueue = PackedNetworkQueue(
      memory: memory, descriptorRing: 0x6000, driverArea: 0x7000, deviceArea: 0x7004)
    let transmitQueue = PackedNetworkQueue(
      memory: memory, descriptorRing: 0x1000, driverArea: 0x2000, deviceArea: 0x2004)
    let backend = NetworkBackend()
    _ = try controlQueue.publish(
      readable: [6, 0] + coalescingPayload(maxPackets: 2, maxMicroseconds: 1_000),
      writable: 1)
    _ = try XCTUnwrap(
      device.processControlDetailedPacked(layout: controlQueue.layout, memory: memory))

    // The event target is the first completion's packed position and pass.
    // That completion is coalesced away; when the second completion meets
    // max_packets the union of group positions must still match it.
    try memory.writeBytes(
      at: transmitQueue.layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 0, wrap: true, flags: VirtioPackedEventFlag.descriptor))
    let packetBytes = [UInt8](repeating: 0, count: 12) + frame()
    _ = try transmitQueue.publish(readable: packetBytes)
    XCTAssertEqual(
      try device.processTransmitPacked(
        queuePair: 0, layout: transmitQueue.layout, memory: memory,
        backend: backend, nowMicroseconds: 100),
      .completed(interrupt: false))
    _ = try transmitQueue.publish(readable: packetBytes)
    XCTAssertEqual(
      try device.processTransmitPacked(
        queuePair: 0, layout: transmitQueue.layout, memory: memory,
        backend: backend, nowMicroseconds: 101),
      .completed(interrupt: true))

    // A descriptor-event target outside the completed group remains
    // suppressed, so the union is exact rather than merely unconditional.
    try memory.writeBytes(
      at: transmitQueue.layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 4, wrap: true, flags: VirtioPackedEventFlag.descriptor))
    _ = try transmitQueue.publish(readable: packetBytes)
    XCTAssertEqual(
      try device.processTransmitPacked(
        queuePair: 0, layout: transmitQueue.layout, memory: memory,
        backend: backend, nowMicroseconds: 102),
      .completed(interrupt: false))
    _ = try transmitQueue.publish(readable: packetBytes)
    XCTAssertEqual(
      try device.processTransmitPacked(
        queuePair: 0, layout: transmitQueue.layout, memory: memory,
        backend: backend, nowMicroseconds: 103),
      .completed(interrupt: false))
  }

  func testPackedCoalescingTimerJudgesTheRetainedGroupPositions() throws {
    var device = try device(
      notificationCoalescing: true, ringEventIndex: true, packed: true)
    let memory = ByteMemory(size: 0x10000)
    let controlQueue = PackedNetworkQueue(
      memory: memory, descriptorRing: 0x6000, driverArea: 0x7000, deviceArea: 0x7004)
    let transmitQueue = PackedNetworkQueue(
      memory: memory, descriptorRing: 0x1000, driverArea: 0x2000, deviceArea: 0x2004)
    let backend = NetworkBackend()
    _ = try controlQueue.publish(
      readable: [6, 0] + coalescingPayload(maxPackets: 3, maxMicroseconds: 50),
      writable: 1)
    _ = try XCTUnwrap(
      device.processControlDetailedPacked(layout: controlQueue.layout, memory: memory))
    try memory.writeBytes(
      at: transmitQueue.layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 0, wrap: true, flags: VirtioPackedEventFlag.descriptor))

    let packetBytes = [UInt8](repeating: 0, count: 12) + frame()
    _ = try transmitQueue.publish(readable: packetBytes)
    XCTAssertEqual(
      try device.processTransmitPacked(
        queuePair: 0, layout: transmitQueue.layout, memory: memory,
        backend: backend, nowMicroseconds: 100),
      .completed(interrupt: false))
    XCTAssertFalse(
      try device.serviceNotificationCoalescingTimerPacked(
        receive: false, queuePair: 0, layout: transmitQueue.layout,
        memory: memory, nowMicroseconds: 149))
    XCTAssertTrue(
      try device.serviceNotificationCoalescingTimerPacked(
        receive: false, queuePair: 0, layout: transmitQueue.layout,
        memory: memory, nowMicroseconds: 150))
  }

  func testNetworkRingFormatServiceMustMatchNegotiation() throws {
    var packedDevice = try device(packed: true)
    let memory = ByteMemory(size: 0x10000)
    let splitLayout = layout()
    let backend = NetworkBackend()
    let splitCalls: [(inout VirtioNetworkDevice) throws -> Void] = [
      { device in
        _ = try device.processTransmit(
          queuePair: 0, layout: splitLayout, memory: memory, backend: backend)
      },
      { device in _ = try device.processReceive(queuePair: 0, layout: splitLayout, memory: memory) },
      { device in _ = try device.processControl(layout: splitLayout, memory: memory) },
    ]
    for body in splitCalls {
      XCTAssertThrowsError(try body(&packedDevice)) { error in
        XCTAssertEqual(error as? VirtioNetworkError, .ringModeNotNegotiated)
      }
    }

    var splitDevice = try device()
    let packedQueue = PackedNetworkQueue(
      memory: memory, descriptorRing: 0x9000, driverArea: 0xa000, deviceArea: 0xa004)
    let packedCalls: [(inout VirtioNetworkDevice) throws -> Void] = [
      { device in
        _ = try device.processTransmitPacked(
          queuePair: 0, layout: packedQueue.layout, memory: memory, backend: backend)
      },
      { device in
        _ = try device.processReceivePacked(
          queuePair: 0, layout: packedQueue.layout, memory: memory)
      },
      { device in
        _ = try device.processControlDetailedPacked(
          layout: packedQueue.layout, memory: memory)
      },
    ]
    for body in packedCalls {
      XCTAssertThrowsError(try body(&splitDevice)) { error in
        XCTAssertEqual(error as? VirtioNetworkError, .ringModeNotNegotiated)
      }
    }
  }
}
