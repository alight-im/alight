import TarwinDebugImage
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func wireNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func mac(_ b0: UInt64, _ b1: UInt64, _ b2: UInt64, _ b3: UInt64, _ b4: UInt64, _ b5: UInt64)
  -> DebugMacAddress
{
  b0 << 40 | b1 << 32 | b2 << 24 | b3 << 16 | b4 << 8 | b5
}

private func ip(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 {
  a << 24 | b << 16 | c << 8 | d
}

/// One complete Ethernet/IPv4/TCP frame emitted through the wire writers.
private func wireFrame(payloadBytes: Int) -> [UInt8] {
  let payloadBase = 14 + 20 + 20
  var frame = [UInt8](repeating: 0, count: payloadBase + payloadBytes)
  let local = mac(0x02, 0, 0, 0, 0, 1)
  let peer = mac(0x02, 0, 0, 0, 0, 2)
  writeDebugEthernetHeader(
    destination: peer, source: local, etherType: DebugEtherType.ipv4
  ) { frame[Int($0)] = $1 }
  let payload: (UInt64) -> UInt8 = { UInt8((Int($0) * 31 + 7) & 0xff) }
  #expect(
    writeDebugTCPHeader(
      sourcePort: 49_000, destinationPort: 2159, sequence: 0x1020_3040,
      acknowledgement: 0xa0b0_c0d0, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      window: 4096, source: ip(10, 0, 2, 15), destination: ip(10, 0, 2, 2),
      payloadBytes: UInt64(payloadBytes), payload: payload
    ) { frame[Int($0) + 34] = $1 })
  for index in 0..<payloadBytes { frame[payloadBase + index] = payload(UInt64(index)) }
  #expect(
    writeDebugIPv4Header(
      source: ip(10, 0, 2, 15), destination: ip(10, 0, 2, 2), proto: 6,
      identification: 0x3456, timeToLive: 64,
      payloadBytes: UInt64(20 + payloadBytes)
    ) { frame[Int($0) + 14] = $1 })
  return frame
}

private func parseFrame(_ frame: [UInt8])
  -> (DebugEthernetFrame, DebugIPv4Packet, DebugTCPSegment)?
{
  guard let ethernet = parseDebugEthernetFrame(length: UInt64(frame.count), byte: { frame[Int($0)] })
  else { return nil }
  guard ethernet.etherType == DebugEtherType.ipv4,
    let ipv4 = parseDebugIPv4Packet(length: ethernet.payloadBytes, byte: {
      frame[Int($0 + ethernet.payloadOffset)]
    })
  else { return nil }
  guard ipv4.proto == 6,
    let tcp = parseDebugTCPSegment(
      length: ipv4.payloadBytes, source: ipv4.source, destination: ipv4.destination,
      byte: { frame[Int($0 + ethernet.payloadOffset + ipv4.payloadOffset)] })
  else { return nil }
  return (ethernet, ipv4, tcp)
}

@Test
func networkWireHeadersRoundTripAndPayloadIsProtected() {
  let payloadBytes = 173
  let frame = wireFrame(payloadBytes: payloadBytes)
  guard let (ethernet, ipv4, tcp) = parseFrame(frame) else {
    Issue.record("emitted frame did not parse")
    return
  }
  #expect(debugMacByte(ethernet.destination, 0) == 0x02)
  #expect(debugMacByte(ethernet.destination, 5) == 0x02)
  #expect(debugMacByte(ethernet.source, 5) == 0x01)
  #expect(ipv4.source == ip(10, 0, 2, 15))
  #expect(ipv4.destination == ip(10, 0, 2, 2))
  #expect(ipv4.timeToLive == 64)
  #expect(tcp.sourcePort == 49_000)
  #expect(tcp.destinationPort == 2159)
  #expect(tcp.sequence == 0x1020_3040)
  #expect(tcp.acknowledgement == 0xa0b0_c0d0)
  #expect(tcp.flags & (DebugTCPFlag.psh | DebugTCPFlag.ack) == DebugTCPFlag.psh | DebugTCPFlag.ack)
  #expect(tcp.window == 4096)
  #expect(tcp.payloadBytes == UInt64(payloadBytes))
  let base = Int(ethernet.payloadOffset + ipv4.payloadOffset + tcp.payloadOffset)
  for index in 0..<payloadBytes {
    #expect(frame[base + index] == UInt8((index * 31 + 7) & 0xff))
  }
}

