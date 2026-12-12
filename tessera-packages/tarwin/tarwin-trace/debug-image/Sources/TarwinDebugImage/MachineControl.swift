// §28.5 machine-facing composition for the remote debugger. The protocol
// parser, serial or network endpoint, stop board, breakpoint table, memory
// accessors and architecture trap entry are separate ownership domains; this
// value joins the parts whose ordering is machine-control evidence rather
// than transport policy. It owns no memory and no board: the kernel image
// keeps those pinned composition objects and passes them to each operation.

/// How a debugger-owned software-breakpoint trap was admitted.
public enum DebugBreakpointTrapAdmission: Equatable, Sendable {
  /// The trap program counter is not one of the debugger table's planted
  /// instructions. It belongs to the kernel or to another debug mechanism.
  case notOwned
  /// The trap belongs to the debugger. The board's program counter now names
  /// the breakpoint address, including on x64 where the trap reports the
  /// byte after `int3`.
  case admitted(address: UInt64)
  /// The breakpoint was recognized but the stopped processor's board
  /// registers could not be normalized. The composition must fail closed
  /// rather than report or continue from a program counter it does not own.
  case invalid
}

/// The canonical machine side of a kernel debug-image stub.
///
/// `DebugTransport` speaks packets; `DebugStopBoard` knows how processors are
/// held; `DebugBreakpointTable` owns patched bytes; `DebugStepControl` knows
/// how one step is armed and retired. Using those primitives independently
/// leaves every kernel image to reimplement thread selection, breakpoint
/// hiding, x64 trap-program-counter normalization, detach closeout and the
/// first-processor step split. This small copyable controller centralizes
/// those decisions while preserving the kernel image's ownership of memory,
/// interrupts, register restoration and transport polling.
///
/// Protocol thread numbers are the board's processor numbers plus one. The
/// processor that serves the stub is `stopper`; it is also the default
/// current and run thread. The initial value is the processor expected to
/// stop the machine for a connection, but stop ownership is per stop: when a
/// breakpoint or trap on another processor wins the board's stop race and
/// that processor serves the debugger, `adoptStoppingProcessor` moves this
/// value to the board-proven owner. The controller never resumes a machine
/// when a closeout failed or while a step is active. Detach during a remote
/// step is deferred until that step's trap has been admitted and disarmed,
/// because resuming earlier could leave step flags or a temporary break
/// instruction live without a debugger session.
public struct DebugMachineControl: Sendable {
  public let architecture: DebugTargetArchitecture
  public let cpus: UInt32
  public private(set) var stopper: UInt32
  public private(set) var stepControl: DebugStepControl
  /// The protocol thread whose registers `g`, `G`, `p` and `P` inspect.
  public private(set) var currentThread: UInt64
  /// The protocol thread a bare step runs, or the thread `Hc` selected.
  public private(set) var runThread: UInt64
  /// A detach arrived while a remote step was active. The machine remains
  /// stopped until `finishCloseout` can disarm the step and restore the
  /// breakpoint table exactly.
  public private(set) var closeoutPending = false
  /// Closeout could not restore breakpoints or processor state exactly. This
  /// is terminal composition state: later connections are refused rather
  /// than allowing a machine to run with unknown patched bytes.
  public private(set) var closeoutFailed = false

  /// Make the controller for one target. Thread zero is never a processor;
  /// protocol thread `stopper + 1` is both initial selections. Nil when the
  /// architecture, machine size or stopping processor cannot form the exact
  /// board contract.
  public init?(architecture: DebugTargetArchitecture, cpus: UInt32, stopper: UInt32) {
    guard cpus >= 1, cpus <= 4096, stopper < cpus,
      architecture.registerBytes <= 1024
    else { return nil }
    self.architecture = architecture
    self.cpus = cpus
    self.stopper = stopper
    stepControl = DebugStepControl(architecture: architecture)
    currentThread = UInt64(stopper) + 1
    runThread = UInt64(stopper) + 1
  }

  private func processor(forThread thread: UInt64) -> UInt32? {
    guard thread >= 1, thread <= UInt64(cpus) else { return nil }
    return UInt32(thread - 1)
  }

  private func validBoard(_ board: borrowing DebugStopBoard) -> Bool {
    board.cpus == cpus && UInt64(board.registerBytes) == architecture.registerBytes
  }

