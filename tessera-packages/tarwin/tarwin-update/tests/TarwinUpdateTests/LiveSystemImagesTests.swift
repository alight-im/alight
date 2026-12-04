import TRFS
import TarwinBoot
import TarwinUpdate
import TarwinUpdateLive
import Testing

/// The kernel's one measurement state, as a live activation reaches it.
struct MachineMeasure: SystemRootMeasurement {
  let machine: MeasuredMachine
  mutating func measureSystemRoot(expected: Digest256, observed: Digest256) -> Bool {
    machine.measurements.measureSystemRoot(expected: expected, observed: observed)
  }
}

/// A service manager: every service stops, releasing the snapshot it ran
/// from, and starts again from the current one.
struct ModelServices: SystemServiceManager {
  var bindings: [SnapshotBinding] = []
  var comeBack = true

  mutating func restartServices(
    _ snapshots: inout LiveSnapshots, retired: inout RetiredSnapshots
  ) -> Bool {
    for index in bindings.indices {
      retired.note(snapshots.releaseProcess(bindings[index]))
      bindings[index] = snapshots.bindNewProcess()
    }
    return comeBack
  }
}

typealias ModelImages = LiveSystemImages<RamDisk, MachineMeasure, ModelServices>

/// A system booted from slot A of `world`, its boot snapshot mounted.
final class LiveWorld {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ModelImages.storageBytes, alignment: 4096)
  let bootPage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  let machine = MeasuredMachine()
  let world: InstallWorld
  var snapshots: LiveSnapshots

  init(_ fixture: TrainFixture) {
    world = InstallWorld(fixture)
    snapshots = LiveSnapshots(bootRoot: fixture.baseRoot)
  }

  deinit {
    storage.deallocate()
    bootPage.deallocate()
  }

  /// The mounted images at boot: the booted snapshot, mounted by the kernel.
  func images(bootRoot: Digest256, services: ModelServices = ModelServices()) -> ModelImages {
    var images = ModelImages(
      a: world.diskA, b: world.diskB, storage: storage,
      measurements: MachineMeasure(machine: machine), services: services)!
    var boot = TrfsVolume(media: world.diskA, scratch: bootPage)!
    let mounted = boot.mountSystem(expected: trfsDigest(bootRoot)) { _ in true }
    let adopted = images.adoptBootSnapshot(boot, root: bootRoot)
    precondition(mounted && adopted)
    return images
  }
}

func served(_ images: borrowing ModelImages, _ root: Digest256) -> [UInt8]? {
  images.withSnapshot(root) { readFile($0, ["bin", "init"]) } ?? nil
}

@Suite struct LiveSystemImagesTests {
  @Test func anActivatedTrainIsServedBesideTheOneApplicationsStillRunFrom() {
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    #expect(live.world.install(fixture) == .installed(slot: .b, path: .liveActivation))
    let app = live.snapshots.bindNewProcess()
    var images = live.images(
      bootRoot: fixture.baseRoot,
      services: ModelServices(bindings: [live.snapshots.bindNewProcess()]))

    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .activated)
    // The log describes the running software.
    #expect(live.machine.live[11] == extended([fixture.targetRoot]))
    #expect(live.machine.replayed(11) == live.machine.live[11])
    // Services and new processes read the new train; the application keeps
    // reading the one it started from.
    let service = images.services.bindings[0]
    #expect(live.snapshots.root(of: service) == fixture.targetRoot)
    let servedNew = served(images, fixture.targetRoot)
    #expect(servedNew == initOfTarget)
    #expect(live.snapshots.root(of: app) == fixture.baseRoot)
    let servedOld = served(images, fixture.baseRoot)
    #expect(servedOld == initOfBase)

