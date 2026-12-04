import TarwinBoot

// Tarwin §29.3: soft reboot. The running kernel replaces itself with the
// kernel of an installed train without passing through firmware.

/// What the kernel hands the new kernel, gathered once every other CPU is
/// parked and interrupts are masked.
public struct SoftRebootHandoff {
  /// The memory map the new kernel receives (Appendix A.1 offset 16).
  public var mapAddress: UInt64
  public var mapCount: UInt64
  /// Physical address of the boot set in reserved memory.
  public var bootSetAddress: UInt64
  /// Where the new kernel image was placed, with a fresh KASLR slide.
  public var kernelVirtual: UInt64
  public var kernelPhysical: UInt64
  public var options: UInt64
  /// The TCG event log, including this soft reboot's PCR 12 event.
  public var logAddress: UInt64
  public var logSize: UInt64
  /// 64 bytes of fresh entropy for the new kernel.
  public var entropy: InlineArray<8, UInt64>
  /// Reserved memory for the boot information block and its address.
  public var block: UnsafeMutableRawBufferPointer
  public var blockAddress: UInt64

  public init(
    mapAddress: UInt64, mapCount: UInt64, bootSetAddress: UInt64, kernelVirtual: UInt64,
    kernelPhysical: UInt64, options: UInt64, logAddress: UInt64, logSize: UInt64,
    entropy: InlineArray<8, UInt64>, block: UnsafeMutableRawBufferPointer, blockAddress: UInt64
  ) {
    self.mapAddress = mapAddress
    self.mapCount = mapCount
    self.bootSetAddress = bootSetAddress
    self.kernelVirtual = kernelVirtual
    self.kernelPhysical = kernelPhysical
    self.options = options
    self.logAddress = logAddress
    self.logSize = logSize
    self.entropy = entropy
    self.block = block
    self.blockAddress = blockAddress
  }
}

/// The kernel, DeviceKit and the lifecycle service as soft reboot uses them.
/// Times are the monotonic clock's nanoseconds.
public protocol SoftRebootPlatform: ~Copyable {
  func now() -> UInt64

  // Step 1.
  /// Deliver the `Terminating` lifecycle event with `deadline` to every
  /// application.
  mutating func deliverTermination(deadline: UInt64)
  /// Whether any application has neither acknowledged the event nor exited.
  func applicationsPending() -> Bool
  /// Block until an application acknowledges or exits, or `deadline` passes.
  mutating func waitForApplications(until deadline: UInt64)

  // Step 2.
  /// Load `slot`'s boot set: the archive into the memory reserved for soft
  /// reboot, its detached signature wherever the platform keeps it until
  /// the archive has been verified.
  mutating func loadBootSet(slot: BootSlot) -> BootSetObjects?
  /// Verify the kernel image of the loaded boot set as `tarboot` verifies
  /// one before it installs it (§6.2 rule 2): a kernel image for this
  /// machine, built for `train`, needing nothing the processors lack, and
  /// carrying its own signature. `signed` is the authority's answer for the
  /// image's bytes (`SoftRebootAuthority.kernelImageSigned`). The platform
  /// keeps what it admitted for `prepareHandoff`; nothing is written. False
  /// when the image is not one this machine may enter.
  mutating func admitKernelImage(
    bootSet: BootSetObjects, train: TarwinTrainVersion,
    signed: (_ kernel: UnsafeRawBufferPointer) -> Bool
  ) -> Bool
  /// Release the reserved copy after an abort.
  mutating func unloadBootSet()
  /// Extend PCR 12 with the boot set's hash and record the event (§6.4.3).
  /// False when the extension is not known to have happened exactly once.
  mutating func extendPCR12(bootSet: UnsafeRawBufferPointer, digest: Digest256) -> Bool

