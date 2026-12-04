import TarwinBoot
import TarwinUpdate
import Testing

struct ModelLivePlatform: LiveActivationPlatform {
  var events: [String] = []
  var mounted: Set<[UInt8]> = []
  var services: [SnapshotBinding] = []
  var failMeasure = false
  var absent = false
  var failMount = false
  var failRestart = false

  mutating func mountMeasured(_ root: Digest256) -> SnapshotMount {
    guard !absent else { return .absent }
    events.append("measure")
    guard !failMeasure, !failMount else { return .failed }
    events.append("mount")
    mounted.insert(bytes(of: root))
    return .mounted
  }

  mutating func unmountSnapshot(_ root: Digest256) { mounted.remove(bytes(of: root)) }

  mutating func restartServices(_ snapshots: inout LiveSnapshots) -> Bool {
    events.append("restart")
    guard !failRestart else { return false }
    for index in services.indices {
      if case .retired(let root) = snapshots.releaseProcess(services[index]) {
        retireSnapshot(root)
      }
      services[index] = snapshots.bindNewProcess()
    }
    return true
  }

  mutating func retireSnapshot(_ root: Digest256) {
    events.append("retire")
    mounted.remove(bytes(of: root))
  }
}

@Suite struct LiveActivationTests {
  let old = digest("old system")

  func booted(services: Int) -> (LiveSnapshots, ModelLivePlatform) {
    var snapshots = LiveSnapshots(bootRoot: old)
    var platform = ModelLivePlatform()
    platform.mounted = [bytes(of: old)]
    for _ in 0..<services { platform.services.append(snapshots.bindNewProcess()) }
    return (snapshots, platform)
  }

  @Test func servicesAndNewProcessesMoveWhileRunningAppsStayUntilTheyExit() {
    let fixture = makeFixture(kernelChanged: false)
    var (snapshots, platform) = booted(services: 3)
    let appOne = snapshots.bindNewProcess()
    let appTwo = snapshots.bindNewProcess()

    let result = activateSystemSnapshot(
      manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots, platform: &platform)
    #expect(result == .activated)
    #expect(platform.events == ["measure", "mount", "restart"])

    // Services restarted on the new snapshot; new processes start from it.
    for service in platform.services {
      #expect(snapshots.root(of: service) == fixture.targetRoot)
    }
    let launched = snapshots.bindNewProcess()
    #expect(snapshots.root(of: launched) == fixture.targetRoot)
    #expect(snapshots.isCurrent(launched))

    // Running applications continue on the old snapshot, which stays mounted.
    #expect(snapshots.root(of: appOne) == old)
    #expect(!snapshots.isCurrent(appOne))
    #expect(platform.mounted.contains(bytes(of: old)))

    // It is retired exactly when its last process leaves.
    #expect(snapshots.releaseProcess(appOne) == .retained)
    #expect(snapshots.releaseProcess(appTwo) == .retired(old))
    #expect(snapshots.root(of: appTwo) == nil)
    #expect(snapshots.releaseProcess(appTwo) == .invalid)

    // An application's next launch starts from the new snapshot.
    #expect(snapshots.root(of: snapshots.bindNewProcess()) == fixture.targetRoot)
  }

  @Test func anUnusedOldSnapshotIsRetiredAtOnce() {
    let fixture = makeFixture(kernelChanged: false)
    var (snapshots, platform) = booted(services: 0)
    let result = activateSystemSnapshot(
      manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots, platform: &platform)
    #expect(result == .activated)
    #expect(platform.events.contains("retire"))
    #expect(platform.mounted == [bytes(of: fixture.targetRoot)])
    #expect(snapshots.liveCount == 1)
  }

  @Test func trainsThatNeedARebootAreNotActivated() {
    let fixture = makeFixture(kernelChanged: true)
    for path in [UpdatePath.softReboot, .fullReboot] {
      var (snapshots, platform) = booted(services: 2)
      let result = activateSystemSnapshot(
        manifest: fixture.decoded, path: path, snapshots: &snapshots, platform: &platform)
      #expect(result == .notEligible)
      #expect(platform.events.isEmpty)
      #expect(snapshots.currentRoot == old)
    }
  }

