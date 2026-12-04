import FuzzCore
import TarwinIPC
import TarwinNet
import TarwinNetWire

/// Malformed-input harness for the network packet paths (Tarwin section 21,
/// section 34.1 networking suite): TCP and UDP receive decode, IP fragment
/// reassembly, ICMP decode, neighbor replies and the driver frame records.
///
/// Input layout: byte 0 selects the path, byte 1 carries its flags, the rest
/// is the packet, the record or a script of packets.
///
/// The oracle recomputes every length, range and checksum from the packet
/// bytes with its own arithmetic. The stack may drop anything; what it
/// accepts must be a packet a conforming sender could have sent, and every
/// range it reports must lie inside the bytes it was given.
public enum NetFuzz: FuzzTarget {
  public static let name = "net"
  public static let surface = "network-packet-paths"
  public static let maximumInputBytes = 2 + 4096
  public static let failureVocabulary = [
    "accepted-bad-ip-header", "accepted-fragment-as-whole", "accepted-wrong-protocol",
    "accepted-bad-transport-checksum", "accepted-bad-transport-header", "payload-outside-packet",
    "decoded-field-differs", "offload-report-changed-structure", "fragment-misreported",
    "reassembly-over-datagram-limit", "reassembly-over-byte-limit", "reassembled-not-whole",
    "unfragmented-packet-stored", "expiry-leaves-state", "fragments-not-reassembled",
    "reassembled-payload-differs", "icmp-accepted-bad-checksum", "icmp-range-wrong",
    "icmp-original-differs", "frame-not-canonical", "frame-range-wraps", "frame-zero-identity",
    "reply-misaddressed", "reply-to-self",
  ]

