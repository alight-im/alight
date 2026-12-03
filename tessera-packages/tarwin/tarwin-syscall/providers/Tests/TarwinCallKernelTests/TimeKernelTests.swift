import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import TarwinTime
import TarwinTimeKernel
import XCTest

extension Host.Machine: TimeCallMachine {
  func clockCounter() -> UInt64 { host.counter }
  func cpuTimeOfCurrentThread() -> UInt64 { host.currentThreadCpu }
  func clocksChanged(_ clocks: SystemClocks, counter: UInt64) {
    host.replans.append(clocks.read(counter: counter)?.utc)
  }
}

typealias Time = KernelTimeContext<Host.Machine>
typealias TimeKernelCalls = CallProviderRouter<
  TimeCalls<Time>, CallProviderRouter<TimeDetailsCalls<Time>, ClockCalls<Time>>
>

/// A kernel's clocks on a counter the test advances, and a time service: a
/// process that holds the registered `Clock` resource. A second process
/// holds the `Power` resource and an ordinary object.
struct ClockFixture {
  static let second: UInt64 = 1_000_000_000
  let host: Host
  let clocks: KernelClockSpace
  let service, other: UnsafeMutablePointer<ProcessCallState>
  let clock, power, event: UInt64
  let powerKoid: UInt64

  init(host: Host, frequency: UInt64 = ClockFixture.second, utc: UInt64? = nil, handles: Int = 16) {
    self.host = host
    service = host.process(handles: handles)
    other = host.process(handles: 16)
    let slots = UnsafeMutableBufferPointer<ResourceSlot>.allocate(capacity: TarwinResourceKind.kindCount)
    slots.initialize(repeating: ResourceSlot())
    let directory = UnsafeMutablePointer<ResourceDirectory>.allocate(capacity: 1)
    directory.initialize(to: ResourceDirectory(slots: slots)!)
    let clockObject = host.make(TarwinKind.resource, rights: ResourceDirectory.maximumRights)
    let powerObject = host.make(TarwinKind.resource, rights: ResourceDirectory.maximumRights)
    precondition(directory.pointee.register(clockObject.pointee, kind: .clock) == .created)
    precondition(directory.pointee.register(powerObject.pointee, kind: .power) == .created)
    directory.pointee.seal()
    host.tasks.pointee.bind(resources: UnsafePointer(directory))
    clock = host.install(clockObject, rights: ResourceDirectory.maximumRights, in: service)
    power = host.install(powerObject, rights: ResourceDirectory.maximumRights, in: other)
    event = host.install(
      host.make(TarwinKind.node, rights: TarwinRights.genericMask), rights: TarwinRights.inspect,
      in: other)
    powerKoid = powerObject.pointee.koid
    let state = UnsafeMutablePointer<KernelClockState>.allocate(capacity: 1)
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16384, alignment: 16384)
    clocks = KernelClockSpace(
      state: state, freshPage: page, frequency: frequency, counter: host.counter, utc: utc,
      clockResource: clockObject.pointee.koid, powerResource: powerKoid)!
  }

  func calls(_ process: UnsafeMutablePointer<ProcessCallState>? = nil) -> TimeKernelCalls {
    let context = Time(task: host.taskContext(process ?? service), clocks: clocks)
    return CallProviderRouter(
      first: TimeCalls(clock: context),
      second: CallProviderRouter(
        first: TimeDetailsCalls(context: context), second: ClockCalls(context: context)))
  }

  func read(_ clock: UInt64) -> CallResult {
    var kernel = calls()
    return kernel.call(TarwinCall.timeRead, [clock])
  }

  /// `Time.realtimeDetails` into user memory: offset, synchronised, last
  /// set, error bound.
  func details() -> (status: UInt64, offset: Int64, synchronised: UInt8, lastSet: UInt64, bound: UInt64) {
    var kernel = calls()
    let at = 32
    let result = kernel.call(TarwinCall.timeRealtimeDetails, [Host.userBase + UInt64(at * 8)])
    return (
      result.status, Int64(bitPattern: host.words[at]), UInt8(truncatingIfNeeded: host.words[at + 1]),
      host.words[at + 2], host.words[at + 3]
    )
  }
}

