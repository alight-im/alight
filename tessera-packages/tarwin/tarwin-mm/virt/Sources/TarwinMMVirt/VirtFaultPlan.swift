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

  public init(
    consumer: VirtConsumer, address: UInt64, access: VirtFaultAccess,
    origin: VirtFaultOrigin, cause: VirtFaultCause, userBits: UInt8, pageSize: UInt64
  ) {
    self.consumer = consumer
    self.address = address
    self.access = access
    self.origin = origin
    self.cause = cause
    self.userBits = userBits
    self.pageSize = pageSize
  }

  public var valid: Bool {
    consumer.valid && userBits > 0 && userBits < 64
      && (pageSize == 4096 || pageSize == 16384)
      && (origin == .device) == (consumer.kind != .cpu)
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
}

public enum VirtPublicationPermission: UInt8, Equatable, Sendable {
  case readOnly = 1
  case writable = 2
  case executable = 3
}

public struct VirtPublication: Equatable, Sendable {
  public let permission: VirtPublicationPermission
  public let cachePolicy: MemoryCachePolicy

  public init(permission: VirtPublicationPermission, cachePolicy: MemoryCachePolicy) {
    self.permission = permission
    self.cachePolicy = cachePolicy
  }
}

public struct VirtFaultResolutionPlan: Equatable, Sendable {
  public let backing: VirtBackingSnapshot
  public let revocation: VirtRevocationScope
  public let operation: VirtBackingOperation
  public let publication: VirtPublication

  public init(
    backing: VirtBackingSnapshot, revocation: VirtRevocationScope,
    operation: VirtBackingOperation, publication: VirtPublication
  ) {
    self.backing = backing
    self.revocation = revocation
    self.operation = operation
    self.publication = publication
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

public struct VirtMappingSnapshot: Equatable, Sendable {
  public let base: UInt64
  public let size: UInt64
  public let readable: Bool
  public let writable: Bool
  public let executable: Bool
  public let backing: VirtBackingSnapshot

  public init(
    base: UInt64, size: UInt64, readable: Bool, writable: Bool, executable: Bool,
    backing: VirtBackingSnapshot
  ) {
    self.base = base
    self.size = size
    self.readable = readable
    self.writable = writable
    self.executable = executable
    self.backing = backing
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
  let permitted =
    switch request.access {
    case .read: mapping.readable
    case .write: mapping.writable
    case .execute: mapping.executable
    }
  guard permitted else { return virtFailure(request, .permission) }

  let backing = mapping.backing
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

  return .resolve(
    VirtFaultResolutionPlan(
      backing: backing, revocation: revocation, operation: operation,
      publication: VirtPublication(permission: permission, cachePolicy: backing.cachePolicy)))
}
