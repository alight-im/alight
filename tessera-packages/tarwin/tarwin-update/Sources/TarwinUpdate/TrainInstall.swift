import TarwinBoot

// Tarwin §29.1: installing a train. The update service has downloaded the
// train's manifest, its boot set and the system image delta; this verifies
// all three before anything is changed, applies the delta to a TRFS snapshot
// in the inactive slot and marks that slot to boot next (§6.5).

/// What a boot set's own signed header claims, as the boot-set verifier of
/// §6.3 reports it after checking the signature against the platform keys.
public struct BootSetClaims: Equatable, Sendable {
  public let securityVersion: UInt64
  /// The system image root the boot set authenticates.
  public let systemRoot: Digest256
  /// The slot the boot set's signed configuration names: `tarboot` boots
  /// it from that slot only.
  public let slot: BootSlot
  /// The digest the boot set's archive records for its kernel image, when
  /// the verifier reads the archive's members (`PlatformTrainAuthority` does). A train whose
  /// manifest names another kernel is refused.
  public let kernel: Digest256?
  /// The kernel command options the boot set's authenticated configuration
  /// requests and its signature allows (Appendix A.1 offset 200).
  public let kernelOptions: UInt64
  /// Whether the boot set's authenticated configuration marks a debug image
  /// (Appendix A.1 security state bit 1).
  public let debugImage: Bool

  public init(
    securityVersion: UInt64, systemRoot: Digest256, slot: BootSlot, kernel: Digest256? = nil,
    kernelOptions: UInt64 = 0, debugImage: Bool = false
  ) {
    self.securityVersion = securityVersion
    self.systemRoot = systemRoot
    self.slot = slot
    self.kernel = kernel
    self.kernelOptions = kernelOptions
    self.debugImage = debugImage
  }

  /// Whether these claims are the boot set `manifest` describes, for `slot`.
  public func describe(_ manifest: TrainManifest, slot: BootSlot) -> Bool {
    if let kernel, kernel != manifest.kernelDigest { return false }
    return securityVersion == manifest.securityVersion && systemRoot == manifest.targetRoot
      && self.slot == slot && manifest.slot == slot
  }
}

/// A slot's boot set as it is stored and as `tarboot` reads it (§6.3): the
/// archive and the detached signature over it, two objects side by side.
public struct BootSetObjects {
  public let archive: UnsafeRawBufferPointer
  public let signature: UnsafeRawBufferPointer

  public init(archive: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer) {
    self.archive = archive
    self.signature = signature
  }
}

