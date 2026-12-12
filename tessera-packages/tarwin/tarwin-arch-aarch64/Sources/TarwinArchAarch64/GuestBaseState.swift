/// Canonical integer and program transfer state of one stopped aarch64
/// vCPU.
///
/// These are the architecture-specific halves of register sets zero and
/// one. The integer bank is X0 through X30 followed by SP_EL1; the program
/// state is ELR_EL2 and SPSR_EL2. Neither unit owns exception completion,
/// EL1 system state, vector state or the virtual GIC: those have separate
/// transfer contracts and machine evidence. This file owns the fixed base
/// execution shape and the all-or-nothing conversion between that shape and
/// the run composition's split private storage.
///
/// Integer register bit patterns are architectural data and are never
/// normalized. Program state is different: AArch64 instructions are
/// four-byte aligned, only EL0t and the two EL1 execution states are guest
/// states, and reserved or illegal SPSR bits cannot be entered. Malformed
/// migration input is therefore refused before a live vCPU object is
/// touched.

/// Word layout of the aarch64 integer-register transfer set.
public enum ArmGuestIntegerStateLayout {
  /// Index of X0. X1 through X30 follow contiguously.
  public static let x0 = 0
  public static let x30 = 30
  /// SP_EL1 is banked separately from X0 through X30 in the architectural
  /// machine and remains a separate word rather than X31.
  public static let spEL1 = 31
  public static let wordCount = 32
  /// Count of the run composition's contiguous X0-through-X30 storage.
  public static let generalCount = 31
}

/// Word layout and constants of the aarch64 program-state transfer set.
public enum ArmGuestProgramStateLayout {
  public static let elr = 0
  public static let spsr = 1
  public static let wordCount = 2

  /// The initial guest program state used before a boot protocol installs
  /// one: address zero in EL1h with all four DAIF exception masks set.
  public static let initialELR: UInt64 = 0
  public static let initialSPSR: UInt64 = 0x5 | 0x3c0

  /// SPSR bits a guest may carry: NZCV, TCO, DIT, UAO, PAN, SS, SSBS,
  /// BTYPE, DAIF and the mode field. IL and every reserved bit are outside
  /// the contract. The mode field is further constrained by admission.
  public static let admittedSPSR: UInt64 = 0xf000_0000 | 0x03e0_0000
    | 1 << 12 | 3 << 10 | 0xf << 6 | 0x1f
}

/// Whether one SPSR_EL2 image selects a guest execution state and carries
/// no reserved or illegal bits. EL0t, EL1t and EL1h are the only modes a
/// vCPU of this contract may enter; EL2 and EL3 are the hypervisor's own
/// privilege and are never migration state.
@_semantics("tarwin.context.any")
public func armGuestProgramFlagsValid(_ spsr: UInt64) -> Bool {
  let mode = spsr & 0x1f
  return spsr & ~ArmGuestProgramStateLayout.admittedSPSR == 0
    && (mode == 0 || mode == 4 || mode == 5)
}

/// Whether one ELR/SPSR pair is admitted. AArch64 instruction fetches are
/// four-byte aligned even when the effective exception level uses AArch64
/// branches to byte-granular register values; a misaligned return address is
/// not a state the entry path accepts as guest program state.
@_semantics("tarwin.context.any")
public func armGuestProgramStateValid(elr: UInt64, spsr: UInt64) -> Bool {
  elr & 3 == 0 && armGuestProgramFlagsValid(spsr)
}

/// Exact integer-register transfer state of one stopped aarch64 vCPU.
/// Every 64-bit pattern is meaningful register data; fixed width is the
/// complete structural proof.
public struct ArmGuestIntegerState: Equatable, Sendable {
  /// Exact words in `ArmGuestIntegerStateLayout` order.
  public let words: InlineArray<32, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<ArmGuestIntegerStateLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// The initial zeroed integer bank. There is no architectural aarch64
  /// reset vector or nonzero integer reset value in this guest contract;
  /// boot protocol state is installed explicitly through the program set.
  @_semantics("tarwin.context.any")
  public init() {
    words = InlineArray<32, UInt64>(repeating: 0)
  }

