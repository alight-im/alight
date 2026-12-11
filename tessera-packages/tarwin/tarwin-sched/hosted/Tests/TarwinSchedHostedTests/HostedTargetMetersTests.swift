import TarwinArchHostedMachine
import TarwinSched
import TarwinSchedHosted
import XCTest

final class HostedTargetMetersTests: XCTestCase {
  /// The composition pins exactly one independent meter per CPU. A sample
  /// recorded through one CPU's handle is absent from another CPU and from
  /// the aggregate until diagnostics explicitly collect it.
  func testCompositionPinsIndependentPerCPUMetersAndAggregate() throws {
    let composition = try XCTUnwrap(HostedKernelTargetMeterComposition(cpuCount: 2))
    XCTAssertEqual(composition.cpuCount, 2)
    XCTAssertNotNil(composition.meter(on: 0))
    XCTAssertNotNil(composition.meter(on: 1))
    XCTAssertNil(composition.meter(on: -1))
    XCTAssertNil(composition.meter(on: 2))

    let first = try XCTUnwrap(composition.meter(on: 0))
    let second = try XCTUnwrap(composition.meter(on: 1))
    first.recordWake(qos: SchedClass.interactive, nanoseconds: 37)
    first.recordSwitch(withinProcess: false, nanoseconds: 41)

    XCTAssertEqual(first.interactiveWake.count, 1)
    XCTAssertEqual(first.interactiveWake.sum, 37)
    XCTAssertEqual(first.switchBetweenProcesses.count, 1)
    XCTAssertEqual(second.interactiveWake.count, 0)
    XCTAssertEqual(second.switchBetweenProcesses.count, 0)
    XCTAssertEqual(composition.aggregate.interactiveWake.count, 0)
    XCTAssertEqual(composition.aggregate.switchBetweenProcesses.count, 0)

    composition.aggregate.add(first)
    composition.aggregate.add(second)
    XCTAssertEqual(composition.aggregate.interactiveWake.count, 1)
    XCTAssertEqual(composition.aggregate.interactiveWake.sum, 37)
    XCTAssertEqual(composition.aggregate.switchBetweenProcesses.count, 1)
    XCTAssertEqual(composition.aggregate.switchBetweenProcesses.sum, 41)
  }

  /// Machine pinning derives the processor count from the machine itself,
  /// rather than trusting a second hand-copied boot fact.
  func testMachinePinningCoversExactlyTheMachinesProcessors() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    let composition = try XCTUnwrap(HostedKernelTargetMeterComposition.pin(machine: machine))
    XCTAssertEqual(composition.cpuCount, machine.cpuCount)
    XCTAssertNotNil(composition.meter(on: machine.cpuCount - 1))
    XCTAssertNil(composition.meter(on: machine.cpuCount))
  }

  /// Meter handles are copies over the same pinned words, so the owner hook
  /// and a diagnostics reader observe exactly one measurement stream.
  func testMeterCopiesObserveTheSamePinnedStorage() throws {
    let composition = try XCTUnwrap(HostedKernelTargetMeterComposition(cpuCount: 1))
    let writer = try XCTUnwrap(composition.meter(on: 0))
    let reader = try XCTUnwrap(composition.meter(on: 0))

    writer.recordWake(qos: SchedClass.deadline, nanoseconds: 19)
    XCTAssertEqual(reader.deadlineRelease.count, 1)
    XCTAssertEqual(reader.deadlineRelease.sum, 19)
  }

  /// Processor-count evidence is exact rather than saturating or wrapping:
  /// a hosted machine count outside the machine's architectural range cannot
  /// pin measurement storage.
  func testInvalidCPUCountIsRefused() {
    XCTAssertNil(HostedKernelTargetMeterComposition(cpuCount: 0))
    XCTAssertNil(HostedKernelTargetMeterComposition(cpuCount: -1))
    XCTAssertNil(HostedKernelTargetMeterComposition(
      cpuCount: HostedMachine.maximumCPUCount + 1))
  }
}
