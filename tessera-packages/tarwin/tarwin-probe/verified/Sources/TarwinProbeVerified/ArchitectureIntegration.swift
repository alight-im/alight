import TarwinCallKernel
import TarwinProbe
import TarwinProbeEntries
import TarwinProbeKernel
import TarwinSyscall

/// The architecture frame operation required for native-probe trap recovery.
/// A trap frame conforming to this protocol applies exactly the recovery the
/// probe dispatcher proved: replace the interrupted program counter with the
/// trampoline landing pad, replace the architecture's first argument register
/// with the saved entry-state pointer, preserve the interrupted stack pointer
/// and interrupt state, and clear any forward-edge landing-pad expectation
/// belonging to the trapping instruction stream. The frame returns false
/// rather than partially applying recovery when its privilege or canonical
/// address validation refuses the repair.
///
/// This protocol is intentionally small. The probe package owns the security
/// invariant; `tarwin-arch-*` owns the register layout, canonical-address
/// rules and FRED/BTYPE/ELP state. Kernel composition joins them with a short
/// conformance extension instead of duplicating probe policy in three
/// architecture ports.
public protocol ProbeTrapFrameRepair {
  /// Apply `recovery` to this kernel-origin frame. False means no repair is
  /// guaranteed and exception dispatch must continue down the fatal path.
  mutating func applyProbeTrapRecovery(_ recovery: ProbeTrapResume) -> Bool
}

/// The result of asking the probe architecture port to repair one trap frame.
public enum ProbeTrapRepairOutcome: Equatable, Sendable {
  /// The program counter is outside the image running on this CPU. The trap
  /// is not probe evidence and remains subject to copy fixup or panic policy.
  case notProbe
  /// The trap belonged to the current probe hit and the frame accepted the
  /// complete recovery mutation. That hit alone will return the failed word.
  case recovered
  /// The dispatcher proved the trap was a probe hit, but the architecture
  /// frame refused the repair. This is not a foreign trap: composition must
  /// treat it as fatal rather than skipping it as ordinary kernel text.
  case repairRefused
}

/// Apply an optional dispatcher recovery answer to an architecture frame.
/// This function is the complete ordering rule shared by every architecture:
/// dispatcher ownership is established first, architecture frame mutation is
/// attempted second, and a refused mutation remains distinguishable from a
/// foreign trap. It performs no scanning and its cost is independent of CPU,
/// hook, probe or attachment population.
public func applyProbeTrapRecovery<Frame: ProbeTrapFrameRepair>(
  _ recovery: ProbeTrapResume?, to frame: inout Frame
) -> ProbeTrapRepairOutcome {
  guard let recovery else { return .notProbe }
  return frame.applyProbeTrapRecovery(recovery) ? .recovered : .repairRefused
}

/// The architecture-facing half of one verified probe integration. The value
/// is a copyable set of pinned pointers, not an owner: boot memory lifetime is
/// already fixed by `VerifiedProbeBootStorageLayout`. Its purpose is to make
/// the architecture contract one typed boundary rather than three independent
/// conventions: helper-frame lookup and trap ownership both come from the
/// dispatcher that hook execution uses, while frame mutation is delegated to
/// architecture code through `ProbeTrapFrameRepair`.
@safe
public struct VerifiedProbeArchitecturePort<
  Trust: ProbeVerificationTrust,
  Backing: ProbeVerifiedBacking & ~Copyable
