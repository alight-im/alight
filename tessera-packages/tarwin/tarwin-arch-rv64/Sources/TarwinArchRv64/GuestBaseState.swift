/// Canonical integer and program transfer state of one stopped rv64 vCPU.
///
/// These are the architecture-specific halves of register sets zero and
/// one. The integer bank is X0 through X31, with X0 encoded as its
/// architectural hardwired zero rather than as writable machine storage. The
/// program state is `sepc` and the privileged flags word whose bit eight is
/// the VS/VU mode evidence used at entry. Neither unit owns exception
/// completion, the hypervisor system registers, vector state or interrupt
/// files: those have independent transfer contracts.
///
/// Integer bit patterns are architectural data except X0, which cannot
/// carry input. Program state is admission checked because instruction
/// alignment and privileged mode are properties of the execution state
/// itself. Malformed migration input is refused before a live vCPU object
/// is touched.

/// Word layout of the rv64 integer-register transfer set. Index zero is
/// architectural zero; X1 through X31 occupy their register numbers.
public enum RV64GuestIntegerStateLayout {
  public static let x0 = 0
  public static let ra = 1
  public static let sp = 2
  public static let gp = 3
  public static let tp = 4
  public static let t0 = 5
  public static let t1 = 6
  public static let t2 = 7
  public static let s0 = 8
  public static let s1 = 9
  public static let a0 = 10
  public static let a1 = 11
  public static let a2 = 12
  public static let a3 = 13
  public static let a4 = 14
  public static let a5 = 15
  public static let a6 = 16
  public static let a7 = 17
  public static let s2 = 18
  public static let s3 = 19
  public static let s4 = 20
  public static let s5 = 21
  public static let s6 = 22
  public static let s7 = 23
  public static let s8 = 24
  public static let s9 = 25
  public static let s10 = 26
  public static let s11 = 27
  public static let t3 = 28
  public static let t4 = 29
  public static let t5 = 30
  public static let t6 = 31
  public static let wordCount = 32
}

/// Word layout and constants of the rv64 program-state transfer set.
public enum RV64GuestProgramStateLayout {
  public static let sepc = 0
  public static let pstate = 1
  public static let wordCount = 2

  /// Bit eight is the flags word's VS-mode bit, the position of
  /// `sstatus.SPP`; clear is VU-mode. It is the only bit the base program
  /// transfer contract carries.
  public static let vsModeBit: UInt64 = 1 << 8
  /// The initial program state before a boot protocol installs one: zero
  /// in VS-mode. There is no architectural guest reset vector invented by
  /// the machine.
  public static let initialSepc: UInt64 = 0
  public static let initialPstate: UInt64 = vsModeBit
}

/// Whether one privileged-flags image is admitted. Only the VS/VU mode
/// evidence exists in this transfer contract; every other privileged status
/// bit belongs to the separately transferred system state.
@_semantics("tarwin.context.any")
public func rv64GuestProgramFlagsValid(_ pstate: UInt64) -> Bool {
  pstate & ~RV64GuestProgramStateLayout.vsModeBit == 0
}

/// Whether one `sepc`/flags pair is admitted. RISC-V instruction fetch
/// supports the compressed instruction extension in this guest contract, so
/// the program counter is halfword aligned. The mode flags remain exact.
@_semantics("tarwin.context.any")
public func rv64GuestProgramStateValid(sepc: UInt64, pstate: UInt64) -> Bool {
  sepc & 1 == 0 && rv64GuestProgramFlagsValid(pstate)
}

/// Exact integer-register transfer state of one stopped rv64 vCPU. X0 is
/// always zero; every other bit pattern is meaningful register data.
public struct RV64GuestIntegerState: Equatable, Sendable {
  /// Exact words in `RV64GuestIntegerStateLayout` order.
  public let words: InlineArray<32, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<RV64GuestIntegerStateLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// The initial zeroed integer bank.
  @_semantics("tarwin.context.any")
  public init() {
    words = InlineArray<32, UInt64>(repeating: 0)
  }

  /// Validate and copy one fixed-width architectural image. X0 input other
  /// than architectural zero is refused rather than silently discarded.
  @_semantics("tarwin.context.any")
  public init?(words candidate: InlineArray<32, UInt64>) {
    guard Self.valid(candidate) else { return nil }
    words = candidate
  }

