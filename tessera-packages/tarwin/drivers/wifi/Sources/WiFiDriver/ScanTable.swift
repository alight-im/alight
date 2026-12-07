/// The scan table: everything the station knows about networks it has
/// heard, keyed by BSSID, with exact aging.
///
/// Scan results are evidence with a lifetime. A beacon or probe response
/// refreshes exactly one record; records age out on the table's clock so a
/// network the station can no longer hear is never a candidate. Selection
/// is deterministic: among candidates matching the configured network
/// name and security policy the strongest signal wins, with ties broken
/// by byte order of the BSSID so two stations with identical evidence
/// make the same choice.
public struct WiFiScanTable {
  /// One observed network.
  public struct Record: Equatable {
    public let bssid: [UInt8]
    public let ssid: [UInt8]
    public let channel: UInt8
    /// Receive signal strength in the hardware contract's signed dBm
    /// scale. Stronger is less negative.
    public let signal: Int
    public let security: WiFiElements.RSNEvidence?
    /// The table clock time of the latest observation.
    public let observedAtNs: UInt64
  }

  public private(set) var records: [Record] = []
  /// Records older than this at the clock's current time are dropped.
  public let lifetimeNs: UInt64
  /// The table is bounded: a hostile environment cannot grow it without
  /// limit. When full, the oldest record is replaced only by strictly
  /// stronger new evidence; nothing else changes.
  public let capacity: Int

  public init(lifetimeNs: UInt64 = 30_000_000_000, capacity: Int = 128) {
    self.lifetimeNs = max(lifetimeNs, 1)
    self.capacity = max(capacity, 1)
  }

  /// Record one beacon or probe response at the table clock time. Returns
  /// false for malformed or unusable evidence: no SSID element, an SSID
  /// longer than the specification maximum, a malformed RSN element or a
  /// non-six-byte BSSID. Evidence for a BSSID already present replaces the
  /// older record wholesale; scan evidence is never merged piecemeal.
  public mutating func observe(
    bssid: [UInt8], announcement: WiFiFrames.NetworkAnnouncement, signal: Int,
    observedChannel: UInt8, atNs: UInt64
  ) -> Bool {
    guard bssid.count == 6, let ssid = WiFiElements.ssid(announcement.elements),
      !ssid.isEmpty
    else { return false }
    let security: WiFiElements.RSNEvidence?
    switch WiFiElements.rsn(announcement.elements) {
    case .some(.some(let evidence)): security = evidence
    case .some(.none): return false  // Malformed RSN evidence.
    case .none: security = nil
    }
    // The channel comes from the DS parameters element when present and
    // from the hardware observation channel otherwise; a malformed DS
    // element is malformed evidence for the whole frame.
    var channel: UInt8
    switch WiFiElements.dsChannel(announcement.elements) {
    case .some(.some(let value)): channel = value
    case .some(.none): return false
    case .none: channel = observedChannel
    }
    expire(atNs: atNs)
    let record = Record(
      bssid: bssid, ssid: ssid, channel: channel, signal: signal, security: security,
      observedAtNs: atNs)
    if let index = records.firstIndex(where: { $0.bssid == bssid }) {
      records[index] = record
      return true
    }
    if records.count < capacity {
      records.append(record)
      return true
    }
    guard let oldestIndex = records.indices.min(by: { records[$0].observedAtNs < records[$1].observedAtNs }),
      signal > records[oldestIndex].signal
    else { return false }
    records[oldestIndex] = record
    return true
  }

  /// Drop every record whose observation is older than the lifetime.
  public mutating func expire(atNs: UInt64) {
    records.removeAll { atNs &- $0.observedAtNs >= lifetimeNs }
  }

  /// The table clock time of the moment the next record expires, for the
  /// composition's timer scheduling. Zero when the table is empty.
  public func nextExpiryNs() -> UInt64 {
    records.map { $0.observedAtNs &+ lifetimeNs }.min() ?? 0
  }

  /// True when any live record carries the network name, regardless of
  /// its security policy. The MLME uses this to distinguish "no such
  /// network heard" from "the network heard contradicts the configured
  /// security policy", which are different failures.
  public func hasNetwork(ssid: [UInt8], atNs: UInt64) -> Bool {
    records.contains { atNs &- $0.observedAtNs < lifetimeNs && $0.ssid == ssid }
  }

  /// The security policy a candidate must admit. The policies are the
  /// two key management forms the driver implements; they are distinct
  /// because a WPA3 station never silently weakens itself into WPA2 and
  /// a WPA2 station cannot join an SAE-only network.
  public enum SelectionPolicy: Equatable {
    /// WPA2-PSK with CCMP pairwise and group. When the network requires
    /// protected management frames, it must also advertise capability
    /// and BIP-CMAC-128, the one management cipher this driver
    /// implements; a network demanding any other management cipher is
    /// refused rather than joined weaker than its stated policy.
    case wpa2PSK
    /// WPA3 personal: SAE key management with CCMP pairwise and group.
    /// Protected management frames are not optional under SAE — the
    /// exchange's whole purpose is defeated by unprotected teardown —
    /// so the network must advertise capability and BIP-CMAC-128
    /// outright rather than only when it requires protection.
    case wpa3SAE
  }

  /// Select the best candidate for one network name admitting the given
  /// security policy. Deterministic ordering: strongest signal, then
  /// byte order of BSSID. Returns nil when no candidate qualifies; an
  /// open or WEP network is never a candidate for a secured
  /// configuration, and a network is never reached through a candidate
  /// its own policy contradicts.
  public func candidate(ssid: [UInt8], atNs: UInt64, policy: SelectionPolicy = .wpa2PSK) -> Record? {
    let eligible = records.filter {
      atNs &- $0.observedAtNs < lifetimeNs && $0.ssid == ssid
        && ($0.security.map { security in
          switch policy {
          case .wpa2PSK:
            return security.hasPSK && security.pairwiseHasCCMP && security.groupCipherIsCCMP
              && (!security.managementProtectionRequired
                || (security.managementProtectionCapable && security.managementCipherIsBIPCMAC))
          case .wpa3SAE:
            return security.hasSAE && security.pairwiseHasCCMP && security.groupCipherIsCCMP
              && security.managementProtectionCapable && security.managementCipherIsBIPCMAC
          }
        } ?? false)
    }
    return eligible.max {
      if $0.signal != $1.signal { return $0.signal < $1.signal }
      return lexicographicallyLess($1.bssid, $0.bssid)
    }
  }

  private func lexicographicallyLess(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    for i in 0..<min(a.count, b.count) {
      if a[i] != b[i] { return a[i] < b[i] }
    }
    return a.count < b.count
  }
}
