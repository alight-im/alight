import TarwinSched
import TarwinTime
import XCTest

@testable import TarwinSchedPorts

private enum TestParavirtualBarrier: SchedulerParavirtualMemoryBarrier {
  static func memoryBarrier() {}
}

/// Pinned backing for one steal record per virtual CPU. Records use the x64
/// wire shape in these behavioural tests because validation is independent
/// of the architecture and successful admission samples through the time
/// package's format contract.
private final class ParavirtualLaneMemory {
  let memory: UnsafeMutableRawPointer
  let count: Int

  init(count: Int) {
    self.count = count
    memory = UnsafeMutableRawPointer.allocate(byteCount: 64 * count, alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64 * count)
  }

  deinit { memory.deallocate() }

  func lane(cpu: Int, format: ParavirtualStealFormat = .x64) -> ParavirtualStealLane {
    guard let lane = unsafe ParavirtualStealLane(
      cpu: UInt64(cpu), cpuCount: UInt64(count), format: format,
      record: UnsafeRawPointer(memory.advanced(by: cpu * 64)))
    else { fatalError("valid lane construction refused") }
    return lane
  }
}

/// Fixed-memory state matching the kernel composition's pinned directory and
/// charge table. No thread bindings are needed to test boot lane validation;
/// that object graph is covered by the scheduler package's accounting tests.
private final class ParavirtualLaneSetFixture {
  let cpuCount: Int
  let memory: ParavirtualLaneMemory
  let bindingSlots: UnsafeMutableBufferPointer<CPUAccountingBindingSlot>
  let bindingIndex: UnsafeMutableBufferPointer<Int>
  let chargeSlots: UnsafeMutableBufferPointer<ParavirtualCPUChargeSlot>
  let state: UnsafeMutablePointer<ParavirtualSchedulerCPUAccountingState>
  let visited: UnsafeMutableBufferPointer<UInt64>

  init(cpuCount: Int, scratchWords: Int? = nil) {
    self.cpuCount = cpuCount
    memory = ParavirtualLaneMemory(count: cpuCount)
    bindingSlots = .allocate(capacity: 2)
    bindingIndex = .allocate(capacity: 2)
    chargeSlots = .allocate(capacity: cpuCount)
    state = .allocate(capacity: 1)
    visited = .allocate(capacity: scratchWords ?? (cpuCount + 63) / 64)
    bindingSlots.initialize(repeating: CPUAccountingBindingSlot())
    bindingIndex.initialize(repeating: -1)
    chargeSlots.initialize(repeating: ParavirtualCPUChargeSlot())
    visited.initialize(repeating: 0)
    let directory = unsafe FixedCPUAccountingBinding(storage: bindingSlots, index: bindingIndex)
    guard let machine = unsafe ParavirtualCPUChargeMachine(storage: chargeSlots) else {
      fatalError("valid charge machine storage refused")
    }
    state.initialize(to: ParavirtualSchedulerCPUAccountingState(
      directory: directory, chargeMachine: machine))
  }

  deinit {
    visited.deinitialize()
    visited.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
    chargeSlots.deinitialize()
    chargeSlots.deallocate()
    bindingIndex.deinitialize()
    bindingIndex.deallocate()
    bindingSlots.deinitialize()
    bindingSlots.deallocate()
  }

  func lane(cpu: Int, format: ParavirtualStealFormat = .x64) -> ParavirtualStealLane {
    memory.lane(cpu: cpu, format: format)
  }

  func admit(_ lanes: [ParavirtualStealLane], format: ParavirtualStealFormat = .x64)
    -> ParavirtualSchedulerLaneSetAdmission
  {
    lanes.withUnsafeBufferPointer { buffer in
      unsafe admitParavirtualSchedulerLaneSet<TestParavirtualBarrier>(
        lanes: buffer, format: format, barrierType: TestParavirtualBarrier.self, into: state, at: 1_000, visited: visited)
    }
  }
}

