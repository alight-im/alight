import Tarboot
import TarwinBoot
import TarwinSecurity
import TarwinTrainSigning
import TarwinUpdate
import TarwinUpdateAuthority

// The release side of Tarwin §29.1: publishing a train. "A train is
// published with a boot set for each of the slots A and B", and a device asks
// for it "by the root of the snapshot the inactive slot holds", taking "the
// train's whole system image when no delta from that snapshot is published".
// `publishTrain` writes every object of that, under the names
// `HttpTrainSource` asks a server for and `EspTrainSource` opens on carried
// media (decisions UP-036, UP-040, UP-043):
//
//   BOOT-A.TIR  BOOT-A.SIG  BOOT-B.TIR  BOOT-B.SIG     the boot sets
//   TRAIN-A.MAN TRAIN-A.SIG IMAGE-A.TDL (and -B)       the whole image
//   FROM-<root>/TRAIN-A.MAN TRAIN-A.SIG IMAGE-A.TDL    the delta from <root>
//
// Nothing is written until the device's own verification has accepted the
// boot sets, and each edition's manifests are written last, after their
// signatures, so a train a device can see is one it can take whole
// (decision UP-052).

/// Where a published train's objects go: a directory a server serves, or the
/// `\EFI\TARWIN\TRAIN` directory of carried media. Paths are relative, with
/// `/` between a `FROM-<root>` directory and an object's name.
public protocol TrainPublishSink {
  /// Start the object at `path`, replacing one already there. The object
  /// becomes visible under its name at `end`, whole.
  mutating func begin(_ path: String) -> Bool
  /// The next bytes of the object begun.
  mutating func append(_ bytes: UnsafeRawBufferPointer) -> Bool
  mutating func end() -> Bool
  /// Drop the object begun and not ended: nothing of it stays, under its
  /// name or beside it. Called when a publication stops inside an object.
  mutating func abandon()
  /// Make `path` an object with the bytes of `existing`, which was ended.
  mutating func alias(_ path: String, of existing: String) -> Bool
  /// Withdraw every manifest a device could start a train from and every
  /// edition directory of an earlier publication. Objects the new train is
  /// about to replace may stay; what must not stay is a signed manifest of
  /// one train beside boot sets of another, or a delta edition this
  /// publication does not carry. False when the sink cannot promise that.
  mutating func withdrawTrain() -> Bool
}

/// What a release holds when it publishes a train, besides the system image.
public struct TrainRelease {
  public var train: TarwinBoot.TarwinTrainVersion
  /// The bytes of `TARWIN-CHANGES.md` (§33.6): the train is published only
  /// when the log records it, and the trains the manifest lists are the
  /// log's (§33.4).
  public var changes: [UInt8]
  /// The boot set archives built for slot A and for slot B (§6.3).
  public var bootSetA: [UInt8]
  public var bootSetB: [UInt8]
  /// The digest of the system-call table LibTessera of this train is built
  /// against (`runningSystemCallTable` of the train's build, §33.2).
  public var systemCallTable: Digest256
  /// A manifest of the train before this one as it was published, for any
  /// slot and edition: §29.2's "whether its kernel and LibTessera's
  /// system-call table differ from the previous train's" is answered from
  /// it. Nil only for a train the change log records nothing before.
  public var previousManifest: [UInt8]?
  /// The detached signature `previousManifest` was published with. The
  /// publisher authenticates the pair exactly as a device does before any
  /// fact of the manifest is used, because that pair decides whether a live
  /// update is safe; unsigned bytes of release machinery are not authority.
  public var previousManifestSignature: [UInt8]?
  /// The train updates platform firmware, or `tarboot` (§29.3).
  public var firmwareChanged: Bool
  public var tarbootChanged: Bool
  /// The class the signer's root is enrolled as on the installations the
  /// train is for: Tessera's release key, or a user's platform key (§25.5).
  public var signerClass: BootSignerClass
  /// The boot-storage driver members `tarboot` requires of a boot set on
  /// those installations, in load order.
  public var bootDrivers: [String]
  /// The instant, in seconds since the Unix epoch, the signatures are
  /// checked at before anything is written.
  public var instant: Int64

