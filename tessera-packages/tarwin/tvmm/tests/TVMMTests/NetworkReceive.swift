import Testing
import VirtioGuest

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// §24.3 virtio-net "with offloads", toward the guest (VM-057): checksums
// left to the guest, TCP packets larger than a segment and packets spread
// over several receive buffers. The device is driven as a driver does;
// what it wrote is read back out of the guest's buffers and judged as a
// guest's stack would judge it.

private let checksumBit: UInt64 = 1 << 1
private let largeBit: UInt64 = 1 << 7
private let large6Bit: UInt64 = 1 << 8
private let ecnBit: UInt64 = 1 << 9
private let mergeBit: UInt64 = 1 << 15

private func guestOffloadPayload(_ bits: UInt64) -> [UInt8] {
  (0..<8).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) }
}

private func offloadProfile() -> VirtioNetProfile {
  VirtioNetProfile(
    mac: netStation, mtu: 1500, pairs: 1, checksum: true, tso4: true, tso6: true,
    receiveChecksum: true, receiveTso4: true, receiveTso6: true, receiveEcn: true,
    receiveUso4: true, receiveUso6: true, mergeable: true)
}

private func onesSum(_ bytes: ArraySlice<UInt8>, _ initial: UInt32 = 0) -> UInt16 {
  var total = UInt64(initial)
  var index = bytes.startIndex
  while index + 1 < bytes.endIndex {
    total += UInt64(bytes[index]) << 8 | UInt64(bytes[index + 1])
    index += 2
  }
  if index < bytes.endIndex { total += UInt64(bytes[index]) << 8 }
  while total >> 16 != 0 { total = total & 0xffff + total >> 16 }
  return UInt16(total)
}
private func half(_ bytes: [UInt8], _ at: Int) -> Int { Int(bytes[at]) << 8 | Int(bytes[at + 1]) }
private func word(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  UInt32(half(bytes, at)) << 16 | UInt32(half(bytes, at + 2))
}

/// A TCP/IPv4 packet from the link's far end to the guest, as a link that
/// leaves the checksum to the guest gives it: the field holds the sum of
/// the pseudo-header alone.
private func stream(payload: [UInt8], segment: Int, sequence: UInt32 = 0xffff_fff0) -> NetRxPacket {
  var frame = netStation + netPeer + [0x08, 0x00]
  let length = 40 + payload.count
  frame += [0x45, 0, UInt8(length >> 8), UInt8(length & 255), 0x12, 0x34, 0, 0, 64, 6, 0, 0]
  frame += [10, 0, 2, 2, 10, 0, 2, 15]
  let check = ~onesSum(frame[14..<34])
  frame[24] = UInt8(check >> 8)
  frame[25] = UInt8(check & 255)
  frame += [0, 80, 0x9c, 0x40]
  frame += (0..<4).map { UInt8(truncatingIfNeeded: sequence >> (24 - $0 * 8)) }
  frame += [0, 0, 0, 1, 0x50, 0x19, 0xff, 0xff, 0, 0, 0, 0]
  let pseudo = onesSum(frame[26..<34], UInt32(6 + 20 + payload.count))
  frame[50] = UInt8(pseudo >> 8)
  frame[51] = UInt8(pseudo & 255)
  frame += payload
  return NetRxPacket(
    frame: frame, checksumStart: 34, checksumOffset: 16,
    headerLength: payload.count > segment ? 54 : 0,
    segmentSize: payload.count > segment ? UInt16(segment) : 0)
}

/// Whether a frame is a whole TCP/IPv4 segment a stack accepts: lengths
/// that agree and both checksums right.
private func sound(_ frame: [UInt8]) -> Bool {
  guard frame.count >= 54, half(frame, 12) == 0x0800, half(frame, 16) == frame.count - 14,
    onesSum(frame[14..<34]) == 0xffff
  else { return false }
  return onesSum(frame[34...], UInt32(half(frame, 26) + half(frame, 28) + half(frame, 30))
    + UInt32(half(frame, 32) + 6 + frame.count - 34)) == 0xffff
}

private func payload(_ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 >> 8) }
}

/// The TCP header position of one Ethernet/IPv6 frame, walking the same
/// length-encoded extension headers the segmenter accepts.
private func tcp6Transport(_ frame: [UInt8]) -> Int? {
  guard frame.count >= 54, half(frame, 12) == 0x86dd else { return nil }
  var next = frame[20]
  var cursor = 54
  while next == 0 || next == 43 || next == 44 || next == 51 || next == 60
    || next == 135 || next == 139 || next == 140
  {
    guard next != 44, cursor + 2 <= frame.count else { return nil }
    let length = next == 51
      ? (Int(frame[cursor + 1]) + 2) * 4
      : (Int(frame[cursor + 1]) + 1) * 8
    guard length >= 8, cursor + length <= frame.count else { return nil }
    next = frame[cursor]
    cursor += length
  }
  return next == 6 && cursor + 20 <= frame.count ? cursor : nil
}

