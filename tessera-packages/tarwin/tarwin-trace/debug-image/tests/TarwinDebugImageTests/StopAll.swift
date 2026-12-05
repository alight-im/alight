import Foundation

#if canImport(FoundationXML)
  import FoundationXML
#endif
import Synchronization
import Testing

@testable import TarwinDebugImage

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func stopNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// A machine of threads standing for processors. Processor 0 serves the
/// debugger; every other one counts in a loop, and at each turn of the loop
/// takes the stop "interrupt" when it has been signalled, entering `park`
/// with its registers: byte 0 is the processor's number, bytes 8..<16 a
/// token the loop adds to its counter.
private final class StopMachine: @unchecked Sendable {
  let board: DebugStopBoard
  let region: UnsafeMutableRawPointer
  let cpus: UInt32
  let signals: UnsafeMutablePointer<Atomic<UInt32>>
  let forcedSignals: UnsafeMutablePointer<Atomic<UInt32>>
  let counters: UnsafeMutablePointer<Atomic<UInt64>>
  let tokens: UnsafeMutablePointer<UInt64>
  let quit = Atomic<Bool>(false)
  let ignoring = Atomic<UInt32>(UInt32.max)
  /// The processor that answers neither signal, as one halted beyond even
  /// the non-maskable one's reach.
  let ignoringForce = Atomic<UInt32>(UInt32.max)
  private var threads: [Thread] = []
  private let finished = Atomic<UInt32>(0)
  static let registerBytes: UInt32 = 16

