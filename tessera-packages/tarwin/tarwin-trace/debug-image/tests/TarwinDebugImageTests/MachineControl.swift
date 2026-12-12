import Foundation
import Synchronization
import Testing

@testable import TarwinDebugImage

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func machineControlNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Fixed board, table and byte memory for machine-control tests. The board
/// has one processor unless the caller asks for the remote-step machine;
/// memory is addressable from `memoryBase` so trap and breakpoint addresses
/// exercise real 64-bit composition arithmetic rather than array indices.
private struct MachineHardwareOperation: Equatable {
  let insert: Bool
  let type: DebugBreakpointType
  let address: UInt64
  let kind: UInt64
}

private final class MachineControlRig {
  let architecture: DebugTargetArchitecture
  let boardRegion: UnsafeMutableRawPointer
  let breakpointRegion: UnsafeMutableRawPointer
  let board: DebugStopBoard
  var table: DebugBreakpointTable
  var memory: [UInt8]
  var refuseMemoryWrites = false
  var taggedMemory: Set<UInt64> = []
  var memoryTags: [UInt64: UInt8] = [:]
  let memoryBase: UInt64 = 0xffff_8000_0000_0000

  init(
    architecture: DebugTargetArchitecture = .x64, cpus: UInt32 = 1,
    breakpoints: UInt32 = 8, memoryBytes: Int = 256
  ) {
    self.architecture = architecture
    memory = [UInt8](repeating: 0, count: memoryBytes)
    let registerBytes = UInt32(architecture.registerBytes)
    let boardBytes = DebugStopBoard.regionBytes(cpus: cpus, registerBytes: registerBytes)!
    boardRegion = .allocate(byteCount: Int(boardBytes), alignment: 8)
    board = DebugStopBoard(
      region: boardRegion, bytes: boardBytes, cpus: cpus, registerBytes: registerBytes)!
    let breakpointBytes = DebugBreakpointTable.regionBytes(breakpoints: breakpoints)!
    breakpointRegion = .allocate(byteCount: Int(breakpointBytes), alignment: 8)
    table = DebugBreakpointTable(
      region: breakpointRegion, bytes: breakpointBytes, breakpoints: breakpoints,
      architecture: architecture)!
  }

  deinit {
    boardRegion.deallocate()
    breakpointRegion.deallocate()
  }

  func stop(pc: UInt64 = 0) -> Bool {
    board.stopAll(
      from: 0,
      registers: { offset in
        guard let span = architecture.registerSpan(architecture.programCounter),
          UInt64(offset) >= span.offset, UInt64(offset) < span.offset + span.bytes
        else { return 0 }
        return UInt8(truncatingIfNeeded: pc >> ((UInt64(offset) - span.offset) * 8))
      },
      signal: { _ in }, wait: { true })
  }

  func readMemory(_ address: UInt64) -> UInt8? {
    guard address >= memoryBase, address - memoryBase < UInt64(memory.count) else { return nil }
    return memory[Int(address - memoryBase)]
  }

