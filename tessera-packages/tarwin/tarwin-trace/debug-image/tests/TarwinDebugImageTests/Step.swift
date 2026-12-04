import Foundation
import Synchronization
import Testing

@testable import TarwinDebugImage

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func stepNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

// MARK: - rv64 instructions, encoded here from the instruction-set manual

private func bits(_ value: UInt64, _ high: UInt64, _ low: UInt64) -> UInt32 {
  UInt32(truncatingIfNeeded: value >> low & (1 << (high - low + 1) - 1))
}

private func jal(_ link: UInt32, _ offset: Int64) -> UInt32 {
  let o = UInt64(bitPattern: offset)
  return bits(o, 20, 20) << 31 | bits(o, 10, 1) << 21 | bits(o, 11, 11) << 20
    | bits(o, 19, 12) << 12 | link << 7 | 0x6f
}
private func jalr(_ link: UInt32, _ base: UInt32, _ offset: Int64) -> UInt32 {
  bits(UInt64(bitPattern: offset), 11, 0) << 20 | base << 15 | link << 7 | 0x67
}
private func branch(_ condition: UInt32, _ first: UInt32, _ second: UInt32, _ offset: Int64) -> UInt32 {
  let o = UInt64(bitPattern: offset)
  return bits(o, 12, 12) << 31 | bits(o, 10, 5) << 25 | second << 20 | first << 15
    | condition << 12 | bits(o, 4, 1) << 8 | bits(o, 11, 11) << 7 | 0x63
}
private func compressedJump(_ offset: Int64) -> UInt32 {
  let o = UInt64(bitPattern: offset)
  return 0b101 << 13 | bits(o, 11, 11) << 12 | bits(o, 4, 4) << 11 | bits(o, 9, 8) << 9
    | bits(o, 10, 10) << 8 | bits(o, 6, 6) << 7 | bits(o, 7, 7) << 6 | bits(o, 3, 1) << 3
    | bits(o, 5, 5) << 2 | 0b01
}
/// `register` is x8...x15, given as 0...7.
private func compressedBranch(ifZero: Bool, _ register: UInt32, _ offset: Int64) -> UInt32 {
  let o = UInt64(bitPattern: offset)
  return (ifZero ? 0b110 : 0b111) << 13 | bits(o, 8, 8) << 12 | bits(o, 4, 3) << 10
    | register << 7 | bits(o, 7, 6) << 5 | bits(o, 2, 1) << 3 | bits(o, 5, 5) << 2 | 0b01
}
private func compressedJumpRegister(link: Bool, _ register: UInt32) -> UInt32 {
  0b100 << 13 | (link ? 1 : 0) << 12 | register << 7 | 0b10
}

private let rv64Break: UInt32 = 0x0010_0073
private let rv64CompressedBreak: UInt32 = 0x9002

/// An rv64 hart's registers in the debugger's layout, and memory at `base`.
private final class StepRig {
  var registers: [UInt8]
  var memory: [UInt8]
  let base: UInt64 = 0x8020_0000
  let region: UnsafeMutableRawPointer
  var table: DebugBreakpointTable
  var refuseWrites = false
  let architecture: DebugTargetArchitecture

