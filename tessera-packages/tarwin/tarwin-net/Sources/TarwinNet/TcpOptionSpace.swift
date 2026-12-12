import TarwinNetIPv6
/// The options of one TCP segment while it is being put together (decision
/// NET-068). Nothing in this file allocates: the forty bytes a TCP header
/// has for options (RFC 9293 section 3.1) are this inline value, written
/// through a `PacketWriter`.

/// The longest options a TCP header carries.
let tcpOptionLimit = 40

/// Forty bytes of option room held inline, so a segment's options are put
/// together on the stack of whoever writes the segment.
struct TcpOptionSpace {
  private var room: (UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0)

  /// Run `body` with a writer over the first `limit` bytes of the room (at
  /// most forty, at least none) and then with what it wrote: `body` returns
  /// how many of the bytes it wrote are the options, so it may give up
  /// options written after others by returning the earlier count.
  mutating func compose<R>(
    limit: Int = tcpOptionLimit, _ body: (inout PacketWriter) -> Int, then use: (PacketBytes) -> R
  ) -> R {
    withUnsafeMutableBytes(of: &room) { raw in
      let bound = max(0, min(limit, tcpOptionLimit))
      var writer = PacketWriter(UnsafeMutableRawBufferPointer(rebasing: raw[0..<bound]))
      let kept = max(0, min(body(&writer), writer.count))
      return use(PacketBytes(UnsafeRawBufferPointer(rebasing: raw[0..<kept])))
    }
  }
}

/// Room for the headers of one segment without payload, held inline: an
/// IPv6 header and a TCP header with all forty bytes of options.
struct TcpHeaderSpace {
  private var room: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

  /// Run `body` with a writer over the room, then `use` with what it
  /// wrote when `body` answers true; false when it does not.
  mutating func compose(
    _ body: (inout PacketWriter) -> Bool, then use: (PacketBytes) -> Bool
  ) -> Bool {
    withUnsafeMutableBytes(of: &room) { raw in
      var writer = PacketWriter(raw)
      return body(&writer) && use(writer.written)
    }
  }
}

/// What became of an option offered to a segment.
enum TcpOptionWrite: Equatable {
  /// There is no such option to send.
  case absent
  /// The option exists and the writer has too little room for it; nothing
  /// was written.
  case noRoom
  case written
}

/// Write one MPTCP option (kind 30, RFC 8684 section 3): the kind, the
/// length and the body `body` writes. The body is put together apart from
/// the writer, so an option that does not fit is told from one that does
/// not exist (`body` failed or wrote nothing) and either leaves the writer
/// as it was.
func writeMultipathOption(
  to writer: inout PacketWriter, _ body: (inout PacketWriter) -> Bool
) -> TcpOptionWrite {
  var space = TcpOptionSpace()
  return space.compose(limit: tcpOptionLimit - 2) { $0.count == 0 && body(&$0) ? $0.count : 0 } then: {
    held in
    guard held.count > 0 else { return .absent }
    guard writer.remaining >= 2 + held.count else { return .noRoom }
    _ = writer.append(30)
    _ = writer.append(UInt8(2 + held.count))
    _ = writer.append(held)
    return .written
  }
}

/// Add an MPTCP option after a segment's other options. `write` writes the
/// whole option at a cursor. When the options would then pass `limit`, the
/// options written after `stamped` (the writer as it stood after the
/// timestamps) are given up and the option follows the timestamps instead.
/// A `required` option is then written even past `limit`, as far as the
/// writer reaches; one that is not is left out. `.noRoom` leaves `options`
/// at `stamped`.
func placeMultipathOption(
  _ options: inout PacketWriter, keeping stamped: PacketWriter, limit: Int, required: Bool,
  _ write: (inout PacketWriter) -> TcpOptionWrite
) -> TcpOptionWrite {
  var attempt = options
  switch write(&attempt) {
  case .absent: return .absent
  case .written where attempt.count <= limit:
    options = attempt
    return .written
  case .written, .noRoom: break
  }
  options = stamped
  attempt = stamped
  guard write(&attempt) == .written, required || attempt.count <= limit else { return .noRoom }
  options = attempt
  return .written
}

/// Fill the options up to a whole number of 32-bit words with no-operation
/// octets. False, writing nothing, when the padding does not fit.
func padTcpOptions(_ writer: inout PacketWriter) -> Bool {
  let padding = ((writer.count + 3) & ~3) - writer.count
  guard writer.remaining >= padding else { return false }
  var left = padding
  while left > 0 {
    _ = writer.append(1)
    left -= 1
  }
  return true
}

/// `mpDssChecksum` over a payload held in two pieces, as a ring hands out
/// bytes that cross its end. The second piece continues the first, so when
/// the first has an odd length the octets of the second pair the other way
/// round (RFC 1071 section 2B).
func mpDssChecksum(
  dsn: UInt64, subflowSequence: UInt32, dataLevelLength: UInt16, payload first: PacketBytes,
  _ second: PacketBytes
) -> UInt16 {
  guard second.count > 0 else {
    return mpDssChecksum(
      dsn: dsn, subflowSequence: subflowSequence, dataLevelLength: dataLevelLength, payload: first)
  }
  // The checksum of the pseudo header and the first piece, uncomplemented.
  var sum = UInt32(
    ~mpDssChecksum(
      dsn: dsn, subflowSequence: subflowSequence, dataLevelLength: dataLevelLength, payload: first))
  var rest = sumBytes(second, 0, second.count, 0)
  while rest > 0xffff { rest = (rest >> 16) + (rest & 0xffff) }
  if first.count & 1 != 0 { rest = (rest << 8 | rest >> 8) & 0xffff }
  sum += rest
  while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
  return UInt16(~sum & 0xffff)
}
