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

/// The publishing end of the generation page. One kernel owner keeps this
/// writer while the page is mapped; readers may be in many processes.
///
/// Replacement is deliberately two operations. A virtual-machine restore must
/// first make the old generation unavailable, before fresh entropy can exist
/// or a replacement generation is known; `publish` then completes exactly one
/// replacement. A convenience method that invalidated and republished in one
/// call would leave the restored machine drawing from the old stream during
/// that window.
public struct GenerationPageWriter: ~Copyable {
  private let words: UnsafeMutablePointer<Atomic<UInt64>>

  /// `freshPage` is the whole page, exclusively the writer's storage. It is
  /// zeroed and its four published words are initialized as atomics.
  public init?(freshPage: UnsafeMutableRawBufferPointer) {
    guard let base = freshPage.baseAddress,
      freshPage.count == 4096 || freshPage.count == 16_384,
      UInt(bitPattern: base) % UInt(freshPage.count) == 0,
      MemoryLayout<Atomic<UInt64>>.stride == 8
    else { return nil }
    freshPage.initializeMemory(as: UInt8.self, repeating: 0)
    words = base.bindMemory(to: Atomic<UInt64>.self, capacity: GenerationPageLayout.wordCount)
    for index in 0..<GenerationPageLayout.wordCount {
      (words + index).initialize(to: Atomic(0))
    }
  }

  /// Makes every current reader answer no generation until a publication
  /// completes. False when a replacement is already open or the sequence has
  /// reached the point where one more replacement could not finish; in the
  /// latter case the page remains at its last complete even publication.
  @discardableResult
  public func invalidate() -> Bool {
    let sequence = words[GenerationPageLayout.sequence].load(ordering: .sequentiallyConsistent)
    guard sequence & 1 == 0, sequence < UInt64.max - 1 else { return false }
    words[GenerationPageLayout.sequence].store(
      sequence + 1, ordering: .sequentiallyConsistent)
    return true
  }

  /// Publishes one replacement opened by `invalidate`. `(0, 0)` is the
  /// physical-machine generation; every other pair is a virtual-machine
  /// generation. False when no replacement is open or the odd sequence has no
  /// following even state. An exhausted page stays odd, so readers fail
  /// closed rather than wrapping into a generation already used.
  @discardableResult
  public func publish(low: UInt64, high: UInt64) -> Bool {
    let sequence = words[GenerationPageLayout.sequence].load(ordering: .sequentiallyConsistent)
    guard sequence & 1 != 0, sequence < UInt64.max else { return false }
    words[GenerationPageLayout.header].store(
      GenerationPageLayout.version, ordering: .sequentiallyConsistent)
    words[GenerationPageLayout.low].store(low, ordering: .sequentiallyConsistent)
    words[GenerationPageLayout.high].store(high, ordering: .sequentiallyConsistent)
    words[GenerationPageLayout.sequence].store(
      sequence + 1, ordering: .sequentiallyConsistent)
    return true
  }

  /// Invalidates the previous generation and then publishes its replacement.
  /// Readers can observe the unavailable state between those ordered steps.
  /// Use this only when the replacement is already safe to use; snapshot
  /// restore uses the separate operations above.
  @discardableResult
  public func replace(low: UInt64, high: UInt64) -> Bool {
    invalidate() && publish(low: low, high: high)
  }

  deinit { words.deinitialize(count: GenerationPageLayout.wordCount) }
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
