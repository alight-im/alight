import TarwinCallKernel
import TarwinProbe
import TarwinProbeEntries
import TarwinProbeKernel
import TarwinSyscall

/// The reusable boot wiring between verified probe loading, sandboxed native
/// execution and the kernel's probe object/call integration. The value owns
/// nothing: the probe space, verifier workspace, verified backing and
/// execution dispatcher are all pinned boot storage. It exists so kernel
/// composition does not hand-assemble the same adapter chain at several call
/// sites, accidentally use a verifier whose maximum image cannot fit in the
/// resident probe slots, or attach probes for CPUs on which the dispatcher
/// has no execution slot.
///
/// The initializer checks the cross-package storage contract that neither
/// lower layer can express: `KernelProbeSpace` copies the image and detached
/// signature into one fixed slot, while `ProbeSignatureVerifier` is built for
/// a maximum image half alone. The slot must therefore hold the verifier's
/// maximum image plus the canonical 3,373-byte detached signature. The pinned
/// execution dispatcher must cover exactly the probe policy's CPU population, so
/// instruction-meter evidence, hook execution and trap recovery describe the
/// same processors.
@safe
public struct VerifiedProbeKernelIntegration<
  Trust: ProbeVerificationTrust,
  Backing: ProbeVerifiedBacking & ~Copyable
