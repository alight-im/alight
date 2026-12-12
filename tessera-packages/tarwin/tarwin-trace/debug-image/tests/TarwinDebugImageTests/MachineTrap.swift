import Foundation
import Synchronization
import Testing

@testable import TarwinDebugImage

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func machineTrapNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
}

private func machineTrapWait() -> () -> Bool {
  let deadline = machineTrapNanoseconds() + 2_000_000_000
  return {
    sched_yield()
    return machineTrapNanoseconds() < deadline
  }
}

private func machineTrapRegisters(pc: UInt64, flags: UInt8 = 0) -> (UInt32) -> UInt8 {
  guard let span = DebugTargetArchitecture.x64.registerSpan(
    DebugTargetArchitecture.x64.programCounter)
  else { return { _ in 0 } }
  return { offset in
    if offset == 137 { return flags }
    guard UInt64(offset) >= span.offset, UInt64(offset) < span.offset + span.bytes else { return 0 }
    return UInt8(truncatingIfNeeded: pc >> ((UInt64(offset) - span.offset) * 8))
  }
}

/// A two-processor stopped-machine model. CPU zero is a real parked thread;
/// the test actor is CPU one, so `stopAll(from: 1)` exercises the same
/// ownership split a breakpoint trap on a non-polling processor has in a
/// kernel image.
private final class MachineTrapMachine: @unchecked Sendable {
  let boardRegion: UnsafeMutableRawPointer
  let breakpointRegion: UnsafeMutableRawPointer
  let board: DebugStopBoard
  var table: DebugBreakpointTable
  let signalZero = Atomic<Bool>(false)
  let signalOne = Atomic<Bool>(false)
  let signalZeroPC = Atomic<UInt64>(0)
  let signalOnePC = Atomic<UInt64>(0)
  let quit = Atomic<Bool>(false)
  let finished = Atomic<Bool>(false)
  let counter = Atomic<UInt64>(0)
  var memory: [UInt64: UInt8] = [:]

  init() {
    let registerBytes = UInt32(DebugTargetArchitecture.x64.registerBytes)
    let boardBytes = DebugStopBoard.regionBytes(cpus: 2, registerBytes: registerBytes)!
    boardRegion = .allocate(byteCount: Int(boardBytes), alignment: 8)
    board = DebugStopBoard(
      region: boardRegion, bytes: boardBytes, cpus: 2, registerBytes: registerBytes)!
    let tableBytes = DebugBreakpointTable.regionBytes(breakpoints: 8)!
    breakpointRegion = .allocate(byteCount: Int(tableBytes), alignment: 8)
    table = DebugBreakpointTable(
      region: breakpointRegion, bytes: tableBytes, breakpoints: 8, architecture: .x64)!
  }

  deinit {
    boardRegion.deallocate()
    breakpointRegion.deallocate()
  }

  private func holdModel(cpu: UInt32) {
    var flags: UInt8 = 0
    while true {
      let interruptedPC = cpu == 0
        ? signalZeroPC.load(ordering: .acquiring)
        : signalOnePC.load(ordering: .acquiring)
      let interrupted = machineTrapRegisters(pc: interruptedPC, flags: flags)
      let outcome = board.hold(
        cpu: cpu,
        registers: interrupted,
        restore: { offset, byte in if offset == 137 { flags = byte } },
        relax: { sched_yield() })
      guard outcome == .step else { return }
      // A board step return is the processor leaving its intercept for one
      // model instruction. The x64 step flag is in the restored register set;
      // the following trap enters hold again with that flag consumed.
      if flags & 1 != 0 { counter.add(1, ordering: .relaxed) }
      flags = 0
    }
  }

  func start() {
    Thread { [self] in
      while !quit.load(ordering: .acquiring) {
        if signalZero.exchange(false, ordering: .acquiringAndReleasing) {
          holdModel(cpu: 0)
        } else if signalOne.exchange(false, ordering: .acquiringAndReleasing) {
          holdModel(cpu: 1)
        } else {
          sched_yield()
        }
      }
      finished.store(true, ordering: .releasing)
    }.start()
  }

