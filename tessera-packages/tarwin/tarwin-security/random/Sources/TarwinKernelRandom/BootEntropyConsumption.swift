import TarwinBoot
import TarwinRandomCore

extension KernelRandom {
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
    return withUnsafeMutableBytes(of: &seedBytes) { bytes in
      defer { volatileZeroBytes(bytes) }
      return KernelRandom(
        policy: policy, bootSeed: UnsafeRawBufferPointer(bytes), hardware: hardware,
        source: source, generation: generation)
    }
  }
}