/// Ethernet/IPv6/TCP with one eight-byte destination-options header, as a
/// link that leaves the checksum to the guest gives it.
private func stream6(payload: [UInt8], segment: Int, sequence: UInt32 = 0xffff_fff0) -> NetRxPacket {
  var frame = netStation + netPeer + [0x86, 0xdd]
  let payloadLength = 8 + 20 + payload.count
  frame += [0x60, 0, 0, 0, UInt8(payloadLength >> 8), UInt8(truncatingIfNeeded: payloadLength), 60, 64]
  frame += (0..<16).map { UInt8(truncatingIfNeeded: 0x20 + $0) }
  frame += (0..<16).map { UInt8(truncatingIfNeeded: 0x50 + $0) }
  frame += [6, 0, 0, 0, 0, 0, 0, 0]
  frame += [0, 80, 0x9c, 0x40]
  frame += (0..<4).map { UInt8(truncatingIfNeeded: sequence >> (24 - $0 * 8)) }
  frame += [0, 0, 0, 1, 0x50, 0x19, 0xff, 0xff, 0, 0, 0, 0]
  let pseudo = onesSum(frame[22..<54], UInt32(6 + 20 + payload.count))
  frame[78] = UInt8(pseudo >> 8)
  frame[79] = UInt8(pseudo & 255)
  frame += payload
  return NetRxPacket(
    frame: frame, checksumStart: 62, checksumOffset: 16,
    headerLength: payload.count > segment ? 82 : 0,
    segmentSize: payload.count > segment ? UInt16(segment) : 0)
}

/// Whether a frame is a whole TCP/IPv6 segment a stack accepts: the
/// payload length agrees and the transport checksum is right.
private func sound6(_ frame: [UInt8]) -> Bool {
  guard let transport = tcp6Transport(frame), half(frame, 18) == frame.count - 54
  else { return false }
  let initial = UInt32(onesSum(frame[22..<54])) + 6 + UInt32(frame.count - transport)
  return onesSum(frame[transport...], initial) == 0xffff
}

private func sequenceOf6(_ frame: [UInt8]) -> UInt32? {
  tcp6Transport(frame).map { word(frame, $0 + 4) }
}

/// The stream bytes plain IPv6 segments carry, checked to follow one
/// another. The packets of this fixture have one extension header and a
/// twenty-byte TCP header, so payload starts at byte 82.
private func reassembled6(_ frames: [[UInt8]], from sequence: UInt32) -> [UInt8]? {
  var bytes: [UInt8] = []
  for frame in frames {
    guard sound6(frame), sequenceOf6(frame) == sequence &+ UInt32(bytes.count) else { return nil }
    bytes += frame[82...]
  }
  return bytes
}

@Test func transmitLargeTcpBecomesWholePlainFrames() throws {
  let data = payload(5000)
  let large = stream(payload: data, segment: 1460)
  let packet = NetTxPacket(
    frame: large.frame, checksumStart: large.checksumStart,
    checksumOffset: large.checksumOffset, gsoType: 1, headerLength: large.headerLength,
    segmentSize: large.segmentSize)
  let frames = try #require(packet.plainFrames())
  #expect(frames.allSatisfy { sound($0) && $0.count <= 1514 })
  #expect(reassembled(frames, from: 0xffff_fff0) == data)

  // A VLAN tag is part of the Ethernet header, not a reason to blackhole a
  // large send: every segment keeps it, and underneath the tag the frames
  // are the same sound TCP stream.
  var taggedFrame = Array(large.frame[..<12])
  taggedFrame.append(contentsOf: [0x81, 0, 0, 7, 8, 0])
  taggedFrame.append(contentsOf: large.frame[14...])
  let tagged = NetTxPacket(
    frame: taggedFrame, checksumStart: large.checksumStart + 4,
    checksumOffset: large.checksumOffset, gsoType: 1, headerLength: large.headerLength + 4,
    segmentSize: large.segmentSize)
  let taggedFrames = try #require(tagged.plainFrames())
  #expect(taggedFrames.allSatisfy { Array($0[..<16]) == Array(taggedFrame[..<16]) })
  let untagged = taggedFrames.map { Array($0[..<12]) + Array($0[16...]) }
  #expect(untagged.allSatisfy { sound($0) && $0.count <= 1514 })
  #expect(reassembled(untagged, from: 0xffff_fff0) == data)

  var plainPacket = packet
  plainPacket.gsoType = 0
  #expect(plainPacket.plainFrames() == [large.frame])
  var unsupported = packet
  unsupported.gsoType = 2
  #expect(unsupported.plainFrames() == nil)
}

