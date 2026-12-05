import TarwinMM

public enum VirtFaultAccess: UInt8, Equatable, Sendable {
  case read = 0
  case write = 1
  case execute = 2
}

public enum VirtFaultOrigin: UInt8, Equatable, Sendable {
  case user = 0
  case kernelUserCopy = 1
  case kernel = 2
  /// A PRI or ATS request of a device bound to the process's tables. Section
  /// 13.12 requires it to take the same backing and permission path as a CPU
  /// fault; the consumer, not this classification, is what differs.
  case device = 3
}

public enum VirtFaultCause: UInt8, Equatable, Sendable {
  case translation = 0
  case permission = 1
  case tagCheck = 2
}

/// Snapshot proof that a device consumer is bound to the process page tables
/// it is asking about. The binding table itself remains in the memory owner;
/// the fault path requires this exact snapshot so a device tuple cannot be
/// serviced merely because it is syntactically valid.
public struct VirtDeviceBindingSnapshot: Equatable, Sendable {
  public let consumer: VirtConsumer
  /// Generation of the page-table binding the device was using when the PRI
  /// or ATS request was taken. Zero is never a bound epoch.
  public let pageTableEpoch: UInt64

  public init(consumer: VirtConsumer, pageTableEpoch: UInt64) {
    self.consumer = consumer
    self.pageTableEpoch = pageTableEpoch
  }

  public var valid: Bool {
    consumer.valid && consumer.kind != .cpu && pageTableEpoch != 0
  }
}

public struct VirtFaultRequest: Equatable, Sendable {
  public let consumer: VirtConsumer
  public let address: UInt64
  public let access: VirtFaultAccess
  public let origin: VirtFaultOrigin
  public let cause: VirtFaultCause
  /// User translation width of the address space (47 or the architecture's
  /// valid wider mode). The kernel-origin decision needs the exact boundary;
  /// the mapping lookup is already architecture-decoded.
  public let userBits: UInt8
  /// Base page size of the address space, used only to prove the page base a
  /// publication completion names is the faulting page.
  public let pageSize: UInt64
  /// Architecture whose fault entry decoded this request. Large-page sizes and
  /// user-width rules are architecture-specific even when two architectures
  /// share a base page size.
  public let architecture: MemoryArchitecture
  /// Device-binding evidence for a PRI/ATS request. CPU and kernel-copy
  /// requests carry none; device requests must carry a snapshot naming the
  /// same consumer.
  public let deviceBinding: VirtDeviceBindingSnapshot?

  public init(
    consumer: VirtConsumer, address: UInt64, access: VirtFaultAccess,
    origin: VirtFaultOrigin, cause: VirtFaultCause, userBits: UInt8, pageSize: UInt64,
    architecture: MemoryArchitecture, deviceBinding: VirtDeviceBindingSnapshot? = nil
  ) {
    self.consumer = consumer
    self.address = address
    self.access = access
    self.origin = origin
    self.cause = cause
    self.userBits = userBits
    self.pageSize = pageSize
    self.architecture = architecture
    self.deviceBinding = deviceBinding
  }

  public var valid: Bool {
    guard consumer.valid, validUserAddressWidth(architecture, userBits: userBits),
      pageSize == (architecture == .aarch64 ? 16384 : 4096),
      (origin == .device) == (consumer.kind != .cpu)
    else { return false }
    if origin == .device {
      guard let deviceBinding, deviceBinding.valid, deviceBinding.consumer == consumer
      else { return false }
    } else if deviceBinding != nil {
      return false
    }
    return true
  }

  public var pageBase: UInt64 {
    pageSize == 0 ? 0 : address - address % pageSize
  }

  public var userAddress: Bool {
    guard userBits < 64 else { return false }
    return address < (UInt64(1) << UInt64(userBits))
  }
}

public enum VirtExceptionKind: UInt8, Equatable, Sendable {
  case pageNotMapped = 0
  case permission = 1
  case guardBelow = 2
  case guardAbove = 3
  case tagCheck = 4
  case backingFailure = 5
}

public struct VirtFaultException: Equatable, Sendable {
  public let kind: VirtExceptionKind
  public let address: UInt64
  public let guardedMappingBase: UInt64

  public init(kind: VirtExceptionKind, address: UInt64, guardedMappingBase: UInt64 = 0) {
    self.kind = kind
    self.address = address
    self.guardedMappingBase = guardedMappingBase
  }
}

public enum VirtKernelFaultPanic: UInt8, Equatable, Sendable {
  case kernelAddress = 0
  case userAddressOutsideCopy = 1
}

