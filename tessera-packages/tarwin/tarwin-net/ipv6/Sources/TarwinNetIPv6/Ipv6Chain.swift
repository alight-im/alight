/// IPv6 extension-header chain validation shared by transport demux and
/// fragment reassembly. The parser implements RFC 8200's option action
/// bits: unknown options whose action is "skip" do not block delivery,
/// while options requiring a discard verdict either drop silently or carry
/// exact evidence for the ICMP Parameter Problem owned by the input pump.
/// Live routing-header processing, authentication, mobility and jumbograms
/// remain outside the network stack's supported profile and are never
/// reinterpreted as ordinary transport bytes; RFC 8200's exact zero-segments
/// and unrecognized-type behavior is retained.
public enum Ipv6Chain: Equatable, Sendable {
  /// A transport or other upper-layer protocol starts at `offset`. `end` is
  /// the end of the IPv6 payload, excluding link padding.
  case transport(protocol: UInt8, offset: Int, end: Int)
  /// A fragment header starts at `offset`. `lastNextField` is the byte whose
  /// next-header value named the fragment header; reassembly rewrites that
  /// byte to the fragmented datagram's upper-layer protocol.
  case fragment(offset: Int, end: Int, lastNextField: Int)
  /// A valid packet with No Next Header. There is nothing to demux.
  case noNextHeader(end: Int)
  /// Valid enough to recognize as outside the implemented profile. The
  /// owner drops it silently.
  case unsupported
  /// RFC 8200-required ICMPv6 Parameter Problem evidence. `pointer` is the
  /// byte offset in the invoking packet named by the error.
  case parameterProblem(code: UInt8, pointer: Int)
  /// Malformed length, ordering or option encoding.
  case invalid
}

private enum Ipv6OptionScan: Equatable {
  case end(Int)
  case unsupported
  case parameterProblem(code: UInt8, pointer: Int)
  case invalid
}

/// Validate one Hop-by-Hop or Destination Options header at `start` and
/// return the byte after it. Pad1 and zero-filled PadN are validated exactly;
/// other options are skipped only when their type's high two bits request
/// skip-on-unknown. Malformed TLV framing is invalid regardless of type.
private func ipv6OptionHeaderEnd(_ packet: PacketBytes, start: Int, end: Int) -> Ipv6OptionScan {
  guard end - start >= 2 else { return .invalid }
  let after = start + (Int(packet[start + 1]) + 1) * 8
  guard after <= end else { return .invalid }
  var position = start + 2
  while position < after {
    let type = packet[position]
    position += 1
    if type == 0 { continue }  // Pad1
    guard position < after else { return .invalid }
    let length = Int(packet[position])
    position += 1
    guard length <= after - position else { return .invalid }
    if type == 1 {
      // PadN payloads are zero padding, not opaque bytes.
      guard packet.isZero(position, length) else {
        return .invalid
      }
    } else {
      // RFC 8200 §4.2: the option type's high two bits specify behavior for
      // an unrecognized option. Only 00 (skip it) permits delivery here;
      // 01 discards silently, 10 discards with Parameter Problem code 2,
      // and 11 does the same only for a non-multicast destination. The
      // pointer names the Option Type byte, not the TLV payload.
      // Known router-alert/jumbo types are deliberately not special-cased:
      // router alert is meaningful to routers, and jumbograms are outside
      // this stack's 16-bit payload-length profile.
      switch type >> 6 {
      case 0:
        break
      case 1:
        return .unsupported
      case 2:
        return .parameterProblem(code: 2, pointer: position - 2)
      default:
        if packet[24] == 0xff { return .unsupported }
        return .parameterProblem(code: 2, pointer: position - 2)
      }
    }
    position += length
  }
  return .end(after)
}

/// Parse the chain of an IPv6 packet whose first byte starts the base header.
/// The function validates payload extent and every header it skips. It stops
/// at the first upper-layer protocol: non-TCP/UDP protocols are still
/// `.transport` results so each caller can decide whether it speaks them.
public func parseIpv6Chain(_ packet: PacketBytes) -> Ipv6Chain {
  guard packet.count >= 40, packet[0] >> 4 == 6 else { return .invalid }
  let end = 40 + Int(word(packet, 4))
  guard end <= packet.count else { return .invalid }
  var next = packet[6]
  var start = 40
  var lastNextField = 6
  var hopByHopSeen = false

  while next == 0 || next == 43 || next == 44 || next == 60 {
    switch next {
    case 0:
      // A Hop-by-Hop Options header, when present, is exactly the first
      // extension header. A later or repeated one is malformed chain order.
      guard start == 40, !hopByHopSeen else { return .invalid }
      hopByHopSeen = true
      switch ipv6OptionHeaderEnd(packet, start: start, end: end) {
      case .end(let after):
        lastNextField = start
        next = packet[start]
        start = after
      case .unsupported: return .unsupported
      case .parameterProblem(let code, let pointer):
        return .parameterProblem(code: code, pointer: pointer)
      case .invalid: return .invalid
      }
    case 60:
      // RFC 8200 requires destination nodes to accept Destination Options
      // headers in any order and any number. Their options still receive
      // exactly the same TLV validation and unknown-action behavior.
      switch ipv6OptionHeaderEnd(packet, start: start, end: end) {
      case .end(let after):
        lastNextField = start
        next = packet[start]
        start = after
      case .unsupported: return .unsupported
      case .parameterProblem(let code, let pointer):
        return .parameterProblem(code: code, pointer: pointer)
      case .invalid: return .invalid
      }
    case 43:
      // This host profile recognizes no Routing Type. RFC 8200 §4.4 then
      // has exact behavior even without routing-extension support: a
      // zero-segments-left header is ignored, while a nonzero one discards
      // with Parameter Problem code 0 pointing at the Routing Type byte.
      // What it must never do is skip live routing state and deliver as
      // though the original destination had been final.
      guard end - start >= 2 else { return .invalid }
      let after = start + (Int(packet[start + 1]) + 1) * 8
      guard after <= end, end - start >= 4 else { return .invalid }
      guard packet[start + 3] == 0 else {
        return .parameterProblem(code: 0, pointer: start + 2)
      }
      lastNextField = start
      next = packet[start]
      start = after
    case 44:
      guard end - start >= 8 else { return .invalid }
      return .fragment(offset: start, end: end, lastNextField: lastNextField)
    default:
      return .unsupported
    }
  }
  if next == 59 { return .noNextHeader(end: end) }
  return .transport(protocol: next, offset: start, end: end)
}
