// Section 23.7 guest-side paravirtual spin and yield hints. TS-196 proves
// which facilities the hypervisor has; this file turns exactly one validated
// hint into the architecture register operands the host contract defines,
// invokes the architecture-supplied hypercall, and preserves whether the
// hint completed or was refused. No facility is probed speculatively: absent
// detection evidence is the architectural spinning fallback, not a hypercall.
//
// The register layouts are the guest side of the contract Tarwin serves to
// existing guests:
//   x64     rax is the call number; kick takes the target in rcx and yield
//           in rbx, with the other argument register zero
//   aarch64 x0 is the SMCCC function identifier and x1 the target vCPU
//   rv64    a7 is Tarwin's SBI extension, a6 is kick=0 or yield=1 and a0 is
//           the target hart
//
// Execution remains architecture code. These adapters are allocation-free
// pure register composition plus exactly one caller-supplied hypercall.

/// A directed hint one virtual CPU can issue for another. Kick wakes a CPU
/// halted for paravirtual waiting; yield asks the host to run the target now.
public enum ParavirtualDirectedHint: Equatable, Sendable {
  case kick, yield

  @_semantics("tarwin.context.any")
  fileprivate func available(in hypervisor: ParavirtualHypervisor) -> Bool {
    self == .kick ? hypervisor.kick : hypervisor.yield
  }
}

public enum ParavirtualHintArchitecture: Equatable, Sendable {
  case x64, arm, rv64
}

/// The complete register operands of one directed-hint hypercall.
public enum ParavirtualHintCall: Equatable, Sendable {
  case x64(rax: UInt64, rbx: UInt64, rcx: UInt64)
  case arm(x0: UInt64, x1: UInt64)
  case rv64(a7: UInt64, a6: UInt64, a0: UInt64)
}

/// Admission evidence for a directed hint. `.unavailable` and `.invalidCPU`
/// are deliberately distinct: the first selects the ordinary architectural
/// fallback, while the second means scheduler ownership evidence named a CPU
/// outside the machine and must not silently become a spin hint.
public enum ParavirtualHintAvailability: Equatable, Sendable {
  case available(ParavirtualHintCall)
  case unavailable
  case invalidCPU
}

/// The guest-visible outcome of one directed-hint hypercall. A hint is never
/// retried by this layer: any nonzero completion is preserved as refusal
/// evidence and the lock or scheduler caller continues with its ordinary
/// bounded fallback.
public enum ParavirtualHintOutcome: Equatable, Sendable {
  case completed
  case unavailable
  case invalidCPU
  /// The architecture conduit itself was absent even though detection had
  /// supplied positive evidence. This is failure evidence, not success.
  case noConduit
  /// The hypervisor completed the call with a nonzero architecture status.
  case refused(UInt64)
}

public enum ParavirtualHints {
  @_semantics("tarwin.context.any")
  private static func validTarget(cpu: UInt64, cpuCount: UInt64) -> Bool {
    cpuCount != 0 && cpu < cpuCount
  }

  /// Compose the x64 VMCALL/VMMCALL operands for a target admitted by the
  /// machine shape and the detected feature set. Unused argument registers
  /// are zero rather than stale caller state.
  @_semantics("tarwin.context.any")
  public static func x64Encoding(
    _ hint: ParavirtualDirectedHint, cpu: UInt64, cpuCount: UInt64,
    hypervisor: ParavirtualHypervisor?
  ) -> ParavirtualHintAvailability {
    guard validTarget(cpu: cpu, cpuCount: cpuCount) else { return .invalidCPU }
    guard let hypervisor, hint.available(in: hypervisor) else { return .unavailable }
    switch hint {
    case .kick:
      return .available(.x64(rax: ParavirtualGuestABI.x64Kick, rbx: 0, rcx: cpu))
    case .yield:
      return .available(.x64(rax: ParavirtualGuestABI.x64Yield, rbx: cpu, rcx: 0))
    }
  }

  /// Compose the aarch64 SMCCC operands for a directed Tarwin hint.
  @_semantics("tarwin.context.any")
  public static func armEncoding(
    _ hint: ParavirtualDirectedHint, cpu: UInt64, cpuCount: UInt64,
    hypervisor: ParavirtualHypervisor?
  ) -> ParavirtualHintAvailability {
    guard validTarget(cpu: cpu, cpuCount: cpuCount) else { return .invalidCPU }
    guard let hypervisor, hint.available(in: hypervisor) else { return .unavailable }
    return .available(.arm(
      x0: hint == .kick ? ParavirtualGuestABI.armKick : ParavirtualGuestABI.armYield,
      x1: cpu))
  }