  static let mac: [UInt8] = [2, 0, 0, 0, 0, 1]
  static let peerMac: [UInt8] = [2, 0, 0, 0, 0, 9]

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    let syn = tcpHeader(
      flags: 2, options: [2, 4, 5, 180, 4, 2, 8, 10, 0, 0, 0, 1, 0, 0, 0, 0, 1, 3, 3, 7])
    let ack = tcpHeader(
      flags: 0x10, options: [1, 1, 5, 10, 0, 0, 0, 10, 0, 0, 0, 20], payload: Array("tarwin".utf8))
    for body in [syn, ack, tcpHeader(flags: 0x11), tcpHeader(flags: 4)] {
      out.append([0, 0] + repaired(ipv4(proto: 6, body)))
      out.append([0, 0] + repaired(ipv6(next: 6, body)))
    }
    out.append([0, 0] + repaired(ipv4(proto: 6, options: [1, 1, 1, 0], ack)))
    out.append([0, 1] + ipv4(proto: 6, ack))
    // Hop-by-hop then TCP: the supported extension chain.
    out.append([0, 1] + ipv6(next: 0, [6, 0, 1, 4, 0, 0, 0, 0] + ack))
    let datagram = udpHeader(Array("fragment me, a datagram of some length........".utf8))
    out.append([1, 0] + repaired(ipv4(proto: 17, datagram)))
    out.append([1, 0] + repaired(ipv6(next: 17, datagram)))
    out.append([1, 0] + ipv4(proto: 17, datagram))
    out.append([1, 0] + ipv6(next: 17, datagram))
    out.append([1, 0] + repaired(ipv4(proto: 17, fragment: 0x2000, datagram)))
    // Reassembly script: two fragments of one datagram, then a stranger.
    let whole = repaired(ipv4(proto: 17, datagram))
    let payload = Array(whole[20...])
    var script: [UInt8] = []
    for packet in [
      ipv4(proto: 17, id: 3, fragment: 0x2000, Array(payload[..<24])),
      ipv4(proto: 17, id: 3, fragment: 3, Array(payload[24...])),
      ipv4(proto: 17, id: 4, fragment: 0x2001, Array(payload[8..<16])), whole,
    ] {
      script += [UInt8(packet.count & 0xff), UInt8(packet.count >> 8), 1] + packet
    }
    out.append([2, 0] + script)
    // The same reassembly behavior over IPv6's fragment header.
    let whole6 = repaired(ipv6(next: 17, datagram))
    let payload6 = Array(whole6[40...])
    var script6: [UInt8] = []
    for packet in [
      ipv6Fragment(next: 17, id: 3, offset: 0, more: true, Array(payload6[..<24])),
      ipv6Fragment(next: 17, id: 3, offset: 24, more: false, Array(payload6[24...])),
      ipv6Fragment(next: 17, id: 4, offset: 8, more: true, Array(payload6[8..<16])), whole6,
    ] {
      script6 += [UInt8(packet.count & 0xff), UInt8(packet.count >> 8), 1] + packet
    }
    out.append([2, 0] + script6)
    for unit in [1, 2, 5] as [UInt8] { out.append([6, 0, 40, unit, 1, 2, 3, 4, 5, 6, 7, 8, 9]) }
    // High bit: the same ordered-fragment oracle over IPv6.
    for unit in [0x81, 0x82, 0x85] as [UInt8] { out.append([6, 0, 40, unit, 1, 2, 3, 4, 5, 6, 7, 8, 9]) }
    out.append([6, 0, 200, 1] + (0..<64).map { UInt8(truncatingIfNeeded: $0 &* 37) })
    out.append([6, 0, 200, 0x81] + (0..<64).map { UInt8(truncatingIfNeeded: $0 &* 37) })
    let original = repaired(ipv4(proto: 17, datagram))
    out.append([3, 0] + icmp(type: 3, code: 3, rest: [0, 0, 0, 0], body: original, v6: false))
    out.append([3, 0] + icmp(type: 3, code: 4, rest: [0, 0, 5, 0], body: original, v6: false))
    out.append([3, 0] + icmp(type: 11, code: 0, rest: [0, 0, 0, 0], body: Array(original[..<28]), v6: false))
    out.append([3, 0] + icmp(type: 8, code: 0, rest: [0, 1, 0, 2], body: [1, 2, 3], v6: false))
    let original6 = repaired(ipv6(next: 17, datagram))
    out.append([3, 1] + icmp(type: 1, code: 4, rest: [0, 0, 0, 0], body: original6, v6: true))
    out.append([3, 1] + icmp(type: 2, code: 0, rest: [0, 0, 5, 0], body: original6, v6: true))
    out.append([3, 1] + icmp(type: 128, code: 0, rest: [0, 1, 0, 2], body: [1, 2, 3], v6: true))
    if let frame = NetFrame(direction: .transmit, queue: 1, id: 5, epoch: 2, iova: 0x1000, bytes: 60)
    {
      out.append([4, 0] + recordBytes(frame.record()))
    }
    if let frame = NetFrame(
      direction: .transmit, queue: 0, id: 6, epoch: 2, iova: 0x2000, bytes: 9000, offloads: 3,
      segmentSize: 1448, scatterList: 0x8000, scatterVectors: 4)
    {
      out.append([4, 0] + recordBytes(frame.record()))
    }
    if let done = NetFrameDone(direction: .receive, queue: 1, id: 5, epoch: 2, bytes: 60, offloads: 1)
    {
      out.append([4, 1] + recordBytes(done.record()))
    }
    var arp = [UInt8](repeating: 0xff, count: 6) + peerMac + [8, 6, 0, 1, 8, 0, 6, 4, 0, 1]
    arp += peerMac + [192, 0, 2, 9] + [UInt8](repeating: 0, count: 6) + [192, 0, 2, 1]
    out.append([5, 0] + arp)
    out.append([5, 0] + arp + [UInt8](repeating: 0, count: 18))
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let mode = reader.u8() % 7
    let flags = reader.u8()
    var body = reader.rest()
    switch mode {
    case 0:
      if flags & 2 != 0 { repairChecksums(&body) }
      return tcp(body, validated: flags & 1 != 0)
    case 1:
      if flags & 2 != 0 { repairChecksums(&body) }
      return udp(body, validated: flags & 1 != 0)
    case 2: return script(body, repair: flags & 2 != 0)
    case 3: return icmpMessage(body, v6: flags & 1 != 0, repair: flags & 2 != 0)
    case 4: return frame(body, done: flags & 1 != 0)
    case 5: return neighbor(body, v6: flags & 1 != 0)
    default: return shuffled(body)
    }
  }

  /// Checks shared by both transports once the stack accepted `b`.
  static func ipChecks(_ b: [UInt8], proto: UInt8, v6: Bool, _ result: inout FuzzEvaluation)
    -> PlainLayout?
  {
    result.require((b.first ?? 0) >> 4 == (v6 ? 6 : 4), "accepted-bad-ip-header")
    guard let layout = plainLayout(b), layout.v6 == v6 else {
      result.fail("accepted-bad-ip-header")
      return nil
    }
    if v6 {
      // Behind extension headers the transport offset is the stack's to
      // find; the plain-layout checks apply only to a direct transport.
      return layout.proto == proto ? layout : nil
    }
    result.require(onesSum(b, 0..<layout.transport) == 0xffff, "accepted-bad-ip-header")
    result.require(be16(b, 6) & 0x3fff == 0, "accepted-fragment-as-whole")
    result.require(be16(b, 6) & 0x8000 == 0, "accepted-bad-ip-header")
    result.require(layout.proto == proto, "accepted-wrong-protocol")
    return layout
  }

  static func tcp(_ b: [UInt8], validated: Bool) -> FuzzEvaluation {
    guard let segment = tcpSegment(b, checksumValidated: validated) else {
      var result = FuzzEvaluation(outcome: "tcp-refused")
      result.require(tcpSegment(b, checksumValidated: false) == nil, "offload-report-changed-structure")
      return result
    }
    var result = FuzzEvaluation(outcome: "tcp-accepted")
    let v6 = segment.family == .v6
    result.edge("tcp:v6:\(v6):flags:\(segment.flags & 0x17):validated:\(validated)")
    result.edge(
      "tcp:options:\(segment.options.mss != nil):\(segment.options.scale != nil):\(segment.options.sackPermitted):\(min(segment.options.sacks.count, 2)):\(segment.options.timestamp != nil):\(min(segment.options.multipath.count, 2)):\(segment.options.fastOpenCookie != nil)"
    )
    result.edge("tcp:payload:\(segment.payload.isEmpty)")
    result.require(
      segment.payload.startIndex >= (v6 ? 60 : 40) && segment.payload.endIndex <= b.count
        && segment.payload.startIndex <= segment.payload.endIndex, "payload-outside-packet")
    result.require(segment.source.count == (v6 ? 16 : 4), "decoded-field-differs")
    if !validated {
      result.require(tcpSegment(b, checksumValidated: true) != nil, "offload-report-changed-structure")
    }
    guard let layout = ipChecks(b, proto: 6, v6: v6, &result) else {
      result.edge("tcp:extension-chain")
      return result
    }
    let at = layout.transport
    guard layout.end - at >= 20 else {
      result.fail("accepted-bad-transport-header")
      return result
    }
    let header = Int(b[at + 12] >> 4) * 4
    result.require(header >= 20 && at + header <= layout.end, "accepted-bad-transport-header")
    result.require(
      segment.payload.startIndex == at + header && segment.payload.endIndex == layout.end,
      "payload-outside-packet")
    result.require(
      Int(segment.sourcePort) == be16(b, at) && Int(segment.destinationPort) == be16(b, at + 2)
        && segment.sequence == be32(b, at + 4) && segment.ack == be32(b, at + 8)
        && segment.flags == b[at + 13] && Int(segment.window) == be16(b, at + 14)
        && segment.source.elementsEqual(b[layout.addresses.prefix(segment.source.count)]),
      "decoded-field-differs")
    if !validated { result.require(transportSumValid(b, layout), "accepted-bad-transport-checksum") }
    return result
  }

  static func udp(_ b: [UInt8], validated: Bool) -> FuzzEvaluation {
    let decoded = decodeUdp(b, checksumValidated: validated)
    guard case .accepted(let datagram) = decoded else {
      var result: FuzzEvaluation
      switch decoded {
      case .fragment:
        result = FuzzEvaluation(outcome: "udp-fragment")
        if (b.first ?? 0) >> 4 == 4 {
          result.require(be16(b, 6) & 0x3fff != 0, "fragment-misreported")
        }
      case .unsupported: result = FuzzEvaluation(outcome: "udp-unsupported")
      default: result = FuzzEvaluation(outcome: "udp-invalid")
      }
      if case .accepted = decodeUdp(b, checksumValidated: false) {
        result.fail("offload-report-changed-structure")
      }
      return result
    }
    var result = FuzzEvaluation(outcome: "udp-accepted")
    let v6 = datagram.family == .v6
    result.edge("udp:v6:\(v6):validated:\(validated):empty:\(datagram.length == 0)")
    result.require(
      datagram.payload >= (v6 ? 48 : 28) && datagram.length >= 0
        && datagram.payload + datagram.length <= b.count, "payload-outside-packet")
    if !validated {
      if case .accepted = decodeUdp(b, checksumValidated: true) {} else {
        result.fail("offload-report-changed-structure")
      }
    }
    guard let layout = ipChecks(b, proto: 17, v6: v6, &result) else {
      result.edge("udp:extension-chain")
      return result
    }
    let at = layout.transport
    guard layout.end - at >= 8 else {
      result.fail("accepted-bad-transport-header")
      return result
    }
    result.require(be16(b, at + 4) == layout.end - at, "accepted-bad-transport-header")
    result.require(
      datagram.payload == at + 8 && datagram.payload + datagram.length == layout.end,
      "payload-outside-packet")
    result.require(
      Int(datagram.sourcePort) == be16(b, at) && Int(datagram.destinationPort) == be16(b, at + 2),
      "decoded-field-differs")
    let absent = be16(b, at + 6) == 0
    result.edge("udp:checksum-absent:\(absent)")
    // RFC 8200: a UDP datagram over IPv6 always carries a checksum.
    if v6 { result.require(!absent, "accepted-bad-transport-checksum") }
    if !validated && !absent {
      result.require(transportSumValid(b, layout), "accepted-bad-transport-checksum")
    }
    return result
  }

  static let datagramLimit = 4
  static let byteLimit = 8192

  /// A script of length-prefixed packets with time steps, fed to one small
  /// reassembler so the limits are within a script's reach.
  static func script(_ body: [UInt8], repair: Bool) -> FuzzEvaluation {
    guard
      var reassembler = IpReassembler(
        maxDatagrams: datagramLimit, maxBytes: byteLimit, timeout: 1_000)
    else { return FuzzEvaluation(outcome: "reassembler-unavailable") }
    var result = FuzzEvaluation(outcome: "script")
    var reader = FuzzBytes(body)
    var now: UInt64 = 1
    var steps = 0
    var seen = ""
    while !reader.exhausted && steps < 24 {
      steps += 1
      let length = Int(reader.u16()) & 0x7ff
      let step = reader.u8()
      var packet = reader.take(length)
      if repair && packet.first.map({ $0 >> 4 == 4 }) == true && packet.count >= 20 {
        let header = min(Int(packet[0] & 15) * 4, packet.count)
        if header >= 20 {
          put16(&packet, 10, 0)
          put16(&packet, 10, 0xffff ^ onesSum(packet, 0..<header))
        }
      }
      now += UInt64(step & 0x7f) * 100
      if step & 0x80 != 0 { _ = reassembler.expire(at: now) }
      let before = (reassembler.datagrams, reassembler.bytesStored)
      let verdict = reassembler.input(packet, at: now)
      let tag: String
      switch verdict {
      case .notFragment:
        tag = "n"
        // Arrival may age out older fragments; it may not retain this packet.
        result.require(
          reassembler.datagrams <= before.0 && reassembler.bytesStored <= before.1,
          "unfragmented-packet-stored")
      case .fragment: tag = "f"
      case .complete(let whole):
        tag = "c"
        wholeChecks(whole, &result)
      case .invalid: tag = "i"
      case .unsupported: tag = "u"
      case .full: tag = "x"
      }
      if !seen.contains(tag) { seen += tag }
      result.edge("reassembly:\(tag):held:\(min(reassembler.datagrams, datagramLimit))")
      result.require(reassembler.datagrams <= datagramLimit, "reassembly-over-datagram-limit")
      result.require(reassembler.bytesStored <= byteLimit, "reassembly-over-byte-limit")
    }
    _ = reassembler.expire(at: .max)
    result.require(reassembler.datagrams == 0 && reassembler.bytesStored == 0, "expiry-leaves-state")
    result.outcome = "script:" + String(seen.sorted())
    result.edge("outcome:" + result.outcome)
    return result
  }

  /// A reassembled datagram must itself be a whole, unfragmented packet.
  static func wholeChecks(_ whole: [UInt8], _ result: inout FuzzEvaluation) {
    guard var fresh = IpReassembler(maxDatagrams: 1, maxBytes: 1, timeout: 1) else { return }
    result.require(fresh.input(whole, at: 0) == .notFragment, "reassembled-not-whole")
    if let layout = plainLayout(whole) {
      if layout.v6 {
        result.require(
          layout.end == whole.count && layout.proto != 44 && layout.transport == 40,
          "reassembled-not-whole")
      } else {
        result.require(
          layout.end == whole.count && be16(whole, 6) & 0x3fff == 0
            && onesSum(whole, 0..<layout.transport) == 0xffff, "reassembled-not-whole")
      }
    }
  }

  /// A known datagram cut into fragments and delivered in an order the
  /// input chooses, with repeats: it must come back whole exactly once. The
  /// high bit of the unit selector chooses IPv6; its low three bits choose
  /// the fragment width in units of eight bytes.
  static func shuffled(_ body: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(body)
    let size = 9 + Int(reader.u8())
    let unitSelector = reader.u8()
    let v6 = unitSelector & 0x80 != 0
    let unit = 8 * (1 + Int(unitSelector & 7))
    let order = reader.rest()
    let payload = (0..<size).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ size) }
    let whole = repaired(
      v6 ? ipv6(next: 17, udpHeader(payload)) : ipv4(proto: 17, id: 77, udpHeader(payload)))
    let headerBytes = v6 ? 40 : 20
    let data = Array(whole[headerBytes...])
    var pieces: [[UInt8]] = []
    var at = 0
    while at < data.count {
      let end = min(at + unit, data.count)
      let more = end < data.count
      if v6 {
        pieces.append(
          ipv6Fragment(next: 17, id: 77, offset: at, more: more, Array(data[at..<end])))
      } else {
        pieces.append(
          ipv4(
            proto: 17, id: 77, fragment: (more ? 0x2000 : 0) | UInt16(at / 8),
            Array(data[at..<end])))
      }
      at = end
    }
    var result = FuzzEvaluation(outcome: "shuffle")
    guard pieces.count > 1, var reassembler = IpReassembler() else {
      result.outcome = "shuffle-single"
      result.edge("outcome:shuffle-single")
      return result
    }
    result.edge("shuffle:v6:\(v6):pieces:\(min(pieces.count, 6)):repeats:\(order.count > pieces.count)")
    var delivered = Set<Int>()
    var completed: [UInt8]?
    var sequence = order.map { Int($0) % pieces.count }
    sequence += Array(0..<pieces.count)
    for index in sequence where completed == nil {
      delivered.insert(index)
      switch reassembler.input(pieces[index], at: 5) {
      case .complete(let bytes):
        completed = bytes
        result.require(delivered.count == pieces.count, "reassembled-payload-differs")
      case .fragment: result.require(delivered.count < pieces.count, "fragments-not-reassembled")
      default: result.fail("fragments-not-reassembled")
      }
    }
    guard let completed else {
      result.fail("fragments-not-reassembled")
      return result
    }
    wholeChecks(completed, &result)
    result.require(
      completed == whole && completed[headerBytes...].elementsEqual(data),
      "reassembled-payload-differs")
    if case .accepted(let datagram) = decodeUdp(completed) {
      result.require(datagram.length == size, "reassembled-payload-differs")
    } else {
      result.fail("reassembled-payload-differs")
    }
    result.require(reassembler.datagrams == 0 && reassembler.bytesStored == 0, "expiry-leaves-state")
    return result
  }

  static func icmpMessage(_ raw: [UInt8], v6: Bool, repair: Bool) -> FuzzEvaluation {
    var b = raw
    let pseudo: UInt32 =
      v6 ? onesSum(icmpV6Source + icmpV6Destination, 0..<32) + UInt32(b.count) + 58 : 0
    if repair && b.count >= 4 {
      put16(&b, 2, 0)
      put16(&b, 2, 0xffff ^ onesSum(b, 0..<b.count, pseudo))
    }
    let sumValid = onesSum(b, 0..<b.count, pseudo) == 0xffff
    var result = FuzzEvaluation(outcome: "icmp-refused")
    if let (error, embedded) = icmpError(
      b, v6: v6, v6Source: icmpV6Source, v6Destination: icmpV6Destination)
    {
      result = FuzzEvaluation(outcome: "icmp-error")
      let kind: String
      switch error.kind {
      case .fragmentationNeeded: kind = "too-big"
      case .other: kind = "other"
      case .timeExceeded: kind = "time"
      case .portUnreachable: kind = "port"
      default: kind = "unreachable"
      }
      result.edge("icmp:v6:\(v6):\(kind):ports:\(error.sourcePort != nil)")
      result.require(sumValid, "icmp-accepted-bad-checksum")
      let width = v6 ? 16 : 4
      let minimum = v6 ? 40 : 20
      result.require(embedded == b.count - 8 && embedded >= minimum, "icmp-range-wrong")
      result.require(
        (error.family == .v6) == v6 && (error.originalFamily == .v6) == v6
          && error.originalSource.count == width && error.originalDestination.count == width,
        "icmp-original-differs")
      if b.count >= 8 + minimum {
        let source = v6 ? 16 : 20
        result.require(
          error.originalSource.elementsEqual(b[source..<source + width])
            && error.originalDestination.elementsEqual(b[source + width..<source + 2 * width]),
          "icmp-original-differs")
      }
    }
    if let echo = icmpEcho(b, v6: v6, v6Source: icmpV6Source, v6Destination: icmpV6Destination) {
      if result.outcome == "icmp-error" { result.fail("icmp-range-wrong") }
      result = FuzzEvaluation(outcome: "icmp-echo", edges: result.edges, failures: result.failures)
      result.edge("icmp:echo:v6:\(v6):request:\(echo.request)")
      result.require(sumValid, "icmp-accepted-bad-checksum")
      result.require(
        echo.body.startIndex == 8 && echo.body.endIndex == b.count
          && Int(echo.identifier) == be16(b, 4) && Int(echo.sequence) == be16(b, 6),
        "icmp-range-wrong")
      let expected: UInt8 = v6 ? (echo.request ? 128 : 129) : (echo.request ? 8 : 0)
      result.require(b[0] == expected && b[1] == 0, "icmp-original-differs")
    }
    return result
  }

  static func recordBytes(_ record: borrowing RingRecord) -> [UInt8] {
    var writer = FuzzWriter()
    for index in 0..<32 { writer.u32(record.words[index]) }
    return writer.bytes
  }

  static func frame(_ body: [UInt8], done: Bool) -> FuzzEvaluation {
    var reader = FuzzBytes(body)
    var record = RingRecord()
    for index in 0..<32 { record.words[index] = reader.u32() }
    let image = recordBytes(record)
    if done {
      guard let frame = NetFrameDone(record: record) else {
        return FuzzEvaluation(outcome: "done-refused")
      }
      var result = FuzzEvaluation(outcome: "done-accepted")
      result.edge("done:offloads:\(frame.offloads)")
      result.require(recordBytes(frame.record()) == image, "frame-not-canonical")
      result.require(frame.id != 0 && frame.epoch != 0, "frame-zero-identity")
      return result
    }
    guard let frame = NetFrame(record: record) else { return FuzzEvaluation(outcome: "frame-refused") }
    var result = FuzzEvaluation(outcome: "frame-accepted")
    result.edge("frame:\(frame.direction.rawValue):offloads:\(frame.offloads):scatter:\(frame.scatterVectors != 0)")
    result.require(recordBytes(frame.record()) == image, "frame-not-canonical")
    result.require(frame.id != 0 && frame.epoch != 0, "frame-zero-identity")
    let (_, wraps) = frame.iova.addingReportingOverflow(UInt64(max(frame.bytes, 1)) - 1)
    let (_, listWraps) = frame.scatterList.addingReportingOverflow(
      UInt64(max(frame.scatterVectors, 1)) * 16 - 1)
    result.require(!wraps && frame.bytes != 0, "frame-range-wraps")
    result.require(frame.scatterVectors == 0 || !listWraps, "frame-range-wraps")
    return result
  }

  static func neighbor(_ b: [UInt8], v6: Bool) -> FuzzEvaluation {
    let address: [UInt8] = v6 ? icmpV6Destination : [192, 0, 2, 1]
    guard let interface = NeighborInterface(mac: mac, address: address) else {
      return FuzzEvaluation(outcome: "interface-unavailable")
    }
    guard let reply = interface.reply(b) else { return FuzzEvaluation(outcome: "neighbor-silent") }
    var result = FuzzEvaluation(outcome: "neighbor-reply")
    result.edge("neighbor:v6:\(v6)")
    result.require(
      reply.count >= 14 && b.count >= 14 && reply[0..<6].elementsEqual(b[6..<12])
        && reply[6..<12].elementsEqual(mac), "reply-misaddressed")
    result.require(b.count >= 12 && !b[6..<12].elementsEqual(mac), "reply-to-self")
    return result
  }
}