  func stop(owner: UInt32, pc: UInt64) -> Bool {
    board.stopAll(
      from: owner, registers: machineTrapRegisters(pc: pc),
      signal: { cpu in
        if cpu == 0 {
          signalZeroPC.store(pc, ordering: .releasing)
          signalZero.store(true, ordering: .releasing)
        }
        if cpu == 1 {
          signalOnePC.store(pc, ordering: .releasing)
          signalOne.store(true, ordering: .releasing)
        }
      }, wait: machineTrapWait())
  }

  func readMemory(_ address: UInt64) -> UInt8? {
    memory[address] ?? 0
  }

  func writeMemory(_ address: UInt64, _ byte: UInt8) -> Bool {
    memory[address] = byte
    return true
  }

  func readRegister(cpu: UInt32, offset: UInt64) -> UInt8 {
    guard let narrow = UInt32(exactly: offset) else { return 0 }
    return board.registerByte(cpu: cpu, offset: narrow) ?? 0
  }

  func writeRegister(cpu: UInt32, offset: UInt64, byte: UInt8) -> Bool {
    guard let narrow = UInt32(exactly: offset) else { return false }
    return board.setRegisterByte(cpu: cpu, offset: narrow, byte)
  }

  func shutDown() {
    quit.store(true, ordering: .releasing)
    while !finished.load(ordering: .acquiring) { sched_yield() }
  }
}

/// Heap owner of a one-processor trap board. Capturing this copyable owner
/// in architecture callbacks preserves the same ownership rule the kernel
/// image has: noncopyable pinned board memory is never itself captured.
private final class MachineTrapSingleMachine {
  let boardRegion: UnsafeMutableRawPointer
  let tableRegion: UnsafeMutableRawPointer
  let board: DebugStopBoard
  var table: DebugBreakpointTable

  init() {
    let registerBytes = UInt32(DebugTargetArchitecture.x64.registerBytes)
    let boardBytes = DebugStopBoard.regionBytes(cpus: 1, registerBytes: registerBytes)!
    boardRegion = .allocate(byteCount: Int(boardBytes), alignment: 8)
    board = DebugStopBoard(
      region: boardRegion, bytes: boardBytes, cpus: 1, registerBytes: registerBytes)!
    let tableBytes = DebugBreakpointTable.regionBytes(breakpoints: 2)!
    tableRegion = .allocate(byteCount: Int(tableBytes), alignment: 8)
    table = DebugBreakpointTable(
      region: tableRegion, bytes: tableBytes, breakpoints: 2, architecture: .x64)!
  }

  deinit {
    boardRegion.deallocate()
    tableRegion.deallocate()
  }

  func readRegister(cpu: UInt32, offset: UInt64) -> UInt8 {
    guard cpu == 0, let narrow = UInt32(exactly: offset) else { return 0 }
    return board.registerByte(cpu: 0, offset: narrow) ?? 0
  }

  func writeRegister(cpu: UInt32, offset: UInt64, byte: UInt8) -> Bool {
    guard cpu == 0, let narrow = UInt32(exactly: offset) else { return false }
    return board.setRegisterByte(cpu: 0, offset: narrow, byte)
  }
}

private func framed(_ text: String) -> [UInt8] {
  let payload = Array(text.utf8)
  var sum: UInt64 = 0
  for byte in payload { sum = (sum + UInt64(byte)) & 255 }
  return [36] + payload + [35, digit(sum >> 4), digit(sum & 15)]
}

private func feed(
  _ bytes: [UInt8], _ transport: inout DebugTransport,
  continueAll: @escaping () -> Bool,
  stepAll: @escaping () -> Bool = { false },
  threadCount: UInt64 = 1,
  send: @escaping (UInt8) -> Void
) -> DebugPacketResult? {
  var packet = [UInt8](repeating: 0, count: 4096)
  var result: DebugPacketResult?
  for byte in bytes {
    if let answered = transport.receive(
      byte,
      savePacketByte: { packet[Int($0)] = $1 },
      packetByte: { packet[Int($0)] },
      registerBytes: DebugTargetArchitecture.x64.registerBytes,
      getRegisterByte: { _ in 0 },
      setRegisterByte: { _, _ in true },
      readMemory: { _ in 0 },
      writeMemory: { _, _ in true },
      continueAll: continueAll,
      stepAll: stepAll,
      threadCount: threadCount,
      resumeAll: {},
      send: send)
    {
      result = answered
    }
  }
  return result
}