  func writeMemory(_ address: UInt64, _ byte: UInt8) -> Bool {
    guard !refuseMemoryWrites, address >= memoryBase, address - memoryBase < UInt64(memory.count)
    else { return false }
    memory[Int(address - memoryBase)] = byte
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

  func memoryByte(at address: UInt64) -> UInt8? {
    readMemory(address)
  }

  func writeMemoryByte(at address: UInt64, _ byte: UInt8) {
    _ = writeMemory(address, byte)
  }

  func memoryTagGranule(_ address: UInt64) -> UInt64 {
    address & ~UInt64(15)
  }

  func isTaggedMemory(_ address: UInt64) -> Bool {
    taggedMemory.contains(memoryTagGranule(address))
  }

  func readMemoryTag(_ address: UInt64) -> UInt8? {
    memoryTags[memoryTagGranule(address)]
  }

  func writeMemoryTag(_ address: UInt64, _ tag: UInt8) -> Bool {
    let granule = memoryTagGranule(address)
    guard taggedMemory.contains(granule), tag <= 15 else { return false }
    memoryTags[granule] = tag
    return true
  }
}

@Test func machineControlFirstProcessorStepArmsPublishesAndDisarms() throws {
  let rig = MachineControlRig(architecture: .x64)
  #expect(rig.stop())
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  var restored = [UInt8](repeating: 0, count: Int(DebugTargetArchitecture.x64.registerBytes))

  let began = control.stepMachine(
    board: rig.board, breakpoints: rig.table,
    restoreOwn: { restored[Int($0)] = $1 },
    readRegister: { cpu, offset in rig.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in rig.writeRegister(cpu: cpu, offset: offset, byte: byte) },
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(began)
  #expect(control.stepControl.phase == .withdrawn)
  // x64 eflags byte 137 carries TF in bit zero after arming.
  #expect(restored[137] & 1 != 0)

  let finish = control.publishFirstProcessorStepTrap(
    board: rig.board,
    registers: { restored[Int($0)] },
    singleStep: true, programCounter: 0,
    readRegister: { cpu, offset in rig.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in rig.writeRegister(cpu: cpu, offset: offset, byte: byte) },
    writeMemory: rig.writeMemory)
  #expect(finish == .finished)
  #expect(control.stepControl.phase == .inactive)
  let flagsByte = rig.board.registerByte(cpu: 0, offset: 137)
  #expect(flagsByte.map { $0 & 1 == 0 } == true)
}

@Test func machineControlHidesBreakpointsAndNormalizesX64TrapProgramCounter() throws {
  let rig = MachineControlRig(architecture: .x64)
  let address = rig.memoryBase + 16
  rig.writeMemoryByte(at: address, 0x90)
  #expect(rig.stop(pc: address + 1))
  let control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))