  init(_ architecture: DebugTargetArchitecture, bytes: Int = 256) {
    self.architecture = architecture
    var generator = SystemRandomNumberGenerator()
    let count = architecture == .x64 ? 164 : architecture == .aarch64 ? 268 : 264
    registers = (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
    memory = [UInt8](repeating: 0, count: bytes)
    let needed = DebugBreakpointTable.regionBytes(breakpoints: 4)!
    region = .allocate(byteCount: Int(needed), alignment: 8)
    table = DebugBreakpointTable(
      region: region, bytes: needed, breakpoints: 4, architecture: architecture)!
  }
  deinit { region.deallocate() }

  func word(_ offset: Int, _ bytes: Int) -> UInt64 {
    (0..<bytes).reduce(0) { $0 | UInt64(registers[offset + $1]) << (UInt64($1) * 8) }
  }
  func setWord(_ offset: Int, _ bytes: Int, _ value: UInt64) {
    for index in 0..<bytes {
      registers[offset + index] = UInt8(truncatingIfNeeded: value >> (UInt64(index) * 8))
    }
  }
  func put(_ instruction: UInt32, at address: UInt64) {
    let length = instruction & 3 == 3 ? 4 : 2
    for index in 0..<length {
      memory[Int(address - base) + index] = UInt8(truncatingIfNeeded: instruction >> (UInt32(index) * 8))
    }
  }
  func read(_ address: UInt64) -> UInt8? {
    guard address >= base, address - base < UInt64(memory.count) else { return nil }
    return memory[Int(address - base)]
  }
  func write(_ address: UInt64, _ byte: UInt8) -> Bool {
    guard !refuseWrites, address >= base, address - base < UInt64(memory.count) else { return false }
    memory[Int(address - base)] = byte
    return true
  }
  func arm() -> DebugStep? {
    architecture.armStep(
      register: { self.registers[Int($0)] },
      setRegister: { offset, byte in
        self.registers[Int(offset)] = byte
        return true
      }, read: read, write: write, breakpoints: table)
  }
  func finish(_ step: DebugStep) -> Bool {
    architecture.finishStep(
      step, register: { self.registers[Int($0)] },
      setRegister: { offset, byte in
        self.registers[Int(offset)] = byte
        return true
      }, write: write)
  }
  func setBreakpoint(_ address: UInt64, _ kind: UInt64) -> Bool {
    table.set(address: address, kind: kind, read: read, write: write)
  }
  func next(_ instruction: UInt32, at pc: UInt64, _ values: [UInt64]) -> UInt64? {
    put(instruction, at: pc)
    return rv64NextProgramCounter(pc, read: read, register: { $0 == 0 ? 0 : values[Int($0)] })
  }
}

/// Where each kind of rv64 control transfer goes is worked out here from
/// the operands the instruction was built with, never from its encoding,
/// and the stub's reading of the encoded instruction has to agree.
@Test func anRv64StepFollowsEveryControlTransferWhereTheHartWouldGo() {
  var generator = SystemRandomNumberGenerator()
  let rig = StepRig(.rv64, bytes: 64)
  let pc = rig.base + 32
  for round in 0..<20_000 {
    var values = (0..<32).map { _ in UInt64.random(in: 0...UInt64.max, using: &generator) }
    values[0] = 0
    // Small values too, so that comparisons go both ways.
    for index in 1..<32 where Bool.random(using: &generator) {
      values[index] = UInt64(bitPattern: Int64.random(in: -2...2, using: &generator))
    }
    let first = UInt32.random(in: 0..<32, using: &generator)
    let second = UInt32.random(in: 0..<32, using: &generator)
    let a = values[Int(first)]
    let b = values[Int(second)]
    let note: Comment = "round \(round)"
    switch round % 8 {
    case 0:
      let offset = Int64.random(in: -(1 << 19)..<(1 << 19), using: &generator) * 2
      #expect(rig.next(jal(first, offset), at: pc, values) == pc &+ UInt64(bitPattern: offset), note)
    case 1:
      let offset = Int64.random(in: -2048..<2048, using: &generator)
      let expected = (a &+ UInt64(bitPattern: offset)) & ~1
      #expect(rig.next(jalr(second, first, offset), at: pc, values) == expected, note)
    case 2:
      let offset = Int64.random(in: -2048..<2048, using: &generator) * 2
      let condition = [0, 1, 4, 5, 6, 7].randomElement(using: &generator)! as UInt32
      let taken: Bool
      switch condition {
      case 0: taken = a == b
      case 1: taken = a != b
      case 4: taken = Int64(bitPattern: a) < Int64(bitPattern: b)
      case 5: taken = Int64(bitPattern: a) >= Int64(bitPattern: b)
      case 6: taken = a < b
      default: taken = a >= b
      }
      let expected = taken ? pc &+ UInt64(bitPattern: offset) : pc + 4
      #expect(rig.next(branch(condition, first, second, offset), at: pc, values) == expected, note)
    case 3:
      let offset = Int64.random(in: -1024..<1024, using: &generator) * 2
      #expect(rig.next(compressedJump(offset), at: pc, values) == pc &+ UInt64(bitPattern: offset), note)
    case 4:
      let offset = Int64.random(in: -128..<128, using: &generator) * 2
      let ifZero = Bool.random(using: &generator)
      let register = first & 7
      let taken = (values[Int(register) + 8] == 0) == ifZero
      let expected = taken ? pc &+ UInt64(bitPattern: offset) : pc + 2
      #expect(
        rig.next(compressedBranch(ifZero: ifZero, register, offset), at: pc, values) == expected, note)
    case 5:
      let register = max(first, 1)
      let instruction = compressedJumpRegister(link: Bool.random(using: &generator), register)
      #expect(rig.next(instruction, at: pc, values) == values[Int(register)] & ~1, note)
    case 6:
      // Instructions that go on to the next: arithmetic, loads, stores,
      // environment calls and waits, with any operands.
      let opcode = [0x13, 0x33, 0x03, 0x23, 0x37, 0x17, 0x1b, 0x3b].randomElement(using: &generator)! as UInt32
      let instruction = UInt32.random(in: 0...UInt32.max, using: &generator) & ~0x7f | opcode
      #expect(rig.next(instruction, at: pc, values) == pc + 4, note)
      #expect(rig.next(0x0000_0073, at: pc, values) == pc + 4)  // ecall
      #expect(rig.next(0x1050_0073, at: pc, values) == pc + 4)  // wfi
    default:
      // Compressed arithmetic and moves: c.addi, c.li, c.mv with a source.
      let immediate = UInt32.random(in: 0..<32, using: &generator)
      let add = (round & 8 == 0 ? 0b000 : 0b010) << 13 | first << 7 | immediate << 2 | 0b01 as UInt32
      #expect(rig.next(add, at: pc, values) == pc + 2, note)
      let move = 0b100 << 13 | first << 7 | max(second, 1) << 2 | 0b10 as UInt32
      #expect(rig.next(move, at: pc, values) == pc + 2, note)
    }
  }
}

