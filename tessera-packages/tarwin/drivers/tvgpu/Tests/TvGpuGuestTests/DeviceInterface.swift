import XCTest
@testable import TvGpuGuest

/// The hosting machine's memory map for the register file: one fixed guest
/// RAM window the tests control exactly.
private struct Rig: TvGpuInterfaceMachine {
  let ramBase: UInt64 = 0x1_0000_0000
  let ramBytes: UInt64 = 0x1000_0000
  var zeroed: [(base: UInt64, bytes: UInt64)] = []
  var failValidation = false
  var failZero = false

  mutating func validateInterfaceGuestMemory(base: UInt64, bytes: UInt64) -> Bool {
    guard !failValidation, bytes > 0, base >= ramBase,
      base - ramBase <= ramBytes, bytes <= ramBytes - (base - ramBase)
    else { return false }
    return true
  }

  mutating func zeroInterfaceGuestMemory(base: UInt64, bytes: UInt64) -> Bool {
    guard !failZero,
      validateInterfaceGuestMemory(base: base, bytes: bytes)
    else { return false }
    zeroed.append((base, bytes))
    return true
  }
}

/// Construct the register file over stable caller-owned slot storage and
/// hand both to the test body. The storage is heap memory whose address
/// never moves; it is freed only after the interface is gone.
private func withInterface(
  laneCount: Int = 2,
  imagesPerLane: Int = 4,
  _ body: (inout TvGpuDeviceInterface, inout Rig) throws -> Void
) rethrows {
  let lanes = UnsafeMutablePointer<TvGpuInterfaceLaneSlot>.allocate(capacity: laneCount)
  let images = UnsafeMutablePointer<TvGpuInterfaceImageSlot>.allocate(
    capacity: laneCount * imagesPerLane)
  for index in 0..<laneCount { lanes[index] = TvGpuInterfaceLaneSlot() }
  for index in 0..<(laneCount * imagesPerLane) { images[index] = TvGpuInterfaceImageSlot() }
  defer {
    lanes.deallocate()
    images.deallocate()
  }
  var machine = Rig()
  guard var interface = TvGpuDeviceInterface(
    device: 9, deviceEpoch: 3,
    features: TvGpuParavirtualFeature.validMask,
    maximumCommandCapacity: 256, maximumReceiptCapacity: 256,
    lanes: UnsafeMutableBufferPointer(start: lanes, count: laneCount),
    images: UnsafeMutableBufferPointer(start: images, count: laneCount * imagesPerLane),
    imagesPerLane: imagesPerLane
  ) else {
    XCTFail("interface construction failed")
    return
  }
  try body(&interface, &machine)
}

@discardableResult
private func loadOutcome(
  _ interface: inout TvGpuDeviceInterface, _ machine: inout Rig,
  _ offset: UInt64, bytes: Int = 4
) -> TvGpuInterfaceOutcome {
  interface.access(.load, offset: offset, bytes: bytes, value: 0, machine: &machine) { _, _ in
    false
  }
}

@discardableResult
private func store(
  _ interface: inout TvGpuDeviceInterface, _ machine: inout Rig,
  _ offset: UInt64, _ value: UInt64, bytes: Int = 4,
  inUse: (Int, UInt64) -> Bool = { _, _ in false }
) -> TvGpuInterfaceOutcome {
  interface.access(
    .store, offset: offset, bytes: bytes, value: value, machine: &machine, imageInUse: inUse)
}

private func readValue(
  _ interface: inout TvGpuDeviceInterface, _ machine: inout Rig,
  _ offset: UInt64, bytes: Int = 4
) -> UInt64? {
  if case .load(let word) = loadOutcome(&interface, &machine, offset, bytes: bytes) { return word }
  return nil
}

