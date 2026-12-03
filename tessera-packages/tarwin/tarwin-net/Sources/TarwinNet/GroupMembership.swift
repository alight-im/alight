/// IGMPv3 (RFC 3376) / MLDv2 (RFC 3810) host membership state for one
/// interface generation, with the older-version compatibility both
/// documents require: IGMPv1 (RFC 1112), IGMPv2 (RFC 2236) and MLDv1
/// (RFC 2710). Endpoints join groups on sockets; this table is the
/// interface's single copy of what the host has joined, and it owns the
/// wire obligations: state-change reports on join and leave with their
/// robustness retransmissions, randomly delayed answers to general, group
/// and group-and-source queries, and, while an older querier is present,
/// that version's reports, leaves and report suppression.
///
/// Endpoints join a group from any source (LibTessera §15 has no source
/// filter), so every joined group's filter is EXCLUDE of nothing and every
/// other group's is INCLUDE of nothing.
///
/// Times are nanoseconds on the caller's monotonic clock. Produced packets
/// are complete IP datagrams carrying the Router Alert option; the
/// interface transmit path frames them.
public struct GroupMembership: Equatable {
  public enum Message: Equatable {
    /// A complete report packet the interface must transmit. `group` is the
    /// first group the packet reports.
    case report(group: [UInt8], packet: [UInt8])
    /// A complete packet saying the host stopped listening to `group`: an
    /// IGMPv2 leave, an MLDv1 done, or a change-to-include-nothing report.
    case leave(group: [UInt8], packet: [UInt8])
  }
  /// The protocol version the host speaks on this link.
  public enum Version: Equatable {
    /// IGMPv1: reports only, no leave message.
    case v1
    /// IGMPv2 or MLDv1: per-group reports, suppression, leave/done.
    case v2
    /// IGMPv3 or MLDv2: record reports to the all-routers report address.
    case v3
  }
  private struct Group: Equatable {
    /// Join order, for a stable membership listing and report order. Unique
    /// per join, so it also tells a deadline of an earlier join apart.
    var order: UInt64
    /// Deadline of a query-response report not yet sent.
    var pending: UInt64?
    /// Sources a pending group-and-source response answers for; empty when
    /// the response covers the whole group.
    var sources: [[UInt8]] = []
    /// We transmitted the most recent report heard for this group (older
    /// versions only).
    var lastReporter = false
  }
  private enum Kind: Equatable { case general, response, change, departure }
  private struct Due: Equatable {
    var deadline: UInt64
    var kind: Kind
    var group: [UInt8]
    /// The join (or leave) this deadline belongs to.
    var order: UInt64
  }
  private struct Departure: Equatable {
    var order: UInt64
    /// Deadline of the last retransmission, after which the entry goes.
    var last: UInt64
  }

  private let family: IpFamily
  /// Interface source address: primary IPv4 or link-local IPv6.
  public private(set) var source: [UInt8]
  /// Joined groups by address: join, leave, suppression and group-specific
  /// queries each read one entry however many groups the host has joined.
  private var groups: [[UInt8]: Group] = [:]
  /// Groups left under version 3 whose change report is still repeated.
  private var departing: [[UInt8]: Departure] = [:]
  private var joins: UInt64 = 0
  /// Deadline of a pending answer to a general query (version 3).
  private var general: UInt64?
  /// An IGMPv2/MLDv1 querier is taken to be present until this time.
  private var olderUntil: UInt64?
  /// An IGMPv1 querier is taken to be present until this time.
  private var oldestUntil: UInt64?
  /// How many times a state change is transmitted, from the querier.
  public private(set) var robustness = 2
  /// The querier's query interval.
  private var queryInterval: UInt64 = 125_000_000_000
  /// Owed deadlines as a binary min-heap. An entry whose group has since
  /// left, been suppressed or been given an earlier deadline stays until
  /// its time comes and is then discarded, so the timer reads only what
  /// has come due.
  private var due: [Due] = []
  /// No pending report or repeat is due before this time; nil when none is
  /// owed. It may be earlier than the true minimum, never later.
  public var nextDeadline: UInt64? { due.first?.deadline }

