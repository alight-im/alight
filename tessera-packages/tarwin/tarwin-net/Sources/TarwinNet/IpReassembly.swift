/// IP fragment reassembly before transport demux. One instance belongs to one
/// interface generation and runs under the network worker lock. Storage and
/// datagram count are bounded before any fragment is retained.
public enum IpReassemblyResult: Equatable {
  /// Input is a well-formed datagram that was never fragmented.
  case notFragment
  /// Input was a valid fragment; no complete datagram is available yet.
  case fragment
  /// Input completed or atomically contained a reassembled datagram.
  case complete([UInt8])
  /// Input violates the IP encoding or overlaps differently.
  case invalid
  /// Input uses a version or pre-fragment extension outside this profile.
  case unsupported
  /// The bounded reassembly cache cannot retain this fragment.
  case full
}

private struct ReassemblyPart: Equatable {
  var start: Int, bytes: [UInt8], more: Bool
  var end: Int { start + bytes.count }
}

private struct ReassemblyState {
  var family: IpFamily, source: [UInt8], destination: [UInt8], id: UInt32, proto: UInt8
  var header: [UInt8]?, nextField: Int, headerLength: Int, payloadLimit: Int
  var parts: [ReassemblyPart] = [], end: Int?, deadline: UInt64
  var bytes: Int = 0
}

public struct IpReassembler {
  public let maxDatagrams: Int, maxBytes: Int, timeout: UInt64
  private var states: [ReassemblyState] = []
  public private(set) var datagrams = 0, bytesStored = 0

  public init?(maxDatagrams: Int = 64, maxBytes: Int = 1_048_576, timeout: UInt64 = 30_000_000_000) {
    guard (1...1024).contains(maxDatagrams), (1...16 * 1024 * 1024).contains(maxBytes),
      timeout != 0
    else { return nil }
    self.maxDatagrams = maxDatagrams
    self.maxBytes = maxBytes
    self.timeout = timeout
  }

  public mutating func expire(at now: UInt64) -> Int {
    var freed = 0
    var kept: [ReassemblyState] = []
    kept.reserveCapacity(states.count)
    for state in states where now < state.deadline { kept.append(state) }
    freed = states.count - kept.count
    states = kept
    datagrams = states.count
    bytesStored = states.reduce(0) { $0 + $1.bytes }
    return freed
  }

  private func deadline(_ now: UInt64) -> UInt64 {
    now > UInt64.max - timeout ? UInt64.max : now + timeout
  }

  private static func matches(_ state: ReassemblyState, _ family: IpFamily, _ source: [UInt8],
    _ destination: [UInt8], _ id: UInt32, _ proto: UInt8
  ) -> Bool {
    state.family == family && state.source == source && state.destination == destination
      && state.id == id && state.proto == proto
  }

  /// Returns the transport-ready packet only when the fragment sequence is
  /// complete. Nonfragments are not copied or retained. Differing overlaps
  /// discard the whole datagram; exact duplicates are idempotent.
  public mutating func input(_ packet: [UInt8], at now: UInt64) -> IpReassemblyResult {
    _ = expire(at: now)
    guard let first = packet.first else { return .invalid }
    switch first >> 4 {
    case 4: return input4(packet, at: now)
    case 6: return input6(packet, at: now)
    default: return .unsupported
    }
  }

  private mutating func stateIndex(_ family: IpFamily, _ source: [UInt8], _ destination: [UInt8],
    _ id: UInt32, _ proto: UInt8
  ) -> Int? {
    states.firstIndex { Self.matches($0, family, source, destination, id, proto) }
  }

  private mutating func removeState(_ at: Int) {
    bytesStored -= states[at].bytes
    states.remove(at: at)
    datagrams = states.count
  }

