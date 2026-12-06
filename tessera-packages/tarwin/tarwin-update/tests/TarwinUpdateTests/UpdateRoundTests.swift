import TarwinBoot
import TarwinUpdate
import Testing

/// The backing of a download's staging memory and the record beside it: what
/// a power cut leaves is what was stored here.
final class ModelDownloadStore: TrainDownloadStore {
  let memory: UnsafeMutableRawBufferPointer
  /// The file behind the staging memory.
  var file: [UInt8]
  var record: [UInt8]?
  /// Stores of staged bytes still accepted before one fails; nil for all.
  var stagedStoresBeforeFailure: Int?
  /// Ranges a run of the service restored from the durable staging bytes.
  var loads: [Range<Int>] = []

  init(_ staging: Staging) {
    memory = staging.memory
    file = [UInt8](repeating: 0, count: staging.memory.count)
  }

  func storeStaged(_ range: Range<Int>) -> Bool {
    if let left = stagedStoresBeforeFailure {
      guard left > 0 else { return false }
      stagedStoresBeforeFailure = left - 1
    }
    for index in range { file[index] = memory[index] }
    return true
  }

  func loadStaged(_ range: Range<Int>) -> Bool {
    guard range.lowerBound >= 0, range.upperBound <= memory.count else { return false }
    loads.append(range)
    for index in range { memory[index] = file[index] }
    return true
  }

  func storeRecord(_ bytes: UnsafeRawBufferPointer) -> Bool {
    record = Array(bytes)
    return true
  }

  func loadRecord(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard let record, bytes.count >= record.count else { return false }
    bytes.copyBytes(from: record)
    return true
  }

  func discardRecord() { record = nil }

  /// The next run of the service gets empty memory; `storedTrainDownload`
  /// restores the prefix its record covers from the durable staging bytes.
  func afterPowerCut() -> (Staging, ModelDownloadStore) {
    let staging = Staging(file.count)
    staging.memory.initializeMemory(as: UInt8.self, repeating: 0xa5)
    let store = ModelDownloadStore(staging)
    store.file = file
    store.record = record
    return (staging, store)
  }
}

/// A device and the update service's state on it across runs.
final class RoundWorld {
  let fixture: TrainFixture
  let world: InstallWorld
  let machine = MeasuredMachine()
  var staging: Staging
  var store: ModelDownloadStore
  var download: TrainDownload
  var live: LiveSnapshots
  var running: RunningSystem
  let record = UnsafeMutableRawBufferPointer.allocate(
    byteCount: trainDownloadCheckpointBytes, alignment: 8)

  init(_ fixture: TrainFixture) {
    self.fixture = fixture
    world = InstallWorld(fixture)
    staging = Staging(RoundWorld.stagingSize(fixture))
    store = ModelDownloadStore(staging)
    download = TrainDownload(staging: staging.memory)!
    live = LiveSnapshots(bootRoot: fixture.baseRoot)
    running = fixture.running
  }

  deinit { record.deallocate() }

  static func stagingSize(_ fixture: TrainFixture) -> Int {
    trainManifestBytes + trainSignatureCapacity + fixture.bootSet.count
      + fixture.bootSetSignature.count + fixture.delta.count
  }

  /// The update service starts again on what was stored.
  func restartService() {
    (staging, store) = store.afterPowerCut()
    download = storedTrainDownload(
      staging: staging.memory, store: &store, record: record, authority: world.authority)!
  }

