import TarwinBoot
import TarwinUpdate
import Testing

/// A train source that can drop the connection, deliver short reads and
/// damage bytes, and records what it was asked for.
struct ModelTransport: TrainTransport {
  var artifacts: [TrainArtifact: [UInt8]]
  /// Reads still served before the connection drops; nil for no drop.
  var readsBeforeDrop: Int?
  /// The most bytes one read delivers.
  var most = Int.max
  /// Flip a bit of this artifact's byte at this offset, this many times.
  var damage: (artifact: TrainArtifact, offset: Int, times: Int)?
  /// Claim this many more bytes than were asked for.
  var overrun = 0
  var requests: [(artifact: TrainArtifact, offset: UInt64, count: Int)] = []
  /// The edition `artifacts` are: the only one this source publishes unless
  /// `whole` holds the train with its whole system image as well.
  var edition: TrainEdition
  var whole: [TrainArtifact: [UInt8]]?
  /// The editions the download asked for, in order, without repeats.
  var asked: [TrainEdition] = []

  static func objects(_ fixture: TrainFixture) -> [TrainArtifact: [UInt8]] {
    [
      .manifest: fixture.manifest, .signature: fixture.signature, .bootSet: fixture.bootSet,
      .delta: fixture.delta, .bootSetSignature: fixture.bootSetSignature,
    ]
  }

  init(_ fixture: TrainFixture) {
    artifacts = ModelTransport.objects(fixture)
    edition =
      fixture.decoded.baseRoot.isZero ? .wholeImage : .delta(from: fixture.decoded.baseRoot)
  }

  mutating func ask(for edition: TrainEdition) {
    if asked.last != edition { asked.append(edition) }
  }

  /// What the edition asked for holds of `artifact`: the boot set is the
  /// same in every edition, everything else belongs to one.
  func published(_ artifact: TrainArtifact) -> [UInt8] {
    let now = asked.last ?? .wholeImage
    if now == edition || artifact == .bootSet || artifact == .bootSetSignature {
      return artifacts[artifact] ?? []
    }
    if now == .wholeImage, let whole { return whole[artifact] ?? [] }
    return []
  }

  mutating func read(
    _ artifact: TrainArtifact, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    if let left = readsBeforeDrop {
      if left == 0 { return nil }
      readsBeforeDrop = left - 1
    }
    let source = published(artifact)
    let start = min(Int(offset), source.count)
    let count = min(buffer.count, most, source.count - start)
    for i in 0..<count { buffer[i] = source[start + i] }
    if let hit = damage, hit.artifact == artifact, hit.times > 0, hit.offset >= start,
      hit.offset < start + count
    {
      buffer[hit.offset - start] ^= 0x20
      damage = (hit.artifact, hit.offset, hit.times - 1)
    }
    requests.append((artifact, offset, count))
    return count + overrun
  }

  /// Bytes delivered for `artifact` over the whole transfer.
  func delivered(_ artifact: TrainArtifact) -> Int {
    requests.filter { $0.artifact == artifact }.reduce(0) { $0 + $1.count }
  }
}

final class Staging {
  let memory: UnsafeMutableRawBufferPointer
  init(_ count: Int) { memory = .allocate(byteCount: count, alignment: 8) }
  deinit { memory.deallocate() }
}

@Suite struct TrainDownloadTests {
  func stagingSize(_ fixture: TrainFixture) -> Int {
    trainManifestBytes + trainSignatureCapacity + fixture.bootSet.count
      + fixture.bootSetSignature.count + fixture.delta.count
  }

