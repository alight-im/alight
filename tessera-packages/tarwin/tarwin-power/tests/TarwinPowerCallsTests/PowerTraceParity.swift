import TarwinPower
import TarwinTrace
import XCTest

/// The power state machine's trace words against the trace rings' own
/// definition of a power state change.
final class PowerTraceParityTests: XCTestCase {
  func testEveryStateChangeIsThePowerEventTheTraceServiceDecodes() throws {
    var machine = SystemPowerStateMachine(
      bootNow: 0, standby: StandbyPolicy(maintenanceBudget: 100, spuriousLimit: 2)!)
    var events: [PowerStateEvent] = []
    events.append(try XCTUnwrap(machine.beginSleep(.connectedStandby, at: 1)))
    events.append(try XCTUnwrap(machine.finishSleep(.wake(.timer), at: 2)).event)
    events.append(try XCTUnwrap(machine.beginSleep(.connectedStandby, at: 3)))
    events.append(try XCTUnwrap(machine.finishSleep(.wake(.interrupt), at: 4)).event)
    events.append(try XCTUnwrap(machine.beginSleep(.suspendToIdle, at: 5)))
    events.append(try XCTUnwrap(machine.finishSleep(.platformRefused, at: 6)).event)
    events.append(try XCTUnwrap(machine.powerOff(at: 7)))

    for event in events {
      // What the kernel emit site writes for this change.
      let emitted = KernelEvent.powerState(
        domain: event.traceSubject, previous: event.tracePrevious, next: event.traceNext)
      let record = try XCTUnwrap(emitted.record(monotonicNanos: event.boot))
      XCTAssertEqual(record.kind, .power)
      XCTAssertEqual(record.subject, event.traceSubject)
      XCTAssertEqual(record.value, event.traceValue)

      // What the trace service reads back, and what the power service makes
      // of it.
      guard case .powerState(let domain, let previous, let next)? = KernelEvent(record) else {
        return XCTFail("a power record did not decode as a power state change")
      }
      XCTAssertEqual(domain, 0)
      XCTAssertEqual(
        PowerStateEvent(
          boot: record.monotonicNanos, traceValue: UInt64(previous) | UInt64(next) << 32), event)
    }
  }
}
