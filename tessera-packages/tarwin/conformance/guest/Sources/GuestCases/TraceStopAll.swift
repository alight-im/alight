import GuestPlatform
import GuestSuite
import KCore
import TarwinDebugImage

// `trace.stop-all` (§28.5): the debug image's debugger stub on a serial line,
// with a debugger on the other end. "It stops all CPUs while connected."
//
// The image is the composition here. Every processor but the first counts in
// a loop with its stop interrupt and the debugger's traps open. The first
// polls a PCI 16550 serial port: the first byte from the debugger is the
// connection, and before any packet is answered every other processor is
// interrupted and held on the stop board with its registers. The debugger
// then sees one thread per processor, reads each one's registers and the
// image's memory and writes memory.
//
// Then it sets a breakpoint on the loop's store and lets the machine run.
// The processor that executes the break instruction stops the machine from
// its trap and serves the debugger from there, on the same line: whichever
// processor stopped the machine is the stub's processor until the machine
// runs again. The first processor holds itself for such a stop, and a
// processor that reaches the breakpoint while another is stopping the
// machine is held where it trapped and runs into the breakpoint again. The
// debugger steps a stopped processor by one instruction, every other
// processor staying held: the stopping processor leaves its trap for that
// instruction and traps back into the stub, another one leaves and enters
// its hold on the board. With the breakpoint deleted and the machine
// running, the debugger's interrupt byte, which the first processor is
// polling for, stops the machine again. Last, the debugger writes one
// processor's register and detaches, which takes whatever it left out of
// the image and resumes the machine.
//
// The case observes what only the machine can: no processor counted while
// the machine was stopped, a step changed one processor's count by its
// step and no other's, every stop was at the breakpoint or by the
// interrupt, the loop's code is as it was after the detach, every processor
// counts again, exactly one counts differently (the one whose step register
// the debugger zeroed), and the memory the debugger wrote changed. What the
// debugger saw is judged on the host (check-stop-guest.sh), which holds
// LLDB's log to the capture's `stop` and `break` rows.

#if arch(arm64)
  private let architecture = DebugTargetArchitecture.aarch64
#elseif arch(riscv64)
  private let architecture = DebugTargetArchitecture.rv64
#elseif arch(x86_64)
  private let architecture = DebugTargetArchitecture.x64
#endif

private struct SerialPorts: DebugSerialRegisters {
  let ports: GuestPciPorts
  func load(_ register: UInt8) -> UInt8 { ports.read8(UInt32(register)) }
  func store(_ register: UInt8, _ value: UInt8) { ports.write8(UInt32(register), value) }
}

/// How long the case waits for a debugger to connect, and for its next byte.
private let debuggerPatience: UInt64 = 240_000_000_000
private let machinePatience: UInt64 = 10_000_000_000

private func wait(until deadline: UInt64) -> Bool {
  guestRelax()
  return guestBootNanoseconds() < deadline
}

private typealias Counts = InlineArray<64, UInt64>
private typealias Frame = UnsafeMutablePointer<UInt8>

private func framePC(_ frame: Frame) -> UInt64 {
  guard let span = architecture.registerSpan(architecture.programCounter) else { return 0 }
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < span.bytes {
    value |= UInt64(frame[Int(span.offset &+ index)]) << (index &* 8)
    index &+= 1
  }
  return value
}

private func setFramePC(_ frame: Frame, _ value: UInt64) {
  guard let span = architecture.registerSpan(architecture.programCounter) else { return }
  var index: UInt64 = 0
  while index < span.bytes {
    frame[Int(span.offset &+ index)] = UInt8(truncatingIfNeeded: value >> (index &* 8))
    index &+= 1
  }
}

/// Whether memory at `address` holds one of the architecture's break
/// instructions now.
private func holdsBreakInstruction(_ address: UInt64) -> Bool {
  var word: UInt32 = 0
  var index: UInt64 = 0
  while index < 4 {
    if let byte = guestDebugMemoryRead(address &+ index) { word |= UInt32(byte) << (index &* 8) }
    index &+= 1
  }
  switch architecture {
  case .aarch64: return word == 0xd420_0000
  case .x64: return word & 0xff == 0xcc
  case .rv64: return word & 0xffff == 0x9002 || word == 0x0010_0073
  }
}