  /// Complete a transfer, store it as a round would, and cut power before
  /// the installation that the next round performs.
  func completeThenPowerCut() {
    var transport = ModelTransport(fixture)
    #expect(
      download.advance(
        transport: &transport, authority: world.authority, running: running,
        holding: fixture.baseRoot, chunk: 4096) == .complete)
    #expect(store.storeStaged(0..<staging.memory.count))
    #expect(download.checkpoint(into: record))
    #expect(
      store.storeRecord(
        UnsafeRawBufferPointer(rebasing: record[0..<trainDownloadCheckpointBytes])))
    restartService()
  }

  func round(
    _ transport: inout ModelTransport, interval: UInt64 = 700, refetches: Int = 2
  ) -> UpdateRoundEnd {
    var snapshots = world.volumes
    var platform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    return continueTrainUpdate(
      &download, transport: &transport, store: &store, record: record, running: &running,
      authority: world.authority, drivers: world.drivers, snapshots: &snapshots,
      bootSets: &world.bootSets, slots: &world.slots, live: &live, platform: &platform,
      chunk: 512, interval: interval, refetches: refetches)
  }

  /// The same round composed with the switch the lifecycle service makes.
  /// A caller seeds the model platform with the boot-set bytes installation
  /// is separately tested to write; this helper composes the two operations.
  func roundAndSwitch(
    _ transport: inout ModelTransport, platform: inout ModelRebootPlatform,
    interval: UInt64 = 700, refetches: Int = 2
  ) -> TrainUpdateRoundResult {
    var snapshots = world.volumes
    var livePlatform = TrfsLivePlatform(disk: world.diskB, machine: machine)
    let carried = carriedBootInfo(running.kernelTrain)
    return continueTrainUpdateAndSwitch(
      &download, transport: &transport, store: &store, record: record, running: &running,
      authority: world.authority, drivers: world.drivers, snapshots: &snapshots,
      bootSets: &world.bootSets, slots: &world.slots, live: &live, platform: &livePlatform,
      carried: carried, terminationBudget: 5_000, switchPlatform: &platform,
      chunk: 512, interval: interval, refetches: refetches)
  }

  var armedForB: Bool {
    var slots = world.slots
    return selectProtectedBootSlot(&slots, recoveryRequested: false) == .slot(.b)
  }
}

/// §29.1, §29.2: the update service's round (UP-053).
@Suite struct UpdateRoundTests {
  func total(_ fixture: TrainFixture) -> Int {
    fixture.manifest.count + fixture.signature.count + fixture.bootSet.count
      + fixture.bootSetSignature.count + fixture.delta.count
  }

  func delivered(_ transport: ModelTransport) -> Int {
    transport.requests.reduce(0) { $0 + $1.count }
  }

  @Test func aRoundDownloadsInstallsAndActivatesATrainThatChangesNoKernel() {
    let device = RoundWorld(makeFixture(kernelChanged: false))
    var transport = ModelTransport(device.fixture)
    #expect(device.round(&transport) == .finished(.activated(slot: .b)))
    #expect(device.world.root(of: .b) == device.fixture.targetRoot)
    #expect(device.world.bootSets.stored[BootSlot.b.rawValue] == device.fixture.bootSet)
    #expect(device.armedForB)
    #expect(device.running.train == device.fixture.decoded.train)
    let launched = device.live.bindNewProcess()
    #expect(device.live.root(of: launched) == device.fixture.targetRoot)
    // Nothing of the train is left for the next run to take up.
    #expect(device.store.record == nil)
    #expect(delivered(transport) == total(device.fixture))
  }

  @Test func aRoundLeavesATrainThatChangesTheKernelInstalledForTheSwitch() {
    let device = RoundWorld(makeFixture())
    var transport = ModelTransport(device.fixture)
    #expect(device.round(&transport) == .finished(.installed(slot: .b, path: .softReboot)))
    #expect(device.armedForB)
    #expect(device.running.train == device.fixture.running.train)
    #expect(device.store.record == nil)
  }

  @Test func aComposedRoundDownloadsInstallsAndSoftReboots() {
    let device = RoundWorld(makeFixture())
    var transport = ModelTransport(device.fixture)
    var platform = ModelRebootPlatform()
    // The model stands for the platform's ESP read: installation is tested
    // to write exactly these signed objects, and the switch loads them.
    platform.stored = device.fixture.bootSet
    platform.storedSignature = device.fixture.bootSetSignature
    let result = device.roundAndSwitch(&transport, platform: &platform)
    #expect(result.end == .finished(.installed(slot: .b, path: .softReboot)))
    #expect(result.transition == .entered)
    #expect(device.download.completedManifest?.train == device.fixture.decoded.train)
    #expect(platform.events.last == "enter")
    #expect(platform.events.filter { $0 == "terminate" }.count == 1)
    #expect(!platform.events.contains("restart") && !platform.events.contains("reset"))
    #expect(device.store.record == nil)
  }

  @Test func completedEvidenceSurvivesAPowerCutBetweenDownloadAndSwitch() {
    let device = RoundWorld(makeFixture())
    device.completeThenPowerCut()
    #expect(device.download.completedManifest?.train == device.fixture.decoded.train)
    var transport = ModelTransport(device.fixture)
    var platform = ModelRebootPlatform()
    platform.stored = device.fixture.bootSet
    platform.storedSignature = device.fixture.bootSetSignature
    let result = device.roundAndSwitch(&transport, platform: &platform)
    #expect(result.end == .finished(.installed(slot: .b, path: .softReboot)))
    #expect(result.transition == .entered)
    #expect(transport.requests.isEmpty)
  }

