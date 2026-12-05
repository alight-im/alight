import TarwinDevice

// DeviceKit's process-consent broker for shared virtual addressing
// (Tarwin.md sections 13.12 and 19.4.5). The kernel enforces the PASID
// binding itself through `SvaDomain`; this manager core is the proof that
// the client process — not merely the driver — asked for its page tables
// to be bound to the device. A driver presents the consent when it
// requests a bind, so a driver can never expose the memory of a process
// that did not itself consent (Tarwin.md section 22.5: the driver must
// use kernel proofs rather than trusting process identifiers supplied by
// a client).

/// One exact shared-virtual-addressing consent. The client process and
/// the exact driver slot lease are both bound: the consent authenticates
/// a PASID binding of this process's page tables in this group's domain
/// only while this exact driver instance owns the slot. A replacement
/// instance (new epoch) never inherits it; the family client library's
/// reconnection after a transparent restart establishes a fresh consent
/// with the replacement.
public struct SvaConsent: Equatable, Sendable {
  public let id: UInt64
  /// The client process whose page tables may be bound. Nonzero always.
  public let process: UInt64
  /// The exact live slot lease of the device node the consent names.
  public let lease: GroupLease

  public init?(id: UInt64, process: UInt64, lease: GroupLease) {
    guard id != 0, process != 0, lease.node != 0, lease.group != 0,
      lease.process != 0, lease.epoch != 0
    else { return nil }
    self.id = id
    self.process = process
    self.lease = lease
  }
}

public enum SvaConsentRefusal: Equatable, Sendable {
  /// The consenting process is not a live process identity, or the driver
  /// presenting a grant answer is not the slot owner. Authority is decided
  /// before node state so an unrelated process cannot use the answer to
  /// probe the registry.
  case notAParty
  /// The node is absent, not running, has no bound driver, or its registry
  /// binding does not match the live slot lease.
  case nodeUnavailable
  /// Trusted family facts say no family of this node needs shared virtual
  /// addressing (DeviceKit.md section 10.1: ATS/PRI/PASID is enabled only
  /// when the device's family needs it). Consent to a non-SVA node is
  /// meaningless authority and fails closed.
  case familyDoesNotUseSva
  /// Consent identifiers are never reused within a boot. Reaching the end
  /// of the identifier space fails closed rather than authenticating an
  /// old value.
  case consentIdentifiersExhausted
}

public enum SvaConsentAnswer: Equatable, Sendable {
  case consent(SvaConsent)
  case refused(SvaConsentRefusal)
}

public enum SvaConsentManagerEffect: Equatable, Sendable {
  /// A new consent exists. The shell delivers its identifier to the
  /// consenting process, which presents it to the driver inside the family
  /// request that asks for shared virtual addressing.
  case consentGranted(SvaConsent)
  /// The consent identifier must never authenticate again. The kernel
  /// retires any PASID binding made from it through the mandatory
  /// `SvaDomain` sequence before the page-table pin can be released.
  case consentRevoked(UInt64)
}

public struct SvaConsentGrantResult: Equatable, Sendable {
  public let answer: SvaConsentAnswer
  public let effects: [SvaConsentManagerEffect]

  public init(answer: SvaConsentAnswer, effects: [SvaConsentManagerEffect]) {
    self.answer = answer
    self.effects = effects
  }
}

private struct SvaConsentKey: Hashable, Sendable {
  let process: UInt64
  let node: UInt64
}

/// The live consent inventory. A consent is minted only by the client
/// process's own submission — the driver is a presenter, never a grantor —
/// and it authenticates only while the node's slot lease remains exactly
/// the lease the manager validated. Lookup, revalidation and revocation
/// are indexed by process, node and consent identifier so consent
/// management never scans the registry as unrelated devices accumulate
/// shared-virtual-addressing state (DV-017).
public struct SvaConsentBroker: Sendable {
  private var consents: [SvaConsentKey: SvaConsent] = [:]
  private var keysByID: [UInt64: SvaConsentKey] = [:]
  private var keysByNode: [UInt64: Set<SvaConsentKey>] = [:]
  private var keysByProcess: [UInt64: Set<SvaConsentKey>] = [:]
  private var nextConsentID: UInt64 = 1

  public init() {}

  public var activeConsentCount: Int { consents.count }

  private static func liveLease(_ nodeInfo: NodeInfo, lease: GroupLease) -> GroupLease? {
    guard nodeInfo.id != 0, nodeInfo.state == .running,
      let driver = nodeInfo.driver,
      lease.node == nodeInfo.id,
      lease.group != 0, lease.process != 0, lease.epoch != 0,
      lease.process == driver.process
    else { return nil }
    return lease
  }

  private mutating func index(_ key: SvaConsentKey, consent: SvaConsent) {
    consents[key] = consent
    keysByID[consent.id] = key
    keysByNode[key.node, default: []].insert(key)
    keysByProcess[key.process, default: []].insert(key)
  }