  /// Copy one fixed-width architectural image.
  @_semantics("tarwin.context.any")
  public init(words candidate: InlineArray<32, UInt64>) {
    words = candidate
  }

  /// Validate the only malformed dimension of a transfer buffer: its word
  /// count. Every bit pattern inside a correctly sized bank is admitted.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    words.count == ArmGuestIntegerStateLayout.wordCount
  }

  /// Copy the canonical thirty-two words into caller-owned transfer
  /// storage. False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == ArmGuestIntegerStateLayout.wordCount else { return false }
    for index in 0..<ArmGuestIntegerStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}

/// Exact ELR/SPSR transfer state of one stopped aarch64 vCPU.
public struct ArmGuestProgramState: Equatable, Sendable {
  /// Exact words in `ArmGuestProgramStateLayout` order.
  public let words: InlineArray<2, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    left.words[ArmGuestProgramStateLayout.elr] == right.words[ArmGuestProgramStateLayout.elr]
      && left.words[ArmGuestProgramStateLayout.spsr]
        == right.words[ArmGuestProgramStateLayout.spsr]
  }

  /// The initial EL1h program state at zero with DAIF exceptions masked.
  @_semantics("tarwin.context.any")
  public init() {
    typealias L = ArmGuestProgramStateLayout
    var words = InlineArray<2, UInt64>(repeating: 0)
    words[L.elr] = L.initialELR
    words[L.spsr] = L.initialSPSR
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
    guard words.count == ArmGuestProgramStateLayout.wordCount else { return false }
    return armGuestProgramStateValid(
      elr: unsafe words[ArmGuestProgramStateLayout.elr],
      spsr: unsafe words[ArmGuestProgramStateLayout.spsr])
  }

  /// Validate the value form of the transfer format.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: InlineArray<2, UInt64>) -> Bool {
    armGuestProgramStateValid(
      elr: words[ArmGuestProgramStateLayout.elr],
      spsr: words[ArmGuestProgramStateLayout.spsr])
  }

  /// Copy the canonical two words into caller-owned transfer storage.
  /// False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == ArmGuestProgramStateLayout.wordCount else { return false }
    for index in 0..<ArmGuestProgramStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}

/// Export the stopped exception-link and saved-program-status words as one
/// validated two-word transfer image. False for wrong output storage or
/// machine state that is not admissible transfer state; nothing is written.
@_semantics("tarwin.context.any")
@unsafe public func exportArmGuestProgramState(
  elr: UInt64, spsr: UInt64,
  into output: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard output.count == ArmGuestProgramStateLayout.wordCount,
    armGuestProgramStateValid(elr: elr, spsr: spsr)
  else { return false }
  unsafe output[ArmGuestProgramStateLayout.elr] = elr
  unsafe output[ArmGuestProgramStateLayout.spsr] = spsr
  return true
}

/// Install one validated two-word program transfer image into the run
/// composition's scalar slots. Validation, input copying and disjointness all
/// precede the first write, so false changes neither slot. Adjacent slots are
/// valid composition storage; overlapping slots are not.
@_semantics("tarwin.context.any")
@unsafe public func installArmGuestProgramState(
  _ image: UnsafeBufferPointer<UInt64>,
  elr: UnsafeMutablePointer<UInt64>, spsr: UnsafeMutablePointer<UInt64>
) -> Bool {
  typealias L = ArmGuestProgramStateLayout
  guard image.count == L.wordCount else { return false }
  var words = InlineArray<2, UInt64>(repeating: 0)
  for index in 0..<L.wordCount {
    words[index] = unsafe image[index]
  }
  guard ArmGuestProgramState.valid(words) else { return false }
  let rawImage = UnsafeRawBufferPointer(image)
  guard unsafe armGuestBaseWordDisjoint(UnsafePointer(elr), rawImage),
    unsafe armGuestBaseWordDisjoint(UnsafePointer(spsr), rawImage),
    armGuestBaseSpansDisjoint(
      firstAddress: UInt64(UInt(bitPattern: elr)), firstBytes: 8,
      secondAddress: UInt64(UInt(bitPattern: spsr)), secondBytes: 8)
  else { return false }
  unsafe elr.pointee = words[L.elr]
  unsafe spsr.pointee = words[L.spsr]
  return true
}