/// What the capture's `stop` and `break` rows say, kept as values until the
/// heap has been judged.
private struct StopRecord {
  var threads: UInt64 = 0
  var counters = Counts(repeating: 0)
  var cellBefore: UInt64 = 0
  var cellAfter: UInt64 = 0
  var stalledThread: UInt64 = 0
  var packets: UInt64 = 0
  var hits: UInt64 = 0
  var steps: UInt64 = 0
  var interrupts: UInt64 = 0
}

/// How a processor's turn at serving the debugger ended.
private enum ServeEnd {
  /// The debugger let the machine run.
  case resumed
  /// The debugger asked the serving processor itself for one instruction.
  case ownStep
  case detached
  /// The debugger went silent; the connection was closed.
  case lost
}

/// The debugger connection of the image: the stop board, the breakpoints,
/// the protocol state and the serial line. Whichever processor stopped the
/// machine serves the debugger until it lets the machine run again, so all
/// of this is used by one processor at a time, the others being held.
private final class Stub {
  let board: DebugStopBoard
  var table: DebugBreakpointTable
  var transport = DebugTransport()
  let line: PolledSerial16550<SerialPorts>
  let cpus: Int
  let counters: UnsafeMutablePointer<UInt64>
  let packet: UnsafeMutablePointer<UInt8>
  /// The first processor's own registers: it is never interrupted, and
  /// holds itself between two polls of the line.
  let own: Frame
  /// Per processor: the registers of the break trap it is in, and whether
  /// the debugger asked it to leave that trap for a step.
  let trapFrames: UnsafeMutablePointer<Frame?>
  let leaving: UnsafeMutablePointer<Bool>

  var selected: UInt64 = 1
  /// The thread of the last `Hc`; zero when the debugger named none.
  var runThread: UInt64 = 0
  var lastStopped = 0
  var step = DebugStep()
  var stepCpu = -1
  var stepOwn = false
  var stepFromSite = false
  /// Every processor's count when the machine last stopped.
  var held = Counts(repeating: 0)
  var atResume = Counts(repeating: 0)

  var detached = false
  var lost = false
  var resumed = false
  var sendFailed = false
  var ranWhileStopped = false
  var breakpointsRestored = true
  var packets: UInt64 = 0
  var hits: UInt64 = 0
  var hitsAtBreakpoint: UInt64 = 0
  var steps: UInt64 = 0
  var exactSteps: UInt64 = 0
  var interrupts: UInt64 = 0
  var unreported: UInt64 = 0

  init(
    board: consuming DebugStopBoard, table: consuming DebugBreakpointTable,
    line: PolledSerial16550<SerialPorts>, cpus: Int, counters: UnsafeMutablePointer<UInt64>,
    packet: UnsafeMutablePointer<UInt8>, own: Frame, trapFrames: UnsafeMutablePointer<Frame?>,
    leaving: UnsafeMutablePointer<Bool>
  ) {
    self.trapFrames = trapFrames
    self.leaving = leaving
    self.board = board
    self.table = table
    self.line = line
    self.cpus = cpus
    self.counters = counters
    self.packet = packet
    self.own = own
  }

  func counts() -> Counts {
    var values = Counts(repeating: 0)
    var index = 0
    while index < cpus {
      values[index] = guestDebugLoad(counters + index)
      index &+= 1
    }
    return values
  }

  /// Workers whose count differs between the two samples.
  func moved(_ before: Counts, _ after: Counts) -> Int {
    var total = 0
    var index = 1
    while index < cpus {
      if before[index] != after[index] { total &+= 1 }
      index &+= 1
    }
    return total
  }

  func send(_ value: UInt8) {
    let deadline = guestBootNanoseconds() &+ machinePatience
    if !line.send(value, wait: { wait(until: deadline) }) { sendFailed = true }
  }

  func boardPC(_ cpu: Int) -> UInt64? {
    guard let span = architecture.registerSpan(architecture.programCounter) else { return nil }
    var value: UInt64 = 0
    var index: UInt64 = 0
    while index < span.bytes {
      guard let byte = board.registerByte(cpu: UInt32(cpu), offset: UInt32(span.offset &+ index))
      else { return nil }
      value |= UInt64(byte) << (index &* 8)
      index &+= 1
    }
    return value
  }