  /// Validate one fixed-width value image.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: InlineArray<32, UInt64>) -> Bool {
    words[RV64GuestIntegerStateLayout.x0] == 0
  }

  /// Validate one transfer buffer. A correctly sized image must encode X0
  /// as zero; every other bit pattern is admitted register data.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    guard words.count == RV64GuestIntegerStateLayout.wordCount else { return false }
    let x0 = unsafe words[RV64GuestIntegerStateLayout.x0]
    return x0 == 0
  }

  /// Copy the canonical thirty-two words into caller-owned transfer
  /// storage. False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == RV64GuestIntegerStateLayout.wordCount else { return false }
    for index in 0..<RV64GuestIntegerStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}

/// Exact `sepc`/privileged-flags transfer state of one stopped rv64 vCPU.
public struct RV64GuestProgramState: Equatable, Sendable {
  /// Exact words in `RV64GuestProgramStateLayout` order.
  public let words: InlineArray<2, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    left.words[RV64GuestProgramStateLayout.sepc] == right.words[RV64GuestProgramStateLayout.sepc]
      && left.words[RV64GuestProgramStateLayout.pstate]
        == right.words[RV64GuestProgramStateLayout.pstate]
  }

  /// The initial program state: zero in VS-mode.
  @_semantics("tarwin.context.any")
  public init() {
    typealias L = RV64GuestProgramStateLayout
    var words = InlineArray<2, UInt64>(repeating: 0)
    words[L.sepc] = L.initialSepc
    words[L.pstate] = L.initialPstate
    self.words = words
  }

  /// Validate and copy one fixed-width candidate image.
  @_semantics("tarwin.context.any")
  public init?(words candidate: InlineArray<2, UInt64>) {
    guard Self.valid(candidate) else { return nil }
    words = candidate
  }

  /// Validate one two-word buffer in transfer order before any live vCPU
  /// object is entered.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    guard words.count == RV64GuestProgramStateLayout.wordCount else { return false }
    return rv64GuestProgramStateValid(
      sepc: unsafe words[RV64GuestProgramStateLayout.sepc],
      pstate: unsafe words[RV64GuestProgramStateLayout.pstate])
  }

  /// Validate the value form of the transfer format.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: InlineArray<2, UInt64>) -> Bool {
    rv64GuestProgramStateValid(
      sepc: words[RV64GuestProgramStateLayout.sepc],
      pstate: words[RV64GuestProgramStateLayout.pstate])
  }

  /// Copy the canonical two words into caller-owned transfer storage.
  /// False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == RV64GuestProgramStateLayout.wordCount else { return false }
    for index in 0..<RV64GuestProgramStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}

/// Export the stopped exception program counter and privileged-state word as
/// one validated two-word transfer image. False for wrong output storage or
/// machine state that is not admissible transfer state; nothing is written.
@_semantics("tarwin.context.any")
@unsafe public func exportRV64GuestProgramState(
  sepc: UInt64, pstate: UInt64,
  into output: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard output.count == RV64GuestProgramStateLayout.wordCount,
    rv64GuestProgramStateValid(sepc: sepc, pstate: pstate)
  else { return false }
  unsafe output[RV64GuestProgramStateLayout.sepc] = sepc
  unsafe output[RV64GuestProgramStateLayout.pstate] = pstate
  return true
}

/// Install one validated two-word program transfer image into the run
/// composition's scalar slots. Validation, input copying and disjointness all
/// precede the first write, so false changes neither slot.
@_semantics("tarwin.context.any")
@unsafe public func installRV64GuestProgramState(
  _ image: UnsafeBufferPointer<UInt64>,
  sepc: UnsafeMutablePointer<UInt64>, pstate: UnsafeMutablePointer<UInt64>
) -> Bool {
  typealias L = RV64GuestProgramStateLayout
  guard image.count == L.wordCount else { return false }
  var words = InlineArray<2, UInt64>(repeating: 0)
  for index in 0..<L.wordCount {
    words[index] = unsafe image[index]
  }
  guard RV64GuestProgramState.valid(words) else { return false }
  let rawImage = UnsafeRawBufferPointer(image)
  guard unsafe rv64GuestBaseWordDisjoint(UnsafePointer(sepc), rawImage),
    unsafe rv64GuestBaseWordDisjoint(UnsafePointer(pstate), rawImage),
    rv64GuestBaseSpansDisjoint(
      firstAddress: UInt64(UInt(bitPattern: sepc)), firstBytes: 8,
      secondAddress: UInt64(UInt(bitPattern: pstate)), secondBytes: 8)
  else { return false }
  unsafe sepc.pointee = words[L.sepc]
  unsafe pstate.pointee = words[L.pstate]
  return true
}