    // The old snapshot is retired when no process uses it.
    let release = images.releaseProcess(app, in: &live.snapshots)
    #expect(release == .retired(fixture.baseRoot))
    let (mounted, old, new) = (
      images.isMounted(fixture.baseRoot), served(images, fixture.baseRoot),
      served(images, fixture.targetRoot)
    )
    #expect(!mounted && old == nil && new == initOfTarget)
  }

  @Test func reactivatingAMountedSnapshotReusesItAndRetiresItOnce() {
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    #expect(live.world.install(fixture) == .installed(slot: .b, path: .liveActivation))
    let baseApp = live.snapshots.bindNewProcess()
    var images = live.images(
      bootRoot: fixture.baseRoot,
      services: ModelServices(bindings: [live.snapshots.bindNewProcess()]))
    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .activated)
    let targetApp = live.snapshots.bindNewProcess()

    // Roll forward to the image the machine booted from, then forward to
    // the train's image again. Both applications already run from those
    // snapshots; each reactivation reuses the mounted snapshot rather than
    // making another logical copy of it.
    var back = fixture
    back.remanifest {
      $0.baseRoot = fixture.targetRoot
      $0.targetRoot = fixture.baseRoot
    }
    #expect(
      activateSystemSnapshot(
        manifest: back.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .activated)
    #expect(live.snapshots.isCurrent(baseApp))
    #expect(!live.snapshots.isCurrent(targetApp))
    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .activated)
    #expect(live.snapshots.isCurrent(targetApp))
    #expect(!live.snapshots.isCurrent(baseApp))

    // When the last process leaves the boot image it is unmounted once,
    // however many times it was activated while mounted.
    #expect(images.releaseProcess(baseApp, in: &live.snapshots) == .retired(fixture.baseRoot))
    let (baseMounted, mounted, target) = (
      images.isMounted(fixture.baseRoot), images.mountedCount, served(images, fixture.targetRoot)
    )
    #expect(!baseMounted && mounted == 1 && target == initOfTarget)
  }

  @Test func aFullTableWithAnUnusedCurrentSnapshotStillActivatesANewSnapshot() {
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    var images = live.images(bootRoot: fixture.baseRoot)
    var update = fixture
    var pins: [SnapshotBinding] = []
    var roots: [Digest256] = []

    // Fill the logical table. Every generation but the last is pinned by a
    // process; the last is current with no user, exactly the one activation
    // may reuse. Each root is published while it is activated, and its mount
    // stays pinned to it as later generations publish.
    for generation in 1...LiveSnapshots.capacity {
      let root = withVolume(live.world.diskB) { volume in
        precondition(
          volume.create(1, name: Array("pinned\(generation)".utf8), kind: .file) != nil)
      }
      roots.append(root)
      update.remanifest { $0.targetRoot = root }
      #expect(
        activateSystemSnapshot(
          manifest: update.decoded, path: .liveActivation, snapshots: &live.snapshots,
          platform: &images) == .activated)
      if generation != LiveSnapshots.capacity {
        pins.append(live.snapshots.bindNewProcess())
      }
    }
    let mountedBefore = images.mountedCount
    #expect(live.snapshots.liveCount == LiveSnapshots.capacity)
    #expect(mountedBefore == LiveSnapshots.capacity)

    // The replacement needs a transient mount beside every live snapshot;
    // once activated, the unused current one is retired and the number of
    // mounts is back at the table's bound.
    let replacement = withVolume(live.world.diskB) { volume in
      precondition(volume.create(1, name: Array("replacement".utf8), kind: .file) != nil)
    }
    update.remanifest { $0.targetRoot = replacement }
    #expect(
      activateSystemSnapshot(
        manifest: update.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .activated)
    let after = (
      current: live.snapshots.currentRoot, count: live.snapshots.liveCount,
      replacementMounted: images.isMounted(replacement), oldMounted: images.isMounted(roots.last!),
      mounted: images.mountedCount, replacementServed: served(images, replacement)
    )
    #expect(after.count == LiveSnapshots.capacity)
    #expect(after.current == replacement)
    #expect(after.replacementMounted && !after.oldMounted)
    #expect(after.mounted == LiveSnapshots.capacity)
    #expect(after.replacementServed != nil)
    withExtendedLifetime(pins) {}
  }

  @Test func aSnapshotOnlyServicesRanFromIsUnmountedByTheirRestart() {
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    #expect(live.world.install(fixture) == .installed(slot: .b, path: .liveActivation))
    var images = live.images(
      bootRoot: fixture.baseRoot,
      services: ModelServices(bindings: [
        live.snapshots.bindNewProcess(), live.snapshots.bindNewProcess(),
      ]))
    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .activated)
    let (mounted, count, new) = (
      images.isMounted(fixture.baseRoot), images.mountedCount, served(images, fixture.targetRoot)
    )
    #expect(!mounted && count == 1 && new == initOfTarget)
  }

  @Test func aTrainActivatedAfterAnotherExtendsTheVolumeTheFirstIsServedFrom() {
    // Two updates without a reboot: both trains are installed into slot B,
    // the second by extending the volume the first is running from.
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    #expect(live.world.install(fixture) == .installed(slot: .b, path: .liveActivation))
    var images = live.images(bootRoot: fixture.baseRoot)
    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .activated)
    let app = live.snapshots.bindNewProcess()

    var running = fixture.running
    running.activated(fixture.decoded)
    let following = makeFollowing(fixture, running: running, kernelChanged: false)
    #expect(
      live.world.install(following, pending: .supersede)
        == .installed(slot: .b, path: .liveActivation))
    #expect(
      activateSystemSnapshot(
        manifest: following.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .activated)

    #expect(live.machine.live[11] == extended([fixture.targetRoot, following.targetRoot]))
    #expect(live.machine.replayed(11) == live.machine.live[11])
    let (newest, earlier) = (
      served(images, following.targetRoot), served(images, fixture.targetRoot)
    )
    #expect(newest == initOfFollowing && earlier == initOfTarget)
    #expect(live.snapshots.root(of: app) == fixture.targetRoot)
    let release = images.releaseProcess(app, in: &live.snapshots)
    #expect(release == .retired(fixture.targetRoot))
    let (count, after) = (images.mountedCount, served(images, following.targetRoot))
    #expect(count == 1 && after == initOfFollowing)
  }

  @Test func aRootNoVolumePublishesIsRefusedWithNothingMeasured() {
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    #expect(live.world.install(fixture) == .installed(slot: .b, path: .liveActivation))
    var images = live.images(bootRoot: fixture.baseRoot)
    var unknown = fixture.decoded
    unknown.targetRoot = digest("not installed")
    #expect(
      activateSystemSnapshot(
        manifest: unknown, path: .liveActivation, snapshots: &live.snapshots, platform: &images)
        == .refused)
    let count = images.mountedCount
    #expect(live.machine.measurements.port.extensions == 0 && count == 1)
    #expect(live.snapshots.currentRoot == fixture.baseRoot)
  }

  @Test func aSnapshotWhoseHeadWasAlteredIsRefusedWithNothingMeasured() {
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    #expect(live.world.install(fixture) == .installed(slot: .b, path: .liveActivation))
    let head = Int(live.world.volumes.state(of: .b)!.head)
    live.world.diskB.live[head * 4096 + 100] ^= 1
    var images = live.images(bootRoot: fixture.baseRoot)
    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .refused)
    let mounted = images.isMounted(fixture.targetRoot)
    #expect(live.machine.measurements.port.extensions == 0 && !mounted)
  }

  @Test func aMeasurementThatFailsMountsNothingAndNeedsAReboot() {
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    #expect(live.world.install(fixture) == .installed(slot: .b, path: .liveActivation))
    live.machine.measurements.port.refusedExtensions = 1
    var images = live.images(bootRoot: fixture.baseRoot)
    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .rebootRequired)
    let (mounted, old) = (images.isMounted(fixture.targetRoot), served(images, fixture.baseRoot))
    #expect(!mounted && old == initOfBase)
    #expect(live.snapshots.currentRoot == fixture.baseRoot)
  }

  @Test func servicesThatDoNotComeBackNeedAReboot() {
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    #expect(live.world.install(fixture) == .installed(slot: .b, path: .liveActivation))
    var images = live.images(
      bootRoot: fixture.baseRoot,
      services: ModelServices(bindings: [live.snapshots.bindNewProcess()], comeBack: false))
    #expect(
      activateSystemSnapshot(
        manifest: fixture.decoded, path: .liveActivation, snapshots: &live.snapshots,
        platform: &images) == .rebootRequired)
    // What did restart reads the measured new snapshot.
    let new = served(images, fixture.targetRoot)
    #expect(new == initOfTarget)
  }

  @Test func theBootSnapshotIsAdoptedOnlyAsTheRootItIsMountedOn() {
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    var images = ModelImages(
      a: live.world.diskA, b: live.world.diskB, storage: live.storage,
      measurements: MachineMeasure(machine: live.machine), services: ModelServices())!
    var boot = TrfsVolume(media: live.world.diskA, scratch: live.bootPage)!
    let mounted = boot.mountSystem(expected: trfsDigest(fixture.baseRoot)) { _ in true }
    let adopted = images.adoptBootSnapshot(boot, root: digest("another root"))
    let count = images.mountedCount
    #expect(mounted && !adopted && count == 0)
  }

  @Test func storageOfAnotherSizeIsRefused() {
    let fixture = makeFixture(kernelChanged: false)
    let live = LiveWorld(fixture)
    let short = UnsafeMutableRawBufferPointer(rebasing: live.storage[0..<(16 * 4096)])
    let images = ModelImages(
      a: live.world.diskA, b: live.world.diskB, storage: short,
      measurements: MachineMeasure(machine: live.machine), services: ModelServices())
    switch images {
    case .some: Issue.record("accepted")
    case .none: break
    }
  }
}
