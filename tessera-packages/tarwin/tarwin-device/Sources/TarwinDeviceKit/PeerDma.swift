import TarwinDevice

// DeviceKit's agreement broker for peer-to-peer DMA (Tarwin.md section
// 19.4.4). The kernel enforces the IOMMU mapping and the platform's ACS
// verdict; this manager core is the only place where the two drivers'
// intentions are joined. Everything here is indexed by the exact transfer,
// consent identifier and node so agreement management does not scan the
// registry as unrelated devices accumulate peer state.

/// One exact peer transfer the two drivers negotiate through their family
/// protocols. The aperture is physical memory of the source device; drivers
/// do not name IOMMU groups, process identifiers or slot epochs. The manager
/// binds those live facts itself when it mints a consent.
public struct PeerDmaTransfer: Equatable, Sendable {
  public let sourceNode: UInt64
  public let targetNode: UInt64
  public let aperture: DeviceRange
  public let access: DmaAccess

  public init?(
    sourceNode: UInt64, targetNode: UInt64, aperture: DeviceRange, access: DmaAccess
  ) {
    guard sourceNode != 0, targetNode != 0, sourceNode != targetNode, aperture.valid()
    else { return nil }
    self.sourceNode = sourceNode
    self.targetNode = targetNode
    self.aperture = aperture
    self.access = access
  }
}

/// The manager's current registry and slot facts for one hardware node. The
/// shell supplies them from the registry under its lock; a driver never
/// supplies a lease or a driver-process identity.
public struct PeerDmaNodeFacts: Equatable, Sendable {
  public let nodeInfo: NodeInfo
  public let lease: GroupLease

  public init(nodeInfo: NodeInfo, lease: GroupLease) {
    self.nodeInfo = nodeInfo
    self.lease = lease
  }
}

/// Source-node facts plus the trusted apertures that are device memory. This
/// is deliberately not merely the node's whole MMIO list: a register aperture
/// is not a peer-memory aperture. The registry composition classifies the
/// apertures before constructing this value. The fixed bound is the hardware
/// registry's aperture bound.
public struct PeerDmaSourceFacts: Equatable, Sendable {
  public let node: PeerDmaNodeFacts
  public let memoryApertures: [DeviceRange]

  public init?(node: PeerDmaNodeFacts, memoryApertures: [DeviceRange]) {
    guard memoryApertures.count <= MmioApertureList.capacity else { return nil }
    for aperture in memoryApertures {
      guard aperture.valid() else { return nil }
    }
    for first in 0..<memoryApertures.count {
      for second in (first + 1)..<memoryApertures.count
      where memoryApertures[first].overlaps(memoryApertures[second]) {
        return nil
      }
    }
    self.node = node
    self.memoryApertures = memoryApertures
  }
}

public enum PeerDmaSide: Equatable, Sendable {
  case source
  case target
  case both
}

public enum PeerDmaRefusal: Equatable, Sendable {
  /// The transfer's source or target node is not the node named by the
  /// corresponding trusted facts.
  case nodeFactsMismatch
  /// A node is absent from the running state, has no bound driver, or its
  /// registry binding does not match the live slot lease.
  case sourceUnavailable
  case targetUnavailable
  /// The requesting process is not the driver of either transfer node.
  case notBoundToTransfer
  /// The requested physical range is not wholly inside one trusted memory
  /// aperture of the source device.
  case apertureOutsideSourceDevice
  /// The platform composition did not confirm that ACS and the IOMMU keep
  /// this exact source-target path isolated.
  case pathNotIsolated
  /// Consent identifiers are never reused within a boot. Reaching the end of
  /// the identifier space fails closed rather than authenticating an old value.
  case consentIdentifiersExhausted
}

public enum PeerDmaAgreementAnswer: Equatable, Sendable {
  case waitingForPeer
  case consent(PeerDmaConsent)
  case refused(PeerDmaRefusal)
}

public enum PeerDmaManagerEffect: Equatable, Sendable {
  case agreementRecorded(process: UInt64, side: PeerDmaSide, transfer: PeerDmaTransfer)
  case agreementWithdrawn(process: UInt64, side: PeerDmaSide, transfer: PeerDmaTransfer)
  /// A new authenticated consent exists. The shell delivers it to the target
  /// driver and registers it with the kernel authentication surface.
  case consentMinted(PeerDmaConsent)
  /// The consent identifier must never authenticate again. The shell retires
  /// peer mappings made from it through the target domain before releasing
  /// the kernel reservation.
  case consentRevoked(UInt64)
}

