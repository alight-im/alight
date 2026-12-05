import KCore
import TarwinMM

/// A consumer of one translated page. The processor in an address space and
/// a device context bound to that address space are different consumers even
/// when they use the same page tables: revoking one never implies the other
/// has dropped its cached translation (section 13.12).
public enum VirtConsumerKind: UInt8, Equatable, Sendable {
  case cpu = 1
  case devicePageRequest = 2
  case deviceTranslatedAccess = 3
}

public struct VirtConsumer: Equatable, Sendable {
  public let kind: VirtConsumerKind
  /// The process/address-space identity the binding or CPU context names.
  public let addressSpace: UInt64
  public let device: UInt64
  public let pasid: UInt32

  public init(kind: VirtConsumerKind, addressSpace: UInt64, device: UInt64, pasid: UInt32) {
    self.kind = kind
    self.addressSpace = addressSpace
    self.device = device
    self.pasid = pasid
  }

  public static func cpu(addressSpace: UInt64) -> VirtConsumer {
    VirtConsumer(kind: .cpu, addressSpace: addressSpace, device: 0, pasid: 0)
  }

  public static func devicePageRequest(device: UInt64, pasid: UInt32, addressSpace: UInt64) -> VirtConsumer {
    VirtConsumer(kind: .devicePageRequest, addressSpace: addressSpace, device: device, pasid: pasid)
  }

  public static func deviceTranslatedAccess(device: UInt64, pasid: UInt32, addressSpace: UInt64) -> VirtConsumer {
    VirtConsumer(kind: .deviceTranslatedAccess, addressSpace: addressSpace, device: device, pasid: pasid)
  }

  /// Zero is never a live kernel identity. CPU consumers deliberately carry
  /// no device tuple; device consumers must carry the whole tuple because an
  /// invalidation for the wrong device or PASID is not evidence of revocation.
  public var valid: Bool {
    switch kind {
    case .cpu:
      return addressSpace != 0 && device == 0 && pasid == 0
    case .devicePageRequest, .deviceTranslatedAccess:
      return addressSpace != 0 && device != 0 && pasid != 0
    }
  }
}

/// Stable mixing input of the consumer chains shared by the reverse
/// translation index and the in-flight fault index. Keeping the tuple mixing
/// in one place prevents the two indexes from disagreeing about which
/// identities must remain distinct: CPU context, device, PASID and bound
/// address space all participate in every consumer bucket.
func virtConsumerChainHash(_ consumer: VirtConsumer) -> UInt64 {
  let kind = UInt64(consumer.kind.rawValue)
  let pasid = UInt64(consumer.pasid)
  return consumer.addressSpace ^ (consumer.device &* 0x2545_f491_4f6c_dd1d)
    ^ (pasid << 32) ^ kind
}

/// Exact backing-storage identity supplied by the memory composition.
/// `backing` is the coordination key: clone aliases in different object pages
/// that share one copy-on-write frame must carry the same nonzero backing key,
/// while a private copy, compressed representation, swap slot or replacement
/// frame carries a different one. `object` and `page` record the logical entry
/// the composition used to reach that storage; equality is deliberately the
/// backing key alone because sharing and revocation are properties of storage,
/// not of the object entry that happened to fault first.
public struct VirtBackingIdentity: Equatable, Sendable {
  public let backing: UInt64
  public let object: UInt64
  public let page: Int

  public init(object: UInt64, page: Int, backing: UInt64) {
    self.backing = backing
    self.object = object
    self.page = page
  }

  public static func == (left: VirtBackingIdentity, right: VirtBackingIdentity) -> Bool {
    left.backing == right.backing
  }

  public var valid: Bool { backing != 0 && object != 0 && page >= 0 }
  public static var inactive: VirtBackingIdentity {
    VirtBackingIdentity(object: 0, page: -1, backing: 0)
  }
}

/// Logical backing of one object page at the instant a fault is classified.
/// This is a snapshot: the serialized memory owner may change the object
/// after classification, and the transaction validates handoff state again
/// before publication.
public enum VirtBackingKind: UInt8, Equatable, Sendable {
  case hole = 0
  case demandZero = 1
  case resident = 2
  case copyOnWrite = 3
  case fileShared = 4
  case filePrivate = 5
  case compressed = 6
  case swapped = 7
  case physical = 8
  case contiguous = 9
  case code = 10
}

/// The pager lease a file-backed page currently carries. It is backing
/// ownership, not a translation consumer count. `write` means the pager has
/// granted the exclusive writable lease; `dirty` means writeback owes the
/// page to storage.
public struct VirtPagerLease: Equatable, Sendable {
  public let token: UInt64
  public let physical: UInt64
  public var write: Bool
  public var dirty: Bool

  public init(token: UInt64, physical: UInt64, write: Bool = false, dirty: Bool = false) {
    self.token = token
    self.physical = physical
    self.write = write
    self.dirty = dirty
  }

  public var valid: Bool { token != 0 && physical != 0 }
}

