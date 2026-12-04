import TarwinBoot
import Testing

@testable import TarwinUpdate

// §29.1 and §29.2 for a system that has not rebooted since its last update:
// the next train replaces the one waiting in the inactive slot, and a train
// that keeps the kernel is activated on top of one that was.

private let pendingInB = ProtectedSlotConfiguration(
  active: 1, a: SlotState(tries: 3, confirmed: true), b: SlotState(tries: 3, confirmed: false),
  recoveryRequested: false)

/// What the next boot would start: the slot `tarboot` selects and, for the
/// updated slot, the train it holds whole; nil when it holds no train whole.
private func nextBoot(_ world: InstallWorld, _ trains: [TrainFixture]) -> (BootSlot, Int?)? {
  var slots = world.slots
  guard case .slot(let slot) = selectProtectedBootSlot(&slots, recoveryRequested: false) else {
    return nil
  }
  guard slot == .b else { return (slot, nil) }
  let held = trains.firstIndex {
    world.root(of: .b) == $0.targetRoot && world.bootSets.stored[1] == $0.bootSet
      && world.bootSets.signatures[1] == $0.bootSetSignature
  }
  return (slot, held)
}

@Suite struct SupersedeTests {
  @Test func aTrainReplacesOneThatIsInstalledAndHasNotBooted() {
    let first = makeFixture()
    let world = InstallWorld(first)
    #expect(world.install(first) == .installed(slot: .b, path: .softReboot))
    #expect(world.slots.configuration == pendingInB)
    let second = makeFollowing(first, running: first.running)

    // Asked to keep what waits, the installer changes nothing.
    let disk = world.diskB.live
    let writes = world.slots.writes
    #expect(world.install(second) == .refused(.updatePending))
    #expect(
      world.diskB.live == disk && world.bootSets.stored[1] == first.bootSet
        && world.slots.writes == writes)