@Test func anRv64StepIsRefusedWhereTheInstructionLeavesTheSteppedContext() {
  let rig = StepRig(.rv64, bytes: 64)
  let pc = rig.base + 16
  let values = [UInt64](repeating: 0, count: 32)
  #expect(rig.next(rv64Break, at: pc, values) == nil)
  #expect(rig.next(rv64CompressedBreak, at: pc, values) == nil)
  #expect(rig.next(0x1020_0073, at: pc, values) == nil)  // sret
  #expect(rig.next(0x3020_0073, at: pc, values) == nil)  // mret
  // An instruction that cannot be read, in whole or in its second half.
  #expect(rv64NextProgramCounter(rig.base - 2, read: rig.read, register: { _ in 0 }) == nil)
  rig.put(jal(1, 8), at: rig.base + 60)
  rig.memory.removeLast(2)
  #expect(rv64NextProgramCounter(rig.base + 60, read: rig.read, register: { _ in 0 }) == nil)

  // The refusal leaves registers and memory alone.
  rig.put(0x1020_0073, at: pc)
  rig.setWord(256, 8, pc)
  let registers = rig.registers
  let memory = rig.memory
  #expect(rig.arm() == nil)
  #expect(rig.registers == registers)
  #expect(rig.memory == memory)
}

