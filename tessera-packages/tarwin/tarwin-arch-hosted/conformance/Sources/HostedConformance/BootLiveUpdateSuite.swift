import TarwinArchHostedBoot
import TarwinArchHostedMachine
import Tarboot
import TarwinBoot
import TarwinUpdate

// `boot.live-update`: Tarwin §29.2 over a hosted virtual CPU. The path
// selection, snapshot table, measured-mount sequencing, service restart and
// failure disposition are the production tarwin-update code. The hosted part
// supplies the machine's real TPM model, a small snapshot volume and the
// service/process owners whose bindings the kernel table must account for.

private func hostedLiveUpdateDigest(_ seed: UInt64) -> Digest256 {
  Digest256(
    w0: seed &* 0x9e37_79b9_7f4a_7c15 &+ 1,
    w1: seed &* 0xc2b2_ae3d_27d4_eb4f &+ 0x100,
    w2: seed &* 0x1656_67b1_9e37_79f9 &+ 0x1_0000,
    w3: seed &* 0xd6e8_feb8_6659_fd93 &+ 0x1_0000_0000)
}

private func hostedLiveUpdateManifest(
  targetRoot: Digest256, kernelDigest: Digest256, systemCallTable: Digest256
) -> TrainManifest? {
  guard let oldTrain = TarwinTrainVersion(year: 26, month: 11, week: 1),
    let newTrain = TarwinTrainVersion(year: 26, month: 11, week: 2)
  else { return nil }
  let history = [oldTrain, newTrain]
  guard let window = history.withUnsafeBufferPointer({ TrainWindow(history: $0) }) else {
    return nil
  }
  return TrainManifest(
    window: window, slot: .b, kernelChanged: false, firmwareChanged: false,
    tarbootChanged: false, securityVersion: 7, bootSetSize: 128,
    bootSetDigest: hostedLiveUpdateDigest(0xb007),
    bootSetSignatureSize: 32,
    bootSetSignatureDigest: hostedLiveUpdateDigest(0x516),
    kernelDigest: kernelDigest, systemCallTable: systemCallTable,
    baseRoot: hostedLiveUpdateDigest(0xba5e), targetRoot: targetRoot,
    deltaSize: UInt64(systemDeltaHeaderBytes),
    deltaDigest: hostedLiveUpdateDigest(0xde17a))
}

/// The service manager and snapshot volume as live activation uses them.
/// Measurement itself is not modelled: `mountMeasured` runs tarwin-update's
/// `UpdateMeasurements` against the hosted machine's TPM before mounting.
private final class HostedLiveActivationPlatform: LiveActivationPlatform {
  var measurements: UpdateMeasurements<TPMFIFO<HostedTPMWindow>>
  var published: [Digest256]
  var misreported: [Digest256] = []
  var mounted: [Digest256] = []
  var unmounted: [Digest256] = []
  var retired: [Digest256] = []
  var serviceBindings: [SnapshotBinding]
  var mountAttempts = 0
  var restartAttempts = 0
  var successfulRestarts = 0
  var failNextRestart = false

  init(
    measurements: UpdateMeasurements<TPMFIFO<HostedTPMWindow>>, published: [Digest256],
    serviceBindings: [SnapshotBinding]
  ) {
    self.measurements = measurements
    self.published = published
    self.serviceBindings = serviceBindings
  }

  func mountMeasured(_ root: Digest256) -> SnapshotMount {
    mountAttempts += 1
    guard published.contains(root) else { return .absent }
    var observed = root
    if misreported.contains(root) { observed.w0 ^= 1 }
    guard measurements.measureSystemRoot(expected: root, observed: observed) else {
      return .failed
    }
    mounted.append(root)
    return .mounted
  }

  func unmountSnapshot(_ root: Digest256) {
    unmounted.append(root)
  }

  func restartServices(_ snapshots: inout LiveSnapshots) -> Bool {
    restartAttempts += 1
    if failNextRestart {
      failNextRestart = false
      return false
    }
    for binding in serviceBindings {
      if case .retired(let root) = snapshots.releaseProcess(binding) {
        retireSnapshot(root)
      }
    }
    serviceBindings = [snapshots.bindNewProcess(), snapshots.bindNewProcess()]
    successfulRestarts += 1
    return true
  }

  func retireSnapshot(_ root: Digest256) {
    retired.append(root)
  }
}

private struct HostedLiveUpdateChecks {
  private(set) var failures: [String] = []
  var failureCount: Int { failures.count }

  mutating func expect(_ condition: Bool, _ failure: String) {
    if !condition { failures.append(failure) }
  }
}

