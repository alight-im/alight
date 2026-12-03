import TarwinBoot
import TarwinUpdate
import Testing

// Tarwin §29.1, second paragraph: a train is asked for by the root of the
// snapshot the inactive slot holds, its whole system image is taken when no
// delta from that snapshot is published, and a delta whose base the slot
// does not hold is refused before it is downloaded.

@Suite struct TrainEditionTests {
  let staging = Staging(1 << 22)

  @Test func theDeltaFromTheSnapshotTheSlotHoldsIsTheOneDownloaded() {
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    var snapshots = world.volumes
    let held = snapshots.publishedRoot(of: .b)
    #expect(held == fixture.baseRoot)
    var transport = ModelTransport(fixture)
    transport.whole = ModelTransport.objects(makeWholeImageFixture(slot: .b))
    var download = TrainDownload(staging: staging.memory)!
    #expect(
      download.advance(
        transport: &transport, authority: world.authority, running: fixture.running,
        holding: held, chunk: 4096) == .complete)
    #expect(transport.asked == [.delta(from: fixture.baseRoot)])
    #expect(download.edition == .delta(from: fixture.baseRoot))
    #expect(Array(download.staged(.delta)) == fixture.delta)
  }

  @Test func theWholeImageIsTakenWhenNoDeltaFromTheHeldSnapshotIsPublished() {
    // The inactive slot holds the running train's image; the train
    // publishes only its whole image.
    let whole = makeWholeImageFixture(slot: .b)
    let world = InstallWorld(whole)
    let held = world.root(of: .b)!
    var transport = ModelTransport(whole)
    var download = TrainDownload(staging: staging.memory)!
    #expect(
      download.advance(
        transport: &transport, authority: world.authority, running: whole.running,
        holding: held, chunk: 4096) == .complete)
    #expect(transport.asked == [.delta(from: held), .wholeImage])
    #expect(Array(download.staged(.delta)) == whole.delta)

    // It replaces what the slot held, and the slot boots next.
    let machine = MeasuredMachine()
    var live = LiveSnapshots(bootRoot: held)
    var platform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    var snapshots = world.volumes
    var running = whole.running
    #expect(
      applyDownloadedTrain(
        download, running: &running, authority: world.authority, drivers: world.drivers,
        snapshots: &snapshots, bootSets: &world.bootSets, slots: &world.slots, live: &live,
        platform: &platform) == .installed(slot: .b, path: .softReboot))
    let restarted = world.diskB.afterPowerCut(cacheSurvived: false, tear: false)
    #expect(withSystemMount(restarted, root: whole.targetRoot, content) == targetContent)
    #expect(withSystemMount(restarted, root: held, content) == nil)
    #expect(world.diskA.live == world.baseImage)
    var slots = world.slots
    #expect(selectProtectedBootSlot(&slots, recoveryRequested: false) == .slot(.b))
  }

  @Test func aSlotWithNoSnapshotIsGivenTheWholeImageWithoutAskingForADelta() {
    let whole = makeWholeImageFixture(slot: .b)
    for held in [nil, Digest256.zero] {
      var transport = ModelTransport(whole)
      var download = TrainDownload(staging: staging.memory)!
      #expect(
        download.advance(
          transport: &transport, authority: ModelAuthority(), running: whole.running,
          holding: held, chunk: 4096) == .complete)
      #expect(transport.asked == [.wholeImage])
    }
  }

  @Test func aDeltaWhoseBaseTheSlotDoesNotHoldIsRefusedBeforeItIsDownloaded() {
    let fixture = makeFixture()
    let elsewhere = digest("the snapshot of a train this slot never held")
    // A source that answers a request for one snapshot's delta with
    // another's, and one that serves a delta as the whole image.
    for (held, served) in [
      (elsewhere, TrainEdition.delta(from: elsewhere)), (nil, TrainEdition.wholeImage),
    ] {
      var transport = ModelTransport(fixture)
      transport.edition = served
      var download = TrainDownload(staging: staging.memory)!
      #expect(
        download.advance(
          transport: &transport, authority: ModelAuthority(), running: fixture.running,
          holding: held, chunk: 4096) == .refused(.baseNotHeld))
      #expect(transport.delivered(.bootSet) == 0 && transport.delivered(.delta) == 0)
      #expect(!download.isComplete && download.manifest == nil)
    }
    // Recovery restores a slot from a whole image only.
    var transport = ModelTransport(fixture)
    transport.edition = .wholeImage
    var download = TrainDownload(staging: staging.memory)!
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), restoring: .b, chunk: 4096)
        == .refused(.baseNotHeld))
    #expect(transport.delivered(.bootSet) == 0 && transport.delivered(.delta) == 0)
  }

  @Test func aFallbackToTheWholeImageSurvivesAnInterruption() {
    let whole = makeWholeImageFixture(slot: .b)
    var transport = ModelTransport(whole)
    // The answer "no such delta" arrives, then the connection drops.
    transport.readsBeforeDrop = 1
    var download = TrainDownload(staging: staging.memory)!
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: whole.running,
        holding: whole.baseRoot, chunk: 4096) == .interrupted(.manifest, offset: 0))
    transport.readsBeforeDrop = nil
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: whole.running,
        holding: whole.baseRoot, chunk: 4096) == .complete)
    #expect(transport.asked == [.delta(from: whole.baseRoot), .wholeImage])
    #expect(transport.delivered(.delta) == whole.delta.count)
  }

  @Test func aDownloadStartsAgainWhenTheSlotHoldsAnotherSnapshot() {
    let fixture = makeFixture()
    var transport = ModelTransport(fixture)
    transport.readsBeforeDrop = 4
    var download = TrainDownload(staging: staging.memory)!
    guard
      case .interrupted = download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running,
        holding: fixture.baseRoot, chunk: 4096)
    else {
      Issue.record("the download was not interrupted")
      return
    }
    #expect(download.manifest != nil)
    transport.readsBeforeDrop = nil
    // What was staged is a delta from a snapshot the slot no longer holds.
    let now = digest("another snapshot")
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: fixture.running,
        holding: now, chunk: 4096) == .refused(.truncated(.manifest)))
    #expect(transport.asked == [.delta(from: fixture.baseRoot), .delta(from: now), .wholeImage])
    #expect(download.manifest == nil)
  }

  @Test func theVolumeARunningImageWasActivatedFromIsNeverReplaced() {
    // §29.2: after an activation without a reboot processes run from the
    // inactive slot's volume, so a whole image cannot take its place.
    let whole = makeWholeImageFixture(slot: .b)
    var activated = whole
    activated.running.activated(makeFixture(kernelChanged: false).decoded)
    #expect(activated.running.imageSlot == .b && whole.running.imageSlot == .a)

    var transport = ModelTransport(whole)
    var download = TrainDownload(staging: staging.memory)!
    var running = activated.running
    running.train = whole.running.train
    #expect(
      download.advance(
        transport: &transport, authority: ModelAuthority(), running: running,
        holding: whole.baseRoot, chunk: 4096) == .refused(.systemImageInUse))
    #expect(transport.asked == [.delta(from: whole.baseRoot)])
    #expect(transport.delivered(.manifest) == 0)

    activated.running = running
    let world = InstallWorld(activated)
    #expect(world.install(activated) == .refused(.systemImageInUse))
    #expect(world.untouched)
    // The same train installs once nothing runs from that volume.
    #expect(world.install(whole) == .installed(slot: .b, path: .softReboot))
  }

  @Test func aSlotThatAlreadyPublishesTheTrainsSnapshotIsNotRewritten() {
    let whole = makeWholeImageFixture(slot: .b)
    let world = InstallWorld(whole)
    world.diskB = RamDisk(whole.targetImage)
    #expect(world.install(whole) == .installed(slot: .b, path: .softReboot))
    #expect(world.diskB.writes == 0 && world.diskB.live == whole.targetImage)
  }

  @Test func aPowerCutWhileAWholeImageReplacesASlotLeavesTheRunningSlotNextAndARetryCompletes() {
    let whole = makeWholeImageFixture(slot: .b)
    let sectors = (whole.delta.count - systemDeltaHeaderBytes) / 4096
    // The format's two writes and flushes, every sector write, the flush,
    // the anchor write and its flush.
    let operations = sectors + 7
    for cut in 0..<operations {
      for (cacheSurvived, tear) in [(false, false), (false, true), (true, true)] {
        let world = InstallWorld(whole)
        world.diskB.operationsBeforeCut = cut
        guard case .refused = world.install(whole) else {
          Issue.record("cut \(cut) did not stop the installation")
          continue
        }
        // The slot that is being rewritten is not one `tarboot` selects.
        var slots = world.slots
        #expect(selectProtectedBootSlot(&slots, recoveryRequested: false) == .slot(.a), "cut \(cut)")
        #expect(world.bootSets.stored.isEmpty && world.diskA.live == world.baseImage)

        world.diskB = world.diskB.afterPowerCut(cacheSurvived: cacheSurvived, tear: tear)
        #expect(world.install(whole) == .installed(slot: .b, path: .softReboot), "cut \(cut)")
        let restarted = world.diskB.afterPowerCut(cacheSurvived: false, tear: false)
        #expect(
          withSystemMount(restarted, root: whole.targetRoot, content) == targetContent,
          "cut \(cut)")
        slots = world.slots
        #expect(selectProtectedBootSlot(&slots, recoveryRequested: false) == .slot(.b))
      }
    }
    // Without a cut every one of those operations is made.
    let world = InstallWorld(whole)
    world.diskB.operationsBeforeCut = operations
    #expect(world.install(whole) == .installed(slot: .b, path: .softReboot))
    #expect(world.diskB.operationsBeforeCut == 0)
  }
}