public enum VirtFaultTerminal: Equatable, Sendable {
  case exception(VirtFaultException)
  case copyFault(VirtFaultException)
  case kernelPanic(VirtKernelFaultPanic)
  /// Reclamation must free a frame before the backing operation can run.
  case waitForMemory
  /// A translation or device invalidation refused during mandatory revocation.
  case tablesRefused
  /// Fixed caller-owned coordination storage is full. This is a kernel
  /// configuration failure surfaced explicitly rather than a user exception:
  /// section 32 sizing must provision coordination storage with mappings.
  case configurationExhausted
  /// Publication lost a race with a backing transfer. The access is retried
  /// as a fresh fault; no user-visible failure is synthesized.
  case retry
}

public enum VirtBackingOperation: UInt8, Equatable, Sendable {
  case none = 0
  case zeroFill = 1
  case copyOnWrite = 2
  case copyPrivateFile = 3
  case pagerRead = 4
  case pagerWriteUpgrade = 5
  case decompress = 6
  case swapIn = 7
}

/// Translations that must be gone before backing storage is mutated or its
/// ownership is handed to another backing user. `writableConsumers` is enough
/// when the frame remains the same and only write authority changes (a shared
/// file write lease). `allConsumers` is mandatory whenever the backing frame
/// itself is replaced or leaves the object.
public enum VirtRevocationScope: UInt8, Equatable, Sendable {
  case none = 0
  case writableConsumers = 1
  case allConsumers = 2
  case executeConsumers = 3
  case writableOrExecuteConsumers = 4
}

public enum VirtPublicationPermission: UInt8, Equatable, Sendable {
  case readOnly = 1
  case writable = 2
  case executable = 3
}

public struct VirtPublication: Equatable, Sendable {
  public let permission: VirtPublicationPermission
  public let cachePolicy: MemoryCachePolicy
  /// Transparent large-page span the translation owner may merge after the
  /// faulting base page is published. Nil means base-page publication only.
  public let largePageSize: UInt64?

  public init(
    permission: VirtPublicationPermission, cachePolicy: MemoryCachePolicy,
    largePageSize: UInt64? = nil
  ) {
    self.permission = permission
    self.cachePolicy = cachePolicy
    self.largePageSize = largePageSize
  }
}

public struct VirtFaultResolutionPlan: Equatable, Sendable {
  public let backing: VirtBackingSnapshot
  public let revocation: VirtRevocationScope
  public let operation: VirtBackingOperation
  public let publication: VirtPublication
  /// Generation of the mapping snapshot this plan was made from. Backing I/O
  /// may leave the memory owner's serialization; publication must be refused
  /// if the mapping generation has moved.
  public let mappingEpoch: UInt64

  public init(
    backing: VirtBackingSnapshot, revocation: VirtRevocationScope,
    operation: VirtBackingOperation, publication: VirtPublication, mappingEpoch: UInt64
  ) {
    self.backing = backing
    self.revocation = revocation
    self.operation = operation
    self.publication = publication
    self.mappingEpoch = mappingEpoch
  }
}

public enum VirtFaultPlan: Equatable, Sendable {
  case terminal(VirtFaultTerminal)
  case resolve(VirtFaultResolutionPlan)
}

/// The mapping lookup supplied to the fault planner. Guard classification is
/// the address-space owner's exact interval decision; the planner consumes it
/// rather than rediscovering it with a second scan.
public enum VirtMappingLookup: Equatable, Sendable {
  case unmapped
  case guardBelow(mappingBase: UInt64)
  case guardAbove(mappingBase: UInt64)
  case mapping(VirtMappingSnapshot)
}

/// Evidence the serialized memory owner has already proved about one
/// architecture-supported large-page span around the fault. The fault planner
/// validates the geometry and backing kind; it does not scan neighboring pages
/// or guess which sizes an architecture has.
public struct VirtLargePageEvidence: Equatable, Sendable {
  public let size: UInt64
  public let aligned: Bool
  public let fullyPopulated: Bool

  public init(size: UInt64, aligned: Bool, fullyPopulated: Bool) {
    self.size = size
    self.aligned = aligned
    self.fullyPopulated = fullyPopulated
  }
}

public struct VirtMappingSnapshot: Equatable, Sendable {
  public let base: UInt64
  public let size: UInt64
  public let readable: Bool
  public let writable: Bool
  public let executable: Bool
  public let backing: VirtBackingSnapshot
  public let largePage: VirtLargePageEvidence?
  /// Address-space generation of this exact mapping snapshot. Zero is not a
  /// valid generation; it would make stale-proofing indistinguishable from no
  /// proof at all.
  public let mappingEpoch: UInt64