  init(cpus: UInt32) {
    self.cpus = cpus
    let bytes = DebugStopBoard.regionBytes(cpus: cpus, registerBytes: Self.registerBytes)!
    region = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: 8)
    board = DebugStopBoard(
      region: region, bytes: bytes, cpus: cpus, registerBytes: Self.registerBytes)!
    signals = .allocate(capacity: Int(cpus))
    forcedSignals = .allocate(capacity: Int(cpus))
    counters = .allocate(capacity: Int(cpus))
    tokens = .allocate(capacity: Int(cpus))
    for cpu in 0..<Int(cpus) {
      (signals + cpu).initialize(to: Atomic(0))
      (forcedSignals + cpu).initialize(to: Atomic(0))
      (counters + cpu).initialize(to: Atomic(0))
      (tokens + cpu).initialize(to: 1)
    }
  }

  private func parked(cpu: UInt32, index: Int) {
    _ = board.park(
      cpu: cpu,
      registers: { offset in
        if offset == 0 { return UInt8(truncatingIfNeeded: cpu) }
        if offset >= 8 { return UInt8(truncatingIfNeeded: tokens[index] >> ((UInt64(offset) - 8) * 8)) }
        return 0
      },
      restore: { offset, byte in
        guard offset >= 8 else { return }
        let shift = (UInt64(offset) - 8) * 8
        tokens[index] = tokens[index] & ~(0xff << shift) | UInt64(byte) << shift
      },
      relax: { sched_yield() })
  }

  func start() {
    for cpu in 1..<cpus {
      let thread = Thread { [self] in
        let index = Int(cpu)
        while !quit.load(ordering: .relaxed) {
          counters[index].add(tokens[index], ordering: .relaxed)
          // The non-maskable signal is answered whether or not the
          // processor is ignoring its interrupt, exactly as one running
          // with interrupts masked answers only it.
          if signals[index].exchange(0, ordering: .acquiringAndReleasing) != 0,
            ignoring.load(ordering: .relaxed) != cpu
          {
            parked(cpu: cpu, index: index)
          } else if forcedSignals[index].exchange(0, ordering: .acquiringAndReleasing) != 0,
            ignoringForce.load(ordering: .relaxed) != cpu
          {
            parked(cpu: cpu, index: index)
          }
        }
        finished.add(1, ordering: .sequentiallyConsistent)
      }
      thread.start()
      threads.append(thread)
    }
  }

  func stop(deadlineMilliseconds: UInt64 = 20_000) -> Bool {
    let deadline = stopNanoseconds() + deadlineMilliseconds * 1_000_000
    return board.stopAll(
      from: 0, registers: { _ in 0xee },
      signal: { signals[Int($0)].store(1, ordering: .releasing) },
      wait: {
        sched_yield()
        return stopNanoseconds() < deadline
      })
  }

  /// A stop with the composition's non-maskable signal and its second
  /// budget. The first budget is deliberately short where a test wants the
  /// escalation to fire — a processor that answers its interrupt does so
  /// within a turn of its loop — and long where the test proves a
  /// responsive machine is never forced. `forced` reports the processors
  /// `force` was asked for, in the order the board asked.
  func stopForcing(
    firstMilliseconds: UInt64 = 10, deadlineMilliseconds: UInt64 = 20_000,
    forced: UnsafeMutablePointer<UInt32>?
  ) -> Bool {
    var forcedCount = 0
    let firstDeadline = stopNanoseconds() + firstMilliseconds * 1_000_000
    let secondDeadline = stopNanoseconds() + deadlineMilliseconds * 1_000_000
    return board.stopAll(
      from: 0, registers: { _ in 0xee },
      signal: { signals[Int($0)].store(1, ordering: .releasing) },
      force: {
        if let forced {
          (forced + forcedCount).pointee = $0
        }
        forcedCount += 1
        forcedSignals[Int($0)].store(1, ordering: .releasing)
      },
      wait: {
        sched_yield()
        return stopNanoseconds() < firstDeadline
      },
      forceWait: {
        sched_yield()
        return stopNanoseconds() < secondDeadline
      })
  }

  func resume() -> Bool {
    let deadline = stopNanoseconds() + 20_000_000_000
    return board.resumeAll(
      from: 0,
      wait: {
        sched_yield()
        return stopNanoseconds() < deadline
      })
  }

  var stopped: Bool { board.stopped }
  var parked: UInt32 { board.parkedProcessors }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8? {
    board.registerByte(cpu: cpu, offset: offset)
  }
  func setRegisterByte(cpu: UInt32, offset: UInt32, _ value: UInt8) -> Bool {
    board.setRegisterByte(cpu: cpu, offset: offset, value)
  }

  func counts() -> [UInt64] { (0..<Int(cpus)).map { counters[$0].load(ordering: .acquiring) } }

  /// Waits until every running processor's counter has moved on.
  func advanced(from before: [UInt64]) -> Bool {
    let deadline = stopNanoseconds() + 20_000_000_000
    while stopNanoseconds() < deadline {
      let now = counts()
      if (1..<Int(cpus)).allSatisfy({ now[$0] != before[$0] }) { return true }
      sched_yield()
    }
    return false
  }

  func shutDown() {
    quit.store(true, ordering: .releasing)
    while finished.load(ordering: .acquiring) != cpus - 1 { sched_yield() }
    region.deallocate()
    signals.deallocate()
    forcedSignals.deallocate()
    counters.deallocate()
    tokens.deallocate()
  }
}

@Test func aStopHoldsEveryProcessorUntilTheDebuggerLeaves() {
  let machine = StopMachine(cpus: 6)
  machine.start()
  #expect(machine.advanced(from: machine.counts()))
  #expect(!machine.stopped)

  #expect(machine.stop())
  #expect(machine.stopped)
  #expect(machine.parked == 5)
  // Held: no processor's work moves while the machine is stopped.
  let held = machine.counts()
  usleep(50_000)
  #expect(machine.counts() == held)
  // Each processor published its own registers.
  for cpu in 0..<UInt32(6) {
    #expect(machine.registerByte(cpu: cpu, offset: 0) == (cpu == 0 ? 0xee : UInt8(cpu)))
  }
  // A second stop is refused: the machine is already another connection's.
  #expect(!machine.stop())
  #expect(machine.stopped)

  #expect(machine.resume())
  #expect(!machine.stopped)
  #expect(machine.parked == 0)
  #expect(machine.advanced(from: held))
  // Registers are readable only while their processor is held.
  #expect(machine.registerByte(cpu: 1, offset: 0) == nil)
  #expect(!machine.setRegisterByte(cpu: 1, offset: 8, 9))
  // Nothing to resume twice.
  #expect(!machine.resume())
  machine.shutDown()
}

