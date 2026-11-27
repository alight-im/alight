import XCTest
@testable import TvGpuGuest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct ControlRig: TvGpuInterfaceMachine {
  let ramBase: UInt64 = 0x1_0000_0000
  let ramBytes: UInt64 = 0x1000_0000
  var zeroed: [(base: UInt64, bytes: UInt64)] = []

  mutating func validateInterfaceGuestMemory(base: UInt64, bytes: UInt64) -> Bool {
    bytes > 0 && base >= ramBase && base - ramBase <= ramBytes
      && bytes <= ramBytes - (base - ramBase)
  }

  mutating func zeroInterfaceGuestMemory(base: UInt64, bytes: UInt64) -> Bool {
    guard validateInterfaceGuestMemory(base: base, bytes: bytes) else { return false }
    zeroed.append((base, bytes))
    return true
  }
}

/// MMIO access backed by the real register-file implementation. The client
/// test therefore drives the same contract a guest driver and a hosting
/// machine both implement, rather than a separate mock of it.
private struct ControlMmio: TvGpuControlMmio, ~Copyable {
  var interface: TvGpuDeviceInterface
  var machine: ControlRig

  mutating func access(
    _ kind: TvGpuDoorbellAccess, offset: UInt64, bytes: Int, value: UInt64 = 0
  ) -> TvGpuInterfaceOutcome {
    interface.access(
      kind, offset: offset, bytes: bytes, value: value, machine: &machine) { _, _ in false }
  }

  mutating func loadControl32(offset: UInt64) -> UInt32? {
    guard case .load(let value) = access(.load, offset: offset, bytes: 4) else { return nil }
    return UInt32(truncatingIfNeeded: value)
  }

  mutating func loadControl64(offset: UInt64) -> UInt64? {
    guard case .load(let value) = access(.load, offset: offset, bytes: 8) else { return nil }
    return value
  }

  mutating func storeControl32(offset: UInt64, value: UInt32) -> Bool {
    access(.store, offset: offset, bytes: 4, value: UInt64(value)) == .stored
  }

  mutating func storeControl64(offset: UInt64, value: UInt64) -> Bool {
    access(.store, offset: offset, bytes: 8, value: value) == .stored
  }
}

private func withControl(
  laneCount: Int = 2,
  _ body: (inout TvGpuControlClient<ControlMmio>) throws -> Void
) rethrows {
  let lanes = UnsafeMutablePointer<TvGpuInterfaceLaneSlot>.allocate(capacity: laneCount)
  let images = UnsafeMutablePointer<TvGpuInterfaceImageSlot>.allocate(capacity: laneCount * 4)
  for index in 0..<laneCount { lanes[index] = TvGpuInterfaceLaneSlot() }
  for index in 0..<(laneCount * 4) { images[index] = TvGpuInterfaceImageSlot() }
  defer {
    lanes.deallocate()
    images.deallocate()
  }
  guard let interface = TvGpuDeviceInterface(
    device: 9, deviceEpoch: 3,
    features: TvGpuParavirtualFeature.validMask,
    maximumCommandCapacity: 256, maximumReceiptCapacity: 256,
    lanes: UnsafeMutableBufferPointer(start: lanes, count: laneCount),
    images: UnsafeMutableBufferPointer(start: images, count: laneCount * 4),
    imagesPerLane: 4
  ) else {
    XCTFail("the register file accepts a valid device generation")
    return
  }
  let mmio = ControlMmio(interface: interface, machine: ControlRig())
  guard var client = TvGpuControlClient(probing: mmio) else {
    XCTFail("the control client probes a valid interface")
    return
  }
  try body(&client)
}

