// Tarwin §29.1 and §29.2: the update service's work on one train. It
// downloads the train's manifest, boot set and system image delta into
// staging memory, resuming where an interrupted transfer stopped, checks
// each against the signed manifest as it arrives, installs the train into
// the slot the system is not running from, and switches to it by the path
// the train allows.

import TarwinBoot

/// A part of a train as the transport names it.
public enum TrainArtifact: UInt8, Equatable, Sendable {
  case manifest = 0
  case signature = 1
  case bootSet = 2
  case delta = 3
  /// The detached signature stored beside the boot set's archive.
  case bootSetSignature = 4
}

/// The form in which a train's system image is asked for (§29.1). A delta
/// extends one snapshot, so a train is published once for each snapshot a
/// delta is offered from, and once with its whole system image. The manifest,
/// its signature and the system image belong to an edition; the boot set's
/// two objects are the same in every edition of a train for a slot.
public enum TrainEdition: Equatable, Sendable {
  /// The delta that extends the snapshot with this root.
  case delta(from: Digest256)
  /// The whole system image: a delta from a formatted, empty volume.
  case wholeImage
}

/// Where a train's bytes come from. The transport is untrusted: everything
/// it delivers is checked against the signed manifest.
public protocol TrainTransport {
  /// Name the edition the reads that follow are for. A download says so at
  /// the start of every step, so a source made anew after an interruption
  /// serves the same edition. An edition that is not published has a
  /// manifest that ends at offset zero.
  mutating func ask(for edition: TrainEdition)
  /// Copy bytes of `artifact` starting at `offset` into `buffer` and return
  /// how many were delivered: zero when the artifact ends at `offset`, nil
  /// when the transfer was interrupted and may be tried again.
  mutating func read(
    _ artifact: TrainArtifact, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Int?
}

public enum TrainDownloadRefusal: Equatable, Sendable {
  /// The manifest is not a manifest, or its signature does not verify.
  case manifestMalformed
  case manifestSignature
  /// The train is not newer than the running one.
  case trainNotNewer
  /// The source served the manifest for the slot the system is running
  /// from; its boot set cannot boot from the other one.
  case wrongSlot
  /// The manifest's delta extends a snapshot other than the one the slot
  /// holds, or is not the whole image that was asked for. Refused before
  /// the boot set or the delta is fetched.
  case baseNotHeld
  /// No delta from the snapshot the inactive slot holds is published, and
  /// the whole image cannot replace that slot's volume, because the system
  /// image that runs now was activated from it without a reboot (§29.2).
  /// The slot is free again once the system has booted from it.
  case systemImageInUse
  /// The train's boot set and delta do not fit the staging memory.
  case stagingTooSmall
  /// The source ended before the size the manifest signs.
  case truncated(TrainArtifact)
  /// The bytes received do not have the digest the manifest signs. The
  /// artifact's progress is discarded; the next step fetches it again.
  case corrupt(TrainArtifact)
  /// The transport claimed more bytes than it was given room for.
  case transportFault(TrainArtifact)
}

public enum TrainDownloadStep: Equatable, Sendable {
  /// Every artifact is staged and has the digest the manifest signs.
  case complete
  /// The transfer stopped; the next step asks for `artifact` from `offset`.
  case interrupted(TrainArtifact, offset: UInt64)
  case refused(TrainDownloadRefusal)
}

/// The largest detached manifest signature a download accepts.
public let trainSignatureCapacity = 8192

/// One train's download into caller-provided staging memory.
///
/// The manifest and its signature are fetched and authenticated first, so
/// the sizes that bound the rest of the transfer are signed ones and a
/// train that would be refused for its age is never downloaded. Progress
/// lives in this value: after an interruption `advance` continues from the
/// byte it stopped at and never asks for a byte it already holds.
public struct TrainDownload {
  let staging: UnsafeMutableRawBufferPointer
  var artifact: TrainArtifact = .manifest
  var received: UInt64 = 0
  var signatureSize = 0
  var hash = SHA256()
  var done = false
  /// The root the slot held when this download chose its edition.
  var held = Digest256.zero
  /// The edition being downloaded; nil until a step chooses it.
  public private(set) var edition: TrainEdition? = nil
  /// The authenticated manifest, once the signature has been checked.
  public private(set) var manifest: TrainManifest? = nil

