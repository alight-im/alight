import TarwinABI
import TarwinSyscall

/// The exact register/tail split of one call signature on one entry ISA.
/// Appendix A.3 puts the tail block pointer in the last argument register;
/// therefore a call whose arity is the register capacity still has no tail,
/// while one with capacity+1 words has capacity-1 direct words and one tail
/// word. These edges are part of the ABI, not implementation rounding.
public struct SyscallArgumentLayout {
  public let isa: CallISA
  public let wordCount: UInt32
  public let registerCapacity: UInt32
  public let directWordCount: UInt32
  public let tailWordCount: UInt32
  public let tailByteCount: UInt64
  public let tailPointerIndex: Int?

  public init(isa: CallISA, wordCount: UInt32) {
    self.isa = isa
    self.wordCount = wordCount
    let capacity = UInt32(isa.argumentCount)
    registerCapacity = capacity
    if wordCount > capacity {
      directWordCount = capacity - 1
      tailPointerIndex = Int(capacity) - 1
    } else {
      directWordCount = wordCount
      tailPointerIndex = nil
    }
    tailWordCount = wordCount - directWordCount
    tailByteCount = UInt64(tailWordCount) * 8
  }

  public var needsTailBlock: Bool { tailWordCount != 0 }

  /// The independent byte count must agree with Appendix A.3 exactly. This is
  /// a behavior check for the trap-side helper, not a restatement of one
  /// constant.
  public var matchesGeneratedTailByteCount: Bool {
    tailByteCount == syscallTailBytes(wordCount, registerCapacity)
  }
}

/// Why a tail block or user span is not admissible. The syscall result for
/// every failure here is InvalidArgument; the cases exist so conformance can
/// tell which edge was exercised.
public enum UserSpanRefusal: Equatable, Sendable {
  case misaligned
  case byteCountNotWholeWords
  case belowUserRange
  case startsAtOrAboveUserEnd
  case extendsBeyondUserEnd
  case emptyUserRange
}

public enum UserSpanAssessment: Equatable, Sendable {
  case valid
  case zeroLengthNoAccess
  case refused(UserSpanRefusal)
}

/// Validate an Appendix A.3 argument block. A tail is never zero length, is
/// always eight-byte aligned and lies wholly inside the caller's user range;
/// its end may equal the exclusive end of that range.
public func assessSyscallTailBlock(
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>
) -> UserSpanAssessment {
  guard byteCount != 0 else { return .zeroLengthNoAccess }
  guard byteCount & 7 == 0 else { return .refused(.byteCountNotWholeWords) }
  guard userRange.lowerBound < userRange.upperBound else { return .refused(.emptyUserRange) }
  guard address & 7 == 0 else { return .refused(.misaligned) }
  guard address >= userRange.lowerBound else { return .refused(.belowUserRange) }
  guard address < userRange.upperBound else { return .refused(.startsAtOrAboveUserEnd) }
  guard byteCount <= userRange.upperBound - address else {
    return .refused(.extendsBeyondUserEnd)
  }
  return .valid
}

/// Validate an arbitrary byte-granular user span. Unlike an argument block,
/// a zero-length buffer performs no access and is valid at every address
/// (Tarwin's existing user-buffer rule); a nonzero span is not aligned unless
/// its own contract says so.
public func assessUserByteSpan(
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>, alignment: UInt64 = 1
) -> UserSpanAssessment {
  guard byteCount != 0 else { return .zeroLengthNoAccess }
  guard alignment != 0, alignment & (alignment - 1) == 0 else {
    return .refused(.misaligned)
  }
  guard userRange.lowerBound < userRange.upperBound else { return .refused(.emptyUserRange) }
  guard address & (alignment - 1) == 0 else { return .refused(.misaligned) }
  guard address >= userRange.lowerBound else { return .refused(.belowUserRange) }
  guard address < userRange.upperBound else { return .refused(.startsAtOrAboveUserEnd) }
  guard byteCount <= userRange.upperBound - address else {
    return .refused(.extendsBeyondUserEnd)
  }
  return .valid
}

/// Gather-layout outcome before the provider runs. `complete` carries the
/// logical word count the handler may see; refusals carry the exact error to
/// pack and the number of direct words already known for observer evidence.
public enum ArgumentGatherPlan {
  case complete(layout: SyscallArgumentLayout)
  case scratchInsufficient(required: UInt32)
  case tailInvalid(UserSpanRefusal)
}

/// Plan argument gathering without touching user memory. This is the pure
/// decision point shared by the exact dispatcher and the conformance oracle:
/// no user copy is attempted when the scratch cannot hold every word or when
/// the tail span is malformed.
public func planArgumentGather(
  isa: CallISA, wordCount: UInt32, scratchWordCount: Int,
  tailAddress: UInt64, userRange: Range<UInt64>
) -> ArgumentGatherPlan {
  let layout = SyscallArgumentLayout(isa: isa, wordCount: wordCount)
  guard UInt64(wordCount) <= UInt64(scratchWordCount) else {
    return .scratchInsufficient(required: wordCount)
  }
  guard layout.needsTailBlock else { return .complete(layout: layout) }
  switch assessSyscallTailBlock(
    address: tailAddress, byteCount: layout.tailByteCount, userRange: userRange)
  {
  case .valid:
    return .complete(layout: layout)
  case .zeroLengthNoAccess:
    // A layout that needs a tail never has a zero byte count; reaching this
    // case is a malformed internal layout, not user input.
    return .scratchInsufficient(required: wordCount)
  case .refused(let refusal):
    return .tailInvalid(refusal)
  }
}