public struct PeerDmaSubmissionResult: Equatable, Sendable {
  public let answer: PeerDmaAgreementAnswer
  public let effects: [PeerDmaManagerEffect]

  public init(answer: PeerDmaAgreementAnswer, effects: [PeerDmaManagerEffect]) {
    self.answer = answer
    self.effects = effects
  }
}

private func peerDmaAccessCode(_ access: DmaAccess) -> UInt8 {
  switch access {
  case .deviceRead: 1
  case .deviceWrite: 2
  case .both: 3
  }
}

private struct PeerDmaTransferKey: Hashable, Sendable {
  let sourceNode: UInt64
  let targetNode: UInt64
  let apertureBase: UInt64
  let apertureLength: UInt64
  let access: UInt8

  init(_ transfer: PeerDmaTransfer) {
    sourceNode = transfer.sourceNode
    targetNode = transfer.targetNode
    apertureBase = transfer.aperture.base
    apertureLength = transfer.aperture.length
    access = peerDmaAccessCode(transfer.access)
  }
}

/// The live agreement and consent inventory. A consent is minted only after
/// exact agreements from the drivers of both slots, and it authenticates only
/// while both leases remain exactly the leases the manager validated. One
/// process that drives both ends satisfies both sides with one agreement:
/// requiring the same process to submit the same intention twice would add no
/// independent authority (DV-125).
public struct PeerDmaConsentBroker: Sendable {
  private struct Agreement: Equatable, Sendable {
    let process: UInt64
    let lease: GroupLease
    let transfer: PeerDmaTransfer
  }

  private struct AgreementPair: Equatable, Sendable {
    var source: Agreement?
    var target: Agreement?
    var isEmpty: Bool { source == nil && target == nil }
  }

  private var agreements: [PeerDmaTransferKey: AgreementPair] = [:]
  private var transfers: [PeerDmaTransferKey: PeerDmaTransfer] = [:]
  private var activeConsents: [PeerDmaTransferKey: PeerDmaConsent] = [:]
  private var consentKeys: [UInt64: PeerDmaTransferKey] = [:]
  private var keysByNode: [UInt64: Set<PeerDmaTransferKey>] = [:]
  private var nextConsentID: UInt64 = 1
  private var agreementTotal = 0

  public init() {}

  public var activeConsentCount: Int { activeConsents.count }
  public var agreementCount: Int { agreementTotal }

  private static func liveLease(_ facts: PeerDmaNodeFacts) -> GroupLease? {
    guard facts.nodeInfo.id != 0, facts.nodeInfo.state == .running,
      let driver = facts.nodeInfo.driver,
      facts.lease.node == facts.nodeInfo.id,
      facts.lease.group != 0, facts.lease.process != 0, facts.lease.epoch != 0,
      facts.lease.process == driver.process
    else { return nil }
    return facts.lease
  }

  private static func apertureCovered(_ aperture: DeviceRange, in apertures: [DeviceRange]) -> Bool {
    for candidate in apertures where candidate.contains(aperture) { return true }
    return false
  }

  private mutating func rememberKey(
    _ key: PeerDmaTransferKey, transfer: PeerDmaTransfer
  ) {
    transfers[key] = transfer
    keysByNode[key.sourceNode, default: []].insert(key)
    keysByNode[key.targetNode, default: []].insert(key)
  }

  private mutating func pruneKey(_ key: PeerDmaTransferKey) {
    guard (agreements[key]?.isEmpty ?? true), activeConsents[key] == nil else { return }
    agreements.removeValue(forKey: key)
    transfers.removeValue(forKey: key)
    keysByNode[key.sourceNode]?.remove(key)
    if keysByNode[key.sourceNode]?.isEmpty == true {
      keysByNode.removeValue(forKey: key.sourceNode)
    }
    keysByNode[key.targetNode]?.remove(key)
    if keysByNode[key.targetNode]?.isEmpty == true {
      keysByNode.removeValue(forKey: key.targetNode)
    }
  }

  private mutating func revokeConsent(
    _ key: PeerDmaTransferKey, effects: inout [PeerDmaManagerEffect]
  ) {
    guard let consent = activeConsents.removeValue(forKey: key) else { return }
    consentKeys.removeValue(forKey: consent.id)
    effects.append(.consentRevoked(consent.id))
  }