  func signal(_ cpu: UInt32) {
    // The first processor holds itself; the others are interrupted.
    if cpu != 0 { guestDebugStopSignal(actor: Int(cpu)) }
  }

  /// The machine is stopped by `cpu`, which tells the debugger.
  func report(stoppedBy cpu: Int) {
    held = counts()
    selected = UInt64(cpu &+ 1)
    lastStopped = cpu
    if !transport.machineStopped(thread: UInt64(cpu &+ 1), send: { self.send($0) }) {
      unreported &+= 1
    }
  }

  /// Ends the stop for a continue: the serving processor takes its
  /// registers back into `frame`.
  func resume(_ me: Int, _ frame: Frame?) -> Bool {
    atResume = counts()
    if moved(held, atResume) != 0 { ranWhileStopped = true }
    let deadline = guestBootNanoseconds() &+ machinePatience
    return board.resumeAll(
      from: UInt32(me), restore: { if let frame { frame[Int($0)] = $1 } },
      wait: { wait(until: deadline) })
  }

  /// The debugger leaves: its breakpoints and any step go back out of the
  /// image before the machine runs without it.
  func leave(_ me: Int, _ frame: Frame?) {
    if stepCpu >= 0 {
      let cpu = UInt32(stepCpu)
      _ = architecture.finishStep(
        step, register: { self.board.registerByte(cpu: cpu, offset: UInt32($0)) ?? 0 },
        setRegister: { self.board.setRegisterByte(cpu: cpu, offset: UInt32($0), $1) },
        write: { guestDebugCodeWrite($0, $1) })
      stepCpu = -1
    }
    if !table.clearAll(write: { guestDebugCodeWrite($0, $1) }) { breakpointsRestored = false }
    resumed = resume(me, frame)
  }

  /// The debugger's `s`: one instruction of the thread it named, or of the
  /// processor that stopped the machine.
  func armStep(_ me: Int, _ frame: Frame?) -> Bool {
    let cpu = runThread != 0 ? Int(runThread) &- 1 : lastStopped
    // The first processor runs no code a debugger steps: it polls the line.
    guard cpu >= 1, cpu < cpus, stepCpu < 0, let from = boardPC(cpu) else { return false }
    let slot = UInt32(cpu)
    let register: (UInt64) -> UInt8 = {
      self.board.registerByte(cpu: slot, offset: UInt32($0)) ?? 0
    }
    let setRegister: (UInt64, UInt8) -> Bool = {
      self.board.setRegisterByte(cpu: slot, offset: UInt32($0), $1)
    }
    guard
      let armed = architecture.armStep(
        register: register, setRegister: setRegister, read: { guestDebugMemoryRead($0) },
        write: { guestDebugCodeWrite($0, $1) }, breakpoints: table)
    else { return false }
    let before = counts()
    if moved(held, before) != 0 { ranWhileStopped = true }
    let started: Bool
    if cpu == me {
      if let frame {
        started = board.withdraw(from: slot) { frame[Int($0)] = $1 }
      } else {
        started = false
      }
    } else {
      started = board.step(cpu: slot, from: UInt32(me))
    }
    guard started else {
      _ = architecture.finishStep(
        armed, register: register, setRegister: setRegister,
        write: { guestDebugCodeWrite($0, $1) })
      return false
    }
    step = armed
    stepCpu = cpu
    stepOwn = cpu == me
    stepFromSite = from == guestDebugSpinSite
    steps &+= 1
    return true
  }

  /// The stepped processor is back on the board: the arming comes out, and
  /// the machine is judged. Nothing but that processor ran, and it ran one
  /// instruction: from the loop's store, its count changed by its step and
  /// it stands at the instruction after.
  func stepEnded() {
    let cpu = stepCpu
    let slot = UInt32(cpu)
    var exact = architecture.finishStep(
      step, register: { self.board.registerByte(cpu: slot, offset: UInt32($0)) ?? 0 },
      setRegister: { self.board.setRegisterByte(cpu: slot, offset: UInt32($0), $1) },
      write: { guestDebugCodeWrite($0, $1) })
    stepCpu = -1
    let now = counts()
    var index = 1
    while index < cpus {
      let expected = held[index] &+ (index == cpu && stepFromSite ? 1 : 0)
      if now[index] != expected { exact = false }
      index &+= 1
    }
    if stepFromSite, boardPC(cpu) != guestDebugSpinNext { exact = false }
    if exact { exactSteps &+= 1 }
    report(stoppedBy: cpu)
  }

