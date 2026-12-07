import TarwinArchHostedMachine
import TarwinTime

// Tarwin as a guest of the hosted machine (section 23.7). The machine models
// the hypervisor boundary; tarwin-time owns the architecture detection,
// fixed-point clock arithmetic, steal evidence and directed-hint operand
// contracts. This file is the port between them: it presents the machine's
// hypervisor as the bounded CPUID, SMCCC and SBI evidence those production
// readers consume, and routes exactly the hypercalls their invocation layer
// emits back into the machine. It does not manufacture positive evidence on
// bare metal and it does not reinterpret a refused hint as success.

private let hostedParavirtualCallRefusal = UInt64(bitPattern: -1000)
private let hostedParavirtualSmcccRefusal = UInt64(bitPattern: -1)
private let hostedParavirtualSbiNotSupported = UInt64(bitPattern: -2)
private let hostedParavirtualSbiInvalidParameter = UInt64(bitPattern: -3)

private func hostedParavirtualTarget(_ value: UInt64) -> Int? {
  guard value <= UInt64(Int.max) else { return nil }
  return Int(value)
}

/// Three CPUID signature words in the little-endian order the x64
/// hypervisor interface uses, zero-padded after the end of the signature.
private func hostedParavirtualSignatureWords(_ signature: String) -> (UInt32, UInt32, UInt32) {
  let bytes = Array(signature.utf8)
  func word(_ index: Int) -> UInt32 {
    var value: UInt32 = 0
    for byte in 0..<4 {
      let position = index * 4 + byte
      guard position < bytes.count else { continue }
      value |= UInt32(bytes[position]) << UInt32(byte * 8)
    }
    return value
  }
  return (word(0), word(1), word(2))
}

extension HostedMachine {
  private var hostedParavirtualSignatureIsTarwin: Bool {
    hypervisor?.signature == "TarwinTarwin"
  }

  /// One synthetic x64 CPUID leaf of the hosted hypervisor boundary. Leaf 1
  /// carries the hypervisor-present bit only when the machine is a guest;
  /// the base leaf carries the machine's exact signature; the KVM-compatible
  /// block exists only when at least one facility is offered. The scan's
  /// failure shape remains production tarwin-time's: no bit, no signature or
  /// no valid maximum leaf is no evidence.
  private func hostedParavirtualCpuid(_ leaf: UInt32) -> X64CpuidLeaf {
    guard let hypervisor else { return (0, 0, 0, 0) }
    if leaf == 1 { return (0, 0, 1 << 31, 0) }

    if leaf == ParavirtualGuestABI.x64Base {
      let signature = hostedParavirtualSignatureWords(hypervisor.signature)
      // The base leaf is identification, not a feature block. Its maximum is
      // deliberately only itself so a KVM signature there cannot satisfy the
      // feature-block scan before the compatible block is reached.
      return (ParavirtualGuestABI.x64Base, signature.0, signature.1, signature.2)
    }

    guard !hypervisor.features.isEmpty else { return (0, 0, 0, 0) }
    if leaf == ParavirtualGuestABI.x64CompatibleBase {
      let kvm = ParavirtualGuestABI.kvmSignature
      return (leaf + 1, kvm[0], kvm[1], kvm[2])
    }
    if leaf == ParavirtualGuestABI.x64CompatibleBase + 1 {
      var features: UInt32 = 0
      if hypervisor.features.contains(.clock) {
        // The hosted machine has one invariant counter for every virtual
        // CPU, so its clock record is stable machine-wide.
        features |= ParavirtualGuestABI.x64ClockFeature
          | ParavirtualGuestABI.x64StableClockFeature
      }
      if hypervisor.features.contains(.stealTime) {
        features |= ParavirtualGuestABI.x64StealTimeFeature
      }
      if hypervisor.features.contains(.kick) { features |= ParavirtualGuestABI.x64KickFeature }
      if hypervisor.features.contains(.yield) { features |= ParavirtualGuestABI.x64YieldFeature }
      return (features, 0, 0, 0)
    }
    return (0, 0, 0, 0)
  }

  /// Detect the hosted hypervisor through production tarwin-time x64
  /// detection. Nil is bare metal exactly as on a processor without CPUID
  /// leaf 1's hypervisor bit.
  public func detectHostedParavirtualHypervisorX64() -> ParavirtualHypervisor? {
    ParavirtualHypervisor.x64 { leaf in self.hostedParavirtualCpuid(leaf) }
  }

