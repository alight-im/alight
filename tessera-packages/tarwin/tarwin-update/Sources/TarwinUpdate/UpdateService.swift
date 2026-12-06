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
  /// A built-in device's driver uses a Driver API version the train's
  /// window excludes (§33.3, DeviceKit §19.2); this is the driver. Refused
  /// on the signed manifest, before the boot set or the system image is
  /// fetched.
  case driverBlocks(RequiredDriver)
  /// The train's boot set and delta do not fit the staging memory.
  case stagingTooSmall
  /// The source ended before the size the manifest signs.
  case truncated(TrainArtifact)
  /// The bytes received do not have the digest the manifest signs. The
  /// artifact's progress is discarded; the next step asks for the manifest
  /// and its signature again before fetching anything, because the damage
  /// is also what a republication of the source looks like (UP-070).
  case corrupt(TrainArtifact)
  /// The transport claimed more bytes than it was given room for.
  case transportFault(TrainArtifact)
}

public enum TrainDownloadStep: Equatable, Sendable {
  /// Every artifact is staged and has the digest the manifest signs.
  case complete
  /// The transfer stopped, or the step took the bytes it was allowed; the
  /// next step asks for `artifact` from `offset`.
  case interrupted(TrainArtifact, offset: UInt64)
  case refused(TrainDownloadRefusal)
}

/// The largest detached manifest signature a download accepts.
public let trainSignatureCapacity = 8192

/// The bytes of a download's checkpoint (`TrainDownload.checkpoint(into:)`).
public let trainDownloadCheckpointBytes = 224

/// One train's download into caller-provided staging memory.
///
/// The manifest and its signature are fetched and authenticated first, so
/// the sizes that bound the rest of the transfer are signed ones and a
/// train that would be refused for its age is never downloaded. Progress
/// lives in this value: after an interruption `advance` continues from the
/// byte it stopped at and never asks for a byte it already holds.
///
/// A download outlives the process that began it when the staging memory's
/// bytes are durable beside it (a file of the data volume, whether memory is
/// mapped from that file or restored from it): `checkpoint(into:)` writes the
/// progress beside it, and `init(staging:resuming:authority:)` continues from
/// there after the update service restarted or the device rebooted.
public struct TrainDownload {
  let staging: UnsafeMutableRawBufferPointer
  var artifact: TrainArtifact = .manifest
  var received: UInt64 = 0
  var signatureSize = 0
  var hash = SHA256()
  var done = false
  /// The bytes the step under way may still take.
  var allowance = UInt64.max
  /// Continued from a checkpoint, and not yet held to the system the next
  /// step runs on.
  var unconfirmed = false
  /// The root the slot held when this download chose its edition.
  var held = Digest256.zero
  /// The staging memory written since `stagedBytesStored()`.
  var unstoredFrom = Int.max
  var unstoredTo = 0
  /// The edition being downloaded; nil until a step chooses it.
  public private(set) var edition: TrainEdition? = nil
  /// Bytes from the start of the staging memory that a resumed checkpoint
  /// covers: everything before the artifact under way and the bytes of it the
  /// checkpoint counts. Zero for a download that did not come from one.
  public private(set) var persistedPrefixBytes = 0
  /// The authenticated manifest, once the signature has been checked.
  public private(set) var manifest: TrainManifest? = nil
  /// The digest of the authenticated manifest's record, taken when it was
  /// accepted. A revalidating step compares the served record against it:
  /// equality means the train was not replaced and the artifacts already
  /// verified are still bound by it (UP-070).
  var heldManifestDigest = Digest256.zero
  /// The next step re-fetches the manifest and its signature before taking
  /// the artifact up again: the corruption or truncation the last step
  /// reported is what a republication of the source looks like as well, and
  /// a train replaced under this download is served once, not `refetches`
  /// times against the old manifest's digests (UP-070).
  var revalidating = false
  /// The artifact whose refusal started the revalidation; when the served
  /// manifest is the one already held, the transfer continues at it with
  /// every artifact before it kept.
  var resumeArtifact: TrainArtifact = .bootSet
  /// The authenticated manifest of the last train this download completed.
  ///
  /// Completion evidence survives `restart`: `abandonTrainDownload` erases
  /// the transfer after installation, while the lifecycle service still
  /// needs the signed train facts to perform the switch the installation
  /// chose. The value is replaced only when another download completes, so
  /// it is meaningful with an install outcome of the round that completed
  /// it, never as evidence that a download under way is complete.
  public private(set) var completedManifest: TrainManifest? = nil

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

