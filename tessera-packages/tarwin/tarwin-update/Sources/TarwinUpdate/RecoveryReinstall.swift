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
  guard bootedSlot == bootInfoRecoverySlot else { return .refused(.notRecovery) }
  let verified = verifyTrainObjects(
    manifest: manifestBytes, signature: signature, bootSet: bootSet, delta: image,
    slot: slot, after: nil, authority: authority, drivers: drivers)
  guard let manifest = verified.manifest, let delta = verified.delta else {
    return .refused(.train(verified.refusal ?? .manifestMalformed))
  }
  guard delta.baseRoot.isZero, delta.extent.baseTail == 2 else { return .refused(.notAWholeImage) }

  // Out of the boot order first.
  guard var configuration = slots.read(), configuration.active <= 1 else {
    return .refused(.slotStateUncertain)
  }
  let other = otherSlot(slot)
  switch slot {
  case .a: configuration.a = SlotState(tries: 0, confirmed: false)
  case .b: configuration.b = SlotState(tries: 0, confirmed: false)
  }
  configuration.active = other.rawValue
  _ = slots.write(configuration)
  guard slots.read() == configuration else { return .refused(.slotStateUncertain) }

  // Whatever the slot holds, the image does not build on it: a volume whose
  // anchor already names this image is rewritten too, because its sectors
  // are what a reinstallation is asked to put right.
  guard snapshots.format(slot: slot) else { return .refused(.formatFailed) }
  guard snapshots.begin(slot: slot, extent: delta.extent) == .append else {
    return .refused(.train(.baseSnapshotMissing))
  }
  guard delta.forEachSector({ snapshots.write(sector: $0, $1) }) else {
    snapshots.discard()
    return .refused(.train(.deltaApplyFailed))
  }
  guard let root = snapshots.seal(), root == manifest.targetRoot else {
    snapshots.discard()
    return .refused(.train(.snapshotRootMismatch))
  }
  guard snapshots.publish() else {
    snapshots.discard()
    return .refused(.train(.snapshotPublishFailed))
  }
  let archiveSize = bootSet.archive.count
  let signatureSize = bootSet.signature.count
  guard bootSets.write(bootSet, slot: slot),
    bootSets.read(
      slot: slot,
      {
        $0.archive.count == archiveSize && SHA256.hash($0.archive) == manifest.bootSetDigest
          && $0.signature.count == signatureSize
          && SHA256.hash($0.signature) == manifest.bootSetSignatureDigest
      })
  else { return .refused(.train(.bootSetWriteFailed)) }

  guard
    let update = VerifiedInactiveSlotUpdate(slot: slot, bootSetAndSystemSnapshotVerified: true)
  else { return .refused(.train(.slotArmRejected)) }
  switch armProtectedSlotUpdate(&slots, update: update) {
  case .armed: return .reinstalled(slot: slot)
  case .rejected: return .refused(.train(.slotArmRejected))
  case .persistenceUncertain: return .refused(.train(.slotArmUncertain))
  }
}
