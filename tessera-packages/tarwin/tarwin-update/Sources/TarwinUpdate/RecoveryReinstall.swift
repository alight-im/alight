import TarwinBoot

// Tarwin §6.5 rule 4 and §30.3: "The recovery boot set … can repair or
// reinstall both slots." This is the work of reinstalling one slot from a
// kernel started from the recovery boot set: the train's objects for that
// slot (§29.1) are verified, the slot's system volume is formatted and
// receives the whole system image, its boot set is written, and the slot is
// made the one to boot. Whether recovery may do so at all (the session, the
// user's confirmation) is decided by its caller.

/// A slot system volume that can be emptied, for an installation that does
/// not build on what the slot holds.
public protocol SystemVolumeFormatter: SystemSnapshotStore {
  /// Durably make `slot`'s volume a formatted, empty volume.
  mutating func format(slot: BootSlot) -> Bool
}

/// A slot system volume whose sectors can be compared with an image, for a
/// repair that rewrites only a volume that differs from it.
public protocol SystemVolumeInspector: SystemVolumeFormatter {
  /// Whether `sector` of `slot`'s volume reads back as exactly `bytes`.
  mutating func holds(slot: BootSlot, sector: UInt64, _ bytes: UnsafeRawBufferPointer) -> Bool
}

/// The slot field of a boot information block (Appendix A.1, offset 176)
/// when the kernel was started from the recovery boot set.
public var bootInfoRecoverySlot: UInt8 { 2 }

public enum SlotReinstallRefusal: Equatable, Sendable {
  /// The kernel was not started from the recovery boot set: a slot that may
  /// be running is never formatted.
  case notRecovery
  /// The train's objects were refused as an update's would be.
  case train(TrainInstallRefusal)
  /// The system image is a delta from another image, not a whole image.
  case notAWholeImage
  /// Protected slot state could not be read, or the write that takes the
  /// slot out of the boot order did not read back. Nothing else was written.
  case slotStateUncertain
  case formatFailed
  /// The train's download has not completed.
  case downloadIncomplete
}

public enum SlotReinstallResult: Equatable, Sendable {
  /// `slot` holds the train whole, has a full set of tries and boots next.
  case reinstalled(slot: BootSlot)
  case refused(SlotReinstallRefusal)
}

/// Reinstall `slot` with a train, from recovery.
///
/// `bootedSlot` is the slot field of this kernel's boot information block.
/// `manifest` is the train's manifest for `slot` and `image` its system image
/// as a delta from a formatted, empty volume. Every check completes before
/// anything is written. The slot is then taken out of the boot order (no
/// tries, not confirmed, not the active slot) before its volume is touched,
/// so a reinstallation that is interrupted leaves a slot `tarboot` does not
/// select rather than one it boots half-written; the other slot's state is
/// preserved. The slot is armed only after its snapshot is published with the
/// signed root and its boot set reads back intact. Repeating an interrupted
/// reinstallation completes it.
public func reinstallSlot<
  A: TrainAuthority, D: RequiredDriverInventory, S: SystemVolumeFormatter, B: BootSetStore,
  P: ProtectedSlotStore
>(
  slot: BootSlot, bootedSlot: UInt8,
  manifest manifestBytes: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
  bootSet: BootSetObjects, image: UnsafeRawBufferPointer,
  authority: borrowing A, drivers: borrowing D,
  snapshots: inout S, bootSets: inout B, slots: inout P
) -> SlotReinstallResult {
  var rewrote = SlotRepairWork()
  let refusal = restoreSlot(
    slot: slot, bootedSlot: bootedSlot, manifest: manifestBytes, signature: signature,
    bootSet: bootSet, image: image, authority: authority, drivers: drivers,
    snapshots: &snapshots, bootSets: &bootSets, slots: &slots, rewrote: &rewrote,
    keepBootSet: false, volumeIntact: { _, _, _ in false })
  if let refusal { return .refused(refusal) }
  return .reinstalled(slot: slot)
}