  /// The range of the staging memory that steps wrote and the service has
  /// not stored yet: what it stores before it stores a checkpoint, so that
  /// a record never speaks of bytes that are not there. Empty when there is
  /// nothing to store.
  public var unstored: Range<Int> {
    unstoredFrom < unstoredTo ? unstoredFrom..<unstoredTo : 0..<0
  }

  /// The service stored `unstored`.
  public mutating func stagedBytesStored() {
    unstoredFrom = Int.max
    unstoredTo = 0
  }

  /// Whether the last step ended because it had taken the bytes it was
  /// allowed, and not because the transfer stopped.
  public var budgetSpent: Bool { allowance == 0 }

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
    unconfirmed = false
    persistedPrefixBytes = 0
    revalidating = false
    heldManifestDigest = .zero
  }

  /// Answer a post-manifest artifact's refusal by revalidating the train
  /// before anything is fetched again (UP-070): the bytes of a train the
  /// source replaced never match the manifest this download holds, so
  /// fetching the artifact again without asking whether the train is still
  /// the one published would cost the whole artifact for every refetch and
  /// never succeed. The manifest stays in `manifest`, so the round counts
  /// the refusal as one to recover from rather than dropping the download;
  /// the next step fetches the manifest and its signature first.
  private mutating func revalidateAfter(_ refused: TrainArtifact) {
    revalidating = true
    resumeArtifact = refused
    begin(.manifest)
  }

  private static let checkpointMagic: UInt64 = 0x5043_4454  // "TDCP"
  private static let checkpointRevision: UInt64 = 1

  /// Write the download's progress into the first
  /// `trainDownloadCheckpointBytes` of `bytes`; false, with nothing written,
  /// when there is less room. The service stores the record beside the
  /// staging memory after the staged bytes it speaks of are stored, between
  /// steps (`advance(…budget:)` bounds a step). The cost does not depend on
  /// how much has been downloaded.
  public func checkpoint(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard bytes.count >= trainDownloadCheckpointBytes else { return false }
    let delta: Bool
    if case .delta = edition { delta = true } else { delta = false }
    // A revalidation that has not overwritten the staged manifest yet is
    // recorded as the artifact it answers, with the high bit set: the bytes
    // before it are whole and verified, so the continuation revalidates the
    // train and then costs only that artifact (UP-070). A revalidation
    // already inside the manifest or the signature is recorded as it
    // stands, which no continuation takes up, as one taken before the
    // manifest was authenticated is.
    let cleanRevalidation = revalidating && artifact == .manifest && received == 0
    putLittle(bytes, at: 0, count: 4, value: Self.checkpointMagic)
    putLittle(bytes, at: 4, count: 1, value: Self.checkpointRevision)
    putLittle(
      bytes, at: 5, count: 1,
      value: UInt64((cleanRevalidation ? resumeArtifact : artifact).rawValue)
        | (cleanRevalidation ? 0x80 : 0))
    putLittle(bytes, at: 6, count: 1, value: delta ? 1 : 0)
    putLittle(bytes, at: 7, count: 1, value: done ? 1 : 0)
    putLittle(bytes, at: 8, count: 8, value: received)
    putLittle(bytes, at: 16, count: 8, value: UInt64(signatureSize))
    held.write(into: bytes, at: 24)
    hash.save(into: bytes, at: 56)
    let staged = UnsafeRawBufferPointer(rebasing: staging[0..<trainManifestBytes])
    (manifest == nil ? Digest256.zero : SHA256.hash(staged)).write(into: bytes, at: 160)
    SHA256.hash(UnsafeRawBufferPointer(rebasing: bytes[0..<192])).write(into: bytes, at: 192)
    return true
  }

  /// Continue the download whose progress `checkpoint` records and whose
  /// bytes `staging` still holds. Nil when `staging` cannot hold a manifest
  /// and its signature.
  ///
  /// Nothing in the record or the staging memory is trusted. The staged
  /// manifest is authenticated again, and the sizes that bound the rest are
  /// its signed ones. The bytes of the artifact under way are not read
  /// again: its hash continues from the record, and the artifact is held to
  /// the signed digest when it ends, so a record that is not what was
  /// written costs that artifact's transfer and nothing else. Staged bytes
  /// that are no longer what was downloaded are found by `installTrain`,
  /// which checks every staged artifact against the manifest itself before
  /// it changes anything; `stagedBytesRefused` then has them fetched
  /// again. A record that is damaged,
  /// of another revision, of a download that had not authenticated its
  /// manifest, or not of the manifest staged gives a download that starts
  /// with the manifest. The first step holds what was continued to the
  /// system it runs on, and starts again when the train is no longer newer
  /// than what runs, is for the slot the system now runs from, or extends a
  /// snapshot the inactive slot no longer holds.
  public init?<A: TrainAuthority>(
    staging: UnsafeMutableRawBufferPointer, resuming checkpoint: UnsafeRawBufferPointer,
    authority: borrowing A
  ) {
    self.init(staging: staging)
    guard checkpoint.count >= trainDownloadCheckpointBytes,
      littleWord(checkpoint, at: 0, count: 4) == Self.checkpointMagic,
      littleWord(checkpoint, at: 4, count: 1) == Self.checkpointRevision,
      SHA256.hash(UnsafeRawBufferPointer(rebasing: checkpoint[0..<192]))
        == Digest256(checkpoint, at: 192)
    else { return }
    // The high bit of the artifact marks a revalidation that had not
    // overwritten the staged manifest yet (UP-070): what follows is the
    // artifact it answered, and the continuation revalidates the train
    // before fetching it again.
    let stageBits = littleWord(checkpoint, at: 5, count: 1)
    guard let stage = TrainArtifact(rawValue: UInt8(stageBits & 0x7f)),
      stage == .bootSet || stage == .bootSetSignature || stage == .delta
    else { return }
    let resumingRevalidation = (stageBits & 0x80) != 0
    let size = littleWord(checkpoint, at: 16, count: 8)
    guard size > 0, size <= UInt64(trainSignatureCapacity) else { return }
    let bytes = UnsafeRawBufferPointer(rebasing: staging[0..<trainManifestBytes])
    let signature = UnsafeRawBufferPointer(
      rebasing: staging[trainManifestBytes..<(trainManifestBytes + Int(size))])
    guard SHA256.hash(bytes) == Digest256(checkpoint, at: 160),
      authority.manifestAuthentic(bytes, signature: signature),
      let decoded = TrainManifest(decoding: bytes)
    else { return }
    let room = UInt64(staging.count - bootSetOffset)
    guard decoded.bootSetSize <= room,
      decoded.bootSetSignatureSize <= room - decoded.bootSetSize,
      decoded.deltaSize <= room - decoded.bootSetSize - decoded.bootSetSignatureSize
    else { return }
    let root = Digest256(checkpoint, at: 24)
    let delta = littleWord(checkpoint, at: 6, count: 1) == 1
    let finished = littleWord(checkpoint, at: 7, count: 1) == 1
    let taken = littleWord(checkpoint, at: 8, count: 8)
    let limit: UInt64
    switch stage {
    case .bootSet: limit = decoded.bootSetSize
    case .bootSetSignature: limit = decoded.bootSetSignatureSize
    default: limit = decoded.deltaSize
    }
    let state = SHA256(restoring: checkpoint, at: 56)
    // The edition is the one the manifest was accepted for, and the hash is
    // of exactly the bytes the record says were taken.
    guard decoded.baseRoot == (delta ? root : .zero), !(delta && root.isZero),
      taken <= limit, state.count == taken,
      !finished || (stage == .delta && taken == limit)
    else { return }
    signatureSize = Int(size)
    manifest = decoded
    completedManifest = finished ? decoded : nil
    held = root
    edition = delta ? .delta(from: root) : .wholeImage
    // A revalidating record was written before the staged manifest was
    // overwritten, so it has no bytes of its own taken: the artifact it
    // answers is fetched only after the manifest is asked again, which
    // `heldManifestDigest` still compares against what is staged.
    revalidating = resumingRevalidation
    resumeArtifact = stage
    artifact = resumingRevalidation ? .manifest : stage
    received = taken
    hash = state
    done = finished
    unconfirmed = true
    heldManifestDigest = SHA256.hash(bytes)
    persistedPrefixBytes = region(stage).lowerBound + Int(taken)
  }

  /// Take up what the installation of this completed download refused
  /// (`applyDownloadedTrain`). True when the refusal is of the staged bytes,
  /// which are then not what was downloaded: the next step fetches the
  /// system image again when it was the one refused, the boot set and what
  /// follows it when that was, and everything when the manifest was. False,
  /// with the download as it is, for a refusal of the train itself, which
  /// fetching it again would not change.
  public mutating func stagedBytesRefused(_ refusal: TrainInstallRefusal) -> Bool {
    guard done else { return false }
    switch refusal {
    case .deltaCorrupt:
      begin(.delta)
    case .bootSetCorrupt:
      begin(.bootSet)
    case .manifestMalformed, .manifestSignature:
      restart()
      return true
    default:
      return false
    }
    done = false
    return true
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
      guard allowance > 0 else { return .interrupted(artifact, offset: received) }
      // Two-argument `min`: the variadic one builds an array, which kernel
      // code cannot allocate.
      let want = Int(min(min(UInt64(chunk), limit - received), allowance))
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
      if start < unstoredFrom { unstoredFrom = start }
      if start + count > unstoredTo { unstoredTo = start + count }
      received += UInt64(count)
      allowance -= UInt64(count)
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
  /// began with starts the download again, unless the root is the one the
  /// train being downloaded builds.
  ///
  /// `budget` is the most bytes the step takes from the transport before it
  /// returns `.interrupted` with the transfer still sound, so that the
  /// service can store what was staged and a checkpoint of it
  /// (`checkpoint(into:)`) at intervals of its choosing.
  public mutating func advance<T: TrainTransport, A: TrainAuthority>(
    transport: inout T, authority: borrowing A, running: RunningSystem, holding: Digest256?,
    chunk: Int, budget: UInt64 = .max
  ) -> TrainDownloadStep {
    advance(
      transport: &transport, authority: authority, drivers: NoRequiredDrivers(),
      running: running, holding: holding, chunk: chunk, budget: budget)
  }

  /// The same step for a system with built-in devices: `drivers` is the
  /// DeviceKit manager's report of the drivers they require. A train whose
  /// Driver API window excludes one of them (§33.3) is refused as
  /// `.driverBlocks` when its manifest has been authenticated, so a train
  /// the installation would refuse for a driver is not downloaded. A
  /// download continued from a checkpoint is held to the drivers as they
  /// are now.
  public mutating func advance<T: TrainTransport, A: TrainAuthority, D: RequiredDriverInventory>(
    transport: inout T, authority: borrowing A, drivers: borrowing D, running: RunningSystem,
    holding: Digest256?, chunk: Int, budget: UInt64 = .max
  ) -> TrainDownloadStep {
    let slot = otherSlot(running.slot)
    return advance(
      transport: &transport, authority: authority, drivers: drivers, slot: slot,
      after: running.train, holding: holding ?? .zero, replaceable: running.imageSlot != slot,
      chunk: chunk, budget: budget)
  }

  /// Continue the download of the train recovery reinstalls or repairs
  /// `slot` with (§30.3). Recovery runs neither slot's train, so the train
  /// need not be newer than anything; it must be the one published for
  /// `slot`, with its whole system image. Everything else is as for an
  /// update.
  public mutating func advance<T: TrainTransport, A: TrainAuthority>(
    transport: inout T, authority: borrowing A, restoring slot: BootSlot, chunk: Int,
    budget: UInt64 = .max
  ) -> TrainDownloadStep {
    advance(
      transport: &transport, authority: authority, drivers: NoRequiredDrivers(), slot: slot,
      after: nil, holding: .zero, replaceable: true, chunk: chunk, budget: budget)
  }

  private mutating func advance<T: TrainTransport, A: TrainAuthority, D: RequiredDriverInventory>(
    transport: inout T, authority: borrowing A, drivers: borrowing D, slot: BootSlot,
    after: TarwinTrainVersion?, holding: Digest256, replaceable: Bool, chunk: Int,
    budget: UInt64
  ) -> TrainDownloadStep {
    guard chunk > 0, budget > 0 else { return .refused(.transportFault(artifact)) }
    allowance = budget
    // The slot holds another snapshot than the download began with. When it
    // is the one this train builds, an installation of the train published
    // it and then failed or was cut; the installation takes it up from
    // there (`SystemSnapshotStart.present`), with the bytes staged here.
    if edition != nil, holding != held, manifest?.targetRoot != holding { restart() }
    if unconfirmed {
      // What a checkpoint continued was accepted for the system as it was
      // then. When it would not be accepted now, the download starts again
      // and the manifest is judged as any other.
      unconfirmed = false
      if let manifest {
        let stale = after.map { !$0.precedes(manifest.train) } ?? false
        let blocked = driverBlocking(train: manifest.train, inventory: drivers) != nil
        if stale || blocked || manifest.slot != slot || (edition == .wholeImage && !replaceable)
        {
          restart()
        }
      }
    }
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
      if let driver = driverBlocking(train: decoded.train, inventory: drivers) {
        restart()
        return .refused(.driverBlocks(driver))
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
      // The record's digest is held before anything else is: a step that
      // revalidates after a refusal compares the served record against it
      // (UP-070). When it is the record already held, the train was not
      // replaced and the artifacts verified before the refused one are
      // still bound by its digests, so the transfer continues at the
      // refused artifact; when it is another, the train under way is the
      // one the source publishes now and every artifact is fetched for it.
      let unchanged = revalidating && SHA256.hash(bytes) == heldManifestDigest
      heldManifestDigest = SHA256.hash(bytes)
      manifest = decoded
      revalidating = false
      begin(unchanged ? resumeArtifact : .bootSet)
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
        if case .refused = stop { revalidateAfter(.bootSet) }
        return stop
      }
      let sum = hash
      guard sum.finish() == manifest.bootSetDigest else {
        revalidateAfter(.bootSet)
        return .refused(.corrupt(.bootSet))
      }
      begin(.bootSetSignature)
    }
    if artifact == .bootSetSignature {
      if let stop = fill(
        &transport, base: region(.bootSetSignature).lowerBound,
        limit: manifest.bootSetSignatureSize, chunk: chunk, exact: true)
      {
        if case .refused = stop { revalidateAfter(.bootSetSignature) }
        return stop
      }
      let sum = hash
      guard sum.finish() == manifest.bootSetSignatureDigest else {
        revalidateAfter(.bootSetSignature)
        return .refused(.corrupt(.bootSetSignature))
      }
      begin(.delta)
    }
    if let stop = fill(
      &transport, base: region(.delta).lowerBound, limit: manifest.deltaSize, chunk: chunk,
      exact: true)
    {
      if case .refused = stop { revalidateAfter(.delta) }
      return stop
    }
    let sum = hash
    guard sum.finish() == manifest.deltaDigest else {
      revalidateAfter(.delta)
      return .refused(.corrupt(.delta))
    }
    completedManifest = manifest
    done = true
    return .complete
  }
}

/// The inventory of a step that is given none: recovery, which restores a
/// slot whatever its drivers, and a system without built-in devices.
struct NoRequiredDrivers: RequiredDriverInventory {
  var requiredDriverCount: Int { 0 }
  func requiredDriver(at index: Int) -> RequiredDriver {
    RequiredDriver(identifier: 0, api: .first)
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
