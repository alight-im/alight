/// Canonical integer and program transfer state of one stopped x64 vCPU.
///
/// These are the architecture-specific halves of register sets zero and
/// one. The integer bank is the sixteen general-purpose registers in
/// architectural ModRM order; the program state is RIP and RFLAGS. Neither
/// unit owns the completion datum of a stopped exit, the system registers,
/// the local APIC or the vector image: those have independent transfer
/// contracts and different machine evidence. This file owns the exact base
/// execution shape, including the entry-stub spill order used by both SVM
/// and VMX when architectural register values move between the run path and
/// migration storage.
///
/// Integer register bit patterns are architectural data and are never
/// normalized. Program flags are different: entering with a reserved bit,
/// with the always-one bit clear, or in virtual-8086 mode would manufacture
/// an execution state this guest contract does not offer, so the admission
/// proof is exact before a live vCPU object is touched.

/// Word layout of the x64 integer-register transfer set. The order is the
/// architectural ModRM register order, not the order in which the entry
/// stub spills registers around VMRUN or VM entry.
public enum X64GuestIntegerStateLayout {
  public static let rax = 0
  public static let rcx = 1
  public static let rdx = 2
  public static let rbx = 3
  public static let rsp = 4
  public static let rbp = 5
  public static let rsi = 6
  public static let rdi = 7
  public static let r8 = 8
  public static let r9 = 9
  public static let r10 = 10
  public static let r11 = 11
  public static let r12 = 12
  public static let r13 = 13
  public static let r14 = 14
  public static let r15 = 15
  public static let wordCount = 16

  /// Count of the entry stub's spill slots. Their exact order is RBX, RCX,
  /// RDX, RSI, RDI, RBP and R8 through R15. RAX and RSP live in hardware or
  /// private shadow slots rather than in this block.
  public static let spillCount = 14
  public static let spillRbx = 0
  public static let spillRcx = 1
  public static let spillRdx = 2
  public static let spillRsi = 3
  public static let spillRdi = 4
  public static let spillRbp = 5
  public static let spillR8 = 6

  /// The architectural INIT value of RDX in Tarwin's x64 guest contract:
  /// the reset processor model signature exposed by both run compositions.
  public static let resetRdx: UInt64 = 0x600
}

/// Word layout and constants of the x64 program-state transfer set.
public enum X64GuestProgramStateLayout {
  public static let rip = 0
  public static let rflags = 1
  public static let wordCount = 2

  /// The INIT program position, F000:FFF0 in the reset real-mode image, and
  /// the always-one RFLAGS bit as the only set flag.
  public static let resetRip: UInt64 = 0xfff0
  public static let resetRflags: UInt64 = 2

  /// RFLAGS bits this guest contract may preserve. The arithmetic flags,
  /// interrupt and trap controls, IOPL, nested-task, resume, virtual
  /// interrupt flags, access control and identifier are architectural. Bit
  /// seventeen (virtual-8086 mode) is deliberately absent because the guest
  /// contract does not offer that mode, as are bits three, five, fifteen and
  /// twenty-two upward.
  public static let admittedRflags: UInt64 = 0x003d_7fd7
  public static let alwaysOneRflag: UInt64 = 2
}

/// Whether one RFLAGS image is an execution state this x64 guest may be
/// entered with. Bit one reads as one; reserved bits and virtual-8086 mode
/// are refused rather than silently repaired.
@_semantics("tarwin.context.any")
public func x64GuestProgramFlagsValid(_ flags: UInt64) -> Bool {
  typealias L = X64GuestProgramStateLayout
  return flags & ~L.admittedRflags == 0 && flags & L.alwaysOneRflag != 0
}

/// Whether one program-state pair is admitted. RIP is intentionally not
/// canonicalized here: the architecture contract treats it as exact entry
/// state in the mode established by the separately transferred system state,
/// and a bad guest fetch is guest execution evidence rather than hypervisor
/// privilege state. RFLAGS alone has a mode-independent admission shape.
@_semantics("tarwin.context.any")
public func x64GuestProgramStateValid(rip: UInt64, rflags: UInt64) -> Bool {
  _ = rip
  return x64GuestProgramFlagsValid(rflags)
}

/// Exact integer-register transfer state of one stopped x64 vCPU.
///
/// Every 64-bit pattern is meaningful register data, so fixed-width copying
/// is the complete structural proof. The value is immutable after capture:
/// mutation belongs to the serialized vCPU lane, not to migration storage.
public struct X64GuestIntegerState: Equatable, Sendable {
  /// Exact words in `X64GuestIntegerStateLayout` order.
  public let words: InlineArray<16, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<X64GuestIntegerStateLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  /// The architectural INIT state: all integer registers zero except the
  /// reset processor-model signature in RDX.
  @_semantics("tarwin.context.any")
  public init() {
    var words = InlineArray<16, UInt64>(repeating: 0)
    words[X64GuestIntegerStateLayout.rdx] = X64GuestIntegerStateLayout.resetRdx
    self.words = words
  }