  public init(
    train: TarwinBoot.TarwinTrainVersion, changes: [UInt8], bootSetA: [UInt8], bootSetB: [UInt8],
    systemCallTable: Digest256, previousManifest: [UInt8]?,
    previousManifestSignature: [UInt8]? = nil, firmwareChanged: Bool = false,
    tarbootChanged: Bool = false, signerClass: BootSignerClass, bootDrivers: [String],
    instant: Int64
  ) {
    self.train = train
    self.changes = changes
    self.bootSetA = bootSetA
    self.bootSetB = bootSetB
    self.systemCallTable = systemCallTable
    self.previousManifest = previousManifest
    self.previousManifestSignature = previousManifestSignature
    self.firmwareChanged = firmwareChanged
    self.tarbootChanged = tarbootChanged
    self.signerClass = signerClass
    self.bootDrivers = bootDrivers
    self.instant = instant
  }
}

public enum TrainPublishRefusal: Equatable {
  /// The change log does not record the train as §33.6 requires.
  case changeLog(ChangeLogFinding)
  /// The log records a train before this one and no authenticated manifest
  /// and detached signature of that train was given, or the manifest is of
  /// another train.
  case previousTrain
  /// The signer's class signs no train (device and developer chains).
  case signerClass
  /// The system image is not a TRFS volume with a published snapshot, or
  /// could not be read.
  case systemImage
  /// The base at this index is not a volume whose snapshot the system
  /// image extends: it is unmountable, or a sector it holds differs.
  case base(Int)
  /// More base volumes were offered than the train window a device can
  /// carry. The release chooses which recent bases stay in the window; the
  /// publisher never silently drops one or pays an unbounded edition count.
  case deltaBaseLimit
  /// The boot set for this slot could not be signed, or a device would
  /// refuse it: it does not authenticate as `tarboot` authenticates one,
  /// names another slot, or authenticates another system image.
  case bootSet(BootSlot)
  /// The kernel image of this slot's boot set does not carry its own
  /// signature by the boot set's signer (`tarboot` refuses it at boot and
  /// the running kernel at a soft reboot).
  case kernelImage(BootSlot)
  /// The two boot sets differ in security version or in kernel image: they
  /// are not one train.
  case bootSetsDiffer
  /// A manifest could not be made or signed, or its signature does not
  /// verify as a device verifies it.
  case manifest
  /// The sink refused this object.
  case write(String)
  /// The sink could not withdraw the earlier publication's manifests and
  /// editions, so overwriting it might leave a manifest of one train beside
  /// objects of another.
  case withdraw
}

/// A train as it was published.
public struct PublishedTrain: Equatable {
  public var train: TarwinBoot.TarwinTrainVersion
  /// The root of the train's system snapshot.
  public var systemRoot: Digest256
  /// What the manifests record for §29.2.
  public var kernelChanged: Bool
  public var securityVersion: UInt64
  /// The snapshots a delta was published from, in the order of the bases
  /// given; a base that holds the train's own snapshot or none has no delta.
  public var deltaBases: [Digest256]
  /// The bytes of the whole system image's stream, and of all deltas.
  public var wholeImageBytes: UInt64
  public var deltaBytes: UInt64
}

public enum TrainPublication: Equatable {
  case published(PublishedTrain)
  case refused(TrainPublishRefusal)
}

/// The directory a delta from the snapshot `root` is published in: the name
/// `HttpTrainSource` asks for.
public func trainEditionDirectory(from root: Digest256) -> String {
  var name = "FROM-"
  for index in 0..<32 {
    let byte = root.byte(index)
    for nibble in [byte >> 4, byte & 15] {
      name.unicodeScalars.append(Unicode.Scalar(nibble < 10 ? 0x30 + nibble : 0x57 + nibble))
    }
  }
  return name
}

private struct EnrolledSigner: EnrolledSigningRoots {
  let root: [UInt8]
  let signer: BootSignerClass
  func signerClass(ofRoot candidate: UnsafeRawBufferPointer) -> BootSignerClass? {
    candidate.elementsEqual(root) ? signer : nil
  }
}

private func sha256(_ bytes: [UInt8]) -> Digest256 { bytes.withUnsafeBytes { TarwinUpdate.SHA256.hash($0) } }

private func slotLetter(_ slot: BootSlot) -> String { slot == .a ? "A" : "B" }