  /// Compose the rv64 SBI operands for a directed Tarwin hint.
  @_semantics("tarwin.context.any")
  public static func rv64Encoding(
    _ hint: ParavirtualDirectedHint, cpu: UInt64, cpuCount: UInt64,
    hypervisor: ParavirtualHypervisor?
  ) -> ParavirtualHintAvailability {
    guard validTarget(cpu: cpu, cpuCount: cpuCount) else { return .invalidCPU }
    guard let hypervisor, hint.available(in: hypervisor) else { return .unavailable }
    return .available(.rv64(
      a7: ParavirtualGuestABI.sbiTarwin,
      a6: hint == .kick ? 0 : 1,
      a0: cpu))
  }

  /// Architecture-neutral encoding for compositions that carry their target
  /// architecture as evidence rather than baking it into the call site.
  @_semantics("tarwin.context.any")
  public static func encoding(
    _ hint: ParavirtualDirectedHint, architecture: ParavirtualHintArchitecture,
    cpu: UInt64, cpuCount: UInt64, hypervisor: ParavirtualHypervisor?
  ) -> ParavirtualHintAvailability {
    switch architecture {
    case .x64:
      return x64Encoding(hint, cpu: cpu, cpuCount: cpuCount, hypervisor: hypervisor)
    case .arm:
      return armEncoding(hint, cpu: cpu, cpuCount: cpuCount, hypervisor: hypervisor)
    case .rv64:
      return rv64Encoding(hint, cpu: cpu, cpuCount: cpuCount, hypervisor: hypervisor)
    }
  }

  /// Issue one x64 hint through the caller's hypercall instruction wrapper.
  /// The closure receives rax, rbx and rcx and returns the hypercall's first
  /// result register. At most one hypercall is made; encoding refusal makes
  /// none. Zero is the contract's success result and every nonzero word is
  /// preserved rather than interpreted away.
  @_semantics("tarwin.context.any")
  public static func invokeX64(
    _ hint: ParavirtualDirectedHint, cpu: UInt64, cpuCount: UInt64,
    hypervisor: ParavirtualHypervisor?,
    hypercall: (UInt64, UInt64, UInt64) -> UInt64
  ) -> ParavirtualHintOutcome {
    switch x64Encoding(hint, cpu: cpu, cpuCount: cpuCount, hypervisor: hypervisor) {
    case .invalidCPU: return .invalidCPU
    case .unavailable: return .unavailable
    case .available(.x64(let rax, let rbx, let rcx)):
      let result = hypercall(rax, rbx, rcx)
      return result == 0 ? .completed : .refused(result)
    case .available:
      // The x64 encoder cannot emit another architecture's operands.
      return .unavailable
    }
  }

  /// Issue one aarch64 hint through the caller's HVC wrapper. Nil from the
  /// wrapper means the conduit itself is absent; a present conduit's x0 is
  /// the SMCCC completion word, with zero success.
  @_semantics("tarwin.context.any")
  public static func invokeArm(
    _ hint: ParavirtualDirectedHint, cpu: UInt64, cpuCount: UInt64,
    hypervisor: ParavirtualHypervisor?,
    hvc: (UInt64, UInt64) -> InlineArray<4, UInt64>?
  ) -> ParavirtualHintOutcome {
    switch armEncoding(hint, cpu: cpu, cpuCount: cpuCount, hypervisor: hypervisor) {
    case .invalidCPU: return .invalidCPU
    case .unavailable: return .unavailable
    case .available(.arm(let x0, let x1)):
      guard let result = hvc(x0, x1) else { return .noConduit }
      return result[0] == 0 ? .completed : .refused(result[0])
    case .available:
      return .unavailable
    }
  }

  /// Issue one rv64 hint through the caller's ECALL wrapper. The closure
  /// receives a7, a6 and a0 and returns the SBI a0/a1 completion pair; only
  /// a0 zero is success.
  @_semantics("tarwin.context.any")
  public static func invokeRv64(
    _ hint: ParavirtualDirectedHint, cpu: UInt64, cpuCount: UInt64,
    hypervisor: ParavirtualHypervisor?,
    ecall: (UInt64, UInt64, UInt64) -> (UInt64, UInt64)
  ) -> ParavirtualHintOutcome {
    switch rv64Encoding(hint, cpu: cpu, cpuCount: cpuCount, hypervisor: hypervisor) {
    case .invalidCPU: return .invalidCPU
    case .unavailable: return .unavailable
    case .available(.rv64(let a7, let a6, let a0)):
      let result = ecall(a7, a6, a0)
      return result.0 == 0 ? .completed : .refused(result.0)
    case .available:
      return .unavailable
    }
  }
}