> {
  public let integration: VerifiedProbeKernelIntegration<Trust, Backing>

  /// `integration` must already have been constructed successfully, so image
  /// capacity, exact CPU population and meter population are composition
  /// invariants rather than checks repeated on every trap.
  public init(integration: VerifiedProbeKernelIntegration<Trust, Backing>) {
    self.integration = integration
  }

  /// The helper frame the architecture's `tarwin_probe_current_frame`
  /// implementation returns for `cpu`. The architecture supplies the CPU
  /// identity because that is processor-local evidence; the dispatcher owns
  /// all probe-frame state.
  @inlinable @inline(__always)
  public func currentFrame(cpu: UInt64) -> UnsafeMutableRawPointer? {
    unsafe integration.currentFrame(cpu: cpu)
  }

  /// The dispatcher's ownership answer for a kernel-mode trap. Nil is not a
  /// probe trap; a value is structural recovery evidence for the frame
  /// adapter to validate and apply.
  @inlinable @inline(__always)
  public func recovery(programCounter: UInt64, cpu: UInt64) -> ProbeTrapResume? {
    integration.trapResume(programCounter: programCounter, cpu: cpu)
  }

  /// Repair `frame` when the trap at `programCounter` on `cpu` belongs to
  /// the hit currently running there. The architecture exception dispatcher
  /// must call this before copy fixup or panic classification. `.notProbe`
  /// continues ordinary classification; `.repairRefused` is fatal evidence,
  /// never permission to skip the trapping instruction.
  public func repairTrap<Frame: ProbeTrapFrameRepair>(
    programCounter: UInt64, cpu: UInt64, frame: inout Frame
  ) -> ProbeTrapRepairOutcome {
    applyProbeTrapRecovery(
      recovery(programCounter: programCounter, cpu: cpu), to: &frame)
  }
}

/// The complete verified-probe boot composition as evidence, not merely the
/// seven initialized object locations. Construction re-adopts the canonical
/// kernel-wide hook set from the installed directory and constructs the
/// cross-package integration from the exact object pointers returned by boot
/// installation. It is nil if either fact fails. A kernel that holds this
/// value cannot accidentally compose provider calls with one dispatcher while
/// architecture trap recovery uses another.
@safe
public struct VerifiedProbeBootComposition<
  Trust: ProbeVerificationTrust,
  Ports: ProbeVerifiedBackingPorts