  public init(
    base: UInt64, size: UInt64, readable: Bool, writable: Bool, executable: Bool,
    backing: VirtBackingSnapshot, largePage: VirtLargePageEvidence? = nil,
    mappingEpoch: UInt64
  ) {
    self.base = base
    self.size = size
    self.readable = readable
    self.writable = writable
    self.executable = executable
    self.backing = backing
    self.largePage = largePage
    self.mappingEpoch = mappingEpoch
  }

  public func contains(_ address: UInt64) -> Bool {
    size != 0 && address >= base && address - base < size
  }
}

private func virtFailure(
  _ request: VirtFaultRequest, _ kind: VirtExceptionKind, guarded: UInt64 = 0
) -> VirtFaultPlan {
  let exception = VirtFaultException(kind: kind, address: request.address, guardedMappingBase: guarded)
  if request.origin == .kernelUserCopy {
    return .terminal(.copyFault(exception))
  }
  return .terminal(.exception(exception))
}

/// The architecture-neutral section 13.5 fault policy. It decides only what
/// must happen, never how a table entry is written: revocation first when the
/// backing frame or write authority may otherwise escape, then the backing
/// operation, then publication. The ordering is explicit because a writable
/// translation left in place across copy-on-write would let a consumer write
/// the old shared frame after the copy was made.
public func planVirtFault(_ request: VirtFaultRequest, lookup: VirtMappingLookup) -> VirtFaultPlan {
  guard request.valid else { return .terminal(.kernelPanic(.userAddressOutsideCopy)) }

  switch request.origin {
  case .kernel:
    return .terminal(.kernelPanic(request.userAddress ? .userAddressOutsideCopy : .kernelAddress))
  case .kernelUserCopy:
    if request.access == .execute { return .terminal(.kernelPanic(.userAddressOutsideCopy)) }
  case .user, .device:
    break
  }

  guard request.userAddress else { return virtFailure(request, .pageNotMapped) }
  if request.cause == .tagCheck { return virtFailure(request, .tagCheck) }

  let mapping: VirtMappingSnapshot
  switch lookup {
  case .unmapped:
    return virtFailure(request, .pageNotMapped)
  case .guardBelow(let base):
    return virtFailure(request, .guardBelow, guarded: base)
  case .guardAbove(let base):
    return virtFailure(request, .guardAbove, guarded: base)
  case .mapping(let found):
    mapping = found
  }

  guard mapping.contains(request.address), mapping.backing.identity.valid else {
    return virtFailure(request, .pageNotMapped)
  }
  guard mapping.mappingEpoch != 0 else { return virtFailure(request, .backingFailure) }
  let permitted =
    switch request.access {
    case .read: mapping.readable
    case .write: mapping.writable
    case .execute: mapping.executable
    }
  guard permitted else { return virtFailure(request, .permission) }

  let backing = mapping.backing
  if let lease = backing.lease, !lease.valid {
    return virtFailure(request, .backingFailure)
  }
  switch backing.kind {
  case .fileShared, .filePrivate, .physical, .contiguous, .code:
    // Memory tagging is a property of ordinary memory backed by RAM. File-cache
    // storage, device memory and sealed code do not acquire a per-process heap
    // tag state by being mapped into one.
    if backing.tagged { return virtFailure(request, .backingFailure) }
  case .hole, .demandZero, .copyOnWrite, .compressed, .swapped, .resident:
    break
  }
  var revocation: VirtRevocationScope = .none
  var operation: VirtBackingOperation = .none
  var permission: VirtPublicationPermission

  switch backing.kind {
  case .hole:
    return virtFailure(request, .backingFailure)
  case .demandZero:
    operation = .zeroFill
    permission = request.access == .write ? .writable : (request.access == .execute ? .executable : .readOnly)
  case .copyOnWrite:
    if request.access == .write {
      if backing.exclusive {
        // Copy-on-write is ownership, not a permanent write barrier. When the
        // object entry is the frame's only owner there is no sharer left to
        // protect, so the write uses the resident frame and does not allocate
        // a copy merely because the frame arrived through a clone.
        permission = .writable
      } else {
        revocation = .allConsumers
        operation = .copyOnWrite
        permission = .writable
      }
    } else {
      permission = request.access == .execute ? .executable : .readOnly
    }
  case .fileShared:
    if request.access == .write {
      if backing.lease?.write == true {
        // Once the pager's writable lease is held, additional writable
        // publications use the same file-cache frame. They must not revoke
        // existing writable consumers or perform a second lease upgrade.
        permission = .writable
      } else if backing.lease == nil {
        // A write that finds no lease is not an upgrade: there is no read
        // lease whose token the pager could atomically retarget, and no
        // consumer exists on a hole that has never had storage. The pager
        // supplies the cache page through the read path, minted writable
        // because the fault is a write; the completion is a lease arrival,
        // exactly as a read fault's, never an in-place authority change of
        // backing the fault classified.
        operation = .pagerRead
        permission = .writable
      } else {
        // The frame remains the file-cache frame, but writable authority must
        // not bypass the pager's exclusive-lease upgrade through a stale write
        // translation. Read-only consumers may remain; writable ones cannot.
        revocation = .writableConsumers
        operation = .pagerWriteUpgrade
        permission = .writable
      }
    } else {
      operation = backing.lease == nil ? .pagerRead : .none
      permission = request.access == .execute ? .executable : .readOnly
    }
  case .filePrivate:
    if request.access == .write {
      revocation = .allConsumers
      operation = .copyPrivateFile
      permission = .writable
    } else {
      operation = backing.lease == nil ? .pagerRead : .none
      permission = .readOnly
    }
  case .compressed:
    operation = .decompress
    permission = request.access == .write ? .writable : (request.access == .execute ? .executable : .readOnly)
  case .swapped:
    operation = .swapIn
    permission = request.access == .write ? .writable : (request.access == .execute ? .executable : .readOnly)
  case .resident:
    if request.access == .write {
      if backing.exclusive {
        permission = .writable
      } else {
        revocation = .allConsumers
        operation = .copyOnWrite
        permission = .writable
      }
    } else {
      permission = request.access == .execute ? .executable : .readOnly
    }
  case .physical, .contiguous:
    // Device and DMA memory is write-through shared backing. It is never
    // copy-on-write: duplicating a device frame would not duplicate the
    // device, and object cloning is not what gives two mappings the same MMIO
    // or contiguous memory.
    permission = request.access == .write ? .writable : (request.access == .execute ? .executable : .readOnly)
  case .code:
    // A code object is the only executable backing and is sealed before it
    // may execute. Writable publication is never a fault resolution for it.
    if request.access == .write { return virtFailure(request, .permission) }
    permission = request.access == .execute ? .executable : .readOnly
  }

  // A read fault never receives a writable translation even when the frame
  // is exclusively owned: a later write must re-enter the fault path so dirty
  // accounting, file leases and memory-tag checks stay exact.
  if request.access == .read { permission = .readOnly }
  if request.access == .execute {
    guard backing.kind == .code else {
      return virtFailure(request, .permission)
    }
    permission = .executable
  }

  let largePageSize = virtLargePageSize(request, mapping: mapping)
  return .resolve(
    VirtFaultResolutionPlan(
      backing: backing, revocation: revocation, operation: operation,
      publication: VirtPublication(
        permission: permission, cachePolicy: backing.cachePolicy,
        largePageSize: largePageSize),
      mappingEpoch: mapping.mappingEpoch))
}