@Test func machineTrapPublishesBreakpointFromItsOwningProcessor() throws {
  let machine = MachineTrapMachine()
  machine.start()
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 2, stopper: 0))
  #expect(machine.stop(owner: 0, pc: 0))
  let firstOwner = machine.board.stoppingProcessor
  #expect(firstOwner == 0)

  var transport = DebugTransport()
  let connected = transport.connect(
    verifiedDebug: true, exclusiveTransport: true,
    stopAll: { control.adoptStoppingProcessor(0, board: machine.board) })
  #expect(connected)
  // The connection started stopped; a protocol continue makes the session's
  // machine-running state real before the trap can be reported. Plant the
  // breakpoint while every processor is stopped, as the protocol does.
  let breakAddress = UInt64(0xffff_8000_0000_0100)
  let inserted = control.setBreakpoint(
    .software, address: breakAddress, kind: 1,
    board: machine.board, breakpoints: &machine.table,
    readMemory: { machine.readMemory($0) },
    writeMemory: { machine.writeMemory($0, $1) })
  #expect(inserted)
  var output: [UInt8] = []
  let negotiated = feed(
    framed("QListThreadsInStopReply"), &transport,
    continueAll: { false }, threadCount: 2, send: { output.append($0) })
  #expect(negotiated == .replied)
  output.removeAll()
  let continued = feed(
    [36, 99, 35, 54, 51], &transport,
    continueAll: {
      control.continueMachine(
        board: machine.board, restoreOwn: { _, _ in }, wait: machineTrapWait())
    }, send: { output.append($0) })
  #expect(continued == .resumed)
  let stoppedAfterContinue = machine.board.stopped
  #expect(!stoppedAfterContinue)
  let runningOwner = machine.board.stoppingProcessor
  #expect(runningOwner == nil)

  // A breakpoint trap on processor one wins the next stop and serves the
  // debugger. Processor zero is real parked evidence, not a fabricated
  // ownership claim.
  #expect(machine.stop(owner: 1, pc: breakAddress + 1))
  let originalStopper = control.stopper
  let trap = debugMachineTrap(
    cpu: 1, programCounter: breakAddress + 1, singleStep: false,
    trapRegisters: machineTrapRegisters(pc: breakAddress + 1),
    transport: &transport, control: &control,
    board: machine.board, breakpoints: &machine.table,
    readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in
      machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
    },
    writeMemory: { machine.writeMemory($0, $1) }, restoreOwn: { _, _ in },
    resumeWait: machineTrapWait(), send: { output.append($0) })
  #expect(trap == .reported)
  #expect(originalStopper == 0)
  #expect(control.stopper == 1)
  #expect(control.currentThread == 2 && control.runThread == 2)
  #expect(String(decoding: output, as: UTF8.self).contains("swbreak"))
  #expect(
    String(decoding: output, as: UTF8.self).contains(
      "threads:1,2;thread-pcs:\(String(breakAddress + 1, radix: 16)),\(String(breakAddress, radix: 16));"))
  if let pcSpan = DebugTargetArchitecture.x64.registerSpan(
    DebugTargetArchitecture.x64.programCounter)
  {
    var normalizedPC: UInt64 = 0
    for byte in 0..<pcSpan.bytes {
      normalizedPC |= UInt64(machine.readRegister(cpu: 1, offset: pcSpan.offset + byte))
        << (byte * 8)
    }
    #expect(normalizedPC == breakAddress)
  } else {
    Issue.record("x64 has no program-counter span")
  }

  // CPU zero is only a participant in this stop. It cannot emit a second
  // stop or take ownership of the debugger.
  let bytesBefore = output.count
  let joined = debugMachineTrap(
    cpu: 0, programCounter: 0, singleStep: false,
    trapRegisters: machineTrapRegisters(pc: 0),
    transport: &transport, control: &control,
    board: machine.board, breakpoints: &machine.table,
    readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in
      machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
    },
    writeMemory: { _, _ in true }, restoreOwn: { _, _ in },
    resumeWait: machineTrapWait(), send: { output.append($0) })
  #expect(joined == .waiting)
  #expect(output.count == bytesBefore)

  _ = control.resumeAfterDisconnect(
    board: machine.board, breakpoints: &machine.table,
    restoreOwn: { _, _ in }, wait: machineTrapWait(),
    writeMemory: { machine.writeMemory($0, $1) })
  #expect(machine.memory[breakAddress] == 0)
  machine.shutDown()
}