@Test func aProcessorResumesWithTheRegistersTheDebuggerWrote() {
  let machine = StopMachine(cpus: 3)
  machine.start()
  #expect(machine.stop())
  // Processor 1's loop adds its token register; the debugger makes it zero.
  for offset in UInt32(8)..<16 {
    #expect(machine.setRegisterByte(cpu: 1, offset: offset, 0))
  }
  #expect(!machine.setRegisterByte(cpu: 1, offset: 16, 0))
  #expect(!machine.setRegisterByte(cpu: 3, offset: 8, 0))
  #expect(machine.resume())
  let after = machine.counts()
  // Processor 2 was left alone and counts on; processor 1 adds nothing now.
  let deadline = stopNanoseconds() + 20_000_000_000
  while machine.counts()[2] == after[2], stopNanoseconds() < deadline { sched_yield() }
  #expect(machine.counts()[2] != after[2])
  let one = machine.counts()[1]
  usleep(20_000)
  #expect(machine.counts()[1] == one)
  machine.shutDown()
}

@Test func aStopThatCannotHoldEveryProcessorHoldsNone() {
  let machine = StopMachine(cpus: 4)
  machine.start()
  // Processor 2 does not answer its interrupt.
  machine.ignoring.store(2, ordering: .releasing)
  #expect(!machine.stop(deadlineMilliseconds: 200))
  #expect(!machine.stopped)
  #expect(machine.parked == 0)
  #expect(machine.registerByte(cpu: 1, offset: 0) == nil)
  #expect(machine.advanced(from: machine.counts()))
  // Once it answers, the machine stops whole.
  machine.ignoring.store(UInt32.max, ordering: .releasing)
  #expect(machine.stop())
  #expect(machine.parked == 3)
  #expect(machine.resume())
  machine.shutDown()
}

/// A processor that never answers the maskable interrupt — one running
/// with its interrupts masked — is interrupted non-maskably once the first
/// budget ends, and the machine stops whole on the second budget.
@Test func aProcessorWithInterruptsMaskedIsHeldAfterTheNonMaskableSignal() {
  let machine = StopMachine(cpus: 4)
  machine.start()
  #expect(machine.advanced(from: machine.counts()))
  machine.ignoring.store(2, ordering: .releasing)
  let forced = UnsafeMutablePointer<UInt32>.allocate(capacity: 4)
  defer { forced.deallocate() }
  for index in 0..<4 { (forced + index).pointee = UInt32.max }
  // A long first budget: a processor that has not answered after half a
  // second is not a slow answerer but a masked one, so whatever the load
  // of the host machine only processor 2 can be escalated.
  #expect(machine.stopForcing(firstMilliseconds: 500, forced: forced))
  #expect(machine.stopped)
  #expect(machine.parked == 3)
  // Only the processor that never answered was forced, exactly once.
  #expect(forced.pointee == 2)
  #expect((forced + 1).pointee == UInt32.max)
  // Its registers are the ones it was interrupted with, like any other's.
  #expect(machine.registerByte(cpu: 2, offset: 0) == 2)
  #expect(machine.resume())
  #expect(machine.advanced(from: machine.counts()))
  machine.shutDown()
}