  let inserted = control.setBreakpoint(
    .software, address: address, kind: 1,
    board: rig.board, breakpoints: &rig.table,
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(inserted)
  #expect(rig.memoryByte(at: address) == 0xcc)
  let visibleOriginal = control.readMemory(
    address: address, board: rig.board, breakpoints: rig.table,
    memory: rig.readMemory)
  #expect(visibleOriginal == 0x90)

  // A debugger write under the breakpoint changes the byte restoration will
  // write back, not the planted instruction currently in kernel memory.
  let wroteUnderBreakpoint = control.writeMemory(
    address: address, 0x55, board: rig.board, breakpoints: &rig.table,
    memory: rig.writeMemory)
  #expect(wroteUnderBreakpoint)
  #expect(rig.memoryByte(at: address) == 0xcc)
  let visibleWrittenByte = control.readMemory(
    address: address, board: rig.board, breakpoints: rig.table,
    memory: rig.readMemory)
  #expect(visibleWrittenByte == 0x55)

  let admission = control.admitSoftwareBreakpointTrap(
    cpu: 0, programCounter: address + 1,
    board: rig.board, breakpoints: rig.table)
  #expect(admission == .admitted(address: address))
  let normalizedPC = control.programCounter(cpu: 0, board: rig.board)
  #expect(normalizedPC == address)

  let cleared = control.clearBreakpoint(
    .software, address: address, kind: 1,
    board: rig.board, breakpoints: &rig.table,
    writeMemory: rig.writeMemory)
  #expect(cleared)
  #expect(rig.memoryByte(at: address) == 0x55)
}

@Test func machineControlCloseoutRestoresBreakpointsBeforeResume() throws {
  let rig = MachineControlRig(architecture: .x64)
  let address = rig.memoryBase + 24
  rig.writeMemoryByte(at: address, 0x90)
  #expect(rig.stop())
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  let inserted = control.setBreakpoint(
    .software, address: address, kind: 1,
    board: rig.board, breakpoints: &rig.table,
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(inserted)
  var restoredBytes = 0

  let closed = control.resumeAfterDisconnect(
    board: rig.board, breakpoints: &rig.table,
    restoreOwn: { _, _ in restoredBytes += 1 }, wait: { true },
    writeMemory: rig.writeMemory)
  #expect(closed)
  #expect(rig.memoryByte(at: address) == 0x90)
  let stopped = rig.board.stopped
  #expect(!stopped)
  #expect(restoredBytes == Int(DebugTargetArchitecture.x64.registerBytes))
  #expect(!control.closeoutPending && !control.closeoutFailed)
}

@Test func machineControlCloseoutFailureIsTerminalAndKeepsMachineStopped() throws {
  let rig = MachineControlRig(architecture: .x64)
  let address = rig.memoryBase + 32
  rig.writeMemoryByte(at: address, 0x90)
  #expect(rig.stop())
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  let inserted = control.setBreakpoint(
    .software, address: address, kind: 1,
    board: rig.board, breakpoints: &rig.table,
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(inserted)

  // Permit the break byte but refuse the restoration write. The machine must
  // not resume while the physical instruction stream still contains 0xcc.
  let restoringFails = { (address: UInt64, byte: UInt8) -> Bool in
    byte == 0xcc ? rig.writeMemory(address, byte) : false
  }
  let closed = control.resumeAfterDisconnect(
    board: rig.board, breakpoints: &rig.table,
    restoreOwn: { _, _ in }, wait: { true },
    writeMemory: restoringFails)
  #expect(!closed)
  #expect(control.closeoutFailed)
  #expect(rig.memoryByte(at: address) == 0xcc)
  let stopped = rig.board.stopped
  #expect(stopped)
  let reconnected = control.stopForConnection(
    board: rig.board, registers: { _ in 0 }, signal: { _ in }, wait: { true })
  #expect(!reconnected)
}

/// Two threads standing for the stopping processor and one remote processor.
/// The remote processor leaves hold for one model instruction when x64 TF is
/// armed in the registers the board restores, then re-enters hold as its
/// step trap.
private final class MachineControlRemoteMachine: @unchecked Sendable {
  let boardRegion: UnsafeMutableRawPointer
  let breakpointRegion: UnsafeMutableRawPointer
  let board: DebugStopBoard
  var table: DebugBreakpointTable
  let signal = Atomic<Bool>(false)
  let counter = Atomic<UInt64>(0)
  let quit = Atomic<Bool>(false)
  let finished = Atomic<Bool>(false)

  init() {
    let registerBytes = UInt32(DebugTargetArchitecture.x64.registerBytes)
    let boardBytes = DebugStopBoard.regionBytes(cpus: 2, registerBytes: registerBytes)!
    boardRegion = .allocate(byteCount: Int(boardBytes), alignment: 8)
    board = DebugStopBoard(
      region: boardRegion, bytes: boardBytes, cpus: 2, registerBytes: registerBytes)!
    let breakpointBytes = DebugBreakpointTable.regionBytes(breakpoints: 4)!
    breakpointRegion = .allocate(byteCount: Int(breakpointBytes), alignment: 8)
    table = DebugBreakpointTable(
      region: breakpointRegion, bytes: breakpointBytes, breakpoints: 4,
      architecture: .x64)!
  }

  deinit {
    boardRegion.deallocate()
    breakpointRegion.deallocate()
  }

  func start() {
    Thread { [self] in
      var flags: UInt8 = 0
      func hold() {
        _ = board.hold(
          cpu: 1,
          registers: { $0 == 137 ? flags : 0 },
          restore: { offset, byte in if offset == 137 { flags = byte } },
          relax: { sched_yield() })
      }
      while !quit.load(ordering: .acquiring) {
        if flags & 1 != 0 {
          counter.add(1, ordering: .relaxed)
          flags = 0
          hold()
        } else if signal.exchange(false, ordering: .acquiringAndReleasing) {
          hold()
        } else {
          sched_yield()
        }
      }
      finished.store(true, ordering: .releasing)
    }.start()
  }

  func readRegister(cpu: UInt32, offset: UInt64) -> UInt8 {
    guard let narrow = UInt32(exactly: offset) else { return 0 }
    return board.registerByte(cpu: cpu, offset: narrow) ?? 0
  }

  func writeRegister(cpu: UInt32, offset: UInt64, byte: UInt8) -> Bool {
    guard let narrow = UInt32(exactly: offset) else { return false }
    return board.setRegisterByte(cpu: cpu, offset: narrow, byte)
  }

  func boundedWait() -> () -> Bool {
    let deadline = machineControlNanoseconds() + 2_000_000_000
    return {
      sched_yield()
      return machineControlNanoseconds() < deadline
    }
  }

  func stop() -> Bool {
    board.stopAll(
      from: 0, registers: { _ in 0 },
      signal: { cpu in if cpu == 1 { signal.store(true, ordering: .releasing) } },
      wait: boundedWait())
  }

  func shutDown() {
    quit.store(true, ordering: .releasing)
    while !finished.load(ordering: .acquiring) { sched_yield() }
  }
}

@Test func machineControlDefersDisconnectCloseoutUntilRemoteStepIsDisarmed() throws {
  let machine = MachineControlRemoteMachine()
  machine.start()
  #expect(machine.stop())
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 2, stopper: 0))
  let selectedRemote = control.selectRunThread(2)
  #expect(selectedRemote)
  let before = machine.counter.load(ordering: .acquiring)

  let began = control.stepMachine(
    board: machine.board, breakpoints: machine.table,
    restoreOwn: { _, _ in },
    readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in
      machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
    },
    readMemory: { _ in nil }, writeMemory: { _, _ in true })
  #expect(began)
  #expect(control.stepControl.phase == .requested)