/// What a repair had to write to the slot.
public struct SlotRepairWork: Equatable, Sendable {
  /// The volume was formatted and the whole system image written.
  public var systemImage = false
  /// The boot set's archive and signature were written.
  public var bootSet = false
  public init() {}
}

public enum SlotRepairResult: Equatable, Sendable {
  /// `slot` holds the train whole, has a full set of tries and boots next.
  case repaired(slot: BootSlot, rewrote: SlotRepairWork)
  case refused(SlotReinstallRefusal)
}

/// Repair `slot` so that it holds a train, from recovery.
///
/// The inputs and checks are `reinstallSlot`'s. The difference is what is
/// written: a system volume that publishes the image's snapshot and whose
/// every sector reads back as the image's is left alone, and so is a boot set
/// that reads back with the digests the manifest signs. Whatever does not is
/// replaced as a reinstallation replaces it, the volume by formatting it and
/// writing the whole image. The slot is taken out of the boot order before
/// anything is compared or written and armed with a full set of tries at the
/// end, so a slot that only ran out of tries is restored by the comparison
/// alone.
public func repairSlot<
  A: TrainAuthority, D: RequiredDriverInventory, S: SystemVolumeInspector, B: BootSetStore,
  P: ProtectedSlotStore
>(
  slot: BootSlot, bootedSlot: UInt8,
  manifest manifestBytes: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
  bootSet: BootSetObjects, image: UnsafeRawBufferPointer,
  authority: borrowing A, drivers: borrowing D,
  snapshots: inout S, bootSets: inout B, slots: inout P
) -> SlotRepairResult {
  var rewrote = SlotRepairWork()
  let refusal = restoreSlot(
    slot: slot, bootedSlot: bootedSlot, manifest: manifestBytes, signature: signature,
    bootSet: bootSet, image: image, authority: authority, drivers: drivers,
    snapshots: &snapshots, bootSets: &bootSets, slots: &slots, rewrote: &rewrote,
    keepBootSet: true,
    volumeIntact: { store, slot, delta in
      // The anchor names this image, and no sector under it has changed.
      let start = store.begin(slot: slot, extent: delta.extent)
      store.discard()
      guard start == .present else { return false }
      return delta.forEachSector { store.holds(slot: slot, sector: $0, $1) }
    })
  if let refusal { return .refused(refusal) }
  return .repaired(slot: slot, rewrote: rewrote)
}

/// Reinstall or repair `slot` from a completed download of the train
/// published for it (`TrainDownload.advance(…restoring:)`): the composition
/// of §30.3 for one slot. Recovery does this for each of the two slots with
/// that slot's train. `repair` keeps what the slot already holds of the
/// train (`repairSlot`); otherwise everything is written (`reinstallSlot`).
public func restoreSlot<
  A: TrainAuthority, D: RequiredDriverInventory, S: SystemVolumeInspector, B: BootSetStore,
  P: ProtectedSlotStore
>(
  slot: BootSlot, bootedSlot: UInt8, from download: borrowing TrainDownload, repair: Bool,
  authority: borrowing A, drivers: borrowing D,
  snapshots: inout S, bootSets: inout B, slots: inout P
) -> SlotRepairResult {
  guard bootedSlot == bootInfoRecoverySlot else { return .refused(.notRecovery) }
  guard download.isComplete else { return .refused(.downloadIncomplete) }
  let objects = BootSetObjects(
    archive: download.staged(.bootSet), signature: download.staged(.bootSetSignature))
  if repair {
    return repairSlot(
      slot: slot, bootedSlot: bootedSlot, manifest: download.staged(.manifest),
      signature: download.staged(.signature), bootSet: objects, image: download.staged(.delta),
      authority: authority, drivers: drivers, snapshots: &snapshots, bootSets: &bootSets,
      slots: &slots)
  }
  switch reinstallSlot(
    slot: slot, bootedSlot: bootedSlot, manifest: download.staged(.manifest),
    signature: download.staged(.signature), bootSet: objects, image: download.staged(.delta),
    authority: authority, drivers: drivers, snapshots: &snapshots, bootSets: &bootSets,
    slots: &slots)
  {
  case .reinstalled(let slot):
    var all = SlotRepairWork()
    all.systemImage = true
    all.bootSet = true
    return .repaired(slot: slot, rewrote: all)
  case .refused(let refusal): return .refused(refusal)
  }
}