/// A stop every processor answers inside the first budget never touches
/// the non-maskable signal at all.
@Test func aStopInsideTheFirstBudgetForcesNoProcessor() {
  let machine = StopMachine(cpus: 3)
  machine.start()
  #expect(machine.advanced(from: machine.counts()))
  let forced = UnsafeMutablePointer<UInt32>.allocate(capacity: 3)
  defer { forced.deallocate() }
  for index in 0..<3 { (forced + index).pointee = UInt32.max }
  #expect(machine.stopForcing(forced: forced))
  #expect(machine.parked == 2)
  #expect(forced.pointee == UInt32.max)
  #expect(machine.resume())
  machine.shutDown()
}

/// A processor beyond even the non-maskable signal's reach still fails the
/// whole stop: nothing is published, and the processors that had stopped —
/// the forced one included — resume.
@Test func aStopStillHoldsNoneWhenAProcessorAnswersNeitherSignal() {
  let machine = StopMachine(cpus: 4)
  machine.start()
  #expect(machine.advanced(from: machine.counts()))
  machine.ignoring.store(2, ordering: .releasing)
  machine.ignoringForce.store(2, ordering: .releasing)
  #expect(!machine.stopForcing(deadlineMilliseconds: 300, forced: nil))
  #expect(!machine.stopped)
  #expect(machine.parked == 0)
  #expect(machine.registerByte(cpu: 1, offset: 0) == nil)
  #expect(machine.advanced(from: machine.counts()))
  // Once it answers again the machine stops whole.
  machine.ignoring.store(UInt32.max, ordering: .releasing)
  machine.ignoringForce.store(UInt32.max, ordering: .releasing)
  #expect(machine.stop())
  #expect(machine.parked == 3)
  #expect(machine.resume())
  machine.shutDown()
}

/// Three processors of which the second, once it leaves a stop, stops the
/// machine itself, as one that runs into a breakpoint does.
private final class RestoppingMachine: @unchecked Sendable {
  let board: DebugStopBoard
  let region: UnsafeMutableRawPointer
  let released = Atomic<Bool>(false)
  let secondStop = Atomic<UInt32>(0)
  let finished = Atomic<UInt32>(0)

  init() {
    let bytes = DebugStopBoard.regionBytes(cpus: 3, registerBytes: 8)!
    region = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: 8)
    board = DebugStopBoard(region: region, bytes: bytes, cpus: 3, registerBytes: 8)!
  }

  /// Held for the next stop, until that stop ends.
  func heldOnce(_ cpu: UInt32) {
    var left = false
    while !left {
      left =
        board.hold(
          cpu: cpu, registers: { _ in 0 },
          restore: { offset, _ in
            // Still counted as held until the resuming processor waits.
            while offset == 0, !released.load(ordering: .acquiring) { sched_yield() }
          }, relax: { sched_yield() }) != .notStopped
      sched_yield()
    }
  }

  func start() {
    Thread { [self] in
      heldOnce(1)
      let stopped = board.stopAll(
        from: 1, registers: { _ in 1 }, signal: { _ in },
        wait: {
          sched_yield()
          return true
        })
      secondStop.store(stopped ? 1 : 2, ordering: .releasing)
      _ = board.resumeAll(
        from: 1,
        wait: {
          sched_yield()
          return true
        })
      finished.add(1, ordering: .sequentiallyConsistent)
    }.start()
    Thread { [self] in
      heldOnce(2)
      heldOnce(2)
      finished.add(1, ordering: .sequentiallyConsistent)
    }.start()
  }
}