private let refusedArgument = syscallStatus(1, 1)
private let refusedHandle = syscallStatus(2, 1)
private let refusedType = syscallStatus(3, 1)
private let refusedAccess = syscallStatus(4, 1)

final class TimeKernelTests: XCTestCase {
  private let utc: UInt64 = 1_800_000_000 * ClockFixture.second

  func testMonotonicAndBootFollowTheCounterAndCpuClocksFollowTheScheduler() {
    let host = Host(events: 4)
    host.counter = 1_000
    let fixture = ClockFixture(host: host)
    host.counter += 5_000
    XCTAssertEqual(fixture.read(0).first, 5_000)
    XCTAssertEqual(fixture.read(1).first, 5_000)
    host.report(
      usage: ProcessUsage(startTime: 0, cpuTime: 77, residentBytes: 0, mappedBytes: 0),
      ofProcess: fixture.service.pointee.koid)
    host.currentThreadCpu = 33
    XCTAssertEqual(fixture.read(3).first, 77)
    XCTAssertEqual(fixture.read(4).first, 33)
    let unknown = fixture.read(5)
    XCTAssertEqual(unknown.status, refusedArgument)
  }

  func testRealtimeIsUnavailableUntilTheTimeServiceSetsIt() {
    let host = Host(events: 4)
    let fixture = ClockFixture(host: host)
    XCTAssertNotEqual(fixture.read(2).status, 0)
    XCTAssertNotEqual(fixture.details().status, 0)
    var kernel = fixture.calls()
    host.counter = 4_000
    XCTAssertEqual(kernel.call(TarwinCall.clockStep, [fixture.clock, utc, 250, 1]).status, 0)
    host.counter = 10_000
    let now = fixture.read(2)
    XCTAssertEqual(now.status, 0)
    XCTAssertEqual(now.first, utc + 6_000)
    let details = fixture.details()
    XCTAssertEqual(details.status, 0)
    XCTAssertEqual(details.offset, Int64(utc + 6_000) - 10_000)
    XCTAssertEqual(details.synchronised, 1)
    XCTAssertEqual(details.lastSet, 4_000)
    XCTAssertEqual(details.bound, 250)
    // The timers were told once, with the page already showing the new UTC.
    XCTAssertEqual(host.replans, [utc])
  }

  func testBootTimeUtcIsReportedAsNotSynchronised() {
    let host = Host(events: 4)
    let fixture = ClockFixture(host: host, utc: utc)
    host.counter = 500
    XCTAssertEqual(fixture.read(2).first, utc + 500)
    let details = fixture.details()
    XCTAssertEqual(details.status, 0)
    XCTAssertEqual(details.synchronised, 0)
    XCTAssertEqual(details.bound, 0)
  }

  func testOnlyTheClockResourceSetsUtc() {
    let host = Host(events: 4)
    let fixture = ClockFixture(host: host, utc: utc)
    var stranger = fixture.calls(fixture.other)
    // The Power resource is a resource, but not this one.
    for number in [TarwinCall.clockStep, TarwinCall.clockSlew] {
      XCTAssertEqual(stranger.call(number, [fixture.power, 5, 0, 1]).status, refusedAccess)
      XCTAssertEqual(stranger.call(number, [fixture.event, 5, 0, 1]).status, refusedType)
      XCTAssertEqual(stranger.call(number, [0xdead_0000, 5, 0, 1]).status, refusedHandle)
      // The time service's handle is a name in its own table only.
      XCTAssertNotEqual(stranger.call(number, [fixture.clock &+ 0x1_0000, 5, 0, 1]).status, 0)
    }
    XCTAssertEqual(stranger.call(TarwinCall.clockLeap, [fixture.power, 0, 0]).status, refusedAccess)
    // A handle to the Clock resource that lost `inspect` proves nothing.
    let weak = host.install(
      host.object(fixture.clock, of: fixture.service), rights: TarwinRights.transfer,
      in: fixture.other)
    XCTAssertEqual(stranger.call(TarwinCall.clockStep, [weak, 5, 0, 1]).status, refusedAccess)
    host.counter = 900
    XCTAssertEqual(fixture.read(2).first, utc + 900)
    XCTAssertEqual(fixture.details().synchronised, 0)
    XCTAssertTrue(host.replans.isEmpty)
    // The kernel's own callers are held to the same authority.
    XCTAssertFalse(
      fixture.clocks.update(.stepUTC(5), authorizedBy: fixture.powerKoid, machine: host.machine(0)))
    XCTAssertEqual(fixture.read(2).first, utc + 900)
  }

