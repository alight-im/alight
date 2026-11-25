import TarwinBoot
import TarwinUpdate
import Testing

/// §29.1: a download whose staging memory outlives the update service (a
/// mapped file) continues after the service restarted or the device
/// rebooted, from the checkpoint the service stored beside it.
@Suite struct DownloadCheckpointTests {
  func stagingSize(_ fixture: TrainFixture) -> Int {
    trainManifestBytes + trainSignatureCapacity + fixture.bootSet.count
      + fixture.bootSetSignature.count + fixture.delta.count
  }

  func record(_ download: TrainDownload) -> [UInt8] {
    var bytes = [UInt8](repeating: 0xa5, count: trainDownloadCheckpointBytes)
    let written = bytes.withUnsafeMutableBytes { download.checkpoint(into: $0) }
    #expect(written)
    return bytes
  }

  func resumed(_ staging: Staging, _ checkpoint: [UInt8]) -> TrainDownload {
    checkpoint.withUnsafeBytes {
      TrainDownload(staging: staging.memory, resuming: $0, authority: ModelAuthority())!
    }
  }

  /// A download stopped inside the delta, with its checkpoint, and the
  /// transport that served it so far.
  func partial(
    _ fixture: TrainFixture, _ staging: Staging, deltaBytes: Int = 1500
  ) -> (TrainDownload, [UInt8], ModelTransport) {
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    let before =
      fixture.manifest.count + fixture.signature.count + fixture.bootSet.count
      + fixture.bootSetSignature.count
    let step = download.advance(
      transport: &transport, authority: ModelAuthority(), running: fixture.running,
      holding: fixture.baseRoot, chunk: 512, budget: UInt64(before + deltaBytes))
    #expect(step == .interrupted(.delta, offset: UInt64(deltaBytes)))
    return (download, record(download), transport)
  }

