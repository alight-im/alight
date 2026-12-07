// §28.5: the canonical state machine between the architecture's step arming
// and the stop board's one-processor release. The board knows how processors
// are held; the architecture knows how one instruction is armed and disarmed.
// Neither alone may decide the order: arming mutates debugger-visible state
// before the processor is released, the temporary state is removed only from
// the registers the trap published, and a rollback failure is damage rather
// than a step that can be retried as though nothing happened.

/// Where one controlled debugger step is in its lifecycle.
public enum DebugStepControlPhase: Equatable, Sendable {
  /// No step is armed.
  case inactive
  /// A processor other than the stopping processor was released for its one
  /// instruction and has not published its ending trap yet.
  case requested
  /// The stopping processor itself was withdrawn from the stub for its one
  /// instruction. This is the first-processor case: every other processor is
  /// already parked, so the board has no asynchronous request to make.
  case withdrawn
  /// Arming or disarming could not be restored exactly. The controller fails
  /// closed forever; the composition must treat the debugger connection as
  /// inconsistent rather than resume with unknown step or breakpoint state.
  case broken
}

/// What arming and releasing one step did.
public enum DebugStepControlBegin: Equatable, Sendable {
  /// A different held processor was asked to run the step.
  case requested
  /// The stopping processor was withdrawn to run the step itself.
  case withdrawn
  /// The step could not be armed or the board refused the release. When the
  /// controller is `.broken` afterwards this is composition damage; otherwise
  /// registers and memory were restored and no step is active.
  case failed
}

/// What one ending publication did.
public enum DebugStepControlFinish: Equatable, Sendable {
  /// No active step exists in the state the operation requires.
  case inactive
  /// A requested remote processor has not become held again yet.
  case waiting
  /// The trap was not the active step's architectural ending condition.
  case unexpected
  /// The step was disarmed exactly and the controller is inactive.
  case finished
  /// Register publication or disarming failed; the controller is broken.
  case failed
}

/// The canonical controller for one debugger step at a time.
///
/// `DebugTargetArchitecture.armStep` and `DebugStopBoard.step` are both
/// primitive operations. Using them directly in a kernel image makes every
/// port repeat the subtle ordering of register access, temporary-breakpoint
/// rollback, remote release, first-processor withdrawal and trap publication.
/// This controller owns that order while owning neither memory nor the stop
/// board. It is small copyable state: the active architecture step, its
/// processor and its stopping processor. The composition still supplies the
/// board, breakpoint table, memory accessors and the first processor's
/// register restore/publish path.
///
/// A controller never silently retries over inconsistent state. If rollback
/// or final disarming reports failure the phase becomes `.broken`, because
/// a flag may still be armed or an rv64 temporary break instruction may still
/// be planted. Resuming then would let the machine run with debugger state
/// the protocol no longer knows about.
public struct DebugStepControl: Sendable {
  public let architecture: DebugTargetArchitecture
  public private(set) var phase: DebugStepControlPhase = .inactive
  public private(set) var step: DebugStep?
  public private(set) var cpu: UInt32?
  public private(set) var stopper: UInt32?

  public init(architecture: DebugTargetArchitecture) {
    self.architecture = architecture
  }