private func writeNegotiation(
  _ interface: inout TvGpuDeviceInterface, _ machine: inout Rig,
  client: UInt64 = 7, context: UInt64 = 11,
  commandRing: UInt64? = nil, receiptRing: UInt64? = nil
) {
  let commandRing = commandRing ?? machine.ramBase + 0x1000
  let receiptRing = receiptRing ?? machine.ramBase + 0x8000
  store(&interface, &machine, TvGpuDeviceInterface.reqFeaturesOffset, 0, bytes: 8)
  store(&interface, &machine, TvGpuDeviceInterface.reqCommandCapacityOffset, 64)
  store(&interface, &machine, TvGpuDeviceInterface.reqReceiptCapacityOffset, 64)
  store(&interface, &machine, TvGpuDeviceInterface.reqClientOffset, client, bytes: 8)
  store(&interface, &machine, TvGpuDeviceInterface.reqContextOffset, context, bytes: 8)
  store(&interface, &machine, TvGpuDeviceInterface.commandRingBaseOffset, commandRing, bytes: 8)
  store(&interface, &machine, TvGpuDeviceInterface.receiptRingBaseOffset, receiptRing, bytes: 8)
}

@discardableResult
private func negotiate(
  _ interface: inout TvGpuDeviceInterface, _ machine: inout Rig,
  client: UInt64 = 7, context: UInt64 = 11,
  commandRing: UInt64? = nil, receiptRing: UInt64? = nil
) -> UInt64? {
  writeNegotiation(
    &interface, &machine, client: client, context: context,
    commandRing: commandRing, receiptRing: receiptRing)
  store(&interface, &machine, TvGpuDeviceInterface.negotiateOffset, 1)
  return readValue(&interface, &machine, TvGpuDeviceInterface.negotiateResultOffset)
}

private func writeImage(
  _ interface: inout TvGpuDeviceInterface, _ machine: inout Rig,
  id: UInt64, base: UInt64, bytes: UInt64, width: UInt32, height: UInt32
) {
  store(&interface, &machine, TvGpuDeviceInterface.regIdOffset, id, bytes: 8)
  store(&interface, &machine, TvGpuDeviceInterface.regBaseOffset, base, bytes: 8)
  store(&interface, &machine, TvGpuDeviceInterface.regBytesOffset, bytes, bytes: 8)
  store(&interface, &machine, TvGpuDeviceInterface.regWidthOffset, UInt64(width))
  store(&interface, &machine, TvGpuDeviceInterface.regHeightOffset, UInt64(height))
}

final class TvGpuDeviceInterfaceTests: XCTestCase {

