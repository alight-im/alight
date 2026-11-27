import FuzzCore
import TarwinNet

/// Malformed-input harness for the packet access the network filter hooks
/// offer (Tarwin sections 21.3, 27.3 and 34.1). A malformed packet is still
/// a hook hit; what may never happen is a read outside the packet, an access
/// width outside one, two, four or eight bytes, or a scalar context that does
/// not match the hit. The target exercises both public hook contexts with
/// raw and shaped hostile offsets and widths.
///
/// Input layout: byte 0 selects the packet or endpoint context and, for a
/// packet filter, its direction. Byte 1 carries two shaping bits for each of
/// four reads. Each read then has a little-endian index and width word; the
/// remaining bytes are the packet.
public enum NetFilterFuzz: FuzzTarget {
  public static let name = "net-filter"
  public static let surface = "network-filter-packet-access"
  public static let maximumInputBytes = 2 + 4 * 16 + 256
  public static let failureVocabulary = [
    "byte-count-differs", "scalar-context-differs", "read-wrong-width",
    "read-outside-packet", "read-inside-packet-refused", "read-not-big-endian",
    "packet-memory-changed",
  ]

  static let validWidths: [UInt64] = [1, 2, 4, 8]
  static let invalidWidths: [UInt64] = [0, 3, 5, 7, 9, 16, 0x8000_0000, .max]

  struct ReadCase {
    var index: UInt64
    var width: UInt64
    var rawIndex: UInt64
    var rawWidth: UInt64
    var mode: UInt8
  }

  static func input(
    control: UInt8, shape: UInt8, reads: [(UInt64, UInt64)], packet: [UInt8]
  ) -> [UInt8] {
    var writer = FuzzWriter()
    writer.u8(control)
    writer.u8(shape)
    for index in 0..<4 {
      let read = index < reads.count ? reads[index] : (0, 0)
      writer.u64(read.0)
      writer.u64(read.1)
    }
    writer.append(packet)
    return writer.bytes
  }

  public static func seeds() -> [[UInt8]] {
    let packet: [UInt8] = [
      0x45, 0, 0, 0x1c, 0, 1, 0, 0, 64, 17, 0, 0,
      192, 0, 2, 1, 192, 0, 2, 2, 0x12, 0x34, 0x56, 0x78, 0x9a, 0xbc, 0,
    ]
    var out: [[UInt8]] = []
    // Four in-range big-endian reads of each architectural width on ingress.
    out.append(
      input(
        control: 0, shape: 0b01_01_01_01,
        reads: [(0, 0), (1, 1), (2, 2), (4, 3)], packet: packet))
    // The same hits on egress, then on an endpoint filter.
    out.append(
      input(
        control: 2, shape: 0b01_01_01_01,
        reads: [(0, 0), (1, 1), (2, 2), (4, 3)], packet: packet))
    out.append(
      input(
        control: 1, shape: 0b01_01_01_01,
        reads: [(12, 2), (16, 2), (20, 1), (22, 3)], packet: packet))
    // End-of-packet geometry: exact fits, one past the end, and a range that
    // begins inside but ends outside.
    out.append(
      input(
        control: 0, shape: 0b10_10_10_10,
        reads: [(0, 0), (1, 1), (2, 2), (3, 3)], packet: packet))
    // Raw hostile words: invalid widths and indexes at the ends of UInt64.
    out.append(
      input(
        control: 0, shape: 0,
        reads: [(0, 0), (1, 3), (.max, 1), (UInt64(packet.count) + 1, 1)],
        packet: packet))
    out.append(input(control: 1, shape: 0, reads: [(0, 1)], packet: []))
    // Invalid widths near and beyond the packet, shaped so mutations keep
    // visiting the boundary rather than only the zero case.
    out.append(
      input(
        control: 1, shape: 0b11_11_11_11,
        reads: [(0, 0), (1, 1), (2, 2), (3, 3)], packet: packet))
    return out
  }

  static func shaped(_ rawIndex: UInt64, _ rawWidth: UInt64, mode: UInt8, packetBytes: Int)
    -> (index: UInt64, width: UInt64)
  {
    let count = UInt64(packetBytes)
    switch mode & 3 {
    case 1:
      let width = validWidths[Int(rawWidth & 3)]
      return (rawIndex % (count + 1), width)
    case 2:
      let width = validWidths[Int(rawWidth & 3)]
      let base = count >= width ? count - width : 0
      let choice = rawIndex & 3
      // The four positions are exact fit, one too far, at the end, and one
      // before the end. The small count means this cannot overflow.
      return (base + UInt64(choice), width)
    case 3:
      let width = invalidWidths[Int(rawWidth % UInt64(invalidWidths.count))]
      return (rawIndex % (count + 2), width)
    default:
      return (rawIndex, rawWidth)
    }
  }