    #expect(world.install(second, pending: .supersede) == .installed(slot: .b, path: .softReboot))
    #expect(world.root(of: .b) == second.targetRoot)
    #expect(world.root(of: .a) == first.baseRoot)
    // The running slot is the fallback it was; the other boots next, fresh.
    #expect(world.slots.configuration == pendingInB)
    #expect(nextBoot(world, [first, second])?.1 == 1)
    #expect(withSystemMount(world.diskB, root: second.targetRoot) { readFile($0, ["bin", "init"]) }
      == initOfFollowing)
  }

  @Test func nothingIsReplacedWithoutAConfirmedSlotToFallBackTo() {
    let first = makeFixture()
    let world = InstallWorld(first)
    #expect(world.install(first) == .installed(slot: .b, path: .softReboot))
    world.slots.configuration!.a = SlotState(tries: 2, confirmed: false)
    let second = makeFollowing(first, running: first.running)
    let disk = world.diskB.live
    let writes = world.slots.writes
    #expect(world.install(second, pending: .supersede) == .refused(.updatePending))
    #expect(
      world.diskB.live == disk && world.bootSets.stored[1] == first.bootSet
        && world.slots.writes == writes)
  }

  @Test func aTrainBuiltOnAnotherSnapshotLeavesTheWaitingOneArmed() {
    let first = makeFixture()
    let world = InstallWorld(first)
    #expect(world.install(first) == .installed(slot: .b, path: .softReboot))
    // A delta that builds on a snapshot the slot does not publish.
    let writes = world.slots.writes
    let wrongBase = makeFollowing(makeFollowing(first, running: first.running), running: first.running)
    #expect(world.install(wrongBase, pending: .supersede) == .refused(.baseSnapshotMissing))
    #expect(world.slots.writes == writes && world.slots.configuration == pendingInB)
    #expect(nextBoot(world, [first])?.1 == 0)
  }

  @Test func anInterruptionAtAnyWriteLeavesATrainWholeOrTheRunningSlotNext() {
    let first = makeFixture()
    let second = makeFollowing(first, running: first.running)
    var restored = 0
    var withdrawn = 0
    var cut = 0
    while true {
      let world = InstallWorld(first)
      #expect(world.install(first) == .installed(slot: .b, path: .softReboot))
      world.diskB.operationsBeforeCut = cut
      let result = world.install(second, pending: .supersede)
      let completed = !world.diskB.dead
      for (cache, tear) in [(false, false), (false, true), (true, false)] {
        let after = InstallWorld(first)
        after.diskA = world.diskA
        after.diskB = world.diskB.afterPowerCut(cacheSurvived: cache, tear: tear)
        after.bootSets = world.bootSets
        after.slots = world.slots
        guard let (slot, held) = nextBoot(after, [first, second]) else {
          Issue.record("cut \(cut): nothing boots")
          continue
        }
        if slot == .b {
          #expect(held != nil, "cut \(cut): the next boot is a slot holding no train whole")
          if held == 0 { restored += 1 }
        } else {
          withdrawn += 1
        }
        // One undisturbed retry installs the train.
        #expect(
          after.install(second, pending: .supersede) == .installed(slot: .b, path: .softReboot),
          "cut \(cut)")
        #expect(nextBoot(after, [first, second])?.1 == 1, "cut \(cut)")
      }
      if completed {
        #expect(result == .installed(slot: .b, path: .softReboot))
        break
      }
      #expect(result != .installed(slot: .b, path: .softReboot))
      cut += 1
    }
    // Both kinds of interruption happened: before anything of the slot
    // changed, and after.
    #expect(restored > 0 && withdrawn > 0 && cut > 3)
  }

  @Test func aBootSetThatCannotBeWrittenLeavesTheRunningSlotNext() {
    let first = makeFixture()
    let world = InstallWorld(first)
    #expect(world.install(first) == .installed(slot: .b, path: .softReboot))
    let second = makeFollowing(first, running: first.running)
    world.bootSets.failWrite = true
    #expect(world.install(second, pending: .supersede) == .refused(.bootSetWriteFailed))
    // The slot's volume names the new train and its boot set the old one.
    #expect(nextBoot(world, [first, second])?.0 == .a)
    world.bootSets.failWrite = false
    #expect(world.install(second, pending: .supersede) == .installed(slot: .b, path: .softReboot))
    #expect(nextBoot(world, [first, second])?.1 == 1)
  }

  @Test func trainsThatKeepTheKernelAreActivatedOneAfterAnotherWithoutAReboot() {
    let first = makeFixture(kernelChanged: false)
    let world = InstallWorld(first)
    let machine = MeasuredMachine()
    var live = LiveSnapshots(bootRoot: first.baseRoot)
    var platform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    platform.services = [live.bindNewProcess()]
    let application = live.bindNewProcess()
    var running = first.running
    let booted = running.train
    let staging = Staging(1 << 22)

    func update(_ fixture: TrainFixture) -> TrainUpdateOutcome {
      var download = TrainDownload(staging: staging.memory)!
      var transport = ModelTransport(fixture)
      let step = download.advance(
        transport: &transport, authority: world.authority, running: running,
        holding: world.root(of: .b), chunk: 4096)
      guard step == .complete else {
        Issue.record("download: \(step)")
        return .downloadIncomplete
      }
      var snapshots = world.volumes
      return applyDownloadedTrain(
        download, running: &running, authority: world.authority, drivers: world.drivers,
        snapshots: &snapshots, bootSets: &world.bootSets, slots: &world.slots, live: &live,
        platform: &platform)
    }

    #expect(update(first) == .activated(slot: .b))
    #expect(running.train == first.decoded.train && running.kernelTrain == booted)
    let launched = live.bindNewProcess()

    // The next train records no change against the one just activated.
    let second = makeFollowing(first, running: running, kernelChanged: false)
    #expect(update(second) == .activated(slot: .b))
    #expect(running.train == second.decoded.train && running.kernelTrain == booted)

    // Services and new processes run from the newest image; each running
    // application keeps the one it started from.
    #expect(platform.servedInit() == initOfFollowing)
    #expect(live.root(of: platform.services[0]) == second.targetRoot)
    #expect(live.root(of: live.bindNewProcess()) == second.targetRoot)
    #expect(live.root(of: launched) == first.targetRoot)
    #expect(live.root(of: application) == first.baseRoot)
    // The log names every image that ran, in order.
    #expect(machine.live[11] == extended([first.targetRoot, second.targetRoot]))
    #expect(machine.replayed(11) == machine.live[11])
    // The next boot is the newest train's boot set over its snapshot.
    #expect(nextBoot(world, [first, second])?.1 == 1)
    #expect(world.slots.configuration == pendingInB)
  }

  @Test func aSystemBehindInTrainsButRunningTheSameKernelActivatesLive() {
    // The second train's record compares with the first, but the kernel and
    // table digests are the running system's own evidence: all three trains
    // carry the same interface here, so there is no kernel to reboot into.
    let first = makeFixture(kernelChanged: false)
    let second = makeFollowing(first, running: first.running, kernelChanged: false)
    #expect(updatePath(manifest: second.decoded, running: first.running) == .liveActivation)
    var running = first.running
    running.activated(first.decoded)
    #expect(updatePath(manifest: second.decoded, running: running) == .liveActivation)
  }

  @Test func aSoftRebootIsOfferedOnlyToAKernelTheNextOneAcceptsABlockFrom() {
    let trains = trainSequence(5)
    var fixture = makeFixture(trains: Array(trains[2...4]))
    // The image is of a train inside the new train's window; the kernel
    // under it was built for one that has left it.
    fixture.running.train = trains[3]
    fixture.running.kernelTrain = trains[1]
    #expect(updatePath(manifest: fixture.decoded, running: fixture.running) == .fullReboot)
    fixture.running.kernelTrain = trains[2]
    #expect(updatePath(manifest: fixture.decoded, running: fixture.running) == .softReboot)
  }
}