  /// Adopt the board-proven owner of the current stop as the processor
  /// serving the debugger. The trap path calls this only after `cpu`'s own
  /// successful `stopAll`: a processor that merely entered `hold` because
  /// another processor won the stop race is not eligible. Adoption resets
  /// both protocol thread selections to the stopping processor, because its
  /// trap registers are the exact evidence of why the machine is stopped.
  /// False while a step or closeout is active, after terminal closeout
  /// failure, when the board is not stopped, or when the board attributes
  /// the stop to another processor.
  @discardableResult
  public mutating func adoptStoppingProcessor(
    _ cpu: UInt32, board: borrowing DebugStopBoard
  ) -> Bool {
    guard !closeoutFailed, !closeoutPending, validBoard(board), board.stopped,
      stepControl.phase == .inactive, board.stoppingProcessor == cpu
    else { return false }
    stopper = cpu
    currentThread = UInt64(cpu) + 1
    runThread = UInt64(cpu) + 1
    return true
  }

  /// Select the thread whose registers the debugger inspects. False for zero
  /// or a thread outside the fixed machine. Selection is control state only;
  /// it does not touch a running machine.
  public mutating func selectThread(_ thread: UInt64) -> Bool {
    guard processor(forThread: thread) != nil else { return false }
    currentThread = thread
    return true
  }

  /// Select the thread a step runs. Zero is the protocol's composition-chosen
  /// form and selects the stopping processor, never an arbitrary other CPU.
  /// The all-thread form is rejected by the protocol layer before reaching
  /// this operation and is not representable here.
  public mutating func selectRunThread(_ thread: UInt64) -> Bool {
    if thread == 0 {
      runThread = UInt64(stopper) + 1
      return true
    }
    guard processor(forThread: thread) != nil else { return false }
    runThread = thread
    return true
  }

  /// One byte of the selected thread's stopped registers, zero when the
  /// board does not hold exactly that thread or the offset is outside the
  /// target register set. The zero is the remote protocol's register-read
  /// sentinel rather than machine evidence.
  public func registerByte(board: borrowing DebugStopBoard, offset: UInt64) -> UInt8 {
    registerByte(thread: currentThread, board: board, offset: offset) ?? 0
  }

  /// One byte of the explicitly named stopped thread's registers, or nil
  /// when that exact frame is not held. Unlike the selected-thread accessor's
  /// protocol sentinel, nil is evidence failure: explicit register packets use
  /// it to distinguish an unavailable frame from a byte whose value is zero.
  public func registerByte(
    thread: UInt64, board: borrowing DebugStopBoard, offset: UInt64
  ) -> UInt8? {
    guard validBoard(board), let cpu = processor(forThread: thread),
      let narrow = UInt32(exactly: offset), narrow < board.registerBytes
    else { return nil }
    return board.registerByte(cpu: cpu, offset: narrow)
  }

  /// Change one byte of the selected thread's stopped registers. False when
  /// the board does not hold exactly that thread or the offset is outside
  /// the architecture register set.
  public func setRegisterByte(
    board: borrowing DebugStopBoard, offset: UInt64, _ byte: UInt8
  ) -> Bool {
    setRegisterByte(thread: currentThread, board: board, offset: offset, byte)
  }

  /// Change one byte of the explicitly named stopped thread's registers
  /// without changing the debugger's selected thread.
  public func setRegisterByte(
    thread: UInt64, board: borrowing DebugStopBoard, offset: UInt64, _ byte: UInt8
  ) -> Bool {
    guard validBoard(board), let cpu = processor(forThread: thread),
      let narrow = UInt32(exactly: offset), narrow < board.registerBytes
    else { return false }
    return board.setRegisterByte(cpu: cpu, offset: narrow, byte)
  }

  /// The stopped processor's program counter in the board layout, or nil
  /// when that processor is not held or the architecture description is not
  /// the board's exact register set.
  public func programCounter(
    cpu: UInt32, board: borrowing DebugStopBoard
  ) -> UInt64? {
    guard validBoard(board), cpu < cpus,
      let span = architecture.registerSpan(architecture.programCounter), span.bytes == 8
    else { return nil }
    var value: UInt64 = 0
    var index: UInt64 = 0
    while index < span.bytes {
      guard let narrow = UInt32(exactly: span.offset + index),
        let byte = board.registerByte(cpu: cpu, offset: narrow)
      else { return nil }
      value |= UInt64(byte) << (index * 8)
      index += 1
    }
    return value
  }

