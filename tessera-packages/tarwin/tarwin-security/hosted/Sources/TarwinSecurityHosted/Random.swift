import Synchronization
import TarwinArchHostedMachine
import TarwinBoot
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
  /// outside one of its CPUs, generation-page publication failed, or
  /// `KernelRandom` refused the transition. In the last case the generator
  /// itself is already fail-closed.
  case failed
  /// The platform has no trusted live generation, so reseeding must not be
  /// attempted and output must stay refused.
  case generationUnavailable
}

/// The hosted entropy instruction adapted to the canonical hardware-entropy
/// word-source contract. `HostedMachineEntropy.draw` already has the same
/// three outcomes; the wrapper exists because Swift cannot overload that
/// method purely by the canonical result type.
private struct HostedHardwareEntropyWords: HardwareEntropyWords {
  var entropy: HostedMachineEntropy

  mutating func draw() -> HardwareEntropyWord {
    switch entropy.draw() {
    case .word(let word): return .word(word)
    case .busy: return .busy
    case .failed: return .failed
    }
  }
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
  private let machine: HostedMachine
  private let random: UnsafeMutablePointer<KernelRandom>
  private var entropy: HostedHardwareEntropyWords
  private var health = HardwareEntropyHealth()
  private let source: CheckedEntropySource
  private var current: RandomEpoch?
  private var generationPageStorage: UnsafeMutableRawBufferPointer?
  private var generationWriter: UnsafeMutablePointer<RandomGenerationPageWriter>?
  private var generationPageOpen = false
  private var generationPageFailed = false
  private var publishedGeneration: RandomEpoch?

  /// The identity the generation page can carry. Provenance is deliberately
  /// absent from the wire: one nonzero identity invalidates one stream no
  /// matter which trusted launch mode supplied it.
  private static func publishedIdentity(_ generation: RandomEpoch) -> RandomEpoch {
    let wire = generation.wireWords
    return wire.low | wire.high == 0
      ? .physical : .virtualMachine(low: wire.low, high: wire.high)
  }

  private static func fillHardwareSample(
    into output: UnsafeMutableRawBufferPointer,
    from entropy: inout HostedHardwareEntropyWords,
    health: inout HardwareEntropyHealth
  ) -> HardwareEntropyFill {
    fillHardwareEntropySample32(
      into: output, from: &entropy, health: &health, draws: sampleDrawBudget) ?? .failed
  }

  /// Establish the hosted random service from the boot composition's
  /// exact-once seed owner.
  ///
  /// The owner is consumed before any hosted validation, entropy collection
  /// or generator construction through `KernelRandom.withConsumedBootSeedBytes`.
  /// A nil answer therefore never means the seed may be presented again: an
  /// invalid generation-page size, missing entropy instruction, refused
  /// provenance or failed first hardware sample is terminal boot evidence.
  /// The transferred byte copy is erased on every path, and a zero owner is
  /// refused as already consumed. Like the raw-buffer initializer, this must
  /// run for a CPU of `machine` because construction draws the first sample.
  public static func establish(
    machine: HostedMachine,
    consumingBootSeed bootSeed: inout BootEntropySeed,
    generation: RandomEpoch,
    policy: KernelEntropyPolicy = .certified,
    source: CheckedEntropySource = .physicalHardware,
    generationPageBytes: Int? = nil
  ) -> HostedKernelRandom? {
    let establishment = KernelRandom.withConsumedBootSeedBytes(consuming: &bootSeed) { seed in
      return HostedKernelRandom(
        machine: machine, bootSeed: seed, generation: generation, policy: policy,
        source: source, generationPageBytes: generationPageBytes)
    }
    guard let service = establishment else { return nil }
    return service
  }

  /// Seed the kernel generator from the protected 64-byte boot seed and a
  /// fresh 32-byte hardware sample. Nil when the machine has no entropy
  /// instruction, the first sample cannot be collected or `KernelRandom`
  /// refuses the policy, provenance or generation. The caller supplies the
  /// independently trusted generation witness; `.physical` is valid only
  /// for a machine that cannot be restored as a snapshot. A service that
  /// seeds user threads must publish their generation page: supply the
  /// hosted machine's page size as `generationPageBytes` before the first
  /// user mapping is made. Omitting it is for a boot-only generator.
  public init?(
    machine: HostedMachine,
    bootSeed: UnsafeRawBufferPointer,
    generation: RandomEpoch,
    policy: KernelEntropyPolicy = .certified,
    source: CheckedEntropySource = .physicalHardware,
    generationPageBytes: Int? = nil
  ) {
    guard let machineEntropy = HostedMachineEntropy(machine: machine) else { return nil }
    var entropy = HostedHardwareEntropyWords(entropy: machineEntropy)
    var health = HardwareEntropyHealth()
    var pageStorage: UnsafeMutableRawBufferPointer?
    var pageWriter: UnsafeMutablePointer<RandomGenerationPageWriter>?
    var initialPublication: RandomEpoch?
    if let generationPageBytes {
      guard generationPageBytes == 4096 || generationPageBytes == 16_384 else { return nil }
      let backing = UnsafeMutableRawBufferPointer.allocate(
        byteCount: generationPageBytes, alignment: generationPageBytes)
      guard let writer = RandomGenerationPageWriter(freshPage: backing) else {
        backing.deallocate()
        return nil
      }
      let writerStorage = UnsafeMutablePointer<RandomGenerationPageWriter>.allocate(capacity: 1)
      writerStorage.initialize(to: consume writer)
      let publication = Self.publishedIdentity(generation)
      // A fresh, exclusively owned page cannot refuse the initial ordered
      // publication; clean up rather than half-installing one if it ever does.
      guard writerStorage.pointee.replace(with: publication) else {
        writerStorage.deinitialize(count: 1)
        writerStorage.deallocate()
        backing.deallocate()
        return nil
      }
      pageStorage = backing
      pageWriter = writerStorage
      initialPublication = publication
    }
    var sample = InlineArray<32, UInt8>(repeating: 0)
    let generator = withUnsafeMutableBytes(of: &sample) { bytes -> KernelRandom? in
      defer { volatileZeroBytes(bytes) }
      guard Self.fillHardwareSample(into: bytes, from: &entropy, health: &health) == .filled
      else { return nil }
      return KernelRandom(
        policy: policy, bootSeed: bootSeed, hardware: UnsafeRawBufferPointer(bytes),
        source: source, generation: generation)
    }
    guard let generator else {
      if let pageWriter {
        pageWriter.deinitialize(count: 1)
        pageWriter.deallocate()
      }
      if let pageStorage { pageStorage.deallocate() }
      return nil
    }
    let storage = UnsafeMutablePointer<KernelRandom>.allocate(capacity: 1)
    storage.initialize(to: consume generator)
    random = storage
    self.machine = machine
    self.entropy = entropy
    self.health = health
    self.source = source
    current = generation
    generationPageStorage = pageStorage
    generationWriter = pageWriter
    publishedGeneration = initialPublication
  }

