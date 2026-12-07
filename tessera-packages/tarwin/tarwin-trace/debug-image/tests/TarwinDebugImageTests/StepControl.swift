import Foundation
import Synchronization
import Testing

@testable import TarwinDebugImage

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func stepControlNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// A one-processor stopped machine plus the fixed breakpoint table and memory
/// a controlled step needs. One processor is enough for the exact first-
/// processor path: `withdraw` requires every other processor parked, and with
/// no other processor that condition is already the machine's truth.
private final class FirstProcessorStepRig {
  let architecture: DebugTargetArchitecture
  let boardRegion: UnsafeMutableRawPointer
  let breakpointRegion: UnsafeMutableRawPointer
  let board: DebugStopBoard
  var table: DebugBreakpointTable
  var memory: [UInt8]
  let memoryBase: UInt64 = 0x8000_0000
  var refuseMemoryWrites = false

  init(architecture: DebugTargetArchitecture, memoryBytes: Int = 256) {
    self.architecture = architecture
    memory = [UInt8](repeating: 0, count: memoryBytes)
    let registerBytes = UInt32(architecture.registerBytes)
    let boardBytes = DebugStopBoard.regionBytes(cpus: 1, registerBytes: registerBytes)!
    boardRegion = .allocate(byteCount: Int(boardBytes), alignment: 8)
    board = DebugStopBoard(
      region: boardRegion, bytes: boardBytes, cpus: 1, registerBytes: registerBytes)!
    let breakpointBytes = DebugBreakpointTable.regionBytes(breakpoints: 4)!
    breakpointRegion = .allocate(byteCount: Int(breakpointBytes), alignment: 8)
    table = DebugBreakpointTable(
      region: breakpointRegion, bytes: breakpointBytes, breakpoints: 4,
      architecture: architecture)!
  }

  deinit {
    boardRegion.deallocate()
    breakpointRegion.deallocate()
  }

  func stop(registers: (UInt32) -> UInt8 = { _ in 0 }) -> Bool {
    board.stopAll(
      from: 0, registers: registers, signal: { _ in }, wait: { true })
  }

  func readMemory(_ address: UInt64) -> UInt8? {
    guard address >= memoryBase, address - memoryBase < UInt64(memory.count) else { return nil }
    return memory[Int(address - memoryBase)]
  }

  func writeMemory(_ address: UInt64, _ byte: UInt8) -> Bool {
    guard !refuseMemoryWrites, address >= memoryBase,
      address - memoryBase < UInt64(memory.count)
    else { return false }
    memory[Int(address - memoryBase)] = byte
    return true
  }

  func memoryByte(_ offset: Int) -> UInt8 { memory[offset] }

  func boardByte(_ offset: UInt32) -> UInt8? {
    board.registerByte(cpu: 0, offset: offset)
  }

  func readRegister(_ offset: UInt64) -> UInt8 {
    readRegister(cpu: 0, offset: offset)
  }

  func readRegister(cpu: UInt32, offset: UInt64) -> UInt8 {
    guard let narrow = UInt32(exactly: offset) else { return 0 }
    return board.registerByte(cpu: cpu, offset: narrow) ?? 0
  }

  func writeRegister(_ offset: UInt64, _ byte: UInt8) -> Bool {
    writeRegister(cpu: 0, offset: offset, byte: byte)
  }

  func writeRegister(cpu: UInt32, offset: UInt64, byte: UInt8) -> Bool {
    guard let narrow = UInt32(exactly: offset) else { return false }
    return board.setRegisterByte(cpu: cpu, offset: narrow, byte)
  }
}

/// Two threads standing for the stopping processor and one held processor.
/// The held processor runs one model instruction when x64 TF appears in the
/// registers the board hands back, then re-enters hold as its step trap.
private final class RemoteStepControlMachine: @unchecked Sendable {
  let boardRegion: UnsafeMutableRawPointer
  let breakpointRegion: UnsafeMutableRawPointer
  let board: DebugStopBoard
  var table: DebugBreakpointTable
  let signal = Atomic<Bool>(false)
  let counter = Atomic<UInt64>(0)
  let quit = Atomic<Bool>(false)
  let finished = Atomic<Bool>(false)
  let strayTraps = Atomic<UInt32>(0)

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
      func hold() -> DebugHold {
        board.hold(
          cpu: 1,
          registers: { $0 == 137 ? flags : 0 },
          restore: { offset, byte in if offset == 137 { flags = byte } },
          relax: { sched_yield() })
      }
      while !quit.load(ordering: .acquiring) {
        if flags & 1 != 0 {
          counter.add(1, ordering: .relaxed)
          if hold() == .notStopped {
            flags = 0
            strayTraps.add(1, ordering: .relaxed)
          }
        } else if signal.exchange(false, ordering: .acquiringAndReleasing) {
          _ = hold()
        } else {
          sched_yield()
        }
      }
      finished.store(true, ordering: .releasing)
    }.start()
  }

  func boundedWait() -> () -> Bool {
    let deadline = stepControlNanoseconds() + 2_000_000_000
    return {
      sched_yield()
      return stepControlNanoseconds() < deadline
    }
  }

  func stop() -> Bool {
    board.stopAll(
      from: 0, registers: { _ in 0 },
      signal: { cpu in if cpu == 1 { signal.store(true, ordering: .releasing) } },
      wait: boundedWait())
  }

  func resume() -> Bool {
    board.resumeAll(from: 0, wait: boundedWait())
  }

  func shutDown() {
    quit.store(true, ordering: .releasing)
    while !finished.load(ordering: .acquiring) { sched_yield() }
  }
}