  // Step 3.
  /// DeviceKit quiesces every device.
  mutating func quiesceDevices() -> Bool
  mutating func stopProcesses()
  mutating func maskInterrupts()
  mutating func parkSecondaryCPUs() -> Bool
  /// Install the kernel image `admitKernelImage` admitted from the reserved
  /// boot set, at a freshly randomized virtual base and physical placement
  /// (§7.5, §7.6), and describe the machine for it. `options` is the
  /// authenticated boot configuration's kernel-option word, the one
  /// `tarboot` would put in the block. Nil when the image cannot be installed.
  mutating func prepareHandoff(bootSet: UnsafeRawBufferPointer, options: UInt64) -> SoftRebootHandoff?
  /// Jump through the reserved trampoline into the new kernel with the boot
  /// information block at `blockAddress`. On hardware this does not return.
  /// `quiesceStarted` is when step 3 began, for the services-running target.
  mutating func enterKernel(blockAddress: UInt64, quiesceStarted: UInt64)

  // Step 3 undone, for a soft reboot that fails after it stopped something
  // and before the jump (UP-048). The sequence calls these in this order.
  /// Let the secondary CPUs `parkSecondaryCPUs` parked run again, also the
  /// ones a parking that failed as a whole left parked.
  mutating func releaseSecondaryCPUs()
  /// Put interrupts back as `maskInterrupts` found them.
  mutating func unmaskInterrupts()
  /// Let the processes `stopProcesses` stopped run again; false when some
  /// stay stopped.
  mutating func resumeProcesses() -> Bool
  /// Have DeviceKit run every device `quiesceDevices` stopped, also the
  /// ones a quiesce that failed left stopped; false when some stay stopped.
  mutating func resumeDevices() -> Bool
}

/// The platform key chain as a soft reboot uses it: a train's, and the
/// check `tarboot` makes of a kernel image before it installs one, which a
/// soft reboot has the running kernel make (§29.3 step 2).
public protocol SoftRebootAuthority: TrainAuthority {
  /// Whether `kernel`, the kernel member of `bootSet`, carries its own
  /// valid signature by a signer of the class that signed the boot set.
  func kernelImageSigned(kernel: UnsafeRawBufferPointer, bootSet: BootSetObjects) -> Bool
}

/// DeviceKit as soft reboot uses it (step 3). `TarwinUpdateDevices` has the
/// implementation over the kernel's device registry and the DeviceKit
/// manager (UP-041).
public protocol SoftRebootDevices: ~Copyable {
  /// Quiesce every device; false when one would not stop.
  mutating func quiesceDevices() -> Bool
  /// Run every device the last quiesce left stopped, whether it stopped
  /// them all or failed part way; false while one stays stopped.
  mutating func resumeDevices() -> Bool
}

/// The kernel's processes as soft reboot stops them (step 3).
/// `TarwinUpdateProcesses` has the implementation over the kernel's job
/// tree (UP-044).
public protocol SoftRebootProcesses: ~Copyable {
  /// Stop every process: no thread runs user code after the CPUs are
  /// parked, and none starts.
  mutating func stopProcesses()
  /// Let the processes this stopped run again; false while some stay
  /// stopped.
  mutating func resumeProcesses() -> Bool
}

public enum SoftRebootAbort: Equatable, Sendable {
  /// The train must reboot through firmware, or soft reboot is not available.
  case notEligible
  case noTerminationBudget
  /// The slot state is unreadable or the train's slot is not armed.
  case slotNotArmed
  case bootSetUnavailable
  case bootSetCorrupt
  /// TARWIN-B0001.
  case bootSetSignature
  /// TARWIN-B0002.
  case bootSetRollback
  case bootSetMismatch
  /// The boot set's kernel image is not one this machine may enter: not a
  /// kernel image for it, of another train, needing a CPU feature it lacks,
  /// or not signed as the boot set is.
  case kernelImage
}

public enum SoftRebootFailure: Equatable, Sendable {
  case measurement
  case slotSelection
  case quiesce
  case parking
  case placement
  case bootBlock
}

public enum SoftRebootOutcome: Equatable, Sendable {
  /// Control passed to the new kernel (only observable off hardware).
  case entered
  /// The running system continues; PCR 12 and devices are untouched.
  /// Applications that received the termination event may have exited.
  case aborted(SoftRebootAbort)
  /// The running kernel can no longer continue as it was: the measurement
  /// log names a boot set that was not entered. Whatever step 3 had stopped
  /// runs again (devices, processes, interrupts, the other CPUs), so the
  /// caller reboots through firmware by the shutdown in order (§26.3),
  /// which also boots the armed slot.
  case fullRebootRequired(SoftRebootFailure)
  /// As `fullRebootRequired`, but step 3 could not be undone: a process or
  /// a device stays stopped. A shutdown in order cannot complete; the
  /// caller resets the machine as it stands.
  case resetRequired(SoftRebootFailure)
}

