import TarwinArchHostedMachine
import TarwinDevice

// Section 19.6 on a hosted platform device: tarwin-device's power and
// reset controllers drive the board's real power-domain register model.
// The adapter only names the device's domain; transition ordering, retry
// of uncertain completion and rejection of a second target remain
// tarwin-device's own code.

/// The power and platform-reset controls of one platform device behind a
/// hosted power domain. The device has no bus power substate of its own:
/// its supported states are D0 and D3cold, with D3cold represented by the
/// domain being off. Asking this hardware for D1, D2 or D3hot is
/// unsupported; a correctly inventoried device never names those states.
public struct HostedPlatformDeviceControl: Sendable {
  public let power: HostedPowerController
  public let domain: Int

  public init?(power: HostedPowerController, domain: Int) {
    guard domain >= 0, domain < power.domains.count else { return nil }
    self.power = power
    self.domain = domain
  }

  private var requestOffset: UInt64 {
    HostedPowerController.registerOffset(ofDomain: domain)
  }

  private var resetOffset: UInt64 {
    HostedPowerController.registerOffset(ofDomain: domain) + 8
  }
}

extension HostedPlatformDeviceControl: DevicePowerHardware {
  public mutating func configurePowerDomain(
    for target: DevicePowerState
  ) -> DeviceControlCompletion {
    let needed = target != .d3cold
    power.store(offset: requestOffset, width: 4, value: needed ? 1 : 0)
    if !needed { return power.isRequested(domain) ? .uncertain : .complete }
    guard power.isRequested(domain) else { return .uncertain }
    return power.isUp(domain) ? .complete : .uncertain
  }

  public mutating func writeBusPower(_ target: DevicePowerState) -> DeviceControlCompletion {
    switch target {
    case .d0, .d3cold:
      // A platform device with no power substate has no bus register to
      // write. D3cold is D3hot for the device plus power removal; the power
      // removal is the domain step of the same target.
      return .complete
    case .d1, .d2, .d3hot:
      return .unsupported
    }
  }

  public mutating func readBusPower() -> DevicePowerRead {
    guard power.isRequested(domain) else { return .state(.d3cold) }
    return power.isUp(domain) ? .state(.d0) : .uncertain
  }
}

extension HostedPlatformDeviceControl: DeviceResetHardware {
  public mutating func startReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    guard kind == .platform else { return .unsupported }
    // Bit 1 is the controller's pull-once line. The hosted register model
    // completes the pull synchronously; devices of the domain are told
    // before this store returns.
    power.store(offset: resetOffset, width: 4, value: 2)
    return .complete
  }

  public mutating func pollReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    kind == .platform ? .complete : .unsupported
  }
}
