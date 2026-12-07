// §24.4 live-migration precopy convergence. The transfer owns exact frame
// positions and Checkpoint ownership; this type owns the dirty-bitmap
// generation discipline an embedder otherwise has to reproduce correctly at
// every call site. A kernel dirty log is destructive once read, so a bitmap
// generation is never dropped after emission failure: it remains cumulative
// until a complete iterative pass has been accepted.

/// A page-granular cumulative dirty bitmap of one migration memory shape.
/// Chunks may start at any page index and need not align to a bitmap word;
/// merging performs work proportional to supplied words plus set dirty bits,
/// never to migration history. Tail bits beyond the memory shape are malformed
/// evidence because they can only come from a bitmap of another memory size.
public struct MigrationDirtyBitmap: Sendable {
  public let pageCount: UInt64
  public private(set) var words: [UInt64]
  public private(set) var dirtyPages: UInt64 = 0

  public init?(pageCount: UInt64) {
    guard pageCount != 0 else { return nil }
    let wordCount = (pageCount - 1) / 64 + 1
    guard wordCount <= UInt64(Int.max) else { return nil }
    self.pageCount = pageCount
    words = [UInt64](repeating: 0, count: Int(wordCount))
  }

  public func isDirty(_ page: UInt64) -> Bool {
    guard page < pageCount else { return false }
    return words[Int(page / 64)] & (UInt64(1) << UInt64(page % 64)) != 0
  }

  /// Merge one destructive dirty-log chunk whose bit zero is `firstPage`.
  /// The chunk may cover a strict prefix of the remaining memory, but every
  /// bit beyond the end of memory must be zero. Bits already set in the
  /// cumulative bitmap count once; this is what makes retransmission after a
  /// partial pass safe without losing pages dirtied again before the retry.
  public mutating func merge(firstPage: UInt64, words supplied: [UInt64]) -> Bool {
    guard firstPage < pageCount, !supplied.isEmpty else { return false }
    let remaining = pageCount - firstPage
    let maximumWords = (remaining - 1) / 64 + 1
    guard UInt64(supplied.count) <= maximumWords else { return false }

    for (wordIndex, suppliedWord) in supplied.enumerated() {
      let wordFirstPage = UInt64(wordIndex) * 64
      guard wordFirstPage < remaining else { return false }
      let validBits = min(UInt64(64), remaining - wordFirstPage)
      if validBits != 64 {
        let tail = UInt64.max << UInt64(validBits)
        guard suppliedWord & tail == 0 else { return false }
      }
      var bits = suppliedWord
      while bits != 0 {
        let bit = UInt64(bits.trailingZeroBitCount)
        bits &= bits - 1
        guard bit < validBits else { return false }
        let page = firstPage + wordFirstPage + bit
        let targetWord = Int(page / 64)
        let targetBit = UInt64(1) << UInt64(page % 64)
        if words[targetWord] & targetBit == 0 {
          words[targetWord] |= targetBit
          dirtyPages += 1
        }
      }
    }
    return true
  }

  /// Mark every page dirty. This is the conservative answer of a backend
  /// whose dirty logging begins only when first read: the first sample is not
  /// a usable incremental generation and must be discarded by the caller after
  /// enabling logging, while the initial image itself covers every page.
  public mutating func markAllDirty() {
    for index in words.indices { words[index] = .max }
    if pageCount % 64 != 0, let last = words.last {
      let valid = pageCount % 64
      words[words.count - 1] = last & ~(UInt64.max << UInt64(valid))
    }
    dirtyPages = pageCount
  }

  /// Drop a generation after the complete pass that consumed it was accepted
  /// by the transfer. Never clear merely because the log was read: destructive
  /// backend state and this memory must remain one generation even across
  /// transport failure.
  public mutating func clearAfterAcceptedPass() {
    for index in words.indices { words[index] = 0 }
    dirtyPages = 0
  }
}

/// The embedder's bounded convergence policy. `passLimit` counts completed
/// iterative dirty passes after the initial image. Zero is a valid policy:
/// the final stop-and-copy round then carries every page written during the
/// initial copy. `dirtyPageGoal` is the largest dirty-page count at which the
/// policy chooses to stop iterating early; the final round still copies those
/// pages while the machine is stopped. Reaching the pass limit is not proof
/// of convergence, only the caller's explicit bounded-live-migration choice.
public struct MigrationPrecopyPolicy: Sendable, Equatable {
  public let passLimit: UInt64
  public let dirtyPageGoal: UInt64

  public init(passLimit: UInt64, dirtyPageGoal: UInt64) {
    self.passLimit = passLimit
    self.dirtyPageGoal = dirtyPageGoal
  }
}

/// How precopy ended. `converged` means the last sampled dirty generation was
/// no larger than the policy goal; false means the pass limit forced the
/// machine into its final stop-and-copy round with `dirtyPages` still dirty.
public struct MigrationPrecopyOutcome: Sendable, Equatable {
  public let completedPasses: UInt64
  public let dirtyPages: UInt64
  public let converged: Bool

  public init(completedPasses: UInt64, dirtyPages: UInt64, converged: Bool) {
    self.completedPasses = completedPasses
    self.dirtyPages = dirtyPages
    self.converged = converged
  }
}