  /// One byte from the debugger, on the processor `me` whose registers are
  /// in `frame` (none for the first processor).
  func receive(_ byte: UInt8, _ me: Int, _ frame: Frame?) -> DebugPacketResult? {
    transport.receive(
      byte,
      savePacketByte: { self.packet[Int($0)] = $1 },
      packetByte: { self.packet[Int($0)] },
      registerBytes: architecture.registerBytes,
      getRegisterByte: {
        self.board.registerByte(cpu: UInt32(self.selected &- 1), offset: UInt32($0)) ?? 0
      },
      setRegisterByte: {
        // The first processor's registers are shown, and a write to them
        // is refused: it runs the image, not the counting loop.
        self.selected != 1
          && self.board.setRegisterByte(
            cpu: UInt32(self.selected &- 1), offset: UInt32($0), $1)
      },
      readMemory: { self.table.readByte($0, memory: { guestDebugMemoryRead($0) }) },
      writeMemory: { self.table.writeByte($0, $1, memory: { guestDebugCodeWrite($0, $1) }) },
      continueAll: {
        if !self.resume(me, frame) { self.lost = true }
        return true
      },
      stepAll: { self.armStep(me, frame) },
      setBreakpoint: { type, address, kind in
        type == .software
          && self.table.set(
            address: address, kind: kind, read: { guestDebugMemoryRead($0) },
            write: { guestDebugCodeWrite($0, $1) })
      },
      clearBreakpoint: { type, address, kind in
        type == .software
          && self.table.clear(
            address: address, kind: kind, write: { guestDebugCodeWrite($0, $1) })
      },
      targetXmlBytes: architecture.targetXmlBytes,
      targetXmlByte: { architecture.targetXmlByte($0) },
      threadCount: UInt64(cpus),
      currentThread: selected,
      selectThread: {
        guard $0 >= 1, $0 <= UInt64(self.cpus) else { return false }
        self.selected = $0
        return true
      },
      registerSpan: { architecture.registerSpan($0) },
      selectRunThread: {
        guard $0 <= UInt64(self.cpus) else { return false }
        self.runThread = $0
        return true
      },
      resumeAll: {
        self.detached = true
        self.leave(me, frame)
      },
      send: { self.send($0) })
  }

  /// Serves the debugger from processor `me`, which stopped the machine,
  /// until the debugger lets the machine run or asks `me` itself to step.
  func serve(me: Int, frame: Frame?, first: UInt8? = nil) -> ServeEnd {
    var pending = first
    var deadline = guestBootNanoseconds() &+ debuggerPatience
    while guestBootNanoseconds() < deadline {
      // Another processor's step ends when it is held again.
      if stepCpu >= 0, !stepOwn, board.stepped(cpu: UInt32(stepCpu)) { stepEnded() }
      guard let byte = pending ?? line.receive() else {
        guestRelax()
        continue
      }
      pending = nil
      deadline = guestBootNanoseconds() &+ debuggerPatience
      guard let result = receive(byte, me, frame) else { continue }
      switch result {
      case .detached:
        packets &+= 1
        return .detached
      case .resumed:
        packets &+= 1
        return .resumed
      case .stepped:
        packets &+= 1
        if stepOwn { return .ownStep }
      case .interrupted:
        // During a step every processor but one is held already; the
        // step's own stop reply answers.
        break
      default:
        packets &+= 1
        if transport.stop.stopped, moved(held, counts()) != 0 { ranWhileStopped = true }
      }
    }
    // A debugger that went away without detaching: the machine runs on
    // without it, and the case fails on it.
    lost = true
    transport.disconnect { self.leave(me, frame) }
    return .lost
  }