/// Transparent large-page publication is a merge hint, never a reason to
/// widen the fault's ownership or permission decision. Only anonymous memory
/// and file-cache backing participate, matching section 13.2; device,
/// contiguous and sealed-code backing keep their exact translation semantics.
/// The memory owner supplies the population evidence because it alone knows
/// whether backing after the fault operation fills the span.
private func virtLargePageSize(
  _ request: VirtFaultRequest, mapping: VirtMappingSnapshot
) -> UInt64? {
  switch mapping.backing.kind {
  case .demandZero, .copyOnWrite, .fileShared, .filePrivate, .compressed, .swapped, .resident:
    break
  case .hole, .physical, .contiguous, .code:
    return nil
  }
  guard let evidence = mapping.largePage else { return nil }
  let architectureSupportsSize: Bool
  switch request.architecture {
  case .aarch64:
    architectureSupportsSize = evidence.size == 2 * 1024 * 1024
      || evidence.size == 32 * 1024 * 1024
  case .x64:
    architectureSupportsSize = evidence.size == 2 * 1024 * 1024
      || evidence.size == 1024 * 1024 * 1024
  case .rv64:
    architectureSupportsSize = evidence.size == 64 * 1024
      || evidence.size == 2 * 1024 * 1024 || evidence.size == 1024 * 1024 * 1024
  }
  guard evidence.aligned, evidence.fullyPopulated,
    architectureSupportsSize,
    evidence.size > request.pageSize, evidence.size % request.pageSize == 0,
    evidence.size & (evidence.size - 1) == 0
  else { return nil }
  let spanBase = request.address - request.address % evidence.size
  guard spanBase >= mapping.base, evidence.size <= mapping.size,
    spanBase - mapping.base <= mapping.size - evidence.size
  else { return nil }
  return evidence.size
}
