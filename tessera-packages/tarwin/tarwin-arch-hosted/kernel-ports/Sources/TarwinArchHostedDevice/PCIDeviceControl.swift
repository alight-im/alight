import TarwinArchHostedMachine
import TarwinDevice

// Section 19.6 on hosted PCI: the power controller's bus accesses are the
// function's power-management control register, and its firmware/power-domain
// accesses are the power-controlled slot of the bridge above the function.
// The reset side is tarwin-device's own PCI reset sequence over
// `HostedPCIResetBus`; the same value can therefore be the device kernel's
// one `Hardware` handle.

/// The power and reset controls of one hosted PCI function. Without a
/// power-controlled slot the function supports only the PCI power-management
/// bus states its model offers (D0 and D3hot). With `slotControlOffset`
/// naming the bridge's Slot Control register, slot power removal represents
/// D3cold; no intermediate power rail or ACPI method is invented.
public struct HostedPCIDeviceControl: ~Copyable {
  private var reset: PciFunctionReset<HostedPCIResetBus>
  public let configuration: HostedPCIConfigurationWindow
  public let functionOffset: UInt64
  public let bridgeOffset: UInt64?
  /// Offset in the bridge's configuration space of its Slot Control
  /// register, or nil when the slot has fixed power.
  public let slotControlOffset: UInt32?

  /// Nil when either requester is outside the bridge or when slot power
  /// control was named for a function that has no bridge. PCI Express's
  /// slot-power bit is bit 10 of Slot Control: one means power is off.
  public init?(
    machine: HostedMachine,
    bridge: HostedPCIHostBridge,
    functionRequester: UInt16,
    bridgeRequester: UInt16?,
    slotControlOffset: UInt32?,
    routes: PciResetRoutes
  ) {
    if slotControlOffset != nil, bridgeRequester == nil { return nil }
    guard let bus = HostedPCIResetBus(
      machine: machine, bridge: bridge,
      functionRequester: functionRequester, bridgeRequester: bridgeRequester)
    else { return nil }
    configuration = bus.configuration
    functionOffset = bus.functionOffset
    bridgeOffset = bus.bridgeOffset
    self.slotControlOffset = slotControlOffset
    reset = PciFunctionReset(bus: bus, routes: routes)
  }

  private func absolute(_ offset: UInt32) -> UInt64 {
    functionOffset &+ UInt64(offset)
  }

  private var slotControl: UInt64? {
    guard let bridgeOffset, let slotControlOffset else { return nil }
    return bridgeOffset &+ UInt64(slotControlOffset)
  }
}

extension HostedPCIDeviceControl: DevicePowerHardware {
  public mutating func configurePowerDomain(
    for target: DevicePowerState
  ) -> DeviceControlCompletion {
    guard target == .d3cold || slotControl != nil else { return .complete }
    guard let offset = slotControl else { return .unsupported }
    guard let before = configuration.loadIfPresent(offset: offset, width: 2) else {
      return .uncertain
    }
    var value = UInt16(truncatingIfNeeded: before)
    if target == .d3cold {
      value |= 1 << 10
    } else {
      value &= ~(1 << 10)
    }
    if value != UInt16(truncatingIfNeeded: before) {
      configuration.store(offset: offset, width: 2, value: UInt64(value))
    }
    // Applying or removing slot power is asynchronous slot hardware, not
    // the register store itself. The function's configuration reachability
    // is the machine's own evidence of the downstream effect: power-off is
    // complete once the function is unreachable, and power-on only once it
    // has completed the cold-reset recovery caused by power returning. This
    // is stronger than the domain minimum for power-on, but uses no invented
    // delay and never reports completion while the store merely requested
    // a still-running slot command.
    if target == .d3cold {
      return configuration.loadIfPresent(offset: absolute(0), width: 4) == nil
        ? .complete : .uncertain
    }
    return configuration.loadIfPresent(offset: absolute(0), width: 4) != nil
      ? .complete : .uncertain
  }

  public mutating func writeBusPower(_ target: DevicePowerState) -> DeviceControlCompletion {
    // The hosted function model offers D0 and D3hot. D3cold is written as
    // D3hot first when the slot can then be powered down; without slot power
    // the target itself is unsupported and the write must not happen.
    if target == .d1 || target == .d2 { return .unsupported }
    if target == .d3cold, slotControl == nil { return .unsupported }
    guard configuration.loadIfPresent(offset: absolute(0x44), width: 1) != nil else {
      return .uncertain
    }
    let state: UInt64 = target == .d3cold ? 3 : UInt64(target.rawValue)
    configuration.store(offset: absolute(0x44), width: 1, value: state)
    return .complete
  }

  public mutating func readBusPower() -> DevicePowerRead {
    if let offset = slotControl {
      guard let control = configuration.loadIfPresent(offset: offset, width: 2) else {
        return .uncertain
      }
      if control & (1 << 10) != 0 { return .state(.d3cold) }
    }
    guard let control = configuration.loadIfPresent(offset: absolute(0x44), width: 1) else {
      return .uncertain
    }
    switch control & 3 {
    case 0: return .state(.d0)
    case 1: return .state(.d1)
    case 2: return .state(.d2)
    default: return .state(.d3hot)
    }
  }
}

extension HostedPCIDeviceControl: DeviceResetHardware {
  public mutating func startReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    reset.startReset(kind)
  }

  public mutating func pollReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    reset.pollReset(kind)
  }
}