@Test func anRv64StepStopsAtTheNextInstructionAndPutsItBack() {
  for compressedTarget in [false, true] {
    let rig = StepRig(.rv64)
    let pc = rig.base + 64
    // A taken branch to an instruction of either length.
    rig.setWord(256, 8, pc)
    rig.setWord(5 * 8, 8, 7)
    rig.setWord(6 * 8, 8, 7)
    rig.put(branch(0, 5, 6, 40), at: pc)
    let target = pc + 40
    rig.put(compressedTarget ? 0x0505 : 0x0015_0513, at: target)  // c.addi / addi a0, a0, 1
    rig.put(0x0015_0513, at: pc + 4)
    let registers = rig.registers
    let memory = rig.memory

    let step = rig.arm()
    guard let step else {
      Issue.record("a branch could not be stepped")
      continue
    }
    #expect(step.target == target)
    // The hart finds a break instruction of the replaced instruction's
    // length at the target and nowhere else.
    let length = compressedTarget ? 2 : 4
    let planted = (0..<length).reduce(UInt32(0)) {
      $0 | UInt32(rig.memory[Int(target - rig.base) + $1]) << (UInt32($1) * 8)
    }
    #expect(planted == (compressedTarget ? rv64CompressedBreak : rv64Break))
    var elsewhere = rig.memory
    elsewhere.replaceSubrange(
      Int(target - rig.base)..<Int(target - rig.base) + length,
      with: memory[Int(target - rig.base)..<Int(target - rig.base) + length])
    #expect(elsewhere == memory)
    #expect(rig.registers == registers)

    // Only the break trap at the target ends the step.
    #expect(rig.architecture.stepEnded(step, singleStep: false, programCounter: target))
    #expect(!rig.architecture.stepEnded(step, singleStep: false, programCounter: pc + 4))
    #expect(rig.finish(step))
    #expect(rig.memory == memory)
    #expect(rig.registers == registers)
  }
}

@Test func anRv64StepOntoADebuggerBreakpointLeavesTheBreakpointThere() {
  let rig = StepRig(.rv64)
  let pc = rig.base + 64
  rig.setWord(256, 8, pc)
  rig.put(0x0015_0513, at: pc)
  rig.put(0x0015_0513, at: pc + 4)
  #expect(rig.setBreakpoint(pc + 4, 4))
  let withBreakpoint = rig.memory
  guard let step = rig.arm() else {
    Issue.record("a step onto a breakpoint was refused")
    return
  }
  #expect(rig.memory == withBreakpoint)
  #expect(rig.architecture.stepEnded(step, singleStep: false, programCounter: pc + 4))
  #expect(rig.finish(step))
  // The debugger's breakpoint is still the hart's next instruction.
  #expect(rig.memory == withBreakpoint)

  // A next instruction that cannot be replaced refuses the step whole.
  let fixed = StepRig(.rv64)
  fixed.setWord(256, 8, pc)
  fixed.put(0x0015_0513, at: pc)
  fixed.put(0x0015_0513, at: pc + 4)
  let memory = fixed.memory
  fixed.refuseWrites = true
  #expect(fixed.arm() == nil)
  #expect(fixed.memory == memory)
}

/// x64 and aarch64 step with a flag in the saved state: armed, the hart
/// would take its step trap after one instruction; finished, the registers
/// are the ones the debugger saw before, whatever they were.
@Test(arguments: [DebugTargetArchitecture.x64, .aarch64])
func aFlagStepChangesOnlyTheStepStateAndTakesItBack(architecture: DebugTargetArchitecture) {
  let flagsOffset = architecture == .x64 ? 136 : 264
  let stepBit: UInt64 = architecture == .x64 ? 1 << 8 : 1 << 21
  for round in 0..<200 {
    let rig = StepRig(architecture)
    // The step state is clear in a context the debugger stopped.
    var flags = rig.word(flagsOffset, 4) & ~stepBit
    if architecture == .aarch64 {
      // Debug exceptions masked in half of the contexts.
      flags = round % 2 == 0 ? flags | 1 << 9 : flags & ~(1 << 9)
    }
    rig.setWord(flagsOffset, 4, flags)
    let registers = rig.registers
    let memory = rig.memory
    guard let step = rig.arm() else {
      Issue.record("a flag step was refused")
      return
    }
    let armed = rig.word(flagsOffset, 4)
    #expect(armed & stepBit != 0)
    if architecture == .aarch64 {
      // The step exception is taken only with debug exceptions unmasked.
      #expect(armed & 1 << 9 == 0)
    }
    // Nothing else of the context changed, and no memory.
    var others = rig.registers
    others.replaceSubrange(flagsOffset..<flagsOffset + 4, with: registers[flagsOffset..<flagsOffset + 4])
    #expect(others == registers)
    #expect(rig.memory == memory)
    #expect(architecture.stepEnded(step, singleStep: true, programCounter: 0))
    #expect(!architecture.stepEnded(step, singleStep: false, programCounter: 0))
    #expect(rig.finish(step))
    #expect(rig.registers == registers)
  }
}

// MARK: - one processor stepping while the others stay held

