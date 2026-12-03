import GuestPlatform
import GuestSuite
import KCore
import TarwinDebugImage

// `trace.stop-all` (§28.5): the debug image's debugger stub on a serial line,
// with a debugger on the other end. "It stops all CPUs while connected."
//
// The image is the composition here. Every processor but the first counts in
// a loop with its stop interrupt open. The first serves the stub on a PCI
// 16550 serial port by polling: the first byte from the debugger is the
// connection, and before any packet is answered every other processor is
// interrupted and held on the stop board with its registers. The debugger
// then sees one thread per processor, reads each one's registers and the
// image's memory, writes memory and one processor's register, and detaches,
// which resumes the machine.
//
// The case observes what only the machine can: no processor counted between
// the stop and the detach, every one counts again after it, exactly one
// counts differently (the one whose step register the debugger zeroed), and
// the memory the debugger wrote changed. What the debugger saw is judged on
// the host (check-stop-guest.sh), which holds LLDB's log to the capture's
// `stop` row: the threads, each thread's program counter, the bytes of the
// cell before and after.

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

private func programCounter(_ board: borrowing DebugStopBoard, _ cpu: UInt32) -> UInt64? {
  guard let span = architecture.registerSpan(architecture.programCounter) else { return nil }
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < span.bytes {
    guard let byte = board.registerByte(cpu: cpu, offset: UInt32(span.offset &+ index)) else {
      return nil
    }
    value |= UInt64(byte) << (index &* 8)
    index &+= 1
  }
  return value
}

/// What the capture's `stop` row says, kept as values until the heap has
/// been judged.
private struct StopRecord {
  var threads: UInt64 = 0
  var counters = InlineArray<64, UInt64>(repeating: 0)
  var cellBefore: UInt64 = 0
  var cellAfter: UInt64 = 0
  var stalledThread: UInt64 = 0
  var packets: UInt64 = 0
}