  /// A processor that found the machine being stopped by another while it
  /// was in a break trap of its own: it is held for that stop with the
  /// registers it trapped with, and then leaves the trap.
  func waitOutStop(_ actor: Int, _ frame: Frame) {
    #if arch(x86_64)
      // The stop interrupt is not maskable: it arrives here and holds the
      // processor inside this loop, with the trap's registers. A step the
      // debugger asks of this processor meanwhile runs once the trap returns.
      while board.stopped, !leaving[actor] { guestRelax() }
    #else
      _ = board.hold(
        cpu: UInt32(actor), registers: { frame[Int($0)] }, restore: { frame[Int($0)] = $1 },
        relax: { guestRelax() })
      guestDebugStopInterruptDiscard()
    #endif
  }

  /// A counting processor's stop interrupt. One that arrives inside the
  /// processor's break trap holds it with the registers it trapped with:
  /// those are the processor's, as the debugger is to see and change them.
  func interrupted(_ actor: Int, _ frame: Frame) {
    let registers = trapFrames[actor] ?? frame
    let how = board.hold(
      cpu: UInt32(actor), registers: { registers[Int($0)] },
      restore: { registers[Int($0)] = $1 }, relax: { guestRelax() })
    if how == .step, registers != frame { leaving[actor] = true }
  }

  /// A counting processor's break-instruction or step trap. False when it
  /// is not the debugger's.
  func trapped(_ actor: Int, _ frame: Frame, _ trap: GuestDebugTrap) -> Bool {
    let slot = UInt32(actor)
    let pc = framePC(frame)
    if stepCpu == actor,
      architecture.stepEnded(step, singleStep: trap == .step, programCounter: pc)
    {
      if stepOwn {
        // This processor stopped the machine and stepped itself: it is
        // the stub's processor again.
        _ = board.publish(from: slot, registers: { frame[Int($0)] })
        stepEnded()
        _ = serve(me: actor, frame: frame)
        return true
      }
      let how = board.hold(
        cpu: slot, registers: { frame[Int($0)] }, restore: { frame[Int($0)] = $1 },
        relax: { guestRelax() })
      if how == .notStopped {
        // The debugger left during the step.
        _ = architecture.finishStep(
          step, register: { frame[Int($0)] },
          setRegister: {
            frame[Int($0)] = $1
            return true
          }, write: { guestDebugCodeWrite($0, $1) })
      }
      guestDebugStopInterruptDiscard()
      return true
    }
    if trap == .step {
      // A step trap no step of the debugger's asked for: the step state
      // goes back out of the processor's registers.
      return architecture.finishStep(
        DebugStep(), register: { frame[Int($0)] },
        setRegister: {
          frame[Int($0)] = $1
          return true
        }, write: { _, _ in true })
    }
    // Whose break instruction this is can be told only with the machine
    // stopped: until then another processor's stub may be changing the
    // breakpoints. The processor stands at the instruction meanwhile, and
    // executes whatever is there when it leaves the trap.
    let address = architecture == .x64 ? pc &- 1 : pc
    setFramePC(frame, address)
    leaving[actor] = false
    trapFrames[actor] = frame
    let deadline = guestBootNanoseconds() &+ machinePatience
    let stopped = board.stopAll(
      from: slot, registers: { frame[Int($0)] }, signal: { self.signal($0) },
      wait: { wait(until: deadline) })
    guard stopped else {
      // Another processor stopped the machine first.
      waitOutStop(actor, frame)
      trapFrames[actor] = nil
      return true
    }
    trapFrames[actor] = nil
    if table.contains(address) {
      hits &+= 1
      if boardPC(actor) == address { hitsAtBreakpoint &+= 1 }
      report(stoppedBy: actor)
      _ = serve(me: actor, frame: frame)
      return true
    }
    // Not a breakpoint now: the machine runs on.
    let resumeDeadline = guestBootNanoseconds() &+ machinePatience
    _ = board.resumeAll(
      from: slot, restore: { frame[Int($0)] = $1 }, wait: { wait(until: resumeDeadline) })
    // A break instruction the debugger has taken back since the processor
    // executed it: what was there before runs now. One that is still there
    // is not the debugger's.
    guard holdsBreakInstruction(address) else { return true }
    setFramePC(frame, pc)
    return false
  }
}