  @Test func aComposedRoundRestartsThroughFirmwareForAFirmwareTrain() {
    var fixture = makeFixture()
    fixture.remanifest { $0.firmwareChanged = true }
    let device = RoundWorld(fixture)
    var transport = ModelTransport(fixture)
    var platform = ModelRebootPlatform()
    let result = device.roundAndSwitch(&transport, platform: &platform)
    #expect(result.end == .finished(.installed(slot: .b, path: .fullReboot)))
    #expect(result.transition == .restarting(.train))
    #expect(device.download.completedManifest?.train == fixture.decoded.train)
    #expect(platform.events == ["terminate", "restart"])
  }

  @Test func aComposedRoundDoesNotTouchTheSwitchBeforeOrAfterLiveActivation() {
    let device = RoundWorld(makeFixture(kernelChanged: false))
    var transport = ModelTransport(device.fixture)
    var platform = ModelRebootPlatform()
    let result = device.roundAndSwitch(&transport, platform: &platform)
    #expect(result.end == .finished(.activated(slot: .b)))
    #expect(result.transition == nil)
    #expect(platform.events.isEmpty)

    let interrupted = RoundWorld(makeFixture())
    var first = ModelTransport(interrupted.fixture)
    first.readsBeforeDrop = 1
    var switchPlatform = ModelRebootPlatform()
    let waiting = interrupted.roundAndSwitch(&first, platform: &switchPlatform)
    #expect(waiting.transition == nil)
    guard case .waiting = waiting.end else {
      Issue.record("an interrupted transfer did not wait: \(waiting.end)")
      return
    }
    #expect(switchPlatform.events.isEmpty)
  }