@Test
func networkWireRefusesCorruptionTruncationAndMalformedFragments() {
  let frame = wireFrame(payloadBytes: 97)
  #expect(parseFrame(frame) != nil)

  var truncated = frame
  truncated.removeLast()
  #expect(parseFrame(truncated) == nil)

  // A one-bit payload error invalidates the TCP checksum before the byte is
  // exposed to the debugger byte pump.
  var payloadError = frame
  payloadError[payloadError.count - 1] ^= 1
  #expect(parseFrame(payloadError) == nil)

  // A one-bit IPv4 header error invalidates the header checksum.
  var ipError = frame
  ipError[14 + 8] ^= 1
  #expect(parseFrame(ipError) == nil)

  // A well-formed fragment now parses as fragment metadata rather than as a
  // complete datagram. The endpoint's reassembly cache is responsible for
  // ensuring transport input never sees the piece directly. A TCP payload of
  // 108 bytes makes the 128-byte fragmented Internet payload a multiple of
  // eight, as a nonfinal fragment requires.
  var fragment = wireFrame(payloadBytes: 108)
  fragment[14 + 6] = 0x20
  fragment[14 + 7] = 0
  fragment[14 + 10] = 0
  fragment[14 + 11] = 0
  let sum = debugInternetChecksum(bytes: 20) { fragment[Int($0) + 14] }
  fragment[14 + 10] = UInt8(sum >> 8)
  fragment[14 + 11] = UInt8(sum & 0xff)
  guard let ethernet = parseDebugEthernetFrame(length: UInt64(fragment.count), byte: { fragment[Int($0)] }),
    let ipv4 = parseDebugIPv4Packet(length: ethernet.payloadBytes, byte: {
      fragment[Int($0 + ethernet.payloadOffset)]
    })
  else {
    Issue.record("well-formed fragment metadata did not parse")
    return
  }
  #expect(ipv4.fragmented)
  #expect(ipv4.moreFragments)
  #expect(ipv4.fragmentOffset == 0)

  // A nonfinal fragment whose payload is not a multiple of eight bytes
  // cannot occupy the fragment offset grammar and remains malformed.
  var badFragment = frame
  badFragment[14 + 6] = 0x20
  badFragment[14 + 10] = 0
  badFragment[14 + 11] = 0
  let badSum = debugInternetChecksum(bytes: 20) { badFragment[Int($0) + 14] }
  badFragment[14 + 10] = UInt8(badSum >> 8)
  badFragment[14 + 11] = UInt8(badSum & 0xff)
  #expect(parseFrame(badFragment) == nil)
}