/// A processor that leaves a stop into a breakpoint stops the machine again
/// at once. The processor that resumed the machine is then one of those the
/// new stop waits for: its resume must end, not wait for a count of held
/// processors that the new stop keeps above zero.
@Test func aResumeEndsWhenAnotherProcessorStopsTheMachineAgain() {
  let machine = RestoppingMachine()
  defer { machine.region.deallocate() }
  machine.start()
  let stopped = machine.board.stopAll(
    from: 0, registers: { _ in 0 }, signal: { _ in },
    wait: {
      sched_yield()
      return true
    })
  #expect(stopped)
  var waits = 0
  let resumed = machine.board.resumeAll(
    from: 0,
    wait: {
      waits += 1
      guard waits == 1 else { return false }
      machine.released.store(true, ordering: .releasing)
      // Until processor 1 is stopping the machine and processor 2 is held
      // for it.
      let deadline = stopNanoseconds() + 20_000_000_000
      while stopNanoseconds() < deadline,
        !(machine.board.stopped && machine.board.parkedProcessors == 1
          && machine.board.registerByte(cpu: 2, offset: 0) != nil)
      { sched_yield() }
      return true
    })
  #expect(resumed)
  #expect(waits == 1)
  // The resuming processor is held for the new stop like any other.
  var held = DebugHold.notStopped
  let deadline = stopNanoseconds() + 20_000_000_000
  while held == .notStopped, stopNanoseconds() < deadline {
    held = machine.board.hold(
      cpu: 0, registers: { _ in 0 }, restore: { _, _ in }, relax: { sched_yield() })
  }
  #expect(held == .resumed)
  while machine.finished.load(ordering: .acquiring) != 2 { sched_yield() }
  #expect(machine.secondStop.load(ordering: .acquiring) == 1)
  let quiet = !machine.board.stopped && machine.board.parkedProcessors == 0
  #expect(quiet)
}

@Test func aBoardRefusesMemoryThatCannotHoldItsProcessors() {
  #expect(DebugStopBoard.regionBytes(cpus: 0, registerBytes: 16) == nil)
  #expect(DebugStopBoard.regionBytes(cpus: 4, registerBytes: 0) == nil)
  let bytes = DebugStopBoard.regionBytes(cpus: 4, registerBytes: 21)!
  let region = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: 8)
  defer { region.deallocate() }
  func made(_ region: UnsafeMutableRawPointer, _ bytes: UInt64) -> Bool {
    switch DebugStopBoard(region: region, bytes: bytes, cpus: 4, registerBytes: 21) {
    case .some: return true
    case .none: return false
    }
  }
  #expect(!made(region, bytes - 1))
  #expect(!made(region + 1, bytes))
  #expect(made(region, bytes))
}

/// Scale benchmark: stopping the machine signals each processor once and
/// waits for them together, so a stop-and-resume cycle's work for the
/// requesting processor is linear in the number of processors: every
/// processor is signalled exactly once per cycle however many there are.
@Test func stoppingSignalsEachProcessorOnceAtAnyMachineSize() {
  var report = ""
  for cpus in [2, 8, 32] as [UInt32] {
    let machine = StopMachine(cpus: cpus)
    machine.start()
    let cycles = 50
    var signalled = 0
    let start = stopNanoseconds()
    for _ in 0..<cycles {
      let deadline = stopNanoseconds() + 60_000_000_000
      let stopped = machine.board.stopAll(
        from: 0, registers: { _ in 0 },
        signal: {
          signalled += 1
          machine.signals[Int($0)].store(1, ordering: .releasing)
        },
        wait: {
          sched_yield()
          return stopNanoseconds() < deadline
        })
      #expect(stopped)
      #expect(machine.parked == cpus - 1)
      #expect(machine.resume())
    }
    let elapsed = stopNanoseconds() - start
    #expect(signalled == cycles * Int(cpus - 1))
    report += "\(cpus) processors: \(elapsed / UInt64(cycles) / 1000) us per stop and resume\n"
    machine.shutDown()
  }
  print(report)
}

// MARK: - The serial line

private final class SerialModel: DebugSerialRegisters {
  var present = true
  var scratch: UInt8 = 0
  var lineControl: UInt8 = 0
  var divisor: UInt16 = 0
  var interruptEnable: UInt8 = 0xff
  var modem: UInt8 = 0
  var incoming: [UInt8] = []
  var sent: [UInt8] = []
  var busyPolls = 0