  @Test func aPowerCutAnywhereInTheTransferCostsAtMostOneInterval() {
    let fixture = makeFixture()
    let interval = 700
    var cuts = 0
    for reads in stride(from: 1, to: 400, by: 9) {
      let device = RoundWorld(fixture)
      var first = ModelTransport(fixture)
      first.most = 300
      first.readsBeforeDrop = reads
      let end = device.round(&first, interval: UInt64(interval))
      guard case .waiting(let artifact, let offset) = end else {
        // The drop came after the last byte: the train is installed.
        #expect(end == .finished(.installed(slot: .b, path: .softReboot)))
        break
      }
      cuts += 1
      // What a stopped transfer leaves is all stored: the next run asks for
      // the byte after the last one delivered.
      device.restartService()
      var second = ModelTransport(fixture)
      #expect(
        device.round(&second, interval: UInt64(interval))
          == .finished(.installed(slot: .b, path: .softReboot)))
      if artifact == .manifest || artifact == .signature {
        // The manifest and its signature are authenticated together and
        // fetched again together.
        #expect(
          delivered(first) + delivered(second)
            <= total(fixture) + fixture.manifest.count + fixture.signature.count)
      } else {
        #expect(delivered(first) + delivered(second) == total(fixture))
        #expect(second.requests.first { $0.artifact == artifact }?.offset == offset)
      }
      #expect(device.world.root(of: .b) == fixture.targetRoot)
    }
    #expect(cuts > 8)
  }

  @Test func aRestartRestoresOnlyThePrefixTheRecordCovers() {
    let fixture = makeFixture()
    let device = RoundWorld(fixture)
    var first = ModelTransport(fixture)
    first.most = 300
    first.readsBeforeDrop = 8
    guard case .waiting(.bootSet, let offset) = device.round(&first) else {
      Issue.record("the transfer did not stop inside the boot set")
      return
    }
    let stored = device.store.file
    device.restartService()
    let prefix = device.download.persistedPrefixBytes
    #expect(prefix == trainManifestBytes + trainSignatureCapacity + Int(offset))
    #expect(prefix < device.staging.memory.count)
    #expect(Array(device.staging.memory[0..<prefix]) == Array(stored[0..<prefix]))
    var afterPrefixUnchanged = true
    for index in prefix..<device.staging.memory.count where device.staging.memory[index] != 0xa5 {
      afterPrefixUnchanged = false
    }
    #expect(afterPrefixUnchanged)
    #expect(device.store.loads.allSatisfy { $0.upperBound <= prefix })
    var second = ModelTransport(fixture)
    #expect(device.round(&second) == .finished(.installed(slot: .b, path: .softReboot)))
    #expect(second.requests.first?.artifact == .bootSet)
    #expect(second.requests.first?.offset == offset)
  }

  @Test func aRecordIsStoredOnlyAfterTheBytesItSpeaksOf() {
    let fixture = makeFixture()
    // The store stops keeping staged bytes at some point of the transfer,
    // and the power is cut: whatever record is there continues to the train.
    var failures = 0
    for accepted in 0..<12 {
      let device = RoundWorld(fixture)
      device.store.stagedStoresBeforeFailure = accepted
      var first = ModelTransport(fixture)
      let end = device.round(&first)
      guard end == .storeFailed else {
        #expect(end == .finished(.installed(slot: .b, path: .softReboot)))
        continue
      }
      failures += 1
      #expect(device.world.untouched)
      device.restartService()
      var second = ModelTransport(fixture)
      #expect(device.round(&second) == .finished(.installed(slot: .b, path: .softReboot)))
      // The run that lost bytes fetched at most one interval of them again.
      #expect(delivered(first) + delivered(second) <= total(fixture) + 700)
      #expect(device.world.bootSets.stored[BootSlot.b.rawValue] == fixture.bootSet)
    }
    #expect(failures > 3)
  }

  @Test func aStoreThatFailedIsGivenTheSameBytesAgainByTheNextRound() {
    let fixture = makeFixture()
    let device = RoundWorld(fixture)
    device.store.stagedStoresBeforeFailure = 2
    var transport = ModelTransport(fixture)
    #expect(device.round(&transport) == .storeFailed)
    device.store.stagedStoresBeforeFailure = nil
    #expect(device.round(&transport) == .finished(.installed(slot: .b, path: .softReboot)))
    // Nothing was fetched twice: the bytes were still in memory.
    #expect(delivered(transport) == total(fixture))
  }

  @Test func aTrainADriverBlocksIsRefusedBeforeItsBootSetAndImageAreFetched() {
    let trains = Array(trainSequence(52).suffix(3))
    var fixture = makeFixture(trains: trains)
    fixture.running.train = trains[1]
    let device = RoundWorld(fixture)
    let old = RequiredDriver(identifier: 77, api: .first)
    device.world.drivers.drivers = [RequiredDriver(identifier: 1, api: trains[2].driverAPI), old]
    var transport = ModelTransport(fixture)
    #expect(device.round(&transport) == .notTaken(.driverBlocks(old)))
    #expect(transport.delivered(.bootSet) == 0 && transport.delivered(.delta) == 0)
    #expect(device.world.untouched && device.store.record == nil)
    // The driver is updated: the same train is taken.
    device.world.drivers.drivers = [RequiredDriver(identifier: 77, api: trains[2].driverAPI)]
    #expect(device.round(&transport) == .finished(.installed(slot: .b, path: .softReboot)))
  }

  @Test func aDownloadContinuedAfterADriverCameToBlockItsTrainIsNotCarriedOn() {
    let trains = Array(trainSequence(52).suffix(3))
    var fixture = makeFixture(trains: trains)
    fixture.running.train = trains[1]
    let device = RoundWorld(fixture)
    var first = ModelTransport(fixture)
    first.readsBeforeDrop = 14
    guard case .waiting(.delta, _) = device.round(&first) else {
      Issue.record("the transfer did not stop inside the system image")
      return
    }
    // A device was attached whose driver the train does not support.
    let old = RequiredDriver(identifier: 9, api: .first)
    device.world.drivers.drivers = [old]
    device.restartService()
    var second = ModelTransport(fixture)
    #expect(device.round(&second) == .notTaken(.driverBlocks(old)))
    #expect(second.delivered(.delta) == 0)
    #expect(device.world.untouched)
  }

  @Test func anArtifactThatArrivedDamagedIsFetchedAgainAloneInTheSameRound() {
    let fixture = makeFixture()
    let device = RoundWorld(fixture)
    var transport = ModelTransport(fixture)
    transport.damage = (.delta, fixture.delta.count / 2, 1)
    #expect(device.round(&transport) == .finished(.installed(slot: .b, path: .softReboot)))
    #expect(transport.delivered(.bootSet) == fixture.bootSet.count)
    #expect(transport.delivered(.delta) == 2 * fixture.delta.count)
    #expect(device.world.root(of: .b) == fixture.targetRoot)
  }

  @Test func aSourceThatKeepsServingDamageEndsTheRoundAndCostsTheNextOneOnlyThatArtifact() {
    let fixture = makeFixture()
    let device = RoundWorld(fixture)
    var transport = ModelTransport(fixture)
    transport.damage = (.delta, 40, 3)
    #expect(device.round(&transport, refetches: 2) == .notTaken(.corrupt(.delta)))
    #expect(device.world.untouched)
    device.restartService()
    var sound = ModelTransport(fixture)
    #expect(device.round(&sound) == .finished(.installed(slot: .b, path: .softReboot)))
    // The damage cost the round its revalidation (UP-070), which the
    // checkpoint carries over the restart: the manifest and its signature
    // are asked again, but no byte of the verified boot set is.
    #expect(sound.delivered(.bootSet) == 0 && sound.delivered(.manifest) == trainManifestBytes)
    #expect(sound.delivered(.delta) == fixture.delta.count)
  }

  @Test func aSourceWithNoTrainForThisSystemLeavesNothingBehind() {
    var fixture = makeFixture()
    let device = RoundWorld(fixture)
    // The source serves the train the system already runs.
    fixture.remanifest { $0 = device.fixture.decoded }
    device.running.train = fixture.decoded.train
    var transport = ModelTransport(fixture)
    #expect(device.round(&transport) == .notTaken(.trainNotNewer))
    #expect(transport.delivered(.bootSet) == 0)
    #expect(device.store.record == nil && device.world.untouched)
  }

  @Test func aTrainTheDeviceFailedToInstallIsInstalledByTheNextRunWithoutTheSource() {
    let fixture = makeFixture()
    let device = RoundWorld(fixture)
    device.world.bootSets.failWrite = true
    var transport = ModelTransport(fixture)
    #expect(device.round(&transport) == .finished(.refused(.bootSetWriteFailed)))
    device.world.bootSets.failWrite = false
    device.restartService()
    var silent = ModelTransport(fixture)
    silent.readsBeforeDrop = 0
    #expect(device.round(&silent) == .finished(.installed(slot: .b, path: .softReboot)))
    #expect(silent.requests.isEmpty)
    #expect(device.armedForB && device.store.record == nil)
  }

  @Test func stagedBytesThatChangedBetweenRunsAreFetchedAgainAndTheTrainInstalled() {
    let fixture = makeFixture()
    let device = RoundWorld(fixture)
    device.world.bootSets.failWrite = true
    var transport = ModelTransport(fixture)
    #expect(device.round(&transport) == .finished(.refused(.bootSetWriteFailed)))
    device.world.bootSets.failWrite = false
    // The file behind the staging memory lost a bit of the system image.
    device.store.file[device.store.file.count - 9] ^= 0x04
    device.restartService()
    var again = ModelTransport(fixture)
    #expect(device.round(&again) == .finished(.installed(slot: .b, path: .softReboot)))
    #expect(again.delivered(.delta) == fixture.delta.count && again.delivered(.bootSet) == 0)
    #expect(device.world.root(of: .b) == fixture.targetRoot)
  }

  @Test func aTrainTheInstallationRefusesIsDroppedSoTheNextRoundAsksTheSourceAgain() {
    let fixture = makeFixture()
    let device = RoundWorld(fixture)
    device.world.authority.floor = 99
    var transport = ModelTransport(fixture)
    #expect(device.round(&transport) == .finished(.refused(.bootSetRollback)))
    #expect(device.world.untouched && device.store.record == nil)
    #expect(!device.download.isComplete)
    var next = ModelTransport(fixture)
    #expect(device.round(&next) == .finished(.refused(.bootSetRollback)))
    #expect(next.delivered(.manifest) == fixture.manifest.count)
  }

  @Test func aRunThatWasCutAfterInstallingAndBeforeDroppingItsRecordLeavesTheTrainInstalled() {
    let fixture = makeFixture()
    let device = RoundWorld(fixture)
    device.world.bootSets.failWrite = true
    var transport = ModelTransport(fixture)
    #expect(device.round(&transport) == .finished(.refused(.bootSetWriteFailed)))
    device.world.bootSets.failWrite = false
    let record = device.store.record
    #expect(device.round(&transport) == .finished(.installed(slot: .b, path: .softReboot)))
    // The record of the complete download is still there after the cut.
    device.store.record = record
    device.restartService()
    var silent = ModelTransport(fixture)
    silent.readsBeforeDrop = 0
    let end = device.round(&silent)
    #expect(end == .finished(.installed(slot: .b, path: .softReboot)))
    #expect(device.armedForB && device.world.root(of: .b) == fixture.targetRoot)
    #expect(device.world.bootSets.stored[BootSlot.b.rawValue] == fixture.bootSet)
    #expect(device.store.record == nil)
  }

  @Test func aRoundWithoutRoomForARecordOrAnIntervalTakesNothing() {
    let fixture = makeFixture()
    let device = RoundWorld(fixture)
    var transport = ModelTransport(fixture)
    #expect(device.round(&transport, interval: 0) == .storeFailed)
    #expect(transport.requests.isEmpty && device.world.untouched)
  }
}