/// Run `body` with the authority of an installation that enrolled `root` as
/// `signer`: the verification a device makes of what is about to be written.
private func withDeviceAuthority<R>(
  root: [UInt8], release: TrainRelease, signatureBytes: Int,
  _ body: (borrowing PlatformTrainAuthority<EnrolledSigner>) -> R
) -> R? {
  let work = UnsafeMutableRawBufferPointer.allocate(
    byteCount: platformTrainAuthorityWorkBytes(signatureBytes: signatureBytes), alignment: 8)
  defer { work.deallocate() }
  let names = release.bootDrivers.map { name -> UnsafeRawBufferPointer in
    let copy = UnsafeMutableRawBufferPointer.allocate(byteCount: max(name.utf8.count, 1), alignment: 1)
    copy.copyBytes(from: name.utf8)
    return UnsafeRawBufferPointer(rebasing: copy[0..<name.utf8.count])
  }
  defer { names.forEach { UnsafeMutableRawBufferPointer(mutating: $0).deallocate() } }
  // No certificate is revoked for a train that is being published.
  var list = [UInt8](repeating: 0, count: 20)
  list.replaceSubrange(
    0..<7, with: [0x54, 0x52, 0x56, 0x31, release.train.year, release.train.month, release.train.week])
  return list.withUnsafeBytes { list -> R? in
    names.withUnsafeBufferPointer { policy -> R? in
      guard let revocations = RevocationWireList(list),
        let authority = PlatformTrainAuthority(
          roots: EnrolledSigner(root: root, signer: release.signerClass),
          trust: release.signerClass == .userPlatform ? .standard : .certified,
          revocations: revocations, now: release.instant, securityFloor: 0, bootDrivers: policy,
          work: work)
      else { return nil }
      return body(authority)
    }
  }
}

/// A boot set as a device's verification left it.
private enum CheckedBootSet {
  case claims(BootSetClaims)
  case refused(TrainPublishRefusal)
}

/// A snapshot the system image extends, and where its sectors end.
private struct Edition {
  var extent: SystemDeltaExtent
  var directory: String
}