  @Test func failuresNeverLeaveNewProcessesOnAnUnmountedSnapshot() {
    let fixture = makeFixture(kernelChanged: false)
    for (measure, mount) in [(true, false), (false, true)] {
      var (snapshots, platform) = booted(services: 2)
      platform.failMeasure = measure
      platform.failMount = mount
      let result = activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots,
        platform: &platform)
      #expect(result == .rebootRequired)
      #expect(snapshots.currentRoot == old)
      #expect(snapshots.root(of: snapshots.bindNewProcess()) == old)
      #expect(!platform.events.contains("restart"))
    }
    do {
      // A snapshot that is not there is found before anything is measured.
      var (snapshots, platform) = booted(services: 2)
      platform.absent = true
      let result = activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots,
        platform: &platform)
      #expect(result == .refused)
      #expect(platform.events.isEmpty && snapshots.currentRoot == old)
    }
    var (snapshots, platform) = booted(services: 2)
    platform.failRestart = true
    let result = activateSystemSnapshot(
      manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots, platform: &platform)
    #expect(result == .rebootRequired)
  }

  @Test func activatingASnapshotStillInUseReusesItsEntry() {
    let fixture = makeFixture(kernelChanged: false)
    var (snapshots, platform) = booted(services: 1)
    let oldApp = snapshots.bindNewProcess()
    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots,
        platform: &platform) == .activated)
    let newApp = snapshots.bindNewProcess()

    // A roll-forward train can carry the same system image a pinned
    // application still runs from. Activating that image makes the existing
    // use current again; it does not spend another table entry on the same
    // snapshot.
    var back = fixture
    back.remanifest {
      $0.baseRoot = fixture.targetRoot
      $0.targetRoot = old
    }
    #expect(
      activateSystemSnapshot(
        manifest: back.decoded, path: .liveActivation, snapshots: &snapshots,
        platform: &platform) == .activated)
    #expect(snapshots.currentRoot == old)
    #expect(snapshots.liveCount == 2)
    #expect(snapshots.root(of: oldApp) == old)
    #expect(snapshots.isCurrent(oldApp))
    #expect(snapshots.root(of: newApp) == fixture.targetRoot)
    #expect(!snapshots.isCurrent(newApp))
    #expect(snapshots.root(of: snapshots.bindNewProcess()) == old)
  }

  @Test func aFullTableStillReactivatesASnapshotItHolds() {
    var snapshots = LiveSnapshots(bootRoot: old)
    var bindings = [snapshots.bindNewProcess()]
    // Fill every other entry with a pinned snapshot.
    for generation in 1..<LiveSnapshots.capacity {
      let root = digest("pinned \(generation)")
      #expect(snapshots.activate(root) == .activated(retired: nil))
      bindings.append(snapshots.bindNewProcess())
    }
    #expect(snapshots.liveCount == LiveSnapshots.capacity)

    // The current snapshot is full too, yet returning to one already in the
    // table needs no new entry.
    let returning = digest("pinned 3")
    var fixture = makeFixture(kernelChanged: false)
    fixture.remanifest { $0.targetRoot = returning }
    var platform = ModelLivePlatform()
    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots,
        platform: &platform) == .activated)
    #expect(snapshots.currentRoot == returning)
    #expect(snapshots.liveCount == LiveSnapshots.capacity)
    #expect(snapshots.isCurrent(bindings[3]))
  }

  @Test func activatingTheCurrentSnapshotAgainChangesNothing() {
    let fixture = makeFixture(kernelChanged: false)
    var (snapshots, platform) = booted(services: 1)
    _ = activateSystemSnapshot(
      manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots, platform: &platform)
    let events = platform.events
    let again = activateSystemSnapshot(
      manifest: fixture.decoded, path: .liveActivation, snapshots: &snapshots, platform: &platform)
    #expect(again == .activated)
    #expect(platform.events == events)
  }

  @Test func supersededSnapshotsPinnedByAppsAreBoundedAndReusedOnceReleased() {
    var snapshots = LiveSnapshots(bootRoot: old)
    var pins: [(SnapshotBinding, Digest256)] = [(snapshots.bindNewProcess(), old)]
    var generation = 0
    // Each activation leaves one app behind until the table refuses.
    while true {
      generation += 1
      let root = digest("system \(generation)")
      guard snapshots.activate(root) == .activated(retired: nil) else {
        #expect(snapshots.activate(root) == .full)
        break
      }
      pins.append((snapshots.bindNewProcess(), root))
      #expect(generation < 1000)
    }
    #expect(snapshots.liveCount == pins.count)
    for (binding, root) in pins { #expect(snapshots.root(of: binding) == root) }

    // Releasing one superseded snapshot makes room, and a stale binding to
    // the reused entry is not mistaken for a live one.
    let (stale, staleRoot) = pins[2]
    #expect(snapshots.releaseProcess(stale) == .retired(staleRoot))
    let fresh = digest("fresh system")
    #expect(snapshots.activate(fresh) == .activated(retired: nil))
    let binding = snapshots.bindNewProcess()
    #expect(snapshots.root(of: binding) == fresh)
    #expect(snapshots.root(of: stale) == nil)
    #expect(snapshots.releaseProcess(stale) == .invalid)
    #expect(snapshots.root(of: binding) == fresh)
  }
}
