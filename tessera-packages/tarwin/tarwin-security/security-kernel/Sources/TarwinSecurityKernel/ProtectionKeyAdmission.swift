import KCore
import TarwinSecurity

/// The result of trying to admit one CPU's protection-key activation into
/// the machine-wide boot proof.
public enum ProtectionKeyCPUAdmissionOutcome: Equatable, Sendable {
  /// This CPU's activation proof completed exactly once and was counted.
  case admitted
  /// Another activation attempt for this CPU already claimed it, or this
  /// CPU's proof had already completed. The hardware operation was not run
  /// again.
  case alreadyClaimed
  /// The hardware port describes a different processor population, or the
  /// caller executes for no CPU of the machine. Nothing was claimed or
  /// installed, so correcting the composition may retry.
  case compositionRefused
  /// The activation proof failed after this CPU was claimed. Because the
  /// mechanism may be partly enabled or still open, the machine is terminally
  /// refused rather than retried or admitted in a degraded state.
  case installFailed
  /// An earlier activation failure already made the machine terminal.
  case machineFailed
}

/// A protection-key or permission-overlay port with a per-CPU activation
/// operation. `openWrites` and `closeWrites` are runtime gate operations;
/// this operation is the boot-time proof that the mechanism itself is active
/// on the calling CPU and the protected key is closed before that CPU may run
/// user code.
public protocol ProtectionKeyActivationHardware: ProtectionKeyHardware {
  /// Activate the mechanism on the calling CPU and leave this port's key
  /// closed for writes. False is uncertain hardware state: the mechanism may
  /// be partly enabled or the key may still be open.
  func installWritesClosed() -> Bool
}

/// Machine-wide, exact-once admission of protection-key activation
/// (Tarwin.md sections 25.1 and 25.2.1).
///
/// Hardware activation is per CPU while the security decision is machine
/// wide. This type owns the join: every CPU may claim and install exactly
/// once, concurrent secondary-CPU starts cannot double-install one CPU or
/// leave it uncounted, and one failed activation closes the whole machine
/// because the key may be in an uncertain state there. `machineAdmitted` is
/// constant-time evidence that every CPU completed; user-mode admission uses
/// that single answer rather than scanning boot state.
///
/// The storage is caller-pinned kernel memory. `bitmap` is adopted and
/// initialized here, one atomic word per 64 CPUs; `control` is adopted and
/// initialized as one atomic word whose low bits count successful CPUs and
/// whose top bit is the terminal-failure latch. Neither may be written
/// outside this value while it is in use.
public struct ProtectionKeyAdmission: @unchecked Sendable {
  private static let failureBit = UInt64(1) << 63

  public let cpuCount: Int
  private let bitmap: UnsafeMutablePointer<KernelAtomicUInt64>
  private let control: UnsafeMutablePointer<KernelAtomicUInt64>

  /// Atomic bitmap words needed for `cpuCount`, or nil when the machine
  /// has no CPUs. The division form avoids overflow at any positive count.
  public static func bitmapWords(cpuCount: Int) -> Int? {
    guard cpuCount > 0 else { return nil }
    return cpuCount / 64 + (cpuCount % 64 == 0 ? 0 : 1)
  }

  /// Validate exactly the shape and disjointness the constructor proves
  /// before initialization. Machine-wide boot composition uses this pure
  /// preflight before any unrelated security backing is written; validation
  /// itself initializes nothing and establishes no activation evidence.
  static func storageShapeValid(
    cpuCount: Int,
    bitmap storage: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
    control: UnsafeMutablePointer<KernelAtomicUInt64>
  ) -> Bool {
    let storageBytes = UnsafeMutableRawBufferPointer(storage)
    guard let words = bitmapWords(cpuCount: cpuCount), storage.count == words,
      memoryRegionsDisjoint(
        UnsafeRawPointer(storageBytes.baseAddress), storageBytes.count,
        UnsafeRawPointer(control), MemoryLayout<KernelAtomicUInt64>.stride)
    else { return false }
    return true
  }

