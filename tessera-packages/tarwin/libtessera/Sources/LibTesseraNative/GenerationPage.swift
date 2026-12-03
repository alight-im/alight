import Synchronization
import TarwinRandomCore

// Tarwin.md section 10.4, row "Random", and section 31 (TW-042): the kernel
// publishes the virtual-machine generation on a read-only page mapped into
// every process. A per-thread generator is checked against it before each
// draw, so two copies restored from one snapshot never share output and no
// draw enters the kernel to find that out.

/// The words of the generation page (LT-031): little-endian 64-bit words
/// from the start of the page, each read and written atomically.
public enum GenerationPageLayout {
  /// Even and nonzero when the page holds a generation; odd while the
  /// kernel is replacing it; zero before the first publication.
  public static let sequence = 0
  /// `version`, or the page is not one this LibTessera can read.
  public static let header = 1
  /// The generation. Both words zero: a physical machine, which has none.
  public static let low = 2
  public static let high = 3
  public static let wordCount = 4
  public static let version: UInt64 = 0x314e_4547_0000_0000
}

/// The generation page of this process: the `RandomEpochSource` a
/// `ThreadRandom` draws against.
public struct GenerationPage: RandomEpochSource {
  private let words: UnsafePointer<Atomic<UInt64>>

  /// `page` is the whole mapped page, at its page-aligned address.
  public init?(page: UnsafeRawBufferPointer) {
    guard let base = page.baseAddress, page.count == 4096 || page.count == 16384,
      UInt(bitPattern: base) % UInt(page.count) == 0, MemoryLayout<Atomic<UInt64>>.stride == 8
    else { return nil }
    words = base.assumingMemoryBound(to: Atomic<UInt64>.self)
  }

  /// Where the kernel maps the page: the LibTessera shared page that follows
  /// the time page in the region at the top of the user range (Appendix A.2).
  public static func address(userRangeBits: UInt64, pageSize: UInt64) -> UInt64? {
    guard pageSize == 4096 || pageSize == 16384,
      let time = TimePage<ArchitecturalCounter>.address(userRangeBits: userRangeBits)
    else { return nil }
    return time + pageSize
  }

  /// The generation the machine has now. Nil when the page cannot say: it
  /// was never published, is of another version, or stayed under
  /// replacement for the whole bounded wait. A generator that gets nil
  /// produces nothing.
  @inline(__always)
  public func current() -> RandomEpoch? {
    for _ in 0..<64 {
      let before = words[GenerationPageLayout.sequence].load(ordering: .sequentiallyConsistent)
      if before == 0 { return nil }
      if before & 1 != 0 { continue }
      let header = words[GenerationPageLayout.header].load(ordering: .sequentiallyConsistent)
      let low = words[GenerationPageLayout.low].load(ordering: .sequentiallyConsistent)
      let high = words[GenerationPageLayout.high].load(ordering: .sequentiallyConsistent)
      guard before == words[GenerationPageLayout.sequence].load(ordering: .sequentiallyConsistent)
      else { continue }
      guard header == GenerationPageLayout.version else { return nil }
      return low | high == 0 ? .physical : .virtualMachine(low: low, high: high)
    }
    return nil
  }
}
