import TarwinBoot

// Tarwin §29: the switch to an installed train. §29.2 activates a train
// whose kernel did not change; §29.3 restarts into one whose kernel did,
// without firmware; "a full reboot through firmware happens when the train
// updates firmware or `tarboot`", and replaces a soft reboot that cannot be
// made. `switchToInstalledTrain` is the one place that acts on what the
// installation and the soft reboot report (UP-050).

/// How a restart through firmware that was asked for ended.
public enum FirmwareRestart: Equatable, Sendable {
  /// Every device is stopped and the machine took the restart. On hardware
  /// the call that reports this does not return.
  case accepted
  /// A device would not stop, or the machine refused before it did
  /// anything; every device runs again.
  case refused
  /// Refused, and a device or a process that was stopped does not run
  /// again.
  case stopped
}

/// The kernel, DeviceKit, the lifecycle service and the machine as the
/// switch to an installed train uses them: what a soft reboot uses, and
/// the two ways the machine leaves the running kernel through firmware.
public protocol TrainSwitchPlatform: SoftRebootPlatform, ~Copyable {
  /// Shut the system down in order and restart it through firmware:
  /// DeviceKit stops every device as for a restart, dependents first, every
  /// process stops, and the machine restarts. A device that will not stop
  /// or a machine that refuses, having done nothing, is `refused` once
  /// everything runs again as it did, and `stopped` when something does
  /// not.
  mutating func restartThroughFirmware() -> FirmwareRestart
  /// Reset the machine as it stands, with nothing stopped in order. On
  /// hardware this does not return.
  mutating func resetMachine()
}

/// Why the machine leaves the running kernel through firmware.
public enum TrainSwitchCause: Equatable, Sendable {
  /// The train's path is a reboot through firmware: it updates firmware or
  /// `tarboot`, or the machine cannot soft reboot into it.
  case train
  /// A live activation measured a system image that it did not mount.
  case activation
  /// The soft reboot could not load the boot set into reserved memory;
  /// `tarboot` reads it itself.
  case bootSetUnavailable
  /// The soft reboot failed once PCR 12 may have been extended.
  case softReboot(SoftRebootFailure)

  /// Whether the measurement log may describe software that does not run,
  /// which only a pass through firmware ends (§6.4.3).
  public var measuredAhead: Bool {
    switch self {
    case .train, .bootSetUnavailable: false
    case .activation, .softReboot: true
    }
  }
}

/// Why the system still runs the train it ran, with the installed train
/// kept in its slot for the next boot.
public enum TrainSwitchStay: Equatable, Sendable {
  /// No train was installed, or the installed one is already active.
  case nothingToSwitch
  /// The slot the train is in is not the one that boots next, or has no
  /// try left. No application was told to terminate.
  case slotNotArmed
  /// No time was given to applications. None was told to terminate.
  case noTerminationBudget
  /// The soft reboot ended before anything was measured or stopped, for a
  /// reason `tarboot` would refuse the slot for as well.
  case softReboot(SoftRebootAbort)
  /// The restart through firmware was refused with every device running.
  case restartRefused
}

public enum TrainSwitch: Equatable, Sendable {
  /// The next kernel was entered by a soft reboot. On hardware the call
  /// does not return.
  case entered
  /// The machine restarts through firmware after a shutdown in order.
  case restarting(TrainSwitchCause)
  /// The machine was reset as it stood.
  case reset(TrainSwitchCause)
  case stayed(TrainSwitchStay)
}

/// Step 1 of §29.3, also what precedes a restart through firmware:
/// applications receive their termination lifecycle event and `budget` to
/// save state; returns when each has acknowledged or exited, or at the
/// deadline.
func terminateApplications<P: SoftRebootPlatform & ~Copyable>(
  _ platform: inout P, budget: UInt64
) {
  let start = platform.now()
  let deadline = start > UInt64.max - budget ? UInt64.max : start + budget
  platform.deliverTermination(deadline: deadline)
  while platform.applicationsPending() && platform.now() < deadline {
    platform.waitForApplications(until: deadline)
  }
}