  func testIdentityRegistersAreExact() throws {
    withInterface { interface, machine in
      XCTAssertEqual(
        readValue(&interface, &machine, TvGpuDeviceInterface.magicOffset),
        UInt64(TvGpuDeviceInterface.magic))
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.versionOffset), 1)
      XCTAssertEqual(
        readValue(&interface, &machine, TvGpuDeviceInterface.featuresOffset, bytes: 8),
        UInt64(TvGpuParavirtualFeature.validMask))
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.maxCommandCapacityOffset), 256)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.maxReceiptCapacityOffset), 256)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneCountOffset), 2)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.deviceEpochOffset, bytes: 8), 3)
    }
  }

  func testBadWidthsAlignmentsAndRangesFault() throws {
    withInterface { interface, machine in
      XCTAssertEqual(loadOutcome(&interface, &machine, 0, bytes: 1), .fault)
      XCTAssertEqual(loadOutcome(&interface, &machine, 0, bytes: 2), .fault)
      XCTAssertEqual(loadOutcome(&interface, &machine, 2, bytes: 4), .fault)
      XCTAssertEqual(loadOutcome(&interface, &machine, 8, bytes: 4), .fault)
      XCTAssertEqual(loadOutcome(&interface, &machine, 204, bytes: 4), .fault)
      XCTAssertEqual(loadOutcome(&interface, &machine, 4096, bytes: 4), .fault)
      XCTAssertEqual(store(&interface, &machine, 0, 1), .fault)
      XCTAssertEqual(loadOutcome(&interface, &machine, 200, bytes: 4), .fault)
      XCTAssertEqual(loadOutcome(&interface, &machine, 96, bytes: 4), .fault)
      XCTAssertEqual(
        interface.access(
          .fetch, offset: 0, bytes: 4, value: 0, machine: &machine) { _, _ in false },
        .fault)
      XCTAssertEqual(
        loadOutcome(&interface, &machine, interface.regionBytes, bytes: 4), .fault)
    }
  }

  func testNegotiationPublishesALiveLaneWithFreshEpochs() throws {
    withInterface { interface, machine in
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneStatusOffset), 1)
      let firstEpoch = readValue(&interface, &machine, TvGpuDeviceInterface.laneEpochOffset, bytes: 8)
      XCTAssertNotNil(firstEpoch)
      XCTAssertNotEqual(firstEpoch, 0)
      XCTAssertEqual(machine.zeroed.count, 2)
      XCTAssertEqual(machine.zeroed[0].base, machine.ramBase + 0x1000)
      XCTAssertEqual(machine.zeroed[1].base, machine.ramBase + 0x8000)
      let live = interface.liveLane(0)
      XCTAssertNotNil(live)
      XCTAssertEqual(live?.negotiation.client, 7)
      XCTAssertEqual(live?.negotiation.context, 11)
      XCTAssertEqual(live?.negotiation.slotEpoch, firstEpoch)
      XCTAssertEqual(live?.commandRingBase, machine.ramBase + 0x1000)
      store(&interface, &machine, TvGpuDeviceInterface.laneResetOffset, 1)
      interface.completeTeardown(0)
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      let secondEpoch = readValue(&interface, &machine, TvGpuDeviceInterface.laneEpochOffset, bytes: 8)
      XCTAssertNotEqual(secondEpoch, firstEpoch)
    }
  }

  func testNegotiationRefusalIsDefiniteAndLeavesNothing() throws {
    withInterface { interface, machine in
      writeNegotiation(&interface, &machine)
      store(&interface, &machine, TvGpuDeviceInterface.reqFeaturesOffset, 1 << 9, bytes: 8)
      store(&interface, &machine, TvGpuDeviceInterface.negotiateOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.negotiateResultOffset), 2)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneStatusOffset), 0)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneEpochOffset, bytes: 8), 0)

      writeNegotiation(&interface, &machine)
      store(&interface, &machine, TvGpuDeviceInterface.reqCommandCapacityOffset, 65_536)
      store(&interface, &machine, TvGpuDeviceInterface.negotiateOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.negotiateResultOffset), 2)

      writeNegotiation(&interface, &machine)
      store(&interface, &machine, TvGpuDeviceInterface.commandRingBaseOffset, 0x100, bytes: 8)
      store(&interface, &machine, TvGpuDeviceInterface.negotiateOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.negotiateResultOffset), 2)

      writeNegotiation(&interface, &machine)
      store(
        &interface, &machine, TvGpuDeviceInterface.receiptRingBaseOffset,
        machine.ramBase + 0x1000, bytes: 8)
      store(&interface, &machine, TvGpuDeviceInterface.negotiateOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.negotiateResultOffset), 2)

      writeNegotiation(&interface, &machine)
      store(
        &interface, &machine, TvGpuDeviceInterface.commandRingBaseOffset,
        machine.ramBase + 0x1000 + 64, bytes: 8)
      store(&interface, &machine, TvGpuDeviceInterface.negotiateOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.negotiateResultOffset), 2)

      XCTAssertEqual(negotiate(&interface, &machine, client: 0), 2)
      XCTAssertEqual(negotiate(&interface, &machine, context: 0), 2)
      XCTAssertEqual(negotiate(&interface, &machine), 1)
    }
  }

  func testZeroingFailureRefusesRatherThanPublishing() throws {
    withInterface { interface, machine in
      machine.failZero = true
      XCTAssertEqual(negotiate(&interface, &machine), 2)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneStatusOffset), 0)
    }
  }

  func testRequestRegistersAreIdleOnly() throws {
    withInterface { interface, machine in
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.reqClientOffset, 99, bytes: 8), .fault)
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.commandRingBaseOffset, 0, bytes: 8),
        .fault)
      XCTAssertEqual(interface.liveLane(0)?.negotiation.client, 7)
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.negotiateOffset, 1), .fault)
    }
  }

  func testLaneSelectChoosesIndependentLanes() throws {
    withInterface { interface, machine in
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.laneSelectOffset, 1), .stored)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneSelectOffset), 1)
      XCTAssertEqual(negotiate(&interface, &machine, client: 21, context: 22), 1)
      XCTAssertEqual(interface.laneStatus(1), .live)
      XCTAssertEqual(interface.laneStatus(0), .idle)
      XCTAssertEqual(interface.liveLane(1)?.negotiation.client, 21)
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.laneSelectOffset, 2), .fault)
    }
  }

  func testDoorbellRoutingFollowsLaneLiveness() throws {
    withInterface { interface, machine in
      let slot0 = TvGpuDeviceInterface.doorbellSlotBase(lane: 0)
      XCTAssertEqual(
        interface.access(
          .store, offset: slot0, bytes: 4, value: 0, machine: &machine) { _, _ in false },
        .fault)
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      XCTAssertEqual(
        interface.access(
          .store, offset: slot0, bytes: 4, value: 0, machine: &machine) { _, _ in false },
        .doorbell(lane: 0, offset: 0))
      XCTAssertEqual(
        interface.access(
          .load, offset: slot0 + 8, bytes: 4, value: 0, machine: &machine) { _, _ in false },
        .doorbell(lane: 0, offset: 8))
      // Narrow and wide accesses route too: the doorbell rules decide.
      XCTAssertEqual(
        interface.access(
          .store, offset: slot0, bytes: 1, value: 0, machine: &machine) { _, _ in false },
        .doorbell(lane: 0, offset: 0))
      let slot1 = TvGpuDeviceInterface.doorbellSlotBase(lane: 1)
      XCTAssertEqual(
        interface.access(
          .store, offset: slot1, bytes: 4, value: 0, machine: &machine) { _, _ in false },
        .fault)
      store(&interface, &machine, TvGpuDeviceInterface.laneResetOffset, 1)
      XCTAssertTrue(interface.laneNeedsTeardown(0))
      XCTAssertEqual(
        interface.access(
          .store, offset: slot0, bytes: 4, value: 0, machine: &machine) { _, _ in false },
        .fault)
    }
  }

  func testResetTeardownReturnsToIdleOnlyAfterCompletion() throws {
    withInterface { interface, machine in
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      store(&interface, &machine, TvGpuDeviceInterface.laneResetOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneStatusOffset), 1)
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.laneResetOffset, 1), .fault)
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.negotiateOffset, 1), .fault)
      interface.completeTeardown(0)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneStatusOffset), 0)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneEpochOffset, bytes: 8), 0)
      XCTAssertFalse(interface.laneNeedsTeardown(0))
      XCTAssertNil(interface.liveLane(0))
    }
  }

  func testQuarantinedLaneNegotiatesNothingAndResetsToIdle() throws {
    withInterface { interface, machine in
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      interface.quarantineLane(0)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneStatusOffset), 2)
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.negotiateOffset, 1), .fault)
      store(&interface, &machine, TvGpuDeviceInterface.laneResetOffset, 1)
      interface.completeTeardown(0)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.laneStatusOffset), 0)
      XCTAssertEqual(negotiate(&interface, &machine), 1)
    }
  }

  func testImageRegistrationIsExact() throws {
    withInterface { interface, machine in
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      let backing = machine.ramBase + 0x20_0000
      writeImage(&interface, &machine, id: 5, base: backing, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)
      let image = interface.resolveImage(lane: 0, id: 5)
      XCTAssertEqual(image?.width, 64)
      XCTAssertEqual(image?.base, backing)

      writeImage(&interface, &machine, id: 5, base: backing, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 2)

      writeImage(&interface, &machine, id: 6, base: backing, bytes: 64 * 64 * 4 - 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 2)

      writeImage(&interface, &machine, id: 6, base: backing + 8, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 2)

      writeImage(&interface, &machine, id: 6, base: backing, bytes: 64 * 64 * 4, width: 16_385, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 2)

      writeImage(&interface, &machine, id: 6, base: 0x1000, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 2)

      XCTAssertNil(interface.resolveImage(lane: 1, id: 5))
    }
  }

  func testTransportMemoryOwnershipIsExactAcrossLanes() throws {
    withInterface { interface, machine in
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      let backing = machine.ramBase + 0x20_0000
      writeImage(&interface, &machine, id: 5, base: backing, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)

      // A second lane cannot take either ring memory or registered backing
      // of the first. In particular the refusal happens before ring zeroing.
      store(&interface, &machine, TvGpuDeviceInterface.laneSelectOffset, 1)
      let zeroedBeforeRefusal = machine.zeroed.count
      XCTAssertEqual(
        negotiate(
          &interface, &machine, client: 8, context: 12,
          commandRing: backing, receiptRing: machine.ramBase + 0x108000),
        2)
      XCTAssertEqual(machine.zeroed.count, zeroedBeforeRefusal)
      XCTAssertEqual(interface.laneStatus(1), .idle)

      let lane1Command = machine.ramBase + 0x100000
      let lane1Receipt = machine.ramBase + 0x108000
      XCTAssertEqual(
        negotiate(
          &interface, &machine, client: 8, context: 12,
          commandRing: lane1Command, receiptRing: lane1Receipt),
        1)
      XCTAssertEqual(interface.laneStatus(1), .live)

      writeImage(&interface, &machine, id: 8, base: backing + 0x1000, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(
        readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 2,
        "backing overlapping another lane refuses")
      writeImage(&interface, &machine, id: 8, base: lane1Command, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(
        readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 2,
        "backing overlapping the lane's own command ring refuses")
      writeImage(&interface, &machine, id: 8, base: machine.ramBase + 0x300000, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)

      // Same-context aliases remain registrations of that context; execution
      // still rejects their use as overlapping source and destination.
      store(&interface, &machine, TvGpuDeviceInterface.laneSelectOffset, 0)
      writeImage(&interface, &machine, id: 6, base: backing, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)
    }
  }

  func testRegistrationRequiresALiveLane() throws {
    withInterface { interface, machine in
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.regIdOffset, 5, bytes: 8), .fault)
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1), .fault)
    }
  }

  func testRetirementRefusesInUseImagesAndDropsTheIdentity() throws {
    withInterface { interface, machine in
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      let backing = machine.ramBase + 0x20_0000
      writeImage(&interface, &machine, id: 5, base: backing, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 2) { _, _ in true }
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 2)
      XCTAssertNotNil(interface.resolveImage(lane: 0, id: 5))
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 2) { _, _ in false }
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)
      XCTAssertNil(interface.resolveImage(lane: 0, id: 5))
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 2) { _, _ in false }
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 2)
    }
  }

  func testSurfaceRegistrationBindsExactlyOneSurface() throws {
    withInterface { interface, machine in
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      let backing = machine.ramBase + 0x20_0000
      // No surface while nothing is registered.
      XCTAssertNil(interface.surfaceImage(lane: 0))
      writeImage(&interface, &machine, id: 5, base: backing, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 3)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)
      // The surface resolves both as the lane's surface and as an image.
      XCTAssertEqual(interface.surfaceImage(lane: 0)?.id, 5)
      XCTAssertNotNil(interface.resolveImage(lane: 0, id: 5))
      // A second surface on the same lane refuses; a plain image registers.
      writeImage(&interface, &machine, id: 6, base: backing + 0x10000, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 3)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 2)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)
      // Retiring the surface clears the role; a new surface can register.
      store(&interface, &machine, TvGpuDeviceInterface.regIdOffset, 5, bytes: 8)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 2)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)
      XCTAssertNil(interface.surfaceImage(lane: 0))
      writeImage(&interface, &machine, id: 7, base: backing, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 3)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)
      XCTAssertEqual(interface.surfaceImage(lane: 0)?.id, 7)
      // Teardown drops the surface with every other registration.
      store(&interface, &machine, TvGpuDeviceInterface.laneResetOffset, 1)
      interface.completeTeardown(0)
      XCTAssertNil(interface.surfaceImage(lane: 0))
    }
  }

  func testLaneTeardownRetiresEveryRegistration() throws {
    withInterface { interface, machine in
      XCTAssertEqual(negotiate(&interface, &machine), 1)
      let backing = machine.ramBase + 0x20_0000
      writeImage(&interface, &machine, id: 5, base: backing, bytes: 64 * 64 * 4, width: 64, height: 64)
      store(&interface, &machine, TvGpuDeviceInterface.regSubmitOffset, 1)
      XCTAssertEqual(readValue(&interface, &machine, TvGpuDeviceInterface.regResultOffset), 1)
      store(&interface, &machine, TvGpuDeviceInterface.laneResetOffset, 1)
      XCTAssertEqual(
        store(&interface, &machine, TvGpuDeviceInterface.regIdOffset, 6, bytes: 8), .fault)
      interface.completeTeardown(0)
      XCTAssertNil(interface.resolveImage(lane: 0, id: 5))
    }
  }
}