  /// Nil when `staging` cannot hold even a manifest and its signature.
  public init?(staging: UnsafeMutableRawBufferPointer) {
    guard staging.count > trainManifestBytes + trainSignatureCapacity else { return nil }
    self.staging = staging
  }

  private var bootSetOffset: Int { trainManifestBytes + trainSignatureCapacity }

  private func region(_ artifact: TrainArtifact) -> Range<Int> {
    switch artifact {
    case .manifest: return 0..<trainManifestBytes
    case .signature: return trainManifestBytes..<(trainManifestBytes + signatureSize)
    case .bootSet:
      return bootSetOffset..<(bootSetOffset + Int(manifest?.bootSetSize ?? 0))
    case .bootSetSignature:
      let start = bootSetOffset + Int(manifest?.bootSetSize ?? 0)
      return start..<(start + Int(manifest?.bootSetSignatureSize ?? 0))
    case .delta:
      let start =
        bootSetOffset + Int(manifest?.bootSetSize ?? 0)
        + Int(manifest?.bootSetSignatureSize ?? 0)
      return start..<(start + Int(manifest?.deltaSize ?? 0))
    }
  }

  /// Whether every artifact is staged and verified.
  public var isComplete: Bool { done }

  /// The staged bytes of `artifact`; empty until the download is complete.
  public func staged(_ artifact: TrainArtifact) -> UnsafeRawBufferPointer {
    guard done else { return UnsafeRawBufferPointer(rebasing: staging[0..<0]) }
    return UnsafeRawBufferPointer(rebasing: staging[region(artifact)])
  }

  /// Forget everything: the next step starts with the manifest.
  public mutating func restart() {
    artifact = .manifest
    received = 0
    signatureSize = 0
    manifest = nil
    hash = SHA256()
    done = false
    edition = nil
  }

  private mutating func begin(_ next: TrainArtifact) {
    artifact = next
    received = 0
    hash = SHA256()
  }

  /// Fetch up to `limit` bytes of the current artifact, at most `chunk` at
  /// a time. Returns nil when the artifact is complete or ended, or the
  /// step that stops the download.
  private mutating func fill<T: TrainTransport>(
    _ transport: inout T, base: Int, limit: UInt64, chunk: Int, exact: Bool
  ) -> TrainDownloadStep? {
    while received < limit {
      let want = Int(min(UInt64(chunk), limit - received))
      let start = base + Int(received)
      let room = UnsafeMutableRawBufferPointer(rebasing: staging[start..<(start + want)])
      guard let count = transport.read(artifact, at: received, into: room) else {
        return .interrupted(artifact, offset: received)
      }
      guard count >= 0, count <= want else { return .refused(.transportFault(artifact)) }
      if count == 0 {
        return exact ? .refused(.truncated(artifact)) : nil
      }
      hash.update(UnsafeRawBufferPointer(rebasing: room[0..<count]))
      received += UInt64(count)
    }
    return nil
  }

  /// Continue the download until it completes, is interrupted or is
  /// refused. `chunk` is the most bytes asked of the transport at once.
  ///
  /// `holding` is the root of the snapshot the inactive slot's system volume
  /// publishes (`SystemSnapshotStore.publishedRoot(of:)`), nil when it has
  /// none. The train is asked for by that root (§29.1): the delta from it
  /// when one is published, the whole system image otherwise. A manifest
  /// whose delta extends any other snapshot is refused before the boot set
  /// or the delta is fetched. A step with another root than the download
  /// began with starts the download again.
  public mutating func advance<T: TrainTransport, A: TrainAuthority>(
    transport: inout T, authority: borrowing A, running: RunningSystem, holding: Digest256?,
    chunk: Int
  ) -> TrainDownloadStep {
    let slot = otherSlot(running.slot)
    return advance(
      transport: &transport, authority: authority, slot: slot, after: running.train,
      holding: holding ?? .zero, replaceable: running.imageSlot != slot, chunk: chunk)
  }