  private mutating func insert(
    family: IpFamily, source: [UInt8], destination: [UInt8], id: UInt32, proto: UInt8,
    header: [UInt8]?, nextField: Int, headerLength: Int, payloadLimit: Int,
    fragmentOffset: Int, fragment: ArraySlice<UInt8>, more: Bool, now: UInt64
  ) -> IpReassemblyResult {
    guard !fragment.isEmpty, fragmentOffset <= payloadLimit, fragment.count <= payloadLimit - fragmentOffset
    else { return .invalid }
    if more {
      guard fragment.count % 8 == 0 else { return .invalid }
    }
    let incoming = Array(fragment)
    let start = fragmentOffset
    let end = start + fragment.count
    var index: Int
    var created = false
    if let existing = stateIndex(family, source, destination, id, proto) {
      index = existing
    } else {
      guard datagrams < maxDatagrams else { return .full }
      created = true
      states.append(
        ReassemblyState(
          family: family, source: source, destination: destination, id: id, proto: proto,
          header: header, nextField: nextField, headerLength: headerLength,
          payloadLimit: payloadLimit, end: nil, deadline: deadline(now)))
      index = states.count - 1
      datagrams = states.count
    }
    var state = states[index]
    // Once the first fragment has supplied the authoritative IHL, later
    // fragments are checked against that tighter original-datagram bound
    // rather than their own selectively copied option header's bound.
    guard fragmentOffset <= state.payloadLimit,
      fragment.count <= state.payloadLimit - fragmentOffset
    else { return .invalid }
    for part in state.parts {
      if part.start == start && part.end == end {
        if part.bytes == incoming && part.more == more { return .fragment }
        removeState(index)
        return .invalid
      }
      if start < part.end && end > part.start {
        removeState(index)
        return .invalid
      }
    }
    if let final = state.end, end > final {
      removeState(index)
      return .invalid
    }
    if !more, let final = state.end, final != end {
      removeState(index)
      return .invalid
    }
    let overLimit = fragment.count > maxBytes - bytesStored
    if let header {
      // IPv4 fragmentation selectively copies options, so a non-first
      // fragment can legally arrive with a smaller IHL than the first
      // fragment. The first fragment is the only authority for the
      // reassembled header and therefore for the maximum payload bytes the
      // original datagram may occupy. A non-first fragment may have been
      // admitted before that tighter bound was known; prove every retained
      // range against it once the first header arrives.
      let exactPayloadLimit = family == .v4 ? 65_535 - headerLength : payloadLimit
      let exceedsExactLimit = end > exactPayloadLimit || (state.end ?? 0) > exactPayloadLimit
        || state.parts.contains { $0.end > exactPayloadLimit }
      if exceedsExactLimit {
        removeState(index)
        return .invalid
      }
      state.header = header
      state.headerLength = headerLength
      state.payloadLimit = exactPayloadLimit
    }
    if !more { state.end = end }
    let part = ReassemblyPart(start: start, bytes: incoming, more: more)
    let at = state.parts.firstIndex { $0.start > start } ?? state.parts.count
    state.parts.insert(part, at: at)
    state.bytes += fragment.count
    bytesStored += fragment.count

    var contiguous = 0
    var complete = true
    for part in state.parts {
      if part.start != contiguous {
        complete = false
        break
      }
      contiguous = part.end
    }
    guard complete, let final = state.end, contiguous == final, let head = state.header else {
      if overLimit {
        state.parts.remove(at: at)
        state.bytes -= fragment.count
        bytesStored -= fragment.count
        if created {
          states[index] = state
          removeState(index)
        } else {
          states[index] = state
        }
        return .full
      }
      states[index] = state
      return .fragment
    }
    var out = head
    if family == .v4 {
      let total = state.headerLength + final
      putWord(&out, 2, UInt32(total))
      let flags = word(out, 6) & 0x4000
      putWord(&out, 6, flags)
      putWord(&out, 10, 0)
      putWord(&out, 10, 0xffff ^ sumBytes(out, 0, state.headerLength, 0))
    } else {
      out[state.nextField] = proto
      putWord(&out, 4, UInt32((state.headerLength - 40) + final))
    }
    for part in state.parts { out.append(contentsOf: part.bytes) }
    states[index] = state
    removeState(index)
    return .complete(out)
  }