public struct VirtBackingSnapshot: Equatable, Sendable {
  public let identity: VirtBackingIdentity
  public let kind: VirtBackingKind
  /// True when the object entry is the only owner of the frame. Copy-on-write
  /// and file-private snapshots report false even when only one mapping is
  /// presently visible; ownership, not lookup luck, decides whether a write
  /// may be published without a copy.
  public let exclusive: Bool
  public let lease: VirtPagerLease?
  public let cachePolicy: MemoryCachePolicy
  /// Whether this logical page carries memory tags. Compression and swap
  /// preserve them with the page; private copies and zero initialization must
  /// produce the same logical tag state rather than regenerating or dropping it.
  public let tagged: Bool

  public init(
    identity: VirtBackingIdentity, kind: VirtBackingKind, exclusive: Bool,
    lease: VirtPagerLease? = nil, cachePolicy: MemoryCachePolicy = .writeBack,
    tagged: Bool = false
  ) {
    self.identity = identity
    self.kind = kind
    self.exclusive = exclusive
    self.lease = lease
    self.cachePolicy = cachePolicy
    self.tagged = tagged
  }
}

/// Which mutation is asking for ownership of backing storage. The exact
/// owner matters because cancellation and completion of one mutation must
/// never finish another mutation's handoff.
public enum VirtBackingMutation: UInt8, Equatable, Sendable {
  case copyOnWrite = 1
  case privateFileCopy = 2
  case fileWriteUpgrade = 3
  case compression = 4
  case swapOut = 5
  case decommit = 6
  case objectDestruction = 7
  case purge = 8
  case cachePolicyChange = 9
  /// Authority-only memory-protection changes. They do not move backing
  /// storage, but no already published translation may retain access the
  /// protection change withdraws (section 13.4).
  case protectToNone = 10
  case protectToRead = 11
  case protectToReadWrite = 12
  case protectToReadExecute = 13
}

/// The backing mutation exactly corresponding to a memory protection. The
/// mapping owner still performs its own object-right validation; this is the
/// revocation class of the change once that validation has passed.
public func virtProtectionMutation(_ protection: MemoryProtection) -> VirtBackingMutation {
  switch protection {
  case .none: return .protectToNone
  case .read: return .protectToRead
  case .readWrite: return .protectToReadWrite
  case .readExecute: return .protectToReadExecute
  }
}


/// Whether a mutation hands the old backing storage to a different owner or
/// destroys that ownership epoch. Authority-only mutations still require their
/// scoped translations to be revoked, but the same backing and lease remain
/// the object's backing afterwards and the ledger epoch must reopen rather
/// than releasing the lease.
public func virtBackingMutationHandsOffStorage(_ mutation: VirtBackingMutation) -> Bool {
  switch mutation {
  case .copyOnWrite, .privateFileCopy, .compression, .swapOut, .decommit,
    .objectDestruction, .purge:
    return true
  case .fileWriteUpgrade, .cachePolicyChange, .protectToNone, .protectToRead,
    .protectToReadWrite, .protectToReadExecute:
    return false
  }
}

/// Translation consumers whose access a mutation must prove gone before the
/// mutation runs. Storage replacement needs every consumer, even read-only
/// ones, because the frame itself may be reused. Authority-only changes need
/// only the authorities being withdrawn: a shared-file write upgrade or a
/// change to read-execute withdraws write authority, a change to read-write
/// withdraws execute authority, and a change to read withdraws both. Tarwin's
/// W^X rule makes those authorities disjoint in one live translation.
public func virtBackingMutationRevocationScope(
  _ mutation: VirtBackingMutation
) -> VirtRevocationScope {
  switch mutation {
  case .copyOnWrite, .privateFileCopy, .compression, .swapOut, .decommit,
    .objectDestruction, .purge, .cachePolicyChange, .protectToNone:
    return .allConsumers
  case .fileWriteUpgrade, .protectToReadExecute:
    return .writableConsumers
  case .protectToReadWrite:
    return .executeConsumers
  case .protectToRead:
    return .writableOrExecuteConsumers
  }
}

/// Exact scoped consumer count of one handoff snapshot. The ledger maintains
/// these counts in the same serialized operations that publish and revoke the
/// reverse-index relation, so they are memory-owner evidence rather than a
/// count trusted back from a translation owner. Write and execute consumers
/// are disjoint under Tarwin's W^X rule, which makes their sum exact for the
/// read-only protection scope.
func virtRevocationConsumerCount(
  _ snapshot: VirtHandoffSnapshot, scope: VirtRevocationScope
) -> Int {
  switch scope {
  case .none: return 0
  case .allConsumers: return snapshot.consumers
  case .writableConsumers: return snapshot.writeConsumers
  case .executeConsumers: return snapshot.executeConsumers
  case .writableOrExecuteConsumers:
    return snapshot.writeConsumers + snapshot.executeConsumers
  }
}

/// The states of the backing-storage handoff ledger. `open` backing may gain
/// translation consumers. Once a mutation asks for ownership no new consumer
/// is admitted; when the consumers already published are all revoked the
/// backing is `readyForMutation`. Only then may a copy, compressor, swapper,
/// decommit or pager release touch or hand off the storage.
public enum VirtBackingHandoffState: UInt8, Equatable, Sendable {
  case open = 1
  case transferRequested = 2
  case readyForMutation = 3
}

public struct VirtBackingRelease: Equatable, Sendable {
  public let identity: VirtBackingIdentity
  public let lease: VirtPagerLease?

  public init(identity: VirtBackingIdentity, lease: VirtPagerLease?) {
    self.identity = identity
    self.lease = lease
  }
}