/// Threads standing for processors. Each runs "instructions" (one more on
/// its counter), takes the stop signal between them, and takes a step trap
/// after an instruction run with the step armed in its registers (byte 1).
private final class StepMachine: @unchecked Sendable {
  let board: DebugStopBoard
  let region: UnsafeMutableRawPointer
  let cpus: UInt32
  let signals: UnsafeMutablePointer<Atomic<UInt32>>
  let counters: UnsafeMutablePointer<Atomic<UInt64>>
  let quit = Atomic<Bool>(false)
  /// Step traps taken when no stop was in force.
  let strayTraps = Atomic<UInt32>(0)
  private let finished = Atomic<UInt32>(0)
  let sleepy: Bool
  static let registerBytes: UInt32 = 16

  init(cpus: UInt32, sleepy: Bool = false) {
    self.cpus = cpus
    self.sleepy = sleepy
    let bytes = DebugStopBoard.regionBytes(cpus: cpus, registerBytes: Self.registerBytes)!
    region = .allocate(byteCount: Int(bytes), alignment: 8)
    board = DebugStopBoard(region: region, bytes: bytes, cpus: cpus, registerBytes: Self.registerBytes)!
    signals = .allocate(capacity: Int(cpus))
    counters = .allocate(capacity: Int(cpus))
    for cpu in 0..<Int(cpus) {
      (signals + cpu).initialize(to: Atomic(0))
      (counters + cpu).initialize(to: Atomic(0))
    }
  }

  func start() {
    for cpu in 1..<cpus {
      let thread = Thread { [self] in
        let index = Int(cpu)
        var armed: UInt8 = 0
        func hold() -> DebugHold {
          board.hold(
            cpu: cpu,
            registers: { $0 == 0 ? UInt8(truncatingIfNeeded: cpu) : $0 == 1 ? armed : 0 },
            restore: { offset, byte in if offset == 1 { armed = byte } },
            relax: { if self.sleepy && cpu != 1 { usleep(500) } else { sched_yield() } })
        }
        while !quit.load(ordering: .relaxed) {
          counters[index].add(1, ordering: .relaxed)
          if armed != 0 {
            // The step trap. With no debugger left, the processor takes the
            // arming out itself and goes on.
            if hold() == .notStopped {
              armed = 0
              strayTraps.add(1, ordering: .relaxed)
            }
          } else if signals[index].exchange(0, ordering: .acquiringAndReleasing) != 0 {
            _ = hold()
          } else if sleepy {
            usleep(200)
          }
        }
        finished.add(1, ordering: .sequentiallyConsistent)
      }
      thread.start()
    }
  }

  private func waiting() -> () -> Bool {
    let deadline = stepNanoseconds() + 20_000_000_000
    return {
      sched_yield()
      return stepNanoseconds() < deadline
    }
  }
  func stop() -> Bool {
    board.stopAll(
      from: 0, registers: { $0 == 0 ? 0xee : 0 },
      signal: { signals[Int($0)].store(1, ordering: .releasing) }, wait: waiting())
  }
  func resume() -> Bool { board.resumeAll(from: 0, wait: waiting()) }

  /// The debugger's step of `cpu`: arm, ask, wait for the trap, disarm.
  func step(_ cpu: UInt32) -> Bool {
    guard board.setRegisterByte(cpu: cpu, offset: 1, 1), board.step(cpu: cpu, from: 0) else {
      return false
    }
    let wait = waiting()
    while !board.stepped(cpu: cpu) { if !wait() { return false } }
    return board.setRegisterByte(cpu: cpu, offset: 1, 0)
  }

  var parked: UInt32 { board.parkedProcessors }
  var stopped: Bool { board.stopped }
  func registerByte(_ cpu: UInt32, _ offset: UInt32) -> UInt8? {
    board.registerByte(cpu: cpu, offset: offset)
  }
  func setRegisterByte(_ cpu: UInt32, _ offset: UInt32, _ value: UInt8) -> Bool {
    board.setRegisterByte(cpu: cpu, offset: offset, value)
  }
  func askStep(_ cpu: UInt32, from stopper: UInt32) -> Bool { board.step(cpu: cpu, from: stopper) }
  func stepped(_ cpu: UInt32) -> Bool { board.stepped(cpu: cpu) }
  func withdraw(_ cpu: UInt32, restore: (UInt32, UInt8) -> Void = { _, _ in }) -> Bool {
    board.withdraw(from: cpu, restore: restore)
  }
  func publish(_ cpu: UInt32, registers: (UInt32) -> UInt8 = { _ in 0 }) -> Bool {
    board.publish(from: cpu, registers: registers)
  }

