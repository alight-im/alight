import XCTest

@testable import TvGpuGuest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Software execution is the portable reference backend. Its fixed-memory
/// command, completion and compositor generation state must not scan or retain
/// completed history; these benchmarks compare early and late batches rather
/// than relying on one machine-dependent absolute time.
final class TvGpuSoftwareScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func allocation(_ bytes: Int) -> UnsafeMutableRawPointer {
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    pointer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    return pointer
  }

  private func writeWireSerial(_ serial: UInt64, at pointer: UnsafeMutableRawPointer) {
    for index in 0..<8 {
      pointer.advanced(by: 16 + index).storeBytes(
        of: UInt8(truncatingIfNeeded: serial >> UInt64(index * 8)), as: UInt8.self)
    }
  }

  private func makeWire(_ grant: MosaicGrant, at pointer: UnsafeMutableRawPointer) {
    let values: [(UInt64, Int, Int)] = [
      (0x3153_4d54, 4, 0), (1, 2, 4), (1, 2, 6), (grant.epoch, 8, 8),
      (grant.surface, 8, 24), (1000, 8, 40), (0xff00_0080, 4, 48),
      (UInt64(grant.width), 4, 52), (UInt64(grant.height), 4, 56),
    ]
    for (value, bytes, offset) in values {
      for index in 0..<bytes {
        pointer.advanced(by: offset + index).storeBytes(
          of: UInt8(truncatingIfNeeded: value >> UInt64(index * 8)), as: UInt8.self)
      }
    }
  }

  private func scaleAssertion(_ batchTimes: [UInt64], iterations: Int, batch: Int, label: String) {
    XCTAssertEqual(batchTimes.count, iterations / batch)
    let half = batchTimes.count / 2
    guard let first = batchTimes[1..<half].min(), let second = batchTimes[half...].min()
    else { return }
    print("tvgpu software \(label): \(Double(second) / Double(batch)) ns per operation")
    print("tvgpu software \(label) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "\(label) minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations")
  }

  func testSurfaceCommandCompletionCostDoesNotGrowWithHistory() {
    let bytes = 8 * 8 * 4
    let targetMemory = allocation(bytes)
    let wireMemory = allocation(64)
    defer { targetMemory.deallocate(); wireMemory.deallocate() }
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 8, height: 8,
      chargedBytes: UInt64(bytes)),
      let image = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: targetMemory, count: bytes), width: 8, height: 8),
      var surface = TvGpuSoftwareSurface(grant: grant, target: image)
    else {
      XCTFail("valid software surface rejected")
      return
    }
    makeWire(grant, at: wireMemory)
    let wire = UnsafeRawBufferPointer(start: wireMemory, count: 64)
    let iterations = 4000
    let batch = 500
    var times: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let serial = UInt64(iteration + 1)
      writeWireSerial(serial, at: wireMemory)
      if surface.submit(buffer: wire, by: 5, now: 1, resolveRead: { _ in nil }) != .accepted { failures &+= 1 }
      if surface.poll() == nil { failures &+= 1 }
      if surface.release(by: 9, epoch: grant.epoch, serial: serial) == nil { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        times.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    scaleAssertion(times, iterations: iterations, batch: batch, label: "surface command+completion")
  }

  func testCompositionGenerationCostDoesNotGrowWithHistory() {
    let bytes = 8 * 8 * 4
    let layerMemory = allocation(bytes)
    let outputMemory = allocation(bytes)
    defer { layerMemory.deallocate(); outputMemory.deallocate() }
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 8, height: 8,
      chargedBytes: UInt64(bytes)),
      let layerImage = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: layerMemory, count: bytes), width: 8, height: 8),
      let output = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: outputMemory, count: bytes), width: 8, height: 8)
    else {
      XCTFail("valid composition rejected")
      return
    }
    let layerPointer = UnsafeMutablePointer<TvGpuSoftwareLayer>.allocate(capacity: 1)
    layerPointer.initialize(to: TvGpuSoftwareLayer(grant: grant, image: layerImage.readOnly, x: 0, y: 0))
    defer { layerPointer.deallocate() }
    let layers = UnsafeBufferPointer(start: layerPointer, count: 1)
    let iterations = 3000
    let batch = 500
    var times: [UInt64] = []
    var failures = 0
    var hits: UInt64 = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let admission = TvGpuSoftwareComposition.begin(by: 9, output: output, layers: layers)
      if admission.0 != .admitted {
        failures &+= 1
      } else if var frame = admission.1 {
        if !frame.collect() || !frame.latch(by: 9) { failures &+= 1 }
        if let hit = frame.hit(x: 1, y: 1) { hits &+= hit.client }
        frame.retire()
      } else {
        failures &+= 1
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        times.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(hits, UInt64(iterations) * 5)
    scaleAssertion(times, iterations: iterations, batch: batch, label: "composition generation")
  }

  func testSeatRoutingCostDoesNotGrowWithHistory() {
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
      width: 2, height: 2, chargedBytes: 16)
    else {
      XCTFail("valid input grant rejected")
      return
    }
    var storage = [TvGpuInputGrantSlot](repeating: TvGpuInputGrantSlot(), count: 4)
    storage.withUnsafeMutableBufferPointer { slots in
      guard var router = TvGpuSeatRouter(compositor: 9, storage: slots) else {
        XCTFail("pristine router storage rejected")
        return
      }
      let hit = TvGpuSoftwareHit(
        client: grant.client, context: grant.context, surface: grant.surface,
        epoch: grant.epoch, x: 1, y: 1)
      let iterations = 4000
      let batch = 500
      var times: [UInt64] = []
      var failures = 0
      var routedTargets: UInt64 = 0
      var start = Self.nanoseconds()
      for iteration in 0..<iterations {
        guard let proof = router.publishInputGrant(grant),
          router.setFocus(proof),
          let pointer = router.routePointer(hit: hit, inputGrant: proof),
          router.validatePending(pointer),
          let keyboard = router.routeKeyboard(inputGrant: proof),
          router.validatePending(keyboard),
          router.revokeInputGrant(proof)
        else {
          failures &+= 1
          continue
        }
        routedTargets &+= pointer.target.surface &+ keyboard.target.surface
        if (iteration + 1) % batch == 0 {
          let end = Self.nanoseconds()
          times.append(end - start)
          start = end
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(routedTargets, UInt64(iterations) * 19 * 2)
      scaleAssertion(times, iterations: iterations, batch: batch, label: "seat routing lifecycle")
    }
  }

  func testCounterRecordingCostDoesNotGrowWithHistory() {
    var counters = TvGpuLaneCounters()
    var adapterCounters = TvGpuAdapterCounters(adapter: 31)!
    let iterations = 5000
    let batch = 500
    var times: [UInt64] = []
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      counters.recordSubmission()
      counters.recordCompletion()
      counters.recordPresentationLatency(nanoseconds: UInt64(iteration % 101))
      adapterCounters.recordSubmission()
      adapterCounters.recordCompletion()
      adapterCounters.recordPresentationLatency(nanoseconds: UInt64(iteration % 101))
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        times.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(counters.submissions, UInt64(iterations))
    XCTAssertEqual(counters.completions, UInt64(iterations))
    XCTAssertEqual(counters.presentationLatencySamples, UInt64(iterations))
    XCTAssertEqual(adapterCounters.submissions, UInt64(iterations))
    XCTAssertEqual(adapterCounters.completions, UInt64(iterations))
    XCTAssertEqual(adapterCounters.presentationLatencySamples, UInt64(iterations))
    scaleAssertion(times, iterations: iterations, batch: batch, label: "counter recording")
  }

  func testResetFailurePublicationCostDoesNotGrowWithHistory() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64),
      let negotiation = tvGpuTestNegotiation()
    else {
      XCTFail("valid reset transport geometry rejected")
      return
    }
    let iterations = 2000
    let batch = 500
    struct LaneMemory {
      let commands, receipts, pixels, wire, commandScratch, completionScratch: UnsafeMutableRawPointer
    }
    var memory: [LaneMemory] = []
    memory.reserveCapacity(iterations)
    for _ in 0..<iterations {
      memory.append(LaneMemory(
        commands: allocation(commandBytes), receipts: allocation(receiptBytes),
        pixels: allocation(2 * 2 * 4), wire: allocation(64),
        commandScratch: allocation(64), completionScratch: allocation(64)))
    }
    defer {
      for lane in memory {
        lane.commands.deallocate(); lane.receipts.deallocate(); lane.pixels.deallocate()
        lane.wire.deallocate(); lane.commandScratch.deallocate(); lane.completionScratch.deallocate()
      }
    }
    var times: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let backing = memory[iteration]
      let commandMemory = UnsafeMutableRawBufferPointer(start: backing.commands, count: commandBytes)
      let receiptMemory = UnsafeMutableRawBufferPointer(start: backing.receipts, count: receiptBytes)
      guard var guest = TvGpuGuestEndpoint.initialize(
        commandMemory: commandMemory, receiptMemory: receiptMemory, negotiation: negotiation),
        let device = TvGpuDeviceEndpoint(
          openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
          negotiation: negotiation),
        let grant = MosaicGrant(
          client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
          width: 2, height: 2, chargedBytes: 2 * 2 * 4),
        let image = TvGpuSoftwareImage(
          bytes: UnsafeMutableRawBufferPointer(start: backing.pixels, count: 2 * 2 * 4),
          width: 2, height: 2),
        let surface = TvGpuSoftwareSurface(grant: grant, target: image),
        let identity = TvGpuLaneIdentity(adapter: 31, queue: 41)
      else {
        failures &+= 1
        continue
      }
      makeWire(grant, at: backing.wire)
      writeWireSerial(1, at: backing.wire)
      let wire = UnsafeRawBufferPointer(start: backing.wire, count: 64)
      if guest.submitCommand(wire) != .written { failures &+= 1 }
      guard var lane = TvGpuSoftwareDeviceLane(
        surface: surface, endpoint: device, identity: identity,
        commandScratch: UnsafeMutableRawBufferPointer(start: backing.commandScratch, count: 64),
        completionScratch: UnsafeMutableRawBufferPointer(start: backing.completionScratch, count: 64))
      else {
        failures &+= 1
        continue
      }
      if lane.revoke() != .published { failures &+= 1 }
      if lane.retainedCompletionCount != 0 { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        times.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    scaleAssertion(
      times, iterations: iterations, batch: batch, label: "reset failure publication")
  }

  func testSurfaceRebindCostDoesNotGrowWithHistory() {
    let bytes = 2 * 2 * 4
    let firstMemory = allocation(bytes)
    let secondMemory = allocation(bytes)
    defer { firstMemory.deallocate(); secondMemory.deallocate() }
    guard let firstGrant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
      width: 2, height: 2, chargedBytes: UInt64(bytes)),
      let secondGrant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 23,
        width: 2, height: 2, chargedBytes: UInt64(bytes)),
      let firstImage = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: firstMemory, count: bytes),
        width: 2, height: 2),
      let secondImage = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: secondMemory, count: bytes),
        width: 2, height: 2),
      var surface = TvGpuSoftwareSurface(grant: firstGrant, target: firstImage)
    else {
      XCTFail("valid software surface rejected")
      return
    }
    let iterations = 4000
    let batch = 500
    var times: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let even = iteration % 2 == 0
      if !surface.rebind(
        grant: even ? secondGrant : firstGrant,
        target: even ? secondImage : firstImage)
      {
        failures &+= 1
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        times.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    scaleAssertion(times, iterations: iterations, batch: batch, label: "surface rebind")
  }
}
