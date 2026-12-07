/// Why frame-pointer unwinding stopped. Apart from `captureNotAttempted`,
/// every terminator other than `zeroFramePointer` is exact evidence about the
/// bounded or malformed chain; it is not an exception-delivery failure. A
/// faulting thread must still be reported with the frames that were proved
/// before the terminator.
public enum FrameBacktraceTermination: UInt8, Equatable, Sendable {
  // Existing raw values are stable execution evidence. New terminators are
  // appended rather than renumbering the capture outcomes already defined.
  /// The chain reached the architectural empty-frame sentinel.
  case zeroFramePointer
  /// The caller-pinned output storage was full before the chain ended.
  case outputFull
  /// A synchronous exception always has a nonzero interrupted program counter.
  case invalidProgramCounter
  /// The frame pointer does not satisfy the ISA's frame-record alignment.
  case misalignedFramePointer
  /// The frame record's own address arithmetic overflowed the address space.
  case malformedFramePointer
  /// The memory owner could not read the whole frame record without faulting.
  case unreadableFrame
  /// A frame record carried a zero return address or a non-increasing caller
  /// frame pointer, neither of which can be a valid downward-stack chain edge.
  case invalidFrameChain
  /// No unwind was attempted because execution evidence was rejected before
  /// memory-owner reads were valid to perform.
  case captureNotAttempted
}

/// Result of one bounded unwind. `frameCount` is the exact prefix written to
/// the caller's output storage, including the interrupted program counter.
public struct FrameBacktraceCapture: Equatable, Sendable {
  public let frameCount: Int
  public let termination: FrameBacktraceTermination

  public init(frameCount: Int, termination: FrameBacktraceTermination) {
    self.frameCount = frameCount
    self.termination = termination
  }

  /// Whether the whole frame chain was represented. Truncation and malformed
  /// chain evidence are distinct so a complete-looking prefix is never silent.
  public var complete: Bool { termination == .zeroFramePointer }
}

/// Architecture-aware frame-pointer unwinding for synchronous exception
/// messages. The kernel never dereferences user memory directly here: the
/// memory owner supplies `readWord`, which must be the fault-safe exact word
/// read for the faulting process and return nil when any part of the word is
/// unreadable. This type performs only chain geometry, validation and fixed
/// output publication; it allocates nothing and has no recursion.
public enum FramePointerBacktrace {
  private static func frameAlignment(for isa: TaskISA) -> UInt64 {
    switch isa {
    case .x64: 8
    case .aarch64, .rv64: 16
    }
  }

  private static func frameRecord(
    at framePointer: UInt64, isa: TaskISA
  ) -> (previousFrame: UInt64, returnAddress: UInt64)? {
    switch isa {
    case .aarch64, .x64:
      // The AAPCS64 and x64 frame records are adjacent at the frame pointer:
      // [caller fp][return address].
      guard framePointer <= UInt64.max - 8 else { return nil }
      return (framePointer, framePointer + 8)
    case .rv64:
      // The RISC-V ABI places the saved caller fp and ra below the frame
      // pointer: [caller fp at fp-16][return address at fp-8].
      guard framePointer >= 16 else { return nil }
      return (framePointer - 16, framePointer - 8)
    }
  }

  /// Capture at most `output.count` program counters. Element zero is the
  /// interrupted PC supplied by the trap frame; later elements are return
  /// addresses proved by walking frame records in strictly increasing stack
  /// order. Strict increase is required on Tarwin's downward user stacks and
  /// is also the fixed-storage cycle proof: a malformed equal or downward edge
  /// stops the chain rather than looping forever.
  ///
  /// The output prefix is always valid exception evidence. If the chain is
  /// malformed, unreadable or larger than the fixed storage, the result names
  /// that terminator while preserving the frames already proved; exception
  /// delivery must not itself fail because the faulting thread damaged its
  /// frame chain.
  @unsafe public static func capture(
    isa: TaskISA,
    interruptedPC: UInt64,
    framePointer: UInt64,
    into output: UnsafeMutableBufferPointer<UInt64>,
    readWord: (UInt64) -> UInt64?
  ) -> FrameBacktraceCapture {
    guard interruptedPC != 0 else {
      return FrameBacktraceCapture(frameCount: 0, termination: .invalidProgramCounter)
    }
    guard !output.isEmpty else {
      return FrameBacktraceCapture(frameCount: 0, termination: .outputFull)
    }
    output[0] = interruptedPC
    var count = 1
    var frame = framePointer
    let alignment = frameAlignment(for: isa)
    while frame != 0 {
      if count == output.count {
        return FrameBacktraceCapture(frameCount: count, termination: .outputFull)
      }
      guard frame % alignment == 0 else {
        return FrameBacktraceCapture(frameCount: count, termination: .misalignedFramePointer)
      }
      guard let record = frameRecord(at: frame, isa: isa) else {
        return FrameBacktraceCapture(frameCount: count, termination: .malformedFramePointer)
      }
      guard let previous = readWord(record.previousFrame),
        let returnAddress = readWord(record.returnAddress)
      else {
        return FrameBacktraceCapture(frameCount: count, termination: .unreadableFrame)
      }
      guard returnAddress != 0, previous == 0 || previous > frame else {
        return FrameBacktraceCapture(frameCount: count, termination: .invalidFrameChain)
      }
      output[count] = returnAddress
      count += 1
      frame = previous
    }
    return FrameBacktraceCapture(frameCount: count, termination: .zeroFramePointer)
  }
}