  func counts() -> [UInt64] { (0..<Int(cpus)).map { counters[$0].load(ordering: .acquiring) } }
  func advanced(from before: [UInt64]) -> Bool {
    let wait = waiting()
    while true {
      let now = counts()
      if (1..<Int(cpus)).allSatisfy({ now[$0] != before[$0] }) { return true }
      if !wait() { return false }
    }
  }
  func shutDown() {
    quit.store(true, ordering: .releasing)
    while finished.load(ordering: .acquiring) != cpus - 1 { sched_yield() }
    region.deallocate()
    signals.deallocate()
    counters.deallocate()
  }
}

@Test func aStepRunsOneInstructionOfOneProcessorWhileTheOthersStayHeld() {
  let machine = StepMachine(cpus: 5)
  machine.start()
  #expect(machine.advanced(from: machine.counts()))
  #expect(machine.stop())
  var expected = machine.counts()
  var generator = SystemRandomNumberGenerator()
  for _ in 0..<400 {
    let cpu = UInt32.random(in: 1..<5, using: &generator)
    #expect(machine.step(cpu))
    expected[Int(cpu)] += 1
    #expect(machine.counts() == expected)
    #expect(machine.parked == 4)
    #expect(machine.stopped)
    // The stepped processor is held again with its registers on the board.
    #expect(machine.registerByte(cpu, 0) == UInt8(cpu))
  }
  usleep(20_000)
  #expect(machine.counts() == expected)
  #expect(machine.resume())
  #expect(machine.advanced(from: expected))
  #expect(machine.strayTraps.load(ordering: .acquiring) == 0)
  machine.shutDown()
}

@Test func aStepIsAskedOnlyOfAProcessorTheCallerHolds() {
  let machine = StepMachine(cpus: 3)
  machine.start()
  // Nothing is held while the machine runs.
  #expect(!machine.askStep(1, from: 0))
  #expect(!machine.stepped(1))
  #expect(!machine.withdraw(0))
  #expect(!machine.publish(0))
  #expect(machine.stop())
  let held = machine.counts()
  // Not itself through the board, not a processor that is not there, and
  // not on behalf of a processor that did not stop the machine.
  #expect(!machine.askStep(0, from: 0))
  #expect(!machine.askStep(3, from: 0))
  #expect(!machine.askStep(1, from: 3))
  #expect(!machine.stepped(3))
  usleep(10_000)
  #expect(machine.counts() == held)

  // The stopping processor's own step: it takes its registers as the
  // debugger left them, and brings back the ones it trapped with.
  #expect(machine.setRegisterByte(0, 5, 0x5a))
  var taken = [UInt8](repeating: 0, count: 16)
  #expect(machine.withdraw(0, restore: { taken[Int($0)] = $1 }))
  #expect(taken[0] == 0xee && taken[5] == 0x5a)
  #expect(machine.parked == 2)
  #expect(machine.counts() == held)
  #expect(machine.publish(0, registers: { UInt8($0) &+ 0x40 }))
  #expect(machine.registerByte(0, 7) == 0x47)
  #expect(machine.resume())
  #expect(machine.advanced(from: held))
  machine.shutDown()
}