  let immediateClose = control.resumeAfterDisconnect(
    board: machine.board, breakpoints: &machine.table,
    restoreOwn: { _, _ in }, wait: machine.boundedWait(),
    writeMemory: { _, _ in true })
  #expect(!immediateClose)
  #expect(control.closeoutPending)

  let deadline = machineControlNanoseconds() + 2_000_000_000
  var finish = control.finishRemoteStepTrap(
    cpu: 1, board: machine.board, singleStep: true, programCounter: 0,
    readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in
      machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
    },
    writeMemory: { _, _ in true })
  while finish == .waiting, machineControlNanoseconds() < deadline {
    sched_yield()
    finish = control.finishRemoteStepTrap(
      cpu: 1, board: machine.board, singleStep: true, programCounter: 0,
      readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
      writeRegister: { cpu, offset, byte in
        machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
      },
      writeMemory: { _, _ in true })
  }
  #expect(finish == .finished)
  #expect(machine.counter.load(ordering: .acquiring) == before + 1)
  #expect(control.closeoutPending)

  let finishedCloseout = control.finishCloseout(
    board: machine.board, breakpoints: &machine.table,
    restoreOwn: { _, _ in }, wait: machine.boundedWait(),
    writeMemory: { _, _ in true })
  #expect(finishedCloseout)
  #expect(!control.closeoutPending && !control.closeoutFailed)
  let stopped = machine.board.stopped
  #expect(!stopped)
  machine.shutDown()
}

@Test func machineControlMemoryAccessDoesNotScanBreakpointCapacity() throws {
  for breakpoints in [UInt32(1), UInt32(1024)] {
    let rig = MachineControlRig(breakpoints: breakpoints, memoryBytes: 8192)
    #expect(rig.stop())
    var memoryReads = 0
    let countedRead = { (address: UInt64) -> UInt8? in
      memoryReads += 1
      return rig.readMemory(address)
    }
    let control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
    var xor: UInt8 = 0
    for index in 0..<4096 {
      if let byte = control.readMemory(
        address: rig.memoryBase + UInt64(index), board: rig.board,
        breakpoints: rig.table, memory: countedRead)
      {
        xor ^= byte
      }
    }
    #expect(memoryReads == 4096)
    #expect(xor == 0)
  }
}