  deinit {
    if let generationWriter {
      generationWriter.deinitialize(count: 1)
      generationWriter.deallocate()
    }
    if let generationPageStorage { generationPageStorage.deallocate() }
    random.deinitialize(count: 1)
    random.deallocate()
  }

  /// The trusted generation this machine currently reports, or nil after
  /// the platform loses its witness. Read under the same serialization as
  /// the generator, never from user-controlled memory.
  public var generation: RandomEpoch? {
    lock.withLock { _ in current }
  }

  /// The user address at which the owned generation page must be mapped, or
  /// nil when this random service does not publish one. The hosted user range
  /// is the 47-bit baseline, so the page follows the time page by the hosted
  /// page size exactly as the shared-page layout requires.
  public var generationPageAddress: UInt64? {
    guard let generationPageStorage else { return nil }
    return RandomGenerationPageReader.address(
      userRangeBits: UInt64(HostedAddressSpace.userLimit.trailingZeroBitCount),
      pageSize: UInt64(generationPageStorage.count))
  }

  /// A bounded reader over the kernel-owned backing. This is machine-side
  /// evidence for validation; user processes read the same words through
  /// their read-only mapping.
  public func generationPageReader() -> RandomGenerationPageReader? {
    guard let generationPageStorage else { return nil }
    return RandomGenerationPageReader(page: UnsafeRawBufferPointer(generationPageStorage))
  }

  /// Map the machine's generation page read-only at its architectural shared
  /// address in `space`. False for another machine's space, a different page
  /// size or an already occupied address. The random service must outlive
  /// every such mapping; the platform unmaps retiring spaces before releasing
  /// the service.
  @discardableResult
  public func mapGenerationPage(into space: HostedAddressSpace) -> Bool {
    guard space.machine === machine, let generationPageStorage,
      let base = generationPageStorage.baseAddress,
      space.pageBytes == generationPageStorage.count,
      let address = generationPageAddress,
      let userAddress = UInt(exactly: address)
    else { return false }
    return space.map(userAddress, host: base, pageCount: 1, access: [.read])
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
  /// a fresh checked hardware sample is mixed in for this generation. The
  /// generation page becomes no-answer first, so an already seeded process
  /// stops drawing before the generator transition is visible to the kernel.
  public func noteMachineRestored(to generation: RandomEpoch) {
    lock.withLock { _ in
      invalidateGenerationPageLocked()
      current = generation
    }
  }

  /// The platform lost the generation witness. Output is refused until a
  /// new witness is installed and a reseed succeeds.
  public func noteGenerationLost() {
    lock.withLock { _ in
      invalidateGenerationPageLocked()
      current = nil
    }
  }

  /// Open the page's no-answer window under the generator lock. Sequence
  /// exhaustion or inconsistent publication state is a latched machine
  /// failure: no later seed is allowed merely because the cryptographic
  /// generator itself still has budget.
  private func invalidateGenerationPageLocked() {
    guard let generationWriter, !generationPageOpen, !generationPageFailed else { return }
    if generationWriter.pointee.invalidate() {
      generationPageOpen = true
    } else {
      generationPageFailed = true
    }
  }

  /// Publish `generation` when the page is open or its identity changed.
  /// Ordinary reseeds of the same generation do not need a user-visible
  /// replacement window and leave the valid publication untouched.
  private func publishGenerationPageLocked(for generation: RandomEpoch) {
    guard let generationWriter, !generationPageFailed else { return }
    let publication = Self.publishedIdentity(generation)
    if !generationPageOpen, publishedGeneration == publication { return }
    if !generationPageOpen {
      guard generationWriter.pointee.invalidate() else {
        generationPageFailed = true
        return
      }
      generationPageOpen = true
    }
    guard generationWriter.pointee.publish(generation: publication) else {
      generationPageFailed = true
      return
    }
    generationPageOpen = false
    publishedGeneration = publication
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
    guard !generationPageFailed else { return .failed }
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
      guard random.pointee.reseed(
        hardware: UnsafeRawBufferPointer(bytes), source: source, generation: generation)
      else { return .failed }
      publishGenerationPageLocked(for: generation)
      return generationPageFailed ? .failed : .reseeded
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
      guard output.count == 32, !generationPageFailed else { return nil }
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