@Test func transmitLargeTcp6WithExtensionHeadersBecomesWholePlainFrames() throws {
  let data = payload(5000)
  let large = stream6(payload: data, segment: 1400)
  let packet = NetTxPacket(
    frame: large.frame, checksumStart: large.checksumStart,
    checksumOffset: large.checksumOffset, gsoType: 4, headerLength: large.headerLength,
    segmentSize: large.segmentSize)
  let frames = try #require(packet.plainFrames())
  #expect(frames.count > 1)
  #expect(frames.allSatisfy { sound6($0) })
  #expect(reassembled6(frames, from: 0xffff_fff0) == data)

  // Every segment carries the corrected IPv6 payload length: extension
  // headers count in it, while the TCP pseudo-header length still counts
  // the TCP header and that segment's payload alone.
  #expect(frames.allSatisfy { half($0, 18) == $0.count - 54 })
  #expect(frames.dropLast().allSatisfy { $0.count == 82 + 1400 })

  // The virtio ECN bit modifies the offload's meaning, not the family.
  var ecn = packet
  ecn.gsoType = 0x84
  #expect(ecn.plainFrames() == frames)

  // The family named by the virtio header is contractual: the same bytes
  // are not a TCP/IPv4 large send, and a fragmented IPv6 packet has no one
  // transport header to segment around.
  var wrongFamily = packet
  wrongFamily.gsoType = 1
  #expect(wrongFamily.plainFrames() == nil)
  var fragmented = packet
  fragmented.frame[20] = 44
  #expect(fragmented.plainFrames() == nil)
}

extension NetDriver {
  /// The `index`th chain the device gave back on a queue: the descriptor
  /// it began with.
  fileprivate func usedHead(_ queue: Int, _ index: Int) -> Int {
    Int(vword(host.bytes, 0x1000 + queue * 0x200 + 0x140 + 4 + (index % Int(size)) * 8, 4))
  }

  /// What the device put into the receive buffers it gave back from
  /// `index` on, as a driver reads it: the header of each packet and the
  /// packet, which with mergeable buffers lies in as many buffers as the
  /// header says.
  fileprivate func received(from index: Int, buffers: [UInt64], merged: Bool) -> [(header: [UInt8], frame: [UInt8])] {
    var packets: [(header: [UInt8], frame: [UInt8])] = []
    var at = index
    while at < used(0) {
      let first = Int(buffers[at])
      let header = Array(host.bytes[first..<(first + 12)])
      var frame = Array(host.bytes[(first + 12)..<(first + usedLength(0, at))])
      let count = merged ? Int(header[10]) | Int(header[11]) << 8 : 1
      for more in 1..<max(count, 1) where at + more < used(0) {
        let next = Int(buffers[at + more])
        frame += host.bytes[next..<(next + usedLength(0, at + more))]
      }
      packets.append((header, frame))
      at += max(count, 1)
    }
    return packets
  }

  /// Post `count` single-descriptor receive buffers; where each is.
  fileprivate func postBuffers(_ count: Int, bytes: Int, kick kicked: Bool = true) -> [UInt64] {
    var buffers: [UInt64] = []
    for _ in 0..<count {
      let buffer = allocate(bytes)
      post(0, [(buffer, bytes, true)])
      buffers.append(buffer)
    }
    if kicked { kick(0) }
    return buffers
  }
}

private func sequenceOf(_ frame: [UInt8]) -> UInt32 { word(frame, 38) }

/// The stream bytes plain segments carry, checked to follow one another.
private func reassembled(_ frames: [[UInt8]], from sequence: UInt32) -> [UInt8]? {
  var bytes: [UInt8] = []
  for frame in frames {
    guard sound(frame), sequenceOf(frame) == sequence &+ UInt32(bytes.count) else { return nil }
    bytes += frame[54...]
  }
  return bytes
}

@Test func virtioNetDriverThatTookNoOffloadReceivesWholeSegments() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  try driver.start()
  let buffers = driver.postBuffers(8, bytes: 1600)
  let data = payload(5000)
  // The sequence numbers wrap inside the packet.
  driver.host.incomingPackets = [stream(payload: data, segment: 1460), stream(payload: [1, 2, 3], segment: 1460)]
  driver.device.linkReady()

  #expect(driver.host.offers.allSatisfy { !$0.checksum && $0.largeBytes == 0 })
  let packets = driver.received(from: 0, buffers: buffers, merged: false)
  #expect(packets.count == 5)
  // Nothing is left to this guest: no header says so, every frame is whole.
  #expect(packets.allSatisfy { $0.header[0] == 0 && $0.header[1] == 0 })
  #expect(packets.allSatisfy { $0.frame.count <= 1514 })
  #expect(reassembled(packets.prefix(4).map(\.frame), from: 0xffff_fff0) == data)
  #expect(reassembled([packets[4].frame], from: 0xffff_fff0) == [1, 2, 3])
  // The end of the data is said once, by the last segment.
  #expect(packets.prefix(3).allSatisfy { $0.frame[47] & 0x09 == 0 } && packets[3].frame[47] & 0x09 == 0x09)
  // Each segment is a packet of its own to whoever reassembles fragments.
  #expect(Set(packets.prefix(4).map { half($0.frame, 18) }).count == 4)
}

@Test func virtioNetDividesLargeTcp6EvenWhenDriverTookTcp4Offload() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  try driver.start(features: NetDriver.everything | checksumBit | largeBit)
  let buffers = driver.postBuffers(8, bytes: 1600)
  let data = payload(5000)
  driver.host.incomingPackets = [stream6(payload: data, segment: 1400)]
  driver.device.linkReady()

  let packets = driver.received(from: 0, buffers: buffers, merged: false)
  #expect(packets.count == 4)
  // TCP/IPv6 receive segmentation was never negotiated: every piece is a
  // plain frame with a whole checksum, however much TCP/IPv4 offload the
  // driver took.
  #expect(packets.allSatisfy { $0.header[0] == 0 && $0.header[1] == 0 })
  #expect(reassembled6(packets.map(\.frame), from: 0xffff_fff0) == data)
}