  /// The explicitly named stopped thread's program counter. This is the
  /// per-processor evidence used when one stop reply enumerates every thread;
  /// it never selects or temporarily retargets another thread.
  public func programCounter(
    thread: UInt64, board: borrowing DebugStopBoard
  ) -> UInt64? {
    guard let cpu = processor(forThread: thread) else { return nil }
    return programCounter(cpu: cpu, board: board)
  }

  /// Replace the stopped processor's program counter in the board layout.
  /// False when any byte cannot be written; a partial write is composition
  /// damage and the caller must treat it as invalid rather than continue.
  public func setProgramCounter(
    cpu: UInt32, value: UInt64, board: borrowing DebugStopBoard
  ) -> Bool {
    guard validBoard(board), cpu < cpus,
      let span = architecture.registerSpan(architecture.programCounter), span.bytes == 8
    else { return false }
    var index: UInt64 = 0
    while index < span.bytes {
      guard let narrow = UInt32(exactly: span.offset + index),
        board.setRegisterByte(
          cpu: cpu, offset: narrow, UInt8(truncatingIfNeeded: value >> (index * 8)))
      else { return false }
      index += 1
    }
    return true
  }

  /// Read one byte of kernel memory as the debugger must see it: bytes
  /// covered by a software breakpoint are the saved original bytes, never
  /// the architecture's planted break instruction. Reads are allowed only
  /// while the board says the machine is stopped.
  public func readMemory(
    address: UInt64, board: borrowing DebugStopBoard,
    breakpoints: borrowing DebugBreakpointTable,
    memory: (UInt64) -> UInt8?
  ) -> UInt8? {
    guard validBoard(board), board.stopped else { return nil }
    return breakpoints.readByte(address, memory: memory)
  }

  /// Write one byte of kernel memory as the debugger means it. A byte under
  /// a breakpoint updates the byte that will be restored while the planted
  /// instruction remains in machine memory. Writes are allowed only while
  /// every processor is stopped.
  public func writeMemory(
    address: UInt64, _ byte: UInt8, board: borrowing DebugStopBoard,
    breakpoints: inout DebugBreakpointTable,
    memory: (UInt64, UInt8) -> Bool
  ) -> Bool {
    guard validBoard(board), board.stopped else { return false }
    return breakpoints.writeByte(address, byte, memory: memory)
  }

  /// Whether the exact address is backed by tagged memory, or false when the
  /// machine is not in the board-proven stopped state. Software breakpoints
  /// patch contents, not allocation-tag metadata, so the breakpoint table is
  /// deliberately not consulted here.
  public func isMemoryTagged(
    address: UInt64, board: borrowing DebugStopBoard,
    tagged: (UInt64) -> Bool
  ) -> Bool {
    guard validBoard(board), board.stopped else { return false }
    return tagged(address)
  }

  /// Read one allocation-tag granule only while every processor is stopped.
  /// The architecture accessor owns granule alignment, translation and the
  /// tag-checking side effects of its tagged-memory instructions.
  public func readMemoryTag(
    address: UInt64, board: borrowing DebugStopBoard,
    memoryTag: (UInt64) -> UInt8?
  ) -> UInt8? {
    guard validBoard(board), board.stopped else { return nil }
    return memoryTag(address)
  }

  /// Write one allocation-tag granule only while every processor is stopped.
  /// Tag metadata is not hidden or redirected by software breakpoints: those
  /// breakpoints own instruction bytes, not the memory-type metadata of the
  /// granules containing them.
  public func writeMemoryTag(
    address: UInt64, _ tag: UInt8, board: borrowing DebugStopBoard,
    memoryTag: (UInt64, UInt8) -> Bool
  ) -> Bool {
    guard validBoard(board), board.stopped else { return false }
    return memoryTag(address, tag)
  }

