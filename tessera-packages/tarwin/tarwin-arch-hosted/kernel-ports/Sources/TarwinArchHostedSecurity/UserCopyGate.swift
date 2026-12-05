import TarwinArchHostedMachine
import TarwinSecurity

// Section 25.2's user-access prevention on the hosted machine: the kernel's
// one `UserCopyGate` policy object drives the hosted CPU's access control,
// interrupt mask and fault-recoverable copy primitive. The gate, not the
// caller, owns validation, masking, window bracketing and restoration.

/// tarwin-security's user-copy gate over the calling hosted CPU.
///
/// Opening the window clears exactly `.neverAccessUser` and preserves every
/// other execution control; closing restores the complete control word the
/// open observed, so a copy made inside an already-open outer window does
/// not close that outer window. Interrupt masking and restoration are the
/// machine's own token pair. Each CPU's busy byte is fixed storage owned
/// here, as its gate requires, so using the port never allocates.
public final class HostedUserCopyGate: @unchecked Sendable {
  public let machine: HostedMachine
  private let busy: UnsafeMutableBufferPointer<Bool>
  private let gates: UnsafeMutableBufferPointer<UserCopyGate>

  public init(machine: HostedMachine) {
    self.machine = machine
    busy = UnsafeMutableBufferPointer<Bool>.allocate(capacity: machine.cpuCount)
    busy.initialize(repeating: false)
    gates = UnsafeMutableBufferPointer<UserCopyGate>.allocate(capacity: machine.cpuCount)
    for cpu in 0..<machine.cpuCount {
      if let busyBase = busy.baseAddress, let gateBase = gates.baseAddress {
        (gateBase + cpu).initialize(to: UserCopyGate(busyState: busyBase + cpu))
      }
    }
  }

  deinit {
    gates.deinitialize()
    gates.deallocate()
    busy.deallocate()
  }

  /// The kernel's copy gate over the hosted CPU's user-access window.
  /// `copyBytes` is the architecture's bounded fault-recoverable primitive;
  /// on the hosted machine it is ordinarily an operation of
  /// `HostedUserCopy`. The trusted ranges and the primitive's behavior are
  /// the caller's, exactly as they are in tarwin-security's gate.
  public func copy(
    userRange: Range<UInt64>, userAddress: UInt64,
    kernelRange: Range<UInt64>, kernelAddress: UInt64,
    byteCount: UInt64,
    copyBytes: () -> Bool
  ) -> UserCopyOutcome {
    // A caller off every CPU still needs the gate's validation and its
    // zero-length rule; its open primitive then refuses before any copy.
    let cpu = machine.currentCPU ?? 0
    guard cpu >= 0, cpu < gates.count else { return .openFailed }
    return gates[cpu].copy(
      userRange: userRange, userAddress: userAddress,
      kernelRange: kernelRange, kernelAddress: kernelAddress,
      byteCount: byteCount,
      maskInterrupts: { machine.maskInterrupts() },
      openAccess: {
        let prior = machine.executionControls
        var opened = prior
        opened.remove(.neverAccessUser)
        guard machine.setExecutionControls(opened) else { return nil }
        return prior
      },
      copyBytes: copyBytes,
      closeAccess: { prior in
        _ = machine.setExecutionControls(prior)
      },
      restoreInterrupts: { machine.restoreInterrupts($0) })
  }
}
