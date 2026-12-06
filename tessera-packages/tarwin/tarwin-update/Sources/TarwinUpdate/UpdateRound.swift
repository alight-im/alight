import TarwinBoot

// Tarwin §29.1, §29.2: one round of the update service. "The update service
// downloads a train's boot set and system image delta, verifies them,
// applies the delta to a TRFS snapshot in the inactive slot, and marks the
// slot to boot next"; a round is that sentence as one operation over a
// download the service keeps between its runs (UP-053).

/// Where the update service keeps a download between its runs: the staging
/// memory's backing (a file of the data volume, mapped) and the record of
/// the progress beside it.
public protocol TrainDownloadStore: ~Copyable {
  /// Make `range` of the staging memory durable. False when it is not.
  mutating func storeStaged(_ range: Range<Int>) -> Bool
  /// Copy `range` of the durable staging bytes back into the staging memory.
  /// A store whose staging memory is itself the durable bytes may answer true
  /// without copying; every other store restores exactly the range asked for.
  mutating func loadStaged(_ range: Range<Int>) -> Bool
  /// Durably replace the record with `record`, whole or not at all as far
  /// as the store can; a torn record is found by its own digest.
  mutating func storeRecord(_ record: UnsafeRawBufferPointer) -> Bool
  /// Copy the stored record into `record`; false when there is none.
  mutating func loadRecord(into record: UnsafeMutableRawBufferPointer) -> Bool
  /// Remove the record, so the next run starts a new download.
  mutating func discardRecord()
}

/// How a round ended.
public enum UpdateRoundEnd: Equatable {
  /// The train was downloaded and handed to the installation; this is what
  /// became of it. A train that is `.installed` is switched to with
  /// `switchToInstalledTrain`.
  case finished(TrainUpdateOutcome)
  /// The transfer stopped. What was staged is stored; the next round asks
  /// for `artifact` from `offset`, in this run of the service or the next.
  case waiting(TrainArtifact, offset: UInt64)
  /// The source has no train this system takes, or what it served was
  /// refused. Nothing is kept of a train refused on its manifest; when one
  /// artifact of an authenticated train kept arriving damaged, the
  /// artifacts before it stay staged and the next round asks for it alone.
  case notTaken(TrainDownloadRefusal)
  /// The store did not keep what was staged, or the round was given less
  /// than a record's room or nothing to take at a time. The download stands
  /// as it is in memory and the next round stores it again.
  case storeFailed
}

extension TrainInstallRefusal {
  /// Whether the refusal came from the device and not from the train: the
  /// same staged bytes may install at the next round.
  var deviceFailed: Bool {
    switch self {
    case .slotStateUnreadable, .updatePending, .formatFailed, .deltaApplyFailed,
      .snapshotPublishFailed, .bootSetWriteFailed, .slotArmRejected, .slotArmUncertain:
      return true
    default:
      return false
    }
  }
}

/// The download a run of the update service begins with: the one the store
/// has a record of, continued (`TrainDownload.init(staging:resuming:authority:)`),
/// or a new one. Before the record is interpreted the store restores the
/// signed manifest prefix it authenticates; once the continued record's sizes
/// are known, the prefix of the artifact under way is restored as well. Bytes
/// after that prefix are not part of the stored progress and are not read.
/// Nil when `staging` cannot hold a manifest and its signature or `record` is
/// smaller than `trainDownloadCheckpointBytes`. A store that cannot restore
/// what its record names gives a new download rather than resuming from bytes
/// it did not produce.
public func storedTrainDownload<K: TrainDownloadStore & ~Copyable, A: TrainAuthority>(
  staging: UnsafeMutableRawBufferPointer, store: inout K,
  record: UnsafeMutableRawBufferPointer, authority: borrowing A
) -> TrainDownload? {
  guard record.count >= trainDownloadCheckpointBytes else { return nil }
  guard store.loadRecord(into: record) else { return TrainDownload(staging: staging) }
  let authenticatedBytes = trainManifestBytes + trainSignatureCapacity
  guard staging.count > authenticatedBytes,
    store.loadStaged(0..<authenticatedBytes)
  else { return TrainDownload(staging: staging) }
  guard
    let download = TrainDownload(
      staging: staging, resuming: UnsafeRawBufferPointer(record), authority: authority)
  else { return TrainDownload(staging: staging) }
  let persisted = download.persistedPrefixBytes
  if persisted > authenticatedBytes,
    !store.loadStaged(authenticatedBytes..<persisted)
  {
    return TrainDownload(staging: staging)
  }
  return download
}