/// The services-running target of §29.3 step 4, in nanoseconds.
public var softRebootServicesBudget: UInt64 { 3_000_000_000 }

/// Whether system services were running within the target after step 3
/// began. Both instants are from the monotonic clock, which a soft reboot
/// does not reset.
public func softRebootWithinTarget(quiesceStarted: UInt64, servicesRunning: UInt64) -> Bool {
  servicesRunning >= quiesceStarted && servicesRunning - quiesceStarted <= softRebootServicesBudget
}

/// Build the boot information block the new kernel receives: equivalent to
/// `tarboot`'s (Appendix A.1), produced by the running train, with the soft
/// reboot bit set. Nil when the result would not be a valid block.
public func softRebootBootInfo(
  carried: BootInfo, producer: TarwinTrainVersion, slot: BootSlot, bootSetSize: UInt64,
  handoff: SoftRebootHandoff, debugImage: Bool
) -> BootInfo? {
  var info = carried
  info.year = producer.year
  info.month = producer.month
  info.week = producer.week
  info.mapAddress = handoff.mapAddress
  info.mapCount = handoff.mapCount
  info.bootSet = handoff.bootSetAddress
  info.bootSetSize = bootSetSize
  info.entropy0 = handoff.entropy[0]
  info.entropy1 = handoff.entropy[1]
  info.entropy2 = handoff.entropy[2]
  info.entropy3 = handoff.entropy[3]
  info.entropy4 = handoff.entropy[4]
  info.entropy5 = handoff.entropy[5]
  info.entropy6 = handoff.entropy[6]
  info.entropy7 = handoff.entropy[7]
  info.logAddress = handoff.logAddress
  info.logSize = handoff.logSize
  info.kernelVirtual = handoff.kernelVirtual
  info.kernelPhysical = handoff.kernelPhysical
  info.options = handoff.options
  // This kernel did not panic; the new one must not report a stale record.
  info.panicRecord = 0
  info.slot = slot.rawValue
  // Secure Boot, developer mode and installation kind are the machine's;
  // whether this is a debug image is the new boot set's signed fact, exactly
  // as `tarboot` reports it, and bit 4 says how the kernel was entered.
  var security = (carried.security & 0x0f) & ~UInt8(0x02)
  if debugImage { security |= 0x02 }
  info.security = security | 0x10

  // The seed must be new: neither absent nor the one this kernel was given.
  var any: UInt64 = 0
  for i in 0..<8 { any |= handoff.entropy[i] }
  let reused =
    info.entropy0 == carried.entropy0 && info.entropy1 == carried.entropy1
    && info.entropy2 == carried.entropy2 && info.entropy3 == carried.entropy3
    && info.entropy4 == carried.entropy4 && info.entropy5 == carried.entropy5
    && info.entropy6 == carried.entropy6 && info.entropy7 == carried.entropy7
  guard any != 0, !reused, validBootInfo(info) else { return nil }
  return info
}

/// Soft reboot into the train `manifest` describes, installed and armed in
/// `target`.
///
/// `path` is the decision `installTrain` returned. `carried` is the boot
/// information block this kernel was started with: firmware tables and the
/// framebuffer pass through unchanged. `terminationBudget` is how long
/// applications get to save state.
public func softReboot<
  A: SoftRebootAuthority, S: ProtectedSlotStore, P: SoftRebootPlatform & ~Copyable