  @Test func aStepTakesNoMoreThanItsBudgetAndStopsWhereTheNextOneContinues() {
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    var steps = 0
    var total = 0
    while true {
      let step = download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running,
        holding: fixture.baseRoot, chunk: 300, budget: 1000)
      let now = transport.requests.reduce(0) { $0 + $1.count }
      #expect(now - total <= 1000)
      total = now
      steps += 1
      if step == .complete { break }
      guard case .interrupted(let artifact, let offset) = step, steps < 10_000 else {
        Issue.record("unexpected step \(step)")
        return
      }
      #expect(Int(offset) == transport.delivered(artifact))
    }
    #expect(steps > 3)
    #expect(transport.delivered(.delta) == fixture.delta.count)
    #expect(Array(download.staged(.delta)) == fixture.delta)
    // A step that may take nothing would never end the download.
    var none = TrainDownload(staging: staging.memory)!
    guard
      case .refused = none.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running,
        holding: fixture.baseRoot, chunk: 300, budget: 0)
    else {
      Issue.record("a step without a budget was taken")
      return
    }
  }

  @Test func aDownloadContinuesAfterEveryRestartOfTheServiceWithoutFetchingAByteTwice() {
    let fixture = makeFixture(kernelChanged: false)
    let staging = Staging(stagingSize(fixture))
    let head = UInt64(fixture.manifest.count + fixture.signature.count)
    var download = TrainDownload(staging: staging.memory)!
    var served: [(artifact: TrainArtifact, offset: UInt64, count: Int)] = []
    var restarts = 0
    while true {
      // Each life of the service has its own connection and takes a little
      // more than the manifest and its signature.
      var transport = ModelTransport(fixture)
      let step = download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running,
        holding: fixture.baseRoot, chunk: 256, budget: head + 900)
      served += transport.requests
      if step == .complete { break }
      guard case .interrupted = step, restarts < 10_000 else {
        Issue.record("unexpected step \(step)")
        return
      }
      download = resumed(staging, record(download))
      #expect(download.manifest?.train == fixture.decoded.train)
      restarts += 1
    }
    #expect(restarts > 3)
    for artifact in [TrainArtifact.manifest, .bootSet, .bootSetSignature, .delta] {
      var next: UInt64 = 0
      for request in served where request.artifact == artifact {
        #expect(request.offset == next)
        next += UInt64(request.count)
      }
    }
    #expect(Array(download.staged(.bootSet)) == fixture.bootSet)
    #expect(Array(download.staged(.delta)) == fixture.delta)

    // What was completed installs, also from a checkpoint of the completed
    // download taken up by the next life of the service.
    let complete = resumed(staging, record(download))
    #expect(complete.isComplete)
    let world = InstallWorld(fixture)
    let machine = MeasuredMachine()
    var live = LiveSnapshots(bootRoot: fixture.baseRoot)
    var platform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    var snapshots = world.volumes
    var running = fixture.running
    #expect(
      applyDownloadedTrain(
        complete, running: &running, authority: world.authority, drivers: world.drivers,
        snapshots: &snapshots, bootSets: &world.bootSets, slots: &world.slots, live: &live,
        platform: &platform) == .activated(slot: .b))
  }

  func install(_ download: TrainDownload, _ fixture: TrainFixture, _ world: InstallWorld)
    -> TrainUpdateOutcome
  {
    let machine = MeasuredMachine()
    var live = LiveSnapshots(bootRoot: fixture.baseRoot)
    var platform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    var snapshots = world.volumes
    var running = fixture.running
    return applyDownloadedTrain(
      download, running: &running, authority: world.authority, drivers: world.drivers,
      snapshots: &snapshots, bootSets: &world.bootSets, slots: &world.slots, live: &live,
      platform: &platform)
  }

  @Test func stagedBytesChangedWhileTheServiceWasDownAreNotInstalledAndAreFetchedAgain() {
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))
    let bootSet = trainManifestBytes + trainSignatureCapacity
    let delta = bootSet + fixture.bootSet.count + fixture.bootSetSignature.count
    for changed in [TrainArtifact.delta, .bootSet] {
      let (_, checkpoint, _) = partial(fixture, staging)
      // A byte already staged is not what was downloaded.
      staging.memory[(changed == .delta ? delta : bootSet) + 700] ^= 0x04
      var download = resumed(staging, checkpoint)
      var transport = ModelTransport(fixture)
      #expect(
        download.advance(
          transport: &transport, authority: ModelAuthority(), running: fixture.running,
          holding: fixture.baseRoot, chunk: 512) == .complete)
      let world = InstallWorld(fixture)
      let outcome = install(download, fixture, world)
      guard case .refused(let refusal) = outcome else {
        Issue.record("installed changed bytes: \(outcome)")
        return
      }
      #expect(world.root(of: .b) == fixture.baseRoot)
      var slots = world.slots
      #expect(selectProtectedBootSlot(&slots, recoveryRequested: false) == .slot(.a))

      let again = download.stagedBytesRefused(refusal)
      #expect(again)
      #expect(!download.isComplete)
      transport = ModelTransport(fixture)
      #expect(
        download.advance(
          transport: &transport, authority: ModelAuthority(), running: fixture.running,
          holding: fixture.baseRoot, chunk: 512) == .complete)
      #expect(transport.delivered(.manifest) == 0)
      #expect(transport.delivered(.delta) == fixture.delta.count)
      #expect(transport.delivered(.bootSet) == (changed == .bootSet ? fixture.bootSet.count : 0))
      #expect(install(download, fixture, world) == .installed(slot: .b, path: .softReboot))
      #expect(world.root(of: .b) == fixture.targetRoot)
    }
  }

  @Test func aRefusalOfTheTrainItselfLeavesTheDownloadAsItIs() {
    var fixture = makeFixture()
    // The train's delta is the signed one and extends a snapshot it does
    // not name.
    var delta = fixture.delta
    delta[20] ^= 0x01
    fixture.redelta(delta)
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running,
        holding: fixture.baseRoot, chunk: 4096) == .complete)
    let world = InstallWorld(fixture)
    guard case .refused(let refusal) = install(download, fixture, world) else {
      Issue.record("installed a delta of another snapshot")
      return
    }
    let again = download.stagedBytesRefused(refusal)
    #expect(!again)
    #expect(download.isComplete)
    // A download that is not complete was not what an installation refused.
    var unfinished = TrainDownload(staging: staging.memory)!
    let taken = unfinished.stagedBytesRefused(.deltaCorrupt)
    #expect(!taken)
  }

  @Test func aCompletedDownloadContinuedFromItsCheckpointInstalls() {
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running,
        holding: fixture.baseRoot, chunk: 4096) == .complete)
    let complete = resumed(staging, record(download))
    #expect(complete.isComplete)
    #expect(Array(complete.staged(.delta)) == fixture.delta)
    let world = InstallWorld(fixture)
    #expect(install(complete, fixture, world) == .installed(slot: .b, path: .softReboot))
  }

  @Test func aDamagedCheckpointOrAnotherManifestStartsTheDownloadAgain() {
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))
    let (_, checkpoint, _) = partial(fixture, staging)
    #expect(resumed(staging, checkpoint).manifest?.train == fixture.decoded.train)
    for index in checkpoint.indices {
      var damaged = checkpoint
      damaged[index] ^= 0x10
      let download = resumed(staging, damaged)
      #expect(download.manifest == nil && !download.isComplete, "byte \(index)")
    }
    #expect(resumed(staging, Array(checkpoint.dropLast())).manifest == nil)
    #expect(resumed(staging, []).manifest == nil)
    // The staging memory holds another manifest than the record is of.
    staging.memory[9] ^= 0x01
    var download = resumed(staging, checkpoint)
    #expect(download.manifest == nil)
    var transport = ModelTransport(fixture)
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running,
        holding: fixture.baseRoot, chunk: 4096) == .complete)
    #expect(transport.delivered(.manifest) == fixture.manifest.count)
    #expect(Array(download.staged(.delta)) == fixture.delta)
  }

  @Test func aCheckpointTakenBeforeTheManifestWasAuthenticatedContinuesNothing() {
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))
    var download = TrainDownload(staging: staging.memory)!
    var transport = ModelTransport(fixture)
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running,
        holding: fixture.baseRoot, chunk: 128, budget: 300)
        == .interrupted(.manifest, offset: 300))
    let again = resumed(staging, record(download))
    #expect(again.manifest == nil && again.edition == nil)
    // A record claims a manifest was authenticated that no key signed.
    let (_, checkpoint, _) = partial(fixture, staging)
    staging.memory[trainManifestBytes] ^= 0x01
    #expect(resumed(staging, checkpoint).manifest == nil)
  }

  @Test func whatWasContinuedIsHeldToTheSystemThatRunsNow() {
    let fixture = makeFixture()
    let staging = Staging(stagingSize(fixture))

    // The device has booted the slot the train was being downloaded for.
    var (_, checkpoint, _) = partial(fixture, staging)
    var download = resumed(staging, checkpoint)
    var transport = ModelTransport(fixture)
    var running = fixture.running
    running.slot = .b
    running.imageSlot = .b
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: running,
        holding: fixture.baseRoot, chunk: 512) == .refused(.wrongSlot))
    #expect(transport.delivered(.delta) == 0)

    // The system already runs the train, or a later one.
    (_, checkpoint, _) = partial(fixture, staging)
    download = resumed(staging, checkpoint)
    transport = ModelTransport(fixture)
    running = fixture.running
    running.train = fixture.decoded.train
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: running,
        holding: fixture.baseRoot, chunk: 512) == .refused(.trainNotNewer))
    #expect(transport.delivered(.delta) == 0 && transport.delivered(.bootSet) == 0)

    // The inactive slot holds another snapshot than the delta extends.
    (_, checkpoint, _) = partial(fixture, staging)
    download = resumed(staging, checkpoint)
    transport = ModelTransport(fixture)
    let other = Digest256(w0: 1, w1: 2, w2: 3, w3: 4)
    let step = download.advance(
      transport: &transport, authority: ModelAuthority(), running: fixture.running,
      holding: other, chunk: 512)
    #expect(step != .complete && !download.isComplete)
    #expect(transport.asked.first == .delta(from: other))
    #expect(transport.delivered(.delta) == 0)

    // Unchanged, the same record continues where it stopped.
    (_, checkpoint, _) = partial(fixture, staging)
    download = resumed(staging, checkpoint)
    transport = ModelTransport(fixture)
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running,
        holding: fixture.baseRoot, chunk: 512) == .complete)
    #expect(transport.requests.first?.artifact == .delta)
    #expect(transport.requests.first?.offset == 1500)
  }
}
