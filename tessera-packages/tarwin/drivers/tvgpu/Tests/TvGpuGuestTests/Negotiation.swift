import XCTest

@testable import TvGpuGuest

func tvGpuTestNegotiation(
  client: UInt64 = 5,
  context: UInt64 = 44,
  device: UInt64 = 31,
  epoch: UInt64 = 7,
  features: UInt64 = TvGpuParavirtualFeature.validMask,
  requestedFeatures: UInt64 = 0,
  commandCapacity: Int = 64,
  receiptCapacity: Int = 64,
  maximumCommandCapacity: Int = 65_536,
  maximumReceiptCapacity: Int = 65_536
) -> TvGpuQueueNegotiation? {
  guard let capabilities = TvGpuParavirtualCapabilities(
    device: device, slotEpoch: epoch, features: features,
    maximumCommandCapacity: maximumCommandCapacity,
    maximumReceiptCapacity: maximumReceiptCapacity)
  else { return nil }
  return TvGpuQueueNegotiation.negotiate(
    capabilities: capabilities, client: client, context: context,
    profileVersion: 1, requestedFeatures: requestedFeatures,
    commandCapacity: commandCapacity, receiptCapacity: receiptCapacity)
}

final class TvGpuNegotiationTests: XCTestCase {
  func testVersionOneNegotiationIsExactAndImmutableInput() {
    guard let negotiation = tvGpuTestNegotiation(
      requestedFeatures: TvGpuParavirtualFeature.contextCounters,
      commandCapacity: 128, receiptCapacity: 256)
    else {
      XCTFail("valid version-one negotiation rejected")
      return
    }
    XCTAssertEqual(negotiation.client, 5)
    XCTAssertEqual(negotiation.context, 44)
    XCTAssertEqual(negotiation.device, 31)
    XCTAssertEqual(negotiation.slotEpoch, 7)
    XCTAssertEqual(negotiation.profileVersion, 1)
    XCTAssertEqual(
      negotiation.features,
      TvGpuParavirtualFeature.requiredProfile1
        | TvGpuParavirtualFeature.contextCounters)
    XCTAssertEqual(negotiation.commandCapacity, 128)
    XCTAssertEqual(negotiation.receiptCapacity, 256)

    guard let capabilities = TvGpuParavirtualCapabilities(
      device: 31, slotEpoch: 7, features: TvGpuParavirtualFeature.validMask,
      maximumCommandCapacity: 65_536, maximumReceiptCapacity: 65_536)
    else { return XCTFail() }
    XCTAssertNil(
      TvGpuQueueNegotiation.negotiate(
        capabilities: capabilities, client: 5, context: 44, profileVersion: 2,
        requestedFeatures: 0, commandCapacity: 64, receiptCapacity: 64),
      "another profile version silently fell back to version one")
    XCTAssertNil(
      TvGpuQueueNegotiation.negotiate(
        capabilities: capabilities, client: 0, context: 44, profileVersion: 1,
        requestedFeatures: 0, commandCapacity: 64, receiptCapacity: 64))
    XCTAssertNil(
      TvGpuQueueNegotiation.negotiate(
        capabilities: capabilities, client: 5, context: 0, profileVersion: 1,
        requestedFeatures: 0, commandCapacity: 64, receiptCapacity: 64))
    XCTAssertNil(
      TvGpuQueueNegotiation.negotiate(
        capabilities: capabilities, client: 5, context: 44, profileVersion: 1,
        requestedFeatures: 1 << 40, commandCapacity: 64, receiptCapacity: 64),
      "an unknown future feature bit was reinterpreted")
    XCTAssertNil(
      tvGpuTestNegotiation(commandCapacity: 128, maximumCommandCapacity: 64),
      "geometry beyond the adapter capability snapshot was accepted")
  }

  func testMissingOrUnsupportedCapabilitiesFailNegotiation() {
    XCTAssertNil(
      tvGpuTestNegotiation(features: TvGpuParavirtualFeature.mosaicDisplay1),
      "a profile without user-mode queue support became a ring transport")
    XCTAssertNil(
      tvGpuTestNegotiation(
        features: TvGpuParavirtualFeature.requiredProfile1,
        requestedFeatures: TvGpuParavirtualFeature.contextCounters),
      "context-isolated counters were emulated without the exact capability")
    XCTAssertNil(
      TvGpuParavirtualCapabilities(
        device: 31, slotEpoch: 7, features: 1 << 40,
        maximumCommandCapacity: 64, maximumReceiptCapacity: 64),
      "unknown adapter capability bits were accepted")
    XCTAssertNil(
      TvGpuParavirtualCapabilities(
        device: 31, slotEpoch: 7, features: TvGpuParavirtualFeature.validMask,
        maximumCommandCapacity: 3, maximumReceiptCapacity: 64),
      "noncanonical adapter queue geometry was accepted")
  }

