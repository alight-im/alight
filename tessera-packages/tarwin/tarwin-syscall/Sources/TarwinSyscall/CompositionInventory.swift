/// Ownership of one system-call number inside a provider composition.
///
/// Dispatch needs only the two ordinary outcomes, unique ownership or no
/// unique owner. Composition validation needs the reason separately: an
/// assigned call with no implementation is missing kernel support, while one
/// claimed by two branches is a composition defect even though the router
/// correctly hides it from user dispatch.
public enum CallProviderOwnership: UInt8, Equatable, Sendable {
  /// No provider in the composition implements the number.
  case absent = 0
  /// Exactly one provider in the composition implements the number.
  case unique = 1
  /// More than one provider in the composition claims the number. Routers
  /// hide such a number from dispatch rather than choosing a winner.
  case duplicated = 2
}

/// The validation outcome of one expected system-call number.
public enum CallProviderExpectationState: UInt8, Equatable, Sendable {
  /// The number is assigned by the train catalogue and owned by exactly one
  /// branch of the composition.
  case unique = 0
  /// The number is assigned but no branch implements it.
  case missingProvider = 1
  /// The number is assigned but ownership is ambiguous inside the composition.
  case duplicatedProvider = 2
  /// The expectation names a number outside the train-generated table.
  case unassignedExpectation = 3
  /// The expectation list itself names this number again.
  case repeatedExpectation = 4
}

/// One row of provider-composition evidence, produced in expectation order.
public struct CallProviderExpectation: Equatable, Sendable {
  public let number: UInt64
  public let state: CallProviderExpectationState

  public init(number: UInt64, state: CallProviderExpectationState) {
    self.number = number
    self.state = state
  }
}

/// A bounded summary of a static provider composition against the calls a
/// kernel composition says it implements.
///
/// The inventory stores counters and first evidence only; it never allocates
/// and never retains user or expectation memory. `inspect` emits every row in
/// expectation order so boot code can log or checksum complete evidence while
/// still using fixed storage. The bit scratch is used only during inspection
/// to detect repeated expectations in linear time.
public struct CallProviderCompositionInventory: Equatable, Sendable {
  /// Expectation rows examined, including malformed rows.
  public private(set) var expectedCount: UInt64 = 0
  /// Rows whose number was both train-assigned and uniquely implemented.
  public private(set) var uniqueProviderCount: UInt64 = 0
  /// Rows whose number was train-assigned but implemented by no branch.
  public private(set) var missingProviderCount: UInt64 = 0
  /// Rows whose number was train-assigned but claimed ambiguously.
  public private(set) var duplicatedProviderCount: UInt64 = 0
  /// Rows naming a number outside the train-generated table.
  public private(set) var unassignedExpectationCount: UInt64 = 0
  /// Rows repeating a number already present in the expectation list.
  public private(set) var repeatedExpectationCount: UInt64 = 0
  /// First missing assigned call, in expectation order.
  public private(set) var firstMissingNumber: UInt64? = nil
  /// First ambiguously owned assigned call, in expectation order.
  public private(set) var firstDuplicatedNumber: UInt64? = nil
  /// First train-unassigned expectation, in expectation order.
  public private(set) var firstUnassignedNumber: UInt64? = nil
  /// First repeated expectation, in expectation order.
  public private(set) var firstRepeatedNumber: UInt64? = nil
  /// Whether the supplied uniqueness scratch could cover the largest expected
  /// number. False means no rows were classified: validation fails closed.
  public private(set) var scratchSufficient = true

  /// Whether every expectation row is a distinct train-assigned number with
  /// exactly one owner. The algebra is intentionally the row partition rather
  /// than a list of independent zero checks: every examined row has exactly
  /// one state, so equality with `uniqueProviderCount` is total.
  public var exact: Bool {
    scratchSufficient && expectedCount == uniqueProviderCount
  }

  /// Empty summary used inside the type before classification. Private so a
  /// composition cannot present an unvalidated summary as evidence.
  private init(empty: Void) {}

  /// Validate `expected` against `provider` without emitting rows.
  ///
  /// `uniquenessWords` must have at least `(largestExpectedNumber / 64) + 1`
  /// words. Its first words are zeroed for the duration of the inspection and
  /// may be reused afterwards. An empty expectation list needs no words.
  public init<P: CallProvider>(
    expected: UnsafeBufferPointer<UInt64>, provider: borrowing P,
    uniquenessWords: UnsafeMutableBufferPointer<UInt64>
  ) {
    self = unsafe Self.inspect(
      expected: expected, provider: provider, uniquenessWords: uniquenessWords
    ) { _ in }
  }

  /// Validate `expected` against `provider`, invoking `body` once for every
  /// row in expectation order, and return the bounded summary.
  ///
  /// This inspection is linear in the expectation list plus the static depth
  /// of the provider composition needed to answer each ownership query. It
  /// performs no allocation. If the uniqueness scratch is too small it emits
  /// no rows and returns an inexact summary, because partial duplicate
  /// detection would be false evidence.
  @discardableResult
  public static func inspect<P: CallProvider>(
    expected: UnsafeBufferPointer<UInt64>, provider: borrowing P,
    uniquenessWords: UnsafeMutableBufferPointer<UInt64>,
    _ body: (CallProviderExpectation) -> Void
  ) -> CallProviderCompositionInventory {
    unsafe inspectEnumerated(
      expectationCount: expected.count,
      numberAt: { index in
        // Invariant: enumeration supplies only indices below `expected.count`,
        // so this read is inside the caller-owned expectation buffer.
        unsafe expected[index]
      },
      provider: provider, uniquenessWords: uniquenessWords, body)
  }

