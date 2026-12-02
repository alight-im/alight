import XCTest

@testable import TvGpuGuest

private enum TeardownStep: Equatable {
  case doorbells
  case interrupts
  case consumption
  case gpu
  case cpu
  case scanout
  case mappings
  case memory
}

private struct ControlledTeardownHooks: TvGpuQueueTeardownHooks {
  var events: [TeardownStep] = []
  var results: [TeardownStep: Bool] = [
    .doorbells: true,
    .interrupts: true,
    .consumption: true,
    .gpu: true,
    .cpu: true,
    .scanout: true,
    .mappings: true,
    .memory: true,
  ]

  private mutating func poll(_ step: TeardownStep) -> Bool {
    events.append(step)
    return results[step] ?? false
  }

  mutating func stopDoorbells() -> Bool { poll(.doorbells) }
  mutating func stopInterrupts() -> Bool { poll(.interrupts) }
  mutating func stopDeviceConsumption() -> Bool { poll(.consumption) }
  mutating func drainGpuAccess() -> Bool { poll(.gpu) }
  mutating func drainCpuAccess() -> Bool { poll(.cpu) }
  mutating func drainScanoutAccess() -> Bool { poll(.scanout) }
  mutating func invalidateMappings() -> Bool { poll(.mappings) }
  mutating func releaseMemory() -> Bool { poll(.memory) }
}

final class TvGpuQueueTeardownTests: XCTestCase {
  func testSynchronousEvidenceCompletesInNormativeOrderExactlyOnce() {
    var teardown = TvGpuQueueTeardown()
    var hooks = ControlledTeardownHooks()
    XCTAssertEqual(teardown.poll(hooks: &hooks), .complete)
    XCTAssertEqual(
      hooks.events,
      [.doorbells, .interrupts, .consumption, .gpu, .cpu, .scanout, .mappings, .memory])
    XCTAssertTrue(teardown.isComplete)
    let completedEvents = hooks.events.count
    XCTAssertEqual(teardown.poll(hooks: &hooks), .complete)
    XCTAssertEqual(hooks.events.count, completedEvents, "completed teardown reentered platform steps")
  }

  func testIncompleteEvidenceLatchesPriorStepsAndBlocksMemoryRelease() {
    var teardown = TvGpuQueueTeardown()
    var hooks = ControlledTeardownHooks()
    hooks.results[.gpu] = false

    XCTAssertEqual(teardown.poll(hooks: &hooks), .pending(.gpuAccess))
    XCTAssertEqual(hooks.events, [.doorbells, .interrupts, .consumption, .gpu])
    XCTAssertEqual(teardown.poll(hooks: &hooks), .pending(.gpuAccess))
    XCTAssertEqual(
      hooks.events, [.doorbells, .interrupts, .consumption, .gpu, .gpu],
      "a successful stop step was repeated while GPU drain remained incomplete")

    hooks.results[.gpu] = true
    hooks.results[.mappings] = false
    XCTAssertEqual(teardown.poll(hooks: &hooks), .pending(.mappings))
    XCTAssertEqual(
      hooks.events,
      [.doorbells, .interrupts, .consumption, .gpu, .gpu, .gpu, .cpu, .scanout, .mappings])
    XCTAssertFalse(hooks.events.contains(.memory), "memory released before mapping invalidation")

    hooks.results[.mappings] = true
    XCTAssertEqual(teardown.poll(hooks: &hooks), .complete)
    XCTAssertEqual(
      hooks.events,
      [
        .doorbells, .interrupts, .consumption, .gpu, .gpu, .gpu, .cpu, .scanout, .mappings,
        .mappings, .memory,
      ])
  }

  func testIncompleteMemoryReleaseIsTerminalGateAndDoesNotRepeatInvalidation() {
    var teardown = TvGpuQueueTeardown()
    var hooks = ControlledTeardownHooks()
    hooks.results[.memory] = false

    XCTAssertEqual(teardown.poll(hooks: &hooks), .pending(.memory))
    XCTAssertEqual(
      hooks.events,
      [.doorbells, .interrupts, .consumption, .gpu, .cpu, .scanout, .mappings, .memory])
    XCTAssertEqual(teardown.poll(hooks: &hooks), .pending(.memory))
    XCTAssertEqual(
      hooks.events,
      [
        .doorbells, .interrupts, .consumption, .gpu, .cpu, .scanout, .mappings, .memory,
        .memory,
      ],
      "completed invalidation repeated while memory release remained incomplete")

    hooks.results[.memory] = true
    XCTAssertEqual(teardown.poll(hooks: &hooks), .complete)
    XCTAssertEqual(hooks.events.last, .memory)
  }

  func testCpuAndScanoutDrainBothPrecedeInvalidation() {
    var teardown = TvGpuQueueTeardown()
    var hooks = ControlledTeardownHooks()
    hooks.results[.cpu] = false
    XCTAssertEqual(teardown.poll(hooks: &hooks), .pending(.cpuAccess))
    XCTAssertFalse(hooks.events.contains(.scanout))
    XCTAssertFalse(hooks.events.contains(.mappings))

    hooks.results[.cpu] = true
    hooks.results[.scanout] = false
    XCTAssertEqual(teardown.poll(hooks: &hooks), .pending(.scanoutAccess))
    XCTAssertFalse(hooks.events.contains(.mappings))
    XCTAssertFalse(hooks.events.contains(.memory))
  }
}