@Test
func arpPacketRoundTripsAndWrongShapesAreRefused() {
  var packet = [UInt8](repeating: 0, count: 28)
  let sender = mac(0x02, 0xaa, 0xbb, 0xcc, 0xdd, 0xee)
  let target = mac(0x02, 1, 2, 3, 4, 5)
  writeDebugArpPacket(
    operation: .reply, senderMAC: sender, senderIPv4: ip(192, 0, 2, 1),
    targetMAC: target, targetIPv4: ip(192, 0, 2, 2)
  ) { packet[Int($0)] = $1 }
  guard let parsed = parseDebugArpPacket(length: UInt64(packet.count), byte: { packet[Int($0)] })
  else {
    Issue.record("emitted ARP packet did not parse")
    return
  }
  #expect(parsed.operation == .reply)
  #expect(parsed.senderMAC == sender)
  #expect(parsed.senderIPv4 == ip(192, 0, 2, 1))
  #expect(parsed.targetMAC == target)
  #expect(parsed.targetIPv4 == ip(192, 0, 2, 2))

  var wrongHardware = packet
  wrongHardware[1] = 2
  #expect(parseDebugArpPacket(length: UInt64(wrongHardware.count), byte: { wrongHardware[Int($0)] }) == nil)
  #expect(parseDebugArpPacket(length: 27, byte: { packet[Int($0)] }) == nil)
  // Ethernet minimum-frame padding does not change the fixed ARP message.
  var padded = packet
  padded += [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  #expect(parseDebugArpPacket(length: UInt64(padded.count), byte: { padded[Int($0)] }) == parsed)
}

private func icmpTCPErrorMessage(
  type: UInt8, code: UInt8, quote: [UInt8],
  unused: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0)
) -> [UInt8] {
  var icmp = [UInt8](repeating: 0, count: 8 + quote.count)
  icmp[0] = type
  icmp[1] = code
  icmp[4] = unused.0
  icmp[5] = unused.1
  icmp[6] = unused.2
  icmp[7] = unused.3
  for index in 0..<quote.count { icmp[8 + index] = quote[index] }
  let checksum = debugInternetChecksum(bytes: UInt64(icmp.count)) { icmp[Int($0)] }
  icmp[2] = UInt8(checksum >> 8)
  icmp[3] = UInt8(checksum & 0xff)
  return icmp
}