/// Store what the download staged since it was last stored, then the record
/// of its progress: in that order, so a stored record never speaks of bytes
/// the staging memory's backing does not hold.
func keep<K: TrainDownloadStore & ~Copyable>(
  _ download: inout TrainDownload, in store: inout K, record: UnsafeMutableRawBufferPointer
) -> Bool {
  let range = download.unstored
  if !range.isEmpty {
    guard store.storeStaged(range) else { return false }
    download.stagedBytesStored()
  }
  guard download.checkpoint(into: record) else { return false }
  return store.storeRecord(
    UnsafeRawBufferPointer(rebasing: record[0..<trainDownloadCheckpointBytes]))
}

/// Drop a download: nothing staged is used again, in this run or the next.
public func abandonTrainDownload<K: TrainDownloadStore & ~Copyable>(
  _ download: inout TrainDownload, store: inout K
) {
  download.restart()
  download.stagedBytesStored()
  store.discardRecord()
}

/// Carry the update on as far as it goes now: download what is missing of
/// the train the source publishes for this system, install it, and activate
/// it when it changes neither the kernel nor the system-call table (§29.2).
///
/// The train is asked for by the root the inactive slot holds and judged
/// against `drivers` on its signed manifest, before its boot set and system
/// image are fetched. The transfer is taken `interval` bytes at a time;
/// after each the staged bytes and a record of the progress go to `store`,
/// so a power cut costs at most the bytes of one interval and the next run
/// continues with `storedTrainDownload`. `record` is
/// `trainDownloadCheckpointBytes` of memory the round writes records in.
///
/// An artifact that arrived damaged or short, and staged bytes the
/// installation found changed, are fetched again, at most `refetches` times
/// in one round; the artifacts before them are kept. A train the
/// installation refuses is dropped. A train the device failed to install
/// (a write that failed, slot state that could not be read, an earlier
/// train that could not be replaced yet) stays staged and complete: the
/// next round installs it again without the source. The service drops it
/// with `abandonTrainDownload` when it should look for another train.
public func continueTrainUpdate<
  T: TrainTransport, K: TrainDownloadStore & ~Copyable, A: TrainAuthority,
  D: RequiredDriverInventory, S: SystemVolumeFormatter, B: BootSetStore, P: ProtectedSlotStore,
  L: LiveActivationPlatform & ~Copyable
>(
  _ download: inout TrainDownload, transport: inout T, store: inout K,
  record: UnsafeMutableRawBufferPointer, running: inout RunningSystem, authority: borrowing A,
  drivers: borrowing D, snapshots: inout S, bootSets: inout B, slots: inout P,
  live: inout LiveSnapshots, platform: inout L, chunk: Int, interval: UInt64, refetches: Int
) -> UpdateRoundEnd {
  guard record.count >= trainDownloadCheckpointBytes, chunk > 0, interval > 0 else {
    return .storeFailed
  }
  var refetchesLeft = refetches
  while true {
    let holding = snapshots.publishedRoot(of: otherSlot(running.slot))
    let step = download.advance(
      transport: &transport, authority: authority, drivers: drivers, running: running,
      holding: holding, chunk: chunk, budget: interval)
    switch step {
    case .interrupted(let artifact, let offset):
      guard keep(&download, in: &store, record: record) else { return .storeFailed }
      if download.budgetSpent { continue }
      return .waiting(artifact, offset: offset)
    case .refused(let refusal):
      // The download keeps its manifest when one artifact after it was
      // refused: that artifact is fetched again.
      guard download.manifest != nil else {
        abandonTrainDownload(&download, store: &store)
        return .notTaken(refusal)
      }
      guard keep(&download, in: &store, record: record) else { return .storeFailed }
      guard refetchesLeft > 0 else { return .notTaken(refusal) }
      refetchesLeft -= 1
    case .complete:
      guard keep(&download, in: &store, record: record) else { return .storeFailed }
      let outcome = applyDownloadedTrain(
        download, running: &running, authority: authority, drivers: drivers,
        snapshots: &snapshots, bootSets: &bootSets, slots: &slots, live: &live,
        platform: &platform)
      guard case .refused(let refusal) = outcome else {
        abandonTrainDownload(&download, store: &store)
        return .finished(outcome)
      }
      if download.stagedBytesRefused(refusal) {
        guard keep(&download, in: &store, record: record) else { return .storeFailed }
        guard refetchesLeft > 0 else { return .finished(outcome) }
        refetchesLeft -= 1
        continue
      }
      if !refusal.deviceFailed { abandonTrainDownload(&download, store: &store) }
      return .finished(outcome)
    }
  }
}

