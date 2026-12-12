import TarwinNetIPv6
/// IGMP and MLD packets as a router or a neighbor on the link would send
/// them, and a reader for the ones the host sends, for the multicast
/// membership tests.
enum MembershipWire {
  static let querier4: [UInt8] = [192, 0, 2, 1]
  static let querier6: [UInt8] = [0xfe, 0x80] + [UInt8](repeating: 0, count: 13) + [1]
  static let allNodes6: [UInt8] = [0xff, 0x02] + [UInt8](repeating: 0, count: 13) + [1]

  static func fold(_ bytes: [UInt8], _ initial: UInt32 = 0) -> UInt32 {
    var sum = initial
    var i = 0
    while i + 1 < bytes.count {
      sum &+= UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
      i += 2
    }
    if i < bytes.count { sum &+= UInt32(bytes[i]) << 8 }
    while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
    return sum
  }
  private static func sealed(_ message: [UInt8], _ initial: UInt32 = 0) -> [UInt8] {
    var msg = message
    msg[2] = 0
    msg[3] = 0
    let sum = UInt16(~fold(msg, initial) & 0xffff)
    msg[2] = UInt8(sum >> 8)
    msg[3] = UInt8(sum & 255)
    return msg
  }
  static func ipv4(_ message: [UInt8], from source: [UInt8], to destination: [UInt8]) -> [UInt8] {
    let total = 24 + message.count
    var ip: [UInt8] =
      [0x46, 0, UInt8(total >> 8), UInt8(total & 255), 0, 0, 0, 0, 1, 2, 0, 0] + source
      + destination + [0x94, 4, 0, 0]
    let sum = UInt16(~fold(ip) & 0xffff)
    ip[10] = UInt8(sum >> 8)
    ip[11] = UInt8(sum & 255)
    return ip + sealed(message)
  }
  static func ipv6(
    _ message: [UInt8], from source: [UInt8], to destination: [UInt8], alert: Bool = true,
    hopLimit: UInt8 = 1
  ) -> [UInt8] {
    let length = message.count
    let pseudo = source + destination + [0, 0, UInt8(length >> 8), UInt8(length & 255), 0, 0, 0, 58]
    let msg = sealed(message, fold(pseudo))
    if !alert {
      return [0x60, 0, 0, 0, UInt8(length >> 8), UInt8(length & 255), 58, hopLimit] + source
        + destination + msg
    }
    let payload = length + 8
    return [0x60, 0, 0, 0, UInt8(payload >> 8), UInt8(payload & 255), 0, hopLimit] + source
      + destination + [58, 0, 5, 2, 0, 0, 1, 0] + msg
  }

  /// An IGMP query of `version` (1, 2 or 3). `code` is the Max Resp Code.
  static func igmpQuery(
    version: Int, code: UInt8 = 10, group: [UInt8] = [0, 0, 0, 0], sources: [[UInt8]] = [],
    robustness: UInt8 = 2, intervalCode: UInt8 = 125
  ) -> [UInt8] {
    var msg: [UInt8] = [0x11, version == 1 ? 0 : code, 0, 0] + group
    if version == 3 {
      msg += [robustness & 7, intervalCode, UInt8(sources.count >> 8), UInt8(sources.count & 255)]
      for address in sources { msg += address }
    }
    let general = group.allSatisfy { $0 == 0 }
    return ipv4(msg, from: querier4, to: general ? [224, 0, 0, 1] : group)
  }
  /// A neighbor's IGMPv2 report for `group`.
  static func igmpReport(_ group: [UInt8], from source: [UInt8] = [192, 0, 2, 77]) -> [UInt8] {
    ipv4([0x16, 0, 0, 0] + group, from: source, to: group)
  }
  /// An MLD query of `version` (1 or 2). `code` is the Maximum Response Code.
  static func mldQuery(
    version: Int, code: UInt16 = 1000, group: [UInt8] = [UInt8](repeating: 0, count: 16),
    sources: [[UInt8]] = [], robustness: UInt8 = 2, intervalCode: UInt8 = 125,
    from source: [UInt8] = querier6, alert: Bool = true, hopLimit: UInt8 = 1
  ) -> [UInt8] {
    var msg: [UInt8] = [130, 0, 0, 0, UInt8(code >> 8), UInt8(code & 255), 0, 0] + group
    if version == 2 {
      msg += [robustness & 7, intervalCode, UInt8(sources.count >> 8), UInt8(sources.count & 255)]
      for address in sources { msg += address }
    }
    let general = group.allSatisfy { $0 == 0 }
    return ipv6(
      msg, from: source, to: general ? allNodes6 : group, alert: alert, hopLimit: hopLimit)
  }
  /// A neighbor's MLDv1 report for `group`.
  static func mldReport(_ group: [UInt8]) -> [UInt8] {
    var neighbor = querier6
    neighbor[15] = 77
    return ipv6([131, 0, 0, 0, 0, 0, 0, 0] + group, from: neighbor, to: group)
  }

