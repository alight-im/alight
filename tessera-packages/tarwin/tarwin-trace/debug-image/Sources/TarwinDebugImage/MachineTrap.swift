// §28.5 trap-side composition of the remote debugger. A trap is the first
// machine evidence that a breakpoint or step ended; this file joins that
// evidence to stop ownership, x64 program-counter normalization, step
// disarming, deferred detach closeout and the protocol stop notification.

/// What the canonical trap publication did.
public enum DebugMachineTrapOutcome: Equatable, Sendable {
  /// The stop belongs to this debugger connection and its stop notification
  /// was accepted by the protocol state machine.
  case reported
  /// The processor cannot yet publish the stop: it joined another processor's
  /// stop, or a remote step has not become held on the board again. No
  /// machine state was changed beyond the trap entry itself.
  case waiting
  /// A trap cannot be the active step's architectural ending. The step state
  /// is preserved because disarming against the wrong register set would be
  /// machine corruption; the composition must treat the connection as
  /// inconsistent rather than continue or retry blindly.
  case unexpected
  /// Step publication or disarming failed, debugger breakpoint evidence was
  /// inconsistent with the board, or deferred closeout could not restore the
  /// machine exactly. Closeout failure is terminal machine-control state;
  /// every invalid answer means the composition must fail closed rather than
  /// report or continue with unproven evidence.
  case invalid
  /// The trap and machine-control state were valid, but the transport no
  /// longer names a running debugger session that may receive a stop.
  case disconnected
  /// A step finished after the debugger had already detached. The deferred
  /// closeout then restored breakpoints, disarmed the step and resumed the
  /// machine exactly; no stop notification exists because the session is over.
  case closeoutFinished
}