@Test func machineControlHardwareSetAndClearReachArchitectureBackend() throws {
  let rig = MachineControlRig(architecture: .x64)
  #expect(rig.stop())
  let control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  var operations: [MachineHardwareOperation] = []
  let address = rig.memoryBase + 64

  let inserted = control.setBreakpoint(
    .hardware, address: address, kind: 1,
    board: rig.board, breakpoints: &rig.table,
    readMemory: rig.readMemory, writeMemory: rig.writeMemory,
    setHardware: { type, address, kind in
      operations.append(MachineHardwareOperation(insert: true, type: type, address: address, kind: kind))
      return true
    })
  let cleared = control.clearBreakpoint(
    .accessWatchpoint, address: address + 8, kind: 8,
    board: rig.board, breakpoints: &rig.table,
    writeMemory: rig.writeMemory,
    clearHardware: { type, address, kind in
      operations.append(MachineHardwareOperation(insert: false, type: type, address: address, kind: kind))
      return true
    })

  #expect(
    inserted && cleared
      && operations == [
        MachineHardwareOperation(insert: true, type: .hardware, address: address, kind: 1),
        MachineHardwareOperation(insert: false, type: .accessWatchpoint, address: address + 8, kind: 8),
      ])
}

@Test func machineControlHardwareOperationsRequireAStoppedBoard() throws {
  let rig = MachineControlRig(architecture: .x64)
  #expect(rig.stop())
  let control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  let continued = control.continueMachine(
    board: rig.board, restoreOwn: { _, _ in }, wait: { true })
  #expect(continued)
  var operations = 0

  let inserted = control.setBreakpoint(
    .hardware, address: rig.memoryBase, kind: 1,
    board: rig.board, breakpoints: &rig.table,
    readMemory: rig.readMemory, writeMemory: rig.writeMemory,
    setHardware: { _, _, _ in
      operations += 1
      return true
    })

  #expect(!inserted && operations == 0)
}

@Test func machineControlHardwareOperationsAreRefusedWhileAStepIsActive() throws {
  let rig = MachineControlRig(architecture: .x64)
  #expect(rig.stop())
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  let stepped = control.stepMachine(
    board: rig.board, breakpoints: rig.table,
    restoreOwn: { _, _ in },
    readRegister: { cpu, offset in rig.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in rig.writeRegister(cpu: cpu, offset: offset, byte: byte) },
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(stepped && control.stepControl.phase != .inactive)
  var operations = 0

  let inserted = control.setBreakpoint(
    .hardware, address: rig.memoryBase, kind: 1,
    board: rig.board, breakpoints: &rig.table,
    readMemory: rig.readMemory, writeMemory: rig.writeMemory,
    setHardware: { _, _, _ in
      operations += 1
      return true
    })
  let cleared = control.clearBreakpoint(
    .writeWatchpoint, address: rig.memoryBase + 8, kind: 4,
    board: rig.board, breakpoints: &rig.table,
    writeMemory: rig.writeMemory,
    clearHardware: { _, _, _ in
      operations += 1
      return true
    })

  #expect(!inserted && !cleared && operations == 0)
}

@Test func machineControlCloseoutClearsHardwareBeforeResume() throws {
  let rig = MachineControlRig(architecture: .x64)
  #expect(rig.stop())
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  var events: [String] = []

  let closed = control.resumeAfterDisconnect(
    board: rig.board, breakpoints: &rig.table,
    restoreOwn: { _, _ in events.append("restore") }, wait: { true },
    writeMemory: rig.writeMemory,
    clearHardware: {
      events.append("hardware")
      return true
    })

  #expect(closed && events.first == "hardware" && events.dropFirst().contains("restore"))
}

@Test func machineControlHardwareCloseoutFailureIsTerminal() throws {
  let rig = MachineControlRig(architecture: .x64)
  #expect(rig.stop())
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))

  let closed = control.resumeAfterDisconnect(
    board: rig.board, breakpoints: &rig.table,
    restoreOwn: { _, _ in }, wait: { true },
    writeMemory: rig.writeMemory,
    clearHardware: { false })

  let stoppedAfterFailure = rig.board.stopped
  #expect(!closed && control.closeoutFailed && stoppedAfterFailure)
}