  /// The oracle's own bounded network-order read.
  static func expected(_ packet: [UInt8], index: UInt64, width: UInt64) -> UInt64? {
    guard validWidths.contains(width), index <= UInt64(packet.count),
      width <= UInt64(packet.count) - index
    else { return nil }
    var value: UInt64 = 0
    var offset: UInt64 = 0
    while offset < width {
      value = (value << 8) | UInt64(packet[Int(index + offset)])
      offset += 1
    }
    return value
  }

  static func checkRead(
    _ result: inout FuzzEvaluation, packet: [UInt8], read: ReadCase, got: UInt64?,
    ordinal: Int
  ) {
    let want = expected(packet, index: read.index, width: read.width)
    let widthValid = validWidths.contains(read.width)
    result.edge(
      "read:\(min(ordinal, 3)):width-valid:\(widthValid):hit:\(want != nil):mode:\(read.mode & 3)"
    )
    if want == nil, got != nil {
      result.fail(widthValid ? "read-outside-packet" : "read-wrong-width")
    }
    if want != nil, got == nil { result.fail("read-inside-packet-refused") }
    if let want, let got, want != got { result.fail("read-not-big-endian") }
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let control = reader.u8()
    let shape = reader.u8()
    var rawReads: [(UInt64, UInt64)] = []
    for _ in 0..<4 { rawReads.append((reader.u64(), reader.u64())) }
    let packet = reader.rest()
    let before = packet
    let endpointContext = control & 1 != 0
    let direction: PacketFilterDirection = control & 2 != 0 ? .egress : .ingress

    var reads: [ReadCase] = []
    for (ordinal, raw) in rawReads.enumerated() {
      let mode = shape >> UInt8(ordinal * 2) & 3
      let shapedValue = shaped(raw.0, raw.1, mode: mode, packetBytes: packet.count)
      reads.append(
        ReadCase(
          index: shapedValue.index, width: shapedValue.width, rawIndex: raw.0,
          rawWidth: raw.1, mode: mode))
    }

    // Distinct nonzero scalar facts derived from the input, so a context
    // that drops or reorders lanes is visible without depending on host
    // addresses or time.
    let transport = UInt8((control >> 2) & 0x3f)
    let interface = UInt32(control) &+ 1
    let endpoint = UInt64(control) << 32 | UInt64(packet.count) &+ 1
    let flow = UInt64(control) << 56 | UInt64(packet.count) << 8 | 0x5a

    var result = FuzzEvaluation(
      outcome: endpointContext ? "endpoint-filter" : "packet-filter")
    result.edge(
      endpointContext
        ? "context:endpoint"
        : "context:packet:direction:\(direction == .ingress ? "ingress" : "egress")")
    result.edge("packet:empty:\(packet.isEmpty):length:\(min(packet.count / 32, 8))")

    packet.withUnsafeBytes { raw in
      let view = PacketBytes(raw)
      if endpointContext {
        let context = EndpointFilterContext(
          endpoint: endpoint, bytes: view, transportProtocol: transport, flow: flow)
        result.require(context.byteCount == UInt64(packet.count), "byte-count-differs")
        result.require(
          context.endpoint == endpoint && context.transportProtocol == transport
            && context.flow == flow,
          "scalar-context-differs")
        for (ordinal, read) in reads.enumerated() {
          checkRead(
            &result, packet: packet, read: read,
            got: context.read(at: read.index, width: read.width), ordinal: ordinal)
        }
      } else {
        let context = PacketFilterContext(
          interface: interface, direction: direction, bytes: view,
          transportProtocol: transport, flow: flow)
        result.require(context.byteCount == UInt64(packet.count), "byte-count-differs")
        result.require(
          context.interface == interface && context.direction == direction
            && context.transportProtocol == transport && context.flow == flow,
          "scalar-context-differs")
        for (ordinal, read) in reads.enumerated() {
          checkRead(
            &result, packet: packet, read: read,
            got: context.read(at: read.index, width: read.width), ordinal: ordinal)
        }
      }
    }
    result.require(packet == before, "packet-memory-changed")
    return result
  }
}
