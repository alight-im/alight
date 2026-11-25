import Foundation
import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import TarwinTime
import TarwinTimeKernel
import Testing

// Section 31 row "Time" against the kernel's own clocks: `Time.read`,
// `Time.resolution`, `Time.realtimeDetails` and the time service's
// `Clock.step`, `Clock.slew` and `Clock.leap` go through the entry
// dispatcher into `TimeCalls`, `TimeDetailsCalls` and `ClockCalls` over
// `KernelTimeContext`, whose clocks (`KernelClockSpace`) are the one writer
// of the time page a process reads through `TimePage`. The `Clock` resource
// is proved against the kernel's sealed resource directory.
//
// What stands in for a machine: the counter advances when a test says so
// (the same counter the kernel and the process read), and the scheduler's
// CPU accounts are numbers the test reports.

/// The machine's counter, the scheduler's accounts of CPU time, and what the
/// timers were told when the clocks changed.
final class Timekeeping: CounterSource, @unchecked Sendable {
  private let lock = NSLock()
  private var counter: UInt64 = 0
  private var threadCpu: [UInt64: UInt64] = [:]
  private var processCpu: [UInt64: UInt64] = [:]
  private var replanned: [UInt64?] = []

  func ticks() -> UInt64 { lock.withLock { counter } }
  func advance(_ ticks: UInt64) { lock.withLock { counter += ticks } }
  func ran(thread: UInt64, of process: UInt64, for nanoseconds: UInt64) {
    lock.withLock {
      threadCpu[thread, default: 0] += nanoseconds
      processCpu[process, default: 0] += nanoseconds
    }
  }
  func cpu(thread: UInt64) -> UInt64 { lock.withLock { threadCpu[thread] ?? 0 } }
  func cpu(process: UInt64) -> UInt64 { lock.withLock { processCpu[process] ?? 0 } }
  func replan(utc: UInt64?) { lock.withLock { replanned.append(utc) } }
  /// UTC as the page showed it each time the timers were replanned.
  var replans: [UInt64?] { lock.withLock { replanned } }
}

extension TaskKernel.Machine: TaskUsageMachine {
  func usage(ofProcess process: UnsafeMutablePointer<ProcessCallState>) -> ProcessUsage {
    ProcessUsage(
      startTime: 0, cpuTime: kernel.timekeeping.cpu(process: process.pointee.koid),
      residentBytes: 0, mappedBytes: 0)
  }
  func cpuTime(
    ofThread thread: UnsafePointer<ObjectHeader>,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64 { kernel.timekeeping.cpu(thread: thread.pointee.koid) }
  func cpuTime(ofJob job: UnsafePointer<ObjectHeader>) -> UInt64 { 0 }
}

extension TaskKernel.Machine: TimeCallMachine {
  func clockCounter() -> UInt64 { kernel.timekeeping.ticks() }
  func cpuTimeOfCurrentThread() -> UInt64 { kernel.timekeeping.cpu(thread: thread) }
  func clocksChanged(_ clocks: SystemClocks, counter: UInt64) {
    kernel.timekeeping.replan(utc: clocks.read(counter: counter)?.utc)
  }
}

/// The trap of one thread: the entry dispatcher in front of the kernel's
/// time and clock providers.
struct ClockGate: NativeGate {
  typealias Time = KernelTimeContext<TaskKernel.Machine>
  let kernel: TaskKernel
  let clocks: KernelClockSpace
  let process: TaskKernel.Process
  let thread: UInt64
  let isa: CallISA
  var slot = 0
  var entries = 0

  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    let machine = TaskKernel.Machine(
      kernel: kernel, threadSlot: slot, objectWait: false, thread: thread, process: process)
    let time = Time(
      task: KernelTaskContext(
        tasks: kernel.tasks, process: process, thread: thread, machine: machine),
      clocks: clocks)
    var provider = CallProviderRouter(
      first: TimeCalls(clock: time),
      second: CallProviderRouter(
        first: TimeDetailsCalls(context: time), second: ClockCalls(context: time)))
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: machine.userRange,
        number: number, registers: registers, scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private let second: UInt64 = 1_000_000_000
private let day: UInt64 = 86_400 * second
/// A wall-clock instant: nanoseconds since 1970.
private let epoch: UInt64 = 1_800_000_000 * second

/// A booted kernel's clocks, the time service (a process holding the
/// registered `Clock` resource) and an application.
private final class ClockWorld {
  let kernel = TaskKernel(rootLimits: TaskKernel.wide)
  let clocks: KernelClockSpace
  let service, application: TaskKernel.Process
  /// The time service's handles: the `Clock` resource, the same with no
  /// right, the `Power` resource, a resource boot never registered, and an
  /// object that is not a resource.
  let clock, bare, power, counterfeit, node: Handle
  let powerKoid: UInt64
  let isa: CallISA
  private let state: UnsafeMutablePointer<KernelClockState>
  private let page: UnsafeMutableRawBufferPointer