@Test func machineControlThreadSelectionAndUnsupportedBreakpointTypesFailClosed() throws {
  // Thread selection is control-plane state and does not require a stopped
  // two-processor test machine. The breakpoint half uses a one-processor rig
  // below so every board fact is real rather than fabricated.
  var control = try #require(DebugMachineControl(architecture: .x64, cpus: 2, stopper: 0))
  #expect(control.currentThread == 1 && control.runThread == 1)
  let selectedSecond = control.selectThread(2)
  let rejectedThird = control.selectThread(3)
  #expect(selectedSecond)
  #expect(!rejectedThird)
  #expect(control.currentThread == 2)
  let selectedRunSecond = control.selectRunThread(2)
  let rejectedRunThird = control.selectRunThread(3)
  #expect(selectedRunSecond)
  #expect(!rejectedRunThird)
  #expect(control.runThread == 2)
  let selectedDefaultRun = control.selectRunThread(0)
  #expect(selectedDefaultRun)
  #expect(control.runThread == 1)

  let rig = MachineControlRig(architecture: .x64)
  #expect(rig.stop())
  let breakpointControl = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  let address = rig.memoryBase + 48
  rig.writeMemoryByte(at: address, 0x90)
  let hardwareInserted = breakpointControl.setBreakpoint(
    .hardware, address: address, kind: 1,
    board: rig.board, breakpoints: &rig.table,
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(!hardwareInserted)
  let containsAddress = rig.table.contains(address)
  #expect(!containsAddress)
  #expect(rig.memoryByte(at: address) == 0x90)
}

@Test func machineControlFirstProcessorRestoresRv64TemporaryBreak() throws {
  let rig = MachineControlRig(architecture: .rv64)
  #expect(rig.stop(pc: rig.memoryBase))
  var control = try #require(DebugMachineControl(architecture: .rv64, cpus: 1, stopper: 0))
  var restored = [UInt8](repeating: 0, count: Int(DebugTargetArchitecture.rv64.registerBytes))

  let began = control.stepMachine(
    board: rig.board, breakpoints: rig.table,
    restoreOwn: { restored[Int($0)] = $1 },
    readRegister: { cpu, offset in rig.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in rig.writeRegister(cpu: cpu, offset: offset, byte: byte) },
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(began)
  // Zero instruction bytes are a compressed instruction; the successor is
  // base + 2 and arming plants the compressed break there.
  #expect(rig.memoryByte(at: rig.memoryBase + 2) == 0x02)
  #expect(rig.memoryByte(at: rig.memoryBase + 3) == 0x90)

  let finish = control.publishFirstProcessorStepTrap(
    board: rig.board,
    registers: { restored[Int($0)] },
    singleStep: false, programCounter: rig.memoryBase + 2,
    readRegister: { cpu, offset in rig.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in rig.writeRegister(cpu: cpu, offset: offset, byte: byte) },
    writeMemory: rig.writeMemory)
  #expect(finish == .finished)
  #expect(control.stepControl.phase == .inactive)
  #expect(rig.memoryByte(at: rig.memoryBase + 2) == 0)
  #expect(rig.memoryByte(at: rig.memoryBase + 3) == 0)
}

@Test func machineControlBrokenStepMakesDeferredCloseoutTerminal() throws {
  let rig = MachineControlRig(architecture: .rv64)
  #expect(rig.stop(pc: rig.memoryBase))
  var control = try #require(DebugMachineControl(architecture: .rv64, cpus: 1, stopper: 0))
  var restored = [UInt8](repeating: 0, count: Int(DebugTargetArchitecture.rv64.registerBytes))
  let began = control.stepMachine(
    board: rig.board, breakpoints: rig.table,
    restoreOwn: { restored[Int($0)] = $1 },
    readRegister: { cpu, offset in rig.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in rig.writeRegister(cpu: cpu, offset: offset, byte: byte) },
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(began)

  let immediateClose = control.resumeAfterDisconnect(
    board: rig.board, breakpoints: &rig.table,
    restoreOwn: { _, _ in }, wait: { true },
    writeMemory: rig.writeMemory)
  #expect(!immediateClose)
  #expect(control.closeoutPending)

  rig.refuseMemoryWrites = true
  let finish = control.publishFirstProcessorStepTrap(
    board: rig.board,
    registers: { restored[Int($0)] },
    singleStep: false, programCounter: rig.memoryBase + 2,
    readRegister: { cpu, offset in rig.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in rig.writeRegister(cpu: cpu, offset: offset, byte: byte) },
    writeMemory: rig.writeMemory)
  #expect(finish == .failed)
  #expect(control.stepControl.phase == .broken)

  let finishedCloseout = control.finishCloseout(
    board: rig.board, breakpoints: &rig.table,
    restoreOwn: { _, _ in }, wait: { true },
    writeMemory: rig.writeMemory)
  #expect(!finishedCloseout)
  #expect(!control.closeoutPending)
  #expect(control.closeoutFailed)
  let stopped = rig.board.stopped
  #expect(stopped)
}

/// Scale benchmark for hardware breakpoint admission. The controller's
/// admission branch must stay fixed-cost even when the software breakpoint
/// table has capacity and history; hardware register cost belongs to the
/// architecture backend and is represented here by a constant-time callback.
@Test func machineControlHardwareAdmissionCostDoesNotGrowWithHistory() throws {
  let rig = MachineControlRig(architecture: .x64, breakpoints: 1024)
  #expect(rig.stop())
  let control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))
  var operations = 0
  let operation: (DebugBreakpointType, UInt64, UInt64) -> Bool = { _, _, _ in
    operations += 1
    return true
  }
  let batch = 1000
  var times: [UInt64] = []
  for _ in 0..<5 {
    let start = machineControlNanoseconds()
    for index in 0..<UInt64(batch) {
      let address = rig.memoryBase + 4096 + index
      let inserted = control.setBreakpoint(
        .hardware, address: address, kind: 1,
        board: rig.board, breakpoints: &rig.table,
        readMemory: rig.readMemory, writeMemory: rig.writeMemory,
        setHardware: operation)
      #expect(inserted)
      let cleared = control.clearBreakpoint(
        .hardware, address: address, kind: 1,
        board: rig.board, breakpoints: &rig.table,
        writeMemory: rig.writeMemory,
        clearHardware: operation)
      #expect(cleared)
    }
    times.append(machineControlNanoseconds() - start)
  }
  guard let first = times.prefix(2).min(), let last = times.suffix(2).min(), let final = times.last
  else { return }
  print("hardware debug admission: \(Double(final) / Double(batch * 2)) ns/operation in final batch")
  print("hardware debug admission batch times (ns per \(batch) pairs): \(times)")
  #expect(operations == batch * 10 && last <= first * 5 + 1_000_000)
}

@Test func machineControlExplicitThreadAccessDoesNotRetargetSelection() throws {
  let rig = MachineControlRig(architecture: .x64, cpus: 2)
  #expect(rig.stop())
  let control = try #require(DebugMachineControl(architecture: .x64, cpus: 2, stopper: 0))
  guard let pcSpan = DebugTargetArchitecture.x64.registerSpan(
    DebugTargetArchitecture.x64.programCounter)
  else { return }
  let firstPCWritten = control.setProgramCounter(cpu: 0, value: 0x1000, board: rig.board)
  let secondPCWritten = control.setProgramCounter(cpu: 1, value: 0x2000, board: rig.board)
  #expect(firstPCWritten)
  #expect(secondPCWritten)
  #expect(control.currentThread == 1)

  #expect(control.registerByte(board: rig.board, offset: pcSpan.offset) == 0)
  #expect(control.registerByte(thread: 2, board: rig.board, offset: pcSpan.offset) == 0)
  #expect(control.registerByte(thread: 2, board: rig.board, offset: pcSpan.offset + 1) == 0x20)
  #expect(control.programCounter(thread: 1, board: rig.board) == 0x1000)
  #expect(control.programCounter(thread: 2, board: rig.board) == 0x2000)

  let explicitByteWritten = control.setRegisterByte(
    thread: 2, board: rig.board, offset: pcSpan.offset + 1, 0x30)
  #expect(explicitByteWritten)
  #expect(control.programCounter(thread: 1, board: rig.board) == 0x1000)
  #expect(control.programCounter(thread: 2, board: rig.board) == 0x3000)
  #expect(control.currentThread == 1)
  #expect(control.registerByte(thread: 3, board: rig.board, offset: pcSpan.offset) == nil)
  let invalidThreadWritten = control.setRegisterByte(
    thread: 3, board: rig.board, offset: pcSpan.offset, 1)
  #expect(!invalidThreadWritten)
  #expect(control.programCounter(thread: 3, board: rig.board) == nil)
}

@Test func machineControlMemoryTagsRequireAStoppedBoardAndBypassBreakpointBytes() throws {
  let rig = MachineControlRig(architecture: .x64)
  let address = rig.memoryBase + 32
  let granule = rig.memoryTagGranule(address)
  rig.taggedMemory.insert(granule)
  rig.memoryTags[granule] = 3
  let control = try #require(DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0))

  let taggedBeforeStop = control.isMemoryTagged(
    address: address, board: rig.board, tagged: rig.isTaggedMemory)
  let readBeforeStop = control.readMemoryTag(
    address: address, board: rig.board, memoryTag: rig.readMemoryTag)
  let writeBeforeStop = control.writeMemoryTag(
    address: address, 7, board: rig.board, memoryTag: rig.writeMemoryTag)
  #expect(!taggedBeforeStop)
  #expect(readBeforeStop == nil)
  #expect(!writeBeforeStop)

  #expect(rig.stop())
  let taggedWhileStopped = control.isMemoryTagged(
    address: address, board: rig.board, tagged: rig.isTaggedMemory)
  let initialTag = control.readMemoryTag(
    address: address, board: rig.board, memoryTag: rig.readMemoryTag)
  let firstTagWritten = control.writeMemoryTag(
    address: address, 7, board: rig.board, memoryTag: rig.writeMemoryTag)
  #expect(taggedWhileStopped)
  #expect(initialTag == 3)
  #expect(firstTagWritten)
  #expect(rig.memoryTags[granule] == 7)

  rig.writeMemoryByte(at: address, 0x90)
  let breakpointInserted = control.setBreakpoint(
    .software, address: address, kind: 1,
    board: rig.board, breakpoints: &rig.table,
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(breakpointInserted)
  #expect(rig.memoryByte(at: address) == 0xcc)
  let tagWrittenAtBreakpoint = control.writeMemoryTag(
    address: address, 8, board: rig.board, memoryTag: rig.writeMemoryTag)
  let tagReadAtBreakpoint = control.readMemoryTag(
    address: address, board: rig.board, memoryTag: rig.readMemoryTag)
  #expect(tagWrittenAtBreakpoint)
  #expect(rig.memoryTags[granule] == 8)
  #expect(tagReadAtBreakpoint == 8)
  #expect(rig.memoryByte(at: address) == 0xcc)
}