public enum MigrationPrecopyFailure: Error, Sendable, Equatable {
  /// Cancellation was observed before or between migration operations.
  case cancelled
  /// The initial complete-image emission did not finish. The transfer's own
  /// page frontier remains authoritative for any retransmission or retry.
  case initialCopy
  /// Reading the backend's destructive dirty log failed. Any chunk already
  /// merged remains part of the cumulative generation, because the backend
  /// may already have cleared those bits.
  case dirtyLog
  /// An iterative pass did not finish. The cumulative bitmap has deliberately
  /// not been cleared, so a retry or final copy cannot omit pages already
  /// consumed from the backend log.
  case dirtyPass
}

/// Dirty-generation owner and bounded convergence driver for one source
/// transfer. The controller deliberately does not open sockets, stop vCPUs,
/// sample clocks or decide ownership; those remain machine and control-plane
/// operations. The supplied operations must have their migration meanings:
///
/// - `beginPrecopy` returns true only when the transfer's complete initial
///   image has been accepted by the destination stream. Its emission closure
///   is responsible for applying transport backpressure; false is definite
///   failure rather than merely a full socket buffer.
/// - `sampleDirty` merges one freshly read backend generation through the
///   supplied closure. Reading may occur in chunks. Partially merged chunks
///   are retained even when the operation later fails.
/// - `dirtyPass` emits one iterative transfer pass for exactly the supplied
///   cumulative words and returns true only when the whole bitmap was emitted.
///
/// `beforeInitialCopy` runs once before the first initial-image attempt and
/// is where machine composition enables or primes destructive backend dirty
/// logging. It is never repeated for a resumed initial copy: discarding dirty
/// evidence then could lose writes to pages an interrupted attempt already
/// copied.
public struct MigrationPrecopyController: Sendable {
  public let policy: MigrationPrecopyPolicy
  public private(set) var cumulative: MigrationDirtyBitmap
  public private(set) var initialCopyStarted = false
  public private(set) var initialCopyComplete = false
  public private(set) var completedPasses: UInt64 = 0

  public init?(pageCount: UInt64, policy: MigrationPrecopyPolicy) {
    guard let cumulative = MigrationDirtyBitmap(pageCount: pageCount) else { return nil }
    self.policy = policy
    self.cumulative = cumulative
  }

  /// Merge one destructive backend dirty-log chunk directly into the
  /// cumulative generation. This is the terminal stop-and-copy sampler's
  /// write path: because backend dirty logs are destructive, even a capture
  /// that later fails must retain every chunk already consumed for its retry.
  /// The malformed-shape rules are exactly `MigrationDirtyBitmap.merge`'s.
  public mutating func mergeDestructiveDirty(firstPage: UInt64, words: [UInt64]) -> Bool {
    cumulative.merge(firstPage: firstPage, words: words)
  }

  /// Drive initial copy and bounded iterative passes until the policy says the
  /// final stopped round may begin. The result's `dirtyPages` is exactly the
  /// cumulative generation the final round must copy. A failure never clears
  /// that generation. This method itself performs no waiting or rate control:
  /// transport backpressure and dirty-rate policy belong to the supplied
  /// emission/sampling operations, keeping this state machine deterministic.
  public mutating func drive(
    sampleDirty: ((UInt64, [UInt64]) -> Bool) -> Bool,
    beginPrecopy: () -> Bool,
    dirtyPass: ([UInt64]) -> Bool,
    cancellation: () -> Bool = { false },
    beforeInitialCopy: () -> Bool = { true }
  ) -> Result<MigrationPrecopyOutcome, MigrationPrecopyFailure> {
    guard !cancellation() else { return .failure(.cancelled) }
    if !initialCopyComplete {
      if !initialCopyStarted {
        // Enabling or priming destructive backend dirty logging happens here,
        // before the first byte of the first image attempt. It is deliberately
        // not repeated after an interrupted attempt: pages already copied by
        // that attempt may have been written again, and discarding a later
        // generation would lose exactly those writes.
        guard beforeInitialCopy() else { return .failure(.initialCopy) }
        initialCopyStarted = true
      }
      guard beginPrecopy() else { return .failure(.initialCopy) }
      initialCopyComplete = true
    }

    while true {
      guard !cancellation() else { return .failure(.cancelled) }
      let sampled = sampleDirty { firstPage, words in
        cumulative.merge(firstPage: firstPage, words: words)
      }
      guard sampled else { return .failure(.dirtyLog) }

      let dirty = cumulative.dirtyPages
      if dirty <= policy.dirtyPageGoal {
        return .success(
          MigrationPrecopyOutcome(
            completedPasses: completedPasses, dirtyPages: dirty, converged: true))
      }
      guard completedPasses < policy.passLimit else {
        return .success(
          MigrationPrecopyOutcome(
            completedPasses: completedPasses, dirtyPages: dirty, converged: false))
      }
      guard dirtyPass(cumulative.words) else { return .failure(.dirtyPass) }
      completedPasses += 1
      cumulative.clearAfterAcceptedPass()
    }
  }
}