  /// The hosted machine's SMCCC conduit. Detection calls answer their exact
  /// discovery evidence; Tarwin kick and yield function identifiers perform
  /// the machine operation and complete nonzero when the target or facility
  /// is invalid. Nil means the machine is bare metal and the conduit itself
  /// is absent.
  public func hostedParavirtualHvc(_ x0: UInt64, _ x1: UInt64) -> InlineArray<4, UInt64>? {
    guard let hypervisor else { return nil }
    let failure: InlineArray<4, UInt64> = [hostedParavirtualSmcccRefusal, 0, 0, 0]
    let success: InlineArray<4, UInt64> = [0, 0, 0, 0]
    switch x0 {
    case ParavirtualGuestABI.smcccVersion where x1 == 0:
      return [0x0001_0001, 0, 0, 0]
    case ParavirtualGuestABI.armVendorUID where x1 == 0:
      guard hostedParavirtualSignatureIsTarwin else { return failure }
      let identity = ParavirtualGuestABI.tarwinIdentity
      return [
        UInt64(identity[0]), UInt64(identity[1]), UInt64(identity[2]), UInt64(identity[3]),
      ]
    case ParavirtualGuestABI.smcccArchFeatures:
      return x1 == ParavirtualGuestABI.armTimeFeatures && hypervisor.features.contains(.stealTime)
        ? success : failure
    case ParavirtualGuestABI.armTimeFeatures:
      return x1 == ParavirtualGuestABI.armStealTime && hypervisor.features.contains(.stealTime)
        ? success : failure
    case ParavirtualGuestABI.armKick:
      guard hypervisor.features.contains(.kick), let target = hostedParavirtualTarget(x1),
        kick(cpu: target)
      else { return failure }
      return success
    case ParavirtualGuestABI.armYield:
      guard hypervisor.features.contains(.yield), let target = hostedParavirtualTarget(x1),
        yieldToHypervisor(toward: target)
      else { return failure }
      return success
    default:
      return failure
    }
  }

  /// Detect the hosted hypervisor through production tarwin-time SMCCC
  /// detection. Bare metal has no conduit and therefore no positive evidence.
  public func detectHostedParavirtualHypervisorArm() -> ParavirtualHypervisor? {
    guard hypervisor != nil else { return nil }
    return ParavirtualHypervisor.arm { x0, x1 in self.hostedParavirtualHvc(x0, x1) }
  }

  /// Whether one SBI extension exists under the hosted hypervisor. The
  /// steal-time extension follows its feature bit; Tarwin's hint extension
  /// is reported only when both directed hints are offered, because the
  /// production detector represents that extension as one facility pair.
  public func hostedParavirtualSbiProbe(_ extensionID: UInt64) -> Bool {
    guard let hypervisor else { return false }
    switch extensionID {
    case ParavirtualGuestABI.sbiStealTime:
      return hypervisor.features.contains(.stealTime)
    case ParavirtualGuestABI.sbiTarwin:
      return hostedParavirtualSignatureIsTarwin
        && hypervisor.features.contains(.kick) && hypervisor.features.contains(.yield)
    default:
      return false
    }
  }

  /// Detect the hosted hypervisor through production tarwin-time rv64
  /// detection. VS-mode virtualization evidence is the machine's installed
  /// hypervisor; nil is bare metal rather than a featureless guest.
  public func detectHostedParavirtualHypervisorRv64() -> ParavirtualHypervisor? {
    guard hypervisor != nil else { return nil }
    return ParavirtualHypervisor.rv { extensionID in
      self.hostedParavirtualSbiProbe(extensionID)
    }
  }

  /// One x64 paravirtual hypercall against the machine. The production
  /// encoder supplies validated operands; this architecture-side operation
  /// still refuses malformed or unsupported calls exactly rather than
  /// trusting its caller. Zero is completion, nonzero refusal evidence.
  public func hostedParavirtualX64Hypercall(rax: UInt64, rbx: UInt64, rcx: UInt64) -> UInt64 {
    guard let hypervisor else { return hostedParavirtualCallRefusal }
    switch rax {
    case ParavirtualGuestABI.x64Kick where rbx == 0:
      guard hypervisor.features.contains(.kick), let target = hostedParavirtualTarget(rcx),
        kick(cpu: target)
      else { return hostedParavirtualCallRefusal }
      return 0
    case ParavirtualGuestABI.x64Yield where rcx == 0:
      guard hypervisor.features.contains(.yield), let target = hostedParavirtualTarget(rbx),
        yieldToHypervisor(toward: target)
      else { return hostedParavirtualCallRefusal }
      return 0
    default:
      return hostedParavirtualCallRefusal
    }
  }

  /// One rv64 Tarwin-extension ECALL against the machine. Unknown extensions
  /// and functions are unsupported; a validly routed but refused target is
  /// invalid-parameter evidence.
  public func hostedParavirtualEcall(a7: UInt64, a6: UInt64, a0: UInt64) -> (UInt64, UInt64) {
    guard let hypervisor, a7 == ParavirtualGuestABI.sbiTarwin else {
      return (hostedParavirtualSbiNotSupported, 0)
    }
    guard let target = hostedParavirtualTarget(a0) else {
      return (hostedParavirtualSbiInvalidParameter, 0)
    }
    switch a6 {
    case 0:
      guard hypervisor.features.contains(.kick), kick(cpu: target) else {
        return (hostedParavirtualSbiInvalidParameter, 0)
      }
      return (0, 0)
    case 1:
      guard hypervisor.features.contains(.yield), yieldToHypervisor(toward: target) else {
        return (hostedParavirtualSbiInvalidParameter, 0)
      }
      return (0, 0)
    default:
      return (hostedParavirtualSbiNotSupported, 0)
    }
  }