  /// Arm processor `cpu` and release exactly it for one instruction. When
  /// `cpu == stopper` this is the first-processor path: the controller arms
  /// the board's saved registers and then withdraws the stopping processor,
  /// whose `restoreOwn` closure receives those registers as it leaves the
  /// stub. For another processor the board's asynchronous stepping request is
  /// used and every other processor remains parked.
  ///
  /// `readRegister` and `writeRegister` must be the selected processor's exact
  /// board register bytes in the target layout; they are parameters rather
  /// than captured board state because a borrowed non-copyable board cannot be
  /// captured by the architecture callbacks. `readMemory` and `writeMemory`
  /// are the kernel's memory, not the debugger's breakpoint-hidden view. If
  /// release is refused after arming,
  /// the controller disarms before returning `.failed`; failure of that
  /// rollback breaks the controller rather than hiding the inconsistency.
  public mutating func begin(
    cpu: UInt32, stopper: UInt32,
    board: borrowing DebugStopBoard,
    breakpoints: borrowing DebugBreakpointTable,
    restoreOwn: (UInt32, UInt8) -> Void,
    readRegister: (UInt64) -> UInt8,
    writeRegister: (UInt64, UInt8) -> Bool,
    readMemory: (UInt64) -> UInt8?,
    writeMemory: (UInt64, UInt8) -> Bool
  ) -> DebugStepControlBegin {
    guard phase != .broken, phase == .inactive, cpu < board.cpus, stopper < board.cpus,
      board.stopped
    else { return .failed }
    guard let armed = architecture.armStep(
      register: readRegister, setRegister: writeRegister,
      read: readMemory, write: writeMemory, breakpoints: breakpoints)
    else { return .failed }

    let released: Bool
    let begun: DebugStepControlBegin
    let nextPhase: DebugStepControlPhase
    if cpu == stopper {
      released = board.withdraw(from: cpu, restore: restoreOwn)
      begun = .withdrawn
      nextPhase = .withdrawn
    } else {
      released = board.step(cpu: cpu, from: stopper)
      begun = .requested
      nextPhase = .requested
    }
    guard released else {
      if architecture.finishStep(
        armed, register: readRegister, setRegister: writeRegister, write: writeMemory)
      {
        step = nil
        self.cpu = nil
        self.stopper = nil
      } else {
        phase = .broken
        step = armed
        self.cpu = cpu
        self.stopper = stopper
      }
      return .failed
    }
    step = armed
    self.cpu = cpu
    self.stopper = stopper
    phase = nextPhase
    return begun
  }

  private mutating func finishActive(
    readRegister: (UInt64) -> UInt8,
    writeRegister: (UInt64, UInt8) -> Bool,
    writeMemory: (UInt64, UInt8) -> Bool
  ) -> DebugStepControlFinish {
    guard let active = step, cpu != nil else {
      phase = .broken
      return .failed
    }
    guard architecture.finishStep(
      active, register: readRegister, setRegister: writeRegister, write: writeMemory)
    else {
      phase = .broken
      return .failed
    }
    step = nil
    cpu = nil
    stopper = nil
    phase = .inactive
    return .finished
  }

  /// Finish a remote step when its trap has been reported. `singleStep` and
  /// `programCounter` are the architecture trap facts exactly as
  /// `DebugTargetArchitecture.stepEnded` defines them. `.waiting` means the
  /// board has not held the processor again; `.unexpected` means it is held
  /// but the trap cannot be this step and the active state is preserved for
  /// the composition to fail the connection rather than disarm against the
  /// wrong register set.
  public mutating func finishRequested(
    singleStep: Bool, programCounter: UInt64,
    board: borrowing DebugStopBoard,
    readRegister: (UInt64) -> UInt8,
    writeRegister: (UInt64, UInt8) -> Bool,
    writeMemory: (UInt64, UInt8) -> Bool
  ) -> DebugStepControlFinish {
    guard phase != .broken else { return .failed }
    guard phase == .requested, let active = step, let target = cpu else { return .inactive }
    guard board.stepped(cpu: target) else { return .waiting }
    guard architecture.stepEnded(active, singleStep: singleStep, programCounter: programCounter)
    else { return .unexpected }
    return finishActive(
      readRegister: readRegister, writeRegister: writeRegister, writeMemory: writeMemory)
  }

  /// Publish the stopping processor's own ending trap and finish its step.
  /// `registers` must read the complete interrupted register set in the
  /// board's byte order. Publication happens before disarming so the
  /// architecture sees the registers the processor trapped with, not the
  /// stale pre-step set. The same wrong-trap and failure rules as
  /// `finishRequested` apply.
  public mutating func publishOwn(
    registers: (UInt32) -> UInt8,
    singleStep: Bool, programCounter: UInt64,
    board: borrowing DebugStopBoard,
    readRegister: (UInt64) -> UInt8,
    writeRegister: (UInt64, UInt8) -> Bool,
    writeMemory: (UInt64, UInt8) -> Bool
  ) -> DebugStepControlFinish {
    guard phase != .broken else { return .failed }
    guard phase == .withdrawn, let active = step, let target = cpu else { return .inactive }
    guard architecture.stepEnded(active, singleStep: singleStep, programCounter: programCounter)
    else { return .unexpected }
    guard board.publish(from: target, registers: registers) else {
      phase = .broken
      return .failed
    }
    return finishActive(
      readRegister: readRegister, writeRegister: writeRegister, writeMemory: writeMemory)
  }
}
