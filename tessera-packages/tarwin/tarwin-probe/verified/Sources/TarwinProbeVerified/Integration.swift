import TarwinCallKernel
import TarwinProbe
import TarwinProbeKernel
import TarwinSyscall

/// The reusable boot wiring between verified probe loading and the kernel's
/// probe object/call integration. The value owns nothing: the probe space,
/// verifier workspace and verified backing are all pinned boot storage. It
/// exists so kernel composition does not hand-assemble the same adapter chain
/// at several call sites or accidentally use a verifier whose maximum image
/// cannot fit in the resident probe slots.
///
/// The initializer checks the cross-package storage contract that neither
/// lower layer can express: `KernelProbeSpace` copies the image and detached
/// signature into one fixed slot, while `ProbeSignatureVerifier` is built for
/// a maximum image half alone. The slot must therefore hold the verifier's
/// maximum image plus the canonical 3,373-byte detached signature.
@safe
public struct VerifiedProbeKernelIntegration<
  Trust: ProbeVerificationTrust,
  Backing: ProbeVerifiedBacking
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
  /// copies it, fits every probe-space image slot. Mis-sized boot storage is a
  /// composition error and must be detected before the first system call,
  /// not reported later as an image-loading failure.
  public init?(
    probes: UnsafePointer<KernelProbeSpace>,
    verifier: UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>,
    backing: UnsafePointer<Backing>
  ) {
    let slotBytes = UInt64(unsafe probes.pointee.imageSlotBytes)
    let imageBytes = unsafe verifier.pointee.maximumImageBytes
    guard Self.validImageCapacity(maximumImageBytes: imageBytes, imageSlotBytes: slotBytes)
    else { return nil }
    unsafe self.probes = probes
    unsafe self.verifier = verifier
    unsafe self.backing = backing
  }

  /// Adapt `base` once into the complete machine consumed by `Probe.attach`.
  /// The inner adapter performs hybrid signature verification, W^X text and
  /// helper-vector sealing, map pinning and meter evidence; the outer adapter
  /// binds that machine to the fixed probe object space.
  public func machine<Base: CallMachine>(
    base: Base
  ) -> ProbeKernelMachine<VerifiedProbeMachine<Base, Trust, Backing>> {
    let verified = unsafe VerifiedProbeMachine(base: base, verifier: verifier, backing: backing)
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
    let verified = unsafe VerifiedProbeMachine(base: base, verifier: verifier, backing: backing)
    return unsafe ProbeKernelIntegration(probes: probes).callProvider(
      base: verified, context: context)
  }
}