  func testNoResourceIsProvenBeforeTheRegistryIsBound() {
    let host = Host(events: 4)
    let process = host.process(handles: 8)
    let object = host.make(TarwinKind.resource, rights: ResourceDirectory.maximumRights)
    let name = host.install(object, rights: ResourceDirectory.maximumRights, in: process)
    guard case .accessDenied = host.taskContext(process).proveResource(name, kind: .clock) else {
      return XCTFail("an unregistered resource proved authority")
    }
  }

  func testASlewCorrectsWithoutADiscontinuityAndConverges() {
    let host = Host(events: 4)
    let fixture = ClockFixture(host: host)
    var kernel = fixture.calls()
    let slew = UInt64(bitPattern: 1_000_000)
    // There is nothing to correct while UTC is unset.
    XCTAssertNotEqual(kernel.call(TarwinCall.clockSlew, [fixture.clock, slew, 0, 1]).status, 0)
    XCTAssertEqual(kernel.call(TarwinCall.clockStep, [fixture.clock, utc, 0, 1]).status, 0)
    host.counter = ClockFixture.second
    let before = fixture.read(2).first
    XCTAssertEqual(kernel.call(TarwinCall.clockSlew, [fixture.clock, slew, 900, 0]).status, 0)
    XCTAssertEqual(fixture.read(2).first, before)
    var last = before
    for _ in 0..<50 {
      host.counter += ClockFixture.second / 10
      let now = fixture.read(2).first
      XCTAssertGreaterThanOrEqual(now, last)
      last = now
    }
    host.counter = 61 * ClockFixture.second
    XCTAssertEqual(fixture.read(2).first, before + 60 * ClockFixture.second + 1_000_000)
    let details = fixture.details()
    XCTAssertEqual(details.synchronised, 0)
    XCTAssertEqual(details.lastSet, ClockFixture.second)
    XCTAssertEqual(details.bound, 900)
    XCTAssertEqual(host.replans.count, 2)
  }

  func testALeapSecondIsSmearedOverADayAndOnlyOneAtATime() {
    let day = 86_400 * ClockFixture.second
    var after: [UInt64] = []
    for kind in [UInt64(0), 1] {
      let host = Host(events: 4)
      let fixture = ClockFixture(host: host, utc: utc)
      var kernel = fixture.calls()
      XCTAssertEqual(kernel.call(TarwinCall.clockLeap, [fixture.clock, 2, 10]).status, refusedArgument)
      let start = 10 * ClockFixture.second
      XCTAssertEqual(kernel.call(TarwinCall.clockLeap, [fixture.clock, kind, start]).status, 0)
      host.counter = start
      XCTAssertEqual(fixture.read(2).first, utc + start)
      // A second smear cannot start inside the first one's day.
      XCTAssertNotEqual(kernel.call(TarwinCall.clockLeap, [fixture.clock, kind, start + 5]).status, 0)
      var last = fixture.read(2).first
      for _ in 0..<24 {
        host.counter += day / 24
        let now = fixture.read(2).first
        XCTAssertGreaterThan(now, last)
        last = now
      }
      host.counter = start + day + ClockFixture.second
      after.append(fixture.read(2).first)
      // A leap does not change what is known of the clock's source.
      XCTAssertEqual(fixture.details().synchronised, 0)
      // The start must not be in the past.
      XCTAssertNotEqual(kernel.call(TarwinCall.clockLeap, [fixture.clock, kind, start]).status, 0)
    }
    let unsmeared = utc + 10 * ClockFixture.second + day + ClockFixture.second
    XCTAssertEqual(after[0], unsmeared - ClockFixture.second)
    XCTAssertEqual(after[1], unsmeared + ClockFixture.second)
  }