  /// Validate the complete generated train catalogue against `provider`
  /// without emitting rows.
  ///
  /// `TarwinCallInventory.uniquenessWords` is the exact fixed scratch size
  /// needed by this catalogue. As with every inspection, insufficient scratch
  /// fails closed rather than emitting partial evidence.
  @discardableResult
  public static func inspectGenerated<P: CallProvider>(
    provider: borrowing P, uniquenessWords: UnsafeMutableBufferPointer<UInt64>
  ) -> CallProviderCompositionInventory {
    unsafe inspectGenerated(provider: provider, uniquenessWords: uniquenessWords) { _ in }
  }

  /// Validate the complete generated train catalogue against `provider`,
  /// invoking `body` once for every catalogue row in train order.
  ///
  /// This is the canonical boot validation entry for a kernel that intends to
  /// expose the train's complete syscall catalogue. It uses the generated
  /// switch enumeration directly, so no expectation array is materialized in
  /// mutable memory before the kernel heap exists.
  @discardableResult
  public static func inspectGenerated<P: CallProvider>(
    provider: borrowing P, uniquenessWords: UnsafeMutableBufferPointer<UInt64>,
    _ body: (CallProviderExpectation) -> Void
  ) -> CallProviderCompositionInventory {
    unsafe inspectEnumerated(
      expectationCount: TarwinCallInventory.count,
      numberAt: { TarwinCallInventory.number(at: $0) ?? 0 },
      provider: provider, uniquenessWords: uniquenessWords, body)
  }

  /// Validate expectations produced by an indexed enumeration rather than by
  /// a contiguous buffer. `numberAt` must be pure and answer the row's call
  /// number for every index below `expectationCount`; generated static
  /// catalogues use this form without materializing or allocating a runtime
  /// array. The closure is consulted exactly twice per row: once while the
  /// largest number is found and once for classification.
  ///
  /// A negative count or insufficient uniqueness scratch emits no rows and
  /// returns an inexact summary, because partial validation would be false
  /// evidence.
  @discardableResult
  public static func inspectEnumerated<P: CallProvider>(
    expectationCount: Int, numberAt: (Int) -> UInt64, provider: borrowing P,
    uniquenessWords: UnsafeMutableBufferPointer<UInt64>,
    _ body: (CallProviderExpectation) -> Void
  ) -> CallProviderCompositionInventory {
    var inventory = CallProviderCompositionInventory(empty: ())
    guard expectationCount >= 0 else {
      inventory.scratchSufficient = false
      return inventory
    }
    var largest: UInt64 = 0
    for index in 0..<expectationCount {
      let number = numberAt(index)
      if number > largest { largest = number }
    }
    let neededWords: UInt64 = expectationCount == 0 ? 0 : largest / 64 + 1
    guard neededWords <= UInt64(uniquenessWords.count) else {
      inventory.scratchSufficient = false
      return inventory
    }
    let wordCount = Int(neededWords)
    // Invariant: `neededWords` was just proved no larger than the scratch
    // buffer's word count, so indices below it are inside caller-owned
    // scratch.
    for index in 0..<wordCount { unsafe uniquenessWords[index] = 0 }

    for index in 0..<expectationCount {
      let number = numberAt(index)
      inventory.expectedCount += 1
      // Invariant: `number` is no larger than `largest`, whose bit word was
      // proved to fit `uniquenessWords` before any row was examined.
      let wordIndex = Int(number >> 6)
      let bit = UInt64(1) << (number & 63)
      // Invariant: `wordIndex` is at most the bit word of `largest`, whose
      // coverage by `uniquenessWords` was proved before classification.
      if unsafe uniquenessWords[wordIndex] & bit != 0 {
        inventory.repeatedExpectationCount += 1
        if inventory.firstRepeatedNumber == nil { inventory.firstRepeatedNumber = number }
        body(CallProviderExpectation(number: number, state: .repeatedExpectation))
        continue
      }
      // Invariant: the same proved bit word is updated inside caller-owned
      // scratch; no bit outside the largest expectation is touched.
      unsafe uniquenessWords[wordIndex] |= bit

      guard TarwinCall.isAssigned(number) else {
        inventory.unassignedExpectationCount += 1
        if inventory.firstUnassignedNumber == nil { inventory.firstUnassignedNumber = number }
        body(CallProviderExpectation(number: number, state: .unassignedExpectation))
        continue
      }

      switch provider.ownership(of: number) {
      case .unique:
        inventory.uniqueProviderCount += 1
        body(CallProviderExpectation(number: number, state: .unique))
      case .absent:
        inventory.missingProviderCount += 1
        if inventory.firstMissingNumber == nil { inventory.firstMissingNumber = number }
        body(CallProviderExpectation(number: number, state: .missingProvider))
      case .duplicated:
        inventory.duplicatedProviderCount += 1
        if inventory.firstDuplicatedNumber == nil { inventory.firstDuplicatedNumber = number }
        body(CallProviderExpectation(number: number, state: .duplicatedProvider))
      }
    }
    return inventory
  }
}
