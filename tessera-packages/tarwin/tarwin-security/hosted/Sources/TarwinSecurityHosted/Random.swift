import Synchronization
import TarwinArchHostedMachine
import TarwinKernelRandom
import TarwinRandomCalls
import TarwinRandomCore

/// The result of asking the hosted entropy service for a fresh checked
/// sample and mixing it into the kernel generator.
public enum HostedRandomReseedOutcome: Equatable, Sendable {
  /// A complete fresh sample was mixed in and the generation still matches.
  case reseeded
  /// The conditioner was dry inside the bounded draw budget. Nothing was
  /// mixed; the existing generator state was not changed or invalidated.
  case starved
  /// The entropy source failed its health test, the machine was drawn from
  /// outside one of its CPUs, or `KernelRandom` refused the transition. In
  /// the last case the generator itself is already fail-closed.
  case failed
  /// The platform has no trusted live generation, so reseeding must not be
  /// attempted and output must stay refused.
  case generationUnavailable
}

/// Kernel randomness on the hosted machine (Tarwin.md sections 5.2 and 31).
///
/// This is the portable machine half that `KernelRandom` deliberately does
/// not own: it draws the hardware sample through the hosted machine's
/// bounded entropy instruction, applies the continuous health test, holds
/// the trusted generation, serializes every generator access and reseeds
/// during operation before the per-sample output budget is close to
/// exhaustion. The boot seed, policy and initial generation are supplied by
/// the trusted boot composition; this type never infers them from guest or
/// user-controlled bytes.
///
/// Every operation that can draw entropy must run while the calling thread
/// executes for a CPU of `machine`. A draw made anywhere else is a
/// composition failure and fails the entropy source closed, exactly as a
/// hardware access outside the architected context would. Construction has
/// the same rule because it takes the first hardware sample.
public final class HostedKernelRandom: @unchecked Sendable {
  /// Start looking for a fresh sample when this many output blocks remain.
  /// The watermark is deliberately small and fixed: a seed costs one block,
  /// so the entropy service has ample opportunity before the cryptographic
  /// budget is exhausted while ordinary draws remain constant-time.
  public static let reseedWatermarkBlocks = 64

  /// Four words are needed; four times as many bounded attempts permits a
  /// busy conditioner to make progress without turning a failure into an
  /// unbounded wait.
  private static let sampleDrawBudget = 16

  private let lock = Mutex(())
  private let random: UnsafeMutablePointer<KernelRandom>
  private var entropy: HostedMachineEntropy
  private var health = HostedEntropyHealth()
  private let source: CheckedEntropySource
  private var current: RandomEpoch?

  private static func fillHardwareSample(
    into output: UnsafeMutableRawBufferPointer,
    from entropy: inout HostedMachineEntropy,
    health: inout HostedEntropyHealth
  ) -> HostedEntropyFill {
    guard output.count == 32 else { return .failed }
    var words = InlineArray<4, UInt64>(repeating: 0)
    let outcome = hostedFillEntropyWords(
      &words, from: &entropy, health: &health, draws: sampleDrawBudget)
    if outcome == .filled {
      for word in 0..<4 {
        for byte in 0..<8 {
          output[word * 8 + byte] = UInt8(
            truncatingIfNeeded: words[word] >> UInt64(byte * 8))
        }
      }
    }
    withUnsafeMutableBytes(of: &words) { volatileZeroBytes($0) }
    return outcome
  }

  /// Seed the kernel generator from the protected 64-byte boot seed and a
  /// fresh 32-byte hardware sample. Nil when the machine has no entropy
  /// instruction, the first sample cannot be collected or `KernelRandom`
  /// refuses the policy, provenance or generation. The caller supplies the
  /// independently trusted generation witness; `.physical` is valid only
  /// for a machine that cannot be restored as a snapshot.
  public init?(
    machine: HostedMachine,
    bootSeed: UnsafeRawBufferPointer,
    generation: RandomEpoch,
    policy: KernelEntropyPolicy = .certified,
    source: CheckedEntropySource = .physicalHardware
  ) {
    guard var entropy = HostedMachineEntropy(machine: machine) else { return nil }
    var health = HostedEntropyHealth()
    var sample = InlineArray<32, UInt8>(repeating: 0)
    let generator = withUnsafeMutableBytes(of: &sample) { bytes -> KernelRandom? in
      defer { volatileZeroBytes(bytes) }
      guard Self.fillHardwareSample(into: bytes, from: &entropy, health: &health) == .filled
      else { return nil }
      return KernelRandom(
        policy: policy, bootSeed: bootSeed, hardware: UnsafeRawBufferPointer(bytes),
        source: source, generation: generation)
    }
    guard let generator else { return nil }
    let storage = UnsafeMutablePointer<KernelRandom>.allocate(capacity: 1)
    storage.initialize(to: consume generator)
    random = storage
    self.entropy = entropy
    self.health = health
    self.source = source
    current = generation
  }

