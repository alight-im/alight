import TarwinArchHostedMachine
import TarwinDevice
import TarwinFirmware

// Section 19.1 on the hosted machine: the kernel enumerates the hosted PCI
// Express hierarchy through configuration access by segment and requester,
// before any slot exists. The conformance itself is empty because the hosted
// access carries exactly the protocol's members.

extension HostedPCIConfigurationAccess: @retroactive PciEnumerationAccess {}

/// tarwin-device's ECAM walk and function probe over one hosted host bridge.
///
/// The walk reads the bus numbers already programmed in the hierarchy, as it
/// does on hardware; assigning buses is enumeration policy, not something this
/// access layer does behind the kernel's back. Reads of absent functions are
/// the bridge's all-ones answer.
public struct HostedPCIEnumeration: Sendable {
  public let bridge: HostedPCIHostBridge
  private var access: HostedPCIConfigurationAccess

  public init(bridge: HostedPCIHostBridge) {
    self.bridge = bridge
    access = HostedPCIConfigurationAccess(bridge: bridge)
  }

  /// The configuration access in tarwin-device's enumeration shape.
  public var configurationAccess: HostedPCIConfigurationAccess { access }

  /// One ECAM read in the offset encoding `visitEcam` uses. The bridge's
  /// first bus is added back into the requester identifier: `visitEcam`'s
  /// offsets are relative to the start of the segment it walks.
  public func ecamRead32(_ offset: UInt32) -> UInt32 {
    let busCount = UInt32(bridge.lastBus) - UInt32(bridge.firstBus) + 1
    guard offset < busCount << 20 else { return .max }
    var access = self.access
    let encoded = UInt16(truncatingIfNeeded: offset >> 12)
    let firstBus = UInt16(bridge.firstBus) << 8
    return access.read32(
      segment: bridge.segment, requester: encoded &+ firstBus, offset: offset & 0xfff)
  }

  /// Walk every reachable function with tarwin-device's own breadth-first
  /// ECAM walker. False is the walker's refusal, including a visitor stopping
  /// the walk; the partial visitation is for the caller to discard.
  public func visitFunctions(
    scratch: inout PciWalkScratch, visit: (PciFunction) -> Bool
  ) -> Bool {
    var access = self.access
    return visitEcam(
      UInt32(bridge.firstBus), UInt32(bridge.lastBus), scratch: &scratch,
      read32: { offset in
        let encoded = UInt16(truncatingIfNeeded: offset >> 12)
        let firstBus = UInt16(bridge.firstBus) << 8
        return access.read32(
          segment: bridge.segment, requester: encoded &+ firstBus, offset: offset & 0xfff)
      },
      visit: visit)
  }

  /// Read one function's evidence with tarwin-device's own probe. BAR
  /// sizing, power capabilities, the PCI Express port type and ACS enablement
  /// are therefore exactly what a driver slot's filter and IOMMU grouping
  /// consume.
  public mutating func probe(function: PciFunction) -> PciFunctionEvidence {
    TarwinFirmware.probePciFunction(function, segment: bridge.segment, access: &access)
  }
}
