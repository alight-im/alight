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
    public let channel: WiFiChannel
    /// Receive signal strength in the hardware contract's signed dBm
    /// scale. Stronger is less negative.
    public let signal: Int
    public let security: WiFiElements.RSNEvidence?
    /// Strictly parsed supported-rate evidence of the announcement. The
    /// mandatory basic-rate subset is part of candidate admission: the
    /// station cannot join a BSS that requires a rate it does not implement.
    public let rates: WiFiElements.WiFiRateEvidence
    /// Strictly parsed Country and Power Constraint claims of this exact
    /// announcement. They are evidence only: a composition may use them to
    /// narrow independently authoritative regulatory policy but the network
    /// can never widen scanning, channel availability or power through them.
    public let regulatory: WiFiRegulatoryObservation?
    /// True when the announcement carries an exact WMM Parameter element.
    /// This is QoS capability evidence, not permission to invent admission
    /// control or power-save behavior: the driver uses it only to choose
    /// the QoS data frame form with best-effort TID zero.
    public let hasWMM: Bool
    /// True when the network's extended RSN capabilities offer SAE
    /// hash-to-element in transition mode. This is optional-support
    /// evidence; it is distinct from the H2E-only BSS membership selector
    /// carried among the rates.
    public let saeHashToElementCapable: Bool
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
    observedChannel: WiFiChannel, atNs: UInt64
  ) -> Bool {
    guard bssid.count == 6, let ssid = WiFiElements.ssid(announcement.elements),
      !ssid.isEmpty, let rates = WiFiElements.rateEvidence(announcement.elements)
    else { return false }
    let security: WiFiElements.RSNEvidence?
    switch WiFiElements.rsn(announcement.elements) {
    case .some(.some(let evidence)): security = evidence
    case .some(.none): return false  // Malformed RSN evidence.
    case .none: security = nil
    }
    // Regulatory elements are parsed before the record exists. Malformed
    // or duplicated singleton regulatory evidence refuses the whole
    // announcement just as malformed RSN evidence does: partial regulatory
    // state is worse than no observation because transmit power is a
    // compliance boundary.
    let country: WiFiCountryEvidence?
    switch WiFiElements.country(announcement.elements) {
    case .some(.some(let evidence)): country = evidence
    case .some(.none): return false
    case .none: country = nil
    }
    let powerConstraint: UInt8
    switch WiFiElements.powerConstraint(announcement.elements) {
    case .some(.some(let value)): powerConstraint = value
    case .some(.none): return false
    case .none: powerConstraint = 0
    }
    let regulatory = country.map {
      WiFiRegulatoryObservation(country: $0, powerConstraintDb: powerConstraint)
    }
    let hasWMM: Bool
    switch WiFiElements.wmmParameter(announcement.elements) {
    case .some(.some(let value)): hasWMM = value
    case .some(.none): return false
    case .none: hasWMM = false
    }
    let saeHashToElementCapable: Bool
    switch WiFiElements.rsnxSAEHashToElementCapable(announcement.elements) {
    case .some(.some(let value)): saeHashToElementCapable = value
    case .some(.none): return false
    case .none: saeHashToElementCapable = false
    }

    // The channel comes from the hardware. A DS parameters element is
    // meaningful only in the 2.4 GHz band and must corroborate that exact
    // observation; accepting a contradictory element would let a frame
    // heard on one frequency create candidate evidence for another. The
    // element is absent on the 5 and 6 GHz bands, where the hardware's
    // band-qualified observation is the only exact channel evidence.
    let channel = observedChannel
    switch WiFiElements.dsChannel(announcement.elements) {
    case .some(.some(let value)):
      guard observedChannel.band == .band2GHz,
        WiFiChannel(band: .band2GHz, number: value) == observedChannel
      else { return false }
    case .some(.none): return false
    case .none: break
    }
    expire(atNs: atNs)
    let record = Record(
      bssid: bssid, ssid: ssid, channel: channel, signal: signal, security: security,
      rates: rates, regulatory: regulatory, hasWMM: hasWMM,
      saeHashToElementCapable: saeHashToElementCapable, observedAtNs: atNs)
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
  /// key management forms the driver implements; they are distinct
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
    /// outright rather than only when it requires protection. The driver
    /// implements both password-element derivations, so
    /// hash-to-element-only networks and 6 GHz SAE are candidates like
    /// any other.
    case wpa3SAE
    /// Opportunistic wireless encryption of RFC 8110: the network offers
    /// the OWE key management with CCMP everywhere. OWE carries no
    /// credential, so nothing here can be weakened by joining; the
    /// driver still demands management-protection capability and
    /// BIP-CMAC-128 exactly as for SAE, because unprotected broadcast
    /// teardown would defeat the confidentiality the association just
    /// established.
    case owe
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
        && $0.rates.admitsStation(
          supportedRateUnits: WiFiElements.stationSupportedRateUnits)
        && ($0.security.map { security in
          switch policy {
          case .wpa2PSK:
            return security.hasPSK && security.pairwiseHasCCMP && security.groupCipherIsCCMP
              && (!security.managementProtectionRequired
                || (security.managementProtectionCapable && security.managementCipherIsBIPCMAC))
          case .wpa3SAE:
            return security.hasSAE && security.pairwiseHasCCMP && security.groupCipherIsCCMP
              && security.managementProtectionCapable && security.managementCipherIsBIPCMAC
          case .owe:
            return security.hasOWE && security.pairwiseHasCCMP && security.groupCipherIsCCMP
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
