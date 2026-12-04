import TarwinBoot
import TarwinPanic
import TarwinUpdate

// Tarwin §30.3: "The recovery boot set (section 6.5) can repair or reinstall
// both slots." A slot `repairSlot` refuses holds something its boot set does
// not sign, or no boot set that verifies; it is put right from the train the
// release publishes for that slot, which recovery obtains through a
// `TrainTransport` (a volume it carries, `EspTrainSource`, or any other
// source). This is that work under the session's rules.

public enum SlotRestoreResult: Equatable, Sendable {
  /// `slot` holds the train whole, has a full set of tries, is not
  /// confirmed, and is the slot `tarboot` selects next. `rewrote` says what
  /// had to be written to the slot; `slotStateRebuilt` is set when protected
  /// slot state was unreadable or malformed and was written anew.
  case restored(slot: TarwinBoot.BootSlot, rewrote: SlotRepairWork, slotStateRebuilt: Bool)
  /// The train's source stopped before the train was whole. Nothing on the
  /// device was written; the same call continues from `offset`.
  case interrupted(TrainArtifact, offset: UInt64)
  /// What the source delivered is not a train for this slot and device.
  /// Nothing on the device was written.
  case trainRefused(TrainDownloadRefusal)
  case refused(SlotRecoveryRefusal)
}

/// Restore `slot` from a completed download of the train published for it
/// (`TrainDownload.advance(…restoring:)`), under the session's rules.
///
/// With `repair` the slot keeps what it already holds of the train: a system
/// volume whose every sector is the image's and a boot set with the signed
/// digests are left alone, and only what differs is written
/// (`TarwinUpdate.repairSlot`). Without it everything is written
/// (`TarwinUpdate.reinstallSlot`).
///
/// Nothing is restored in the middle of an erase, and nothing is written for
/// a download that is not complete. Protected slot state that cannot be read
/// or is malformed is first written anew with both slots out of the boot
/// order, since the restoration builds on it. A completed restoration is
/// reported to the session as a reinstallation: either way the slot then
/// holds exactly the train, which is what makes an erased device bootable
/// again.
// Invariant: restored boot-set and image buffers are valid for the extents authentication established.
public func restoreSlot<
  A: TrainAuthority, D: RequiredDriverInventory, S: SystemVolumeInspector, B: BootSetStore,
  P: ProtectedSlotStore
>(
  session: inout RecoverySession, slot: TarwinBoot.BootSlot,
  from download: borrowing TrainDownload, repair: Bool,
  authority: A, drivers: D, snapshots: inout S, bootSets: inout B, slots: inout P
) -> SlotRestoreResult {
  guard session.pendingEraseStep == nil else { return .refused(.session(.busy)) }
  guard download.isComplete else { return .refused(.reinstall(.downloadIncomplete)) }
  // Before the first write: a train fetched for the other slot restores
  // nothing here.
  guard download.manifest?.slot == slot else { return .trainRefused(.wrongSlot) }
  guard let rebuilt = rebuildUnreadableSlotState(before: slot, &slots) else {
    return .refused(.slotStateUncertain)
  }
  let rewrote: SlotRepairWork
  switch TarwinUpdate.restoreSlot(
    slot: slot, bootedSlot: bootInfoRecoverySlot, from: download, repair: repair,
    authority: authority, drivers: drivers, snapshots: &snapshots, bootSets: &bootSets,
    slots: &slots)
  {
  case .refused(let refusal): return .refused(.reinstall(refusal))
  case .repaired(_, let work): rewrote = work
  }
  let installed = unsafe BootSetObjects(  // Invariant: the buffer range is valid and bounded by its checked count.
    archive: download.staged(.bootSet), signature: download.staged(.bootSetSignature))
  if let refusal = noteInstalled(&session, slot: slot, bootSet: installed, authority: authority) {
    return .refused(.session(refusal))
  }
  return .restored(slot: slot, rewrote: rewrote, slotStateRebuilt: rebuilt)
}

/// Fetch the train published for `slot` from `transport` and restore the
/// slot with it: the whole of what recovery does for a slot that
/// `repairSlot` refused.
///
/// `download` holds the transfer's progress in staging memory the caller
/// gives it, and `chunk` is the most bytes asked of the transport at once.
/// A source that stops leaves the device as it was and the download where it
/// stopped; the same call with the same `download` continues and never asks
/// again for a byte it holds. Every artifact is authenticated against the
/// signed manifest before any of it reaches the slot. A `download` that
/// holds, or has begun fetching, the train for the other slot is refused as
/// `wrongSlot`; `TrainDownload.restart` makes it fetch this slot's.
public func restoreSlot<
  T: TrainTransport, A: TrainAuthority, D: RequiredDriverInventory, S: SystemVolumeInspector,
  B: BootSetStore, P: ProtectedSlotStore
>(
  session: inout RecoverySession, slot: TarwinBoot.BootSlot,
  fetching transport: inout T, into download: inout TrainDownload, chunk: Int, repair: Bool,
  authority: A, drivers: D, snapshots: inout S, bootSets: inout B, slots: inout P
) -> SlotRestoreResult {
  guard session.pendingEraseStep == nil else { return .refused(.session(.busy)) }
  if let begun = download.manifest, begun.slot != slot { return .trainRefused(.wrongSlot) }
  switch download.advance(
    transport: &transport, authority: authority, restoring: slot, chunk: chunk)
  {
  case .interrupted(let artifact, let offset): return .interrupted(artifact, offset: offset)
  case .refused(let refusal): return .trainRefused(refusal)
  case .complete: break
  }
  return restoreSlot(
    session: &session, slot: slot, from: download, repair: repair, authority: authority,
    drivers: drivers, snapshots: &snapshots, bootSets: &bootSets, slots: &slots)
}