  private mutating func removeAgreement(
    _ key: PeerDmaTransferKey, side: PeerDmaSide,
    effects: inout [PeerDmaManagerEffect]
  ) {
    guard var pair = agreements[key], let transfer = transfers[key] else { return }
    var removed: [Agreement] = []
    var removedSource = false
    var removedTarget = false
    if side == .source || side == .both {
      if let agreement = pair.source {
        removed.append(agreement)
        pair.source = nil
        removedSource = true
      }
    }
    if side == .target || side == .both {
      if let agreement = pair.target {
        removed.append(agreement)
        pair.target = nil
        removedTarget = true
      }
    }
    guard !removed.isEmpty else {
      agreements[key] = pair
      return
    }
    agreementTotal -= removed.count
    if pair.isEmpty {
      agreements.removeValue(forKey: key)
    } else {
      agreements[key] = pair
    }
    let process = removed[0].process
    let sameProcess = removed.allSatisfy { $0.process == process }
    // One side's removal is exact. `.both` is used only when this operation
    // really removed both sides; a process cannot use withdrawal of one side
    // to erase the other driver's agreement.
    let removedSide: PeerDmaSide =
      removedSource && removedTarget ? .both : removedSource ? .source : .target
    effects.append(
      .agreementWithdrawn(
        process: sameProcess ? process : 0,
        side: removedSide,
        transfer: transfer))
    pruneKey(key)
  }

  private mutating func removeNoncurrentAgreements(
    _ key: PeerDmaTransferKey, sourceLease: GroupLease, targetLease: GroupLease,
    effects: inout [PeerDmaManagerEffect]
  ) {
    if let agreement = agreements[key]?.source,
      agreement.lease != sourceLease || agreement.process != sourceLease.process
    {
      removeAgreement(key, side: .source, effects: &effects)
    }
    if let agreement = agreements[key]?.target,
      agreement.lease != targetLease || agreement.process != targetLease.process
    {
      removeAgreement(key, side: .target, effects: &effects)
    }
    if let consent = activeConsents[key], consent.source != sourceLease || consent.target != targetLease {
      revokeConsent(key, effects: &effects)
    }
  }

  /// Record one driver's exact agreement and mint the consent when the peer
  /// has already recorded the same transfer. Re-submitting the same agreement
  /// is idempotent: it produces no duplicate mutation and returns the live
  /// consent when one exists. Platform isolation is a trusted input here; the
  /// kernel independently enforces it again at mapping installation.
  public mutating func submitAgreement(
    process: UInt64, transfer: PeerDmaTransfer,
    source: PeerDmaSourceFacts, target: PeerDmaNodeFacts,
    platformIsolationConfirmed: Bool
  ) -> PeerDmaSubmissionResult {
    var effects: [PeerDmaManagerEffect] = []
    func finish(_ answer: PeerDmaAgreementAnswer) -> PeerDmaSubmissionResult {
      PeerDmaSubmissionResult(answer: answer, effects: effects)
    }

    guard transfer.sourceNode == source.node.nodeInfo.id,
      transfer.targetNode == target.nodeInfo.id
    else { return finish(.refused(.nodeFactsMismatch)) }

    let key = PeerDmaTransferKey(transfer)
    removeNoncurrentAgreements(
      key, sourceLease: source.node.lease, targetLease: target.lease, effects: &effects)

    // Authority is decided before device or platform details so an unrelated
    // process cannot use the answer to probe node state, aperture layout or
    // the platform's isolation verdict.
    let controlsSource = process != 0 && process == source.node.lease.process
    let controlsTarget = process != 0 && process == target.lease.process
    guard controlsSource || controlsTarget
    else { return finish(.refused(.notBoundToTransfer)) }

    guard let sourceLease = Self.liveLease(source.node)
    else { return finish(.refused(.sourceUnavailable)) }
    guard let targetLease = Self.liveLease(target)
    else { return finish(.refused(.targetUnavailable)) }
    guard Self.apertureCovered(transfer.aperture, in: source.memoryApertures)
    else { return finish(.refused(.apertureOutsideSourceDevice)) }
    guard platformIsolationConfirmed else { return finish(.refused(.pathNotIsolated)) }

    rememberKey(key, transfer: transfer)
    var pair = agreements[key] ?? AgreementPair()
    var insertedSource = false
    var insertedTarget = false
    if controlsSource {
      let agreement = Agreement(process: process, lease: sourceLease, transfer: transfer)
      if pair.source != agreement {
        if pair.source == nil { agreementTotal += 1 }
        pair.source = agreement
        insertedSource = true
      }
    }
    if controlsTarget {
      let agreement = Agreement(process: process, lease: targetLease, transfer: transfer)
      if pair.target != agreement {
        if pair.target == nil { agreementTotal += 1 }
        pair.target = agreement
        insertedTarget = true
      }
    }
    agreements[key] = pair
    if insertedSource || insertedTarget {
      let side: PeerDmaSide =
        insertedSource && insertedTarget ? .both : insertedSource ? .source : .target
      effects.append(.agreementRecorded(process: process, side: side, transfer: transfer))
    }

    if let consent = activeConsents[key] {
      return finish(.consent(consent))
    }
    guard pair.source != nil, pair.target != nil else {
      return finish(.waitingForPeer)
    }
    guard nextConsentID != 0 else {
      return finish(.refused(.consentIdentifiersExhausted))
    }
    let id = nextConsentID
    nextConsentID = id == .max ? 0 : id + 1
    guard let consent = PeerDmaConsent(
      id: id, source: sourceLease, target: targetLease,
      aperture: transfer.aperture, access: transfer.access)
    else {
      return finish(.refused(.consentIdentifiersExhausted))
    }
    activeConsents[key] = consent
    consentKeys[id] = key
    effects.append(.consentMinted(consent))
    return finish(.consent(consent))
  }