  private mutating func revoke(
    _ key: SvaConsentKey, effects: inout [SvaConsentManagerEffect]
  ) {
    guard let consent = consents.removeValue(forKey: key) else { return }
    keysByID.removeValue(forKey: consent.id)
    keysByNode[key.node]?.remove(key)
    if keysByNode[key.node]?.isEmpty == true {
      keysByNode.removeValue(forKey: key.node)
    }
    keysByProcess[key.process]?.remove(key)
    if keysByProcess[key.process]?.isEmpty == true {
      keysByProcess.removeValue(forKey: key.process)
    }
    effects.append(.consentRevoked(consent.id))
  }

  private mutating func revokeIfStale(
    _ key: SvaConsentKey, lease: GroupLease, effects: inout [SvaConsentManagerEffect]
  ) {
    if let consent = consents[key], consent.lease != lease {
      revoke(key, effects: &effects)
    }
  }

  /// Record one client process's consent to shared virtual addressing with
  /// the device node its family session uses. `process` is the manager-
  /// authenticated wire identity of the submitting client, never a value
  /// the driver supplied. `familyNeedsSva` is the trusted family-policy
  /// fact of the node's driver binding. Granting is idempotent: a repeated
  /// grant of the same process/node pair returns the live consent without
  /// a duplicate mutation, so transport retries cannot multiply authority.
  public mutating func grant(
    process: UInt64, node: UInt64,
    nodeInfo: NodeInfo, lease: GroupLease,
    familyNeedsSva: Bool
  ) -> SvaConsentGrantResult {
    var effects: [SvaConsentManagerEffect] = []
    func finish(_ answer: SvaConsentAnswer) -> SvaConsentGrantResult {
      SvaConsentGrantResult(answer: answer, effects: effects)
    }

    guard process != 0, node == nodeInfo.id else { return finish(.refused(.notAParty)) }
    let key = SvaConsentKey(process: process, node: node)
    // A lease change since a live consent was minted invalidates it before
    // any answer is given: a stale consent never authenticates twice.
    revokeIfStale(key, lease: lease, effects: &effects)

    guard Self.liveLease(nodeInfo, lease: lease) != nil
    else { return finish(.refused(.nodeUnavailable)) }
    guard familyNeedsSva else { return finish(.refused(.familyDoesNotUseSva)) }

    if let existing = consents[key] {
      return finish(.consent(existing))
    }
    guard nextConsentID != 0 else {
      return finish(.refused(.consentIdentifiersExhausted))
    }
    let id = nextConsentID
    nextConsentID = id == .max ? 0 : id + 1
    guard let consent = SvaConsent(id: id, process: process, lease: lease)
    else { return finish(.refused(.consentIdentifiersExhausted)) }
    index(key, consent: consent)
    effects.append(.consentGranted(consent))
    return finish(.consent(consent))
  }

  /// Withdraw one process's consent. Consent is continuing authority, not
  /// a one-time permission: withdrawal revokes immediately and the kernel
  /// retires the PASID binding made from it.
  @discardableResult
  public mutating func withdraw(process: UInt64, node: UInt64) -> [SvaConsentManagerEffect] {
    var effects: [SvaConsentManagerEffect] = []
    guard process != 0, node != 0 else { return effects }
    revoke(SvaConsentKey(process: process, node: node), effects: &effects)
    return effects
  }

  /// Revalidate every consent that names a node after the registry reports
  /// a state, binding or slot-lease change. `facts` is nil when the node
  /// has left the registry. Valid unchanged facts produce no effects;
  /// anything else revokes exactly the consents of the affected node —
  /// including a transparent restart's epoch change, whose replacement
  /// instance must be consented to again through the reconnecting client.
  @discardableResult
  public mutating func revalidateNode(
    node: UInt64, facts: (nodeInfo: NodeInfo, lease: GroupLease)?
  ) -> [SvaConsentManagerEffect] {
    var effects: [SvaConsentManagerEffect] = []
    guard node != 0, let keys = keysByNode[node] else { return effects }
    let current = facts.flatMap { Self.liveLease($0.nodeInfo, lease: $0.lease) }
    for key in keys {
      if current == nil || consents[key]?.lease != current {
        revoke(key, effects: &effects)
      }
    }
    return effects
  }

  /// Revoke every consent a process holds, on process exit or on the end
  /// of its last family session. A dead process's page tables must never
  /// remain bindable; the kernel teardown independently retires the PASID
  /// binding itself.
  @discardableResult
  public mutating func processExited(_ process: UInt64) -> [SvaConsentManagerEffect] {
    var effects: [SvaConsentManagerEffect] = []
    guard process != 0, let keys = keysByProcess[process] else { return effects }
    for key in keys {
      revoke(key, effects: &effects)
    }
    return effects
  }

  /// The exact active consent for one process/node pair, for idempotent
  /// transport retries. This is a lookup, not a minting path.
  public func consent(process: UInt64, node: UInt64) -> SvaConsent? {
    consents[SvaConsentKey(process: process, node: node)]
  }

  /// Authentication for the kernel composition's `SvaDomain.bind` gate.
  /// The driver presents the consent identifier the client gave it inside
  /// the family request; equality is exact — identifier, client process
  /// and slot lease all have to match the live manager record, so a
  /// driver cannot bind a process that never consented, a process whose
  /// consent was withdrawn, or a lease its replacement does not own.
  public func validateConsent(_ consent: SvaConsent) -> Bool {
    guard let key = keysByID[consent.id], let active = consents[key]
    else { return false }
    return active == consent
  }
}