  func testTheClocksStopForASuspendAndBootCountsTheSleep() {
    let host = Host(events: 4)
    let fixture = ClockFixture(host: host, utc: utc)
    let machine = host.machine(0)
    host.counter = 2_000
    // The Clock resource does not suspend the clocks.
    let clockKoid = host.object(fixture.clock, of: fixture.service).pointee.koid
    XCTAssertFalse(fixture.clocks.update(.suspend, authorizedBy: clockKoid, machine: machine))
    XCTAssertTrue(fixture.clocks.update(.suspend, authorizedBy: fixture.powerKoid, machine: machine))
    for clock in [UInt64(0), 1, 2] { XCTAssertNotEqual(fixture.read(clock).status, 0) }
    var kernel = fixture.calls()
    XCTAssertNotEqual(kernel.call(TarwinCall.clockStep, [fixture.clock, utc, 0, 1]).status, 0)
    host.counter = 9_000_000
    XCTAssertTrue(
      fixture.clocks.update(.resume(sleptNS: 700_000), authorizedBy: fixture.powerKoid, machine: machine))
    host.counter += 50
    XCTAssertEqual(fixture.read(0).first, 2_050)
    XCTAssertEqual(fixture.read(1).first, 702_050)
    XCTAssertEqual(fixture.read(2).first, utc + 702_050)
    XCTAssertEqual(host.replans.count, 2)
  }

  /// A process reading the mapped page computes what the call answers.
  func testTheTimePageAndTheCallAgree() {
    let host = Host(events: 4)
    host.counter = 123_456
    let fixture = ClockFixture(host: host, frequency: 24_000_000)
    var kernel = fixture.calls()
    let reader = TimePageReader(page: fixture.clocks.page)!
    var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
    for round in 0..<2_000 {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      host.counter += seed >> 40
      if round == 100 {
        XCTAssertEqual(kernel.call(TarwinCall.clockStep, [fixture.clock, utc, 0, 1]).status, 0)
      }
      if round % 500 == 499 {
        let slew = UInt64(bitPattern: round % 1000 == 499 ? -40_000 : 90_000)
        XCTAssertEqual(kernel.call(TarwinCall.clockSlew, [fixture.clock, slew, 0, 1]).status, 0)
      }
      let page = reader.read { host.counter }!
      XCTAssertEqual(fixture.read(0).first, page.monotonic)
      XCTAssertEqual(fixture.read(1).first, page.boot)
      let realtime = fixture.read(2)
      XCTAssertEqual(realtime.status == 0 ? realtime.first : nil, page.utc)
    }
  }

  func testResolutionIsTheCounterPeriodRoundedUp() {
    let host = Host(events: 4)
    for (frequency, coarser) in [(UInt64(24_000_000), true), (1_000_000_000, false)] {
      let fixture = ClockFixture(host: host, frequency: frequency)
      var kernel = fixture.calls()
      let resolution = kernel.call(TarwinCall.timeResolution, [0])
      XCTAssertEqual(resolution.status, 0)
      // No two readings closer than one tick differ, and one tick fits.
      XCTAssertGreaterThanOrEqual(resolution.first * frequency, 1_000_000_000)
      XCTAssertLessThan((resolution.first - 1) * frequency, 1_000_000_000)
      XCTAssertEqual(resolution.first > 1, coarser)
      for clock in UInt64(1)...4 {
        XCTAssertEqual(kernel.call(TarwinCall.timeResolution, [clock]).first, resolution.first)
      }
      XCTAssertEqual(kernel.call(TarwinCall.timeResolution, [5]).status, refusedArgument)
    }
  }

  func testMalformedClockCallsChangeNothing() {
    let host = Host(events: 4)
    let fixture = ClockFixture(host: host, utc: utc)
    var kernel = fixture.calls()
    XCTAssertEqual(kernel.call(TarwinCall.clockStep, [fixture.clock, 5, 0, 2]).status, refusedArgument)
    XCTAssertEqual(kernel.call(TarwinCall.clockSlew, [fixture.clock, 5, 0, 9]).status, refusedArgument)
    XCTAssertEqual(kernel.call(TarwinCall.clockStep, [fixture.clock, 5, 0]).status, refusedArgument)
    XCTAssertEqual(kernel.call(TarwinCall.clockLeap, [fixture.clock, 0]).status, refusedArgument)
    // A details buffer outside the caller's memory.
    XCTAssertNotEqual(kernel.call(TarwinCall.timeRealtimeDetails, [8]).status, 0)
    XCTAssertEqual(fixture.read(2).first, utc)
    XCTAssertTrue(host.replans.isEmpty)
  }
}
