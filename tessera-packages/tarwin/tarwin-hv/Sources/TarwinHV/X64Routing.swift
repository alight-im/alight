/// One x64 vCPU interrupt endpoint. Physical xAPIC identifiers are eight bits;
/// 0xff is the broadcast destination and never names one local APIC. The flat
/// logical model uses a one-hot logical identifier. The cluster logical model
/// uses bits 7...4 as the cluster and bits 3...0 as a one-hot member in that
/// cluster; logical destination 0xff is the architectural all-cluster
/// broadcast. A zero logical identifier means logical routing is not configured.
public enum X64InterruptDelivery {
  case rejected, unsupportedDestination, notDestination, deliveryFailed, raised, posted
}

private enum X64DestinationMembership { case member, notMember, unsupported }

public struct X64InterruptEndpoint {
  public let physicalID: UInt64
  public let logicalID: UInt64
  public let flatLogical: Bool
  public private(set) var apic: LocalApic
  public var hardwarePosting: Bool

  public init?(
    physicalID: UInt64, logicalID: UInt64, flatLogical: Bool, tpr: UInt64,
    hardwarePosting: Bool
  ) {
    guard physicalID < 0xff, logicalID <= 0xff else { return nil }
    if logicalID != 0 {
      if flatLogical {
        guard logicalID & (logicalID - 1) == 0 else { return nil }
      } else {
        let member = logicalID & 0x0f
        guard member != 0, member & (member - 1) == 0 else { return nil }
      }
    }
    self.physicalID = physicalID
    self.logicalID = logicalID
    self.flatLogical = flatLogical
    self.apic = LocalApic(tpr: tpr)
    self.hardwarePosting = hardwarePosting
  }

  public mutating func acknowledge() -> UInt64 { apic.acknowledge() }

  public mutating func endOfInterrupt() -> UInt64 { apic.endOfInterrupt() }

  private func membership(in message: X64InterruptMessage) -> X64DestinationMembership {
    if message.logicalDestination {
      guard logicalID != 0 else { return .unsupported }
      if flatLogical {
        return logicalID & message.destination != 0 ? .member : .notMember
      }
      if message.destination == 0xff { return .member }
      let clusterMatches = (logicalID & 0xf0) == (message.destination & 0xf0)
      let memberOverlap = (logicalID & message.destination & 0x0f) != 0
      return clusterMatches && memberOverlap ? .member : .notMember
    }
    return message.destination == physicalID || message.destination == 0xff
      ? .member : .notMember
  }

  /// Deliver under the virtual interrupt-controller lock. `selected` is the
  /// result of the lock-wide lowest-priority arbitration; fixed delivery
  /// ignores it. `post` is the already validated hardware descriptor update
  /// and must use the definite-failure contract: false means no vector or
  /// notification bit was committed. On a posting failure no software IRR bit
  /// is raised, so retrying cannot duplicate the interrupt.
  public mutating func deliver(
    address: UInt64, data: UInt64, selected: Bool, post: (UInt64) -> Bool
  ) -> X64InterruptDelivery {
    guard let message = X64InterruptMessage(address: address, data: data) else {
      return .rejected
    }
    switch membership(in: message) {
    case .unsupported: return .unsupportedDestination
    case .notMember: return .notDestination
    case .member: break
    }
    if message.lowestPriority && !selected { return .notDestination }
    if hardwarePosting {
      guard post(message.vector) else { return .deliveryFailed }
      return .posted
    }
    _ = apic.raise(message.vector)
    return .raised
  }
}