  init(isa: CallISA, frequency: UInt64 = second, utc: UInt64? = nil) throws {
    self.isa = isa
    service = try #require(kernel.launch())
    application = try #require(kernel.launch())
    let slots = kernel.slab(ResourceSlot.self, TarwinResourceKind.kindCount)
    slots.initialize(repeating: ResourceSlot())
    let directory = kernel.slab(ResourceDirectory.self, 1)
    directory.initializeElement(at: 0, to: ResourceDirectory(slots: slots)!)
    let clockObject = kernel.object(TarwinKind.resource, rights: ResourceDirectory.maximumRights)
    let powerObject = kernel.object(TarwinKind.resource, rights: ResourceDirectory.maximumRights)
    precondition(directory[0].register(clockObject.pointee, kind: .clock) == .created)
    precondition(directory[0].register(powerObject.pointee, kind: .power) == .created)
    directory[0].seal()
    kernel.tasks.pointee.bind(resources: UnsafePointer(directory.baseAddress!))
    clock = kernel.install(clockObject, rights: ResourceDirectory.maximumRights, in: service)
    bare = kernel.install(clockObject, rights: 0, in: service)
    power = kernel.install(powerObject, rights: ResourceDirectory.maximumRights, in: service)
    counterfeit = kernel.install(
      kernel.object(TarwinKind.resource, rights: ResourceDirectory.maximumRights),
      rights: ResourceDirectory.maximumRights, in: service)
    node = kernel.install(
      kernel.object(TarwinKind.node, rights: TarwinRights.genericMask),
      rights: TarwinRights.inspect, in: service)
    powerKoid = powerObject.pointee.koid
    state = .allocate(capacity: 1)
    page = .allocate(byteCount: 16_384, alignment: 16_384)
    clocks = try #require(
      KernelClockSpace(
        state: state, freshPage: page, frequency: frequency, counter: kernel.timekeeping.ticks(),
        utc: utc, clockResource: clockObject.pointee.koid, powerResource: powerKoid))
  }

  deinit {
    state.deallocate()
    page.deallocate()
  }

  var time: Timekeeping { kernel.timekeeping }

  func tessera(_ process: TaskKernel.Process, thread: UInt64 = 1, slot: Int = 0)
    -> LibTessera<ClockGate>
  {
    LibTessera(
      gate: ClockGate(
        kernel: kernel, clocks: clocks, process: process, thread: thread, isa: isa, slot: slot))
  }

  /// The time page as a process has it mapped, over the machine's counter.
  func mapped() throws -> TimePage<Timekeeping> {
    try #require(TimePage(page: clocks.page, counter: time))
  }