  @Test func aDownloadStagesExactlyTheSignedArtifacts() {
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    transport.most = 1000
    #expect(Array(download.staged(.bootSet)).isEmpty)
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot, chunk: 4096)
        == .complete)
    #expect(download.isComplete)
    #expect(Array(download.staged(.manifest)) == fixture.manifest)
    #expect(Array(download.staged(.signature)) == fixture.signature)
    #expect(Array(download.staged(.bootSet)) == fixture.bootSet)
    #expect(Array(download.staged(.delta)) == fixture.delta)
  }

  @Test func anInterruptedDownloadResumesWithoutFetchingAByteTwice() {
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    transport.most = 700
    // Drop the connection after every third read until the train is whole.
    var interruptions = 0
    while true {
      transport.readsBeforeDrop = 3
      let step = download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot, chunk: 2048)
      if step == .complete { break }
      guard case .interrupted(let artifact, let offset) = step else {
        Issue.record("unexpected step \(step)")
        return
      }
      // The reported position is exactly what has been delivered so far.
      #expect(Int(offset) == transport.delivered(artifact))
      interruptions += 1
      guard interruptions < 100_000 else {
        Issue.record("no progress")
        return
      }
    }
    #expect(interruptions > 4)
    #expect(transport.delivered(.bootSet) == fixture.bootSet.count)
    #expect(transport.delivered(.delta) == fixture.delta.count)
    #expect(transport.delivered(.manifest) == fixture.manifest.count)
    // Every request continues where the previous one for that artifact ended.
    var next: [TrainArtifact: UInt64] = [:]
    for request in transport.requests {
      #expect(request.offset == next[request.artifact, default: 0])
      next[request.artifact] = request.offset + UInt64(request.count)
    }
    #expect(Array(download.staged(.bootSet)) == fixture.bootSet)
    #expect(Array(download.staged(.delta)) == fixture.delta)
  }

  @Test func anUnsignedManifestStopsTheDownloadBeforeAnythingElseIsFetched() {
    var fixture = makeFixture()
    fixture.signature[3] ^= 1
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot, chunk: 4096)
        == .refused(.manifestSignature))
    #expect(transport.delivered(.bootSet) == 0 && transport.delivered(.delta) == 0)
    #expect(download.manifest == nil && !download.isComplete)
  }

  @Test func aTrainThatIsNotNewerOrDoesNotFitIsRefusedBeforeItsPayloadIsFetched() {
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    var current = fixture.running
    current.train = fixture.decoded.train
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: current, holding: fixture.baseRoot,
        chunk: 4096)
        == .refused(.trainNotNewer))
    #expect(transport.delivered(.bootSet) == 0)

    var other = fixture
    other.retarget(fixture.running.slot)
    var wrong = TrainDownload(staging: staging.memory)!
    var otherTransport = ModelTransport(other)
    #expect(
      wrong.advance(
        transport: &otherTransport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot,
        chunk: 4096) == .refused(.wrongSlot))
    #expect(otherTransport.delivered(.bootSet) == 0)

    let small = Staging(stagingSize(fixture) - 1)
    var cramped = TrainDownload(staging: small.memory)!
    #expect(
      cramped.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot, chunk: 4096)
        == .refused(.stagingTooSmall))
    #expect(transport.delivered(.bootSet) == 0 && transport.delivered(.delta) == 0)
    #expect(TrainDownload(staging: UnsafeMutableRawBufferPointer(rebasing: small.memory[0..<64])) == nil)
  }

  @Test func damagedBytesAreRefusedAndTheTrainRevalidatedBeforeTheArtifactIsFetchedAgain() {
    // One damaged artifact costs its own transfer again, never the
    // artifacts verified before it; the manifest and its signature are
    // asked for once more first, because the damage is also what a
    // republication of the source looks like (UP-070). The revalidation is
    // bounded: the record and a signature, never the payload again.
    let fixture = makeFixture()
    for artifact in [TrainArtifact.bootSet, .bootSetSignature, .delta] {
      let staging = Staging(stagingSize(fixture))
      var download = TrainDownload(staging: staging.memory)!
      var transport = ModelTransport(fixture)
      let size = transport.artifacts[artifact]!.count
      transport.damage = (artifact, size / 2, 1)
      #expect(
        download.advance(
          transport: &transport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot,
          chunk: 4096) == .refused(.corrupt(artifact)))
      #expect(!download.isComplete && Array(download.staged(artifact)).isEmpty)
      let manifestReads = transport.delivered(.manifest)
      let signatureReads = transport.delivered(.signature)
      let bootSetReads = transport.delivered(.bootSet)
      #expect(
        download.advance(
          transport: &transport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot,
          chunk: 4096) == .complete)
      #expect(transport.delivered(.manifest) == manifestReads + trainManifestBytes)
      #expect(
        transport.delivered(.signature) == signatureReads + fixture.signature.count)
      #expect(transport.delivered(artifact) == 2 * size)
      if artifact != .bootSet { #expect(transport.delivered(.bootSet) == bootSetReads) }
      #expect(Array(download.staged(.bootSet)) == fixture.bootSet)
      #expect(Array(download.staged(.bootSetSignature)) == fixture.bootSetSignature)
      #expect(Array(download.staged(.delta)) == fixture.delta)
    }
  }

  @Test func aTrainReplacedUnderADownloadIsTakenUpWhenTheDamagedArtifactIsAskedAgain() {
    // The source publishes the train again with another boot set while the
    // first download is under way: the bytes now served for the delta never
    // hash to the manifest the download holds. Fetching the delta again
    // against that manifest could only fail, for every refetch, at the
    // delta's whole size. The revalidation finds the new manifest instead
    // and the download completes with the train the source serves now
    // (UP-070).
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    transport.damage = (.delta, fixture.delta.count / 2, 1)
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot,
        chunk: 4096) == .refused(.corrupt(.delta)))

    // The republication: the train's objects are built again — another
    // boot set, another image — and replace the first ones under the same
    // names, so no bytes now served hash to the manifest the download
    // holds.
    var republished = fixture
    republished.bootSet[republished.bootSet.count / 3] ^= 0x40
    republished.resignBootSet()
    var changedDelta = republished.delta
    changedDelta[changedDelta.count - 1] ^= 0x08
    republished.redelta(changedDelta)
    #expect(republished.manifest != fixture.manifest)
    transport.artifacts = ModelTransport.objects(republished)
    let beforeRepublish = transport.requests.count

    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot,
        chunk: 4096) == .complete)
    #expect(Array(download.staged(.manifest)) == republished.manifest)
    #expect(Array(download.staged(.bootSet)) == republished.bootSet)
    #expect(Array(download.staged(.bootSetSignature)) == republished.bootSetSignature)
    #expect(Array(download.staged(.delta)) == republished.delta)
    // The manifest and signature are what the step asked first; the delta
    // crossed exactly once after the republication, never once per refetch.
    let after = transport.requests[beforeRepublish...]
    #expect(after.first?.artifact == .manifest)
    #expect(after.filter { $0.artifact == .delta }.reduce(0) { $0 + $1.count } == republished.delta.count)
  }

  @Test func aSourceThatEndsEarlyOrOverstatesWhatItDeliveredIsRefused() {
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var short = ModelTransport(fixture)
    short.artifacts[.delta] = Array(fixture.delta.dropLast(5))
    #expect(
      download.advance(
        transport: &short, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot, chunk: 4096)
        == .refused(.truncated(.delta)))

    var lying = ModelTransport(fixture)
    lying.overrun = 1
    var second = TrainDownload(staging: staging.memory)!
    #expect(
      second.advance(
        transport: &lying, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot, chunk: 64)
        == .refused(.transportFault(.manifest)))
  }
}

