import Darwin
import HostedMetalGPU
@testable import MacDisplay
import Metal
import TarwinGPU
import TvGpuGuest
import XCTest

@MainActor
private final class GPUTransportProbe: HostedGPUAccounting, HostedFenceSink {
  func charge(_ allocation: inout GpuAllocation, client: UInt64) -> Bool { true }
  func release(_ allocation: inout GpuAllocation, client: UInt64) -> Bool { true }
  func signal(_ value: UInt64) -> Bool { true }
  func disconnect() {}
}

final class GPUTransportTests: XCTestCase {
  @MainActor
  func testTransportOwnsGPUOutputAndFrameAcknowledgement() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let probe = GPUTransportProbe()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: probe))
    let transport = try XCTUnwrap(MacDisplayGPUTransport(gpu: gpu, compositor: 7))
    var presentations = 0
    var acceptedPresentations = 0
    transport.presentationHandler = { _, accepted in
      presentations += 1
      if accepted { acceptedPresentations += 1 }
    }
    let output = try XCTUnwrap(transport.makeOutput(id: 12))
    XCTAssertTrue(output.updateMode(width: 64, height: 64, scale: 1, refreshHz: 60))
    let mode = try XCTUnwrap(transport.mode(forOutput: 12))
    XCTAssertEqual(mode.output, 12)

    let (grant, _) = try XCTUnwrap(gpu.register(
      client: 3, context: 4, compositor: 7, epoch: 1, surface: 5, width: 8, height: 8,
      fence: probe))
    var lane = MetalPresentationLane(grant)
    let now = mach_absolute_time()
    let deadline = now + 100_000_000
    let command = try XCTUnwrap(lane.present(
      by: 3, epoch: 1, now: now, deadline: deadline, operation: .clear(0xff20_aa40),
      canRead: { _ in false },
      submit: { gpu.submit($0, client: 3, context: 4, surface: 5, now: now, deadline: deadline) }))
    let render = try await poll("Transport test surface did not render") {
      gpu.pollRenders().first
    }
    XCTAssertEqual(render.phase, .rendered)
    XCTAssertTrue(lane.complete(render.bytes))
    XCTAssertTrue(gpu.compose(
      output: mode.output, generation: mode.generation, compositor: 7,
      placements: [HostedPlacement(client: 3, command: command, x: 0, y: 0)]))

    let copy = try await poll("Transport did not collect the completed composition") {
      transport.offerCompletedFrame(output: mode.output)
    }
    let frame = try XCTUnwrap(copy.frame)
    XCTAssertEqual(copy.receipts.map(\.phase), [.released])
    XCTAssertTrue(lane.complete(try XCTUnwrap(copy.receipts.first).bytes))
    XCTAssertEqual(presentations, 0)

    transport.presentationFinished(.presented(frame.id, time: 1))
    XCTAssertEqual(presentations, 1)
    XCTAssertEqual(acceptedPresentations, 1)
    XCTAssertEqual(
      gpu.hit(output: mode.output, generation: mode.generation, x: 0, y: 0)?.surface, 5)
    output.stop()
  }

  @MainActor
  func testReplacementOutputStartsAtGPUGeneration() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let probe = GPUTransportProbe()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: probe))
    let transport = try XCTUnwrap(MacDisplayGPUTransport(gpu: gpu, compositor: 7))
    let output = try XCTUnwrap(transport.makeOutput(id: 14))
    XCTAssertEqual(output.generation, 0)
    XCTAssertTrue(output.updateMode(width: 32, height: 32, scale: 1, refreshHz: 60))
    let firstGeneration = output.generation
    XCTAssertEqual(transport.mode(forOutput: 14)?.generation, firstGeneration)

    output.stop()
    XCTAssertNil(transport.mode(forOutput: 14))
    let replacement = try XCTUnwrap(transport.makeOutput(id: 14))
    XCTAssertEqual(replacement.generation, firstGeneration)
    XCTAssertTrue(replacement.updateMode(width: 32, height: 32, scale: 1, refreshHz: 60))
    XCTAssertEqual(replacement.generation, firstGeneration + 1)
    XCTAssertEqual(transport.mode(forOutput: 14)?.generation, firstGeneration + 1)
    replacement.stop()
  }

  @MainActor
  private func poll<T>(_ message: String, _ body: () -> T?) async throws -> T {
    let limit = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < limit {
      if let result = body() { return result }
      try await Task.sleep(for: .milliseconds(5))
    }
    return try XCTUnwrap(nil as T?, message)
  }
}