/// A debugger that leaves in the middle of a step leaves a machine that
/// runs: the step is either taken or withdrawn, the processor disarms
/// itself at the trap nobody waits for, and the next stop holds everyone.
@Test func aDebuggerLeavingDuringAStepLeavesTheMachineRunning() {
  let machine = StepMachine(cpus: 4)
  machine.start()
  for round in 0..<300 {
    #expect(machine.stop(), "round \(round)")
    let held = machine.counts()
    #expect(machine.setRegisterByte(2, 1, 1))
    #expect(machine.askStep(2, from: 0))
    if round % 3 == 1 { sched_yield() }
    if round % 3 == 2 { usleep(100) }
    #expect(machine.resume(), "round \(round)")
    #expect(machine.advanced(from: held), "round \(round)")
    #expect(machine.parked == 0)
  }
  // A stop and step afterwards behave as on a fresh machine.
  #expect(machine.stop())
  let held = machine.counts()
  #expect(machine.step(3))
  #expect(machine.counts()[3] == held[3] + 1)
  #expect(machine.counts()[1] == held[1] && machine.counts()[2] == held[2])
  #expect(machine.resume())
  machine.shutDown()
}

/// Scale benchmark: a step's round trip (ask, one instruction, trap, held
/// again) on a machine of 64 processors costs what it does on one of two;
/// nothing in it visits the other processors.
@Test func aStepCostsTheSameOnAMachineOfAnySize() {
  var best: [Double] = []
  var report = ""
  for cpus in [2, 16, 64] as [UInt32] {
    let machine = StepMachine(cpus: cpus, sleepy: true)
    machine.start()
    #expect(machine.stop())
    var fastest = Double.infinity
    for _ in 0..<8 {
      let start = stepNanoseconds()
      for _ in 0..<500 { #expect(machine.step(1)) }
      fastest = min(fastest, Double(stepNanoseconds() - start) / 500)
    }
    #expect(machine.resume())
    machine.shutDown()
    best.append(fastest)
    report += "\n  \(cpus) processors: \(Int(fastest)) ns per step"
  }
  print("debugger step round trip:" + report)
  // The held processors of this model are threads that wake now and then,
  // so the bound is loose; visiting each of them would be a multiple of 32.
  if let first = best.first, let worst = best.max() { #expect(worst < first * 10) }
}

/// Scale benchmark: arming and finishing a step, and working out an rv64
/// hart's next instruction, do not depend on how many breakpoints are set.
@Test func armingAStepDoesNotGrowWithTheBreakpointsSet() {
  var perStep: [Double] = []
  var report = ""
  for breakpoints in [4, 4096, 65536] as [UInt32] {
    let bytes = Int(breakpoints) * 8 + 64
    var memory = [UInt8](repeating: 0x13, count: bytes)
    let base: UInt64 = 0x8000_0000
    let needed = DebugBreakpointTable.regionBytes(breakpoints: breakpoints)!
    let region = UnsafeMutableRawPointer.allocate(byteCount: Int(needed), alignment: 8)
    defer { region.deallocate() }
    var table = DebugBreakpointTable(
      region: region, bytes: needed, breakpoints: breakpoints, architecture: .rv64)!
    let read: (UInt64) -> UInt8? = { $0 >= base && $0 - base < UInt64(bytes) ? memory[Int($0 - base)] : nil }
    let write: (UInt64, UInt8) -> Bool = { address, byte in
      memory[Int(address - base)] = byte
      return true
    }
    for index in 0..<UInt64(breakpoints - 1) {
      let set = table.set(address: base + 64 + index * 8, kind: 4, read: read, write: write)
      #expect(set)
    }
    var registers = [UInt8](repeating: 0, count: 264)
    registers[256 + 3] = 0x80
    registers[256] = 16
    let rounds = 100_000
    var armed = 0
    let start = stepNanoseconds()
    for _ in 0..<rounds {
      let step = DebugTargetArchitecture.rv64.armStep(
        register: { registers[Int($0)] }, setRegister: { _, _ in true }, read: read, write: write,
        breakpoints: table)
      if let step,
        DebugTargetArchitecture.rv64.finishStep(
          step, register: { registers[Int($0)] }, setRegister: { _, _ in true }, write: write)
      {
        armed += 1
      }
    }
    let elapsed = stepNanoseconds() - start
    #expect(armed == rounds)
    perStep.append(Double(elapsed) / Double(rounds))
    report += "\n  \(breakpoints) breakpoints set: \(elapsed / UInt64(rounds)) ns per armed and finished step"
  }
  print("debugger step arming:" + report)
  if let first = perStep.first, let worst = perStep.max() { #expect(worst < first * 8) }
}
