import TarwinSyscall

public struct ExitRecord {
  public let reason: GuestExit
  public let address: UInt64
  public let width: UInt64
  public let write: Bool
  public let data: UInt64
  /// The architecture-specific register target of the exit. rv64 scalar MMIO
  /// uses zero through thirty-one for an integer register and
  /// `rvMMIOFloatingRegisterBase` plus the architectural number for an
  /// f-register; the byte lanes themselves always travel in `data`.
  public let registerIndex: UInt64
  /// Architectural scalar/string metadata for an x64 port-I/O exit. It is
  /// absent for every other exit kind.
  public let portIO: X64PortIOInfo?
  /// The architectural trigger of a hypercall exit. It is absent for every
  /// other exit kind; hypercall register operands stay in the vCPU register bank.
  public let hypercall: HypercallInfo?
  /// True for an x64 vector-memory move: `registerIndex` names an
  /// XMM/YMM register of the vector-state image rather than a GPR, and the
  /// access bytes never travel in `data` — a store's source is the register's
  /// lanes of the stopped vCPU's vector-state register set, transformed only
  /// as the decoded instruction requires, a load is merged there by the VMM
  /// and the kernel only steps past the instruction.
  public let vector: Bool

  public init(
    reason: GuestExit, address: UInt64, width: UInt64, write: Bool, data: UInt64,
    registerIndex: UInt64, portIO: X64PortIOInfo? = nil, hypercall: HypercallInfo? = nil,
    vector: Bool = false
  ) {
    self.reason = reason
    self.address = address
    self.width = width
    self.write = write
    self.data = data
    self.registerIndex = registerIndex
    self.portIO = portIO
    self.hypercall = hypercall
    self.vector = vector
  }
}
public func canceledExit() -> ExitRecord {
  return ExitRecord(
    reason: .canceled, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
}
// The control path pins the vCPU throughout. Each state access (arm, finish,
// request) takes its lock separately; no exclusive Swift access spans guest
// execution. The platform's armed-entry/kick handshake must not lose a kick.
public func runCpu(
  _ number: UInt64, thread: UInt64, arm: (UInt64) -> RunAction,
  enter: () -> ExitRecord, finish: (GuestExit) -> GuestExit
) -> Result<ExitRecord, HvError> {
  guard number == TarwinCall.virtualCpuRun else { return .failure(.invalid) }
  switch arm(thread) {
  case .deny: return .failure(.wrongThread)
  case .busy: return .failure(.busy)
  case .cancel: return .success(canceledExit())
  case .enter: break
  }
  let record = enter()
  return .success(finish(record.reason) == .canceled ? canceledExit() : record)
}

/// `runCpu` for a vCPU with an in-kernel interrupt controller. `block` puts
/// the calling thread to sleep until a wake is posted for this vCPU; a wake
/// posted between `arm` returning `.block` and `block` being called must
/// make `block` return at once (a counted or latched wake, never an edge).
/// A spurious return is harmless: `arm` decides again.
public func runIdleAwareCpu(
  _ number: UInt64, thread: UInt64, arm: (UInt64) -> IdleRunAction, block: () -> Void,
  enter: () -> ExitRecord, finish: (GuestExit) -> GuestExit
) -> Result<ExitRecord, HvError> {
  guard number == TarwinCall.virtualCpuRun else { return .failure(.invalid) }
  while true {
    switch arm(thread) {
    case .deny: return .failure(.wrongThread)
    case .busy: return .failure(.busy)
    case .cancel: return .success(canceledExit())
    case .block:
      block()
      continue
    case .enter:
      let record = enter()
      return .success(finish(record.reason) == .canceled ? canceledExit() : record)
    }
  }
}

/// `interruptRun` for a vCPU that may be blocked in `runIdleAwareCpu`.
public func interruptIdleAwareRun(
  _ number: UInt64, request: () -> ExitRequestEffect, kick: () -> Void, wake: () -> Void
) -> Bool {
  guard number == TarwinCall.virtualCpuRequestExit else { return false }
  switch request() {
  case .latched: break
  case .kick: kick()
  case .wake: wake()
  }
  return true
}

public func interruptRun(_ number: UInt64, request: () -> Bool, kick: () -> Void) -> Bool {
  guard number == TarwinCall.virtualCpuRequestExit else { return false }
  if request() { kick() }
  return true
}

public func changeMapping(
  _ number: UInt64, _ extent: inout GuestExtent, _ guest: UInt64,
  _ offset: UInt64, _ length: UInt64, _ guestLimit: UInt64, _ objectSize: UInt64,
  _ page: UInt64, _ permissions: UInt64, _ rights: UInt64, _ pin: (UInt64, UInt64) -> UInt64,
  _ install: (UInt64, UInt64, UInt64, UInt64) -> Bool, _ unpin: (UInt64) -> Void,
  _ detach: (UInt64, UInt64) -> Bool, _ flush: (UInt64, UInt64) -> Bool
) -> Bool {
  if number == TarwinCall.virtualMachineMap {
    return extent.map(
      guest, offset, length, guestLimit, objectSize, page, permissions, rights, pin, install, unpin)
  }
  if number == TarwinCall.virtualMachineUnmap && guest == extent.start && length == extent.size {
    return extent.retire(detach, flush, unpin)
  }
  return false
}

/// Result of dispatching one map/unmap train call through a multi-extent
/// guest address space. The detailed outcome is retained for kernel object
/// policy instead of being flattened at the architectural composition layer.
public enum GuestAddressSpaceChange: Equatable, Sendable {
  case notMappingCall
  case map(GuestAddressSpaceMapOutcome)
  case unmap(GuestAddressSpaceUnmapOutcome)
}

/// Typed virtual-machine memory-call dispatch for a real sparse address
/// space. The guest limit and page size are machine invariants already owned
/// by `space`; the call cannot reprogram them per mapping. `memorySize` is
/// the backing memory object's size for this individual map call. Unmap calls
/// pass exact ownership evidence to `GuestAddressSpace.unmap`, including its
/// refusal to split one pinned backing extent.
public func changeAddressSpaceMapping(
  _ number: UInt64, _ space: inout GuestAddressSpace, _ guest: UInt64,
  _ offset: UInt64, _ length: UInt64, _ memorySize: UInt64,
  _ permissions: UInt64, _ rights: UInt64,
  _ pin: (UInt64, UInt64) -> UInt64,
  _ install: (UInt64, UInt64, UInt64, UInt64) -> Bool,
  _ unpin: (UInt64) -> Void,
  _ detach: (UInt64, UInt64) -> Bool,
  _ flush: (UInt64, UInt64) -> Bool
) -> GuestAddressSpaceChange {
  if number == TarwinCall.virtualMachineMap {
    return .map(space.map(
      guest: guest, offset: offset, length: length, memorySize: memorySize,
      permissions: permissions, rights: rights,
      pinMemory: pin, install: install, unpin: unpin))
  }
  if number == TarwinCall.virtualMachineUnmap {
    return .unmap(space.unmap(
      guest: guest, length: length,
      detach: detach, shootdown: flush, unpin: unpin))
  }
  return .notMappingCall
}