  func load(_ register: UInt8) -> UInt8 {
    guard present else { return 0xff }
    switch register {
    case 0:
      if lineControl & 0x80 != 0 { return UInt8(divisor & 0xff) }
      return incoming.isEmpty ? 0 : incoming.removeFirst()
    case 5:
      var status: UInt8 = incoming.isEmpty ? 0 : 1
      if busyPolls > 0 { busyPolls -= 1 } else { status |= 0x20 }
      return status
    case 7: return scratch
    default: return 0
    }
  }

  func store(_ register: UInt8, _ value: UInt8) {
    guard present else { return }
    switch register {
    case 0:
      if lineControl & 0x80 != 0 { divisor = divisor & 0xff00 | UInt16(value) } else { sent.append(value) }
    case 1:
      if lineControl & 0x80 != 0 { divisor = divisor & 0xff | UInt16(value) << 8 } else { interruptEnable = value }
    case 3: lineControl = value
    case 4: modem = value
    case 7: scratch = value
    default: break
    }
  }
}

@Test func thePolledSerialLineCarriesBytesBothWaysWithoutInterrupts() throws {
  let model = SerialModel()
  let line = try #require(PolledSerial16550(registers: model, divisor: 3))
  // The port is the stub's alone: no interrupt source is left on, the
  // divisor latch is closed again, and the line is ready for the far end.
  #expect(model.interruptEnable == 0)
  #expect(model.divisor == 3)
  #expect(model.lineControl & 0x80 == 0)
  #expect(model.modem & 3 == 3)

  #expect(line.receive() == nil)
  model.incoming = [36, 63]
  #expect(line.receive() == 36)
  #expect(line.receive() == 63)
  #expect(line.receive() == nil)

  // A busy transmitter is waited for, one bounded step at a time.
  model.busyPolls = 3
  var waits = 0
  #expect(
    line.send(43) {
      waits += 1
      return true
    })
  #expect(waits == 3)
  #expect(model.sent == [43])
  // A transmitter that never empties is given up on; nothing is sent.
  model.busyPolls = 1000
  #expect(!line.send(45) { false })
  #expect(model.sent == [43])
}

@Test func noSerialLineIsFoundWhereNoPortAnswers() {
  let model = SerialModel()
  model.present = false
  #expect(PolledSerial16550(registers: model, divisor: 1) == nil)
  #expect(PolledSerial16550(registers: SerialModel(), divisor: 0) == nil)
}

// MARK: - Target descriptions

@Test(arguments: [DebugTargetArchitecture.aarch64, .x64, .rv64])
func theTargetDescriptionMatchesTheRegisterSet(architecture: DebugTargetArchitecture) throws {
  var bytes: [UInt8] = []
  var offset: UInt64 = 0
  while let byte = architecture.targetXmlByte(offset) {
    bytes.append(byte)
    offset += 1
  }
  #expect(UInt64(bytes.count) == architecture.targetXmlBytes)
  // The description is well-formed XML whose registers, in order, have the
  // widths the register set gives them, end to end with no gap.
  let document = try XMLDocument(data: Data(bytes))
  let registers = try document.nodes(forXPath: "//reg").compactMap { $0 as? XMLElement }
  #expect(UInt64(registers.count) == architecture.registerCount)
  var expected: UInt64 = 0
  for (number, register) in registers.enumerated() {
    let bits = UInt64(register.attribute(forName: "bitsize")?.stringValue ?? "") ?? 0
    let span = try #require(architecture.registerSpan(UInt64(number)))
    #expect(span.bytes * 8 == bits)
    #expect(span.offset == expected)
    expected += span.bytes
  }
  #expect(expected == architecture.registerBytes)
  #expect(architecture.registerSpan(architecture.registerCount) == nil)
  let counter = registers[Int(architecture.programCounter)]
  #expect(counter.attribute(forName: "type")?.stringValue == "code_ptr")
}