  /// Copy one fixed-width architectural image. There is no bit-pattern
  /// admission rule: integer register contents are exact data.
  @_semantics("tarwin.context.any")
  public init(words candidate: InlineArray<16, UInt64>) {
    words = candidate
  }

  /// Validate the only malformed dimension of a transfer buffer: its word
  /// count. Every bit pattern inside a correctly sized bank is admitted.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    words.count == X64GuestIntegerStateLayout.wordCount
  }

  /// Copy the canonical sixteen words into caller-owned transfer storage.
  /// False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == X64GuestIntegerStateLayout.wordCount else { return false }
    for index in 0..<X64GuestIntegerStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}

/// Exact RIP/RFLAGS transfer state of one stopped x64 vCPU.
public struct X64GuestProgramState: Equatable, Sendable {
  /// Exact words in `X64GuestProgramStateLayout` order.
  public let words: InlineArray<2, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    left.words[X64GuestProgramStateLayout.rip] == right.words[X64GuestProgramStateLayout.rip]
      && left.words[X64GuestProgramStateLayout.rflags]
        == right.words[X64GuestProgramStateLayout.rflags]
  }

  /// The architectural INIT program state: RIP is the reset offset within
  /// the F000 code segment and RFLAGS contains exactly its always-one bit.
  @_semantics("tarwin.context.any")
  public init() {
    typealias L = X64GuestProgramStateLayout
    var words = InlineArray<2, UInt64>(repeating: 0)
    words[L.rip] = L.resetRip
    words[L.rflags] = L.resetRflags
    self.words = words
  }

  /// Validate and copy one fixed-width candidate image.
  @_semantics("tarwin.context.any")
  public init?(words candidate: InlineArray<2, UInt64>) {
    guard Self.valid(candidate) else { return nil }
    words = candidate
  }

  /// Validate one two-word buffer in transfer order before any live vCPU
  /// object is entered. Wrong counts and malformed RFLAGS are refused
  /// together; RIP remains exact architectural state.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    guard words.count == X64GuestProgramStateLayout.wordCount else { return false }
    return x64GuestProgramStateValid(
      rip: unsafe words[X64GuestProgramStateLayout.rip],
      rflags: unsafe words[X64GuestProgramStateLayout.rflags])
  }

  /// Validate the value form of the transfer format.
  @_semantics("tarwin.context.any")
  public static func valid(_ words: InlineArray<2, UInt64>) -> Bool {
    x64GuestProgramStateValid(
      rip: words[X64GuestProgramStateLayout.rip],
      rflags: words[X64GuestProgramStateLayout.rflags])
  }

  /// Copy the canonical two words into caller-owned transfer storage.
  /// False for the wrong count; nothing is written in that case.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func copyWords(into output: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard output.count == X64GuestProgramStateLayout.wordCount else { return false }
    for index in 0..<X64GuestProgramStateLayout.wordCount {
      unsafe output[index] = words[index]
    }
    return true
  }
}

/// Export the stopped program counter and flags as one validated two-word
/// transfer image. False for wrong output storage or machine state that is
/// not admissible transfer state; nothing is written in either case.
@_semantics("tarwin.context.any")
@unsafe public func exportX64GuestProgramState(
  rip: UInt64, rflags: UInt64,
  into output: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard output.count == X64GuestProgramStateLayout.wordCount,
    x64GuestProgramStateValid(rip: rip, rflags: rflags)
  else { return false }
  unsafe output[X64GuestProgramStateLayout.rip] = rip
  unsafe output[X64GuestProgramStateLayout.rflags] = rflags
  return true
}

/// Install one validated two-word program transfer image into the run
/// composition's scalar slots. Validation, input copying and disjointness all
/// precede the first write, so false changes neither slot. Adjacent slots are
/// valid composition storage; overlapping slots are not.
@_semantics("tarwin.context.any")
@unsafe public func installX64GuestProgramState(
  _ image: UnsafeBufferPointer<UInt64>,
  rip: UnsafeMutablePointer<UInt64>, rflags: UnsafeMutablePointer<UInt64>
) -> Bool {
  typealias L = X64GuestProgramStateLayout
  guard image.count == L.wordCount else { return false }
  var words = InlineArray<2, UInt64>(repeating: 0)
  for index in 0..<L.wordCount {
    words[index] = unsafe image[index]
  }
  guard X64GuestProgramState.valid(words) else { return false }
  let rawImage = UnsafeRawBufferPointer(image)
  guard unsafe x64GuestBaseWordDisjoint(UnsafePointer(rip), rawImage),
    unsafe x64GuestBaseWordDisjoint(UnsafePointer(rflags), rawImage),
    x64GuestBaseSpansDisjoint(
      firstAddress: UInt64(UInt(bitPattern: rip)), firstBytes: 8,
      secondAddress: UInt64(UInt(bitPattern: rflags)), secondBytes: 8)
  else { return false }
  unsafe rip.pointee = words[L.rip]
  unsafe rflags.pointee = words[L.rflags]
  return true
}