  /// The power controller's half, which no call carries.
  func suspend() -> Bool {
    clocks.update(.suspend, authorizedBy: powerKoid, machine: machine)
  }
  func resume(slept nanoseconds: UInt64) -> Bool {
    clocks.update(.resume(sleptNS: nanoseconds), authorizedBy: powerKoid, machine: machine)
  }
  private var machine: TaskKernel.Machine {
    TaskKernel.Machine(
      kernel: kernel, threadSlot: 0, objectWait: false, thread: 0, process: service)
  }
}

private func code(_ body: () throws -> Void) -> ErrorCode? {
  do {
    try body()
    return nil
  } catch let error as TesseraError {
    return error.code
  } catch {
    return .internal
  }
}

private var clockISAs: [CallISA] { [.aarch64, .x64, .rv64] }

@Test func realtimeIsUnsetUntilTheTimeServiceStepsItAndThenThePageAnswers() throws {
  for isa in clockISAs {
    let world = try ClockWorld(isa: isa)
    var service = world.tessera(world.service)
    var application = world.tessera(world.application)
    let page = try world.mapped()
    world.time.advance(4_000)

    // Nobody set UTC: the page itself answers BadState; only the details
    // call, which has no shared-page form, enters the kernel for the same answer.
    #expect(page.read(.realtime) == nil)
    #expect(code { _ = try application.timeRead(.realtime, page: page) } == .badState)
    #expect(application.gate.entries == 0)
    #expect(code { _ = try application.timeRealtimeDetails() } == .badState)
    #expect(application.gate.entries == 1)

    try service.clockStep(world.clock, utc: epoch, errorBound: 250, source: .trusted)
    // The timers were told once, with the page already showing the new UTC.
    #expect(world.time.replans == [epoch])

    world.time.advance(6_000)
    let before = application.gate.entries
    #expect(try application.timeRead(.realtime, page: page) == epoch + 6_000)
    #expect(try application.timeRead(.monotonic, page: page) == 10_000)
    #expect(try application.timeRead(.boottime, page: page) == 10_000)
    #expect(application.gate.entries == before)
    #expect(try application.timeRead(.realtime) == epoch + 6_000)

    let details = try application.timeRealtimeDetails()
    #expect(details.synchronised)
    #expect(details.lastSet == 4_000)
    #expect(details.errorBound == 250)
    #expect(UInt64(bitPattern: details.monotonicOffset) &+ 10_000 == epoch + 6_000)

    // A second step, by hand, moves UTC back at once and says where it is from.
    try service.clockStep(world.clock, utc: epoch - second, errorBound: 0, source: .manual)
    #expect(try application.timeRead(.realtime, page: page) == epoch - second)
    #expect(try application.timeRealtimeDetails().synchronised == false)
    #expect(world.time.replans.count == 2)
  }
}

@Test func onlyTheRegisteredClockResourceSetsTheClock() throws {
  for isa in clockISAs {
    let world = try ClockWorld(isa: isa, utc: epoch)
    var service = world.tessera(world.service)
    var application = world.tessera(world.application)
    let page = try world.mapped()
    world.time.advance(1_000)

    // A real-time clock read at boot gives UTC, not a synchronised one.
    #expect(try application.timeRealtimeDetails().synchronised == false)

    // The application holds nothing under the name the service uses.
    #expect(
      code { try application.clockStep(world.clock, utc: 5, errorBound: 0, source: .trusted) }
        == .invalidHandle)
    for (handle, expected) in [
      (world.node, ErrorCode.wrongType), (world.bare, .accessDenied), (world.power, .accessDenied),
      (world.counterfeit, .accessDenied), (Handle(raw: 0), .invalidHandle),
    ] {
      #expect(
        code { try service.clockStep(handle, utc: 5, errorBound: 0, source: .trusted) } == expected)
      #expect(
        code { try service.clockSlew(handle, by: 500, errorBound: 0, source: .trusted) } == expected)
      #expect(code { try service.clockLeap(handle, .insertion, startingAtBoot: 9_000) } == expected)
    }
    #expect(try application.timeRead(.realtime, page: page) == epoch + 1_000)
    #expect(try application.timeRealtimeDetails().synchronised == false)
    #expect(world.time.replans.isEmpty)
  }
}