  /// Adopt and initialize the pinned activation state. Nil, with nothing
  /// initialized, when the machine has no CPUs, the bitmap storage is not
  /// exactly the size `bitmapWords` reports, or the bitmap overlaps `control`.
  /// Claim bits and the machine count/failure latch are independent security
  /// evidence and are initialized before either may corrupt the other.
  public init?(
    cpuCount: Int,
    bitmap storage: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
    control: UnsafeMutablePointer<KernelAtomicUInt64>
  ) {
    guard Self.storageShapeValid(cpuCount: cpuCount, bitmap: storage, control: control),
      let words = Self.bitmapWords(cpuCount: cpuCount), let bitmap = storage.baseAddress
    else { return nil }
    for index in 0..<words {
      unsafe (bitmap + index).initialize(to: KernelAtomicUInt64(0))
    }
    unsafe control.initialize(to: KernelAtomicUInt64(0))
    self.cpuCount = cpuCount
    self.bitmap = bitmap
    self.control = control
  }

  /// Whether any activation failure has terminally refused the machine.
  public var machineFailed: Bool {
    unsafe control.pointee.loadSeqCst() & Self.failureBit != 0
  }

  /// Whether every CPU's activation proof has completed and none failed.
  /// This is one atomic load, independent of the machine's CPU count.
  public var machineAdmitted: Bool {
    let word = unsafe control.pointee.loadSeqCst()
    return word & Self.failureBit == 0 && Int(word & (Self.failureBit - 1)) == cpuCount
  }

  /// Whether `cpu` has already been claimed by an activation attempt.
  /// Claiming is exact-once even when the attempt later fails; the failure
  /// latch is the machine answer in that case.
  public func cpuClaimed(_ cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let bit = UInt64(1) << UInt64(cpu % 64)
    return unsafe (bitmap + cpu / 64).pointee.loadSeqCst() & bit != 0
  }

  /// Run `hardware`'s per-CPU activation proof on the calling CPU and count
  /// it exactly once. Interrupts are masked across the before/after CPU
  /// identity proofs and activation so the operation cannot be attributed to
  /// one CPU while executing on another. The hardware operation may nest its
  /// own mask; the state found here is restored exactly.
  ///
  /// The CPU bit is claimed before activation. A concurrent starter for the
  /// same CPU therefore never runs a second install; if the winner fails,
  /// the machine is failed rather than retrying uncertain key state. A
  /// successful CPU increments the machine count only after the hardware
  /// proof and postactivation CPU proof complete.
  @discardableResult
  public func admitCurrentCPU<Hardware: ProtectionKeyActivationHardware>(
    _ hardware: Hardware
  ) -> ProtectionKeyCPUAdmissionOutcome {
    guard !machineFailed else { return .machineFailed }
    guard hardware.cpuCount == cpuCount else { return .compositionRefused }

    // CPU identity is stable only with interrupts masked. Reading it before
    // the mask can attribute the claim and postactivation proof to a CPU the
    // thread has already left, permanently consuming that CPU's exact-once
    // slot without activating it. Mask first, then use that one stable
    // identity for the claim, activation and after-proof.
    let interruptState = hardware.maskInterrupts()
    guard let cpu = hardware.currentCPU(), cpu >= 0, cpu < cpuCount else {
      hardware.restoreInterrupts(interruptState)
      return .compositionRefused
    }
    let bit = UInt64(1) << UInt64(cpu % 64)
    let word = unsafe (bitmap + cpu / 64)
    let claimed = unsafe word.pointee.bitwiseOrSeqCst(bit).oldValue & bit != 0
    guard !claimed else {
      hardware.restoreInterrupts(interruptState)
      return .alreadyClaimed
    }

    let installed = hardware.installWritesClosed() && hardware.currentCPU() == cpu
    hardware.restoreInterrupts(interruptState)

    guard installed else {
      _ = unsafe control.pointee.bitwiseOrSeqCst(Self.failureBit)
      return .installFailed
    }
    _ = unsafe control.pointee.wrappingAddSeqCst(1)
    return .admitted
  }
}