  private mutating func input4(_ packet: [UInt8], at now: UInt64) -> IpReassemblyResult {
    let headerLength: Int
    let total: Int
    switch parseIpv4Packet(packet) {
    case .unfragmented:
      return .notFragment
    case .fragment(let parsedHeaderLength, let totalLength):
      headerLength = parsedHeaderLength
      total = totalLength
    case .invalid:
      return .invalid
    case .unsupported:
      return .unsupported
    }
    let field = word(packet, 6)
    let offset = Int(field & 0x1fff) * 8
    let more = field & 0x2000 != 0
    // Until the first fragment proves the original IHL, a non-first
    // fragment cannot tighten the maximum payload extent: option copying
    // makes its own IHL smaller than the original header. The no-options
    // maximum is therefore the safe provisional bound.
    let payloadLimit = offset == 0 ? 65_535 - headerLength : 65_535 - 20
    return insert(
      family: .v4, source: Array(packet[12..<16]), destination: Array(packet[16..<20]),
      id: UInt32(word(packet, 4)), proto: packet[9],
      header: offset == 0 ? Array(packet[0..<headerLength]) : nil,
      nextField: 0, headerLength: headerLength, payloadLimit: payloadLimit,
      fragmentOffset: offset, fragment: packet[headerLength..<total], more: more, now: now)
  }

  private mutating func input6(_ packet: [UInt8], at now: UInt64) -> IpReassemblyResult {
    let start: Int
    let end: Int
    let nextField: Int
    switch parseIpv6Chain(packet) {
    case .fragment(let fragmentOffset, let payloadEnd, let nextFieldOffset):
      start = fragmentOffset
      end = payloadEnd
      nextField = nextFieldOffset
    case .transport, .noNextHeader:
      return .notFragment
    case .unsupported, .parameterProblem:
      return .unsupported
    case .invalid:
      return .invalid
    }
    guard packet[start + 1] == 0 else { return .invalid }
    let field = word(packet, start + 2)
    guard field & 6 == 0 else { return .invalid }
    let offset = Int(field >> 3) * 8
    let more = field & 1 != 0
    var id: UInt32 = 0
    for i in 0..<4 { id = id << 8 | UInt32(packet[start + 4 + i]) }
    let proto = packet[start]
    let payloadLimit = 65_535 - (start - 40)
    return insert(
      family: .v6, source: Array(packet[8..<24]), destination: Array(packet[24..<40]),
      id: id, proto: proto,
      header: offset == 0 ? Array(packet[0..<start]) : nil,
      nextField: nextField, headerLength: start, payloadLimit: payloadLimit,
      fragmentOffset: offset, fragment: packet[start + 8..<end], more: more, now: now)
  }
}

/// The interface input path owns exactly one reassembler. The delivery closure
/// is called only with a complete datagram, never with a fragment or retained
/// driver storage.
public struct UdpInput {
  private var reassembler: IpReassembler
  public init(reassembler: IpReassembler) { self.reassembler = reassembler }
  public var datagrams: Int { reassembler.datagrams }
  public var bytesStored: Int { reassembler.bytesStored }
  @discardableResult public mutating func expire(at now: UInt64) -> Int {
    reassembler.expire(at: now)
  }
  public mutating func input(
    _ packet: [UInt8], at now: UInt64, deliver: ([UInt8]) -> DatagramAdmission
  ) -> DatagramAdmission {
    switch reassembler.input(packet, at: now) {
    case .notFragment: return deliver(packet)
    case .complete(let whole): return deliver(whole)
    case .fragment: return .reassembling
    case .invalid, .unsupported, .full: return .ignored
    }
  }
}