  /// Invoke one directed hint through production x64 operand validation and
  /// the machine's hypercall operation. Must be called on a virtual CPU,
  /// because the machine's kick and yield operations are guest actions.
  public func invokeHostedParavirtualHintX64(
    _ hint: ParavirtualDirectedHint, cpu: Int, hypervisor: ParavirtualHypervisor?
  ) -> ParavirtualHintOutcome {
    guard cpu >= 0 else { return .invalidCPU }
    return ParavirtualHints.invokeX64(
      hint, cpu: UInt64(cpu), cpuCount: UInt64(cpuCount), hypervisor: hypervisor
    ) { rax, rbx, rcx in
      self.hostedParavirtualX64Hypercall(rax: rax, rbx: rbx, rcx: rcx)
    }
  }

  /// Invoke one directed hint through production SMCCC operand validation
  /// and the machine's HVC operation. Must be called on a virtual CPU.
  public func invokeHostedParavirtualHintArm(
    _ hint: ParavirtualDirectedHint, cpu: Int, hypervisor: ParavirtualHypervisor?
  ) -> ParavirtualHintOutcome {
    guard cpu >= 0 else { return .invalidCPU }
    return ParavirtualHints.invokeArm(
      hint, cpu: UInt64(cpu), cpuCount: UInt64(cpuCount), hypervisor: hypervisor
    ) { x0, x1 in
      self.hostedParavirtualHvc(x0, x1)
    }
  }

  /// Invoke one directed hint through production SBI operand validation and
  /// the machine's ECALL operation. Must be called on a virtual CPU.
  public func invokeHostedParavirtualHintRv64(
    _ hint: ParavirtualDirectedHint, cpu: Int, hypervisor: ParavirtualHypervisor?
  ) -> ParavirtualHintOutcome {
    guard cpu >= 0 else { return .invalidCPU }
    return ParavirtualHints.invokeRv64(
      hint, cpu: UInt64(cpu), cpuCount: UInt64(cpuCount), hypervisor: hypervisor
    ) { a7, a6, a0 in
      self.hostedParavirtualEcall(a7: a7, a6: a6, a0: a0)
    }
  }

  /// The machine's paravirtual clock as a production tarwin-time scaling
  /// sample plus the sample's value at the machine counter. The hosted
  /// counter already counts nanoseconds, so the exact fixed-point scale is
  /// multiplier 2^31 with shift 1: `(delta << 1) * 2^31 >> 32 == delta`.
  /// Stability is true because the machine has one invariant counter for
  /// every virtual CPU. Nil is the machine's feature or CPU evidence, never
  /// a manufactured clock.
  public func readHostedParavirtualClock()
    -> (sample: ParavirtualClockSample, nanoseconds: UInt64, guestWasPaused: Bool)?
  {
    guard let hosted = readParavirtualClock() else { return nil }
    let sample = ParavirtualClockSample(
      tscTimestamp: hosted.counterStamp, systemTime: hosted.nanoseconds,
      multiplier: 0x8000_0000, shift: 1, stable: true)
    return (
      sample, paravirtualClockNanoseconds(sample, counter: counter()), hosted.guestWasPaused
    )
  }

  /// Complete steal evidence for one virtual CPU, bound to that CPU for the
  /// production spin policy. The accounting total and preemption bit both
  /// come from the machine's guest-visible record state; nothing is copied
  /// from the hypervisor's in-progress private accounting.
  public func hostedParavirtualStealEvidence(cpu: Int) -> ParavirtualStealEvidence? {
    guard cpu >= 0, cpu < cpuCount, let stolen = stolenTicks(cpu: cpu),
      let preempted = isPreempted(cpu: cpu)
    else { return nil }
    return ParavirtualStealEvidence(
      cpu: UInt64(cpu), sample: ParavirtualStealSample(stolen: stolen, preempted: preempted),
      preemption: preempted ? .preempted : .running)
  }

  /// One production spin-policy decision over the hosted machine's lane
  /// evidence. Missing holder steal evidence remains a valid owner with no
  /// sample, exactly as a torn record does; an owner outside the machine is
  /// machine-shape corruption and never becomes a hint.
  public func hostedParavirtualSpinStep(
    spins: UInt32, budget: UInt32, holderCPU: Int?, hypervisor: ParavirtualHypervisor?
  ) -> ParavirtualSpinStep {
    var holder: ParavirtualSpinOwner?
    if let holderCPU {
      guard holderCPU >= 0 else { return .invalidCPU }
      holder = ParavirtualSpinOwner(
        cpu: UInt64(holderCPU), stealEvidence: hostedParavirtualStealEvidence(cpu: holderCPU))
    }
    return ParavirtualSpinPolicy.step(
      spins: spins, budget: budget, holder: holder, cpuCount: UInt64(cpuCount),
      hypervisor: hypervisor)
  }
}