@Test func virtioNetGivesLargeTcp6WholeOnlyWithThatOffload() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  try driver.start(features: NetDriver.everything | checksumBit | large6Bit | mergeBit)
  let buffers = driver.postBuffers(8, bytes: 2048)
  let large = stream6(payload: payload(5000), segment: 1400)
  driver.host.incomingPackets = [large]
  driver.device.linkReady()

  let packets = driver.received(from: 0, buffers: buffers, merged: true)
  try #require(packets.count == 1)
  #expect(packets[0].frame == large.frame)
  #expect(packets[0].header[0] & 1 == 1 && packets[0].header[1] == 4)
  #expect((Int(packets[0].header[2]) | Int(packets[0].header[3]) << 8) == Int(large.headerLength))
  #expect((Int(packets[0].header[4]) | Int(packets[0].header[5]) << 8) == 1400)
}

@Test func virtioNetGuestOffloadControlReplacesDynamicReceiveOffloads() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  try driver.start(features: NetDriver.everything | checksumBit | largeBit | mergeBit)
  #expect(driver.device.enabledGuestOffloads == checksumBit | largeBit)

  var buffers = driver.postBuffers(3, bytes: 2048)
  let data = payload(5000)
  let large = stream(payload: data, segment: 1460)
  driver.host.incomingPackets = [large]
  driver.device.linkReady()
  var packets = driver.received(from: 0, buffers: buffers, merged: true)
  try #require(packets.count == 1)
  #expect(packets[0].frame == large.frame)
  #expect(packets[0].header[1] == 1)

  // Clearing GUEST_TSO4 does not renegotiate the device: the same large
  // packet is now segmented by the device before the guest sees it.
  #expect(driver.command(5, 0, guestOffloadPayload(checksumBit)) == 0)
  #expect(driver.device.enabledGuestOffloads == checksumBit)
  let dividedStart = driver.used(0)
  buffers += driver.postBuffers(4, bytes: 1600)
  driver.host.incomingPackets = [large]
  driver.device.linkReady()
  packets = driver.received(from: dividedStart, buffers: buffers, merged: false)
  #expect(packets.count == 4)
  #expect(packets.allSatisfy { $0.header[0] == 0 && $0.header[1] == 0 })
  #expect(reassembled(packets.map(\.frame), from: 0xffff_fff0) == data)

  // The command is exact replacement, but only within configurable and
  // negotiated receive offload bits. TCP/IPv6 was not negotiated here and
  // host TSO is not a guest receive offload at all; neither error changes
  // the live bitmask.
  #expect(driver.command(5, 0, guestOffloadPayload(checksumBit | large6Bit)) == 1)
  #expect(driver.command(5, 0, guestOffloadPayload(checksumBit | (1 << 11))) == 1)
  #expect(driver.command(5, 0, Array(guestOffloadPayload(checksumBit).dropLast())) == 1)
  #expect(driver.device.enabledGuestOffloads == checksumBit)

  // Setting the bit again restores the negotiated large-receive behavior.
  #expect(driver.command(5, 0, guestOffloadPayload(checksumBit | largeBit)) == 0)
  #expect(driver.device.enabledGuestOffloads == checksumBit | largeBit)
  let wholeStart = driver.used(0)
  buffers += driver.postBuffers(3, bytes: 2048)
  driver.host.incomingPackets = [large]
  driver.device.linkReady()
  packets = driver.received(from: wholeStart, buffers: buffers, merged: true)
  try #require(packets.count == 1)
  #expect(packets[0].frame == large.frame)
  #expect(packets[0].header[1] == 1)
}

@Test func virtioNetGuestOffloadControlDisablesReceiveChecksumDynamically() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  try driver.start(features: NetDriver.everything | checksumBit)
  let buffers = driver.postBuffers(3, bytes: 1600)
  let partial = stream(payload: [1, 2, 3], segment: 1460)

  driver.host.incomingPackets = [partial]
  driver.device.linkReady()
  var packets = driver.received(from: 0, buffers: buffers, merged: false)
  try #require(packets.count == 1)
  #expect(packets[0].header[0] == 1)
  #expect(packets[0].frame == partial.frame)

  // Zero is a complete replacement state: with GUEST_CSUM dynamically off,
  // the device finishes the transport checksum before publishing the frame.
  #expect(driver.command(5, 0, guestOffloadPayload(0)) == 0)
  #expect(driver.device.enabledGuestOffloads == 0)
  driver.host.incomingPackets = [partial]
  driver.device.linkReady()
  packets = driver.received(from: 1, buffers: buffers, merged: false)
  try #require(packets.count == 1)
  #expect(packets[0].header[0] == 0)
  #expect(sound(packets[0].frame))

  #expect(driver.command(5, 0, guestOffloadPayload(checksumBit)) == 0)
  driver.host.incomingPackets = [partial]
  driver.device.linkReady()
  packets = driver.received(from: 2, buffers: buffers, merged: false)
  try #require(packets.count == 1)
  #expect(packets[0].header[0] == 1)
  #expect(packets[0].frame == partial.frame)
}

