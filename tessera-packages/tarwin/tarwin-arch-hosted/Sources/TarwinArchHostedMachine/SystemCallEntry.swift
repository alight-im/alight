/// The hosted machine's system-call convention (section 10.2): where the
/// call number, the arguments and the results are in a `HostedTrapFrame`.
/// It is the hosted row of that section's table; a kernel's entry code
/// reads and writes the frame through these names only.
public enum HostedSystemCallConvention {
  /// The general register holding the call number.
  public static var numberRegister: Int { 16 }
  /// The general registers holding the arguments, first to last. A call
  /// with more passes a pointer to an argument block in user memory.
  public static var argumentRegisters: Range<Int> { 0..<8 }
  public static var statusRegister: Int { 0 }
  public static var detailRegister: Int { 1 }
  /// The general registers holding the two result values.
  public static var valueRegisters: Range<Int> { 2..<4 }
  /// The length of the system-call instruction. At entry the frame's
  /// program counter is the address after it, where the thread resumes.
  public static var instructionLength: UInt64 { 4 }

  /// The address of the system-call instruction a frame was entered from:
  /// what section 10.1 compares with the range of LibTessera's code.
  public static func instructionAddress(of frame: HostedTrapFrame) -> UInt64 {
    frame.programCounter &- instructionLength
  }

  /// One bit per general register that carries a result.
  static var resultMask: UInt32 {
    1 << UInt32(statusRegister) | 1 << UInt32(detailRegister)
      | 1 << UInt32(valueRegisters.lowerBound) | 1 << UInt32(valueRegisters.lowerBound + 1)
  }
}

/// The argument registers of one system call, held inline.
public struct HostedSystemCallArguments: Equatable, Sendable {
  public var words: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)

  public init(
    _ a0: UInt64 = 0, _ a1: UInt64 = 0, _ a2: UInt64 = 0, _ a3: UInt64 = 0,
    _ a4: UInt64 = 0, _ a5: UInt64 = 0, _ a6: UInt64 = 0, _ a7: UInt64 = 0
  ) {
    words = (a0, a1, a2, a3, a4, a5, a6, a7)
  }

  /// The arguments a kernel's entry finds in a frame.
  public init(frame: HostedTrapFrame) {
    words = (frame[0], frame[1], frame[2], frame[3], frame[4], frame[5], frame[6], frame[7])
  }

  public static func == (left: Self, right: Self) -> Bool {
    left.words.0 == right.words.0 && left.words.1 == right.words.1
      && left.words.2 == right.words.2 && left.words.3 == right.words.3
      && left.words.4 == right.words.4 && left.words.5 == right.words.5
      && left.words.6 == right.words.6 && left.words.7 == right.words.7
  }
}

/// What user code finds after a system-call instruction: the results, and
/// what the call did to state that carries no result.
public struct HostedSystemCallReturn: Equatable, Sendable {
  public var status: UInt64 = 0
  public var detail: UInt64 = 0
  public var value0: UInt64 = 0
  public var value1: UInt64 = 0
  /// One bit per general register outside the results whose value the
  /// call changed (section 10.2 rule 3 has none).
  public var changedRegisters: UInt32 = 0
  public var stackPointerChanged = false
  public var flagsChanged = false
  public var threadPointerChanged = false
  /// The floating-point registers, their control or their status changed.
  public var floatingPointChanged = false
  /// The state of a lazy vector unit changed, or the set of units the
  /// thread may use without trapping did.
  public var extendedStateChanged = false
  /// False when the thread does not continue at the instruction after the
  /// call: the kernel redirected it (an exception delivered to the
  /// process, a restarted call).
  public var resumedAfterInstruction = true

  /// Rule 3 of section 10.2 held: every register not used for results
  /// came back as it went in, and the thread continues after the call.
  public var preservedState: Bool {
    changedRegisters == 0 && !stackPointerChanged && !flagsChanged && !threadPointerChanged
      && !floatingPointChanged && !extendedStateChanged && resumedAfterInstruction
  }
}

extension HostedMachine {
  /// Executes the system-call instruction for the user thread whose
  /// registers are `frame`, on the calling CPU: user code has put `number`
  /// and `arguments` in their registers, and the instruction is at the
  /// frame's program counter. The exception is taken with the program
  /// counter after the instruction (`takeException`, cause `systemCall`),
  /// and when the kernel returns the frame is the thread's registers
  /// again. The return holds the results and compares everything else
  /// with what it was before the instruction, the floating-point and
  /// vector registers of the CPU the thread resumed on included, so a
  /// test of a call path sees a register the kernel failed to preserve.
  ///
  /// Nil, executing nothing, when the caller executes for no CPU or the
  /// frame is not user state: kernel code has no system calls. Nil also
  /// when the handler left the caller executing for no CPU, where the
  /// thread's registers are nowhere to be compared.
  public func executeSystemCall(
    _ frame: inout HostedTrapFrame, number: UInt64,
    arguments: HostedSystemCallArguments = HostedSystemCallArguments()
  ) -> HostedSystemCallReturn? {
    guard frame.origin == .user, let cpu = current() else { return nil }
    frame[HostedSystemCallConvention.numberRegister] = number
    frame[0] = arguments.words.0
    frame[1] = arguments.words.1
    frame[2] = arguments.words.2
    frame[3] = arguments.words.3
    frame[4] = arguments.words.4
    frame[5] = arguments.words.5
    frame[6] = arguments.words.6
    frame[7] = arguments.words.7
    frame.programCounter &+= HostedSystemCallConvention.instructionLength

    let before = frame
    let threadPointer = cpu.frames.liveThreadPointer
    let floatingPoint = cpu.frames.live
    let enabled = cpu.frames.enabledUnits
    // Copies of the arrays share their storage until one side is written.
    let extended = enabled == 0 ? [] : cpu.frames.liveExtended

    guard takeException(&frame, cause: .systemCall) != nil else { return nil }

    var result = HostedSystemCallReturn()
    result.status = frame[HostedSystemCallConvention.statusRegister]
    result.detail = frame[HostedSystemCallConvention.detailRegister]
    result.value0 = frame[HostedSystemCallConvention.valueRegisters.lowerBound]
    result.value1 = frame[HostedSystemCallConvention.valueRegisters.lowerBound + 1]
    for register in 0..<HostedTrapFrame.registerCount where frame[register] != before[register] {
      result.changedRegisters |= 1 << UInt32(register)
    }
    result.changedRegisters &= ~HostedSystemCallConvention.resultMask
    result.stackPointerChanged = frame.stackPointer != before.stackPointer
    result.flagsChanged = frame.flags != before.flags
    result.resumedAfterInstruction = frame.programCounter == before.programCounter
    // The thread may have slept in the call and resumed on another CPU,
    // which then holds its registers.
    guard let resumed = current() else { return nil }
    result.threadPointerChanged = resumed.frames.liveThreadPointer != threadPointer
    result.floatingPointChanged = resumed.frames.live != floatingPoint
    if resumed.frames.enabledUnits != enabled {
      result.extendedStateChanged = true
    } else if enabled != 0 {
      for unit in HostedExtendedUnit.allCases where enabled & unit.bit != 0 {
        let index = Int(unit.rawValue)
        if resumed.frames.liveExtended[index] != extended[index] {
          result.extendedStateChanged = true
        }
      }
    }
    return result
  }
}