@Test func machineTrapReportsExactHardwareWatchpointCause() throws {
  let machine = MachineTrapSingleMachine()
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  var transport = DebugTransport()
  let connected = transport.connect(
    verifiedDebug: true, exclusiveTransport: true,
    stopAll: {
      control.stopForConnection(
        board: machine.board, registers: machineTrapRegisters(pc: 0), signal: { _ in }, wait: { true })
    })
  #expect(connected)

  var output: [UInt8] = []
  let continued = feed(
    [36, 99, 35, 54, 51], &transport,
    continueAll: {
      control.continueMachine(board: machine.board, restoreOwn: { _, _ in }, wait: { true })
    }, send: { output.append($0) })
  #expect(continued == .resumed)
  let trapPC = UInt64(0xffff_8000_0000_0200)
  let stoppedForTrap = machine.board.stopAll(
    from: 0, registers: machineTrapRegisters(pc: trapPC), signal: { _ in }, wait: { true })
  #expect(stoppedForTrap)
  output.removeAll()

  let watched = UInt64(0xffff_8000_0000_4000)
  let trap = debugMachineTrap(
    cpu: 0, programCounter: trapPC, singleStep: false,
    trapRegisters: machineTrapRegisters(pc: trapPC),
    transport: &transport, control: &control,
    board: machine.board, breakpoints: &machine.table,
    readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in
      machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
    },
    writeMemory: { _, _ in true }, restoreOwn: { _, _ in },
    resumeWait: { true }, send: { output.append($0) },
    hardwareTrapCause: { cpu, pc in
      cpu == 0 && pc == trapPC ? .writeWatchpoint(watched) : nil
    })

  #expect(
    trap == .reported
      && String(decoding: output, as: UTF8.self).contains(
        "watch:" + String(watched, radix: 16)))
}

@Test func machineTrapRejectsHardwareBackendMasqueradingAsSoftwareEvidence() throws {
  let machine = MachineTrapSingleMachine()
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  var transport = DebugTransport()
  let trapPC = UInt64(0xffff_8000_0000_0200)
  let stoppedForTrap = machine.board.stopAll(
    from: 0, registers: machineTrapRegisters(pc: trapPC), signal: { _ in }, wait: { true })
  #expect(stoppedForTrap)

  let trap = debugMachineTrap(
    cpu: 0, programCounter: trapPC, singleStep: false,
    trapRegisters: machineTrapRegisters(pc: trapPC),
    transport: &transport, control: &control,
    board: machine.board, breakpoints: &machine.table,
    readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in
      machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
    },
    writeMemory: { _, _ in true }, restoreOwn: { _, _ in },
    resumeWait: { true }, send: { _ in },
    hardwareTrapCause: { _, _ in .softwareBreakpoint })

  #expect(trap == .invalid)
}

