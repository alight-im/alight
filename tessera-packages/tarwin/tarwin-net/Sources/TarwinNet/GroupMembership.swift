/// IGMPv2 (RFC 2236) / MLDv1 (RFC 2710) host membership state for one
/// interface generation. Endpoints join groups on sockets; this table is
/// the interface's single copy of what the host has joined, and it owns the
/// wire obligations: unsolicited reports on join, leave/done messages when
/// the host was the last reporter, query response scheduling with random
/// delay, and report suppression when a neighbor answers first. Times are
/// nanoseconds on the caller's monotonic clock. Produced packets are
/// complete IP datagrams; the interface transmit path frames them.
public struct GroupMembership: Equatable {
  public enum Message: Equatable {
    /// A complete report packet the interface must transmit.
    case report(group: [UInt8], packet: [UInt8])
    /// A complete leave (IGMP) or done (MLD) packet.
    case leave(group: [UInt8], packet: [UInt8])
  }
  private struct Group: Equatable {
    var address: [UInt8]
    /// Deadline of a query-response report not yet sent.
    var pending: UInt64?
    /// We transmitted the most recent report heard for this group.
    var lastReporter = false
  }
  private let family: IpFamily
  /// Interface source address: primary IPv4 or link-local IPv6.
  private let source: [UInt8]
  private var groups: [Group] = []
  /// Robustness: reports are repeated once after a short interval so one
  /// loss does not cost membership until the next query.
  private struct Retry: Equatable {
    var group: [UInt8], deadline: UInt64
  }
  private var retransmit: [Retry] = []

  public init?(family: IpFamily, source: [UInt8]) {
    let width = family == .v4 ? 4 : 16
    guard source.count == width else { return nil }
    self.family = family
    self.source = source
  }
  /// Joined group addresses, in join order.
  public var membership: [[UInt8]] { groups.map { $0.address } }

  private func multicast(_ group: [UInt8]) -> Bool {
    let width = family == .v4 ? 4 : 16
    guard group.count == width else { return false }
    return family == .v4 ? group[0] & 0xf0 == 0xe0 : group[0] == 0xff
  }

  // MARK: wire encoding

  private static func checksum(_ bytes: [UInt8], initial: UInt32 = 0) -> UInt16 {
    var sum = initial
    var i = 0
    while i + 1 < bytes.count {
      sum &+= UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
      i += 2
    }
    if i < bytes.count { sum &+= UInt32(bytes[i]) << 8 }
    while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
    return UInt16(~sum & 0xffff)
  }
  /// IGMPv2 message: type, max-resp zero, checksum, group. IPv4 proto 2,
  /// TTL 1. Reports go to the group; leaves to the all-routers address.
  private func igmp(_ type: UInt8, _ group: [UInt8], to dst: [UInt8]) -> [UInt8] {
    var msg = [type, 0, 0, 0] + group
    let sum = Self.checksum(msg)
    msg[2] = UInt8(sum >> 8)
    msg[3] = UInt8(sum & 255)
    var ip: [UInt8] = [0x45, 0, 0, 28, 0, 0, 0, 0, 1, 2, 0, 0] + source + dst
    let head = Self.checksum(ip)
    ip[10] = UInt8(head >> 8)
    ip[11] = UInt8(head & 255)
    return ip + msg
  }
  /// MLDv1 ICMPv6 message. Reports go to the group; dones to ff02::2.
  /// Hop limit 1, as routers must reject wider MLD.
  private func mld(_ type: UInt8, _ group: [UInt8], to dst: [UInt8]) -> [UInt8] {
    var msg = [type, 0, 0, 0, 0, 0, 0, 0] + group
    // Pseudo-header: source, destination, length 24, next header 58.
    var pseudo = source + dst + [0, 0, 0, 24, 0, 0, 0, 58]
    var sum: UInt32 = 0
    var i = 0
    while i + 1 < pseudo.count {
      sum &+= UInt32(pseudo[i]) << 8 | UInt32(pseudo[i + 1])
      i += 2
    }
    i = 0
    while i + 1 < msg.count {
      sum &+= UInt32(msg[i]) << 8 | UInt32(msg[i + 1])
      i += 2
    }
    while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
    let final = UInt16(~sum & 0xffff)
    msg[2] = UInt8(final >> 8)
    msg[3] = UInt8(final & 255)
    let payload = UInt16(msg.count)
    let ip: [UInt8] =
      [0x60, 0, 0, 0, UInt8(payload >> 8), UInt8(payload & 255), 58, 1] + source + dst
    return ip + msg
  }
  private func reportPacket(_ group: [UInt8]) -> [UInt8] {
    family == .v4 ? igmp(0x16, group, to: group) : mld(131, group, to: group)
  }
  private func leavePacket(_ group: [UInt8]) -> [UInt8] {
    family == .v4
      ? igmp(0x17, group, to: [224, 0, 0, 2])
      : mld(132, group, to: [0xff, 0x02] + Array(repeating: 0, count: 13) + [2])
  }

