import TarwinBoot
import TarwinRandomCore

extension KernelRandom {
  /// Transcribe a live owner in loader byte order and erase that owner. Nil
  /// means the owner was already consumed. This private primitive is the one
  /// implementation of word order and ownership erasure; public consumers
  /// decide how long the temporary byte representation may live.
  private static func takeTranscribedBootSeedBytes(
    _ bootSeed: inout BootEntropySeed
  ) -> InlineArray<64, UInt8>? {
    guard !bootSeed.isZero else { return nil }
    var seedBytes = InlineArray<64, UInt8>(repeating: 0)
    func transcribe(_ value: UInt64, word: Int) {
      for byte in 0..<8 {
        seedBytes[word * 8 + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte))
      }
    }
    transcribe(bootSeed.entropy0, word: 0)
    transcribe(bootSeed.entropy1, word: 1)
    transcribe(bootSeed.entropy2, word: 2)
    transcribe(bootSeed.entropy3, word: 3)
    transcribe(bootSeed.entropy4, word: 4)
    transcribe(bootSeed.entropy5, word: 5)
    transcribe(bootSeed.entropy6, word: 6)
    transcribe(bootSeed.entropy7, word: 7)
    withUnsafeMutableBytes(of: &bootSeed) { volatileZeroBytes($0) }
    return seedBytes
  }

  /// Consume the boot composition's exact-once seed owner while `body` uses
  /// its transferred byte representation.
  ///
  /// The owner is transcribed into the 64-byte little-endian order in which
  /// the loader transferred it, then erased with volatile stores before
  /// `body` begins. The temporary byte copy is erased on every path when
  /// `body` returns or throws. A zero owner is already consumed and is
  /// refused rather than seeding a weak replacement generator. Because the
  /// erasure precedes `body`, consumption is final even when the consumer
  /// refuses policy, provenance, generation or hardware evidence: that
  /// refusal is terminal boot failure, never permission to retry with the
  /// same machine secret.
  public static func withConsumedBootSeedBytes<Result>(
    consuming bootSeed: inout BootEntropySeed,
    _ body: (UnsafeRawBufferPointer) throws -> Result
  ) rethrows -> Result? {
    guard var seedBytes = takeTranscribedBootSeedBytes(&bootSeed) else { return nil }
    return try withUnsafeMutableBytes(of: &seedBytes) { bytes in
      defer { volatileZeroBytes(bytes) }
      return try body(UnsafeRawBufferPointer(bytes))
    }
  }

  /// Establish the kernel generator from the boot composition's exact-once
  /// seed owner.
  ///
  /// The transfer is consuming even when generation, provenance or hardware
  /// evidence refuses construction: those refusals are terminal boot
  /// failures, never opportunities to seed a second generator with the same
  /// machine secret. The words are transcribed into the seed byte order the
  /// boot loader transferred, the composition's copy is erased with volatile
  /// stores before construction begins, and the temporary byte copy is erased
  /// on every path after `KernelRandom` has derived its stream key. A zero
  /// owner is already consumed and is refused rather than seeding a weak
  /// replacement generator.
  public static func establish(
    policy: KernelEntropyPolicy,
    consumingBootSeed bootSeed: inout BootEntropySeed,
    hardware: UnsafeRawBufferPointer,
    source: CheckedEntropySource,
    generation: RandomEpoch?
  ) -> KernelRandom? {
    guard var seedBytes = takeTranscribedBootSeedBytes(&bootSeed) else { return nil }
    return withUnsafeMutableBytes(of: &seedBytes) { bytes in
      defer { volatileZeroBytes(bytes) }
      return KernelRandom(
        policy: policy, bootSeed: UnsafeRawBufferPointer(bytes), hardware: hardware,
        source: source, generation: generation)
    }
  }
}