@Test func machineTrapFinishesFirstProcessorStepBeforeReporting() throws {
  let registerBytes = UInt32(DebugTargetArchitecture.x64.registerBytes)
  let machine = MachineTrapSingleMachine()
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  var transport = DebugTransport()
  let connected = transport.connect(
    verifiedDebug: true, exclusiveTransport: true,
    stopAll: {
      control.stopForConnection(
        board: machine.board, registers: machineTrapRegisters(pc: 0), signal: { _ in }, wait: { true })
    })
  #expect(connected)

  var restored = [UInt8](repeating: 0, count: Int(registerBytes))
  var output: [UInt8] = []
  let stepped = feed(
    [36, 115, 35, 55, 51], &transport,
    continueAll: { false },
    stepAll: {
      control.stepMachine(
        board: machine.board, breakpoints: machine.table,
        restoreOwn: { restored[Int($0)] = $1 },
        readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
        writeRegister: { cpu, offset, byte in
          machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
        },
        readMemory: { _ in 0 }, writeMemory: { _, _ in true })
    }, send: { output.append($0) })
  #expect(stepped == .stepped)
  #expect(control.stepControl.phase == .withdrawn)

  let trap = debugMachineTrap(
    cpu: 0, programCounter: 0, singleStep: true,
    trapRegisters: { restored[Int($0)] },
    transport: &transport, control: &control,
    board: machine.board, breakpoints: &machine.table,
    readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in
      machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
    },
    writeMemory: { _, _ in true }, restoreOwn: { _, _ in },
    resumeWait: { true }, send: { output.append($0) })
  #expect(trap == .reported)
  #expect(control.stepControl.phase == .inactive)
  #expect(output.count != 0)
}

@Test func machineTrapFinishedRemoteStepRunsDeferredCloseoutWithoutAStopReply() throws {
  let machine = MachineTrapMachine()
  machine.start()
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 2, stopper: 0))
  #expect(machine.stop(owner: 1, pc: 0))

  var transport = DebugTransport()
  let connected = transport.connect(
    verifiedDebug: true, exclusiveTransport: true,
    stopAll: { control.adoptStoppingProcessor(1, board: machine.board) })
  #expect(connected)
  let selectedRemoteStep = control.selectRunThread(1)
  #expect(selectedRemoteStep)

  var output: [UInt8] = []
  let instructionsBefore = machine.counter.load(ordering: .acquiring)
  let stepped = feed(
    [36, 115, 35, 55, 51], &transport,
    continueAll: { false },
    stepAll: {
      control.stepMachine(
        board: machine.board, breakpoints: machine.table,
        restoreOwn: { _, _ in },
        readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
        writeRegister: { cpu, offset, byte in
          machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
        },
        readMemory: { _ in 0 }, writeMemory: { _, _ in true })
    }, send: { output.append($0) })
  #expect(stepped == .stepped)
  #expect(control.stepControl.phase == .requested)
  // The packet acknowledgement is transport noise, not machine-stop evidence.
  output.removeAll()
  var hardwareCleared = false

  transport.disconnect {
    _ = control.resumeAfterDisconnect(
      board: machine.board, breakpoints: &machine.table,
      restoreOwn: { _, _ in }, wait: machineTrapWait(), writeMemory: { _, _ in true })
  }
  #expect(control.closeoutPending)

  let deadline = machineTrapNanoseconds() + 2_000_000_000
  var outcome = debugMachineTrap(
    cpu: 0, programCounter: 0, singleStep: true,
    trapRegisters: machineTrapRegisters(pc: 0),
    transport: &transport, control: &control,
    board: machine.board, breakpoints: &machine.table,
    readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in
      machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
    },
    writeMemory: { _, _ in true }, restoreOwn: { _, _ in },
    resumeWait: machineTrapWait(), send: { output.append($0) },
    clearHardware: {
      hardwareCleared = true
      return true
    })
  while outcome == .waiting, machineTrapNanoseconds() < deadline {
    sched_yield()
    outcome = debugMachineTrap(
      cpu: 0, programCounter: 0, singleStep: true,
      trapRegisters: machineTrapRegisters(pc: 0),
      transport: &transport, control: &control,
      board: machine.board, breakpoints: &machine.table,
      readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
      writeRegister: { cpu, offset, byte in
        machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
      },
      writeMemory: { _, _ in true }, restoreOwn: { _, _ in },
      resumeWait: machineTrapWait(), send: { output.append($0) },
      clearHardware: {
      hardwareCleared = true
      return true
    })
  }

  #expect(outcome == .closeoutFinished)
  #expect(control.stepControl.phase == .inactive)
  #expect(!control.closeoutPending && !control.closeoutFailed)
  #expect(hardwareCleared)
  #expect(machine.counter.load(ordering: .acquiring) == instructionsBefore + 1)
  let stoppedAfterCloseout = machine.board.stopped
  #expect(!stoppedAfterCloseout)
  #expect(output.isEmpty)
  machine.shutDown()
}