> {
  public typealias Backing = ProbeVerifiedBackingStore<Ports>
  public typealias Integration = VerifiedProbeKernelIntegration<Trust, Backing>
  public typealias Architecture = VerifiedProbeArchitecturePort<Trust, Backing>

  /// The exact pinned object locations initialized by the boot layout.
  public let objects: VerifiedProbeBootObjects<Trust, Ports>
  /// The validated integration over those exact locations.
  public let integration: Integration
  /// The architecture trap/helper boundary over the same integration.
  public let architecture: Architecture

  /// Adopt the boot objects as one composition. Canonical hook adoption is
  /// rechecked against the live directory because later kernel-specific hook
  /// registrations must not shift or replace the six kernel-wide families;
  /// integration construction rechecks image capacity, exact dispatcher CPU
  /// population and exact meter population.
  public init?(objects: VerifiedProbeBootObjects<Trust, Ports>) {
    guard ProbeCanonicalHookSet.adopt(from: unsafe objects.hookDirectory.pointee)
      == objects.canonicalHooks,
      let integration = objects.integration()
    else { return nil }
    self.objects = objects
    self.integration = integration
    architecture = Architecture(integration: integration)
  }

  /// Reserve every per-CPU instruction meter through the composition's exact
  /// meter object. This remains an architecture boot action rather than part
  /// of memory installation because the operation programs processor-specific
  /// counter ownership.
  public func armInstructionMeters(
    _ operation: (UInt64) -> Bool
  ) -> ProbeInstructionMeterArmResult {
    objects.armInstructionMeters(operation)
  }

  /// Bind the architecture's pinned counter reader to this composition's
  /// exact meter evidence. Constructing the source here is the canonical
  /// composition operation: the caller supplies only processor-counter
  /// ownership and reading, while the evidence object and CPU population are
  /// already boot facts. The returned value can be retained for repeated hook
  /// hits because all referenced state is boot-pinned.
  public func meterSource(
    owner: UnsafeRawPointer?, reader: ProbeInstructionMeterReader
  ) -> ProbeInstructionMeterSource {
    unsafe ProbeInstructionMeterSource(
      evidence: UnsafePointer(objects.instructionMeters), owner: owner, reader: reader)
  }

  /// Enter a pinned loaded image through the composition's one dispatcher.
  @inlinable @inline(__always)
  public func enter(
    image: UInt64, cpu: UInt64, context: borrowing ProbeContext, packet: ProbePacket = .none
  ) -> UInt64 {
    integration.enter(image: image, cpu: cpu, context: context, packet: packet)
  }

  /// Run one hook hit through the composition's one dispatcher. Observers
  /// should capture this method rather than constructing an independent image
  /// entry closure whose trap recovery could disagree with the architecture
  /// port.
  @inlinable @inline(__always)
  public func hit(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meter: () -> UInt64,
    packet: ProbePacket = .none,
    redirectEndpointValid: (UInt64) -> Bool = { _ in false }
  ) -> ProbeHitResult {
    unsafe integration.hit(
      point: point, cpu: cpu, context: context, meter: meter, packet: packet,
      redirectEndpointValid: redirectEndpointValid)
  }

  /// Run one hook hit through the composition's one dispatcher and the
  /// architecture's exact counter source. This is the canonical kernel fast
  /// path: meter evidence, counter ownership, hook publication and trap
  /// recovery cannot diverge into separately assembled objects.
  @inlinable @inline(__always)
  public func meteredHit(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meterSource: ProbeInstructionMeterSource,
    packet: ProbePacket = .none,
    redirectEndpointValid: (UInt64) -> Bool = { _ in false }
  ) -> ProbeHitResult {
    unsafe integration.meteredHit(
      point: point, cpu: cpu, context: context, meterSource: meterSource,
      packet: packet, redirectEndpointValid: redirectEndpointValid)
  }

  /// Run one hook hit with the architecture reader rebound to this
  /// composition's exact meter evidence. This overload is the preferred boot
  /// fast path because mismatched evidence cannot be supplied by the caller;
  /// the lower-level integration still checks evidence identity for callers
  /// that retain a source across many hits.
  @inlinable @inline(__always)
  public func meteredHit(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, owner: UnsafeRawPointer?,
    reader: ProbeInstructionMeterReader,
    packet: ProbePacket = .none,
    redirectEndpointValid: (UInt64) -> Bool = { _ in false }
  ) -> ProbeHitResult {
    unsafe meteredHit(
      point: point, cpu: cpu, context: context,
      meterSource: meterSource(owner: owner, reader: reader), packet: packet,
      redirectEndpointValid: redirectEndpointValid)
  }

  /// Run an observing hook through the exact metered composition. Kernel
  /// observation services can discard the result without losing meter
  /// validation or failed-hit accounting.
  @inlinable @inline(__always)
  public func meteredObserve(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meterSource: ProbeInstructionMeterSource
  ) {
    unsafe integration.meteredObserve(
      point: point, cpu: cpu, context: context, meterSource: meterSource)
  }

  /// Run a packet-filter hook and apply the canonical network decision.
  /// The boot composition forwards the exact integration operation so filter
  /// behavior cannot drift into a second interpretation of hit failures.
  @inlinable @inline(__always)
  public func meteredFilterPacket(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meterSource: ProbeInstructionMeterSource,
    packet: ProbePacket,
    redirectEndpointValid: (UInt64) -> Bool
  ) -> ProbePacketDecision {
    unsafe integration.meteredFilterPacket(
      point: point, cpu: cpu, context: context, meterSource: meterSource,
      packet: packet, redirectEndpointValid: redirectEndpointValid)
  }

  /// Run an endpoint-filter hook and answer whether the packet is delivered.
  @inlinable @inline(__always)
  public func meteredFilterEndpoint(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meterSource: ProbeInstructionMeterSource,
    packet: ProbePacket
  ) -> Bool {
    unsafe integration.meteredFilterEndpoint(
      point: point, cpu: cpu, context: context, meterSource: meterSource,
      packet: packet)
  }

  /// Build the complete per-thread verified-probe system-call provider. This
  /// is deliberately a forwarding boundary: keeping the construction on the
  /// boot composition makes provider, object lifetime, meter evidence and
  /// architecture recovery one linked piece of evidence rather than four
  /// independently assembled adapters.
  public func callProvider<Base: CallMachine, Wrapped: CallProvider>(
    base: Base,
    context: (ProbeKernelMachine<VerifiedProbeMachine<Base, Trust, Backing>>) -> (
      KernelCallContext<ProbeKernelMachine<VerifiedProbeMachine<Base, Trust, Backing>>>, Wrapped
    )
  ) -> ProbeLifecycleProvider<
    CallProviderRouter<
      ProbeAttachCalls<
        KernelProbeContext<ProbeKernelMachine<VerifiedProbeMachine<Base, Trust, Backing>>>
      >,
      Wrapped
    >,
    ProbeKernelMachine<VerifiedProbeMachine<Base, Trust, Backing>>
  > {
    integration.callProvider(base: base, context: context)
  }
}