private func hostedLiveUpdateEvidence(
  _ behavior: String, failuresBefore: Int, checks: HostedLiveUpdateChecks,
  rows: inout [String], failures: inout [String]
) {
  let passed = checks.failureCount == failuresBefore
  rows.append("boot-live-update\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
  if !passed { failures.append(behavior) }
}

/// A table whose sixteen entries are all live and whose current snapshot has
/// a running process. Activation of a seventeenth root must be refused
/// before any measurement or mount.
private func hostedFullLiveSnapshots() -> LiveSnapshots {
  var snapshots = LiveSnapshots(bootRoot: hostedLiveUpdateDigest(0xf000))
  _ = snapshots.bindNewProcess()
  for index in 1..<LiveSnapshots.capacity {
    _ = snapshots.activate(hostedLiveUpdateDigest(0xf000 + UInt64(index)))
    _ = snapshots.bindNewProcess()
  }
  return snapshots
}

private func hostedLiveUpdatePCR11Matches(
  log: UnsafeRawBufferPointer, initialPCR: InlineArray<32, UInt8>, tpm: HostedTPM
) -> Bool {
  guard let replayed = replayMeasuredPCR(log, index: 11, initial: initialPCR) else {
    return false
  }
  var scratchBytes = [UInt8](repeating: 0, count: 4096)
  return scratchBytes.withUnsafeMutableBytes { scratch in
    let window = HostedTPMWindow(tpm)
    guard var port = TPMFIFO(registers: window, scratch: scratch, pollLimit: 4096) else {
      return false
    }
    return matchesBootPCR(&port, index: 11, expected: replayed)
  }
}

private func runHostedBootLiveUpdate(
  _ machine: HostedMachine
) -> (outcome: HostedCaseOutcome?, failure: String?) {
  var checks = HostedLiveUpdateChecks()
  var rows: [String] = []
  var failedBehaviors: [String] = []
  var scratchBytes = [UInt8](repeating: 0, count: 4096)

  return scratchBytes.withUnsafeMutableBytes { scratch in
    let log = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 8)
    defer { log.deallocate() }
    let window = HostedTPMWindow(machine.resetDomain.rootOfTrust)
    guard var port = TPMFIFO(registers: window, scratch: scratch, pollLimit: 4096),
      startSoCTPM(&port),
      let initialLog = beginSoCEventLog(log)
    else {
      return (nil, "the hosted TPM or its production event log refused initialization")
    }

    let initialPCR = InlineArray<32, UInt8>(repeating: 0)
    let kernelDigest = hostedLiveUpdateDigest(0xce1)
    let tableDigest = hostedLiveUpdateDigest(0x7ab1e)
    let bootRoot = hostedLiveUpdateDigest(0xb007)
    let newRoot = hostedLiveUpdateDigest(0x9e)
    guard let manifest = hostedLiveUpdateManifest(
      targetRoot: newRoot, kernelDigest: kernelDigest, systemCallTable: tableDigest)
    else {
      return (nil, "the live-update train manifest fixture is inconsistent")
    }

    let measurements = UpdateMeasurements(
      port: port, log: log, used: initialLog.used,
      initialSystemPCR: initialPCR, initialSoftRebootPCR: initialPCR)
    var snapshots = LiveSnapshots(bootRoot: bootRoot)
    let application = snapshots.bindNewProcess()
    let serviceBindings = [snapshots.bindNewProcess(), snapshots.bindNewProcess()]
    var platform = HostedLiveActivationPlatform(
      measurements: measurements, published: [newRoot], serviceBindings: serviceBindings)
    let initialLogUsed = initialLog.used
    func pcrsMatch() -> Bool {
      hostedLiveUpdatePCR11Matches(
        log: UnsafeRawBufferPointer(
          start: log.baseAddress, count: Int(platform.measurements.logUsed)),
        initialPCR: initialPCR, tpm: machine.resetDomain.rootOfTrust)
    }

    // Path selection is part of the live-update behavior: the same kernel
    // and system-call table activate live; a kernel change soft-reboots when
    // the train window admits it, while firmware or tarboot always reboot.
    var before = checks.failureCount
    var running = RunningSystem(
      train: manifest.window.previous ?? manifest.train, slot: .a,
      kernelDigest: kernelDigest, systemCallTable: tableDigest, softRebootAvailable: true)
    checks.expect(
      updatePath(manifest: manifest, running: running) == .liveActivation,
      "an unchanged kernel and table selects live activation")
    var kernelTrain = manifest
    kernelTrain.kernelChanged = true
    checks.expect(
      updatePath(manifest: kernelTrain, running: running) == .softReboot,
      "a changed kernel in the train window selects soft reboot")
    var firmwareTrain = manifest
    firmwareTrain.firmwareChanged = true
    checks.expect(
      updatePath(manifest: firmwareTrain, running: running) == .fullReboot,
      "a firmware change always selects a firmware reboot")
    var snapshotsForPath = LiveSnapshots(bootRoot: bootRoot)
    let mountsBeforeIneligible = platform.mountAttempts
    checks.expect(
      activateSystemSnapshot(
        manifest: manifest, path: .softReboot, snapshots: &snapshotsForPath,
        platform: &platform) == .notEligible,
      "a reboot path is never activated live")
    checks.expect(
      platform.mountAttempts == mountsBeforeIneligible
        && platform.measurements.logUsed == initialLogUsed,
      "an ineligible path neither measures nor mounts")
    hostedLiveUpdateEvidence(
      "path-selection", failuresBefore: before, checks: checks,
      rows: &rows, failures: &failedBehaviors)

    // A snapshot the volume does not publish is refused before measurement.
    before = checks.failureCount
    let absentRoot = hostedLiveUpdateDigest(0xab5e47)
    guard let absentManifest = hostedLiveUpdateManifest(
      targetRoot: absentRoot, kernelDigest: kernelDigest, systemCallTable: tableDigest)
    else { return (nil, "the absent-snapshot manifest fixture is inconsistent") }
    var absentSnapshots = LiveSnapshots(bootRoot: bootRoot)
    let absentLogUsed = platform.measurements.logUsed
    checks.expect(
      activateSystemSnapshot(
        manifest: absentManifest, path: .liveActivation, snapshots: &absentSnapshots,
        platform: &platform) == .refused,
      "an unpublished snapshot is refused")
    checks.expect(
      platform.mounted.isEmpty && platform.measurements.logUsed == absentLogUsed,
      "an absent snapshot is not measured or mounted")
    hostedLiveUpdateEvidence(
      "absent-snapshot-refusal", failuresBefore: before, checks: checks,
      rows: &rows, failures: &failedBehaviors)

    // The successful activation: PCR 11 is extended through the hosted TPM,
    // services restart on the new snapshot, new processes bind it, the
    // application already running stays on the old one, and the old snapshot
    // is retired exactly when that last use exits.
    before = checks.failureCount
    let activationLogUsed = platform.measurements.logUsed
    let activated = activateSystemSnapshot(
      manifest: manifest, path: .liveActivation, snapshots: &snapshots, platform: &platform)
    checks.expect(activated == .activated, "the eligible snapshot activates")
    checks.expect(
      platform.mountAttempts == 2 && platform.successfulRestarts == 1
        && platform.mounted == [newRoot],
      "the snapshot was measured, mounted and services restarted exactly once")
    checks.expect(
      platform.measurements.logUsed > activationLogUsed && pcrsMatch(),
      "PCR 11 and the event log describe the mounted snapshot exactly")
    checks.expect(
      snapshots.currentRoot == newRoot && snapshots.root(of: application) == bootRoot,
      "new work uses the new snapshot while the running application remains on the old one")
    checks.expect(
      platform.serviceBindings.allSatisfy { snapshots.isCurrent($0) },
      "restarted services are bound to the current snapshot")
    let postActivationProcess = snapshots.bindNewProcess()
    checks.expect(
      snapshots.isCurrent(postActivationProcess)
        && snapshots.root(of: postActivationProcess) == newRoot,
      "a process started after activation runs from the new snapshot")
    let release = snapshots.releaseProcess(application)
    if case .retired(let root) = release { platform.retireSnapshot(root) }
    checks.expect(
      release == .retired(bootRoot) && platform.retired == [bootRoot]
        && snapshots.root(of: application) == nil
        && snapshots.releaseProcess(application) == .invalid,
      "the last application exit retires the superseded snapshot exactly once")
    let mountsBeforeReactivation = platform.mountAttempts
    checks.expect(
      activateSystemSnapshot(
        manifest: manifest, path: .liveActivation, snapshots: &snapshots,
        platform: &platform) == .activated
        && platform.mountAttempts == mountsBeforeReactivation,
      "activating the already current snapshot is a no-op rather than another mount")
    running.activated(manifest)
    checks.expect(
      running.train == manifest.train && running.imageSlot == .b
        && running.kernelTrain != manifest.train,
      "the running-train record advances while the kernel producer stays the old kernel")
    hostedLiveUpdateEvidence(
      "measured-activation-and-retirement", failuresBefore: before, checks: checks,
      rows: &rows, failures: &failedBehaviors)

    // A full snapshot table is found before anything is measured or mounted.
    before = checks.failureCount
    let capacityRoot = hostedLiveUpdateDigest(0xca9a)
    guard let capacityManifest = hostedLiveUpdateManifest(
      targetRoot: capacityRoot, kernelDigest: kernelDigest, systemCallTable: tableDigest)
    else { return (nil, "the capacity manifest fixture is inconsistent") }
    platform.published.append(capacityRoot)
    var fullSnapshots = hostedFullLiveSnapshots()
    let capacityMounts = platform.mountAttempts
    let capacityLogUsed = platform.measurements.logUsed
    checks.expect(
      activateSystemSnapshot(
        manifest: capacityManifest, path: .liveActivation, snapshots: &fullSnapshots,
        platform: &platform) == .refused,
      "a seventeenth live snapshot is refused")
    checks.expect(
      platform.mountAttempts == capacityMounts
        && platform.measurements.logUsed == capacityLogUsed,
      "the capacity refusal happens before measurement")
    hostedLiveUpdateEvidence(
      "snapshot-capacity-refusal", failuresBefore: before, checks: checks,
      rows: &rows, failures: &failedBehaviors)

    // Once the measurement may have committed and the table has switched, a
    // service restart failure is fail-closed: the running system must reboot
    // into the armed slot rather than continue in an unknown composition.
    before = checks.failureCount
    let restartRoot = hostedLiveUpdateDigest(0xfa17)
    guard let restartManifest = hostedLiveUpdateManifest(
      targetRoot: restartRoot, kernelDigest: kernelDigest, systemCallTable: tableDigest)
    else { return (nil, "the restart-failure manifest fixture is inconsistent") }
    platform.published.append(restartRoot)
    platform.failNextRestart = true
    var restartSnapshots = LiveSnapshots(bootRoot: bootRoot)
    let restartLogUsed = platform.measurements.logUsed
    checks.expect(
      activateSystemSnapshot(
        manifest: restartManifest, path: .liveActivation, snapshots: &restartSnapshots,
        platform: &platform) == .rebootRequired,
      "a service-restart failure after measurement requires reboot")
    checks.expect(
      restartSnapshots.currentRoot == restartRoot
        && platform.measurements.logUsed > restartLogUsed && pcrsMatch(),
      "the measurement and snapshot transition that precede the failure are exact")
    hostedLiveUpdateEvidence(
      "restart-failure-reboot-required", failuresBefore: before, checks: checks,
      rows: &rows, failures: &failedBehaviors)

    // A volume that reports a root other than the signed one is never
    // mounted. The measurement state stops fail-closed; no event or PCR
    // extension is published for the mismatched root.
    before = checks.failureCount
    let mismatchRoot = hostedLiveUpdateDigest(0x5a17)
    guard let mismatchManifest = hostedLiveUpdateManifest(
      targetRoot: mismatchRoot, kernelDigest: kernelDigest, systemCallTable: tableDigest)
    else { return (nil, "the mismatched-root manifest fixture is inconsistent") }
    platform.published.append(mismatchRoot)
    platform.misreported.append(mismatchRoot)
    var mismatchSnapshots = LiveSnapshots(bootRoot: bootRoot)
    let mismatchLogUsed = platform.measurements.logUsed
    checks.expect(
      activateSystemSnapshot(
        manifest: mismatchManifest, path: .liveActivation, snapshots: &mismatchSnapshots,
        platform: &platform) == .rebootRequired,
      "a mismatched measured root is fail-closed")
    checks.expect(
      mismatchSnapshots.currentRoot == bootRoot && !platform.mounted.contains(mismatchRoot)
        && platform.measurements.logUsed == mismatchLogUsed
        && platform.measurements.stopped && pcrsMatch(),
      "the mismatched root is neither mounted nor published as a measurement")
    hostedLiveUpdateEvidence(
      "mismatched-root-refusal", failuresBefore: before, checks: checks,
      rows: &rows, failures: &failedBehaviors)

    let passed = failedBehaviors.isEmpty
    rows.append(
      "boot-update-behavior\tlive-update\t\(passed ? "completed-passed" : "completed-failed")")
    return (HostedCaseOutcome(
      status: passed ? .pass : .fail,
      summary: passed
        ? "live update measured, activated, restarted and retired snapshots exactly"
        : failedBehaviors.joined(separator: ","),
      rows: rows), nil)
  }
}

/// The acceptance-keyed hosted live-update case.
func makeBootLiveUpdateCase() -> HostedCase {
  HostedCase(
    key: "boot.live-update", suite: HostedSuiteName.bootUpdate,
    title: "measured live system activation, service restart and snapshot retirement",
    cpuCount: 1
  ) { context in
    guard let result = context.onCPU(0, { runHostedBootLiveUpdate(context.machine) }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    if let failure = result.failure {
      return .notVerified(failure)
    }
    guard var outcome = result.outcome else {
      return .notVerified("the live-update case produced no outcome")
    }
    if context.machine.frameFaultCount != 0 {
      outcome = HostedCaseOutcome(
        status: .fail,
        summary: "machine-frame-faults:\(context.machine.frameFaultCount)",
        rows: outcome.rows)
    }
    return outcome
  }
}
