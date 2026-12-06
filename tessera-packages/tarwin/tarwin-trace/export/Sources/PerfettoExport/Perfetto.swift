// The trace service emits standard perfetto.protos.Trace packets, not JSON
// pretending to be Perfetto. Strings are not interned; packets do not depend on earlier incremental state.
func varint(_ out: inout [UInt8], _ word: UInt64) {
  var n = word
  while n >= 128 {
    out.append(UInt8((n & 127) | 128))
    n = n >> 7
  }
  out.append(UInt8(n))
}
func integerField(_ out: inout [UInt8], _ field: UInt64, _ word: UInt64) {
  varint(&out, field << 3)
  varint(&out, word)
}
func dataField(_ out: inout [UInt8], _ field: UInt64, _ data: [UInt8]) {
  varint(&out, (field << 3) | 2)
  varint(&out, UInt64(data.count))
  for byte in data { out.append(byte) }
}
func fixed64Field(_ out: inout [UInt8], _ field: UInt64, _ word: UInt64) {
  varint(&out, (field << 3) | 1)
  for index in 0..<8 { out.append(UInt8((word >> (index * 8)) & 255)) }
}
func wrapPacket(_ packet: [UInt8]) -> [UInt8] {
  var out: [UInt8] = []
  dataField(&out, 1, packet)
  return out
}
/// A sequence-level Perfetto data-loss marker. Value 1 is the protocol's
/// bare `DATA_LOSS_PRESENT`: evidence was lost, with no more specific buffer
/// corruption or overwrite cause attributable by this exporter. The packet is
/// deliberately sequence metadata rather than an invented timestamped event:
/// malformed input evidence does not carry a trustworthy time.
public func perfettoLossMarker(sequence: UInt32 = 1) -> [UInt8] {
  var packet: [UInt8] = []
  integerField(&packet, 10, UInt64(sequence))  // trusted_packet_sequence_id
  integerField(&packet, 42, 1)  // previous_packet_dropped: DATA_LOSS_PRESENT
  return wrapPacket(packet)
}

public func perfettoTrack(_ uuid: UInt64, _ label: String, _ counter: Bool) -> [UInt8] {
  var track: [UInt8] = []
  integerField(&track, 1, uuid)
  dataField(&track, 2, Array(label.utf8))
  if counter { dataField(&track, 8, []) }
  var packet: [UInt8] = []
  integerField(&packet, 10, 1)
  dataField(&packet, 60, track)
  return wrapPacket(packet)
}
public enum TrackType { case begin, end, instant, counter }
public func perfettoEvent(
  _ uuid: UInt64, _ monotonicNs: UInt64, _ kind: TrackType, _ category: String,
  _ name: String, _ counterBits: UInt64, subject: UInt64? = nil, value: UInt64? = nil,
  flow: UInt64? = nil, terminateFlow: Bool = false, argsHex: String? = nil,
  annotations: [(String, UInt64)] = [], textAnnotations: [(String, String)] = []
) -> [UInt8] {
  let t: UInt64 =
    switch kind {
    case .begin: 1
    case .end: 2
    case .instant: 3
    case .counter: 4
    }
  var event: [UInt8] = []
  integerField(&event, 9, t)
  integerField(&event, 11, uuid)
  if kind != .end {
    dataField(&event, 22, Array(category.utf8))
    dataField(&event, 23, Array(name.utf8))
  }
  if kind == .counter { integerField(&event, 30, counterBits) }
  if let flow {
    fixed64Field(&event, terminateFlow ? 48 : 47, flow)
  }
  var numbers = annotations
  if let subject { numbers.append(("subject", subject)) }
  if let value { numbers.append(("value", value)) }
  for (label, number) in numbers {
    var arg: [UInt8] = []
    dataField(&arg, 10, Array(label.utf8))  // DebugAnnotation.name
    integerField(&arg, 3, number)  // uint_value
    dataField(&event, 4, arg)
  }
  for (label, text) in textAnnotations {
    var arg: [UInt8] = []
    dataField(&arg, 10, Array(label.utf8))  // DebugAnnotation.name
    dataField(&arg, 6, Array(text.utf8))  // string_value
    dataField(&event, 4, arg)
  }
  if let argsHex {
    var arg: [UInt8] = []
    dataField(&arg, 10, Array("args".utf8))  // DebugAnnotation.name
    dataField(&arg, 6, Array(argsHex.utf8))  // string_value; lossless hex of opaque argument bytes
    dataField(&event, 4, arg)
  }
  var packet: [UInt8] = []
  integerField(&packet, 8, monotonicNs)
  integerField(&packet, 58, 3)
  integerField(&packet, 10, 1)
  dataField(&packet, 11, event)
  return wrapPacket(packet)
}