  func testNegotiationBindsSoftwareDeviceLaneToGrantIdentityAndEpoch() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64),
      let negotiation = tvGpuTestNegotiation(),
      let mismatched = tvGpuTestNegotiation(epoch: 8)
    else { return XCTFail() }
    let commandPointer = UnsafeMutableRawPointer.allocate(byteCount: commandBytes, alignment: 64)
    let receiptPointer = UnsafeMutableRawPointer.allocate(byteCount: receiptBytes, alignment: 64)
    let targetPointer = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 64)
    let commandScratchPointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    let completionScratchPointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    defer {
      commandPointer.deallocate()
      receiptPointer.deallocate()
      targetPointer.deallocate()
      commandScratchPointer.deallocate()
      completionScratchPointer.deallocate()
    }
    let commands = UnsafeMutableRawBufferPointer(start: commandScratchPointer, count: 64)
    let completions = UnsafeMutableRawBufferPointer(start: completionScratchPointer, count: 64)
    let commandMemory = UnsafeMutableRawBufferPointer(start: commandPointer, count: commandBytes)
    let receiptMemory = UnsafeMutableRawBufferPointer(start: receiptPointer, count: receiptBytes)
    guard let device = TvGpuDeviceEndpoint.initialize(
      commandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: negotiation),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
        width: 2, height: 2, chargedBytes: 16),
      let image = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: targetPointer, count: 16),
        width: 2, height: 2),
      let surface = TvGpuSoftwareSurface(grant: grant, target: image),
      let identity = TvGpuLaneIdentity(adapter: 31, queue: 41)
    else { return XCTFail() }
    do {
      guard let lane = TvGpuSoftwareDeviceLane(
        surface: surface, endpoint: device, identity: identity,
        commandScratch: commands, completionScratch: completions)
      else {
        XCTFail("a device lane matching its negotiation was rejected")
        return
      }
      XCTAssertFalse(lane.isQuarantined)
    }

    guard let staleDevice = TvGpuDeviceEndpoint(
      openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: mismatched),
      let staleImage = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: targetPointer, count: 16),
        width: 2, height: 2),
      let staleSurface = TvGpuSoftwareSurface(grant: grant, target: staleImage)
    else { return XCTFail() }
    if case .some = TvGpuSoftwareDeviceLane(
      surface: staleSurface, endpoint: staleDevice, identity: identity,
      commandScratch: commands, completionScratch: completions)
    { XCTFail("a software device lane crossed queue epochs") }
  }

  func testNegotiationBindsEndpointToGrantIdentityAndEpoch() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64),
      let negotiation = tvGpuTestNegotiation(),
      let mismatched = tvGpuTestNegotiation(epoch: 8)
    else { return XCTFail() }
    let commandPointer = UnsafeMutableRawPointer.allocate(byteCount: commandBytes, alignment: 64)
    let receiptPointer = UnsafeMutableRawPointer.allocate(byteCount: receiptBytes, alignment: 64)
    defer {
      commandPointer.deallocate()
      receiptPointer.deallocate()
    }
    let commandMemory = UnsafeMutableRawBufferPointer(start: commandPointer, count: commandBytes)
    let receiptMemory = UnsafeMutableRawBufferPointer(start: receiptPointer, count: receiptBytes)
    guard let guest = TvGpuGuestEndpoint.initialize(
      commandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: negotiation),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
        width: 2, height: 2, chargedBytes: 16)
    else { return XCTFail() }
    let commandScratchPointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    let receiptScratchPointer = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    defer {
      commandScratchPointer.deallocate()
      receiptScratchPointer.deallocate()
    }
    let commands = UnsafeMutableRawBufferPointer(start: commandScratchPointer, count: 64)
    let receipts = UnsafeMutableRawBufferPointer(start: receiptScratchPointer, count: 64)
    do {
      guard let channel = TvGpuPresentationChannel(
        grant: grant, endpoint: guest,
        commandScratch: commands, receiptScratch: receipts)
      else {
        XCTFail("a channel matching its negotiation was rejected")
        return
      }
      XCTAssertTrue(channel.reusable)
    }
    guard let staleGuest = TvGpuGuestEndpoint(
      openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: mismatched)
    else { return XCTFail() }
    if case .some = TvGpuPresentationChannel(
      grant: grant, endpoint: staleGuest,
      commandScratch: commands, receiptScratch: receipts)
    { XCTFail("a channel crossed queue epochs") }
  }
}