@Test func firstProcessorStepControlWithdrawsPublishesAndDisarmsX64() throws {
  let rig = FirstProcessorStepRig(architecture: .x64)
  #expect(rig.stop())
  var control = DebugStepControl(architecture: .x64)
  var restored = [UInt8](repeating: 0, count: Int(DebugTargetArchitecture.x64.registerBytes))

  let begin = control.begin(
    cpu: 0, stopper: 0, board: rig.board, breakpoints: rig.table,
    restoreOwn: { restored[Int($0)] = $1 },
    readRegister: rig.readRegister, writeRegister: rig.writeRegister,
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(begin == .withdrawn)
  #expect(control.phase == .withdrawn)
  // x64 eflags is bytes 136...139 in the target layout; TF is bit 8,
  // therefore bit 0 of the second flags byte.
  #expect(restored[137] & 1 != 0)

  let unexpected = control.publishOwn(
    registers: { restored[Int($0)] }, singleStep: false, programCounter: 0,
    board: rig.board,
    readRegister: rig.readRegister, writeRegister: rig.writeRegister,
    writeMemory: rig.writeMemory)
  #expect(unexpected == .unexpected)
  #expect(control.phase == .withdrawn)

  let finish = control.publishOwn(
    registers: { restored[Int($0)] }, singleStep: true, programCounter: 0,
    board: rig.board,
    readRegister: rig.readRegister, writeRegister: rig.writeRegister,
    writeMemory: rig.writeMemory)
  #expect(finish == .finished)
  #expect(control.phase == .inactive)
  let flags = try #require(rig.boardByte(137))
  #expect(flags & 1 == 0)
}

@Test func remoteStepControlRequestsWaitsAndDisarmsOneHeldProcessor() throws {
  let machine = RemoteStepControlMachine()
  machine.start()
  #expect(machine.stop())
  var control = DebugStepControl(architecture: .x64)
  let before = machine.counter.load(ordering: .acquiring)
  let begin = control.begin(
    cpu: 1, stopper: 0, board: machine.board, breakpoints: machine.table,
    restoreOwn: { _, _ in },
    readRegister: { machine.board.registerByte(cpu: 1, offset: UInt32($0)) ?? 0 },
    writeRegister: { offset, byte in
      guard let narrow = UInt32(exactly: offset) else { return false }
      return machine.board.setRegisterByte(cpu: 1, offset: narrow, byte)
    },
    readMemory: { _ in nil }, writeMemory: { _, _ in true })
  #expect(begin == .requested)
  #expect(control.phase == .requested)

  let deadline = stepControlNanoseconds() + 2_000_000_000
  var finish = control.finishRequested(
    singleStep: true, programCounter: 0, board: machine.board,
    readRegister: { machine.board.registerByte(cpu: 1, offset: UInt32($0)) ?? 0 },
    writeRegister: { offset, byte in
      guard let narrow = UInt32(exactly: offset) else { return false }
      return machine.board.setRegisterByte(cpu: 1, offset: narrow, byte)
    },
    writeMemory: { _, _ in true })
  while finish == .waiting, stepControlNanoseconds() < deadline {
    sched_yield()
    finish = control.finishRequested(
      singleStep: true, programCounter: 0, board: machine.board,
      readRegister: { machine.board.registerByte(cpu: 1, offset: UInt32($0)) ?? 0 },
      writeRegister: { offset, byte in
        guard let narrow = UInt32(exactly: offset) else { return false }
        return machine.board.setRegisterByte(cpu: 1, offset: narrow, byte)
      },
      writeMemory: { _, _ in true })
  }
  #expect(finish == .finished)
  #expect(control.phase == .inactive)
  #expect(machine.counter.load(ordering: .acquiring) == before + 1)
  #expect(machine.board.registerByte(cpu: 1, offset: 137).map { $0 & 1 == 0 } == true)
  #expect(machine.resume())
  machine.shutDown()
  #expect(machine.strayTraps.load(ordering: .acquiring) == 0)
}

@Test func firstProcessorStepControlRestoresRv64TemporaryBreak() throws {
  let rig = FirstProcessorStepRig(architecture: .rv64)
  let pc = rig.memoryBase
  #expect(
    rig.stop(registers: { offset in
      guard offset >= 256, offset < 264 else { return 0 }
      return UInt8(truncatingIfNeeded: pc >> ((offset - 256) * 8))
    }))
  var control = DebugStepControl(architecture: .rv64)
  var restored = [UInt8](repeating: 0, count: Int(DebugTargetArchitecture.rv64.registerBytes))

  let begin = control.begin(
    cpu: 0, stopper: 0, board: rig.board, breakpoints: rig.table,
    restoreOwn: { restored[Int($0)] = $1 },
    readRegister: rig.readRegister, writeRegister: rig.writeRegister,
    readMemory: rig.readMemory, writeMemory: rig.writeMemory)
  #expect(begin == .withdrawn)
  // The zero instruction bytes are a compressed instruction, so the successor
  // is base + 2 and the controller plants the compressed break there.
  #expect(rig.memoryByte(2) == 0x02 && rig.memoryByte(3) == 0x90)

  let finish = control.publishOwn(
    registers: { restored[Int($0)] }, singleStep: false,
    programCounter: rig.memoryBase + 2,
    board: rig.board,
    readRegister: rig.readRegister, writeRegister: rig.writeRegister,
    writeMemory: rig.writeMemory)
  #expect(finish == .finished)
  #expect(control.phase == .inactive)
  #expect(rig.memoryByte(2) == 0 && rig.memoryByte(3) == 0)
}

