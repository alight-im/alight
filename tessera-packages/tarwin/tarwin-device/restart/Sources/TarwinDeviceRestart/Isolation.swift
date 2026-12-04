import TarwinDevice

/// Why the isolation lease table refused an operation. These are policy
/// failures of the manager or registry composition, never driver-visible
/// errors: accepting one would let two driver instances share an inseparable
/// IOMMU group or let a stale epoch act as the replacement.
public enum IsolationLeaseRejection: Error, Equatable, Sendable {
  case zeroNode
  case zeroGroup
  case zeroProcess
  case zeroEpoch
  case unknownNode(UInt64)
  case nodeAlreadyPresent(node: UInt64, group: UInt64)
  case nodeInAnotherGroup(node: UInt64, group: UInt64, requestedGroup: UInt64)
  case leaseAlreadyLive(GroupLease)
  case staleEpoch(group: UInt64, epochFloor: UInt64, proposedEpoch: UInt64)
}

public enum IsolationLeaseStatus: Equatable, Sendable {
  /// The exact live lease of its group.
  case current
  /// A lease that was valid once but whose group moved to a newer epoch or
  /// was invalidated by removal. The current lease is present when one is live.
  case stale(current: GroupLease?)
  /// The lease does not belong to a group this table knows.
  case foreign
}


public struct IsolationAddition: Equatable, Sendable {
  public let node: UInt64
  public let group: UInt64
  /// The lease invalidated because the group's membership changed while it
  /// was live. Group expansion changes the isolation boundary itself: the old
  /// lease was proof only for the topology in which it was granted.
  public let invalidatedLease: GroupLease?

  public init(node: UInt64, group: UInt64, invalidatedLease: GroupLease?) {
    self.node = node
    self.group = group
    self.invalidatedLease = invalidatedLease
  }
}

public struct IsolationRemoval: Equatable, Sendable {
  public let node: UInt64
  public let group: UInt64
  /// The lease invalidated by the membership change, when the group was live.
  /// Tarwin treats a change in an inseparable group's membership as removal of
  /// the old device topology; no lease of the old topology may survive it.
  public let invalidatedLease: GroupLease?
  public let remainingMembers: [UInt64]

  public init(
    node: UInt64, group: UInt64, invalidatedLease: GroupLease?, remainingMembers: [UInt64]
  ) {
    self.node = node
    self.group = group
    self.invalidatedLease = invalidatedLease
    self.remainingMembers = remainingMembers
  }
}

/// The manager-side isolation inventory for device slots (Tarwin §19.2 and
/// §19.6). The kernel remains authoritative for handle revocation; this table
/// is the manager's exact evidence of which process may currently exercise a
/// group, so a replacement grant is never made from a stale node, epoch or
/// process identity.
///
/// The table enforces one live lease per IOMMU group. That is the only safe
/// interpretation of a group whose members cannot be isolated from one
/// another: a driver of any member can program DMA for the whole group, so two
/// live drivers in it would be outside the failure-containment model.
///
/// Lookup is by hash index and costs the group's own member count only when
/// membership is enumerated. Failure events never scan unrelated nodes.
public struct IsolationLeaseTable: Equatable, Sendable {
  private var groupOfNode: [UInt64: UInt64] = [:]
  private var membersOfGroup: [UInt64: Set<UInt64>] = [:]
  private var liveLease: [UInt64: GroupLease] = [:]
  /// Highest epoch ever granted for the group while that topology is known.
  /// The floor is needed to order replacement leases of a live or partially
  /// removed group. Once the group's last member is gone it is forgotten with
  /// the topology: the kernel's slot epochs are minted monotonically across
  /// hot-plug, and retaining one entry for every historical group would make
  /// the manager grow with years of removal history.
  private var epochFloor: [UInt64: UInt64] = [:]

  public init() {}

  public var nodeCount: Int { groupOfNode.count }
  public var liveLeaseCount: Int { liveLease.count }

  public func group(of node: UInt64) -> UInt64? { groupOfNode[node] }

  /// Members in ascending registry-node order. The order is deterministic for
  /// diagnostics and tests; no semantics depend on it.
  public func members(of group: UInt64) -> [UInt64] {
    (membersOfGroup[group] ?? []).sorted()
  }

  public func lease(for group: UInt64) -> GroupLease? { liveLease[group] }

  public func epochFloor(for group: UInt64) -> UInt64 { epochFloor[group] ?? 0 }