/// Publish one synchronous debug trap after the trap path has stopped the
/// machine on `board`.
///
/// The architecture trap entry supplies the processor, the trap program
/// counter, whether the architecture identifies it as a single-step trap and
/// `trapRegisters`, the complete interrupted register set in board byte
/// order. The board must already be stopped: the trap path uses the same
/// `DebugStopBoard.stopAll` discipline as debugger connection establishment.
/// This function does not signal CPUs or invent a stop race result. If
/// another processor owns the stop the answer is `.waiting`, because this
/// processor's only correct action is to enter or remain in `hold`.
///
/// When the trap ends the active step, the step is disarmed before the stop
/// is reported. When no step is active, the debugger breakpoint table decides
/// whether the trap is a software-breakpoint stop; x64's post-`int3` program
/// counter is normalized by `DebugMachineControl` before the debugger can
/// read it. The transport receives exact expedited register evidence of the
/// stopping processor, never a register set borrowed from another CPU.
///
/// `readRegister` and `writeRegister` are board-wide accessors whose first
/// argument is a processor number. `writeMemory` is kernel memory, not the
/// breakpoint-hidden debugger view. `restoreOwn` and `resumeWait` are used
/// only when a deferred detach closeout becomes ready; they must be the same
/// machine restoration and bounded wait the connection's disconnect path uses.
///
/// `hardwareTrapCause` is the architecture backend's trap classifier. It answers
/// `.trap` or one hardware breakpoint/watchpoint cause for a trap the
/// software-breakpoint table does not own; interrupt and software-breakpoint
/// answers are invalid because those evidence domains belong to the transport
/// and table. `clearHardware` is the same backend's machine-wide idempotent
/// withdrawal and runs beside software-byte restoration when deferred closeout
/// resumes the machine. Both are non-escaping composition operations.
public func debugMachineTrap(
  cpu: UInt32,
  programCounter: UInt64,
  singleStep: Bool,
  trapRegisters: (UInt32) -> UInt8,
  transport: inout DebugTransport,
  control: inout DebugMachineControl,
  board: borrowing DebugStopBoard,
  breakpoints: inout DebugBreakpointTable,
  readRegister: (UInt32, UInt64) -> UInt8,
  writeRegister: (UInt32, UInt64, UInt8) -> Bool,
  writeMemory: (UInt64, UInt8) -> Bool,
  restoreOwn: (UInt32, UInt8) -> Void,
  resumeWait: () -> Bool,
  send: (UInt8) -> Void,
  hardwareTrapCause: (UInt32, UInt64) -> DebugStopCause? = { _, _ in nil },
  clearHardware: () -> Bool = { true }
) -> DebugMachineTrapOutcome {
  guard cpu < control.cpus else { return .invalid }

  if control.stepControl.cpu == cpu, control.stepControl.phase != .inactive {
    let finish: DebugStepControlFinish
    if cpu == control.stopper {
      finish = control.publishFirstProcessorStepTrap(
        board: board,
        registers: trapRegisters,
        singleStep: singleStep, programCounter: programCounter,
        readRegister: readRegister, writeRegister: writeRegister,
        writeMemory: writeMemory)
    } else {
      finish = control.finishRemoteStepTrap(
        cpu: cpu, board: board,
        singleStep: singleStep, programCounter: programCounter,
        readRegister: readRegister, writeRegister: writeRegister,
        writeMemory: writeMemory)
    }
    switch finish {
    case .waiting:
      return .waiting
    case .unexpected:
      return .unexpected
    case .inactive, .failed:
      return .invalid
    case .finished:
      if control.closeoutPending {
        return control.finishCloseout(
          board: board, breakpoints: &breakpoints,
          restoreOwn: restoreOwn, wait: resumeWait, writeMemory: writeMemory,
          clearHardware: clearHardware)
          ? .closeoutFinished : .invalid
      }
      let architecture = control.architecture
      let cpuCount = control.cpus
      return withoutActuallyEscaping(readRegister) { escapingReadRegister in
        transport.machineStopped(
          thread: UInt64(cpu) + 1, cause: .trap,
          targetArchitecture: architecture,
          registerBytes: architecture.registerBytes,
          getRegisterByte: { readRegister(cpu, $0) },
          registerSpan: { architecture.registerSpan($0) },
          threadCount: UInt64(cpuCount),
          threadProgramCounter: { thread in
            guard thread >= 1, thread <= UInt64(cpuCount),
              let processor = UInt32(exactly: thread - 1),
              let span = architecture.registerSpan(architecture.programCounter),
              span.bytes == 8
            else { return nil }
            var value: UInt64 = 0
            var index: UInt64 = 0
            while index < span.bytes {
              value |= UInt64(escapingReadRegister(processor, span.offset + index)) << (index * 8)
              index += 1
            }
            return value
          },
          send: send) ? .reported : .disconnected
      }
    }
  }

  // Only one processor may be running during a step. A trap elsewhere cannot
  // be independently interpreted without corrupting the active step state.
  guard control.stepControl.phase == .inactive else { return .unexpected }
  // A processor that lost the stop race must not adopt the debugger or emit
  // a second notification. It enters the winner's hold and waits there.
  guard board.stoppingProcessor == cpu else { return .waiting }
  guard control.adoptStoppingProcessor(cpu, board: board) else { return .invalid }

  let cause: DebugStopCause
  switch control.admitSoftwareBreakpointTrap(
    cpu: cpu, programCounter: programCounter,
    board: board, breakpoints: breakpoints)
  {
  case .admitted:
    cause = .softwareBreakpoint
  case .notOwned:
    if let hardwareCause = hardwareTrapCause(cpu, programCounter) {
      switch hardwareCause {
      case .trap, .hardwareBreakpoint, .writeWatchpoint, .readWatchpoint,
        .accessWatchpoint:
        cause = hardwareCause
      // Interrupt and software-breakpoint causes are transport/table
      // evidence owned above. A hardware backend may not manufacture them.
      case .interrupt, .softwareBreakpoint:
        return .invalid
      }
    } else {
      cause = .trap
    }
  case .invalid:
    return .invalid
  }

  let architecture = control.architecture
  let cpuCount = control.cpus
  return withoutActuallyEscaping(readRegister) { escapingReadRegister in
    transport.machineStopped(
      thread: UInt64(cpu) + 1, cause: cause,
      targetArchitecture: architecture,
      registerBytes: architecture.registerBytes,
      getRegisterByte: { readRegister(cpu, $0) },
      registerSpan: { architecture.registerSpan($0) },
      threadCount: UInt64(cpuCount),
      threadProgramCounter: { thread in
        guard thread >= 1, thread <= UInt64(cpuCount),
          let processor = UInt32(exactly: thread - 1),
          let span = architecture.registerSpan(architecture.programCounter),
          span.bytes == 8
        else { return nil }
        var value: UInt64 = 0
        var index: UInt64 = 0
        while index < span.bytes {
          value |= UInt64(escapingReadRegister(processor, span.offset + index)) << (index * 8)
          index += 1
        }
        return value
      },
      send: send) ? .reported : .disconnected
  }
}