/// Whether two byte spans are disjoint. Empty spans do not overlap anything;
/// nonempty wrapping spans are malformed and therefore refuse overlap proof.
@_semantics("tarwin.context.any")
private func rv64GuestBaseSpansDisjoint(
  firstAddress: UInt64, firstBytes: Int,
  secondAddress: UInt64, secondBytes: Int
) -> Bool {
  guard firstBytes >= 0, secondBytes >= 0 else { return false }
  let first = firstAddress.addingReportingOverflow(UInt64(firstBytes))
  let second = secondAddress.addingReportingOverflow(UInt64(secondBytes))
  guard !first.overflow, !second.overflow else { return false }
  return first.partialValue <= secondAddress || second.partialValue <= firstAddress
}

/// Whether two byte buffers are disjoint. Buffers without storage cannot be
/// used for one exact transfer image, so they are not valid disjoint input.
@_semantics("tarwin.context.any")
private func rv64GuestBaseBuffersDisjoint(
  _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
) -> Bool {
  guard let firstBase = first.baseAddress, let secondBase = second.baseAddress
  else { return false }
  return rv64GuestBaseSpansDisjoint(
    firstAddress: UInt64(UInt(bitPattern: firstBase)), firstBytes: first.count,
    secondAddress: UInt64(UInt(bitPattern: secondBase)), secondBytes: second.count)
}

/// Whether one scalar word object is disjoint from one raw byte span. The
/// program slots must remain independent architectural storage throughout
/// restoration.
@_semantics("tarwin.context.any")
private func rv64GuestBaseWordDisjoint(
  _ word: UnsafePointer<UInt64>, _ span: UnsafeRawBufferPointer
) -> Bool {
  guard let spanBase = span.baseAddress else { return false }
  return rv64GuestBaseSpansDisjoint(
    firstAddress: UInt64(UInt(bitPattern: word)), firstBytes: 8,
    secondAddress: UInt64(UInt(bitPattern: spanBase)), secondBytes: span.count)
}

/// Export the integer state of a stopped vCPU from the run composition's
/// contiguous X0-through-X31 machine storage. The machine storage of X0 is
/// not architectural state and is deliberately not read: the transfer image
/// always encodes hardwired zero. False leaves `output` untouched.
// Invariant: Shape and disjointness are proved before the first write, and
// every mutable input word is copied into fixed local storage before
// publication. The caller owns both storage objects exclusively.
@_semantics("tarwin.context.any")
@unsafe public func exportRV64GuestIntegerState(
  _ bank: UnsafeBufferPointer<UInt64>,
  into output: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  typealias L = RV64GuestIntegerStateLayout
  guard bank.count == L.wordCount, output.count == L.wordCount,
    unsafe rv64GuestBaseBuffersDisjoint(
      UnsafeRawBufferPointer(bank), UnsafeRawBufferPointer(output))
  else { return false }
  var words = InlineArray<32, UInt64>(repeating: 0)
  for index in 1..<L.wordCount {
    words[index] = unsafe bank[index]
  }
  for index in 0..<L.wordCount {
    unsafe output[index] = words[index]
  }
  return true
}

/// Install one integer transfer image into contiguous X0-through-X31 run
/// storage. X0 input must be zero and is never written; it is hardwired
/// architectural state rather than a mutable machine slot. Validation and
/// the complete input copy precede the first write, so refusal leaves the
/// bank untouched.
@_semantics("tarwin.context.any")
@unsafe public func installRV64GuestIntegerState(
  _ image: UnsafeBufferPointer<UInt64>,
  into bank: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  typealias L = RV64GuestIntegerStateLayout
  guard image.count == L.wordCount, bank.count == L.wordCount,
    unsafe rv64GuestBaseBuffersDisjoint(
      UnsafeRawBufferPointer(image), UnsafeRawBufferPointer(bank))
  else { return false }
  guard unsafe image[L.x0] == 0 else { return false }
  var words = InlineArray<32, UInt64>(repeating: 0)
  for index in 1..<L.wordCount {
    words[index] = unsafe image[index]
  }
  for index in 1..<L.wordCount {
    unsafe bank[index] = words[index]
  }
  return true
}