  /// Continue the download of the train recovery reinstalls or repairs
  /// `slot` with (§30.3). Recovery runs neither slot's train, so the train
  /// need not be newer than anything; it must be the one published for
  /// `slot`, with its whole system image. Everything else is as for an
  /// update.
  public mutating func advance<T: TrainTransport, A: TrainAuthority>(
    transport: inout T, authority: borrowing A, restoring slot: BootSlot, chunk: Int
  ) -> TrainDownloadStep {
    advance(
      transport: &transport, authority: authority, slot: slot, after: nil, holding: .zero,
      replaceable: true, chunk: chunk)
  }

  private mutating func advance<T: TrainTransport, A: TrainAuthority>(
    transport: inout T, authority: borrowing A, slot: BootSlot, after: TarwinTrainVersion?,
    holding: Digest256, replaceable: Bool, chunk: Int
  ) -> TrainDownloadStep {
    guard chunk > 0 else { return .refused(.transportFault(artifact)) }
    if edition != nil, holding != held { restart() }
    if done { return .complete }
    if edition == nil {
      held = holding
      if holding.isZero {
        guard replaceable else { return .refused(.systemImageInUse) }
        edition = .wholeImage
      } else {
        edition = .delta(from: holding)
      }
    }
    transport.ask(for: edition ?? .wholeImage)
    if artifact == .manifest {
      var stop = fill(
        &transport, base: 0, limit: UInt64(trainManifestBytes), chunk: chunk, exact: true)
      if stop == .refused(.truncated(.manifest)), received == 0, edition != .wholeImage {
        // No delta from the snapshot the slot holds is published: the
        // train's whole system image is taken instead.
        guard replaceable else {
          restart()
          return .refused(.systemImageInUse)
        }
        edition = .wholeImage
        transport.ask(for: .wholeImage)
        stop = fill(
          &transport, base: 0, limit: UInt64(trainManifestBytes), chunk: chunk, exact: true)
      }
      if let stop {
        if case .refused = stop { restart() }
        return stop
      }
      begin(.signature)
    }
    if artifact == .signature {
      // A longer signature is cut at the capacity and fails to verify.
      if let stop = fill(
        &transport, base: trainManifestBytes, limit: UInt64(trainSignatureCapacity),
        chunk: chunk, exact: false)
      {
        if case .refused = stop { restart() }
        return stop
      }
      signatureSize = Int(received)
      let bytes = UnsafeRawBufferPointer(rebasing: staging[0..<trainManifestBytes])
      let signature = UnsafeRawBufferPointer(rebasing: staging[region(.signature)])
      // Signature first: no field of an unauthenticated manifest is read.
      guard signatureSize > 0, authority.manifestAuthentic(bytes, signature: signature) else {
        restart()
        return .refused(.manifestSignature)
      }
      guard let decoded = TrainManifest(decoding: bytes) else {
        restart()
        return .refused(.manifestMalformed)
      }
      if let after, !after.precedes(decoded.train) {
        restart()
        return .refused(.trainNotNewer)
      }
      guard decoded.slot == slot else {
        restart()
        return .refused(.wrongSlot)
      }
      // The delta's base is checked here, on the signed manifest, so that a
      // delta the slot cannot take is never fetched.
      let expected: Digest256
      if case .delta(let root) = edition { expected = root } else { expected = .zero }
      guard decoded.baseRoot == expected else {
        restart()
        return .refused(.baseNotHeld)
      }
      let room = UInt64(staging.count - bootSetOffset)
      guard decoded.bootSetSize <= room,
        decoded.bootSetSignatureSize <= room - decoded.bootSetSize,
        decoded.deltaSize <= room - decoded.bootSetSize - decoded.bootSetSignatureSize
      else {
        restart()
        return .refused(.stagingTooSmall)
      }
      manifest = decoded
      begin(.bootSet)
    }
    guard let manifest else {
      restart()
      return .refused(.manifestMalformed)
    }
    if artifact == .bootSet {
      if let stop = fill(
        &transport, base: region(.bootSet).lowerBound, limit: manifest.bootSetSize,
        chunk: chunk, exact: true)
      {
        if case .refused = stop { begin(.bootSet) }
        return stop
      }
      let sum = hash
      guard sum.finish() == manifest.bootSetDigest else {
        begin(.bootSet)
        return .refused(.corrupt(.bootSet))
      }
      begin(.bootSetSignature)
    }
    if artifact == .bootSetSignature {
      if let stop = fill(
        &transport, base: region(.bootSetSignature).lowerBound,
        limit: manifest.bootSetSignatureSize, chunk: chunk, exact: true)
      {
        if case .refused = stop { begin(.bootSetSignature) }
        return stop
      }
      let sum = hash
      guard sum.finish() == manifest.bootSetSignatureDigest else {
        begin(.bootSetSignature)
        return .refused(.corrupt(.bootSetSignature))
      }
      begin(.delta)
    }
    if let stop = fill(
      &transport, base: region(.delta).lowerBound, limit: manifest.deltaSize, chunk: chunk,
      exact: true)
    {
      if case .refused = stop { begin(.delta) }
      return stop
    }
    let sum = hash
    guard sum.finish() == manifest.deltaDigest else {
      begin(.delta)
      return .refused(.corrupt(.delta))
    }
    done = true
    return .complete
  }
}

/// How an installed train took, or will take, effect.
public enum TrainUpdateOutcome: Equatable {
  /// §29.2: services and new processes run from the new snapshot now; the
  /// new boot set is used from the next boot.
  case activated(slot: BootSlot)
  /// The train is installed and its slot boots next; the lifecycle service
  /// performs the switch (`softReboot`, or a reboot through firmware).
  case installed(slot: BootSlot, path: UpdatePath)
  /// The train is installed, but activating it left the system in a state
  /// only a reboot into the armed slot resolves.
  case rebootRequired(slot: BootSlot)
  /// The download is not complete.
  case downloadIncomplete
  case refused(TrainInstallRefusal)
}

/// Install a completely downloaded train and, when the train records no
/// kernel or system-call-table change, activate its system image without
/// rebooting. A live activation that is refused with nothing changed leaves
/// the train installed for the next boot. After an activation `running`
/// names the activated train, so the train that follows it is compared with
/// what runs now and can be activated the same way.
public func applyDownloadedTrain<
  A: TrainAuthority, D: RequiredDriverInventory, S: SystemVolumeFormatter, B: BootSetStore,
  P: ProtectedSlotStore, L: LiveActivationPlatform & ~Copyable
>(
  _ download: borrowing TrainDownload, running: inout RunningSystem, authority: borrowing A,
  drivers: borrowing D, snapshots: inout S, bootSets: inout B, slots: inout P,
  live: inout LiveSnapshots, platform: inout L
) -> TrainUpdateOutcome {
  guard download.isComplete, let manifest = download.manifest else { return .downloadIncomplete }
  let result = installTrain(
    manifest: download.staged(.manifest), signature: download.staged(.signature),
    bootSet: BootSetObjects(
      archive: download.staged(.bootSet), signature: download.staged(.bootSetSignature)),
    delta: download.staged(.delta), running: running,
    authority: authority, drivers: drivers, snapshots: &snapshots, bootSets: &bootSets,
    slots: &slots, pending: .supersede)
  switch result {
  case .refused(let refusal):
    return .refused(refusal)
  case .installed(let slot, let path):
    guard path == .liveActivation else { return .installed(slot: slot, path: path) }
    switch activateSystemSnapshot(
      manifest: manifest, path: path, snapshots: &live, platform: &platform)
    {
    case .activated:
      running.activated(manifest)
      return .activated(slot: slot)
    case .rebootRequired: return .rebootRequired(slot: slot)
    // Nothing changed: the train takes effect when the armed slot boots.
    case .notEligible, .refused: return .installed(slot: slot, path: .fullReboot)
    }
  }
}
