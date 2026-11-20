import Testing

@testable import TarwinHV

private func messageAddress(
  destination: UInt64, logical: Bool = false, redirectionHint: Bool = false
) -> UInt64 {
  0xfee0_0000 | destination << 12 | (logical ? 4 : 0) | (redirectionHint ? 8 : 0)
}

@Test func x64EndpointRoutesPhysicalFlatLogicalAndBroadcastDestinations() throws {
  var physical = try #require(
    X64InterruptEndpoint(
      physicalID: 3, logicalID: 0, flatLogical: false, tpr: 0, hardwarePosting: false))
  let fixed = messageAddress(destination: 3)
  #expect(physical.deliver(address: fixed, data: 32, selected: false) { _ in false } == .raised)
  #expect(physical.acknowledge() == 32)
  #expect(physical.deliver(address: fixed, data: 32, selected: false) { _ in false } == .raised)
  #expect(physical.acknowledge() == 0)

  var logical = try #require(
    X64InterruptEndpoint(
      physicalID: 3, logicalID: 0x08, flatLogical: true, tpr: 0, hardwarePosting: false))
  #expect(
    logical.deliver(address: messageAddress(destination: 0x0c, logical: true), data: 40,
      selected: false) { _ in false } == .raised)
  #expect(
    logical.deliver(address: messageAddress(destination: 0x04, logical: true), data: 41,
      selected: false) { _ in false } == .notDestination)
  #expect(
    logical.deliver(address: messageAddress(destination: 0xff), data: 42, selected: false) {
      _ in false
    } == .raised)
  #expect(logical.acknowledge() == 42)
  #expect(logical.endOfInterrupt() == 42)
  #expect(logical.acknowledge() == 40)

  #expect(
    X64InterruptEndpoint(
      physicalID: 0xff, logicalID: 0, flatLogical: false, tpr: 0, hardwarePosting: false) == nil)
  #expect(
    X64InterruptEndpoint(
      physicalID: 1, logicalID: 0x03, flatLogical: true, tpr: 0, hardwarePosting: false) == nil)
  #expect(
    X64InterruptEndpoint(
      physicalID: 1, logicalID: 0x10, flatLogical: false, tpr: 0, hardwarePosting: false) == nil)
}

@Test func x64ClusterLogicalRoutingUsesClusterAndOneHotMember() throws {
  var first = try #require(
    X64InterruptEndpoint(
      physicalID: 1, logicalID: 0x11, flatLogical: false, tpr: 0, hardwarePosting: false))
  var second = try #require(
    X64InterruptEndpoint(
      physicalID: 2, logicalID: 0x12, flatLogical: false, tpr: 0, hardwarePosting: false))
  var otherCluster = try #require(
    X64InterruptEndpoint(
      physicalID: 3, logicalID: 0x21, flatLogical: false, tpr: 0, hardwarePosting: false))

  let bothClusterOneMembers = messageAddress(destination: 0x13, logical: true)
  #expect(first.deliver(address: bothClusterOneMembers, data: 44, selected: false) { _ in false } == .raised)
  #expect(second.deliver(address: bothClusterOneMembers, data: 44, selected: false) { _ in false } == .raised)
  #expect(otherCluster.deliver(address: bothClusterOneMembers, data: 44, selected: false) { _ in false } == .notDestination)
  #expect(first.acknowledge() == 44)
  #expect(second.acknowledge() == 44)

  let onlyOtherCluster = messageAddress(destination: 0x21, logical: true)
  #expect(first.deliver(address: onlyOtherCluster, data: 45, selected: false) { _ in false } == .notDestination)
  #expect(otherCluster.deliver(address: onlyOtherCluster, data: 45, selected: false) { _ in false } == .raised)
  #expect(otherCluster.acknowledge() == 45)

  let logicalBroadcast = messageAddress(destination: 0xff, logical: true)
  #expect(first.deliver(address: logicalBroadcast, data: 46, selected: false) { _ in false } == .raised)
  #expect(otherCluster.deliver(address: logicalBroadcast, data: 46, selected: false) { _ in false } == .raised)

  // The member nibble is one-hot within the cluster; a zero member or multiple
  // member bits is not an architectural logical APIC identifier.
  #expect(
    X64InterruptEndpoint(
      physicalID: 4, logicalID: 0x20, flatLogical: false, tpr: 0, hardwarePosting: false) == nil)
  #expect(
    X64InterruptEndpoint(
      physicalID: 4, logicalID: 0x23, flatLogical: false, tpr: 0, hardwarePosting: false) == nil)
}

@Test func x64LowestPriorityUsesMembershipAndExternalArbitration() throws {
  var endpoint = try #require(
    X64InterruptEndpoint(
      physicalID: 5, logicalID: 0, flatLogical: false, tpr: 0, hardwarePosting: false))
  let lowest = messageAddress(destination: 5, redirectionHint: true)
  let nonmember = messageAddress(destination: 6, redirectionHint: true)
  #expect(endpoint.deliver(address: nonmember, data: 0x100 | 36, selected: true) { _ in false } == .notDestination)
  #expect(endpoint.deliver(address: lowest, data: 0x100 | 33, selected: false) { _ in false } == .notDestination)
  #expect(endpoint.deliver(address: lowest, data: 0x100 | 33, selected: true) { _ in false } == .raised)
  #expect(endpoint.acknowledge() == 33)

  var unsupported = try #require(
    X64InterruptEndpoint(
      physicalID: 5, logicalID: 0, flatLogical: false, tpr: 0, hardwarePosting: false))
  #expect(
    unsupported.deliver(address: messageAddress(destination: 1, logical: true), data: 34,
      selected: true) { _ in false } == .unsupportedDestination)
}

@Test func x64PostingFailureCommitsNoSoftwareFallbackOrDuplicate() throws {
  var endpoint = try #require(
    X64InterruptEndpoint(
      physicalID: 2, logicalID: 0, flatLogical: false, tpr: 0, hardwarePosting: true))
  let fixed = messageAddress(destination: 2)
  var posted = [UInt64]()
  #expect(endpoint.deliver(address: fixed, data: 35, selected: false) { _ in false } == .deliveryFailed)
  #expect(endpoint.acknowledge() == 0)
  #expect(
    endpoint.deliver(address: fixed, data: 35, selected: false) { vector in
      posted.append(vector)
      return true
    } == .posted)
  #expect(posted == [35])
  #expect(endpoint.acknowledge() == 0)
  endpoint.hardwarePosting = false
  #expect(endpoint.deliver(address: fixed, data: 35, selected: false) { _ in false } == .raised)
  #expect(endpoint.acknowledge() == 35)
  #expect(endpoint.deliver(address: 0xfed0_0000, data: 35, selected: false) { _ in false } == .rejected)
}