/// The result of a round composed with the lifecycle switch. `transition`
/// is nil when the round did not install a train that must be entered or
/// rebooted into: the transfer is still waiting, no train was taken, the
/// store failed, the train was refused, or §29.2 activated it in place.
public struct TrainUpdateRoundResult: Equatable {
  public var end: UpdateRoundEnd
  public var transition: TrainSwitch?

  public init(end: UpdateRoundEnd, transition: TrainSwitch?) {
    self.end = end
    self.transition = transition
  }
}

/// Carry one update round through the whole device-visible transition:
/// download, verify, install, live-activate when the train allows it, and
/// otherwise perform the soft reboot or firmware restart the installation
/// chose. This is the composition the update service and lifecycle service
/// share; policy about when an update may interrupt applications remains
/// with the caller that invokes it.
///
/// `carried` and `terminationBudget` are the running kernel's boot block
/// and the time applications receive to save state. `switchPlatform` is the
/// machine half of `switchToInstalledTrain`; it is not touched while bytes
/// are still being downloaded, nor after an activation without reboot.
/// When a soft reboot or restart is entered on hardware this function does
/// not return. On a model or hosted machine its result is the round and
/// exactly what the switch did.
public func continueTrainUpdateAndSwitch<
  T: TrainTransport, K: TrainDownloadStore & ~Copyable, A: SoftRebootAuthority,
  D: RequiredDriverInventory, S: SystemVolumeFormatter, B: BootSetStore, P: ProtectedSlotStore,
  L: LiveActivationPlatform & ~Copyable, X: TrainSwitchPlatform & ~Copyable
>(
  _ download: inout TrainDownload, transport: inout T, store: inout K,
  record: UnsafeMutableRawBufferPointer, running: inout RunningSystem, authority: borrowing A,
  drivers: borrowing D, snapshots: inout S, bootSets: inout B, slots: inout P,
  live: inout LiveSnapshots, platform: inout L, carried: BootInfo,
  terminationBudget: UInt64, switchPlatform: inout X, chunk: Int, interval: UInt64,
  refetches: Int
) -> TrainUpdateRoundResult {
  let end = continueTrainUpdate(
    &download, transport: &transport, store: &store, record: record, running: &running,
    authority: authority, drivers: drivers, snapshots: &snapshots, bootSets: &bootSets,
    slots: &slots, live: &live, platform: &platform, chunk: chunk, interval: interval,
    refetches: refetches)
  guard case .finished(let outcome) = end else {
    return TrainUpdateRoundResult(end: end, transition: nil)
  }
  switch outcome {
  case .installed, .rebootRequired:
    break
  case .activated, .downloadIncomplete, .refused:
    return TrainUpdateRoundResult(end: end, transition: nil)
  }
  // A completed download keeps the authenticated manifest through the
  // abandonment that follows installation exactly so this transition uses
  // signed train facts rather than a second, untrusted copy.
  guard let manifest = download.completedManifest else {
    return TrainUpdateRoundResult(end: end, transition: .stayed(.nothingToSwitch))
  }
  let transition = switchToInstalledTrain(
    outcome, manifest: manifest, running: running, carried: carried,
    terminationBudget: terminationBudget, authority: authority, slots: &slots,
    platform: &switchPlatform)
  return TrainUpdateRoundResult(end: end, transition: transition)
}