  /// Insert or validate one debugger breakpoint while every processor is
  /// stopped. This composition implements software breakpoints exactly.
  /// Hardware breakpoints and watchpoints are architecture machine control,
  /// not memory patching: `setHardware` validates the type, address and
  /// architecture meaning of `kind`, then atomically replicates exactly one
  /// machine-wide debug registration. Reinserting exactly the same
  /// registration is successful and idempotent; an overlapping or kind-
  /// mismatched registration is refused without partially reprogramming the
  /// machine. Its default is an unsupported hardware backend. The operation is
  /// a non-escaping callback, matching the package's fixed-memory kernel-image
  /// composition rather than storing closure context.
  public func setBreakpoint(
    _ type: DebugBreakpointType, address: UInt64, kind: UInt64,
    board: borrowing DebugStopBoard, breakpoints: inout DebugBreakpointTable,
    readMemory: (UInt64) -> UInt8?, writeMemory: (UInt64, UInt8) -> Bool,
    setHardware: (DebugBreakpointType, UInt64, UInt64) -> Bool = { _, _, _ in false }
  ) -> Bool {
    guard validBoard(board), board.stopped, stepControl.phase == .inactive
    else { return false }
    if type == .software {
      return breakpoints.set(address: address, kind: kind, read: readMemory, write: writeMemory)
    }
    return setHardware(type, address, kind)
  }

  /// Remove one breakpoint or watchpoint while every processor is stopped.
  /// Software removal restores memory through the table; hardware removal is
  /// the exact inverse operation of the same backend insertion used: it
  /// succeeds only for the registration's exact type, address and kind, and a
  /// missing or mismatched registration changes no machine state. False leaves
  /// the composition's contract unchanged except for the exact failure
  /// behavior of `DebugBreakpointTable.clear`.
  public func clearBreakpoint(
    _ type: DebugBreakpointType, address: UInt64, kind: UInt64,
    board: borrowing DebugStopBoard, breakpoints: inout DebugBreakpointTable,
    writeMemory: (UInt64, UInt8) -> Bool,
    clearHardware: (DebugBreakpointType, UInt64, UInt64) -> Bool = { _, _, _ in false }
  ) -> Bool {
    guard validBoard(board), board.stopped, stepControl.phase == .inactive
    else { return false }
    if type == .software {
      return breakpoints.clear(address: address, kind: kind, write: writeMemory)
    }
    return clearHardware(type, address, kind)
  }

  /// Stop the machine for a newly accepted debugger connection. The machine
  /// composition supplies its own register capture, maskable signal,
  /// optional non-maskable escalation and bounded waits. A terminal closeout
  /// failure refuses every later connection. A successful stop resets both
  /// protocol thread selections to the stopping processor.
  public mutating func stopForConnection(
    board: borrowing DebugStopBoard,
    registers: (UInt32) -> UInt8,
    signal: (UInt32) -> Void,
    force: (UInt32) -> Void = { _ in },
    wait: () -> Bool,
    forceWait: () -> Bool = { false }
  ) -> Bool {
    guard !closeoutFailed, !closeoutPending, validBoard(board) else { return false }
    guard board.stopAll(
      from: stopper, registers: registers, signal: signal,
      force: force, wait: wait, forceWait: forceWait)
    else { return false }
    currentThread = UInt64(stopper) + 1
    runThread = UInt64(stopper) + 1
    return true
  }

  /// Continue the whole stopped machine with the debugger's breakpoints left
  /// in place. The composition's `restore` receives the stopping processor's
  /// board registers as it returns to the interrupted context. A step in
  /// progress, deferred closeout or terminal closeout failure refuses the
  /// transition.
  public func continueMachine(
    board: borrowing DebugStopBoard,
    restoreOwn: (UInt32, UInt8) -> Void,
    wait: () -> Bool
  ) -> Bool {
    guard !closeoutFailed, !closeoutPending, validBoard(board),
      stepControl.phase == .inactive
    else { return false }
    return board.resumeAll(from: stopper, restore: restoreOwn, wait: wait)
  }