/// The platform key chain (§25.5) as the update path uses it.
public protocol TrainAuthority {
  /// Whether `signature` is a valid train-key signature over `manifest`.
  func manifestAuthentic(
    _ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool
  /// Verify a boot set's archive against its detached signature; nil when
  /// it does not verify.
  func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims?
  /// The anti-rollback floor: the platform's monotonic counter (§6.5).
  func securityFloor() -> UInt64
}

/// What a slot's system volume holds relative to a delta.
public enum SystemSnapshotStart: Equatable, Sendable {
  /// The volume holds the delta's base and has room: sectors can be appended.
  case append
  /// The volume already holds the delta's target, from an installation that
  /// was interrupted after its snapshot was published.
  case present
  /// The volume holds neither, is damaged, or is too small.
  case unavailable
}

/// A slot's TRFS system volume as the installer uses it: sectors are appended
/// after the published snapshot and become a snapshot only when published.
/// `TrfsSlotVolumes` is the implementation over sector media.
public protocol SystemSnapshotStore {
  /// Compare `slot`'s published snapshot with `extent` and, for `.append`,
  /// start an installation into it.
  mutating func begin(slot: BootSlot, extent: SystemDeltaExtent) -> SystemSnapshotStart
  /// The root of the snapshot `slot`'s volume publishes: what a train is
  /// asked for by (§29.1). Zero for a formatted, empty volume; nil when the
  /// volume has nothing a mount would select.
  mutating func publishedRoot(of slot: BootSlot) -> Digest256?
  /// Store one sector of the installation; nothing published can change.
  mutating func write(sector: UInt64, _ bytes: UnsafeRawBufferPointer) -> Bool
  /// Make the written sectors durable and return the hash of the head record
  /// as the media now holds it.
  mutating func seal() -> Digest256?
  /// Durably make the sealed head the slot's system snapshot.
  mutating func publish() -> Bool
  /// Abandon the installation; the slot keeps the snapshot it had.
  mutating func discard()
}

/// The slot's boot set storage.
public protocol BootSetStore {
  /// Durably replace `slot`'s boot set, archive and signature.
  mutating func write(_ bootSet: BootSetObjects, slot: BootSlot) -> Bool
  /// Read `slot`'s boot set back from storage and hand it to `body`; false
  /// when it cannot be read or `body` returns false.
  mutating func read(slot: BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool
}

public enum TrainInstallRefusal: Equatable, Sendable {
  case manifestMalformed
  case manifestSignature
  /// The train is not newer than the running one.
  case trainNotNewer
  /// The manifest is for the slot the system is running from.
  case wrongSlot
  /// A built-in device's driver uses a Driver API version the train's
  /// twelve-month window excludes (DeviceKit §19.2); this is the driver.
  case driverBlocks(RequiredDriver)
  case bootSetCorrupt
  /// TARWIN-B0001.
  case bootSetSignature
  /// TARWIN-B0002.
  case bootSetRollback
  /// The boot set's signed claims disagree with the manifest.
  case bootSetMismatch
  case deltaCorrupt
  case deltaMalformed
  /// The delta's roots disagree with the manifest.
  case deltaMismatch
  /// Slot state cannot be read; nothing was changed.
  case slotStateUnreadable
  /// A previously installed train is armed and has not booted yet, and it
  /// is to be kept or the running slot is not a confirmed one to fall back
  /// to while it is replaced.
  case updatePending
  /// The snapshot the delta applies to is not retained on this system.
  case baseSnapshotMissing
  /// The train's whole system image would replace the volume the running
  /// system image was activated from without a reboot (§29.2).
  case systemImageInUse
  /// The inactive slot's volume could not be emptied for a whole image. The
  /// slot is out of the boot order.
  case formatFailed
  case deltaApplyFailed
  /// The built snapshot's root is not the one the train signed.
  case snapshotRootMismatch
  case snapshotPublishFailed
  case bootSetWriteFailed
  /// The inactive slot now holds a complete train but could not be armed.
  case slotArmRejected
  /// The arming write may or may not have persisted (§6.5).
  case slotArmUncertain