/// Boot composition of section 23.7's paravirtual scheduler accounting.
/// These tests are behavioural rather than format trivia: invalid input must
/// never partially mutate a machine, while a valid complete set becomes live
/// accounting evidence in one bounded boot operation.
final class ParavirtualSchedulerPortTests: XCTestCase {
  func testCompleteLaneSetAdmitsEveryCPU() {
    let fixture = ParavirtualLaneSetFixture(cpuCount: 4)
    let lanes = (0..<4).map { fixture.lane(cpu: $0) }
    XCTAssertEqual(fixture.admit(lanes), .admitted)
    XCTAssertNil(fixture.state.pointee.accountingFailure)
  }

  func testWrongLaneCountIsRefusedBeforeMutation() {
    let fixture = ParavirtualLaneSetFixture(cpuCount: 2)
    XCTAssertEqual(
      fixture.admit([fixture.lane(cpu: 0)]),
      .invalid(.wrongCount(expected: 2, actual: 1)))
    // Validation is atomic composition evidence. After a malformed boot input
    // is repaired, the same still-unadmitted machine accepts the valid set.
    XCTAssertEqual(fixture.admit([fixture.lane(cpu: 0), fixture.lane(cpu: 1)]), .admitted)
  }

  func testArchitectureFormatMismatchIsRefusedBeforeMutation() {
    let fixture = ParavirtualLaneSetFixture(cpuCount: 2)
    let outcome = fixture.admit(
      [fixture.lane(cpu: 0), fixture.lane(cpu: 1, format: .arm)])
    XCTAssertEqual(outcome, .invalid(.formatMismatch(lane: 1, expected: .x64, actual: .arm)))
    XCTAssertEqual(fixture.admit([fixture.lane(cpu: 0), fixture.lane(cpu: 1)]), .admitted)
  }

  func testDuplicateCPUIsRefusedBeforeMutation() {
    let fixture = ParavirtualLaneSetFixture(cpuCount: 2)
    XCTAssertEqual(
      fixture.admit([fixture.lane(cpu: 0), fixture.lane(cpu: 0)]),
      .invalid(.duplicateOrInvalidCPU(lane: 1, cpu: 0)))
    XCTAssertEqual(fixture.admit([fixture.lane(cpu: 0), fixture.lane(cpu: 1)]), .admitted)
  }

  func testOutOfRangeCPUIsRefusedBeforeMutation() {
    let fixture = ParavirtualLaneSetFixture(cpuCount: 2)
    let foreignMemory = ParavirtualLaneMemory(count: 4)
    XCTAssertEqual(
      fixture.admit([fixture.lane(cpu: 0), foreignMemory.lane(cpu: 3)]),
      .invalid(.duplicateOrInvalidCPU(lane: 1, cpu: 3)))
    XCTAssertEqual(fixture.admit([fixture.lane(cpu: 0), fixture.lane(cpu: 1)]), .admitted)
  }

  func testValidationScratchTooSmallIsRefusedBeforeMutation() {
    let fixture = ParavirtualLaneSetFixture(cpuCount: 128, scratchWords: 1)
    let lanes = (0..<128).map { fixture.lane(cpu: $0) }
    XCTAssertEqual(fixture.admit(lanes), .invalid(.scratchTooSmall(requiredWords: 2, actualWords: 1)))
  }

  func testDuplicateAdmissionIsReportedWithCPUIdentity() {
    let fixture = ParavirtualLaneSetFixture(cpuCount: 2)
    let lanes = [fixture.lane(cpu: 0), fixture.lane(cpu: 1)]
    XCTAssertEqual(fixture.admit(lanes), .admitted)
    XCTAssertEqual(
      fixture.admit(lanes),
      .chargeRefused(cpu: 0, refusal: .duplicate))
  }

  /// Validation and admission are linear in the machine's CPU count, with
  /// the count itself the only input size. Repetition keeps an accidental
  /// cross-product scan visible in wall time while assertions keep the
  /// outcome behavioural.
  func testLargeMachineValidationAndAdmissionComplete() {
    measureOperations {
      let fixture = ParavirtualLaneSetFixture(cpuCount: 1_024)
      let lanes = (0..<1_024).map { fixture.lane(cpu: $0) }
      XCTAssertEqual(fixture.admit(lanes), .admitted)
    }
  }
}
