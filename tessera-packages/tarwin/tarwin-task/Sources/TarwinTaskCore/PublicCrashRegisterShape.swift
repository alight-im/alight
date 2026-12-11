/// Canonical width of the public debugger crash-register vector. These are
/// deliberately not the larger kernel diagnostic exception snapshot: aarch64
/// is x0 through x30 then sp, pc and pstate; x64 is the cross-backend
/// user-register order beginning at r15; rv64 is pc followed by x1 through
/// x31. Width alone is not evidence of that order, so producers carry the
/// typed `PublicCrashRegisterVector` below across exception and crash-report
/// composition boundaries.
public enum PublicCrashRegisterShape {
  public static let maximumWordCount = 34

  public static func wordCount(for isa: TaskISA) -> Int {
    switch isa {
    case .aarch64: 34
    case .x64: 27
    case .rv64: 32
    }
  }

  public static func validate(isa: TaskISA, words: UnsafeBufferPointer<UInt64>) -> Bool {
    words.count == wordCount(for: isa) && words.baseAddress != nil
  }
}

/// An owned copy of one ISA-typed public crash-register vector. The type is
/// the boundary at which width and order stop being caller assertions: every
/// construction names the ISA and copies into fixed inline storage, and the
/// diagnostic-to-public conversion exists only where the diagnostic snapshot
/// contains the whole public layout.
///
/// x64 has no diagnostic projection here even though the two vectors are both
/// 27 words. The kernel diagnostic snapshot is in trap-frame order and lacks
/// public `user_regs_struct` evidence such as original rax, GS base and the
/// user segment words; the architecture crash collector must therefore produce
/// x64's public vector directly rather than having this package relabel the
/// diagnostic order as a debugger layout.
public struct PublicCrashRegisterVector: Equatable, Sendable {
  public static let maximumWordCount = PublicCrashRegisterShape.maximumWordCount

  private var words: InlineArray<34, UInt64>
  public let isa: TaskISA
  public let wordCount: Int

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.isa == rhs.isa, lhs.wordCount == rhs.wordCount else { return false }
    for index in 0..<maximumWordCount where lhs.words[index] != rhs.words[index] {
      return false
    }
    return true
  }

  /// Copy an already validated public vector. `source` must be in the public
  /// debugger order of `isa`; this initializer proves shape and ownership but
  /// cannot reinterpret order for the caller.
  public init?(isa: TaskISA, words source: UnsafeBufferPointer<UInt64>) {
    guard PublicCrashRegisterShape.validate(isa: isa, words: source) else { return nil }
    self.init(isa: isa, wordCount: source.count) { source[$0] }
  }

  /// Copy public words produced one at a time by the architecture crash
  /// collector. Malformed widths fail before the first copy, and unused inline
  /// words remain zero so equality cannot observe unspecified contents.
  public init?(isa: TaskISA, wordCount: Int, copyWord: (Int) -> UInt64) {
    guard wordCount == PublicCrashRegisterShape.wordCount(for: isa) else { return nil }
    var copied = InlineArray<34, UInt64>(repeating: 0)
    for index in 0..<wordCount {
      copied[index] = copyWord(index)
    }
    words = copied
    self.isa = isa
    self.wordCount = wordCount
  }

  /// Project a kernel diagnostic exception snapshot into the public debugger
  /// vector where the diagnostic snapshot contains that vector exactly.
  /// aarch64's public vector is the leading 34 diagnostic words; rv64 moves
  /// the diagnostic program counter before x1 through x31. x64 returns nil
  /// because equal width does not make trap-frame order the public
  /// user-register order.
  public init?(projectingDiagnostic isa: TaskISA, words diagnostic: UnsafeBufferPointer<UInt64>) {
    guard ExceptionRegisterSnapshotShape.validate(isa: isa, words: diagnostic) else { return nil }
    switch isa {
    case .aarch64:
      self.init(isa: isa, wordCount: 34) { diagnostic[$0] }
    case .rv64:
      self.init(isa: isa, wordCount: 32) { index in
        index == 0 ? diagnostic[31] : diagnostic[index - 1]
      }
    case .x64:
      return nil
    }
  }

  /// Read one public word. Out-of-range access is absence because this value
  /// is consumed on crash and exception paths.
  public func word(at index: Int) -> UInt64? {
    guard index >= 0, index < wordCount else { return nil }
    return words[index]
  }
}

extension ExceptionMessage {
  /// Copy this diagnostic message's borrowed register payload into the public
  /// debugger vector where that projection is total. Nil means the snapshot is
  /// malformed for `isa` or, on x64, that the diagnostic layout is not the
  /// public user-register layout despite having the same word count.
  public func copyPublicCrashRegisters(isa: TaskISA) -> PublicCrashRegisterVector? {
    PublicCrashRegisterVector(projectingDiagnostic: isa, words: registers)
  }
}
