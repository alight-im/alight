// The one control endpoint a PCI machine hands to `DeviceSlot` operations
// (Tarwin.md §19.2). Power and reset are separate state machines because
// their hardware evidence differs. The slot's controllers carry the logical
// exclusion across asynchronous completion; this endpoint adds the hardware
// sequence check as defense in depth, because a PMCSR transition may not be
// in flight while a reset is rewriting the same configuration header.
//
// The endpoint itself remains non-allocating and non-blocking. Whether its
// state survives between calls is the machine composition's obligation: the
// handle returned by `DeviceCallMachine.controlHardware` must refer to the
// slot's retained endpoint state, not reconstruct a fresh sequence after an
// `uncertain` answer.

public struct PciFunctionControl<
  PowerBus: PciPowerBus & ~Copyable,
  ResetBus: PciResetBus & ~Copyable,
  Domain: PciPowerDomain & ~Copyable
>: DevicePowerHardware, DeviceResetHardware, ~Copyable {
  public var power: PciFunctionPower<PowerBus, Domain>
  public var reset: PciFunctionReset<ResetBus>

  public init(
    power: consuming PciFunctionPower<PowerBus, Domain>,
    reset: consuming PciFunctionReset<ResetBus>
  ) {
    self.power = power
    self.reset = reset
  }

  public var powerInProgress: Bool { power.inProgress }
  public var resetInProgress: Bool { reset.inProgress }

  public mutating func configurePowerDomain(for target: DevicePowerState)
    -> DeviceControlCompletion
  {
    guard !reset.inProgress else { return .busy }
    return power.configurePowerDomain(for: target)
  }

  public mutating func writeBusPower(_ target: DevicePowerState) -> DeviceControlCompletion {
    guard !reset.inProgress else { return .busy }
    return power.writeBusPower(target)
  }

  public mutating func readBusPower() -> DevicePowerRead {
    guard !reset.inProgress else { return .uncertain }
    return power.readBusPower()
  }

  public mutating func startReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    guard !power.inProgress else { return .busy }
    return reset.startReset(kind)
  }

  public mutating func pollReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    reset.pollReset(kind)
  }
}