  /// Withdraw one participant's agreement. The other participant's agreement
  /// remains recorded, but an active consent is revoked immediately: peer DMA
  /// is continuing mutual authority, not a one-time permission that survives
  /// withdrawal.
  @discardableResult
  public mutating func withdrawAgreement(
    process: UInt64, transfer: PeerDmaTransfer
  ) -> [PeerDmaManagerEffect] {
    var effects: [PeerDmaManagerEffect] = []
    let key = PeerDmaTransferKey(transfer)
    guard process != 0, let pair = agreements[key] else { return effects }
    var side: PeerDmaSide?
    if pair.source?.process == process, pair.target?.process == process {
      side = .both
    } else if pair.source?.process == process {
      side = .source
    } else if pair.target?.process == process {
      side = .target
    }
    guard let side else { return effects }
    removeAgreement(key, side: side, effects: &effects)
    if activeConsents[key] != nil {
      revokeConsent(key, effects: &effects)
    }
    pruneKey(key)
    return effects
  }

  /// Revalidate every agreement and consent that names a node after the
  /// registry reports a state, binding or slot-lease change. `facts` is nil
  /// when the node has left the registry. Valid unchanged facts produce no
  /// effects; anything else invalidates only the agreements and consents of
  /// the affected transfer keys.
  @discardableResult
  public mutating func revalidateNode(
    node: UInt64, facts: PeerDmaNodeFacts?
  ) -> [PeerDmaManagerEffect] {
    var effects: [PeerDmaManagerEffect] = []
    guard node != 0, let keys = keysByNode[node] else { return effects }
    let current = facts.flatMap { Self.liveLease($0) }
    for key in keys {
      if key.sourceNode == node, let agreement = agreements[key]?.source,
        current == nil || agreement.lease != current || agreement.process != current?.process
      {
        removeAgreement(key, side: .source, effects: &effects)
      }
      if key.targetNode == node, let agreement = agreements[key]?.target,
        current == nil || agreement.lease != current || agreement.process != current?.process
      {
        removeAgreement(key, side: .target, effects: &effects)
      }
      if let consent = activeConsents[key] {
        let consentLease = key.sourceNode == node ? consent.source : consent.target
        if current == nil || consentLease != current {
          revokeConsent(key, effects: &effects)
        }
      }
      pruneKey(key)
    }
    return effects
  }

  /// The exact active consent for a transfer, for idempotent transport
  /// retries. This is a lookup, not a minting path.
  public func consent(for transfer: PeerDmaTransfer) -> PeerDmaConsent? {
    activeConsents[PeerDmaTransferKey(transfer)]
  }

  /// Authentication for the kernel composition's `createPeer` validation
  /// closure. Equality is exact: identifier, source and target leases,
  /// aperture and access all have to match the live manager record.
  public func validateConsent(_ consent: PeerDmaConsent) -> Bool {
    guard let key = consentKeys[consent.id], let active = activeConsents[key]
    else { return false }
    return active == consent
  }
}
