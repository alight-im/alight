import TarwinBoot

// Tarwin §29.2 and §29.3: how the system switches to an installed train.

/// What is running now, as the kernel reports it.
public struct RunningSystem {
  /// The train of the system image new processes start from. It is the
  /// booted train until a system image is activated without a reboot
  /// (§29.2), and that image's train from then on.
  public var train: TarwinTrainVersion
  /// The train the running kernel was built for: the producer it writes
  /// into a boot information block (§33.4). A live activation leaves it as
  /// it is, because the kernel is the same image.
  public var kernelTrain: TarwinTrainVersion
  public var slot: BootSlot
  /// The slot whose system volume holds the system image new processes
  /// start from: the booted slot, until an image installed in the other
  /// slot is activated without a reboot (§29.2). That volume must keep its
  /// sectors while the image runs, so an update only appends to it.
  public var imageSlot: BootSlot
  /// Digest of the running kernel image, as measured at boot.
  public var kernelDigest: Digest256
  /// Digest of the running system-call table.
  public var systemCallTable: Digest256
  /// Whether this platform reserved memory and a trampoline for soft reboot.
  public var softRebootAvailable: Bool

  public init(
    train: TarwinTrainVersion, slot: BootSlot, kernelDigest: Digest256,
    systemCallTable: Digest256, softRebootAvailable: Bool,
    kernelTrain: TarwinTrainVersion? = nil
  ) {
    self.train = train
    self.kernelTrain = kernelTrain ?? train
    self.slot = slot
    self.imageSlot = slot
    self.kernelDigest = kernelDigest
    self.systemCallTable = systemCallTable
    self.softRebootAvailable = softRebootAvailable
  }
}

extension RunningSystem {
  /// Record that `manifest`'s system image was activated without a reboot:
  /// its train is what runs now, on the kernel that was running before.
  public mutating func activated(_ manifest: TrainManifest) {
    train = manifest.train
    imageSlot = manifest.slot
  }
}

public enum UpdatePath: Equatable, Sendable {
  /// §29.2: activate the new system image snapshot without rebooting.
  case liveActivation
  /// §29.3: replace the running kernel without passing through firmware.
  case softReboot
  /// A full reboot through firmware.
  case fullReboot
}

/// Choose how to switch from `running` to the train `manifest` describes.
///
/// Firmware or `tarboot` changes always reboot through firmware. The system
/// image is activated live only when the train records no kernel or
/// system-call-table change, the running train is the one that record
/// compares against, and the running kernel and table are bit-for-bit the
/// train's. A soft reboot needs the new kernel to accept a boot information
/// block produced by the running one (§33.4), which names the train that
/// kernel was built for.
public func updatePath(manifest: TrainManifest, running: RunningSystem) -> UpdatePath {
  if manifest.firmwareChanged || manifest.tarbootChanged { return .fullReboot }
  if !manifest.kernelChanged, let previous = manifest.previousTrain, previous == running.train,
    manifest.kernelDigest == running.kernelDigest,
    manifest.systemCallTable == running.systemCallTable
  {
    return .liveActivation
  }
  if running.softRebootAvailable && manifest.window.contains(running.kernelTrain) {
    return .softReboot
  }
  return .fullReboot
}