/// Whether two byte spans are disjoint. Empty spans do not overlap anything;
/// nonempty wrapping spans are malformed and therefore refuse overlap proof.
@_semantics("tarwin.context.any")
private func armGuestBaseSpansDisjoint(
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
private func armGuestBaseBuffersDisjoint(
  _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
) -> Bool {
  guard let firstBase = first.baseAddress, let secondBase = second.baseAddress
  else { return false }
  return armGuestBaseSpansDisjoint(
    firstAddress: UInt64(UInt(bitPattern: firstBase)), firstBytes: first.count,
    secondAddress: UInt64(UInt(bitPattern: secondBase)), secondBytes: second.count)
}

/// Whether one word object and one raw byte span are disjoint. The split
/// run-path slots must remain independent architectural storage throughout
/// capture and restoration.
@_semantics("tarwin.context.any")
private func armGuestBaseWordDisjoint(
  _ word: UnsafePointer<UInt64>, _ span: UnsafeRawBufferPointer
) -> Bool {
  guard let spanBase = span.baseAddress else { return false }
  return armGuestBaseSpansDisjoint(
    firstAddress: UInt64(UInt(bitPattern: word)), firstBytes: 8,
    secondAddress: UInt64(UInt(bitPattern: spanBase)), secondBytes: span.count)
}

/// Export the integer state of a stopped vCPU from the run composition's
/// split storage: thirty-one contiguous X0-through-X30 words plus the
/// separate SP_EL1 word. The output is the canonical thirty-two-word bank.
/// False leaves `output` untouched.
// Invariant: The shape and disjointness proof happens before the first
// write. Every source word is copied into fixed local storage before
// publication. The caller owns all three storage objects exclusively.
@_semantics("tarwin.context.any")
@unsafe public func exportArmGuestIntegerState(
  x0Through30: UnsafeBufferPointer<UInt64>, spEL1: UInt64,
  into output: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  typealias L = ArmGuestIntegerStateLayout
  guard x0Through30.count == L.generalCount, output.count == L.wordCount,
    unsafe armGuestBaseBuffersDisjoint(
      UnsafeRawBufferPointer(x0Through30), UnsafeRawBufferPointer(output))
  else { return false }
  var words = InlineArray<32, UInt64>(repeating: 0)
  for index in 0..<L.generalCount {
    words[index] = unsafe x0Through30[index]
  }
  words[L.spEL1] = spEL1
  for index in 0..<L.wordCount {
    unsafe output[index] = words[index]
  }
  return true
}

/// Install one integer transfer image into the run composition's split
/// storage. Validation and the complete input copy precede the first write;
/// false changes neither the general-register block nor SP_EL1.
@_semantics("tarwin.context.any")
@unsafe public func installArmGuestIntegerState(
  _ image: UnsafeBufferPointer<UInt64>,
  intoX0Through30 x0Through30: UnsafeMutableBufferPointer<UInt64>,
  spEL1: UnsafeMutablePointer<UInt64>
) -> Bool {
  typealias L = ArmGuestIntegerStateLayout
  guard image.count == L.wordCount, x0Through30.count == L.generalCount
  else { return false }
  let rawImage = UnsafeRawBufferPointer(image)
  let rawGeneral = UnsafeRawBufferPointer(x0Through30)
  guard unsafe armGuestBaseBuffersDisjoint(rawImage, rawGeneral),
    unsafe armGuestBaseWordDisjoint(UnsafePointer(spEL1), rawImage),
    unsafe armGuestBaseWordDisjoint(UnsafePointer(spEL1), rawGeneral)
  else { return false }

  var words = InlineArray<32, UInt64>(repeating: 0)
  for index in 0..<L.wordCount {
    words[index] = unsafe image[index]
  }
  for index in 0..<L.generalCount {
    unsafe x0Through30[index] = words[index]
  }
  unsafe spEL1.pointee = words[L.spEL1]
  return true
}
