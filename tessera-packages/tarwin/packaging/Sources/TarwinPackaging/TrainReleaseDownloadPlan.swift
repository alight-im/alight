import TarwinBoot
import TarwinUpdate

/// The first way release metadata cannot plan the image edition a device may
/// download.
public enum TrainReleaseDownloadPlanningError: Error, Equatable, CustomStringConvertible {
  /// The metadata carries no zero-base whole-image edition. Canonical TRM1
  /// decoding already rejects such a record; this failure keeps a manually
  /// constructed value fail-closed as well.
  case missingWholeImageEdition
  /// No delta from the inactive slot's snapshot is published and the whole
  /// image would have to replace a volume the running system image still uses
  /// (UP-043). The slot becomes replaceable after the system boots from it.
  case systemImageInUse

  public var description: String {
    switch self {
    case .missingWholeImageEdition:
      return "release metadata carries no whole-image edition"
    case .systemImageInUse:
      return "whole-image installation would replace the running system image's volume"
    }
  }
}

/// The image edition of one release a device should ask its train transport
/// for, together with the exact size and digest discovery metadata binds for
/// that image object.
public struct TrainReleaseDownloadPlan: Equatable {
  /// The transport question: the delta from the inactive slot's snapshot when
  /// the release publishes one, otherwise the whole image.
  public var edition: TrainEdition
  /// The metadata record of the image object that edition downloads.
  public var image: TrainReleaseEdition
  /// Whether a snapshot was held but no delta from it was published, so the
  /// whole-image fallback of section 29.1 was selected.
  public var usedWholeImageFallback: Bool

  public init(
    edition: TrainEdition, image: TrainReleaseEdition, usedWholeImageFallback: Bool
  ) {
    self.edition = edition
    self.image = image
    self.usedWholeImageFallback = usedWholeImageFallback
  }
}

/// Choose the image edition a device may download for `metadata`, given the
/// snapshot root the inactive slot currently publishes.
///
/// This is the discovery form of UP-043. A nonzero held root first looks for
/// exactly that delta base; when the release does not publish it, the whole
/// image is the fallback. No held root, or the zero root of a formatted empty
/// volume, starts with the whole image. Whole-image installation formats the
/// inactive volume, so it is refused as `systemImageInUse` when the caller
/// says that volume is not replaceable. A published delta extends the volume
/// in place and remains selectable in that state.
///
/// The result is discovery planning evidence only. The train's signed manifest
/// remains the installation authority and is still what refuses a delta whose
/// base the slot does not hold.
public func planTrainReleaseDownload(
  release metadata: TrainReleaseMetadata, holding inactiveSystemRoot: Digest256?,
  volumeReplaceable: Bool
) throws -> TrainReleaseDownloadPlan {
  guard let whole = metadata.editions.first(where: { $0.baseRoot.isZero }) else {
    throw TrainReleaseDownloadPlanningError.missingWholeImageEdition
  }
  if let root = inactiveSystemRoot, !root.isZero,
    let delta = metadata.editions.first(where: { $0.baseRoot == root })
  {
    return TrainReleaseDownloadPlan(
      edition: .delta(from: root), image: delta, usedWholeImageFallback: false)
  }
  guard volumeReplaceable else {
    throw TrainReleaseDownloadPlanningError.systemImageInUse
  }
  return TrainReleaseDownloadPlan(
    edition: .wholeImage, image: whole,
    usedWholeImageFallback: inactiveSystemRoot?.isZero == false)
}

/// The first way release metadata cannot plan an update for the running
/// system, before the edition question itself is answered.
public enum TrainReleaseUpdatePlanningError: Error, Equatable, CustomStringConvertible {
  /// The release is the running train or an older one. Installation would
  /// refuse it after authenticating the signed manifest; discovery planning
  /// refuses before offering the transfer.
  case trainNotNewer

  public var description: String {
    switch self {
    case .trainNotNewer: return "release train is not newer than the running train"
    }
  }
}

/// How one running system would take one discovered release: the update path
/// its kernel and train facts choose, the slot installation targets, whether
/// that slot's volume may be replaced and the exact image edition to download.
public struct TrainReleaseUpdatePlan: Equatable {
  /// The slot installation writes, the opposite of the slot the system booted.
  public var targetSlot: BootSlot
  /// Whether a whole image may format the target volume. A live activation
  /// can leave the running system image on the inactive slot; until the
  /// system boots from that slot its volume is not replaceable (UP-043).
  public var targetVolumeReplaceable: Bool
  /// The section 29.2/29.3 switching path metadata and the running system choose.
  public var path: UpdatePath
  /// The image edition and exact object evidence to ask the train transport for.
  public var download: TrainReleaseDownloadPlan

  public init(
    targetSlot: BootSlot, targetVolumeReplaceable: Bool, path: UpdatePath,
    download: TrainReleaseDownloadPlan
  ) {
    self.targetSlot = targetSlot
    self.targetVolumeReplaceable = targetVolumeReplaceable
    self.path = path
    self.download = download
  }
}

/// Plan how `running` would take the release `metadata` describes, given the
/// snapshot root its inactive slot publishes.
///
/// This composition keeps discovery planning in parity with the update
/// service's own decision boundaries. The release must be newer than the
/// running train before it is offered. The target is the slot the system did
/// not boot from, and whole-image replacement of that target is impossible
/// exactly when `running.imageSlot` still names it after a live activation.
/// The update path is the metadata form of the signed-manifest rule, and the
/// download edition follows UP-043's delta-or-whole-image rule.
///
/// The answer remains discovery planning evidence only. Downloading,
/// authenticating and installing the signed train objects remains the update
/// service's trust boundary.
public func planTrainReleaseUpdate(
  release metadata: TrainReleaseMetadata, running: RunningSystem,
  holding inactiveSystemRoot: Digest256?
) throws -> TrainReleaseUpdatePlan {
  guard running.train.precedes(metadata.train) else {
    throw TrainReleaseUpdatePlanningError.trainNotNewer
  }
  let target = otherSlot(running.slot)
  let replaceable = running.imageSlot != target
  let download = try planTrainReleaseDownload(
    release: metadata, holding: inactiveSystemRoot, volumeReplaceable: replaceable)
  return TrainReleaseUpdatePlan(
    targetSlot: target, targetVolumeReplaceable: replaceable,
    path: updatePath(release: metadata, running: running), download: download)
}