@Test func aSlewCorrectsRealtimeWithoutADiscontinuity() throws {
  for isa in clockISAs {
    let world = try ClockWorld(isa: isa)
    var service = world.tessera(world.service)
    var application = world.tessera(world.application)
    let page = try world.mapped()

    // There is nothing to correct before UTC was set.
    #expect(
      code { try service.clockSlew(world.clock, by: 1_000, errorBound: 0, source: .trusted) }
        == .badState)
    try service.clockStep(world.clock, utc: epoch, errorBound: 0, source: .trusted)

    for correction in [Int64(1_000_000), -3_000_000] {
      world.time.advance(second)
      let start = try application.timeRead(.realtime, page: page)
      let began = try application.timeRead(.monotonic, page: page)
      try service.clockSlew(world.clock, by: correction, errorBound: 900, source: .manual)
      // Nothing jumps at the call.
      #expect(try application.timeRead(.realtime, page: page) == start)
      var last = start
      for _ in 0..<50 {
        world.time.advance(second / 10)
        let now = try application.timeRead(.realtime, page: page)
        let elapsed = try application.timeRead(.monotonic, page: page) - began
        #expect(now >= last)
        // Never further from the uncorrected clock than the correction.
        let drift = Int64(now - start) - Int64(elapsed)
        #expect(abs(drift) <= abs(correction))
        last = now
      }
      // A minute on, the whole correction is in and no more.
      world.time.advance(55 * second)
      let elapsed = try application.timeRead(.monotonic, page: page) - began
      #expect(
        Int64(try application.timeRead(.realtime, page: page) - start) == Int64(elapsed) + correction)
      let details = try application.timeRealtimeDetails()
      #expect(details.synchronised == false)
      #expect(details.lastSet == began)
      #expect(details.errorBound == 900)
    }
    // The page and the kernel computed every reading the same way.
    #expect(try application.timeRead(.realtime) == page.read(.realtime))
  }
}

@Test func aLeapSecondIsSmearedOverADayAndOnlyOneAtATime() throws {
  for isa in clockISAs {
    for kind in [LeapSecondKind.insertion, .deletion] {
      let world = try ClockWorld(isa: isa, utc: epoch)
      var service = world.tessera(world.service)
      var application = world.tessera(world.application)
      let page = try world.mapped()
      let start = 10 * second

      try service.clockLeap(world.clock, kind, startingAtBoot: start)
      world.time.advance(start)
      #expect(try application.timeRead(.realtime, page: page) == epoch + start)
      // A second smear cannot start inside the first one's day.
      #expect(
        code { try service.clockLeap(world.clock, kind, startingAtBoot: start + 5) } == .badState)

      var last = try application.timeRead(.realtime, page: page)
      for _ in 0..<24 {
        world.time.advance(day / 24)
        let now = try application.timeRead(.realtime, page: page)
        #expect(now > last)
        last = now
      }
      world.time.advance(second)
      let unsmeared = epoch + start + day + second
      #expect(
        try application.timeRead(.realtime, page: page)
          == (kind == .insertion ? unsmeared - second : unsmeared + second))
      #expect(try application.timeRead(.realtime) == page.read(.realtime))
      // The start may not lie in the past, and a leap says nothing of the source.
      #expect(code { try service.clockLeap(world.clock, kind, startingAtBoot: start) } == .badState)
      #expect(try application.timeRealtimeDetails().synchronised == false)
      #expect(application.gate.entries == 2)
    }
  }
}

@Test func thePageAndTheKernelAgreeWhileTheTimeServiceMovesTheClock() throws {
  for isa in clockISAs {
    let world = try ClockWorld(isa: isa, frequency: 24_000_000)
    var service = world.tessera(world.service)
    var application = world.tessera(world.application)
    let page = try world.mapped()
    world.time.advance(123_456)
    var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
    var pageReads = 0
    for round in 0..<600 {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      world.time.advance(seed >> 40)
      if round == 50 {
        try service.clockStep(world.clock, utc: epoch, errorBound: 0, source: .trusted)
      }
      if round % 150 == 149 {
        try service.clockSlew(
          world.clock, by: round % 300 == 149 ? -40_000 : 90_000, errorBound: 0, source: .trusted)
      }
      for clock in [Clock.monotonic, .boottime] {
        let before = application.gate.entries
        let fromPage = try application.timeRead(clock, page: page)
        #expect(application.gate.entries == before)
        #expect(try application.timeRead(clock) == fromPage)
        pageReads += 1
      }
      if round >= 50 {
        #expect(try application.timeRead(.realtime) == application.timeRead(.realtime, page: page))
      }
    }
    #expect(pageReads == 1_200)
  }
}