/// The first processor: waits for the debugger, stops the machine for it,
/// watches the line for the interrupt byte while the machine runs, and
/// judges the machine once the debugger has detached.
private func watch(
  _ checks: inout Observations, _ record: inout StopRecord, _ stub: Stub,
  ready: borrowing KernelAtomicUInt32
) {
  let cpus = stub.cpus
  var deadline = guestBootNanoseconds() &+ machinePatience
  while Int(ready.loadAcquire()) < cpus &- 1, wait(until: deadline) {}
  guard checks.expect(Int(ready.loadAcquire()) == cpus &- 1, "every other processor is counting")
  else { return }

  let first = stub.counts()
  deadline = guestBootNanoseconds() &+ machinePatience
  while stub.moved(first, stub.counts()) != cpus &- 1, wait(until: deadline) {}
  checks.expect(
    stub.moved(first, stub.counts()) == cpus &- 1, "every processor counts before the debugger")

  let cellBefore = guestBootNanoseconds() | 1 << 62
  guestDebugCellStore(cellBefore)
  // The loop's store as the image has it, to compare once the debugger left.
  var siteBefore: UInt64 = 0
  var index: UInt64 = 0
  while index < 8 {
    siteBefore |= UInt64(guestDebugMemoryRead(guestDebugSpinSite &+ index) ?? 0) << (index &* 8)
    index &+= 1
  }

  // The connection is the debugger's first byte.
  deadline = guestBootNanoseconds() &+ debuggerPatience
  var pending: UInt8? = nil
  while pending == nil, wait(until: deadline) { pending = stub.line.receive() }
  guard checks.expect(pending != nil, "a debugger connected on the serial line") else { return }

  func stopFromHere() -> Bool {
    let stopDeadline = guestBootNanoseconds() &+ machinePatience
    guestDebugCapture(stub.own)
    return stub.board.stopAll(
      from: 0, registers: { stub.own[Int($0)] }, signal: { stub.signal($0) },
      wait: { wait(until: stopDeadline) })
  }
  let connected = stub.transport.connect(verifiedDebug: true, exclusiveTransport: true) {
    stopFromHere()
  }
  guard checks.expect(connected, "the connection stopped every processor") else { return }
  stub.held = stub.counts()
  checks.expect(
    Int(stub.board.parkedProcessors) == cpus &- 1,
    "every other processor is held on the stop board")
  // A second connection cannot take the stopped machine.
  let refusedSecondStop =
    !stub.board.stopAll(from: 0, registers: { _ in 0 }, signal: { _ in }, wait: { false })
    && stub.board.stopped && Int(stub.board.parkedProcessors) == cpus &- 1
  checks.expect(refusedSecondStop, "a stopped machine is not stopped a second time")

  // Where each processor stopped, for the host to hold the debugger to.
  record.threads = UInt64(cpus)
  record.cellBefore = cellBefore
  var cpu = 0
  var counted = true
  while cpu < cpus {
    if let counter = stub.boardPC(cpu) {
      record.counters[cpu] = counter
    } else {
      counted = false
    }
    cpu &+= 1
  }
  checks.expect(counted, "every held processor published its registers")

  var end = stub.serve(me: 0, frame: nil, first: pending)
  // The machine runs: this processor watches the line for the interrupt
  // byte, and holds itself whenever another processor stops the machine
  // at a breakpoint and serves the debugger from there.
  deadline = guestBootNanoseconds() &+ debuggerPatience &* 4
  while end == .resumed, !stub.detached, !stub.lost, guestBootNanoseconds() < deadline {
    if stub.board.stopped {
      guestDebugCapture(stub.own)
      _ = stub.board.hold(
        cpu: 0, registers: { stub.own[Int($0)] }, restore: { _, _ in },
        relax: { guestRelax() })
      continue
    }
    guard let byte = stub.line.receive() else {
      guestRelax()
      continue
    }
    guard case .interrupted = stub.receive(byte, 0, nil) else { continue }
    // Lost to a processor at a breakpoint: that stop answers the debugger.
    guard stopFromHere() else { continue }
    stub.interrupts &+= 1
    stub.report(stoppedBy: 0)
    end = stub.serve(me: 0, frame: nil)
  }
  if !stub.detached, !stub.lost {
    // Nobody is serving a debugger that never detached.
    stub.lost = true
    if stub.board.stopped {
      _ = stub.board.hold(
        cpu: 0, registers: { stub.own[Int($0)] }, restore: { _, _ in },
        relax: { guestRelax() })
    }
  }
  let cellAfter = guestDebugCell()
  record.cellAfter = cellAfter
  var siteAfter: UInt64 = 0
  index = 0
  while index < 8 {
    siteAfter |= UInt64(guestDebugMemoryRead(guestDebugSpinSite &+ index) ?? 0) << (index &* 8)
    index &+= 1
  }

  checks.expect(stub.detached && !stub.lost, "the debugger detached")
  checks.expect(!stub.sendFailed, "every reply reached the serial line")
  checks.expect(stub.packets >= 8, "the debugger held a conversation with the stub")
  checks.expect(!stub.ranWhileStopped, "no processor ran while the machine was stopped")
  checks.expect(stub.resumed, "the detach resumed every processor")
  checks.expect(
    !stub.board.stopped && stub.board.parkedProcessors == 0,
    "no processor is held after the detach")
  checks.expect(cellAfter != cellBefore, "the debugger's memory write changed the image's memory")

  // Breakpoints, steps and the interrupt byte.
  checks.expect(stub.hits >= 1, "a processor stopped the machine at a breakpoint")
  checks.expect(
    stub.hitsAtBreakpoint == stub.hits,
    "a processor at a breakpoint reports the breakpoint's address")
  checks.expect(stub.steps >= 1, "the debugger stepped a processor")
  checks.expect(
    stub.exactSteps == stub.steps,
    "a step ran one instruction of one processor and nothing of the others")
  checks.expect(stub.interrupts >= 1, "the interrupt byte stopped the running machine")
  checks.expect(stub.unreported == 0, "every stop was reported to the debugger")
  checks.expect(
    stub.breakpointsRestored && stub.table.count == 0 && siteAfter == siteBefore,
    "the image's code is as it was once the debugger has left")
  record.hits = stub.hits
  record.steps = stub.steps
  record.interrupts = stub.interrupts

  // After the detach every processor counts again, except that one counts
  // by the step the debugger left in its register: zero.
  var stalled = 0
  var stalledThread: UInt64 = 0
  var ranAgain = 0
  if stub.detached, stub.resumed {
    let counters0 = stub.atResume
    deadline = guestBootNanoseconds() &+ machinePatience
    while stub.moved(counters0, stub.counts()) < cpus &- 2, wait(until: deadline) {}
    // Long enough for a processor that counts at all to show it.
    guestStall(microseconds: 200_000)
    let later = stub.counts()
    var index = 1
    while index < cpus {
      if later[index] == counters0[index] {
        stalled &+= 1
        stalledThread = UInt64(index &+ 1)
      } else {
        ranAgain &+= 1
      }
      index &+= 1
    }
  }
  record.stalledThread = stalledThread
  record.packets = stub.packets
  checks.expect(ranAgain == cpus &- 2, "the processors the debugger left alone count again")
  checks.expect(
    stalled == 1, "the processor whose register the debugger wrote resumed with that register")
}