  /// Begin one step of the selected run thread. For another processor this
  /// is the board's asynchronous request. For the stopping processor itself
  /// `restoreOwn` is the architecture's exit path: it receives the armed
  /// register set and the processor leaves the stub for one instruction.
  ///
  /// `readRegister` and `writeRegister` are the kernel image's board-wide
  /// register accessors; this controller supplies the selected processor as
  /// their first argument. They are parameters because a borrowed noncopyable
  /// board cannot itself be captured by architecture callbacks in fixed-memory
  /// composition. Memory accessors are kernel memory, not breakpoint-hidden
  /// debugger memory. False means no step was released; `stepControl.phase`
  /// then says whether rollback was exact or the controller is broken.
  public mutating func stepMachine(
    board: borrowing DebugStopBoard,
    breakpoints: borrowing DebugBreakpointTable,
    restoreOwn: (UInt32, UInt8) -> Void,
    readRegister: (UInt32, UInt64) -> UInt8,
    writeRegister: (UInt32, UInt64, UInt8) -> Bool,
    readMemory: (UInt64) -> UInt8?,
    writeMemory: (UInt64, UInt8) -> Bool
  ) -> Bool {
    guard !closeoutFailed, !closeoutPending, validBoard(board), board.stopped,
      let cpu = processor(forThread: runThread)
    else { return false }
    let readSelected = { (offset: UInt64) -> UInt8 in readRegister(cpu, offset) }
    let writeSelected = { (offset: UInt64, byte: UInt8) -> Bool in
      writeRegister(cpu, offset, byte)
    }
    switch stepControl.begin(
      cpu: cpu, stopper: stopper, board: board, breakpoints: breakpoints,
      restoreOwn: restoreOwn,
      readRegister: readSelected, writeRegister: writeSelected,
      readMemory: readMemory, writeMemory: writeMemory)
    {
    case .requested, .withdrawn: return true
    case .failed: return false
    }
  }

  /// Finish the trap of a remote processor asked to step. `singleStep` and
  /// `programCounter` are the architecture trap facts. The board must hold
  /// the processor again before disarming; `.waiting` is the exact answer
  /// until then. A trap of a different processor or one that does not
  /// satisfy the active architecture step is `.unexpected`.
  public mutating func finishRemoteStepTrap(
    cpu: UInt32, board: borrowing DebugStopBoard,
    singleStep: Bool, programCounter: UInt64,
    readRegister: (UInt32, UInt64) -> UInt8,
    writeRegister: (UInt32, UInt64, UInt8) -> Bool,
    writeMemory: (UInt64, UInt8) -> Bool
  ) -> DebugStepControlFinish {
    guard validBoard(board), cpu != stopper, stepControl.cpu == cpu else {
      return stepControl.phase == .inactive ? .inactive : .unexpected
    }
    let readSelected = { (offset: UInt64) -> UInt8 in readRegister(cpu, offset) }
    let writeSelected = { (offset: UInt64, byte: UInt8) -> Bool in
      writeRegister(cpu, offset, byte)
    }
    return stepControl.finishRequested(
      singleStep: singleStep, programCounter: programCounter, board: board,
      readRegister: readSelected, writeRegister: writeSelected,
      writeMemory: writeMemory)
  }

  /// Publish and finish the stopping processor's own step trap. `registers`
  /// reads the complete interrupted register set in board byte order. The
  /// board is updated before disarming so x64 TF, aarch64 software-step
  /// state or an rv64 temporary break is removed from the register set the
  /// processor actually trapped with.
  public mutating func publishFirstProcessorStepTrap(
    board: borrowing DebugStopBoard,
    registers: (UInt32) -> UInt8,
    singleStep: Bool, programCounter: UInt64,
    readRegister: (UInt32, UInt64) -> UInt8,
    writeRegister: (UInt32, UInt64, UInt8) -> Bool,
    writeMemory: (UInt64, UInt8) -> Bool
  ) -> DebugStepControlFinish {
    let cpu = stopper
    guard validBoard(board), stepControl.cpu == cpu else {
      return stepControl.phase == .inactive ? .inactive : .unexpected
    }
    let readSelected = { (offset: UInt64) -> UInt8 in readRegister(cpu, offset) }
    let writeSelected = { (offset: UInt64, byte: UInt8) -> Bool in
      writeRegister(cpu, offset, byte)
    }
    return stepControl.publishOwn(
      registers: registers, singleStep: singleStep, programCounter: programCounter,
      board: board,
      readRegister: readSelected, writeRegister: writeSelected,
      writeMemory: writeMemory)
  }

  /// Admit a break-instruction trap as debugger evidence. The table decides
  /// ownership. On x64 the trap program counter is after `int3`; admission
  /// writes the breakpoint address back into the stopped processor's board
  /// registers so the debugger sees and resumes the instruction boundary it
  /// planted. aarch64 and rv64 already report the instruction boundary, but
  /// admission still proves the board holds the named processor and that the
  /// board program counter agrees with the trap evidence.
  public func admitSoftwareBreakpointTrap(
    cpu: UInt32, programCounter reportedPC: UInt64,
    board: borrowing DebugStopBoard,
    breakpoints: borrowing DebugBreakpointTable
  ) -> DebugBreakpointTrapAdmission {
    guard validBoard(board), cpu < cpus,
      let address = breakpoints.trapped(programCounter: reportedPC)
    else { return .notOwned }
    guard let boardPC = programCounter(cpu: cpu, board: board), boardPC == reportedPC
    else { return .invalid }
    if architecture == .x64 {
      guard setProgramCounter(cpu: cpu, value: address, board: board) else { return .invalid }
    }
    return .admitted(address: address)
  }