@Test func cpuClocksComeFromTheSchedulerThroughTheKernel() throws {
  for isa in clockISAs {
    let world = try ClockWorld(isa: isa, frequency: 24_000_000)
    let page = try world.mapped()
    var first = world.tessera(world.application, thread: 11)
    var other = world.tessera(world.application, thread: 12)
    let process = world.application.pointee.koid
    world.time.ran(thread: 11, of: process, for: 700)
    world.time.ran(thread: 12, of: process, for: 50)

    // The page has no CPU clock: both reads enter the kernel.
    #expect(try first.timeRead(.threadCpu, page: page) == 700)
    #expect(try other.timeRead(.threadCpu, page: page) == 50)
    #expect(try first.timeRead(.processCpu, page: page) == 750)
    #expect(first.gate.entries == 2)
    // Another process's threads are not counted.
    var service = world.tessera(world.service, thread: 21)
    #expect(try service.timeRead(.processCpu) == 0)

    // No two readings closer than one tick of the counter differ, and one
    // tick fits the resolution.
    let resolution = try first.timeResolution(.monotonic)
    #expect(resolution * 24_000_000 >= second)
    #expect((resolution - 1) * 24_000_000 < second)
    for clock in [Clock.boottime, .realtime, .processCpu, .threadCpu] {
      #expect(try first.timeResolution(clock) == resolution)
    }
  }
}

@Test func theClocksStopForASuspendAndBoottimeCountsTheSleep() throws {
  for isa in clockISAs {
    let world = try ClockWorld(isa: isa, utc: epoch)
    var service = world.tessera(world.service)
    var application = world.tessera(world.application)
    let page = try world.mapped()
    world.time.advance(2_000)

    #expect(world.suspend())
    // While the system suspends the page answers nothing; the read reports
    // the same BadState without asking the kernel what it already knows.
    for clock in [Clock.monotonic, .boottime, .realtime] {
      #expect(page.read(clock) == nil)
      #expect(code { _ = try application.timeRead(clock, page: page) } == .badState)
    }
    #expect(application.gate.entries == 0)
    #expect(
      code { try service.clockStep(world.clock, utc: epoch, errorBound: 0, source: .trusted) }
        == .badState)

    // The counter did not survive the sleep; an independent clock measured it.
    world.time.advance(9_000_000)
    #expect(world.resume(slept: 700_000))
    world.time.advance(50)
    #expect(try application.timeRead(.monotonic, page: page) == 2_050)
    #expect(try application.timeRead(.boottime, page: page) == 702_050)
    #expect(try application.timeRead(.realtime, page: page) == epoch + 702_050)
    #expect(application.gate.entries == 0)
  }
}

/// A thread reads the page while the time service republishes it: a reading
/// taken across an update is discarded, never returned torn.
@Test func aReaderNeverSeesATornPageWhileTheClockIsSlewed() throws {
  let world = try ClockWorld(isa: .aarch64, utc: epoch)
  var service = world.tessera(world.service)
  nonisolated(unsafe) let page = try world.mapped()
  nonisolated(unsafe) var application = world.tessera(world.application, thread: 31, slot: 1)
  let rounds = 20_000
  let done = DispatchSemaphore(value: 0)
  nonisolated(unsafe) var backward = 0
  nonisolated(unsafe) var failures = 0
  let time = world.time
  Thread.detachNewThread {
    var last: UInt64 = 0
    for _ in 0..<rounds {
      time.advance(1_000)
      do {
        let now = try application.timeRead(.realtime, page: page)
        if now < last { backward += 1 }
        last = now
      } catch { failures += 1 }
    }
    done.signal()
  }
  for round in 0..<2_000 {
    try service.clockSlew(
      world.clock, by: round % 2 == 0 ? 400 : -400, errorBound: 0, source: .trusted)
  }
  done.wait()
  #expect(backward == 0)
  #expect(failures == 0)
  #expect(world.time.replans.count == 2_000)
}