@Test func virtioNetStoppedStateCarriesDynamicGuestOffloads() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  try driver.start(features: NetDriver.everything | checksumBit | largeBit | mergeBit)
  #expect(driver.command(5, 0, guestOffloadPayload(checksumBit)) == 0)
  _ = driver.postBuffers(6, bytes: 1600, kick: false)
  let record = try #require(driver.device.function.stoppedState())

  let host = NetPort()
  host.bytes = driver.host.bytes
  let device = try #require(
    VirtioNet(queueSize: 16, vectors: 8, profile: offloadProfile(), host: host))
  try #require(device.function.restoreStoppedState(record))
  #expect(device.enabledGuestOffloads == checksumBit)

  // The restored bitmask is receive behavior, not merely a retained integer:
  // this large TCP/IPv4 packet is divided even though the transport record
  // still proves GUEST_TSO4 was negotiated.
  let data = payload(5000)
  host.incomingPackets = [stream(payload: data, segment: 1460)]
  device.linkReady()
  #expect(Int(host.load16Acquire(0x1000 + 0x140 + 2)) == 4)
}

@Test func virtioNetPublishesReceiveEcnOnlyWhenTheDriverTookIt() throws {
  func run(_ features: UInt64) throws -> (header: [UInt8], frames: [[UInt8]]) {
    let driver = try NetDriver(pairs: 1, profile: offloadProfile())
    try driver.start(features: features)
    let buffers = driver.postBuffers(8, bytes: 2048)
    var large = stream(payload: payload(5000), segment: 1460)
    // ECT(0): nonzero ECN bits in the IPv4 traffic-class field.
    large.frame[15] = 2
    driver.host.incomingPackets = [large]
    driver.device.linkReady()
    let packets = driver.received(from: 0, buffers: buffers, merged: true)
    return (try #require(packets.first).header, packets.map(\.frame))
  }

  let base = NetDriver.everything | checksumBit | largeBit | mergeBit
  let whole = try run(base | ecnBit)
  try #require(whole.frames.count == 1)
  #expect(whole.header[1] == 0x81)

  let divided = try run(base)
  try #require(divided.frames.count == 4)
  #expect(divided.header[1] == 0)
  #expect(divided.frames.allSatisfy { $0[15] == 2 })
}

@Test func virtioNetGivesALargePacketWholeAcrossMergeableBuffers() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  try driver.start(features: NetDriver.everything | checksumBit | largeBit | mergeBit)
  let buffers = driver.postBuffers(12, bytes: 2048)
  let large = stream(payload: payload(16_000), segment: 1460)
  let small = stream(payload: payload(100), segment: 1460)
  driver.host.incomingPackets = [large, small]
  driver.device.linkReady()

  #expect(driver.host.offers.allSatisfy { $0.checksum && $0.largeBytes >= large.frame.count })
  let packets = driver.received(from: 0, buffers: buffers, merged: true)
  try #require(packets.count == 2)
  #expect(packets[0].frame == large.frame && packets[1].frame == small.frame)
  // The buffers were taken in the order the driver gave them, each full
  // before the next.
  #expect((0..<driver.used(0)).map { driver.usedHead(0, $0) } == Array(0..<driver.used(0)))
  #expect(driver.used(0) == (12 + large.frame.count + 2047) / 2048 + 1)

  // What the header tells the guest's stack: finish the checksum from
  // the TCP header on, and the packet is segments of this size.
  let header = packets[0].header
  #expect(header[0] & 1 == 1 && header[1] == 1)
  let start = Int(header[6]) | Int(header[7]) << 8
  let field = start + (Int(header[8]) | Int(header[9]) << 8)
  let segment = Int(header[4]) | Int(header[5]) << 8
  let headers = Int(header[2]) | Int(header[3]) << 8
  #expect(segment == 1460 && headers == 54)
  // A guest that finishes it as virtio says gets a checksum that holds.
  var finished = packets[1].frame
  let value = ~onesSum(finished[start...])
  finished[field] = UInt8(value >> 8)
  finished[field + 1] = UInt8(value & 255)
  #expect(sound(finished))
  #expect(packets[1].header[0] & 1 == 1 && packets[1].header[1] == 0)
}

@Test func virtioNetDividesALargePacketTheBuffersCannotHold() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  try driver.start(features: NetDriver.everything | checksumBit | largeBit | mergeBit)
  // Room for three segments, not for the packet.
  var buffers = driver.postBuffers(3, bytes: 1600)
  let data = payload(8000)
  driver.host.incomingPackets = [stream(payload: data, segment: 1460), stream(payload: [9], segment: 1460)]
  driver.device.linkReady()
  #expect(driver.used(0) == 3)
  // The rest comes as the guest gives buffers, before what the link has next.
  buffers += driver.postBuffers(2, bytes: 1600)
  #expect(driver.used(0) == 5)
  buffers += driver.postBuffers(4, bytes: 1600)
  let packets = driver.received(from: 0, buffers: buffers, merged: true)
  #expect(packets.count == 7)
  #expect(packets.allSatisfy { $0.header[10] == 1 && $0.header[11] == 0 })
  #expect(reassembled(packets.prefix(6).map(\.frame), from: 0xffff_fff0) == data)
  #expect(packets[6].frame == stream(payload: [9], segment: 1460).frame)
}