  /// Interval within which a state-change report is repeated.
  private static let unsolicitedInterval: UInt64 = 1_000_000_000
  /// Most sources one pending group-and-source response records; beyond it
  /// the response covers the whole group, which answers every source.
  private static let sourceLimit = 1024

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
  /// Nothing joined, nothing owed and no older querier remembered: the
  /// table carries no state worth keeping.
  public func isIdle(at now: UInt64) -> Bool {
    groups.isEmpty && departing.isEmpty && version(at: now) == .v3
  }
  /// The version spoken at `now`: the oldest whose querier is present.
  public func version(at now: UInt64) -> Version {
    if let oldestUntil, now < oldestUntil { return .v1 }
    if let olderUntil, now < olderUntil { return .v2 }
    return .v3
  }

  /// Replace the source address later reports carry. False for a wrong width.
  @discardableResult
  public mutating func setSource(_ address: [UInt8]) -> Bool {
    guard address.count == source.count else { return false }
    source = address
    return true
  }

  private mutating func owe(_ deadline: UInt64, _ kind: Kind, _ group: [UInt8], order: UInt64) {
    due.append(Due(deadline: deadline, kind: kind, group: group, order: order))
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
  private static func after(_ now: UInt64, _ delay: UInt64) -> UInt64 {
    let sum = now.addingReportingOverflow(delay)
    return sum.overflow ? UInt64.max : sum.partialValue
  }

  private func multicast(_ group: [UInt8]) -> Bool {
    let width = family == .v4 ? 4 : 16
    guard group.count == width else { return false }
    return family == .v4 ? group[0] & 0xf0 == 0xe0 : group[0] == 0xff
  }
  /// Whether the group is ever named on the wire. The all-hosts and
  /// all-nodes groups and IPv6 groups of interface-local or reserved scope
  /// are joined without any message (RFC 3376 §5, RFC 3810 §6).
  private func reportable(_ group: [UInt8]) -> Bool {
    if family == .v4 { return group != [224, 0, 0, 1] }
    guard group[1] & 0x0f >= 2 else { return false }
    return group != [0xff, 0x02] + [UInt8](repeating: 0, count: 13) + [1]
  }

  // MARK: wire encoding

  private static func sum(_ bytes: ArraySlice<UInt8>, initial: UInt32 = 0) -> UInt32 {
    var sum = initial
    var i = bytes.startIndex
    while i + 1 < bytes.endIndex {
      sum &+= UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
      i += 2
    }
    if i < bytes.endIndex { sum &+= UInt32(bytes[i]) << 8 }
    while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
    return sum
  }
  private static func checksum(_ bytes: [UInt8], initial: UInt32 = 0) -> UInt16 {
    UInt16(~sum(bytes[...], initial: initial) & 0xffff)
  }
  /// An IPv4 datagram around an IGMP message: TTL 1, protocol 2 and, for
  /// every version but the first, the Router Alert option.
  private func ipv4(_ message: [UInt8], to dst: [UInt8], alert: Bool, tos: UInt8 = 0) -> [UInt8] {
    var msg = message
    let sum = Self.checksum(msg)
    msg[2] = UInt8(sum >> 8)
    msg[3] = UInt8(sum & 255)
    let total = UInt16((alert ? 24 : 20) + msg.count)
    var ip: [UInt8] =
      [alert ? 0x46 : 0x45, tos, UInt8(total >> 8), UInt8(total & 255), 0, 0, 0, 0, 1, 2, 0, 0]
      + source + dst
    if alert { ip += [0x94, 4, 0, 0] }
    let head = Self.checksum(ip)
    ip[10] = UInt8(head >> 8)
    ip[11] = UInt8(head & 255)
    return ip + msg
  }
  /// An IPv6 datagram around an MLD message: hop limit 1 and a Hop-by-Hop
  /// header with the Router Alert option for MLD, which routers require.
  private func ipv6(_ message: [UInt8], to dst: [UInt8]) -> [UInt8] {
    var msg = message
    let length = UInt16(msg.count)
    let pseudo = source + dst + [0, 0, UInt8(length >> 8), UInt8(length & 255), 0, 0, 0, 58]
    let sum = Self.checksum(msg, initial: Self.sum(pseudo[...]))
    msg[2] = UInt8(sum >> 8)
    msg[3] = UInt8(sum & 255)
    let payload = length + 8
    let ip: [UInt8] =
      [0x60, 0, 0, 0, UInt8(payload >> 8), UInt8(payload & 255), 0, 1] + source + dst
    return ip + [58, 0, 5, 2, 0, 0, 1, 0] + msg
  }
  /// A report of an older version, addressed to the group itself.
  private func olderReport(_ group: [UInt8], _ version: Version) -> [UInt8] {
    if family == .v4 {
      return ipv4([version == .v1 ? 0x12 : 0x16, 0, 0, 0] + group, to: group, alert: version != .v1)
    }
    return ipv6([131, 0, 0, 0, 0, 0, 0, 0] + group, to: group)
  }
  /// An IGMPv2 leave to all-routers, or an MLDv1 done to ff02::2.
  private func olderLeave(_ group: [UInt8]) -> [UInt8] {
    family == .v4
      ? ipv4([0x17, 0, 0, 0] + group, to: [224, 0, 0, 2], alert: true)
      : ipv6(
        [132, 0, 0, 0, 0, 0, 0, 0] + group,
        to: [0xff, 0x02] + [UInt8](repeating: 0, count: 13) + [2])
  }
  /// One group record: type, no auxiliary data, source count, group, sources.
  private func record(_ type: UInt8, _ group: [UInt8], _ sources: [[UInt8]] = []) -> [UInt8] {
    var bytes = [type, 0, UInt8(sources.count >> 8), UInt8(sources.count & 255)] + group
    for address in sources { bytes += address }
    return bytes
  }
  /// Most sources one record carries so that it fits a minimum-size link.
  private var sourcesPerRecord: Int { family == .v4 ? 128 : 64 }
  /// Record bytes one report carries: what fits beside the headers in a
  /// datagram every link of the family must pass (576 and 1280 bytes).
  private var recordBudget: Int { family == .v4 ? 576 - 24 - 8 : 1280 - 48 - 8 }
  /// Version 3 reports holding `records` in order, as few as fit.
  private func reports(_ records: [(group: [UInt8], bytes: [UInt8])]) -> [(group: [UInt8], packet: [UInt8])] {
    var out: [(group: [UInt8], packet: [UInt8])] = []
    var first: [UInt8] = [], body: [UInt8] = [], count = 0
    func packet() -> [UInt8] {
      let head: [UInt8] = [family == .v4 ? 0x22 : 143, 0, 0, 0, 0, 0, UInt8(count >> 8), UInt8(count & 255)]
      return family == .v4
        ? ipv4(head + body, to: [224, 0, 0, 22], alert: true, tos: 0xc0)
        : ipv6(head + body, to: [0xff, 0x02] + [UInt8](repeating: 0, count: 13) + [0x16])
    }
    for item in records {
      if count > 0, body.count + item.bytes.count > recordBudget {
        out.append((first, packet()))
        body = []
        count = 0
      }
      if count == 0 { first = item.group }
      body += item.bytes
      count += 1
    }
    if count > 0 { out.append((first, packet())) }
    return out
  }

  // MARK: host operations

  /// Join a group. The first membership emits an unsolicited report and
  /// arms its retransmissions; repeated joins are idempotent.
  /// `random(bound)` must return a uniform value in [0, bound).
  public mutating func join(
    _ group: [UInt8], at now: UInt64, random: (UInt64) -> UInt64
  ) -> [Message] {
    guard multicast(group), groups[group] == nil else { return [] }
    let order = joins
    joins &+= 1
    departing[group] = nil
    let version = version(at: now)
    groups[group] = Group(order: order, lastReporter: version != .v3)
    guard reportable(group) else { return [] }
    if version == .v3 {
      repeatChange(.change, group, order: order, from: now, random: random)
      return reports([(group, record(4, group))]).map { .report(group: $0.group, packet: $0.packet) }
    }
    // Older versions: one repeat, so one loss does not cost membership
    // until the next query.
    owe(Self.after(now, Self.unsolicitedInterval), .change, group, order: order)
    return [.report(group: group, packet: olderReport(group, version))]
  }
  /// Schedule the robustness retransmissions of a state change, each a
  /// random interval after the one before. Returns the last deadline.
  @discardableResult
  private mutating func repeatChange(
    _ kind: Kind, _ group: [UInt8], order: UInt64, from now: UInt64, random: (UInt64) -> UInt64
  ) -> UInt64 {
    var deadline = now
    var remaining = robustness - 1
    while remaining > 0 {
      let delay = 1 + min(random(Self.unsolicitedInterval), Self.unsolicitedInterval - 1)
      deadline = Self.after(deadline, delay)
      owe(deadline, kind, group, order: order)
      remaining -= 1
    }
    return deadline
  }
  /// Leave a group. Version 3 reports the change and repeats it. Under an
  /// IGMPv2/MLDv1 querier the leave message is owed only when we were the
  /// last host to report, and IGMPv1 has none.
  public mutating func leave(
    _ group: [UInt8], at now: UInt64, random: (UInt64) -> UInt64
  ) -> [Message] {
    guard let left = groups.removeValue(forKey: group), reportable(group) else { return [] }
    switch version(at: now) {
    case .v1: return []
    case .v2:
      guard left.lastReporter else { return [] }
      return [.leave(group: group, packet: olderLeave(group))]
    case .v3:
      let order = joins
      joins &+= 1
      let last = repeatChange(.departure, group, order: order, from: now, random: random)
      if last > now { departing[group] = Departure(order: order, last: last) }
      return reports([(group, record(3, group))]).map { .leave(group: $0.group, packet: $0.packet) }
    }
  }
  /// Drop a group without telling the link. The routers' own membership
  /// timeout ends delivery.
  public mutating func forget(_ group: [UInt8]) {
    groups.removeValue(forKey: group)
    departing[group] = nil
  }

  // MARK: wire input

  /// A code of the exponential form both protocols use for long times.
  private static func decode(_ code: UInt64, bits: UInt64) -> UInt64 {
    let top: UInt64 = 1 << (bits - 1)
    guard code >= top else { return code }
    let mantissaBits = bits - 4
    let mantissa = code & ((1 << mantissaBits) - 1) | (1 << mantissaBits)
    return mantissa << ((code >> mantissaBits) & 7 + 3)
  }
  private struct Query {
    var version: Version
    /// nil for a general query.
    var group: [UInt8]?
    var sources: [[UInt8]] = []
    var maxResponse: UInt64
    var robustness = 0
    var interval: UInt64 = 0
  }

  /// One IGMP/MLD packet received on this interface. Queries schedule
  /// randomly delayed reports; under an older querier other hosts' reports
  /// suppress ours. `random(bound)` must return a uniform value in
  /// [0, bound). Packets that fail the protocol's checks are ignored.
  public mutating func input(
    _ packet: [UInt8], at now: UInt64, random: (UInt64) -> UInt64
  ) -> [Message] {
    if family == .v4 {
      guard packet.count >= 28, packet[0] >> 4 == 4, packet[9] == 2 else { return [] }
      let head = Int(packet[0] & 15) * 4
      let total = Int(packet[2]) << 8 | Int(packet[3])
      guard head >= 20, total <= packet.count, total >= head + 8 else { return [] }
      guard Self.sum(packet[head..<total]) == 0xffff else { return [] }
      let length = total - head
      let group = Array(packet[(head + 4)..<(head + 8)])
      switch packet[head] {
      case 0x11:
        let only = group.allSatisfy { $0 == 0 } ? nil : group
        let code = UInt64(packet[head + 1])
        if length == 8 {
          // Eight bytes: version 1 when the response time is zero (it then
          // means ten seconds), version 2 otherwise.
          return query(
            code == 0
              ? Query(version: .v1, group: only, maxResponse: 10_000_000_000)
              : Query(version: .v2, group: only, maxResponse: code * 100_000_000),
            at: now, random: random)
        }
        guard length >= 12 else { return [] }
        let count = Int(packet[head + 10]) << 8 | Int(packet[head + 11])
        guard length >= 12 + 4 * count else { return [] }
        var sources: [[UInt8]] = []
        for i in 0..<count {
          let at = head + 12 + 4 * i
          sources.append(Array(packet[at..<(at + 4)]))
        }
        return query(
          Query(
            version: .v3, group: only, sources: sources,
            maxResponse: Self.decode(code, bits: 8) * 100_000_000,
            robustness: Int(packet[head + 8] & 7),
            interval: Self.decode(UInt64(packet[head + 9]), bits: 8) * 1_000_000_000),
          at: now, random: random)
      case 0x12, 0x16:
        return suppress(group, at: now)
      default: return []
      }
    }
    // MLD arrives with hop limit 1 behind a Hop-by-Hop header carrying the
    // Router Alert option; anything else did not come from this link's
    // querier or listeners (RFC 3810 §6.2).
    guard packet.count >= 72, packet[0] >> 4 == 6, packet[6] == 0, packet[7] == 1 else { return [] }
    let end = 40 + (Int(packet[4]) << 8 | Int(packet[5]))
    let start = 40 + (Int(packet[41]) + 1) * 8
    guard packet[40] == 58, end <= packet.count, end - start >= 24 else { return [] }
    var alert = false
    var option = 42
    while option < start {
      if packet[option] == 0 {
        option += 1
        continue
      }
      guard option + 1 < start else { return [] }
      let size = Int(packet[option + 1])
      guard option + 2 + size <= start else { return [] }
      if packet[option] == 5, size == 2, packet[option + 2] == 0, packet[option + 3] == 0 {
        alert = true
      }
      option += 2 + size
    }
    guard alert else { return [] }
    let length = end - start
    let pseudo =
      Array(packet[8..<40]) + [0, 0, UInt8(length >> 8), UInt8(length & 255), 0, 0, 0, 58]
    guard Self.sum(packet[start..<end], initial: Self.sum(pseudo[...])) == 0xffff else { return [] }
    let group = Array(packet[(start + 8)..<(start + 24)])
    switch packet[start] {
    case 130:
      // A query's source is a link-local address.
      guard packet[8] == 0xfe, packet[9] & 0xc0 == 0x80 else { return [] }
      let only = group.allSatisfy { $0 == 0 } ? nil : group
      let code = UInt64(packet[start + 4]) << 8 | UInt64(packet[start + 5])
      if length == 24 {
        return query(
          Query(version: .v2, group: only, maxResponse: code * 1_000_000), at: now, random: random)
      }
      guard length >= 28 else { return [] }
      let count = Int(packet[start + 26]) << 8 | Int(packet[start + 27])
      guard length >= 28 + 16 * count else { return [] }
      var sources: [[UInt8]] = []
      for i in 0..<count {
        let at = start + 28 + 16 * i
        sources.append(Array(packet[at..<(at + 16)]))
      }
      return query(
        Query(
          version: .v3, group: only, sources: sources,
          maxResponse: Self.decode(code, bits: 16) * 1_000_000,
          robustness: Int(packet[start + 24] & 7),
          interval: Self.decode(UInt64(packet[start + 25]), bits: 8) * 1_000_000_000),
        at: now, random: random)
    case 131:
      // MLDv1 has no leave suppression; only reports suppress.
      return suppress(group, at: now)
    default: return []
    }
  }

  /// Void every pending response and retransmission, as a change of the
  /// version spoken requires (RFC 3376 §7.2.1, RFC 3810 §8.2.1).
  private mutating func cancelPending() {
    general = nil
    departing.removeAll()
    due.removeAll()
    for group in groups.keys {
      groups[group]?.pending = nil
      groups[group]?.sources = []
    }
  }
  private mutating func query(
    _ query: Query, at now: UInt64, random: (UInt64) -> UInt64
  ) -> [Message] {
    let before = version(at: now)
    switch query.version {
    case .v3:
      // The querier's robustness and interval; zero means the default.
      robustness = query.robustness == 0 ? 2 : query.robustness
      queryInterval = query.interval == 0 ? 125_000_000_000 : query.interval
    case .v2, .v1:
      // An older querier is present for robustness × query interval plus
      // one response interval after its last query.
      let timeout = Self.after(
        UInt64(robustness).multipliedReportingOverflow(by: queryInterval).partialValue,
        query.maxResponse)
      if query.version == .v1 {
        oldestUntil = Self.after(now, timeout)
      } else {
        olderUntil = Self.after(now, timeout)
      }
    }
    let version = version(at: now)
    if version != before { cancelPending() }
    // A response time of zero asks for an answer at once.
    let delay = query.maxResponse == 0 ? 0 : min(random(query.maxResponse), query.maxResponse)
    let deadline = Self.after(now, delay)
    if version != .v3 {
      // The older protocols know general and group queries only; a query
      // that arrives while a report is pending merely tightens the deadline.
      func answer(_ group: [UInt8]) {
        guard var entry = groups[group], reportable(group) else { return }
        if let pending = entry.pending, pending <= deadline { return }
        entry.pending = deadline
        entry.sources = []
        groups[group] = entry
        owe(deadline, .response, group, order: entry.order)
      }
      if let only = query.group {
        answer(only)
      } else {
        // A general query is answered for every group: its cost is the
        // number of groups it asks about.
        for group in groups.keys { answer(group) }
      }
      return []
    }
    // RFC 3376 §5.2 / RFC 3810 §6.2. A general response already owed
    // sooner answers everything.
    if let general, general <= deadline { return [] }
    guard let only = query.group else {
      general = deadline
      owe(deadline, .general, [], order: 0)
      return []
    }
    guard var entry = groups[only], reportable(only) else { return [] }
    if let pending = entry.pending {
      // A group query, or a pending answer for the whole group, makes the
      // answer cover the whole group; otherwise the source lists merge.
      if query.sources.isEmpty || entry.sources.isEmpty {
        entry.sources = []
      } else {
        var known = Set(entry.sources)
        for address in query.sources where known.insert(address).inserted {
          entry.sources.append(address)
        }
        if entry.sources.count > Self.sourceLimit { entry.sources = [] }
      }
      if deadline < pending {
        entry.pending = deadline
        owe(deadline, .response, only, order: entry.order)
      }
    } else {
      entry.pending = deadline
      entry.sources = query.sources
      owe(deadline, .response, only, order: entry.order)
    }
    groups[only] = entry
    return []
  }
  /// Another host's report under an older querier: ours is not needed.
  private mutating func suppress(_ group: [UInt8], at now: UInt64) -> [Message] {
    guard version(at: now) != .v3, var entry = groups[group] else { return [] }
    entry.pending = nil
    entry.lastReporter = false
    groups[group] = entry
    return []
  }

  /// Timer pump: due query responses and state-change retransmissions
  /// transmit. The cost is the number of deadlines that have come due, and
  /// for a general query's answer the number of groups it reports.
  public mutating func timer(at now: UInt64) -> [Message] {
    let version = version(at: now)
    var everything = false
    var whole: [(order: UInt64, group: [UInt8])] = []
    var stated: Set<[UInt8]> = []
    var records: [(group: [UInt8], bytes: [UInt8])] = []
    var leaves: [Message] = []
    while let first = due.first, now >= first.deadline {
      let item = takeDue()
      switch item.kind {
      case .general:
        guard general == item.deadline else { continue }
        general = nil
        everything = version == .v3
      case .response:
        guard var entry = groups[item.group], entry.order == item.order,
          entry.pending == item.deadline
        else { continue }
        let sources = entry.sources
        entry.pending = nil
        entry.sources = []
        entry.lastReporter = version != .v3
        groups[item.group] = entry
        if version == .v3, !sources.isEmpty {
          // Our filter excludes nothing, so every queried source is wanted.
          var at = 0
          while at < sources.count {
            let upto = min(at + sourcesPerRecord, sources.count)
            records.append((item.group, record(1, item.group, Array(sources[at..<upto]))))
            at = upto
          }
        } else if stated.insert(item.group).inserted {
          whole.append((entry.order, item.group))
        }
      case .change:
        guard let entry = groups[item.group], entry.order == item.order else { continue }
        if version == .v3 {
          records.append((item.group, record(4, item.group)))
        } else {
          groups[item.group]?.lastReporter = true
          if stated.insert(item.group).inserted { whole.append((entry.order, item.group)) }
        }
      case .departure:
        guard let leaving = departing[item.group], leaving.order == item.order else { continue }
        if item.deadline >= leaving.last { departing[item.group] = nil }
        guard version == .v3 else { continue }
        leaves += reports([(item.group, record(3, item.group))]).map {
          .leave(group: $0.group, packet: $0.packet)
        }
      }
    }
    if everything {
      // The answer to a general query states every group, so it replaces
      // the whole-group answers that came due with it.
      whole = []
      for (group, entry) in groups where reportable(group) { whole.append((entry.order, group)) }
    }
    whole.sort { $0.order < $1.order }
    if version != .v3 {
      return whole.map { .report(group: $0.group, packet: olderReport($0.group, version)) }
    }
    let current = whole.map { (group: $0.group, bytes: record(2, $0.group)) }
    return reports(current + records).map { .report(group: $0.group, packet: $0.packet) } + leaves
  }
}