@Suite struct UpdateServiceTests {
  func downloaded(_ fixture: TrainFixture, _ staging: Staging) -> TrainDownload {
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot, chunk: 4096)
        == .complete)
    return download
  }

  func apply(
    _ download: TrainDownload, _ fixture: TrainFixture, _ world: InstallWorld,
    _ live: inout LiveSnapshots, _ platform: inout TrfsLivePlatform
  ) -> TrainUpdateOutcome {
    var snapshots = world.volumes
    var running = fixture.running
    return applyDownloadedTrain(
      download, running: &running, authority: world.authority, drivers: world.drivers,
      snapshots: &snapshots, bootSets: &world.bootSets, slots: &world.slots, live: &live,
      platform: &platform)
  }

  @Test func aTrainWithoutAKernelChangeIsInstalledAndActivatedWithoutReboot() {
    let fixture = makeFixture(kernelChanged: false)
    let world = InstallWorld(fixture)
    let staging = Staging(1 << 22)
    let download = downloaded(fixture, staging)
    let machine = MeasuredMachine()
    var live = LiveSnapshots(bootRoot: fixture.baseRoot)
    let app = live.bindNewProcess()
    var platform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    #expect(apply(download, fixture, world, &live, &platform) == .activated(slot: .b))
    // New processes start from the new snapshot, the running one keeps its own.
    let launched = live.bindNewProcess()
    #expect(live.root(of: launched) == fixture.targetRoot)
    #expect(live.root(of: app) == fixture.baseRoot)
    #expect(machine.replayed(11) == machine.live[11])
    // The new boot set is the slot's boot set for the next boot.
    #expect(world.bootSets.stored[BootSlot.b.rawValue] == fixture.bootSet)
    var slots = world.slots
    #expect(selectProtectedBootSlot(&slots, recoveryRequested: false) == .slot(.b))
  }

  @Test func aTrainWithAKernelChangeIsInstalledAndLeftForTheSoftReboot() {
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    let staging = Staging(1 << 22)
    let download = downloaded(fixture, staging)
    let machine = MeasuredMachine()
    var live = LiveSnapshots(bootRoot: fixture.baseRoot)
    var platform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    #expect(
      apply(download, fixture, world, &live, &platform)
        == .installed(slot: .b, path: .softReboot))
    #expect(live.currentRoot == fixture.baseRoot && machine.measurements.port.extensions == 0)
    #expect(world.root(of: .b) == fixture.targetRoot)
  }

  @Test func anIncompleteDownloadChangesNothing() {
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    let staging = Staging(1 << 22)
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    transport.readsBeforeDrop = 4
    let step = download.advance(
      transport: &transport, authority: ModelAuthority(), running: fixture.running, holding: fixture.baseRoot, chunk: 512)
    guard case .interrupted = step else {
      Issue.record("expected an interruption, got \(step)")
      return
    }
    let machine = MeasuredMachine()
    var live = LiveSnapshots(bootRoot: fixture.baseRoot)
    var platform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    #expect(apply(download, fixture, world, &live, &platform) == .downloadIncomplete)
    #expect(world.untouched)
  }
}