@Test func virtioNetWaitsForBuffersWithAFrameLargerThanOne() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  try driver.start(features: NetDriver.everything | mergeBit)
  var buffers = driver.postBuffers(1, bytes: 256)
  let frame = netStation + netPeer + [0x88, 0xb5] + payload(600)
  driver.host.incoming = [frame, netStation + netPeer + [0x88, 0xb5, 1, 2, 3]]
  driver.device.linkReady()
  // Neither ring moves for a frame the buffers there are cannot hold.
  #expect(driver.used(0) == 0)
  buffers += driver.postBuffers(1, bytes: 256)
  #expect(driver.used(0) == 0)
  buffers += driver.postBuffers(2, bytes: 256)
  let packets = driver.received(from: 0, buffers: buffers, merged: true)
  #expect(packets.map(\.frame) == [frame, netStation + netPeer + [0x88, 0xb5, 1, 2, 3]])
  #expect(packets[0].header[10] == 3 && packets[1].header[10] == 1)
  #expect(driver.device.receivedFrames == [2])
}

@Test func virtioNetGivesALargePacketInOneBufferThatHoldsIt() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  // A driver without mergeable buffers posts buffers for the largest packet.
  try driver.start(features: NetDriver.everything | checksumBit | largeBit)
  let first = driver.allocate(20_000)
  driver.post(0, [(first, 4096, true), (first + 4096, 15_904, true)])
  let second = driver.allocate(1600)
  driver.post(0, [(second, 1600, true)])
  let third = driver.allocate(1600)
  driver.post(0, [(third, 1600, true)])
  driver.kick(0)
  let large = stream(payload: payload(12_000), segment: 1000)
  // The second does not fit the buffer that is next: it goes as segments.
  let other = stream(payload: payload(1800), segment: 1000)
  driver.host.incomingPackets = [large, other]
  driver.device.linkReady()
  let packets = driver.received(from: 0, buffers: [first, second, third], merged: false)
  try #require(packets.count == 3)
  #expect(packets[0].frame == large.frame && packets[0].header[1] == 1)
  #expect(reassembled([packets[1].frame, packets[2].frame], from: 0xffff_fff0) == payload(1800))
}

@Test func virtioNetDropsWhatALinkMisdescribesAndKeepsTheQueue() throws {
  let driver = try NetDriver(pairs: 1, profile: offloadProfile())
  try driver.start(features: NetDriver.everything | checksumBit | largeBit | mergeBit)
  let buffers = driver.postBuffers(6, bytes: 2048)
  let good = stream(payload: payload(3000), segment: 1460)
  var notStream = good
  notStream.frame[23] = 17
  var shortHeaders = good
  shortHeaders.headerLength = 40
  var elsewhere = good
  elsewhere.checksumStart = 20
  var outside = stream(payload: payload(10), segment: 1460)
  outside.checksumStart = 60
  var noSize = good
  noSize.segmentSize = 0
  driver.host.incomingPackets = [notStream, shortHeaders, elsewhere, outside, noSize, good]
  driver.device.linkReady()
  let packets = driver.received(from: 0, buffers: buffers, merged: true)
  #expect(packets.map(\.frame) == [good.frame])
  #expect(driver.host.incomingPackets.isEmpty)
}

private func receiveTimerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// §1.3/workspace scale rule: what a packet costs the receive path is its
/// own bytes, whatever the device has received before, and a large packet
/// costs less per byte than the segments it stands for.
@Test func virtioNetReceiveCostDoesNotGrowWithReceivedPackets() throws {
  func run(large: Bool, rounds: Int) throws -> (times: [UInt64], bytes: Int) {
    let driver = try NetDriver(pairs: 1, profile: offloadProfile())
    try driver.start(
      features: NetDriver.everything | mergeBit | (large ? checksumBit | largeBit : 0))
    let packet = stream(payload: payload(14_600), segment: 1460)
    var times: [UInt64] = []
    var bytes = 0
    var posted = 0
    // The buffers are reused, as a driver's are.
    let memory = (0..<12).map { _ in driver.allocate(2048) }
    var start = receiveTimerNanoseconds()
    for round in 0..<rounds {
      for buffer in memory { driver.post(0, [(buffer, 2048, true)]) }
      posted += memory.count
      driver.host.incomingPackets = [packet]
      driver.kick(0)
      // Whatever was not needed stays posted; take it back by posting less.
      let left = posted - driver.used(0)
      try #require(left >= 0 && driver.host.incomingPackets.isEmpty)
      bytes += packet.frame.count - 54
      // Use up what is left so each round starts with the same queue.
      if left > 0 {
        driver.host.incoming = (0..<left).map { _ in netStation + netPeer + [0x88, 0xb5, 0] }
        driver.device.linkReady()
        try #require(driver.used(0) == posted)
      }
      if (round + 1) % 200 == 0 {
        let end = receiveTimerNanoseconds()
        times.append(end - start)
        start = end
      }
    }
    return (times, bytes)
  }
  let whole = try run(large: true, rounds: 2000)
  let divided = try run(large: false, rounds: 2000)
  let wholeBest = try #require(whole.times.min())
  let dividedBest = try #require(divided.times.min())
  print(
    "virtio-net receive, 14600-byte packets: whole \(wholeBest / 200) ns each, as segments \(dividedBest / 200) ns each; batches \(whole.times)")
  let samples = whole.times.dropFirst()
  let half = samples.count / 2
  let early = try #require(samples.prefix(half).min())
  let late = try #require(samples.suffix(half).min())
  #expect(late <= max(early * 2, 2_000_000))
  #expect(wholeBest < dividedBest)
}