  /// Begin debugger closeout. Ordinarily this restores every breakpoint byte,
  /// withdraws any hardware debug registrations and resumes the machine
  /// exactly once. `clearHardware` is the architecture backend's idempotent
  /// machine-wide withdrawal and runs before resumption; a composition that
  /// admitted hardware debugging must pass the same backend here. When a
  /// remote step is active the
  /// machine cannot yet be resumed safely: closeout becomes pending and the
  /// trap path must call `finishCloseout` after the step has been published
  /// and disarmed. False is never a request to keep polling the old session;
  /// it is evidence that the machine remains stopped or that closeout failed.
  public mutating func resumeAfterDisconnect(
    board: borrowing DebugStopBoard,
    breakpoints: inout DebugBreakpointTable,
    restoreOwn: (UInt32, UInt8) -> Void,
    wait: () -> Bool,
    writeMemory: (UInt64, UInt8) -> Bool,
    clearHardware: () -> Bool = { true }
  ) -> Bool {
    guard !closeoutFailed, validBoard(board) else { return false }
    if stepControl.phase == .broken {
      closeoutPending = false
      closeoutFailed = true
      return false
    }
    guard stepControl.phase == .inactive else {
      closeoutPending = true
      return false
    }
    return closeoutNow(
      board: board, breakpoints: &breakpoints,
      restoreOwn: restoreOwn, wait: wait, writeMemory: writeMemory,
      clearHardware: clearHardware)
  }

  /// Complete a closeout deferred by `resumeAfterDisconnect`. The caller
  /// invokes this on the trap path immediately after the active step finishes.
  /// False while closeout is not pending or the step is still active. A broken
  /// step controller is terminal closeout failure too: the machine may still
  /// contain step state, so no resume or later connection is honest. A
  /// restoration failure is likewise terminal and visible through
  /// `closeoutFailed`.
  public mutating func finishCloseout(
    board: borrowing DebugStopBoard,
    breakpoints: inout DebugBreakpointTable,
    restoreOwn: (UInt32, UInt8) -> Void,
    wait: () -> Bool,
    writeMemory: (UInt64, UInt8) -> Bool,
    clearHardware: () -> Bool = { true }
  ) -> Bool {
    guard closeoutPending, !closeoutFailed, validBoard(board) else { return false }
    if stepControl.phase == .broken {
      closeoutPending = false
      closeoutFailed = true
      return false
    }
    guard stepControl.phase == .inactive else { return false }
    return closeoutNow(
      board: board, breakpoints: &breakpoints,
      restoreOwn: restoreOwn, wait: wait, writeMemory: writeMemory,
      clearHardware: clearHardware)
  }

  private mutating func closeoutNow(
    board: borrowing DebugStopBoard,
    breakpoints: inout DebugBreakpointTable,
    restoreOwn: (UInt32, UInt8) -> Void,
    wait: () -> Bool,
    writeMemory: (UInt64, UInt8) -> Bool,
    clearHardware: () -> Bool
  ) -> Bool {
    // Do not resume when restoration failed: running with unknown patched
    // instructions or live hardware debug registrations is worse than leaving
    // the machine stopped for the kernel's terminal debug failure path. Try
    // both independent restorations while the board is still stopped even
    // when one fails, so the terminal state carries as little unknown debug
    // state as possible. `clearAll` empties the software table either way,
    // so a failure is never a retry that could mistake which bytes remain
    // planted.
    let softwareRestored = breakpoints.clearAll(write: writeMemory)
    let hardwareCleared = clearHardware()
    guard softwareRestored, hardwareCleared else {
      closeoutPending = false
      closeoutFailed = true
      return false
    }
    guard board.resumeAll(from: stopper, restore: restoreOwn, wait: wait) else {
      closeoutPending = false
      closeoutFailed = true
      return false
    }
    closeoutPending = false
    return true
  }
}