/// Whether `slot` is the slot that boots next and may be booted.
func slotIsArmed<S: ProtectedSlotStore>(_ slot: BootSlot, _ slots: inout S) -> Bool {
  guard let configuration = slots.read(), configuration.active == slot.rawValue else {
    return false
  }
  let armed = slot == .a ? configuration.a : configuration.b
  return armed.confirmed || armed.tries != 0
}

/// Leave the running kernel through firmware. A refusal of the shutdown in
/// order ends in a reset where the system cannot stay as it is: devices
/// that do not run again, or measurements ahead of what runs.
private func leaveThroughFirmware<P: TrainSwitchPlatform & ~Copyable>(
  _ platform: inout P, _ cause: TrainSwitchCause
) -> TrainSwitch {
  switch platform.restartThroughFirmware() {
  case .accepted: return .restarting(cause)
  case .refused where !cause.measuredAhead: return .stayed(.restartRefused)
  case .refused, .stopped:
    platform.resetMachine()
    return .reset(cause)
  }
}

/// Switch to the train `manifest` describes, which `installed` reports
/// `applyDownloadedTrain` installed: nothing when it was activated without
/// a reboot (§29.2), a soft reboot when the kernel changed (§29.3), a
/// restart through firmware when the train needs one or the soft reboot
/// cannot be made.
///
/// `carried` is the boot information block this kernel was started with
/// and `terminationBudget` how long applications get to save state before
/// the system restarts either way.
public func switchToInstalledTrain<
  A: SoftRebootAuthority, S: ProtectedSlotStore, P: TrainSwitchPlatform & ~Copyable
>(
  _ installed: TrainUpdateOutcome, manifest: TrainManifest, running: RunningSystem,
  carried: BootInfo, terminationBudget: UInt64, authority: borrowing A, slots: inout S,
  platform: inout P
) -> TrainSwitch {
  let slot: BootSlot
  let path: UpdatePath
  var cause = TrainSwitchCause.train
  switch installed {
  case .activated, .downloadIncomplete, .refused: return .stayed(.nothingToSwitch)
  case .installed(let target, let chosen):
    slot = target
    path = chosen
  case .rebootRequired(let target):
    slot = target
    path = .fullReboot
    cause = .activation
  }
  guard slot == manifest.slot, slot != running.slot, path != .liveActivation else {
    return .stayed(.nothingToSwitch)
  }

  if path == .softReboot {
    switch softReboot(
      manifest: manifest, path: path, target: slot, running: running, carried: carried,
      terminationBudget: terminationBudget, authority: authority, slots: &slots,
      platform: &platform)
    {
    case .entered: return .entered
    case .aborted(.slotNotArmed): return .stayed(.slotNotArmed)
    case .aborted(.noTerminationBudget): return .stayed(.noTerminationBudget)
    // Applications have terminated and the slot is armed; firmware boots
    // what the kernel could not load.
    case .aborted(.bootSetUnavailable): return leaveThroughFirmware(&platform, .bootSetUnavailable)
    case .aborted(let abort): return .stayed(.softReboot(abort))
    case .fullRebootRequired(let failure):
      return leaveThroughFirmware(&platform, .softReboot(failure))
    case .resetRequired(let failure):
      platform.resetMachine()
      return .reset(.softReboot(failure))
    }
  }

  // Nothing is asked of applications for a restart that would not boot the
  // train. A system whose measurements are ahead restarts all the same.
  if !cause.measuredAhead {
    guard terminationBudget != 0 else { return .stayed(.noTerminationBudget) }
    guard slotIsArmed(slot, &slots) else { return .stayed(.slotNotArmed) }
  }
  if terminationBudget != 0 { terminateApplications(&platform, budget: terminationBudget) }
  return leaveThroughFirmware(&platform, cause)
}