>(
  manifest: TrainManifest, path: UpdatePath, target: BootSlot, running: RunningSystem,
  carried: BootInfo, terminationBudget: UInt64, authority: borrowing A, slots: inout S,
  platform: inout P
) -> SoftRebootOutcome {
  guard path == .softReboot, running.softRebootAvailable, target != running.slot,
    manifest.window.contains(running.kernelTrain)
  else { return .aborted(.notEligible) }
  guard terminationBudget != 0 else { return .aborted(.noTerminationBudget) }
  // Nothing is asked of applications unless the slot is armed for this boot.
  guard slotIsArmed(target, &slots) else { return .aborted(.slotNotArmed) }

  // Step 1: applications save state.
  terminateApplications(&platform, budget: terminationBudget)

  // Step 2: load into reserved memory, verify the copy that will run and
  // its kernel image, measure.
  guard let loaded = platform.loadBootSet(slot: target) else {
    return .aborted(.bootSetUnavailable)
  }
  let bootSet = loaded.archive
  let digest = SHA256.hash(bootSet)
  guard UInt64(bootSet.count) == manifest.bootSetSize, digest == manifest.bootSetDigest,
    UInt64(loaded.signature.count) == manifest.bootSetSignatureSize,
    SHA256.hash(loaded.signature) == manifest.bootSetSignatureDigest
  else {
    platform.unloadBootSet()
    return .aborted(.bootSetCorrupt)
  }
  let claims = authority.authenticateBootSet(loaded)
  let error = bootSetError(
    claims != nil, version: claims?.securityVersion ?? 0, floor: authority.securityFloor())
  guard error == 0 else {
    platform.unloadBootSet()
    return .aborted(error == 2 ? .bootSetRollback : .bootSetSignature)
  }
  guard let claims, claims.describe(manifest, slot: target) else {
    platform.unloadBootSet()
    return .aborted(.bootSetMismatch)
  }
  // The kernel image is held to what `tarboot` holds one to before anything
  // is measured or stopped: a refusal leaves the running system as it was.
  let chain = copy authority
  let admitted = platform.admitKernelImage(bootSet: loaded, train: manifest.train) {
    chain.kernelImageSigned(kernel: $0, bootSet: loaded)
  }
  guard admitted else {
    platform.unloadBootSet()
    return .aborted(.kernelImage)
  }
  guard platform.extendPCR12(bootSet: bootSet, digest: digest) else {
    platform.unloadBootSet()
    return .fullRebootRequired(.measurement)
  }

  // The slot's try is consumed as `tarboot` would (§6.5), while storage
  // still answers.
  guard selectProtectedBootSlot(&slots, recoveryRequested: false) == .slot(target) else {
    platform.unloadBootSet()
    return .fullRebootRequired(.slotSelection)
  }

  // Step 3.
  let quiesceStarted = platform.now()
  guard platform.quiesceDevices() else {
    // Nothing else was stopped; the devices that did stop are asked back.
    platform.unloadBootSet()
    return platform.resumeDevices() ? .fullRebootRequired(.quiesce) : .resetRequired(.quiesce)
  }
  platform.stopProcesses()
  platform.maskInterrupts()
  guard platform.parkSecondaryCPUs() else { return undoStop(&platform, after: .parking) }
  guard let handoff = platform.prepareHandoff(bootSet: bootSet, options: claims.kernelOptions)
  else {
    return undoStop(&platform, after: .placement)
  }
  guard handoff.block.count >= 4096,
    bootBlockFits(handoff.blockAddress, capacity: UInt64(handoff.block.count)),
    let info = softRebootBootInfo(
      carried: carried, producer: running.kernelTrain, slot: target,
      bootSetSize: UInt64(bootSet.count), handoff: handoff, debugImage: claims.debugImage)
  else { return undoStop(&platform, after: .bootBlock) }
  for offset in 0..<4096 {
    handoff.block[offset] = bootInfoByte(info, offset: UInt64(offset))
  }
  platform.enterKernel(blockAddress: handoff.blockAddress, quiesceStarted: quiesceStarted)
  return .entered
}

/// Step 3 in reverse, after a failure between the stop and the jump: the
/// other CPUs, interrupts, processes and then devices, which the DeviceKit
/// manager, a process, can only run once it runs itself. Devices are asked
/// even when a process stays stopped, so that as much as can runs.
private func undoStop<P: SoftRebootPlatform & ~Copyable>(
  _ platform: inout P, after failure: SoftRebootFailure
) -> SoftRebootOutcome {
  platform.releaseSecondaryCPUs()
  platform.unmaskInterrupts()
  let processes = platform.resumeProcesses()
  let devices = platform.resumeDevices()
  platform.unloadBootSet()
  return processes && devices ? .fullRebootRequired(failure) : .resetRequired(failure)
}