/// The work shared by reinstallation and repair; nil when the slot holds the
/// train and is armed.
func restoreSlot<
  A: TrainAuthority, D: RequiredDriverInventory, S: SystemVolumeFormatter, B: BootSetStore,
  P: ProtectedSlotStore
>(
  slot: BootSlot, bootedSlot: UInt8,
  manifest manifestBytes: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
  bootSet: BootSetObjects, image: UnsafeRawBufferPointer,
  authority: borrowing A, drivers: borrowing D,
  snapshots: inout S, bootSets: inout B, slots: inout P, rewrote: inout SlotRepairWork,
  keepBootSet: Bool, volumeIntact: (inout S, BootSlot, SystemDelta) -> Bool
) -> SlotReinstallRefusal? {
  guard bootedSlot == bootInfoRecoverySlot else { return .notRecovery }
  let verified = verifyTrainObjects(
    manifest: manifestBytes, signature: signature, bootSet: bootSet, delta: image,
    slot: slot, after: nil, authority: authority, drivers: drivers)
  guard let manifest = verified.manifest, let delta = verified.delta else {
    return .train(verified.refusal ?? .manifestMalformed)
  }
  guard delta.baseRoot.isZero, delta.extent.baseTail == 2 else { return .notAWholeImage }

  // Out of the boot order first.
  guard var configuration = slots.read(), configuration.active <= 1 else {
    return .slotStateUncertain
  }
  let other = otherSlot(slot)
  switch slot {
  case .a: configuration.a = SlotState(tries: 0, confirmed: false)
  case .b: configuration.b = SlotState(tries: 0, confirmed: false)
  }
  configuration.active = other.rawValue
  _ = slots.write(configuration)
  guard slots.read() == configuration else { return .slotStateUncertain }

  // Whatever the slot holds, the image does not build on it: a volume whose
  // anchor already names this image is rewritten too, because its sectors
  // are what a reinstallation is asked to put right.
  if !volumeIntact(&snapshots, slot, delta) {
    rewrote.systemImage = true
    guard snapshots.format(slot: slot) else { return .formatFailed }
    guard snapshots.begin(slot: slot, extent: delta.extent) == .append else {
      return .train(.baseSnapshotMissing)
    }
    guard delta.forEachSector({ snapshots.write(sector: $0, $1) }) else {
      snapshots.discard()
      return .train(.deltaApplyFailed)
    }
    guard let root = snapshots.seal(), root == manifest.targetRoot else {
      snapshots.discard()
      return .train(.snapshotRootMismatch)
    }
    guard snapshots.publish() else {
      snapshots.discard()
      return .train(.snapshotPublishFailed)
    }
  }
  let archiveSize = bootSet.archive.count
  let signatureSize = bootSet.signature.count
  func stored(_ found: BootSetObjects) -> Bool {
    found.archive.count == archiveSize && SHA256.hash(found.archive) == manifest.bootSetDigest
      && found.signature.count == signatureSize
      && SHA256.hash(found.signature) == manifest.bootSetSignatureDigest
  }
  // A reinstallation writes the boot set whatever the slot holds.
  if !keepBootSet || !bootSets.read(slot: slot, stored) {
    rewrote.bootSet = true
    guard bootSets.write(bootSet, slot: slot), bootSets.read(slot: slot, stored) else {
      return .train(.bootSetWriteFailed)
    }
  }

  guard
    let update = VerifiedInactiveSlotUpdate(slot: slot, bootSetAndSystemSnapshotVerified: true)
  else { return .train(.slotArmRejected) }
  switch armProtectedSlotUpdate(&slots, update: update) {
  case .armed: return nil
  case .rejected: return .train(.slotArmRejected)
  case .persistenceUncertain: return .train(.slotArmUncertain)
  }
}
