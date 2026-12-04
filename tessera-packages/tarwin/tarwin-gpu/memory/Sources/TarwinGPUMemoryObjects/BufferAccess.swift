import TarwinDevice
import TarwinGPU
import TarwinKMetal

/// The access rights of one linear KMetal buffer translated into the two
/// kernel vocabularies that guard the same bytes (Tarwin §22.7 rule 3):
/// the GPU translation access commands resolve against, and the DMA access
/// the IOMMU mapping must carry. Object rights are KMetal's bitmask;
/// direction is always device access, never CPU access.
///
/// A value of this type can be made only for a mask satisfying
/// `KMetalBufferAccess.permitted`, so it is unforgeable evidence outside
/// this module that the mask contained no unknown bits, was nonempty, and
/// was never both writable and executable. It is not ownership of the
/// buffer and becomes stale with the buffer's context epoch.
public struct KMetalBufferAccessProof: Equatable {
  /// The exact KMetal object mask admitted.
  public let objectAccess: UInt64
  /// The broadest translation those object rights permit.
  public let translationAccess: GpuTranslationAccess
  /// The least DMA direction needed for that translation.
  public let dmaAccess: DmaAccess

  public init?(objectAccess: UInt64) {
    guard KMetalBufferAccess.permitted(objectAccess),
      let translation = GpuTranslationAccess(
        read: objectAccess & KMetalBufferAccess.deviceRead != 0,
        write: objectAccess & KMetalBufferAccess.deviceWrite != 0,
        execute: objectAccess & KMetalBufferAccess.deviceExecute != 0)
    else { return nil }
    self.objectAccess = objectAccess
    translationAccess = translation
    dmaAccess = Self.dmaAccess(for: translation)
  }

  /// The least DMA direction needed for `translation`. An executable fetch
  /// requires device-read DMA access even when the translation does not
  /// expose an ordinary data read (Tarwin §22.7 rule 3).
  public static func dmaAccess(for translation: GpuTranslationAccess) -> DmaAccess {
    let deviceReads = translation.read || translation.execute
    if translation.write { return deviceReads ? .both : .deviceWrite }
    return .deviceRead
  }

  /// The same direction in the GPU package's system-memory vocabulary.
  public static func systemAccess(for translation: GpuTranslationAccess) -> GpuSystemMemoryAccess {
    switch dmaAccess(for: translation) {
    case .deviceRead: return .deviceRead
    case .deviceWrite: return .deviceWrite
    case .both: return .both
    }
  }

  /// Whether a trusted DMA mapping direction covers a translation.
  public static func dmaCovers(
    _ access: GpuSystemMemoryAccess, translation: GpuTranslationAccess
  ) -> Bool {
    let deviceReads = access == .deviceRead || access == .both
    let deviceWrites = access == .deviceWrite || access == .both
    return (!(translation.read || translation.execute) || deviceReads)
      && (!translation.write || deviceWrites)
  }

  /// Admit one command use of the buffer. `requiredAccess` is itself an
  /// object-rights mask: every requested bit must have been present when the
  /// buffer was created, and the requested mask must be a legal translation
  /// set. Unknown or absent usage never becomes implied authority.
  public func validateUse(_ requiredAccess: UInt64) -> GpuTranslationAccess? {
    guard requiredAccess & ~objectAccess == 0,
      let proof = KMetalBufferAccessProof(objectAccess: requiredAccess)
    else { return nil }
    return proof.translationAccess
  }
}