private func udpSuperframe(
  payloadBytes: Int, segmentBytes: Int, ipv6: Bool = false, checksumOffset: UInt16 = 6
) -> NetRxPacket {
  var frame = netStation + netPeer + (ipv6 ? [0x86, 0xdd] : [0x08, 0x00])
  let transport: Int
  if ipv6 {
    frame += [0x60, 0, 0, 0, 0, 0, 17, 64]
    frame += [UInt8](repeating: 0x20, count: 15) + [1]
    frame += [UInt8](repeating: 0x20, count: 15) + [2]
    transport = 14 + 40
  } else {
    frame += [0x45, 0, 0, 28, 0x12, 0x34, 0, 0, 64, 17, 0, 0]
    frame += [10, 0, 2, 15, 8, 8, 8, 8]
    transport = 14 + 20
  }
  let initialUdpLength = 8 + segmentBytes
  frame += [0x30, 0x39, 0, 53, UInt8(initialUdpLength >> 8), UInt8(initialUdpLength & 255), 0, 0]
  frame += (0..<payloadBytes).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
  return NetRxPacket(
    frame: frame, checksumStart: UInt16(transport), checksumOffset: checksumOffset,
    headerLength: UInt16(transport + 8), segmentSize: UInt16(segmentBytes))
}

private func soundUdp4(_ frame: [UInt8]) -> Bool {
  guard frame.count >= 42, frame[14] >> 4 == 4, frame[23] == 17 else { return false }
  let internet = Int(frame[14] & 15) * 4
  let transport = 14 + internet
  guard onesSum(frame[14..<(14 + internet)]) == 0xffff,
    Int(frame[16]) << 8 | Int(frame[17]) == frame.count - 14,
    Int(frame[transport + 4]) << 8 | Int(frame[transport + 5]) == frame.count - transport,
    frame[transport + 6] != 0 || frame[transport + 7] != 0
  else { return false }
  let length = UInt32(frame.count - transport)
  let initial = UInt32(half(frame, 26)) + UInt32(half(frame, 28))
    + UInt32(half(frame, 30)) + UInt32(half(frame, 32)) + 17 + length
  return onesSum(frame[transport...], initial) == 0xffff
}

@Test func virtioNetUdpSegmentationWritesIndependentDatagramsWithWholeChecksums() throws {
  let payload = 5_000
  let segment = 1_200
  let packet = udpSuperframe(payloadBytes: payload, segmentBytes: segment)
  let frames = try #require(packet.plainFrames())
  #expect(frames.count == 5)
  var joined: [UInt8] = []
  for (index, frame) in frames.enumerated() {
    #expect(frame.count == 42 + (index == 4 ? 200 : segment))
    #expect(soundUdp4(frame))
    // UDP segmentation emits complete datagrams, not IP fragments: the
    // fragment field remains the prototype's and every datagram can be
    // routed and delivered on its own.
    #expect(frame[20] & 0x3f == 0 && frame[21] == 0)
    joined += frame[42...]
  }
  #expect(joined == Array(packet.frame[42...]))
  let identifications = Set(frames.map { Int($0[18]) << 8 | Int($0[19]) })
  #expect(identifications.count == frames.count)

  // Exactly one segment is not a large packet, a TCP checksum field is not
  // a UDP checksum field, and ECN does not modify the UDP_L4 GSO type.
  #expect(udpSuperframe(payloadBytes: segment, segmentBytes: segment).plainFrames() == nil)
  #expect(
    udpSuperframe(payloadBytes: payload, segmentBytes: segment, checksumOffset: 16)
      .plainFrames() == nil)
  var ecn = NetTxPacket(
    frame: packet.frame, checksumStart: packet.checksumStart,
    checksumOffset: packet.checksumOffset, gsoType: 0x85,
    headerLength: packet.headerLength, segmentSize: packet.segmentSize)
  #expect(ecn.plainFrames() == nil)
  ecn.gsoType = 5
  #expect(ecn.plainFrames()?.count == frames.count)
}