  /// The boot diagnostic number this refusal reports, or zero.
  public var bootDiagnostic: UInt32 {
    switch self {
    case .bootSetSignature: return 1
    case .bootSetRollback: return 2
    default: return 0
    }
  }
}

public enum TrainInstallResult: Equatable {
  /// `slot` holds the train and boots next; `path` is how to switch to it.
  case installed(slot: BootSlot, path: UpdatePath)
  case refused(TrainInstallRefusal)
}

/// The slot that is not `slot`.
public func otherSlot(_ slot: BootSlot) -> BootSlot { slot == .a ? .b : .a }

/// Check a downloaded train without changing anything. Returns the decoded
/// manifest and validated delta view, or the refusal.
public func verifyTrain<A: TrainAuthority, D: RequiredDriverInventory>(
  manifest manifestBytes: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
  bootSet: BootSetObjects, delta deltaBytes: UnsafeRawBufferPointer,
  running: RunningSystem, authority: borrowing A, drivers: borrowing D
) -> (manifest: TrainManifest?, delta: SystemDelta?, refusal: TrainInstallRefusal?) {
  verifyTrainObjects(
    manifest: manifestBytes, signature: signature, bootSet: bootSet, delta: deltaBytes,
    slot: otherSlot(running.slot), after: running.train, authority: authority, drivers: drivers)
}

/// The checks of a train's objects for installation into `slot`. `after` is
/// the running train an update must be newer than; recovery, which runs no
/// train of the slots, passes nil.
func verifyTrainObjects<A: TrainAuthority, D: RequiredDriverInventory>(
  manifest manifestBytes: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
  bootSet: BootSetObjects, delta deltaBytes: UnsafeRawBufferPointer,
  slot: BootSlot, after: TarwinTrainVersion?, authority: borrowing A, drivers: borrowing D
) -> (manifest: TrainManifest?, delta: SystemDelta?, refusal: TrainInstallRefusal?) {
  // Signature first: no field of an unauthenticated manifest is interpreted.
  guard manifestBytes.count == trainManifestBytes else {
    return (nil, nil, .manifestMalformed)
  }
  guard authority.manifestAuthentic(manifestBytes, signature: signature) else {
    return (nil, nil, .manifestSignature)
  }
  guard let manifest = TrainManifest(decoding: manifestBytes) else {
    return (nil, nil, .manifestMalformed)
  }
  if let after, !after.precedes(manifest.train) { return (nil, nil, .trainNotNewer) }
  guard manifest.slot == slot else { return (nil, nil, .wrongSlot) }
  if let driver = driverBlocking(train: manifest.train, inventory: drivers) {
    return (nil, nil, .driverBlocks(driver))
  }
  guard UInt64(bootSet.archive.count) == manifest.bootSetSize,
    SHA256.hash(bootSet.archive) == manifest.bootSetDigest,
    UInt64(bootSet.signature.count) == manifest.bootSetSignatureSize,
    SHA256.hash(bootSet.signature) == manifest.bootSetSignatureDigest
  else { return (nil, nil, .bootSetCorrupt) }
  let claims = authority.authenticateBootSet(bootSet)
  switch bootSetError(
    claims != nil, version: claims?.securityVersion ?? 0, floor: authority.securityFloor())
  {
  case 0: break
  case 2: return (nil, nil, .bootSetRollback)
  default: return (nil, nil, .bootSetSignature)
  }
  guard let claims, claims.describe(manifest, slot: manifest.slot)
  else { return (nil, nil, .bootSetMismatch) }
  guard UInt64(deltaBytes.count) == manifest.deltaSize,
    SHA256.hash(deltaBytes) == manifest.deltaDigest
  else { return (nil, nil, .deltaCorrupt) }
  guard let delta = SystemDelta(deltaBytes) else { return (nil, nil, .deltaMalformed) }
  guard delta.baseRoot == manifest.baseRoot, delta.targetRoot == manifest.targetRoot
  else { return (nil, nil, .deltaMismatch) }
  return (manifest, delta, nil)
}

/// What an installation does with a train that is installed in the inactive
/// slot and has not booted.
public enum PendingTrainPolicy: Equatable, Sendable {
  /// Refuse the new train (`updatePending`) and change nothing.
  case keep
  /// Replace it with the new train.
  case supersede
}

/// Install a downloaded train into the slot the system is not running from.
///
/// Every check of the manifest, boot set and delta completes before the
/// inactive slot is touched. The slot is armed only after its snapshot is
/// published with the signed root and its boot set reads back intact, so an
/// interruption at any point leaves the running slot bootable and selected.
///
/// A train may arrive while an earlier one is installed in that slot and has
/// not booted: the system activated it without a reboot (§29.2), or its
/// reboot has not happened yet. With `pending` as `.supersede`, which is what
/// the update service asks for, the new train replaces it when the running
/// slot is confirmed and the slot's volume holds the snapshot the delta
/// builds on. The slot is first taken out of the boot order, so that no
/// instant has the next boot pointing at a slot that is being rewritten, and
/// armed again when it holds the new train whole. If nothing of the slot was
/// changed when the installation fails, its earlier arming is put back.
///
/// A train that comes with its whole system image (§29.1: no delta from the
/// snapshot the slot holds is published) does not build on what the slot
/// holds. Unless the slot's volume already publishes the train's snapshot,
/// the slot is taken out of the boot order, its volume is formatted and the
/// image is written to it; an interruption then leaves a slot `tarboot`
/// does not select, and repeating the installation completes it. The volume
/// of a system image that was activated without a reboot is never replaced
/// this way, because processes run from it.
public func installTrain<
  A: TrainAuthority, D: RequiredDriverInventory, S: SystemVolumeFormatter, B: BootSetStore,
  P: ProtectedSlotStore
>(
  manifest manifestBytes: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
  bootSet: BootSetObjects, delta deltaBytes: UnsafeRawBufferPointer,
  running: RunningSystem, authority: borrowing A, drivers: borrowing D,
  snapshots: inout S, bootSets: inout B, slots: inout P,
  pending: PendingTrainPolicy = .keep
) -> TrainInstallResult {
  let verified = verifyTrain(
    manifest: manifestBytes, signature: signature, bootSet: bootSet, delta: deltaBytes,
    running: running, authority: authority, drivers: drivers)
  guard let manifest = verified.manifest, let delta = verified.delta else {
    return .refused(verified.refusal ?? .manifestMalformed)
  }
  guard let configuration = slots.read() else { return .refused(.slotStateUnreadable) }
  let target = otherSlot(running.slot)
  let superseding = configuration.active != running.slot.rawValue
  if superseding {
    // Only a confirmed running slot is a fallback worth returning to.
    let fallback = running.slot == .a ? configuration.a : configuration.b
    guard pending == .supersede, configuration.active == target.rawValue,
      fallback.confirmed, fallback.tries <= 3
    else { return .refused(.updatePending) }
  }

  var start = snapshots.begin(slot: target, extent: delta.extent)
  // A whole image replaces whatever the slot's volume holds.
  let replacing =
    start == .unavailable && delta.baseRoot.isZero && delta.extent.baseTail == 2
  if start == .unavailable && !replacing { return .refused(.baseSnapshotMissing) }
  if replacing && running.imageSlot == target {
    snapshots.discard()
    return .refused(.systemImageInUse)
  }
  if superseding || replacing {
    var withdrawn = configuration
    withdrawn.active = running.slot.rawValue
    switch target {
    case .a: withdrawn.a = SlotState(tries: 0, confirmed: false)
    case .b: withdrawn.b = SlotState(tries: 0, confirmed: false)
    }
    _ = slots.write(withdrawn)
    guard slots.read() == withdrawn else {
      snapshots.discard()
      return .refused(.slotArmUncertain)
    }
  }
  if replacing {
    guard snapshots.format(slot: target) else { return .refused(.formatFailed) }
    start = snapshots.begin(slot: target, extent: delta.extent)
    guard start == .append else { return .refused(.baseSnapshotMissing) }
  }
  if start == .append {
    var refusal: TrainInstallRefusal?
    if !delta.forEachSector({ snapshots.write(sector: $0, $1) }) {
      refusal = .deltaApplyFailed
    } else if let root = snapshots.seal() {
      if root != manifest.targetRoot { refusal = .snapshotRootMismatch }
    } else {
      refusal = .snapshotRootMismatch
    }
    if let refusal {
      snapshots.discard()
      // Nothing is published and the boot set is untouched: the slot still
      // holds the superseded train whole, so it boots next as before.
      // A formatted volume holds no train: the slot stays out of the order.
      if superseding && !replacing { _ = slots.write(configuration) }
      return .refused(refusal)
    }
    guard snapshots.publish() else {
      snapshots.discard()
      return .refused(.snapshotPublishFailed)
    }
  }
  let archiveSize = bootSet.archive.count
  let signatureSize = bootSet.signature.count
  guard bootSets.write(bootSet, slot: target),
    bootSets.read(
      slot: target,
      {
        $0.archive.count == archiveSize && SHA256.hash($0.archive) == manifest.bootSetDigest
          && $0.signature.count == signatureSize
          && SHA256.hash($0.signature) == manifest.bootSetSignatureDigest
      })
  else { return .refused(.bootSetWriteFailed) }

  guard
    let update = VerifiedInactiveSlotUpdate(slot: target, bootSetAndSystemSnapshotVerified: true)
  else { return .refused(.slotArmRejected) }
  switch armProtectedSlotUpdate(&slots, update: update) {
  case .armed:
    return .installed(slot: target, path: updatePath(manifest: manifest, running: running))
  case .rejected:
    return .refused(.slotArmRejected)
  case .persistenceUncertain:
    return .refused(.slotArmUncertain)
  }
}
