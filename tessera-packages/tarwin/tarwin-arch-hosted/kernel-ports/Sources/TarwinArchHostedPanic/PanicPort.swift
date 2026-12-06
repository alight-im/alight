import TarwinArchHostedMachine
import TarwinPanic

// Tarwin.md section 30 on the hosted machine. The machine model owns the
// hardware facts: interrupt masking, the counter, stop and NMI delivery,
// watchdog expiry and warm reset. tarwin-panic owns the panic sequence.
// This target is the port between them, so a hosted kernel composition does
// not restate either half in each test that links the two packages.

// The hosted watchdog already has exactly the hardware operations of
// tarwin-panic's `PlatformWatchdog`: a maximum interval, arming, service
// and a stop operation for suspend. Its countdown is the machine counter
// rather than a host timer, which is what makes expiry deterministic in
// hosted validation and independent of whether any virtual CPU continues
// running.
extension HostedWatchdog: @retroactive PlatformWatchdog {}

/// Kernel-composition hooks the hosted panic platform cannot supply from
/// hardware alone.
///
/// Implementations are called only from tarwin-panic's panic path: interrupts
/// are masked, the caller may be on an exception stack, and no hook may
/// allocate, sleep or take a lock that ordinary kernel code can hold. The
/// hook object normally composes pinned capture storage, the kernel log and
/// trace tails, the section 28.4 record writer and, on debug images, the
/// polled dump writer. Keeping those operations behind this narrow protocol
/// lets the same hosted machine edge serve a conformance kernel and a full
/// kernel composition without either one reimplementing stop and reset
/// forwarding.
public protocol HostedPanicPlatformHooks: ~Copyable {
  /// Write the calling or stopped CPU's architectural register bytes and
  /// return-address chain into its already claimed capture slot.
  @_semantics("tarwin.context.any")
  mutating func capturePanic(cpu: UInt32, into area: borrowing PanicCaptureArea)

  /// Publish the first panic cause in the kernel log at the machine time the
  /// panic sequence read before capture.
  @_semantics("tarwin.context.any")
  mutating func publishPanic(_ cause: PanicCause, time: UInt64)

  /// Write the section 28.4 panic record from the stopped machine and report
  /// which persistent copies were committed.
  @_semantics("tarwin.context.any")
  mutating func writePanicRecord(
    _ cause: PanicCause, from area: borrowing PanicCaptureArea
  ) -> PanicRecordOutcome

  /// Write a debug-image kernel memory dump through the composition's polled
  /// storage path. Release images never reach this hook because tarwin-panic
  /// does not ask for a dump there.
  @_semantics("tarwin.context.any")
  mutating func writePanicKernelDump() -> Bool
}

/// The hosted machine as tarwin-panic's `PanicPlatform`.
///
/// Hardware facts forward directly to `HostedPanicHardware`: ordinary
/// interrupts are masked on the calling virtual CPU, time is the machine's
/// invariant counter, stop requests really wait for interrupt delivery and
/// forced stops really bypass masking, and reset is the machine's warm reset
/// so the reset domain's reserved region survives for the next boot. The
/// kernel-owned record, log, capture and dump operations forward to `hooks`.
///
/// The value is noncopyable because it is one composition edge over mutable
/// machine and kernel state. Construct it at the panic entry or keep one in
/// pinned composition storage; either way `PanicState` receives it as the
/// mutable platform for exactly the sequence it is running.
public struct HostedPanicPlatform<Hooks: HostedPanicPlatformHooks & ~Copyable>:
  PanicPlatform, ~Copyable
{
  /// The machine-owned half of the platform. Exposed for composition tests
  /// that need to inspect which hardware operations were requested; the
  /// protocol entry points remain the operations tarwin-panic uses.
  public var hardware: HostedPanicHardware
  /// The kernel-composition half of the platform.
  public var hooks: Hooks

  /// Compose the hosted machine's panic hardware with one kernel's capture,
  /// publication and record hooks.
  public init(machine: HostedMachine, hooks: consuming Hooks) {
    hardware = HostedPanicHardware(machine: machine)
    self.hooks = hooks
  }

  /// Compose an existing hardware value with hooks. This form is for kernel
  /// compositions that publish machine facts through a shared hardware value;
  /// it does not copy the machine or create another stop-owner.
  public init(hardware: HostedPanicHardware, hooks: consuming Hooks) {
    self.hardware = hardware
    self.hooks = hooks
  }

  @_semantics("tarwin.context.any")
  public mutating func maskInterrupts() { hardware.maskInterrupts() }

  @_semantics("tarwin.context.any")
  public mutating func monotonicNow() -> UInt64 { hardware.monotonicNow() }

  @_semantics("tarwin.context.any")
  public mutating func relax() { hardware.relax() }

  @_semantics("tarwin.context.any")
  public func isOnline(_ cpu: UInt32) -> Bool { hardware.isOnline(cpu) }

  @_semantics("tarwin.context.any")
  public mutating func capture(cpu: UInt32, into area: borrowing PanicCaptureArea) {
    hooks.capturePanic(cpu: cpu, into: area)
  }

  @_semantics("tarwin.context.any")
  public mutating func extendWatchdog() { hardware.extendWatchdog() }

  @_semantics("tarwin.context.any")
  public mutating func publish(_ cause: PanicCause, time: UInt64) {
    hooks.publishPanic(cause, time: time)
  }

  @_semantics("tarwin.context.any")
  public mutating func requestStop(excluding cpu: UInt32) {
    hardware.requestStop(excluding: cpu)
  }

  @_semantics("tarwin.context.any")
  public mutating func forceStop(_ cpu: UInt32) { hardware.forceStop(cpu) }

  @_semantics("tarwin.context.any")
  public mutating func writeRecord(
    _ cause: PanicCause, from area: borrowing PanicCaptureArea
  ) -> PanicRecordOutcome {
    hooks.writePanicRecord(cause, from: area)
  }

  @_semantics("tarwin.context.any")
  public mutating func writeKernelDump() -> Bool { hooks.writePanicKernelDump() }

  @_semantics("tarwin.context.any")
  public mutating func reset() { hardware.reset() }
}