/// Publish `release` with the system image on `system` into `sink`.
///
/// `system` is the TRFS volume the release built: its published snapshot is
/// the train's. Each of `bases` is the system volume of an earlier train as
/// devices hold it; a delta is published from every one whose snapshot the
/// image extends by appended sectors, and a base that is not such a volume
/// refuses the publication, since a delta applied over other sectors would
/// publish a root whose records point at the wrong data. At most the 52
/// trains of the signed train window may be offered as delta bases: release
/// machinery chooses that bounded set explicitly rather than publishing an
/// edition for every volume it happens to retain. The whole image is always
/// published.
///
/// Costs: every sector of a base is read once and compared with the image's,
/// and every sector an edition carries is read once and written once; no
/// image or delta is held in memory.
public func publishTrain<System: SectorMedia, Base: SectorMedia, Sink: TrainPublishSink>(
  _ release: TrainRelease, system: System, bases: [Base], signer: TrainSigningIdentity,
  into sink: inout Sink
) -> TrainPublication {
  // The train and the trains before it, as the log records them.
  let finding = release.changes.withUnsafeBytes { checkChangeLog($0, required: release.train) }
  guard case .conforming = finding else { return .refused(.changeLog(finding)) }
  guard
    let window = release.changes.withUnsafeBytes({
      changeLogTrainWindow($0, endingAt: release.train)
    }), window.current == release.train
  else { return .refused(.changeLog(finding)) }
  guard trainSignerAdmitted(release.signerClass, trust: .standard) else {
    return .refused(.signerClass)
  }
  guard bases.count <= TrainWindow.capacity else { return .refused(.deltaBaseLimit) }

  // §29.2: what the previous train's kernel and system-call table were.
  // Those facts decide whether live activation is safe, so they are read
  // only from a manifest and detached signature authenticated exactly as a
  // device authenticates them. A corrupted or substituted release input is
  // refused before it can turn a kernel-changing train into a live update.
  var previous: TrainManifest? = nil
  if let before = window.previous {
    guard let bytes = release.previousManifest,
      let signature = release.previousManifestSignature,
      !signature.isEmpty, signature.count <= trainSignatureCapacity
    else { return .refused(.previousTrain) }
    let authentic = withDeviceAuthority(
      root: signer.root, release: release, signatureBytes: signature.count
    ) { authority in
      bytes.withUnsafeBytes { manifest in
        signature.withUnsafeBytes { authority.manifestAuthentic(manifest, signature: $0) }
      }
    }
    guard authentic == true,
      let decoded = bytes.withUnsafeBytes({ TrainManifest(decoding: $0) }), decoded.train == before
    else { return .refused(.previousTrain) }
    previous = decoded
  }

  // The system image, and the snapshots it is offered from.
  let scratch = UnsafeMutableRawBufferPointer.allocate(
    byteCount: 2 * systemSectorBytes, alignment: 8)
  defer { scratch.deallocate() }
  let first = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<systemSectorBytes])
  let second = UnsafeMutableRawBufferPointer(rebasing: scratch[systemSectorBytes...])
  guard let target = systemVolumeState(system, scratch: first), !target.root.isZero else {
    return .refused(.systemImage)
  }
  let whole = SystemDeltaExtent(
    baseRoot: .zero, baseTail: 2, targetRoot: target.root, targetHead: target.head,
    targetTail: target.tail)
  guard whole.byteCount != nil else { return .refused(.systemImage) }
  var editions = [Edition(extent: whole, directory: "")]
  for (index, base) in bases.enumerated() {
    guard let state = systemVolumeState(base, scratch: first) else { return .refused(.base(index)) }
    // An empty volume takes the whole image; a volume that already holds
    // the train's snapshot needs nothing.
    if state.root.isZero || state.root == target.root { continue }
    if editions.contains(where: { $0.extent.baseRoot == state.root }) { continue }
    let extent = SystemDeltaExtent(
      baseRoot: state.root, baseTail: state.tail, targetRoot: target.root,
      targetHead: target.head, targetTail: target.tail)
    guard extent.byteCount != nil else { return .refused(.base(index)) }
    var sector: UInt64 = 2
    while sector < state.tail {
      guard base.read(sector, into: first), system.read(sector, into: second) else {
        return .refused(.base(index))
      }
      var difference: UInt64 = 0
      var at = 0
      while at < systemSectorBytes {
        difference |=
          first.loadUnaligned(fromByteOffset: at, as: UInt64.self)
          ^ second.loadUnaligned(fromByteOffset: at, as: UInt64.self)
        at += 8
      }
      guard difference == 0 else { return .refused(.base(index)) }
      sector += 1
    }
    editions.append(
      Edition(extent: extent, directory: trainEditionDirectory(from: state.root) + "/"))
  }

  // The boot sets, signed and then held to what a device holds them to.
  guard let signatureA = signer.sign(bootSet: release.bootSetA) else {
    return .refused(.bootSet(.a))
  }
  guard let signatureB = signer.sign(bootSet: release.bootSetB) else {
    return .refused(.bootSet(.b))
  }
  let sets: [(slot: BootSlot, archive: [UInt8], signature: [UInt8])] = [
    (.a, release.bootSetA, signatureA), (.b, release.bootSetB, signatureB),
  ]
  var claims: [BootSetClaims] = []
  for set in sets {
    let checked = withDeviceAuthority(
      root: signer.root, release: release, signatureBytes: set.signature.count
    ) { authority -> CheckedBootSet in
      set.archive.withUnsafeBytes { archive in
        set.signature.withUnsafeBytes { signature in
          let objects = BootSetObjects(archive: archive, signature: signature)
          guard let found = authority.authenticateBootSet(objects), found.slot == set.slot,
            found.systemRoot == target.root, found.kernel != nil,
            let image = kernelImage(ofBootSet: archive)
          else { return .refused(.bootSet(set.slot)) }
          let kernel = UnsafeRawBufferPointer(
            rebasing: archive[image.offset..<(image.offset + image.size)])
          guard authority.kernelImageSigned(kernel: kernel, bootSet: objects) else {
            return .refused(.kernelImage(set.slot))
          }
          return .claims(found)
        }
      }
    }
    switch checked {
    case .some(.claims(let found)): claims.append(found)
    case .some(.refused(let refusal)): return .refused(refusal)
    case .none: return .refused(.bootSet(set.slot))
    }
  }
  guard claims[0].securityVersion == claims[1].securityVersion, claims[0].kernel == claims[1].kernel,
    let kernelDigest = claims[0].kernel
  else { return .refused(.bootSetsDiffer) }
  let kernelChanged =
    previous.map {
      $0.kernelDigest != kernelDigest || $0.systemCallTable != release.systemCallTable
    } ?? true

  // Everything a device would refuse has been refused. Before the first
  // object is replaced, withdraw every manifest and edition of a publication
  // already in the sink: a manifest of that train names its boot sets by
  // digest, and an edition this publication does not carry is absent, not a
  // stale signed train of another shape. A device that asks meanwhile finds
  // no train and tries again rather than downloading objects of two trains.
  guard sink.withdrawTrain() else { return .refused(.withdraw) }

  // The boot sets first: every edition's manifest names them.
  func write(_ path: String, _ bytes: [UInt8]) -> Bool {
    guard sink.begin(path) else { return false }
    guard bytes.withUnsafeBytes({ sink.append($0) }), sink.end() else {
      sink.abandon()
      return false
    }
    return true
  }
  for set in sets {
    let archive = "BOOT-\(slotLetter(set.slot)).TIR"
    let signature = "BOOT-\(slotLetter(set.slot)).SIG"
    guard write(archive, set.archive) else { return .refused(.write(archive)) }
    guard write(signature, set.signature) else { return .refused(.write(signature)) }
  }

  var published = PublishedTrain(
    train: release.train, systemRoot: target.root, kernelChanged: kernelChanged,
    securityVersion: claims[0].securityVersion, deltaBases: [], wholeImageBytes: 0, deltaBytes: 0)
  for edition in editions {
    // The image: the header, then the sectors the edition adds, hashed as
    // they pass. The head record among them is held to the root.
    let image = edition.directory + "IMAGE-A.TDL"
    guard sink.begin(image) else { return .refused(.write(image)) }
    let header = UnsafeMutableRawBufferPointer(rebasing: first[0..<systemDeltaHeaderBytes])
    guard edition.extent.writeHeader(into: header) else {
      sink.abandon()
      return .refused(.systemImage)
    }
    var hash = TarwinUpdate.SHA256()
    hash.update(UnsafeRawBufferPointer(header))
    guard sink.append(UnsafeRawBufferPointer(header)) else {
      sink.abandon()
      return .refused(.write(image))
    }
    var sector = edition.extent.baseTail
    while sector < edition.extent.targetTail {
      guard system.read(sector, into: second) else {
        sink.abandon()
        return .refused(.systemImage)
      }
      let bytes = UnsafeRawBufferPointer(second)
      if sector == edition.extent.targetHead, TarwinUpdate.SHA256.hash(bytes) != target.root {
        sink.abandon()
        return .refused(.systemImage)
      }
      hash.update(bytes)
      guard sink.append(bytes) else {
        sink.abandon()
        return .refused(.write(image))
      }
      sector += 1
    }
    guard sink.end() else {
      sink.abandon()
      return .refused(.write(image))
    }
    let imageB = edition.directory + "IMAGE-B.TDL"
    guard sink.alias(imageB, of: image) else { return .refused(.write(imageB)) }
    let imageDigest = hash.finish()
    guard let imageBytes = edition.extent.byteCount else { return .refused(.systemImage) }

    // The manifests, each signed and its signature verified as a device
    // verifies it. Both signatures are written before either manifest, and
    // a manifest is what a device asks for first.
    var records: [(slot: BootSlot, manifest: [UInt8], signature: [UInt8])] = []
    for set in sets {
      guard
        let manifest = TrainManifest(
          window: window, slot: set.slot, kernelChanged: kernelChanged,
          firmwareChanged: release.firmwareChanged, tarbootChanged: release.tarbootChanged,
          securityVersion: claims[0].securityVersion, bootSetSize: UInt64(set.archive.count),
          bootSetDigest: sha256(set.archive), bootSetSignatureSize: UInt64(set.signature.count),
          bootSetSignatureDigest: sha256(set.signature), kernelDigest: kernelDigest,
          systemCallTable: release.systemCallTable, baseRoot: edition.extent.baseRoot,
          targetRoot: target.root, deltaSize: UInt64(imageBytes), deltaDigest: imageDigest)
      else { return .refused(.manifest) }
      var record = [UInt8](repeating: 0, count: trainManifestBytes)
      guard record.withUnsafeMutableBytes({ manifest.encode(into: $0) }) else {
        return .refused(.manifest)
      }
      switch signer.sign(manifest: record, changes: release.changes) {
      case .signed(let signature):
        let authentic = withDeviceAuthority(
          root: signer.root, release: release, signatureBytes: signature.count
        ) { authority in
          record.withUnsafeBytes { record in
            signature.withUnsafeBytes { authority.manifestAuthentic(record, signature: $0) }
          }
        }
        guard authentic == true else { return .refused(.manifest) }
        records.append((set.slot, record, signature))
      case .changeLog(let finding): return .refused(.changeLog(finding))
      default: return .refused(.manifest)
      }
    }
    for record in records {
      let path = edition.directory + "TRAIN-\(slotLetter(record.slot)).SIG"
      guard write(path, record.signature) else { return .refused(.write(path)) }
    }
    for record in records {
      let path = edition.directory + "TRAIN-\(slotLetter(record.slot)).MAN"
      guard write(path, record.manifest) else { return .refused(.write(path)) }
    }
    if edition.extent.baseRoot.isZero {
      published.wholeImageBytes = UInt64(imageBytes)
    } else {
      published.deltaBases.append(edition.extent.baseRoot)
      published.deltaBytes += UInt64(imageBytes)
    }
  }
  return .published(published)
}