  struct Record: Equatable {
    var type: UInt8
    var group: [UInt8]
    var sources: [[UInt8]] = []
  }
  /// What one transmitted membership packet says.
  struct Sent {
    var source: [UInt8]
    var destination: [UInt8]
    /// IGMP or MLD message type.
    var type: UInt8
    /// The group of an older-version message.
    var group: [UInt8] = []
    /// The records of a version 3 (IGMPv3/MLDv2) report.
    var records: [Record] = []
    /// TTL or hop limit.
    var hops: UInt8
    var routerAlert: Bool
    var checksumsValid: Bool
    var size: Int
  }
  /// Decode a packet the host sent; nil when it is not IGMP or MLD or its
  /// lengths do not hold together.
  static func read(_ packet: [UInt8]) -> Sent? {
    guard let first = packet.first else { return nil }
    let width: Int, start: Int, end: Int
    var sent: Sent
    if first >> 4 == 4 {
      guard packet.count >= 28, packet[9] == 2 else { return nil }
      width = 4
      start = Int(first & 15) * 4
      end = Int(packet[2]) << 8 | Int(packet[3])
      guard start >= 20, end == packet.count, end - start >= 8 else { return nil }
      let options = Array(packet[20..<start])
      sent = Sent(
        source: Array(packet[12..<16]), destination: Array(packet[16..<20]), type: packet[start],
        hops: packet[8], routerAlert: options == [0x94, 4, 0, 0],
        checksumsValid: fold(Array(packet[..<start])) == 0xffff
          && fold(Array(packet[start..<end])) == 0xffff,
        size: packet.count)
    } else {
      guard packet.count >= 64 else { return nil }
      width = 16
      end = 40 + (Int(packet[4]) << 8 | Int(packet[5]))
      guard end == packet.count else { return nil }
      var alert = false
      if packet[6] == 0 {
        guard packet[40] == 58 else { return nil }
        start = 40 + (Int(packet[41]) + 1) * 8
        alert = Array(packet[42..<46]) == [5, 2, 0, 0]
      } else {
        guard packet[6] == 58 else { return nil }
        start = 40
      }
      guard end - start >= 8 else { return nil }
      let length = end - start
      let pseudo =
        Array(packet[8..<40]) + [0, 0, UInt8(length >> 8), UInt8(length & 255), 0, 0, 0, 58]
      sent = Sent(
        source: Array(packet[8..<24]), destination: Array(packet[24..<40]), type: packet[start],
        hops: packet[7], routerAlert: alert,
        checksumsValid: fold(Array(packet[start..<end]), fold(pseudo)) == 0xffff,
        size: packet.count)
    }
    let report: UInt8 = width == 4 ? 0x22 : 143
    guard sent.type == report else {
      let at = width == 4 ? start + 4 : start + 8
      guard end - at >= width else { return nil }
      sent.group = Array(packet[at..<(at + width)])
      return sent
    }
    let count = Int(packet[start + 6]) << 8 | Int(packet[start + 7])
    var at = start + 8
    for _ in 0..<count {
      guard end - at >= 4 + width else { return nil }
      let sources = Int(packet[at + 2]) << 8 | Int(packet[at + 3])
      let auxiliary = Int(packet[at + 1]) * 4
      var record = Record(type: packet[at], group: Array(packet[(at + 4)..<(at + 4 + width)]))
      at += 4 + width
      guard end - at >= sources * width else { return nil }
      for _ in 0..<sources {
        record.sources.append(Array(packet[at..<(at + width)]))
        at += width
      }
      at += auxiliary
      sent.records.append(record)
    }
    guard at == end else { return nil }
    return sent
  }
}