  // MARK: host operations

  /// Join a group. The first membership emits an unsolicited report and
  /// arms one retransmission; repeated joins are idempotent.
  public mutating func join(_ group: [UInt8], at now: UInt64) -> [Message] {
    guard multicast(group), !groups.contains(where: { $0.address == group }) else { return [] }
    groups.append(Group(address: group, lastReporter: true))
    retransmit.append(Retry(group: group, deadline: now + 1_000_000_000))
    return [.report(group: group, packet: reportPacket(group))]
  }
  /// Leave a group. RFC 2236/2710: the leave message is owed only when we
  /// were the last host to report — a silent host never claims the group's
  /// absence while neighbors may still listen.
  public mutating func leave(_ group: [UInt8]) -> [Message] {
    guard let i = groups.firstIndex(where: { $0.address == group }) else { return [] }
    let wasReporter = groups[i].lastReporter
    groups.remove(at: i)
    retransmit.removeAll { $0.group == group }
    guard wasReporter else { return [] }
    return [.leave(group: group, packet: leavePacket(group))]
  }

  // MARK: wire input

  /// One IGMP/MLD packet received on this interface. Queries schedule
  /// randomly delayed reports; other hosts' reports suppress ours.
  /// `random(bound)` must return a uniform value in [0, bound).
  public mutating func input(
    _ packet: [UInt8], at now: UInt64, random: (UInt64) -> UInt64
  ) -> [Message] {
    if family == .v4 {
      // IPv4 proto 2, header length from the low nibble, no fragments here.
      guard packet.count >= 28, packet[0] >> 4 == 4, packet[9] == 2 else { return [] }
      let head = Int(packet[0] & 15) * 4
      guard packet.count >= head + 8 else { return [] }
      let type = packet[head], group = Array(packet[(head + 4)..<(head + 8)])
      switch type {
      case 0x11:
        // Query: max-resp in tenths of seconds. A zero group is general.
        let maxResp = UInt64(packet[head + 1]) * 100_000_000
        return schedule(group.allSatisfy { $0 == 0 } ? nil : group, at: now, maxResp: maxResp, random: random)
      case 0x12, 0x16:
        return suppress(group)
      default: return []
      }
    }
    // IPv6 ICMPv6, fixed 40-byte header, no extension headers here.
    guard packet.count >= 64, packet[0] >> 4 == 6, packet[6] == 58 else { return [] }
    let type = packet[40], group = Array(packet[48..<64])
    switch type {
    case 130:
      let maxResp = UInt64((UInt32(packet[44]) << 8) | UInt32(packet[45])) * 1_000_000
      return schedule(group.allSatisfy { $0 == 0 } ? nil : group, at: now, maxResp: maxResp, random: random)
    case 131, 132:
      // MLDv1 has no leave suppression; only reports suppress.
      return type == 131 ? suppress(group) : []
    default: return []
    }
  }
  private mutating func schedule(
    _ only: [UInt8]?, at now: UInt64, maxResp: UInt64, random: (UInt64) -> UInt64
  ) -> [Message] {
    guard maxResp > 0 else { return [] }
    for i in groups.indices {
      guard only == nil || groups[i].address == only else { continue }
      // A query that arrives while a report is pending merely tightens the
      // deadline; it never postpones an answer already owed sooner.
      let deadline = now + random(maxResp)
      if let pending = groups[i].pending, pending <= deadline { continue }
      groups[i].pending = deadline
    }
    return []
  }
  private mutating func suppress(_ group: [UInt8]) -> [Message] {
    guard let i = groups.firstIndex(where: { $0.address == group }) else { return [] }
    groups[i].pending = nil
    groups[i].lastReporter = false
    return []
  }

  /// Timer pump: due query responses transmit, join retransmissions fire
  /// once. Every report sent marks us last reporter until suppressed.
  public mutating func timer(at now: UInt64) -> [Message] {
    var out: [Message] = []
    for i in groups.indices {
      if let pending = groups[i].pending, now >= pending {
        groups[i].pending = nil
        groups[i].lastReporter = true
        out.append(.report(group: groups[i].address, packet: reportPacket(groups[i].address)))
      }
    }
    let due = retransmit.filter { now >= $0.deadline }
    retransmit.removeAll { now >= $0.deadline }
    for d in due where groups.contains(where: { $0.address == d.group }) {
      if let i = groups.firstIndex(where: { $0.address == d.group }) {
        groups[i].lastReporter = true
      }
      out.append(.report(group: d.group, packet: reportPacket(d.group)))
    }
    return out
  }
}