private func stopAll(_ context: inout CaseContext) {
  let cpus = context.actors
  var record = StopRecord()
  measured(&context) { checks in
    guard checks.expect(cpus >= 3 && cpus <= 64, "the machine has processors to stop"),
      checks.expect(guestLowPowerPrepare(), "the Boot clock is running")
    else { return }
    // A 16550-compatible serial controller on the root bus.
    guard let host = guestPciHost(),
      let function = host.first(where: { $0.classCode == 0x07_0002 }),
      let ports = function.ports(0),
      let line = PolledSerial16550(registers: SerialPorts(ports: ports), divisor: 1)
    else {
      checks.fail("the machine has a serial line for the debugger")
      return
    }
    guard
      let bytes = DebugStopBoard.regionBytes(
        cpus: UInt32(cpus), registerBytes: guestDebugRegisterBytes)
    else {
      checks.fail("the stop board holds the machine's processors")
      return
    }
    let region = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: 8)
    defer { region.deallocate() }
    guard
      let board = DebugStopBoard(
        region: region, bytes: bytes, cpus: UInt32(cpus), registerBytes: guestDebugRegisterBytes)
    else {
      checks.fail("the stop board holds the machine's processors")
      return
    }
    guard let tableBytes = DebugBreakpointTable.regionBytes(breakpoints: 64) else {
      checks.fail("the breakpoint table has memory")
      return
    }
    let tableRegion = UnsafeMutableRawPointer.allocate(byteCount: Int(tableBytes), alignment: 8)
    defer { tableRegion.deallocate() }
    guard
      let table = DebugBreakpointTable(
        region: tableRegion, bytes: tableBytes, breakpoints: 64, architecture: architecture)
    else {
      checks.fail("the breakpoint table has memory")
      return
    }
    let counters = UnsafeMutablePointer<UInt64>.allocate(capacity: cpus)
    defer { counters.deallocate() }
    counters.initialize(repeating: 0, count: cpus)
    // The stub's own registers, and the debugger's packet.
    let own = UnsafeMutablePointer<UInt8>.allocate(capacity: 288)
    defer { own.deallocate() }
    own.initialize(repeating: 0, count: 288)
    let packet = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    defer { packet.deallocate() }
    packet.initialize(repeating: 0, count: 4096)
    let trapFrames = UnsafeMutablePointer<Frame?>.allocate(capacity: cpus)
    defer { trapFrames.deallocate() }
    trapFrames.initialize(repeating: nil, count: cpus)
    let leaving = UnsafeMutablePointer<Bool>.allocate(capacity: cpus)
    defer { leaving.deallocate() }
    leaving.initialize(repeating: false, count: cpus)
    let stub = Stub(
      board: board, table: table, line: line, cpus: cpus, counters: counters, packet: packet,
      own: own, trapFrames: trapFrames, leaving: leaving)
    let quit = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    defer { quit.deallocate() }
    quit.initialize(to: 0)
    let ready = KernelAtomicUInt32(0)
    let unopened = KernelAtomicUInt32(0)
    let strays = guestDebugStrayStops()

    let installed = guestDebugStopSession(
      stopped: { actor, frame in stub.interrupted(actor, frame) },
      trapped: { actor, frame, trap in stub.trapped(actor, frame, trap) }
    ) {
      guestConcurrently(actors: cpus) { actor in
        if actor == 0 {
          watch(&checks, &record, stub, ready: ready)
          guestRegisterWrite32(UInt64(UInt(bitPattern: quit)), 1)
        } else if !guestDebugSpin(
          actor: actor, counter: counters + actor, quit: quit, step: 1,
          ready: { _ = ready.wrappingAddRelease(1) })
        {
          _ = unopened.wrappingAddRelease(1)
        }
      }
    }
    checks.expect(installed, "the stop interrupt was installed")
    checks.expect(unopened.loadAcquire() == 0, "every processor opened its stop interrupt")
    checks.expect(guestDebugStrayStops() == strays, "no stop interrupt reached an idle processor")
  }
  // `stop threads <n> pc <one per thread> cell <before> <after> stalled
  // <thread> packets <n>`, tab-separated.
  context.capture.text("stop\tthreads\t")
  context.capture.decimal(record.threads)
  context.capture.text("\tpc")
  var thread = 0
  while thread < Int(record.threads) {
    context.capture.byte(9)
    context.capture.decimal(record.counters[thread])
    thread &+= 1
  }
  context.capture.text("\tcell\t")
  context.capture.decimal(record.cellBefore)
  context.capture.byte(9)
  context.capture.decimal(record.cellAfter)
  context.capture.text("\tstalled\t")
  context.capture.decimal(record.stalledThread)
  context.capture.text("\tpackets\t")
  context.capture.decimal(record.packets)
  context.capture.byte(10)
  // `break site <address> next <address> hits <n> steps <n> interrupts <n>`.
  context.capture.text("break\tsite\t")
  context.capture.decimal(guestDebugSpinSite)
  context.capture.text("\tnext\t")
  context.capture.decimal(guestDebugSpinNext)
  context.capture.text("\thits\t")
  context.capture.decimal(record.hits)
  context.capture.text("\tsteps\t")
  context.capture.decimal(record.steps)
  context.capture.text("\tinterrupts\t")
  context.capture.decimal(record.interrupts)
  context.capture.byte(10)
  context.completeBehavior()
}

func debugStopCases() -> [GuestCase] {
  [
    GuestCase("trace.stop-all") { context in
      measuredCaseBehavior(
        &context, rowKind: "trace-behavior", health: "tarwin-trace-health",
        behavior: "stop-all", stopAll)
    }
  ]
}