@Test func firstProcessorStepControlBreaksClosedWhenDisarmingFails() throws {
  let rig = FirstProcessorStepRig(architecture: .rv64)
  let pc = rig.memoryBase
  #expect(
    rig.stop(registers: { offset in
      guard offset >= 256, offset < 264 else { return 0 }
      return UInt8(truncatingIfNeeded: pc >> ((offset - 256) * 8))
    }))
  var control = DebugStepControl(architecture: .rv64)
  var restored = [UInt8](repeating: 0, count: Int(DebugTargetArchitecture.rv64.registerBytes))
  #expect(
    control.begin(
      cpu: 0, stopper: 0, board: rig.board, breakpoints: rig.table,
      restoreOwn: { restored[Int($0)] = $1 },
      readRegister: rig.readRegister, writeRegister: rig.writeRegister,
      readMemory: rig.readMemory, writeMemory: rig.writeMemory) == .withdrawn)

  rig.refuseMemoryWrites = true
  #expect(
    control.publishOwn(
      registers: { restored[Int($0)] }, singleStep: false,
      programCounter: rig.memoryBase + 2,
      board: rig.board,
      readRegister: rig.readRegister, writeRegister: rig.writeRegister,
      writeMemory: rig.writeMemory) == .failed)
  #expect(control.phase == .broken)
  rig.refuseMemoryWrites = false
  #expect(
    control.begin(
      cpu: 0, stopper: 0, board: rig.board, breakpoints: rig.table,
      restoreOwn: { _, _ in },
      readRegister: rig.readRegister, writeRegister: rig.writeRegister,
      readMemory: rig.readMemory, writeMemory: rig.writeMemory) == .failed)
  #expect(control.phase == .broken)
}

/// Scale benchmark for the canonical first-processor controller. Repeating
/// steps leaves no history, generation-independent tables or scanning behind:
/// the last batch must cost what the first did.
@Test func firstProcessorStepControlCostDoesNotGrowWithHistory() throws {
  let rig = FirstProcessorStepRig(architecture: .x64)
  #expect(rig.stop())
  var control = DebugStepControl(architecture: .x64)
  var restored = [UInt8](repeating: 0, count: Int(DebugTargetArchitecture.x64.registerBytes))
  let batch = 400
  var times: [UInt64] = []
  for _ in 0..<6 {
    let start = stepControlNanoseconds()
    for _ in 0..<batch {
      #expect(
        control.begin(
          cpu: 0, stopper: 0, board: rig.board, breakpoints: rig.table,
          restoreOwn: { restored[Int($0)] = $1 },
          readRegister: rig.readRegister, writeRegister: rig.writeRegister,
          readMemory: rig.readMemory, writeMemory: rig.writeMemory) == .withdrawn)
      #expect(
        control.publishOwn(
          registers: { restored[Int($0)] }, singleStep: true, programCounter: 0,
          board: rig.board,
          readRegister: rig.readRegister, writeRegister: rig.writeRegister,
          writeMemory: rig.writeMemory) == .finished)
    }
    times.append(stepControlNanoseconds() - start)
  }
  guard let first = times.prefix(2).min(), let last = times.suffix(2).min(), let final = times.last
  else { return }
  print("first-processor step control: \(Double(final) / Double(batch)) ns/step in final batch")
  print("first-processor step control batch times (ns per \(batch)): \(times)")
  #expect(last <= first * 5 + 1_000_000)
}
