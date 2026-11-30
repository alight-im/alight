/// Resource sizes and user-address layout for the kernel side of Thread.spawn.
/// The syscall supplies sizes, not mappings; this contract turns them into the
/// exact guarded mapping shape required before the machine frame can be made.
public struct ThreadSpawnLayout: Equatable, Sendable {
  public let isa: TaskISA
  public let userGuardBytes: UInt64
  public let userStackBytes: UInt64
  public let threadControlBytes: UInt64
  public let shadowStackBytes: UInt64
  public let kernelStackBytes: UInt64
  public let kernelShadowStackBytes: UInt64

  private static func roundPage(_ value: UInt64, isa: TaskISA) -> UInt64? {
    let page = isa.pageSize
    guard value <= UInt64.max - (page - 1) else { return nil }
    return (value + page - 1) / page * page
  }

  /// Zero sizes are absent resources, not requests for a kernel-invented
  /// default. The requested guard is a minimum: a smaller nonzero guard is
  /// raised to the architectural floor of 64 KiB rather than accepted.
  public init?(isa: TaskISA, stackSize: UInt64, guardSize: UInt64) {
    guard stackSize != 0, guardSize != 0,
      let stack = Self.roundPage(stackSize, isa: isa),
      let requestedGuard = Self.roundPage(guardSize, isa: isa)
    else { return nil }
    let guardBytes = max(requestedGuard, 64 * 1024)
    guard let shadow = ThreadCreateContract.requiredShadowStackBytes(forStack: stack, isa: isa)
    else { return nil }
    self.isa = isa
    userGuardBytes = guardBytes
    userStackBytes = stack
    threadControlBytes = isa.pageSize
    shadowStackBytes = shadow
    kernelStackBytes = ThreadCreateContract.requiredKernelStackBytes(for: isa)
    // The supervisor shadow stack is beside the kernel stack. Its allocation
    // is internal to the kernel; page granularity is the only size constraint
    // exposed to this user-layout contract.
    kernelShadowStackBytes = isa.pageSize
  }

  /// Bytes mapped read/write after the guard: the user stack followed by one
  /// zeroed page holding the thread control block.
  public var mappedBytes: UInt64? {
    guard userStackBytes <= UInt64.max - threadControlBytes else { return nil }
    return userStackBytes + threadControlBytes
  }

  /// Total address-space reservation, including the unmapped guard below the
  /// stack. Placement must also leave the guard itself free of every mapping.
  public var reservedBytes: UInt64? {
    guard let mapped = mappedBytes, userGuardBytes <= UInt64.max - mapped else { return nil }
    return userGuardBytes + mapped
  }

  /// Build the creation contract for a contiguous reservation at `regionBase`.
  /// The layout is guard, stack, TCB. The initial frame is empty, so the
  /// stack pointer is the end of the stack on aarch64/rv64 and eight bytes
  /// below it on x64 as required for a ring-3 entry frame.
  public func contract(regionBase: UInt64, entry: UInt64, argument: UInt64) -> ThreadCreateContract? {
    let page = isa.pageSize
    guard regionBase % page == 0, let reserved = reservedBytes,
      regionBase <= UInt64.max - reserved
    else { return nil }
    let userBase = regionBase + userGuardBytes
    let stackEnd = userBase + userStackBytes
    let stackPointer = isa == .x64 ? stackEnd - 8 : stackEnd
    return ThreadCreateContract(
      isa: isa, entry: entry, argument: argument,
      stackPointer: stackPointer, tcb: stackEnd,
      userStackBase: userBase, userStackBytes: userStackBytes,
      userGuardBytes: userGuardBytes, userGuardBelow: true,
      shadowStackBytes: shadowStackBytes,
      shadowGuardBelow: true, shadowGuardAbove: true, userShadowStackPrivate: true,
      kernelStackBytes: kernelStackBytes, kernelGuardBelow: true,
      kernelShadowStackBytes: kernelShadowStackBytes)
  }
}