  /// Add a firmware/registry node to an IOMMU group. Membership is immutable:
  /// a node whose group evidence changed must be removed and re-enumerated as
  /// the registry's new node.
  public mutating func addDevice(
    node: UInt64, group: UInt64
  ) -> Result<IsolationAddition, IsolationLeaseRejection> {
    guard node != 0 else { return .failure(.zeroNode) }
    guard group != 0 else { return .failure(.zeroGroup) }
    if let existing = groupOfNode[node] {
      if existing == group { return .failure(.nodeAlreadyPresent(node: node, group: group)) }
      return .failure(
        .nodeInAnotherGroup(node: node, group: existing, requestedGroup: group))
    }
    groupOfNode[node] = group
    membersOfGroup[group, default: []].insert(node)
    // Expansion is as much a topology change as removal: the new member can
    // interact with every existing member of the inseparable group, while the
    // live lease was granted on the smaller boundary. Invalidate it exactly;
    // the monotonic epoch floor still prevents its re-use.
    let invalidated = liveLease.removeValue(forKey: group)
    return .success(IsolationAddition(node: node, group: group, invalidatedLease: invalidated))
  }

  /// Remove one member. Removal of any member invalidates the live lease of
  /// the whole inseparable group: the driver may have programmed the group
  /// through another member, and the kernel registry retires the old topology
  /// as a unit. Other members remain known so the caller can process their own
  /// registry removal events.
  @discardableResult
  public mutating func removeDevice(node: UInt64) -> IsolationRemoval? {
    guard let group = groupOfNode.removeValue(forKey: node) else { return nil }
    var members = membersOfGroup[group] ?? []
    members.remove(node)
    if members.isEmpty {
      membersOfGroup.removeValue(forKey: group)
      epochFloor.removeValue(forKey: group)
    } else {
      membersOfGroup[group] = members
    }
    let invalidated = liveLease.removeValue(forKey: group)
    return IsolationRemoval(
      node: node, group: group, invalidatedLease: invalidated,
      remainingMembers: members.sorted())
  }

  /// Grant the group's slot to one driver process. `epoch` must be newer than
  /// every epoch ever granted for the group and no lease of the group may be
  /// live. The caller obtains the epoch from the kernel/registry lease mint;
  /// this table is the manager-side check that the grant is not stale.
  public mutating func grant(
    node: UInt64, process: UInt64, epoch: UInt64
  ) -> Result<GroupLease, IsolationLeaseRejection> {
    guard node != 0 else { return .failure(.zeroNode) }
    guard process != 0 else { return .failure(.zeroProcess) }
    guard epoch != 0 else { return .failure(.zeroEpoch) }
    guard let group = groupOfNode[node] else { return .failure(.unknownNode(node)) }
    if let live = liveLease[group] { return .failure(.leaseAlreadyLive(live)) }
    let floor = epochFloor[group] ?? 0
    guard epoch > floor else {
      return .failure(.staleEpoch(group: group, epochFloor: floor, proposedEpoch: epoch))
    }
    let lease = GroupLease(node: node, group: group, process: process, epoch: epoch)
    liveLease[group] = lease
    epochFloor[group] = epoch
    return .success(lease)
  }

  /// Revoke exactly this lease. Epoch or process reuse cannot revoke the
  /// replacement by accident: the whole identity must match.
  @discardableResult
  public mutating func revoke(_ lease: GroupLease) -> Bool {
    guard liveLease[lease.group] == lease else { return false }
    liveLease.removeValue(forKey: lease.group)
    return true
  }

  /// Revoke whatever lease is live for `group`, returning it for containment.
  @discardableResult
  public mutating func revokeGroup(_ group: UInt64) -> GroupLease? {
    liveLease.removeValue(forKey: group)
  }

  /// Whether a lease presented by a process or found in manager state is the
  /// one authority for its group right now.
  public func status(of lease: GroupLease) -> IsolationLeaseStatus {
    guard lease.node != 0, lease.group != 0, lease.process != 0, lease.epoch != 0 else {
      return .foreign
    }
    guard groupOfNode[lease.node] == lease.group else { return .foreign }
    if liveLease[lease.group] == lease { return .current }
    if lease.epoch <= epochFloor[lease.group] ?? 0 {
      return .stale(current: liveLease[lease.group])
    }
    // A future lease is not authority yet. It is still of this group, so it is
    // stale relative to the live grant rather than foreign inventory.
    return .stale(current: liveLease[lease.group])
  }
}