@Test func virtioNetReceivePublishesUdpOnlyUnderTheMatchingFamilyUsoFeature() throws {
  let checksumBit: UInt64 = 1 << 1
  let uso4: UInt64 = 1 << 54
  let uso6: UInt64 = 1 << 55
  let mergeBit: UInt64 = 1 << 15
  let packet4 = udpSuperframe(payloadBytes: 2_700, segmentBytes: 1_000)
  let packet6 = udpSuperframe(payloadBytes: 2_700, segmentBytes: 1_000, ipv6: true)

  func receive(_ packet: NetRxPacket, features: UInt64) throws -> [UInt8]? {
    let profile = VirtioNetProfile(
      mac: netStation, mtu: 1500, pairs: 1, checksum: true, tso4: true, tso6: true,
      receiveChecksum: true, receiveUso4: true, receiveUso6: true, mergeable: true)
    let driver = try NetDriver(pairs: 1, profile: profile)
    try driver.start(features: NetDriver.everything | checksumBit | features | mergeBit)
    let buffer = driver.allocate(4_096)
    driver.post(0, [(buffer, 4_096, true)])
    driver.host.incomingPackets = [packet]
    driver.kick(0)
    driver.device.linkReady()
    guard driver.used(0) == 1 else { return nil }
    let usedLength = driver.usedLength(0, 0)
    return Array(driver.host.bytes[Int(buffer)..<(Int(buffer) + usedLength)])
  }

  func received(_ packet: NetRxPacket, features: UInt64) -> [UInt8]? {
    try? receive(packet, features: features)
  }

  let whole4 = try #require(received(packet4, features: uso4))
  #expect(whole4.count == 12 + packet4.frame.count)
  #expect(whole4[0] == 1 && whole4[1] == 5)
  #expect(Int(whole4[2]) | Int(whole4[3]) << 8 == Int(packet4.headerLength))
  #expect(Int(whole4[4]) | Int(whole4[5]) << 8 == Int(packet4.segmentSize))
  #expect(Int(whole4[6]) | Int(whole4[7]) << 8 == Int(packet4.checksumStart))
  #expect(Int(whole4[8]) | Int(whole4[9]) << 8 == Int(packet4.checksumOffset))

  // Same UDP_L4 wire type, opposite family: the split GUEST_USO bits decide
  // authority from the parsed frame bytes, not from the one GSO number.
  let segmented4 = try #require(received(packet4, features: uso6))
  #expect(segmented4.count < 12 + packet4.frame.count)
  #expect(segmented4[1] == 0)
  #expect(soundUdp4(Array(segmented4[12...])))
  #expect(received(packet6, features: uso6)?[1] == 5)
  #expect(received(packet6, features: uso4)?[1] == 0)
}

@Test func virtioNetUdpReceiveCompletionMatchesTheIndependentVirtioDriver() throws {
  let packet = udpSuperframe(payloadBytes: 2_700, segmentBytes: 1_000)
  let capabilities = NetReceiveSegmentationCapabilities(
    features: virtioNetGuestChecksumFeature | virtioNetGuestUso4Feature)
  let result = frameResult(
    true, 4_096, UInt32(12 + packet.frame.count), 1, 5,
    checksumOffload: true, receiveSegmentation: capabilities,
    segmentBytes: packet.segmentSize
  ) { at in
    at < packet.frame.count ? packet.frame[at] : nil
  }
  guard case .received(let bytes, offloads: let offloads, segmentSize: let segmentSize) = result
  else {
    Issue.record("the independent virtio-net driver rejected a valid UDP_L4 completion")
    return
  }
  #expect(bytes == packet.frame.count)
  #expect(offloads & 4 != 0)
  #expect(segmentSize == UInt32(packet.segmentSize))

  // The same bytes cannot borrow UDP authority across the family-specific
  // feature split or across a TCP checksum offset.
  let wrongFamily = frameResult(
    true, 4_096, UInt32(12 + packet.frame.count), 1, 5,
    checksumOffload: true,
    receiveSegmentation: NetReceiveSegmentationCapabilities(
      features: virtioNetGuestChecksumFeature | virtioNetGuestUso6Feature),
    segmentBytes: packet.segmentSize
  ) { at in at < packet.frame.count ? packet.frame[at] : nil }
  #expect(wrongFamily == .invalid)
}

/// UDP segmentation is a pure expansion of the one packet being written: its
/// cost is the prototype and output bytes, never anything the host sent before.
@Test func virtioNetUdpSegmentationCostDoesNotGrowWithOutputHistory() throws {
  let packet = udpSuperframe(payloadBytes: 12_000, segmentBytes: 1_200)
  var times: [UInt64] = []
  var visibleBytes = 0
  var start = receiveTimerNanoseconds()
  for round in 0..<1_000 {
    let frames = try #require(packet.plainFrames())
    // Read the datagrams back so the expansion is observable work rather
    // than an allocation the optimizer can discard.
    for frame in frames { visibleBytes += frame.count }
    if (round + 1) % 100 == 0 {
      let end = receiveTimerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  let samples = times.dropFirst()
  let half = samples.count / 2
  let early = try #require(samples.prefix(half).min())
  let late = try #require(samples.suffix(half).min())
  let best = try #require(times.min())
  print(
    "virtio-net UDP segmentation, 12000-byte prototypes: \(best / 100) ns per expansion; batches \(times)")
  #expect(visibleBytes > 1_000 * 12_000)
  #expect(late <= max(early * 2, 2_000_000))
}