/// The stub's processor: waits for the debugger, serves it, and judges the
/// machine once it has detached.
private func serve(
  _ checks: inout Observations, _ record: inout StopRecord,
  line: PolledSerial16550<SerialPorts>, board: borrowing DebugStopBoard, cpus: Int,
  counters: UnsafeMutablePointer<UInt64>, ready: borrowing KernelAtomicUInt32
) {
  var deadline = guestBootNanoseconds() &+ machinePatience
  while Int(ready.loadAcquire()) < cpus &- 1, wait(until: deadline) {}
  guard checks.expect(Int(ready.loadAcquire()) == cpus &- 1, "every other processor is counting")
  else { return }

  func counts() -> [UInt64] {
    var values: [UInt64] = []
    var index = 0
    while index < cpus {
      values.append(guestDebugLoad(counters + index))
      index &+= 1
    }
    return values
  }
  /// Workers whose count differs between the two samples.
  func moved(_ before: [UInt64], _ after: [UInt64]) -> Int {
    var total = 0
    var index = 1
    while index < cpus {
      if before[index] != after[index] { total &+= 1 }
      index &+= 1
    }
    return total
  }

  let first = counts()
  deadline = guestBootNanoseconds() &+ machinePatience
  while moved(first, counts()) != cpus &- 1, wait(until: deadline) {}
  checks.expect(moved(first, counts()) == cpus &- 1, "every processor counts before the debugger")

  // The stub's own registers, as they are when it starts serving.
  let own = UnsafeMutablePointer<UInt8>.allocate(capacity: 288)
  defer { own.deallocate() }
  own.initialize(repeating: 0, count: 288)
  let packet = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
  defer { packet.deallocate() }
  packet.initialize(repeating: 0, count: 4096)

  let cellBefore = guestBootNanoseconds() | 1 << 62
  guestDebugCellStore(cellBefore)

  var transport = DebugTransport()
  var selected: UInt64 = 1
  var held: [UInt64] = []
  var ranWhileConnected = false
  var packets: UInt64 = 0
  var resumed = false
  var sendFailed = false
  var refusedSecondStop = false
  var counters0: [UInt64] = []

  // The connection is the debugger's first byte.
  deadline = guestBootNanoseconds() &+ debuggerPatience
  var pending: UInt8? = nil
  while pending == nil, wait(until: deadline) { pending = line.receive() }
  guard checks.expect(pending != nil, "a debugger connected on the serial line") else { return }

  let stopDeadline = guestBootNanoseconds() &+ machinePatience
  let connected = transport.connect(verifiedDebug: true, exclusiveTransport: true) {
    guestDebugCapture(own)
    return board.stopAll(
      from: 0, registers: { own[Int($0)] },
      signal: { guestDebugStopSignal(actor: Int($0)) },
      wait: { wait(until: stopDeadline) })
  }
  guard checks.expect(connected, "the connection stopped every processor") else { return }
  held = counts()
  checks.expect(
    Int(board.parkedProcessors) == cpus &- 1, "every other processor is held on the stop board")
  // A second connection cannot take the stopped machine.
  refusedSecondStop =
    !board.stopAll(from: 0, registers: { _ in 0 }, signal: { _ in }, wait: { false })
    && board.stopped && Int(board.parkedProcessors) == cpus &- 1
  checks.expect(refusedSecondStop, "a stopped machine is not stopped a second time")

  // Where each processor stopped, for the host to hold the debugger to.
  record.threads = UInt64(cpus)
  record.cellBefore = cellBefore
  var cpu: UInt32 = 0
  var counted = true
  while cpu < UInt32(cpus) {
    if let counter = programCounter(board, cpu) {
      record.counters[Int(cpu)] = counter
    } else {
      counted = false
    }
    cpu &+= 1
  }
  checks.expect(counted, "every held processor published its registers")

  deadline = guestBootNanoseconds() &+ debuggerPatience
  var detached = false
  while !detached, guestBootNanoseconds() < deadline {
    guard let byte = pending ?? line.receive() else {
      guestRelax()
      continue
    }
    pending = nil
    deadline = guestBootNanoseconds() &+ debuggerPatience
    let result = transport.receive(
      byte,
      savePacketByte: { packet[Int($0)] = $1 },
      packetByte: { packet[Int($0)] },
      registerBytes: architecture.registerBytes,
      getRegisterByte: {
        board.registerByte(cpu: UInt32(selected &- 1), offset: UInt32($0)) ?? 0
      },
      setRegisterByte: {
        // The stub's own processor is running the stub: its registers are
        // shown, and a write to them is refused.
        selected != 1
          && board.setRegisterByte(cpu: UInt32(selected &- 1), offset: UInt32($0), $1)
      },
      readMemory: { guestDebugMemoryRead($0) },
      writeMemory: { guestDebugMemoryWrite($0, $1) },
      // No breakpoint or step support is composed here, so nothing would
      // stop a machine the debugger let run: both are refused.
      continueAll: { false },
      stepAll: { false },
      targetXmlBytes: architecture.targetXmlBytes,
      targetXmlByte: { architecture.targetXmlByte($0) },
      threadCount: UInt64(cpus),
      currentThread: selected,
      selectThread: {
        guard $0 >= 1, $0 <= UInt64(cpus) else { return false }
        selected = $0
        return true
      },
      registerSpan: { architecture.registerSpan($0) },
      resumeAll: {
        // The last look at the machine before it runs again.
        counters0 = counts()
        if moved(held, counters0) != 0 { ranWhileConnected = true }
        let resumeDeadline = guestBootNanoseconds() &+ machinePatience
        resumed = board.resumeAll(from: 0, wait: { wait(until: resumeDeadline) })
      },
      send: { value in
        let sendDeadline = guestBootNanoseconds() &+ machinePatience
        if !line.send(value, wait: { wait(until: sendDeadline) }) { sendFailed = true }
      })
    if let result {
      packets &+= 1
      if case .detached = result {
        detached = true
      } else if moved(held, counts()) != 0 {
        ranWhileConnected = true
      }
    }
  }
  if !detached {
    // A debugger that went away without detaching: the machine is resumed
    // all the same, and the case fails on it.
    transport.disconnect {
      let resumeDeadline = guestBootNanoseconds() &+ machinePatience
      resumed = board.resumeAll(from: 0, wait: { wait(until: resumeDeadline) })
    }
  }
  let cellAfter = guestDebugCell()
  record.cellAfter = cellAfter

  checks.expect(detached, "the debugger detached")
  checks.expect(!sendFailed, "every reply reached the serial line")
  checks.expect(packets >= 8, "the debugger held a conversation with the stub")
  checks.expect(!ranWhileConnected, "no processor ran while the debugger was connected")
  checks.expect(resumed, "the detach resumed every processor")
  checks.expect(!board.stopped && board.parkedProcessors == 0, "no processor is held after the detach")
  checks.expect(cellAfter != cellBefore, "the debugger's memory write changed the image's memory")

  // After the detach every processor counts again, except that one counts
  // by the step the debugger left in its register: zero.
  var stalled = 0
  var stalledThread: UInt64 = 0
  var ranAgain = 0
  if detached, resumed {
    deadline = guestBootNanoseconds() &+ machinePatience
    while moved(counters0, counts()) < cpus &- 2, wait(until: deadline) {}
    // Long enough for a processor that counts at all to show it.
    guestStall(microseconds: 200_000)
    let later = counts()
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
  record.packets = packets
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
    let counters = UnsafeMutablePointer<UInt64>.allocate(capacity: cpus)
    defer { counters.deallocate() }
    counters.initialize(repeating: 0, count: cpus)
    let quit = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    defer { quit.deallocate() }
    quit.initialize(to: 0)
    let ready = KernelAtomicUInt32(0)
    let unopened = KernelAtomicUInt32(0)
    let strays = guestDebugStrayStops()

    let installed = guestDebugStopSession(
      stopped: { actor, frame in
        _ = board.park(
          cpu: UInt32(actor),
          registers: { frame[Int($0)] },
          restore: { frame[Int($0)] = $1 },
          relax: { guestRelax() })
      }
    ) {
      guestConcurrently(actors: cpus) { actor in
        if actor == 0 {
          serve(
            &checks, &record, line: line, board: board, cpus: cpus, counters: counters,
            ready: ready)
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
}

func debugStopCases() -> [GuestCase] {
  [GuestCase("trace.stop-all") { context in stopAll(&context) }]
}