@Test
func icmpTCPErrorParsingValidatesTheQuoteBeforeExposingDemultiplexing() {
  let frame = wireFrame(payloadBytes: 32)
  var quote: [UInt8] = []
  for index in 0..<28 { quote.append(frame[14 + index]) }

  let fragmentationNeeded = icmpTCPErrorMessage(
    type: 3, code: 4, quote: quote, unused: (0, 0, 5, 120))
  guard let parsed = parseDebugICMPv4TCPError(
    length: UInt64(fragmentationNeeded.count), byte: { fragmentationNeeded[Int($0)] })
  else {
    Issue.record("valid TCP ICMP error did not parse")
    return
  }
  #expect(parsed.type == 3)
  #expect(parsed.code == 4)
  #expect(parsed.nextHopMTU == 1_400)
  #expect(parsed.source == ip(10, 0, 2, 15))
  #expect(parsed.destination == ip(10, 0, 2, 2))
  #expect(parsed.identification == 0x3456)
  #expect(parsed.headerBytes == 20)
  #expect(parsed.typeOfService == 0)
  #expect(parsed.timeToLive == 64)
  #expect(parsed.fragmentField == 0x4000)
  #expect(parsed.totalBytes == 72)
  #expect(parsed.sourcePort == 49_000)
  #expect(parsed.destinationPort == 2_159)
  #expect(parsed.sequence == 0x1020_3040)

  // Source Quench is still a parseable historical error form even though
  // RFC 9293 requires the TCP endpoint to discard it without action.
  let quench = icmpTCPErrorMessage(type: 4, code: 0, quote: quote)
  #expect(
    parseDebugICMPv4TCPError(length: UInt64(quench.count), byte: { quench[Int($0)] })?.type == 4)

  var damagedOuter = icmpTCPErrorMessage(type: 3, code: 3, quote: quote)
  damagedOuter[2] ^= 1
  #expect(
    parseDebugICMPv4TCPError(length: UInt64(damagedOuter.count), byte: { damagedOuter[Int($0)] }) == nil)
  let shortQuote = icmpTCPErrorMessage(type: 3, code: 3, quote: Array(quote.prefix(27)))
  #expect(
    parseDebugICMPv4TCPError(length: UInt64(shortQuote.count), byte: { shortQuote[Int($0)] }) == nil)
  let noisyUnused = icmpTCPErrorMessage(type: 3, code: 3, quote: quote, unused: (1, 0, 0, 0))
  #expect(
    parseDebugICMPv4TCPError(length: UInt64(noisyUnused.count), byte: { noisyUnused[Int($0)] }) == nil)
  let noisyMTU = icmpTCPErrorMessage(type: 3, code: 4, quote: quote, unused: (1, 0, 5, 120))
  #expect(
    parseDebugICMPv4TCPError(length: UInt64(noisyMTU.count), byte: { noisyMTU[Int($0)] }) == nil)
  let unassignedCode = icmpTCPErrorMessage(type: 3, code: 16, quote: quote)
  #expect(
    parseDebugICMPv4TCPError(length: UInt64(unassignedCode.count), byte: { unassignedCode[Int($0)] }) == nil)
  let parameterProblem = icmpTCPErrorMessage(type: 12, code: 0, quote: quote)
  #expect(
    parseDebugICMPv4TCPError(length: UInt64(parameterProblem.count), byte: { parameterProblem[Int($0)] })?.type == 12)

  // Damage inside the quoted IPv4 header is not made trustworthy again by a
  // correct outer ICMP checksum: the inner header checksum must prove it.
  var badHeaderQuote = quote
  badHeaderQuote[8] ^= 1
  let badHeader = icmpTCPErrorMessage(type: 3, code: 3, quote: badHeaderQuote)
  #expect(
    parseDebugICMPv4TCPError(length: UInt64(badHeader.count), byte: { badHeader[Int($0)] }) == nil)

  // A quote whose Internet protocol is not TCP has no TCP demultiplexing
  // evidence even if its first eight payload bytes happen to fit the field
  // positions.
  var udpQuote = quote
  udpQuote[9] = 17
  udpQuote[10] = 0
  udpQuote[11] = 0
  let quoteChecksum = debugInternetChecksum(bytes: 20) { udpQuote[Int($0)] }
  udpQuote[10] = UInt8(quoteChecksum >> 8)
  udpQuote[11] = UInt8(quoteChecksum & 0xff)
  let nonTCP = icmpTCPErrorMessage(type: 3, code: 3, quote: udpQuote)
  #expect(
    parseDebugICMPv4TCPError(length: UInt64(nonTCP.count), byte: { nonTCP[Int($0)] }) == nil)
}

@Test
func wireParsingIsOnePassAtFrameScale() {
  func passCost(_ payloadBytes: Int) -> (nanosecondsPerByte: Double, checksumReads: UInt64) {
    let frame = wireFrame(payloadBytes: payloadBytes)
    // Parsing once outside the clock also proves the frame before measurement.
    #expect(parseFrame(frame) != nil)
    var checksumReads: UInt64 = 0
    let iterations = 600
    let start = wireNanoseconds()
    var accepted = 0
    for _ in 0..<iterations {
      if let (ethernet, ipv4, _) = parseFrame(frame) {
        checksumReads &+= ipv4.payloadBytes
        accepted += ipv4.proto == 6 && ethernet.etherType == DebugEtherType.ipv4 ? 1 : 0
      }
    }
    let elapsed = wireNanoseconds() - start
    #expect(accepted == iterations)
    return (Double(elapsed) / Double(iterations * max(payloadBytes, 1)), checksumReads)
  }

  let small = passCost(64)
  let large = passCost(1200)
  print(
    "debug network wire parse: small \(small.nanosecondsPerByte) ns/payload byte, "
      + "large \(large.nanosecondsPerByte) ns/payload byte")
  // Cost per input byte must not rise as the bounded frame grows; a checksum
  // implemented as nested passes or a rescan would. The factor is generous to
  // a shared machine because fixed header work dominates the small frame.
  #expect(large.nanosecondsPerByte < small.nanosecondsPerByte * 4)
  #expect(large.checksumReads == 600 * (1200 + 20))
}