/// Whether two byte spans are disjoint. Empty spans do not overlap anything;
/// nonempty wrapping spans are malformed and therefore refuse overlap proof.
@_semantics("tarwin.context.any")
private func x64GuestBaseSpansDisjoint(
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
private func x64GuestBaseBuffersDisjoint(
  _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
) -> Bool {
  guard let firstBase = first.baseAddress, let secondBase = second.baseAddress
  else { return false }
  return x64GuestBaseSpansDisjoint(
    firstAddress: UInt64(UInt(bitPattern: firstBase)), firstBytes: first.count,
    secondAddress: UInt64(UInt(bitPattern: secondBase)), secondBytes: second.count)
}

/// Whether one word object and one raw byte span are disjoint. A scalar
/// register slot aliasing migration storage or another destination object
/// would make capture or restoration destroy the value it must preserve.
@_semantics("tarwin.context.any")
private func x64GuestBaseWordDisjoint(
  _ word: UnsafePointer<UInt64>, _ span: UnsafeRawBufferPointer
) -> Bool {
  guard let spanBase = span.baseAddress else { return false }
  return x64GuestBaseSpansDisjoint(
    firstAddress: UInt64(UInt(bitPattern: word)), firstBytes: 8,
    secondAddress: UInt64(UInt(bitPattern: spanBase)), secondBytes: span.count)
}

// Invariant: The count and disjointness proof happens before the first
// write. Source words are copied into fixed local storage first, so even a
// caller mistake about pointer provenance cannot produce a half-converted
// image. The caller owns the spill block and destination exclusively.
@_semantics("tarwin.context.any")
private func x64GuestIntegerCopySpills(
  spills: UnsafeBufferPointer<UInt64>, rax: UInt64, rsp: UInt64
) -> InlineArray<16, UInt64> {
  typealias L = X64GuestIntegerStateLayout
  var words = InlineArray<16, UInt64>(repeating: 0)
  words[L.rax] = rax
  words[L.rsp] = rsp
  words[L.rbx] = unsafe spills[L.spillRbx]
  words[L.rcx] = unsafe spills[L.spillRcx]
  words[L.rdx] = unsafe spills[L.spillRdx]
  words[L.rsi] = unsafe spills[L.spillRsi]
  words[L.rdi] = unsafe spills[L.spillRdi]
  words[L.rbp] = unsafe spills[L.spillRbp]
  for index in L.r8...L.r15 {
    words[index] = unsafe spills[index - 2]
  }
  return words
}

/// Export the integer state held in the run compositions' exact private
/// bank: RAX, the fourteen entry-stub spill words in their hardware order,
/// then RSP. The transfer output remains architectural ModRM order. False
/// leaves `output` untouched.
@_semantics("tarwin.context.any")
@unsafe public func exportX64GuestIntegerBank(
  _ bank: UnsafeBufferPointer<UInt64>,
  into output: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard bank.count == X64GuestIntegerStateLayout.wordCount,
    output.count == X64GuestIntegerStateLayout.wordCount,
    unsafe x64GuestBaseBuffersDisjoint(
      UnsafeRawBufferPointer(bank), UnsafeRawBufferPointer(output))
  else { return false }
  typealias L = X64GuestIntegerStateLayout
  var storage = InlineArray<16, UInt64>(repeating: 0)
  for index in 0..<L.wordCount {
    storage[index] = unsafe bank[index]
  }
  unsafe output[L.rax] = storage[0]
  unsafe output[L.rsp] = storage[L.wordCount - 1]
  unsafe output[L.rbx] = storage[1]
  unsafe output[L.rcx] = storage[2]
  unsafe output[L.rdx] = storage[3]
  unsafe output[L.rsi] = storage[4]
  unsafe output[L.rdi] = storage[5]
  unsafe output[L.rbp] = storage[6]
  for index in L.r8...L.r15 {
    unsafe output[index] = storage[index - 1]
  }
  return true
}

/// Install one architectural ModRM integer transfer image into the run
/// compositions' exact private bank. Validation and the complete input copy
/// precede the first write, so refusal never leaves a half-updated bank.
@_semantics("tarwin.context.any")
@unsafe public func installX64GuestIntegerBank(
  _ image: UnsafeBufferPointer<UInt64>,
  into bank: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard image.count == X64GuestIntegerStateLayout.wordCount,
    bank.count == X64GuestIntegerStateLayout.wordCount,
    unsafe x64GuestBaseBuffersDisjoint(
      UnsafeRawBufferPointer(image), UnsafeRawBufferPointer(bank))
  else { return false }
  typealias L = X64GuestIntegerStateLayout
  var storage = InlineArray<16, UInt64>(repeating: 0)
  for index in 0..<L.wordCount {
    storage[index] = unsafe image[index]
  }
  unsafe bank[0] = storage[L.rax]
  unsafe bank[L.wordCount - 1] = storage[L.rsp]
  unsafe bank[1] = storage[L.rbx]
  unsafe bank[2] = storage[L.rcx]
  unsafe bank[3] = storage[L.rdx]
  unsafe bank[4] = storage[L.rsi]
  unsafe bank[5] = storage[L.rdi]
  unsafe bank[6] = storage[L.rbp]
  for index in L.r8...L.r15 {
    unsafe bank[index - 1] = storage[index]
  }
  return true
}

/// Export the integer state of a stopped vCPU from the run path's storage
/// shape into architectural ModRM transfer order. `spills` is the exact
/// entry-stub block whose order is RBX, RCX, RDX, RSI, RDI, RBP and R8
/// through R15; RAX and RSP are the composition's separate shadow values.
/// False leaves `output` untouched.
@_semantics("tarwin.context.any")
@unsafe public func exportX64GuestIntegerState(
  spills: UnsafeBufferPointer<UInt64>, rax: UInt64, rsp: UInt64,
  into output: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard spills.count == X64GuestIntegerStateLayout.spillCount,
    output.count == X64GuestIntegerStateLayout.wordCount,
    unsafe x64GuestBaseBuffersDisjoint(
      UnsafeRawBufferPointer(spills), UnsafeRawBufferPointer(output))
  else { return false }
  let words = unsafe x64GuestIntegerCopySpills(spills: spills, rax: rax, rsp: rsp)
  for index in 0..<X64GuestIntegerStateLayout.wordCount {
    unsafe output[index] = words[index]
  }
  return true
}

/// Install one integer transfer image into the run path's exact storage
/// shape. All writes follow complete shape and disjointness validation, so
/// malformed or aliased composition input cannot leave a half-updated vCPU
/// lane. False changes neither the spill block nor the scalar slots.
@_semantics("tarwin.context.any")
@unsafe public func installX64GuestIntegerState(
  _ image: UnsafeBufferPointer<UInt64>,
  into spills: UnsafeMutableBufferPointer<UInt64>,
  rax: UnsafeMutablePointer<UInt64>, rsp: UnsafeMutablePointer<UInt64>
) -> Bool {
  guard image.count == X64GuestIntegerStateLayout.wordCount,
    spills.count == X64GuestIntegerStateLayout.spillCount
  else { return false }
  let rawImage = UnsafeRawBufferPointer(image)
  let rawSpills = UnsafeRawBufferPointer(spills)
  guard unsafe x64GuestBaseBuffersDisjoint(rawImage, rawSpills),
    unsafe x64GuestBaseWordDisjoint(UnsafePointer(rax), rawImage),
    unsafe x64GuestBaseWordDisjoint(UnsafePointer(rsp), rawImage),
    unsafe x64GuestBaseWordDisjoint(UnsafePointer(rax), rawSpills),
    unsafe x64GuestBaseWordDisjoint(UnsafePointer(rsp), rawSpills),
    x64GuestBaseSpansDisjoint(
      firstAddress: UInt64(UInt(bitPattern: rax)), firstBytes: 8,
      secondAddress: UInt64(UInt(bitPattern: rsp)), secondBytes: 8)
  else { return false }

  typealias L = X64GuestIntegerStateLayout
  var words = InlineArray<16, UInt64>(repeating: 0)
  for index in 0..<L.wordCount {
    words[index] = unsafe image[index]
  }
  unsafe rax.pointee = words[L.rax]
  unsafe rsp.pointee = words[L.rsp]
  unsafe spills[L.spillRbx] = words[L.rbx]
  unsafe spills[L.spillRcx] = words[L.rcx]
  unsafe spills[L.spillRdx] = words[L.rdx]
  unsafe spills[L.spillRsi] = words[L.rsi]
  unsafe spills[L.spillRdi] = words[L.rdi]
  unsafe spills[L.spillRbp] = words[L.rbp]
  for index in L.r8...L.r15 {
    unsafe spills[index - 2] = words[index]
  }
  return true
}