  deinit {
    random.deinitialize(count: 1)
    random.deallocate()
  }

  /// The trusted generation this machine currently reports, or nil after
  /// the platform loses its witness. Read under the same serialization as
  /// the generator, never from user-controlled memory.
  public var generation: RandomEpoch? {
    lock.withLock { _ in current }
  }

  /// Output blocks remaining before the present sample's budget. This is
  /// evidence for the entropy service, not a caller-tunable limit.
  public var remainingBlocks: Int {
    lock.withLock { _ in random.pointee.remainingBlocks }
  }

  /// Whether the continuous health test has taken the entropy source out.
  public var entropySourceFailed: Bool {
    lock.withLock { _ in health.failed }
  }

  /// The platform trusted generation changed (for a virtual machine, a
  /// restore was detected). The generator is not reseeded here: the next
  /// output request observes the changed generation and stays refused until
  /// a fresh checked hardware sample is mixed in for this generation.
  public func noteMachineRestored(to generation: RandomEpoch) {
    lock.withLock { _ in current = generation }
  }

  /// The platform lost the generation witness. Output is refused until a
  /// new witness is installed and a reseed succeeds.
  public func noteGenerationLost() {
    lock.withLock { _ in current = nil }
  }

  /// Mix one fresh checked hardware sample into the generator. This is the
  /// hosted entropy-service operation. It is bounded and nonblocking; a
  /// transiently dry conditioner leaves the present generator state valid,
  /// while a refused transition leaves `KernelRandom`'s own fail-closed
  /// state exactly as it defines it.
  @discardableResult
  public func reseed() -> HostedRandomReseedOutcome {
    lock.withLock { _ in reseedLocked() }
  }

  private func reseedLocked() -> HostedRandomReseedOutcome {
    guard let generation = current else { return .generationUnavailable }
    var sample = InlineArray<32, UInt8>(repeating: 0)
    return withUnsafeMutableBytes(of: &sample) { bytes in
      defer { volatileZeroBytes(bytes) }
      switch Self.fillHardwareSample(into: bytes, from: &entropy, health: &health) {
      case .filled:
        break
      case .starved:
        return .starved
      case .failed:
        return .failed
      }
      return random.pointee.reseed(
        hardware: UnsafeRawBufferPointer(bytes), source: source, generation: generation)
        ? .reseeded : .failed
    }
  }

  /// Refresh the generator when it is near the budget watermark. A
  /// transient sample failure does not refuse output that the already
  /// seeded generator can still produce within budget; once too little of
  /// the budget remains, the same failure correctly refuses output.
  private func refreshIfNeededLocked() {
    guard random.pointee.remainingBlocks <= Self.reseedWatermarkBlocks else { return }
    _ = reseedLocked()
  }

  /// Under the generator lock, fill exactly 32 bytes and return the same
  /// trusted generation those bytes were produced under. Output and epoch
  /// therefore cannot come from two sides of a restore.
  public func freshSeed(into output: UnsafeMutableRawBufferPointer) -> RandomEpoch? {
    lock.withLock { _ in
      guard output.count == 32 else { return nil }
      refreshIfNeededLocked()
      guard random.pointee.fill(output, generation: current) else { return nil }
      return current
    }
  }
}

/// The hosted machine's `Random.fill` system-call context. The generator
/// half is `HostedKernelRandom`; the user-memory half is the active hosted
/// address space's checked all-or-nothing copy-out. `RandomCalls` drops the
/// seed in kernel memory on a copy failure and reports no epoch as delivered.
public struct HostedRandomCallContext: KernelRandomCallContext, Sendable {
  public let random: HostedKernelRandom
  public let copy: HostedUserCopy

  public init(random: HostedKernelRandom, machine: HostedMachine) {
    self.random = random
    copy = HostedUserCopy(machine: machine)
  }

  public var userRange: Range<UInt64> { 0..<UInt64(HostedAddressSpace.userLimit) }

  public mutating func freshSeed(into output: UnsafeMutableRawBufferPointer) -> RandomEpoch? {
    random.freshSeed(into: output)
  }

  public mutating func copyOut(to address: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    copy.copyOut(bytes, to: address)
  }
}
