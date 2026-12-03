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
    /// Join order, for a stable membership listing and report order.
    var order: UInt64
    /// Deadline of a query-response report not yet sent.
    var pending: UInt64?
    /// Deadline of the one repeat of the unsolicited join report, so one
    /// loss does not cost membership until the next query.
    var retry: UInt64?
    /// We transmitted the most recent report heard for this group.
    var lastReporter = false
  }
  private let family: IpFamily
  /// Interface source address: primary IPv4 or link-local IPv6.
  public private(set) var source: [UInt8]
  /// Joined groups by address: join, leave, suppression and group-specific
  /// queries each read one entry however many groups the host has joined.
  private var groups: [[UInt8]: Group] = [:]
  private var joins: UInt64 = 0
  private struct Due: Equatable {
    var deadline: UInt64
    var group: [UInt8]
  }
  /// Owed deadlines as a binary min-heap. An entry whose group has since
  /// left, been suppressed or been given an earlier deadline stays until
  /// its time comes and is then discarded, so the timer reads only what
  /// has come due.
  private var due: [Due] = []
  /// No pending report or repeat is due before this time; nil when none is
  /// owed. It may be earlier than the true minimum, never later.
  public var nextDeadline: UInt64? { due.first?.deadline }

  public init?(family: IpFamily, source: [UInt8]) {
    let width = family == .v4 ? 4 : 16
    guard source.count == width else { return nil }
    self.family = family
    self.source = source
  }
  /// Joined group addresses, in join order.
  public var membership: [[UInt8]] {
    groups.sorted { $0.value.order < $1.value.order }.map { $0.key }
  }
  public var isEmpty: Bool { groups.isEmpty }

  /// Replace the source address later reports carry. False for a wrong width.
  @discardableResult
  public mutating func setSource(_ address: [UInt8]) -> Bool {
    guard address.count == source.count else { return false }
    source = address
    return true
  }

  private mutating func owe(_ deadline: UInt64, _ group: [UInt8]) {
    due.append(Due(deadline: deadline, group: group))
    var child = due.count - 1
    while child > 0 {
      let parent = (child - 1) / 2
      guard due[child].deadline < due[parent].deadline else { break }
      due.swapAt(child, parent)
      child = parent
    }
  }
  private mutating func takeDue() -> Due {
    let top = due[0]
    let last = due.removeLast()
    guard !due.isEmpty else { return top }
    due[0] = last
    var parent = 0
    while true {
      let left = 2 * parent + 1
      guard left < due.count else { break }
      let right = left + 1
      let least = right < due.count && due[right].deadline < due[left].deadline ? right : left
      guard due[least].deadline < due[parent].deadline else { break }
      due.swapAt(parent, least)
      parent = least
    }
    return top
  }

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
    let pseudo = source + dst + [0, 0, 0, 24, 0, 0, 0, 58]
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
    guard multicast(group), groups[group] == nil else { return [] }
    let retry = now.addingReportingOverflow(1_000_000_000)
    let deadline = retry.overflow ? UInt64.max : retry.partialValue
    groups[group] = Group(order: joins, retry: deadline, lastReporter: true)
    joins &+= 1
    owe(deadline, group)
    return [.report(group: group, packet: reportPacket(group))]
  }
  /// Leave a group. RFC 2236/2710: the leave message is owed only when we
  /// were the last host to report — a silent host never claims the group's
  /// absence while neighbors may still listen.
  public mutating func leave(_ group: [UInt8]) -> [Message] {
    guard let left = groups.removeValue(forKey: group) else { return [] }
    if groups.isEmpty { due.removeAll() }
    guard left.lastReporter else { return [] }
    return [.leave(group: group, packet: leavePacket(group))]
  }
  /// Drop a group without telling the link. The routers' own membership
  /// timeout ends delivery.
  public mutating func forget(_ group: [UInt8]) {
    groups.removeValue(forKey: group)
    if groups.isEmpty { due.removeAll() }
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
    // A query that arrives while a report is pending merely tightens the
    // deadline; it never postpones an answer already owed sooner. The delay
    // is clamped to the query's own bound, so no random source can push a
    // deadline past it or overflow the clock.
    func answer(_ group: [UInt8]) {
      guard var entry = groups[group] else { return }
      let delay = min(random(maxResp), maxResp)
      let sum = now.addingReportingOverflow(delay)
      let deadline = sum.overflow ? UInt64.max : sum.partialValue
      if let pending = entry.pending, pending <= deadline { return }
      entry.pending = deadline
      groups[group] = entry
      owe(deadline, group)
    }
    if let only {
      answer(only)
    } else {
      // A general query is answered for every group: its cost is the
      // number of groups it asks about.
      for group in groups.keys { answer(group) }
    }
    return []
  }
  private mutating func suppress(_ group: [UInt8]) -> [Message] {
    guard var entry = groups[group] else { return [] }
    entry.pending = nil
    entry.lastReporter = false
    groups[group] = entry
    return []
  }

  /// Timer pump: due query responses transmit, join retransmissions fire
  /// once. Every report sent marks us last reporter until suppressed. The
  /// cost is the number of deadlines that have come due, whatever the
  /// number of joined groups.
  public mutating func timer(at now: UInt64) -> [Message] {
    var reports: [(order: UInt64, group: [UInt8])] = []
    var reported: Set<[UInt8]> = []
    while let first = due.first, now >= first.deadline {
      let item = takeDue()
      guard var entry = groups[item.group] else { continue }
      var fired = false
      if entry.pending == item.deadline {
        entry.pending = nil
        fired = true
      }
      if entry.retry == item.deadline {
        entry.retry = nil
        fired = true
      }
      guard fired else { continue }
      entry.lastReporter = true
      groups[item.group] = entry
      // One report answers both a query and a repeat that fall together.
      guard reported.insert(item.group).inserted else { continue }
      reports.append((entry.order, item.group))
    }
    reports.sort { $0.order < $1.order }
    return reports.map { .report(group: $0.group, packet: reportPacket($0.group)) }
  }
}