/// An exception message plus exact evidence about how its backtrace ended.
/// The termination evidence stays outside the message because it is kernel
/// diagnostic metadata, not one of the user-visible register or code values.
public struct CapturedExceptionMessage {
  public let message: ExceptionMessage
  public let backtraceCapture: FrameBacktraceCapture

  public init(message: ExceptionMessage, backtraceCapture: FrameBacktraceCapture) {
    self.message = message
    self.backtraceCapture = backtraceCapture
  }
}

/// Result of attempting one exception-message capture. The capture metadata
/// is present even when no routable message can be formed (for example when
/// the fixed output cannot hold even the interrupted PC), so trap composition
/// can report invalid evidence precisely instead of collapsing it into a
/// missing-message failure.
public struct ExceptionCaptureResult {
  public let backtraceCapture: FrameBacktraceCapture
  public let message: ExceptionMessage?

  public init(backtraceCapture: FrameBacktraceCapture, message: ExceptionMessage?) {
    self.backtraceCapture = backtraceCapture
    self.message = message
  }
}

public enum ExceptionCapture {
  /// Capture the frame chain and build the section 11.4 exception message
  /// when the evidence is minimally routable. The architecture supplies its
  /// ISA, a canonical register snapshot and the independently decoded
  /// interrupted PC and frame pointer used by trap dispatch. The snapshot is
  /// authoritative: wrong shape or a scalar disagreement is malformed trap
  /// evidence and is refused before user frame memory is read. The memory
  /// owner supplies the fault-safe process word read. The backtrace
  /// storage must be pinned for the whole routing walk because a successful
  /// returned message borrows the exact prefix this capture wrote. Frame
  /// record layout is architectural and is never inferred from the compiling
  /// host.
  @unsafe public static func capture(
    isa: TaskISA,
    kind: SynchronousFaultKind,
    faultingAddress: UInt64,
    interruptedPC: UInt64,
    framePointer: UInt64,
    registers: UnsafeBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    readWord: (UInt64) -> UInt64?
  ) -> ExceptionCaptureResult {
    // Register evidence is architectural input, not user memory. Reject a
    // wrong-shape snapshot before performing even one fault-safe frame read:
    // a count that cannot be this ISA's canonical exception state would make
    // the register payload ambiguous to every downstream handler.
    guard ExceptionRegisterSnapshotShape.validate(isa: isa, words: registers),
      ExceptionRegisterSnapshotShape.interruptedPC(isa: isa, words: registers) == interruptedPC,
      ExceptionRegisterSnapshotShape.framePointer(isa: isa, words: registers) == framePointer
    else {
      // The independent scalar inputs exist only for trap owners that already
      // decoded them for dispatch. Once a canonical register snapshot exists
      // they are redundant evidence, not a second authority: a disagreement
      // means one of the two was copied or transcribed incorrectly, so no
      // exception may route with mixed machine state.
      return ExceptionCaptureResult(
        backtraceCapture: FrameBacktraceCapture(
          frameCount: 0, termination: .captureNotAttempted),
        message: nil)
    }
    let capture = FramePointerBacktrace.capture(
      isa: isa, interruptedPC: interruptedPC, framePointer: framePointer,
      into: backtraceStorage, readWord: readWord)
    guard capture.frameCount != 0, let base = backtraceStorage.baseAddress else {
      return ExceptionCaptureResult(backtraceCapture: capture, message: nil)
    }
    let backtrace = UnsafeBufferPointer(start: base, count: capture.frameCount)
    let message = ExceptionMessage(
      kind: kind, faultingAddress: faultingAddress,
      registers: registers, backtrace: backtrace)
    return ExceptionCaptureResult(backtraceCapture: capture, message: message)
  }

  /// Build the section 11.4 exception message for a synchronous fault. This
  /// is the convenience form of `capture` for callers that do not need the
  /// exact capture terminator when message construction itself fails.
  @unsafe public static func message(
    isa: TaskISA,
    kind: SynchronousFaultKind,
    faultingAddress: UInt64,
    interruptedPC: UInt64,
    framePointer: UInt64,
    registers: UnsafeBufferPointer<UInt64>,
    backtraceStorage: UnsafeMutableBufferPointer<UInt64>,
    readWord: (UInt64) -> UInt64?
  ) -> CapturedExceptionMessage? {
    let result = capture(
      isa: isa, kind: kind, faultingAddress: faultingAddress,
      interruptedPC: interruptedPC, framePointer: framePointer,
      registers: registers, backtraceStorage: backtraceStorage, readWord: readWord)
    guard let message = result.message else { return nil }
    return CapturedExceptionMessage(
      message: message, backtraceCapture: result.backtraceCapture)
  }
}