> {
  /// The pinned kernel-wide probe space whose machine adapter this wiring
  /// feeds. It outlives every use of the returned machines and providers.
  public let probes: UnsafePointer<KernelProbeSpace>
  /// The pinned verifier workspace. It is mutable because verification is a
  /// serialized state machine, not because trust policy is mutable.
  public let verifier: UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>
  /// The pinned platform backing. It is referenced rather than copied because
  /// the backing owns executable-range and pin reservations for the kernel's
  /// lifetime.
  public let backing: UnsafePointer<Backing>
  /// The pinned native execution dispatcher. It is referenced rather than copied
  /// because its per-CPU helper-frame and running-image slots are the kernel's
  /// single dispatcher state for the boot.
  public let dispatcher: UnsafePointer<ProbeDispatcher>
  /// Canonical per-CPU instruction-meter evidence when the complete boot
  /// layout is in use. Machine adapters prefer this exact bitset over a
  /// backing port's advisory whole-machine answer.
  public let instructionMeters: UnsafePointer<ProbeInstructionMeters>?

  /// Whether a resident image slot can hold the largest image admitted by a
  /// verifier plus the detached hybrid signature appended on the attach wire.
  /// The boundary is exact: equality is valid because the resident copy is
  /// bytes, not a padded suballocation.
  public static func validImageCapacity(
    maximumImageBytes: UInt64, imageSlotBytes: UInt64
  ) -> Bool {
    maximumImageBytes != 0 && maximumImageBytes <= UInt64.max - ProbeDeviceSignatureLayout.bytes
      && maximumImageBytes + ProbeDeviceSignatureLayout.bytes <= imageSlotBytes
  }

  /// Construct the wiring only when the verifier's largest authenticated
  /// image, with its detached signature appended exactly as `Probe.attach`
  /// copies it, fits every probe-space image slot and the execution dispatcher
  /// covers exactly the probe policy's CPUs. Mis-sized boot storage is a
  /// composition error and must be detected before the first system call or
  /// hook hit, not reported later as an image-loading or dispatcher failure.
  public init?(
    probes: UnsafePointer<KernelProbeSpace>,
    verifier: UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>,
    backing: UnsafePointer<Backing>,
    dispatcher: UnsafePointer<ProbeDispatcher>,
    instructionMeters: UnsafePointer<ProbeInstructionMeters>? = nil
  ) {
    let slotBytes = UInt64(unsafe probes.pointee.imageSlotBytes)
    let imageBytes = unsafe verifier.pointee.maximumImageBytes
    guard Self.validImageCapacity(maximumImageBytes: imageBytes, imageSlotBytes: slotBytes),
      unsafe dispatcher.pointee.cpus == probes.pointee.policy.cpus
    else { return nil }
    if let meters = unsafe instructionMeters,
      unsafe meters.pointee.cpus != probes.pointee.policy.cpus
    { return nil }
    unsafe self.probes = probes
    unsafe self.verifier = verifier
    unsafe self.backing = backing
    unsafe self.dispatcher = dispatcher
    unsafe self.instructionMeters = instructionMeters
  }

  /// Enter a pinned loaded image through the integration's one execution
  /// dispatcher. Hook publication remains owned by `ProbeHookPoint`; this method
  /// is the composition's canonical image-entry edge so observers do not
  /// construct or capture a second dispatcher.
  @inlinable @inline(__always)
  public func enter(
    image: UInt64, cpu: UInt64, context: borrowing ProbeContext, packet: ProbePacket = .none
  ) -> UInt64 {
    unsafe dispatcher.pointee.enter(image: image, cpu: cpu, context: context, packet: packet)
  }

  /// Run one hook hit through the integration's execution dispatcher. The hook
  /// point still enforces publication, drainage, the signed instruction bound
  /// and verdict legality; the integration supplies the exact dispatcher whose
  /// CPU population was validated at boot.
  @inlinable @inline(__always)
  public func hit(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meter: () -> UInt64,
    packet: ProbePacket = .none,
    redirectEndpointValid: (UInt64) -> Bool = { _ in false }
  ) -> ProbeHitResult {
    unsafe dispatcher.pointee.hit(
      point: point, cpu: cpu, context: context, meter: meter, packet: packet,
      redirectEndpointValid: redirectEndpointValid)
  }

  /// Run one hook hit with the architecture's exact counter source rather
  /// than an uncontrolled meter closure. The source must cover the probe
  /// policy's CPU population, every CPU must have boot-persistent arming
  /// evidence, the hit CPU must expose a counter read, and when this
  /// integration carries canonical boot meter evidence the source must name
  /// that exact object. Failure is closed before the image is entered: a
  /// zero-reading or mismatched meter can never make the signed instruction
  /// bound vacuous. Such a pre-entry refusal is still a failed hit at the
  /// armed point and increments the point's failure counter without making
  /// the hit in-flight or evaluating its hook context. The cost is
  /// independent of probe, hook and attachment populations; the admission
  /// query itself is the meter bitset's constant count comparison.
  @inlinable @inline(__always)
  public func meteredHit(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meterSource: ProbeInstructionMeterSource,
    packet: ProbePacket = .none,
    redirectEndpointValid: (UInt64) -> Bool = { _ in false }
  ) -> ProbeHitResult {
    guard unsafe point.pointee.armed else { return .inactive }
    var exactEvidence = true
    if let meters = unsafe instructionMeters {
      exactEvidence = unsafe meterSource.hasEvidence(meters)
    }
    let policyCPUs = unsafe probes.pointee.policy.cpus
    guard meterSource.cpus == policyCPUs,
      exactEvidence, meterSource.admissionArmed,
      let firstSample = meterSource.read(cpu: cpu)
    else {
      unsafe point.pointee.recordFailedHit()
      return .budgetExceeded
    }
    var firstUse = firstSample as UInt64?
    return unsafe hit(
      point: point, cpu: cpu, context: context,
      meter: {
        if let sample = firstUse {
          firstUse = nil
          return sample
        }
        return meterSource.read(cpu: cpu) ?? UInt64.max
      }, packet: packet,
      redirectEndpointValid: redirectEndpointValid)
  }

  /// Run one observing hook hit through the exact metered composition. The
  /// result is deliberately discarded at observation sites, but meter
  /// validation, hook publication, instruction-bound enforcement and failed
  /// hit accounting all still run; observing must never become an unmetered
  /// fast path merely because it has no verdict consumer.
  @inlinable @inline(__always)
  public func meteredObserve(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meterSource: ProbeInstructionMeterSource
  ) {
    _ = unsafe meteredHit(
      point: point, cpu: cpu, context: context, meterSource: meterSource,
      packet: .none)
  }

  /// Run one packet-filter hit and apply the single canonical verdict
  /// conversion. An unarmed filter passes, an accepted redirect is resolved
  /// through `redirectEndpointValid`, and every meter/composition refusal is
  /// a drop. Network integration must use this operation rather than
  /// reinterpreting `ProbeHitResult` at each call site.
  @inlinable @inline(__always)
  public func meteredFilterPacket(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meterSource: ProbeInstructionMeterSource,
    packet: ProbePacket,
    redirectEndpointValid: (UInt64) -> Bool
  ) -> ProbePacketDecision {
    probePacketDecision(
      forHit: unsafe meteredHit(
        point: point, cpu: cpu, context: context, meterSource: meterSource,
        packet: packet, redirectEndpointValid: redirectEndpointValid))
  }

  /// Run one endpoint-filter hit and answer whether delivery proceeds. The
  /// conversion is the same one used by `ProbeHookPoint.filterEndpoint`: an
  /// unarmed point or accepted pass delivers; failed meter evidence, wrong
  /// contexts, over-cost hits and every other verdict do not.
  @inlinable @inline(__always)
  public func meteredFilterEndpoint(
    point: UnsafePointer<ProbeHookPoint>, cpu: UInt64,
    context: () -> ProbeContext?, meterSource: ProbeInstructionMeterSource,
    packet: ProbePacket
  ) -> Bool {
    probeEndpointDelivery(
      forHit: unsafe meteredHit(
        point: point, cpu: cpu, context: context, meterSource: meterSource,
        packet: packet))
  }

  /// What the architecture port's `tarwin_probe_current_frame` must answer
  /// for `cpu`. Production composition typically exposes this through one
  /// small architecture-specific C-symbol thunk closing over the pinned
  /// integration rather than reimplementing frame lookup.
  @inlinable @inline(__always)
  public func currentFrame(cpu: UInt64) -> UnsafeMutableRawPointer? {
    unsafe dispatcher.pointee.currentFrame(cpu: cpu)
  }

  /// The architecture trap handler's probe recovery answer. Nil is not a
  /// probe trap and must continue down the kernel's fatal-fault path; a value
  /// is the exact resume PC and saved-state argument for the one failed hit.
  public func trapResume(programCounter: UInt64, cpu: UInt64) -> ProbeTrapResume? {
    unsafe dispatcher.pointee.trapResume(programCounter: programCounter, cpu: cpu)
  }

  /// Adapt `base` once into the complete machine consumed by `Probe.attach`.
  /// The inner adapter performs hybrid signature verification, W^X text and
  /// helper-vector sealing, map pinning and meter evidence; the outer adapter
  /// binds that machine to the fixed probe object space.
  public func machine<Base: CallMachine>(
    base: Base
  ) -> ProbeKernelMachine<VerifiedProbeMachine<Base, Trust, Backing>> {
    let verified = unsafe VerifiedProbeMachine(
      base: base, verifier: verifier, backing: backing,
      instructionMeters: instructionMeters)
    return unsafe ProbeKernelMachine(base: verified, probes: probes)
  }

  /// The maintenance adapter for the same machine generation. It is separate
  /// because timer/switch maintenance must not hold or recreate call-context
  /// state.
  public func maintenance<M: ProbeCallMachine>(
    machine: M
  ) -> ProbeKernelMaintenance<M> {
    unsafe ProbeKernelMaintenance(machine: machine, probes: probes)
  }

  /// Wrap the next provider in the chain so every system call settles the
  /// hook epoch and reclaims retired probe slots exactly once after the call.
  public func lifecycleProvider<Wrapped: CallProvider, M: ProbeCallMachine>(
    wrapped: Wrapped, machine: M
  ) -> ProbeLifecycleProvider<Wrapped, M> {
    unsafe ProbeLifecycleProvider(wrapped: wrapped, machine: machine, probes: probes)
  }

  /// Construct the complete per-thread system-call provider for verified
  /// probes. The machine inside that provider is first the verified machine
  /// (device-signature admission, helper-vector/text sealing, map pinning and
  /// meter evidence) and then the Probe object machine (queued destruction).
  /// `Probe.attach` is decoded against the same machine generation and this
  /// integration's pinned probe space, routed beside `Wrapped` without type
  /// erasure, and wrapped in post-call settle/reclaim maintenance.
  ///
  /// `context` is composition-time wiring rather than a retained callback:
  /// it receives the exact machine after both adapters are applied, creates
  /// the calling thread's `KernelCallContext` with that machine, and returns
  /// the context together with the provider chain for the kernel's other
  /// calls. This keeps the attach decoder, object destruction and lifecycle
  /// settlement on one machine generation instead of three copies that agree
  /// only by convention.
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
    let verified = unsafe VerifiedProbeMachine(
      base: base, verifier: verifier, backing: backing,
      instructionMeters: instructionMeters)
    return unsafe ProbeKernelIntegration(probes: probes).callProvider(
      base: verified, context: context)
  }
}