private func negotiation(
  _ client: inout TvGpuControlClient<ControlMmio>,
  lane: Int = 0,
  commandRing: UInt64? = nil,
  receiptRing: UInt64? = nil,
  commandCapacity: Int = 64,
  receiptCapacity: Int = 64
) -> TvGpuQueueNegotiation? {
  let ramBase: UInt64 = 0x1_0000_0000
  return client.negotiate(
    lane: lane, device: 9, client: 7, context: 11,
    requestedFeatures: TvGpuParavirtualFeature.contextCounters,
    commandCapacity: commandCapacity, receiptCapacity: receiptCapacity,
    commandRingBase: commandRing ?? ramBase + 0x1000,
    receiptRingBase: receiptRing ?? ramBase + 0x8000)
}

final class TvGpuControlClientTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testProbeAndNegotiationUseTheDeviceInterface() {
    withControl { client in
      XCTAssertEqual(client.probe.deviceEpoch, 3)
      XCTAssertEqual(client.probe.laneCount, 2)
      guard let proof = negotiation(&client) else {
        return XCTFail("a valid lane negotiation was refused")
      }
      XCTAssertEqual(proof.client, 7)
      XCTAssertEqual(proof.context, 11)
      XCTAssertEqual(proof.device, 9)
      XCTAssertNotEqual(proof.slotEpoch, 0)
      XCTAssertEqual(
        proof.features,
        TvGpuParavirtualFeature.requiredProfile1 | TvGpuParavirtualFeature.contextCounters)
      XCTAssertEqual(proof.commandCapacity, 64)
      XCTAssertEqual(proof.receiptCapacity, 64)
      XCTAssertEqual(client.laneStatus(0), .live)
      XCTAssertEqual(client.laneEpoch(0), proof.slotEpoch)
      client.withMmio { mmio in
        XCTAssertEqual(mmio.interface.liveLane(0)?.negotiation, proof)
        XCTAssertEqual(mmio.machine.zeroed.count, 2, "both rings were initialized")
      }

      XCTAssertNil(negotiation(&client, lane: 0), "a live lane negotiated a second time")
      XCTAssertNil(
        client.negotiate(
          lane: 2, device: 9, client: 7, context: 11,
          commandCapacity: 64, receiptCapacity: 64,
          commandRingBase: 0x1_0000_1000, receiptRingBase: 0x1_0000_8000),
        "a lane outside the device negotiated")
    }
  }

  func testARefusedNegotiationPublishesNothingAndCanBeRewritten() {
    withControl { client in
      XCTAssertNil(negotiation(&client, commandCapacity: 65_536))
      XCTAssertEqual(client.laneStatus(0), .idle)

      let ramBase: UInt64 = 0x1_0000_0000
      XCTAssertNil(
        negotiation(
          &client, commandRing: 0x1000, receiptRing: ramBase + 0x8000),
        "memory outside the machine was accepted")
      XCTAssertEqual(client.laneStatus(0), .idle)
      client.withMmio { mmio in
        XCTAssertEqual(
          mmio.loadControl32(offset: TvGpuDeviceInterface.negotiateResultOffset), 2)
      }

      XCTAssertNotNil(negotiation(&client), "a rewritten valid request negotiates")
      XCTAssertEqual(client.laneStatus(0), .live)
    }
  }

  func testSurfaceRegistrationProducesAGrantBoundToTheLaneEpoch() {
    withControl { client in
      guard let proof = negotiation(&client) else { return XCTFail("negotiation refused") }
      let ramBase: UInt64 = 0x1_0000_0000
      guard let grant = client.registerSurface(
        lane: 0, negotiation: proof, compositor: 77,
        id: 5, base: ramBase + 0x1_0000, bytes: 64 * 64 * 4,
        width: 64, height: 64)
      else { return XCTFail("the surface registration was refused") }
      XCTAssertEqual(grant.client, proof.client)
      XCTAssertEqual(grant.context, proof.context)
      XCTAssertEqual(grant.compositor, 77)
      XCTAssertEqual(grant.epoch, proof.slotEpoch)
      XCTAssertEqual(grant.surface, 5)
      XCTAssertEqual(grant.width, 64)
      XCTAssertEqual(grant.height, 64)
      client.withMmio { mmio in
        XCTAssertEqual(mmio.interface.surfaceImage(lane: 0)?.id, 5)
      }

      XCTAssertFalse(
        client.registerImage(
          lane: 0, id: 6, base: ramBase + 0x2_0000, bytes: 64 * 64 * 4,
          width: 64, height: 64, surface: true),
        "a second live surface registered")
      XCTAssertTrue(
        client.registerImage(
          lane: 0, id: 6, base: ramBase + 0x2_0000, bytes: 64 * 64 * 4,
          width: 64, height: 64),
        "a plain blit image registered")
      XCTAssertTrue(client.retireImage(lane: 0, id: 6), "an unused image retires")
      XCTAssertTrue(client.retireImage(lane: 0, id: 5), "an unused surface retires")
      client.withMmio { mmio in
        XCTAssertNil(mmio.interface.surfaceImage(lane: 0))
      }
    }
  }

  func testRegistrationAndResetFollowLaneLiveness() {
    withControl { client in
      let ramBase: UInt64 = 0x1_0000_0000
      XCTAssertFalse(
        client.registerImage(
          lane: 0, id: 5, base: ramBase + 0x1_0000, bytes: 64 * 64 * 4,
          width: 64, height: 64),
        "an idle lane registered an image")
      guard negotiation(&client) != nil else { return XCTFail("negotiation refused") }
      XCTAssertTrue(client.resetLane(0), "reset starts on a live lane")
      XCTAssertEqual(
        client.withMmio { mmio in
          mmio.access(
            .store, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: 0), bytes: 4)
        }, .fault,
        "reset closes the doorbell before drain")
      XCTAssertFalse(
        client.registerImage(
          lane: 0, id: 5, base: ramBase + 0x1_0000, bytes: 64 * 64 * 4,
          width: 64, height: 64),
        "a tearing-down lane registered an image")
      client.withMmio { mmio in mmio.interface.completeTeardown(0) }
      XCTAssertEqual(client.laneStatus(0), .idle)
      XCTAssertFalse(client.resetLane(0), "an idle lane has no teardown to start")
    }
  }

  /// Control negotiation, registration and reset are a fixed sequence of
  /// direct-indexed register accesses. Repeating complete lane lifecycles at
  /// scale must not make later operations scan prior lanes or registrations.
  func testLifecycleCostDoesNotGrowAtScale() {
    withControl(laneCount: 4) { client in
      let iterations = 4000
      let batch = 500
      var batchTimes: [UInt64] = []
      var failures = 0
      var start = Self.nanoseconds()
      let ramBase: UInt64 = 0x1_0000_0000
      for iteration in 0..<iterations {
        let lane = iteration % 4
        guard let proof = negotiation(&client, lane: lane) else {
          failures += 1
          continue
        }
        if client.registerSurface(
          lane: lane, negotiation: proof, compositor: 77,
          id: UInt64(iteration + 1), base: ramBase + 0x1_0000,
          bytes: 64 * 64 * 4, width: 64, height: 64) == nil
        {
          failures += 1
        }
        if !client.retireImage(lane: lane, id: UInt64(iteration + 1)) {
          failures += 1
        }
        if !client.resetLane(lane) { failures += 1 }
        client.withMmio { mmio in mmio.interface.completeTeardown(lane) }

        if (iteration + 1) % batch == 0 {
          let now = Self.nanoseconds()
          batchTimes.append(now - start)
          start = now
        }
      }
      XCTAssertEqual(failures, 0, "every repeated control lifecycle completed")
      XCTAssertEqual(batchTimes.count, iterations / batch)
      if let first = batchTimes.first {
        for (index, time) in batchTimes.enumerated() where index > 0 {
          XCTAssertLessThanOrEqual(
            time, first * 2 + 50_000,
            "batch \(index) cost \(time) grew past first batch \(first)")
        }
      }
    }
  }
}
