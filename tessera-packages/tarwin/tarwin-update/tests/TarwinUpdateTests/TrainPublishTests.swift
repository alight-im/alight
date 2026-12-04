import Foundation
import Tarboot
import TarbootSet
import TarwinBoot
import TarwinKernelImageFixture
import TarwinSecurity
@testable import TarwinTrainPublish
import TarwinTrainSigning
import TarwinUpdate
import TarwinUpdateAuthority
import Testing

private let publishInstant: Int64 = 1_800_000_000

private func publisher(_ tag: UInt8) -> TrainSigningIdentity {
  TrainSigningIdentity(
    rootSeed: [UInt8](repeating: tag, count: 32),
    ed25519Seed: [UInt8](repeating: tag &+ 1, count: 32),
    mldsa65Seed: [UInt8](repeating: tag &+ 2, count: 32), rootName: "Publisher root \(tag)",
    signerName: "Publisher \(tag)", serial: [0x31, 0x05], notBefore: publishInstant - 86400,
    notAfter: publishInstant + 90 * 86400)!
}

let releaseSigner = publisher(0x60)
private let otherSigner = publisher(0x80)

/// A publication held in memory: what a server would serve.
struct PublishedObjects: TrainPublishSink {
  var objects: [String: [UInt8]] = [:]
  /// The order objects became visible in.
  var order: [String] = []
  /// Refuse the object with this path.
  var refuses: String?
  /// How many objects had become visible when each withdrawal ran.
  var withdrawals: [Int] = []
  var withdrawalRefused = false
  private var open: (path: String, bytes: [UInt8])?

  mutating func begin(_ path: String) -> Bool {
    guard path != refuses else { return false }
    open = (path, [])
    return true
  }
  mutating func append(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard open != nil else { return false }
    open!.bytes += bytes
    return true
  }
  mutating func end() -> Bool {
    guard let done = open else { return false }
    objects[done.path] = done.bytes
    order.append(done.path)
    open = nil
    return true
  }
  mutating func abandon() { open = nil }
  mutating func alias(_ path: String, of existing: String) -> Bool {
    guard path != refuses, let bytes = objects[existing] else { return false }
    objects[path] = bytes
    order.append(path)
    return true
  }
  mutating func withdrawTrain() -> Bool {
    guard !withdrawalRefused else { return false }
    withdrawals.append(order.count)
    objects = objects.filter { path, _ in
      if path == "TRAIN-A.MAN" || path == "TRAIN-B.MAN" { return false }
      return !path.hasPrefix("FROM-")
    }
    return true
  }
}

/// Media whose sectors stop being readable once this many were read.
private final class FailingMedia<Media: SectorMedia>: SectorMedia {
  let media: Media
  var reads: Int
  init(_ media: Media, reads: Int) {
    self.media = media
    self.reads = reads
  }
  var blocks: UInt64 { media.blocks }
  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    guard reads > 0 else { return false }
    reads -= 1
    return media.read(block, into: into)
  }
  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool { false }
  func flush() -> Bool { false }
}

private struct OneRoot: EnrolledSigningRoots {
  let root: [UInt8]
  func signerClass(ofRoot candidate: UnsafeRawBufferPointer) -> BootSignerClass? {
    Array(candidate) == root ? .tesseraRelease : nil
  }
}

/// A release of train 26.11.2 over the system image of 26.11.1, and the
/// device side of it.
final class ReleaseWorld {
  let trains = trainSequence(2)
  /// The volume every device of 26.11.1 holds, the one the release built
  /// for 26.11.2 by appending to it, and a volume of some unrelated image.
  let baseDisk = RamDisk(blocks: systemVolumeBlocks)
  let targetDisk: RamDisk
  let strangerDisk = RamDisk(blocks: systemVolumeBlocks)
  let baseRoot: Digest256
  let targetRoot: Digest256
  let strangerRoot: Digest256
  let kernel: [UInt8]
  var release: TrainRelease
  var sink = PublishedObjects()

  init() {
    baseRoot = withVolume(baseDisk, populateBase)
    targetDisk = RamDisk(baseDisk.live)
    targetRoot = withVolume(targetDisk, populateTarget)
    strangerRoot = withVolume(strangerDisk) { volume in
      putFile(&volume, 1, "other", [1, 2, 3, 4])
    }
    kernel = signedKernelImage(.x64, train: trains[1], signer: releaseSigner)
    release = TrainRelease(
      train: trains[1], changes: changeLog(recording: trains), bootSetA: [], bootSetB: [],
      systemCallTable: digest("table of 26.11.2"), previousManifest: nil,
      signerClass: .tesseraRelease, bootDrivers: ["drivers/nvme"], instant: publishInstant)
    release.bootSetA = bootSet(slot: "A")
    release.bootSetB = bootSet(slot: "B")
    usePreviousManifest(kernel: digest("kernel of 26.11.1"), table: digest("table of 26.11.1"))
  }

  func bootSet(
    slot: String, securityVersion: UInt64 = 9, root: Digest256? = nil, kernel: [UInt8]? = nil
  ) -> [UInt8] {
    let configuration =
      "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":\(securityVersion),\"slot\":\"\(slot)\"}"
    return try! packBootSetArchive([
      BootSetMember(path: "kernel", bytes: kernel ?? self.kernel),
      BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
      BootSetMember(path: "tessera.init", bytes: [5, 6, 7]),
      BootSetMember(path: "devicekit.manager", bytes: [8, 9]),
      BootSetMember(path: "LibTessera", bytes: [10, 11]),
      BootSetMember(path: "system.trfs.root", bytes: bytes(of: root ?? targetRoot)),
      BootSetMember(path: "drivers/nvme", bytes: [12, 13, 14]),
    ])
  }

  /// A manifest as 26.11.1 was published with, naming that train's kernel
  /// and system-call table.
  func previousManifest(kernel: Digest256, table: Digest256, train: Int = 0) -> [UInt8] {
    let manifest = TrainManifest(
      window: window(Array(trains[0...train])), slot: .a, kernelChanged: true,
      firmwareChanged: false, tarbootChanged: false, securityVersion: 8, bootSetSize: 100,
      bootSetDigest: digest("old set"), bootSetSignatureSize: 10,
      bootSetSignatureDigest: digest("old signature"), kernelDigest: kernel,
      systemCallTable: table, baseRoot: .zero, targetRoot: baseRoot,
      deltaSize: UInt64(systemDeltaHeaderBytes + systemSectorBytes),
      deltaDigest: digest("old image"))!
    var record = [UInt8](repeating: 0, count: trainManifestBytes)
    precondition(record.withUnsafeMutableBytes { manifest.encode(into: $0) })
    return record
  }

  /// The detached signature the previous train was published with.
  func previousSignature(
    _ manifest: [UInt8], signer: TrainSigningIdentity = releaseSigner
  ) -> [UInt8] {
    guard case .signed(let signature) = signer.sign(
      manifest: manifest, changes: changeLog(recording: trains))
    else { preconditionFailure() }
    return signature
  }

  /// Use a signed previous publication exactly as carried release media
  /// carry it: manifest and detached signature together.
  func usePreviousManifest(
    kernel: Digest256, table: Digest256, train: Int = 0,
    signer: TrainSigningIdentity = releaseSigner
  ) {
    let manifest = previousManifest(kernel: kernel, table: table, train: train)
    release.previousManifest = manifest
    release.previousManifestSignature = previousSignature(manifest, signer: signer)
  }

  func publish(bases: [RamDisk]? = nil, signer: TrainSigningIdentity = releaseSigner)
    -> TrainPublication
  {
    publishTrain(
      release, system: targetDisk, bases: bases ?? [baseDisk], signer: signer, into: &sink)
  }

  /// The digest the release's boot sets record for their kernel image.
  var kernelDigest: Digest256 {
    release.bootSetA.withUnsafeBytes { kernelImageDigest(ofBootSet: $0)! }
  }

  /// A device that enrolled the release's root runs 26.11.1 from `running`
  /// and holds `inactive` in its other slot. It downloads the published
  /// train from a server and installs it; the result, and the root its
  /// inactive slot holds afterwards.
  func update(
    running slot: BootSlot, inactive: RamDisk, floor: UInt64 = 5
  ) -> (
    step: TrainDownloadStep, result: TrainInstallResult?, root: Digest256?, requests: [String],
    imageBytes: Int
  ) {
    let server = ModelTrainServer(makeFixture())
    server.objects = [:]
    for (path, bytes) in sink.objects { server.objects["/trains/next/" + path] = bytes }
    let http = HttpSource(server, slot: otherSlot(slot))
    let staging = Staging(4 << 20)
    var download = TrainDownload(staging: staging.memory)!
    let system = RunningSystem(
      train: trains[0], slot: slot, kernelDigest: digest("kernel of 26.11.1"),
      systemCallTable: digest("table of 26.11.1"), softRebootAvailable: true)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    let runningDisk = RamDisk(baseDisk.live)
    var volumes = TrfsSlotVolumes(
      a: slot == .a ? runningDisk : inactive, b: slot == .a ? inactive : runningDisk,
      scratch: scratch)!
    let held = volumes.state(of: otherSlot(slot))?.root
    let work = UnsafeMutableRawBufferPointer.allocate(
      byteCount: platformTrainAuthorityWorkBytes(signatureBytes: trainSignatureCapacity),
      alignment: 8)
    defer { work.deallocate() }
    let driver = Array("drivers/nvme".utf8)
    var list = [UInt8](repeating: 0, count: 20)
    list.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
    var bootSets = ModelBootSets()
    var slots = ModelSlots(
      configuration: ProtectedSlotConfiguration(
        active: slot.rawValue, a: SlotState(tries: slot == .a ? 3 : 0, confirmed: slot == .a),
        b: SlotState(tries: slot == .b ? 3 : 0, confirmed: slot == .b), recoveryRequested: false))
    return driver.withUnsafeBytes { driver in
      [driver].withUnsafeBufferPointer { policy in
        list.withUnsafeBytes { list in
          let authority = PlatformTrainAuthority(
            roots: OneRoot(root: releaseSigner.root), trust: .certified,
            revocations: RevocationWireList(list)!, now: publishInstant + 3600,
            securityFloor: floor, bootDrivers: policy, work: work)!
          let step = download.advance(
            transport: &http.source!, authority: authority, running: system, holding: held,
            chunk: 4096)
          let requests = server.requests.map(\.path)
          guard step == .complete else { return (step, nil, held, requests, 0) }
          let result = installTrain(
            manifest: download.staged(.manifest), signature: download.staged(.signature),
            bootSet: BootSetObjects(
              archive: download.staged(.bootSet), signature: download.staged(.bootSetSignature)),
            delta: download.staged(.delta), running: system, authority: authority,
            drivers: ModelDrivers(), snapshots: &volumes, bootSets: &bootSets, slots: &slots)
          return (
            step, result, volumes.state(of: otherSlot(slot))?.root, requests,
            server.servedBytes(".TDL")
          )
        }
      }
    }
  }
}

@Suite struct TrainPublishTests {
  @Test(arguments: [BootSlot.a, .b])
  func aDeviceHoldingThePreviousImageTakesTheDeltaOfThePublishedTrain(running: BootSlot) {
    // §29.1: one publication serves a device running from either slot.
    let world = ReleaseWorld()
    guard case .published(let train) = world.publish() else {
      Issue.record("not published")
      return
    }
    #expect(train.systemRoot == world.targetRoot && train.deltaBases == [world.baseRoot])
    let update = world.update(running: running, inactive: RamDisk(world.baseDisk.live))
    #expect(update.step == .complete)
    #expect(update.result == .installed(slot: otherSlot(running), path: .softReboot))
    #expect(update.root == world.targetRoot)
    // The delta carried only what the train appended.
    #expect(update.imageBytes < world.sink.objects["IMAGE-A.TDL"]!.count)
    #expect(update.imageBytes == Int(train.deltaBytes))
  }

  @Test func aDeviceHoldingAnotherImageTakesTheWholeImage() {
    let world = ReleaseWorld()
    #expect(world.publish() != .refused(.systemImage))
    let update = world.update(running: .a, inactive: RamDisk(world.strangerDisk.live))
    #expect(update.result == .installed(slot: .b, path: .softReboot))
    #expect(update.root == world.targetRoot)
    #expect(update.imageBytes == world.sink.objects["IMAGE-B.TDL"]!.count)
    // The installed volume mounts as the system image the train signed.
    #expect(update.requests.first!.contains("/FROM-"))
  }

  @Test func theInstalledImageHoldsTheFilesOfTheReleasesImage() {
    let world = ReleaseWorld()
    _ = world.publish()
    let inactive = RamDisk(world.strangerDisk.live)
    let update = world.update(running: .a, inactive: inactive)
    #expect(update.root == world.targetRoot)
    let content = withSystemMount(inactive, root: world.targetRoot) {
      readFile($0, ["bin", "init"])
    }
    #expect(content == initOfTarget)
  }

  @Test func aTrainWhoseKernelAndCallTableAreThePreviousTrainsIsRecordedAsUnchanged() {
    // §29.2: the record comes from the previous train's manifest.
    let world = ReleaseWorld()
    world.usePreviousManifest(
      kernel: world.kernelDigest, table: world.release.systemCallTable)
    guard case .published(let same) = world.publish() else {
      Issue.record("not published")
      return
    }
    #expect(!same.kernelChanged)
    let manifest = world.sink.objects["TRAIN-B.MAN"]!.withUnsafeBytes { TrainManifest(decoding: $0)! }
    #expect(!manifest.kernelChanged)

    // The same kernel with another system-call table is a change.
    world.usePreviousManifest(
      kernel: world.kernelDigest, table: digest("table of 26.11.1"))
    guard case .published(let changed) = world.publish() else {
      Issue.record("not published")
      return
    }
    #expect(changed.kernelChanged)
  }

  @Test func aTrainAfterAnotherIsNotPublishedWithoutThatTrainsManifest() {
    let world = ReleaseWorld()
    world.release.previousManifest = nil
    #expect(world.publish() == .refused(.previousTrain))
    // Nor with a manifest of a train that is not the one before it.
    world.usePreviousManifest(kernel: digest("k"), table: digest("t"), train: 1)
    #expect(world.publish() == .refused(.previousTrain))
    #expect(world.sink.objects.isEmpty)
  }

  @Test func anUnauthenticatedPreviousManifestCannotDecideALiveUpdate() {
    let world = ReleaseWorld()
    var refusals: [TrainPublication] = []

    world.release.previousManifestSignature = nil
    refusals.append(world.publish())

    let signed = world.release.previousManifest
    world.release.previousManifestSignature = world.previousSignature(signed!)
    var tampered = signed!
    tampered[100] ^= 1
    world.release.previousManifest = tampered
    refusals.append(world.publish())

    world.usePreviousManifest(
      kernel: digest("kernel of 26.11.1"), table: digest("table of 26.11.1"),
      signer: otherSigner)
    refusals.append(world.publish())

    #expect(
      refusals == [
        .refused(.previousTrain), .refused(.previousTrain), .refused(.previousTrain),
      ])
    #expect(world.sink.objects.isEmpty)
  }

  @Test func aTrainTheChangeLogDoesNotRecordIsNotPublished() {
    let world = ReleaseWorld()
    world.release.changes = changeLog(recording: [world.trains[0]])
    guard case .refused(.changeLog) = world.publish() else {
      Issue.record("published a train the log does not record")
      return
    }
    #expect(world.sink.objects.isEmpty)
  }

  @Test func aBootSetADeviceWouldRefuseIsNotPublished() {
    // Each of these is refused by `tarboot` or the installer on the
    // device; the publisher refuses it before it writes anything.
    let world = ReleaseWorld()
    let good = world.release
    world.release.bootSetB = world.bootSet(slot: "A")
    #expect(world.publish() == .refused(.bootSet(.b)))
    world.release = good
    world.release.bootSetA = world.bootSet(slot: "A", root: world.baseRoot)
    #expect(world.publish() == .refused(.bootSet(.a)))
    world.release = good
    world.release.bootDrivers = ["drivers/ufs"]
    #expect(world.publish() == .refused(.bootSet(.a)))
    world.release = good
    world.release.bootSetB = world.bootSet(slot: "B", securityVersion: 10)
    #expect(world.publish() == .refused(.bootSetsDiffer))
    world.release = good
    world.release.bootSetB = world.bootSet(
      slot: "B", kernel: signedKernelImage(.x64, train: world.trains[1], signer: otherSigner))
    #expect(world.publish() == .refused(.kernelImage(.b)))
    world.release = good
    world.release.instant = publishInstant + 400 * 86400
    #expect(world.publish() == .refused(.bootSet(.a)))
    #expect(world.sink.objects.isEmpty)
  }

  @Test func aBaseTheImageDoesNotExtendIsRefusedAndNeverBecomesADelta() {
    let world = ReleaseWorld()
    #expect(world.publish(bases: [world.baseDisk, world.strangerDisk]) == .refused(.base(1)))
    // A base whose sectors differ under the same anchors is refused too:
    // its root is the image's base, its data is not.
    let damaged = RamDisk(world.baseDisk.live)
    damaged.live[5 * 4096 + 17] ^= 1
    #expect(world.publish(bases: [damaged]) == .refused(.base(0)))
    #expect(world.publish(bases: [RamDisk(blocks: 8)]) == .refused(.base(0)))
    #expect(world.sink.objects.isEmpty)
  }

  @Test func deltaBasesAreBoundedByTheSignedTrainWindow() {
    let world = ReleaseWorld()
    let admitted = [RamDisk](repeating: world.baseDisk, count: TrainWindow.capacity)
    guard case .published(let train) = world.publish(bases: admitted) else {
      Issue.record("a window of bases was not published")
      return
    }
    #expect(train.deltaBases == [world.baseRoot])

    let limited = ReleaseWorld()
    let excessive = [RamDisk](repeating: limited.baseDisk, count: TrainWindow.capacity + 1)
    #expect(limited.publish(bases: excessive) == .refused(.deltaBaseLimit))
    #expect(limited.sink.objects.isEmpty)
  }

  @Test func basesThatNeedNoDeltaPublishNone() {
    // A formatted, empty volume takes the whole image; a volume that holds
    // the train already needs nothing; a base given twice is one edition.
    let world = ReleaseWorld()
    let empty = RamDisk(blocks: systemVolumeBlocks)
    withVolume(empty)
    guard
      case .published(let train) = world.publish(
        bases: [empty, world.targetDisk, world.baseDisk, world.baseDisk])
    else {
      Issue.record("not published")
      return
    }
    #expect(train.deltaBases == [world.baseRoot])
    #expect(world.sink.objects.keys.filter { $0.contains("/") }.count == 6)
  }

  @Test func aPublicationWithoutADeltaWithdrawsTheStaleEditionBeforeReplacingTheTrain() {
    // Publishing over an earlier publication must not leave that train's
    // delta manifest beside this train's boot sets: a device holding the
    // base would accept the signed manifest and then refuse the new boot
    // set for ever. The edition is absent instead, and §29.1's whole image
    // is what the device takes.
    let world = ReleaseWorld()
    guard case .published = world.publish() else {
      Issue.record("first train not published")
      return
    }
    let edition = trainEditionDirectory(from: world.baseRoot) + "/"
    #expect(world.sink.objects.keys.contains { $0.hasPrefix(edition) })
    #expect(world.sink.withdrawals == [0])

    // Republish the train with new boot sets but no delta from the base.
    world.release.bootSetA = world.bootSet(slot: "A", securityVersion: 10)
    world.release.bootSetB = world.bootSet(slot: "B", securityVersion: 10)
    let visibleBefore = world.sink.order.count
    guard case .published = world.publish(bases: [RamDisk]()) else {
      Issue.record("second train not published")
      return
    }
    #expect(world.sink.withdrawals == [0, visibleBefore])
    #expect(world.sink.objects.keys.allSatisfy { !$0.hasPrefix(edition) })

    let update = world.update(running: .a, inactive: RamDisk(world.baseDisk.live))
    #expect(update.step == .complete)
    #expect(update.result == .installed(slot: .b, path: .softReboot))
    #expect(update.root == world.targetRoot)
    #expect(update.imageBytes == world.sink.objects["IMAGE-B.TDL"]!.count)
    #expect(update.requests.first?.contains("/FROM-") == true)
    #expect(update.requests.contains { $0 == "/trains/next/TRAIN-B.MAN" })
  }

  @Test func aPublicationThatCannotWithdrawTheEarlierTrainChangesNothing() {
    let world = ReleaseWorld()
    guard case .published = world.publish() else {
      Issue.record("first train not published")
      return
    }
    let before = world.sink.objects
    world.sink.withdrawalRefused = true
    world.release.bootSetA = world.bootSet(slot: "A", securityVersion: 10)
    world.release.bootSetB = world.bootSet(slot: "B", securityVersion: 10)
    #expect(world.publish(bases: [RamDisk]()) == .refused(.withdraw))
    #expect(world.sink.objects == before)
  }

  @Test func anEditionsManifestsBecomeVisibleAfterEverythingTheyName() {
    // A device asks for a manifest first: one it can see names objects that
    // are all there.
    let world = ReleaseWorld()
    _ = world.publish()
    let order = world.sink.order
    let directory = trainEditionDirectory(from: world.baseRoot) + "/"
    for edition in ["", directory] {
      for slot in ["A", "B"] {
        let manifest = order.firstIndex(of: "\(edition)TRAIN-\(slot).MAN")!
        for needed in [
          "\(edition)TRAIN-\(slot).SIG", "\(edition)IMAGE-\(slot).TDL", "BOOT-\(slot).TIR",
          "BOOT-\(slot).SIG",
        ] {
          #expect(order.firstIndex(of: needed)! < manifest, "\(needed)")
        }
      }
    }
  }

  @Test func aPublicationThatCannotWriteAnImageLeavesNoManifestThatNamesIt() {
    let world = ReleaseWorld()
    let directory = trainEditionDirectory(from: world.baseRoot) + "/"
    world.sink.refuses = directory + "IMAGE-A.TDL"
    #expect(world.publish() == .refused(.write(directory + "IMAGE-A.TDL")))
    #expect(world.sink.objects.keys.allSatisfy { !$0.hasPrefix(directory) })
    // A device that holds the base still updates: by the whole image.
    let update = world.update(running: .a, inactive: RamDisk(world.baseDisk.live))
    #expect(update.result == .installed(slot: .b, path: .softReboot))
  }

  @Test func aTrainSignedByAKeyTheDeviceDidNotEnrollIsNotTaken() {
    let world = ReleaseWorld()
    world.release.bootSetA = world.bootSet(
      slot: "A", kernel: signedKernelImage(.x64, train: world.trains[1], signer: otherSigner))
    world.release.bootSetB = world.bootSet(
      slot: "B", kernel: signedKernelImage(.x64, train: world.trains[1], signer: otherSigner))
    guard case .published = world.publish(signer: otherSigner) else {
      Issue.record("not published")
      return
    }
    let update = world.update(running: .a, inactive: RamDisk(world.baseDisk.live))
    #expect(update.step == .refused(.manifestSignature))
  }

  @Test func aDirectoryPublishedFromImageFilesServesTheSameObjects() throws {
    // The file media and the directory sink against the ones in memory.
    let world = ReleaseWorld()
    _ = world.publish()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let systemPath = root.appendingPathComponent("system.img").path
    let basePath = root.appendingPathComponent("base.img").path
    try Data(world.targetDisk.live).write(to: URL(fileURLWithPath: systemPath))
    try Data(world.baseDisk.live).write(to: URL(fileURLWithPath: basePath))
    let output = root.appendingPathComponent("train")
    var directory = TrainDirectory(path: output.path)
    for _ in 0..<2 {
      // Publishing again over a publication replaces it with the same.
      let result = publishTrain(
        world.release, system: VolumeImageFile(path: systemPath)!,
        bases: [VolumeImageFile(path: basePath)!], signer: releaseSigner, into: &directory)
      guard case .published = result else {
        Issue.record("not published: \(result)")
        return
      }
      var found: [String: [UInt8]] = [:]
      let files = FileManager.default.enumerator(at: output, includingPropertiesForKeys: nil)!
      for case let file as URL in files where !file.hasDirectoryPath {
        let name = String(file.standardizedFileURL.path.dropFirst(
          output.standardizedFileURL.path.count + 1))
        found[name] = [UInt8](try Data(contentsOf: file))
      }
      #expect(found == world.sink.objects)
    }
    // A file that is not whole sectors is not an image.
    try Data([1, 2, 3]).write(to: URL(fileURLWithPath: basePath))
    #expect(VolumeImageFile(path: basePath) == nil)
    let outside = directory.begin("../outside")
    #expect(!outside)
  }

  @Test func aPublicationThatStopsInsideAnObjectLeavesNothingOfIt() throws {
    // The image stops being readable part of the way through the whole
    // image's stream: the directory holds the boot sets, whole, and no
    // file of the image, under its name or any other.
    let world = ReleaseWorld()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    var whole = PublishedObjects()
    guard
      case .published = publishTrain(
        world.release, system: world.targetDisk, bases: [RamDisk](), signer: releaseSigner,
        into: &whole)
    else {
      Issue.record("not published")
      return
    }
    // Reads made before the image is streamed, then a few sectors of it.
    let counting = FailingMedia(world.targetDisk, reads: Int.max)
    var discard = PublishedObjects()
    _ = publishTrain(
      world.release, system: counting, bases: [RamDisk](), signer: releaseSigner, into: &discard)
    let reads = Int.max - counting.reads
    var directory = TrainDirectory(path: root.path)
    let result = publishTrain(
      world.release, system: FailingMedia(world.targetDisk, reads: reads - 2),
      bases: [RamDisk](), signer: releaseSigner, into: &directory)
    #expect(result == .refused(.systemImage))
    var found: [String: [UInt8]] = [:]
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
    for case let file as URL in files where !file.hasDirectoryPath {
      found[file.lastPathComponent] = [UInt8](try Data(contentsOf: file))
    }
    #expect(found == whole.objects.filter { $0.key.hasPrefix("BOOT-") })
  }

  @Test func anInterruptedPartialIsReplacedExactly() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let final = root.appendingPathComponent("IMAGE-A.TDL")
    let partial = final.appendingPathExtension("partial")
    try Data([UInt8](repeating: 0xAA, count: 32)).write(to: partial)

    var directory = TrainDirectory(path: root.path)
    let began = directory.begin("IMAGE-A.TDL")
    #expect(began)
    let replacement = [UInt8](repeating: 0x5A, count: 8)
    let appended = replacement.withUnsafeBytes { directory.append($0) }
    let ended = directory.end()
    #expect(appended && ended)
    let published = try Data(contentsOf: final)
    #expect(published == Data(replacement))
    #expect(!FileManager.default.fileExists(atPath: partial.path))
  }

  @Test func aWithdrawalReachesItsDurabilityBarrierOnlyAfterTheStaleTrainIsGone() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let manager = FileManager.default
    let manifest = root.appendingPathComponent("TRAIN-A.MAN")
    try Data([1, 2, 3]).write(to: manifest)
    let edition = root.appendingPathComponent("FROM-" + String(repeating: "0", count: 64))
    try manager.createDirectory(at: edition, withIntermediateDirectories: false)
    try Data([4, 5, 6]).write(to: edition.appendingPathComponent("IMAGE-A.TDL"))

    var rootBarrierSeen = false
    var staleTrainGoneAtBarrier = false
    var directory = TrainDirectory(path: root.path) { url in
      if url.standardizedFileURL.path == root.standardizedFileURL.path {
        rootBarrierSeen = true
        staleTrainGoneAtBarrier =
          !manager.fileExists(atPath: manifest.path) && !manager.fileExists(atPath: edition.path)
      }
      return true
    }

    #expect(directory.withdrawTrain())
    #expect(rootBarrierSeen)
    #expect(staleTrainGoneAtBarrier)
    #expect(!manager.fileExists(atPath: manifest.path))
    #expect(!manager.fileExists(atPath: edition.path))
  }

  @Test func aDirectoryAtAManifestNameIsForeignDamageNotARecursiveWithdrawal() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    let foreign = root.appendingPathComponent("TRAIN-A.MAN")
    try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let kept = foreign.appendingPathComponent("not-a-train-object")
    try Data([9, 8, 7]).write(to: kept)

    var directory = TrainDirectory(path: root.path)
    #expect(!directory.withdrawTrain())
    #expect(FileManager.default.fileExists(atPath: kept.path))
  }

  @Test func aWithdrawalWhoseDurabilityBarrierFailsDoesNotAnswerSuccess() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1, 2, 3]).write(to: root.appendingPathComponent("TRAIN-A.MAN"))

    var directory = TrainDirectory(path: root.path) { _ in false }
    #expect(!directory.withdrawTrain())
  }

  @Test func aFileAtAnEditionNameIsForeignDamageNotAWithdrawal() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let foreign = root.appendingPathComponent("FROM-" + String(repeating: "0", count: 64))
    try Data([5, 4, 3]).write(to: foreign)

    var directory = TrainDirectory(path: root.path)
    #expect(!directory.withdrawTrain())
    #expect(FileManager.default.fileExists(atPath: foreign.path))
  }

  @Test func aSymbolicLinkAtAnEditionNameIsForeignDamageNeverAPathOutOfThePublication() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    let inside = root.appendingPathComponent("innocent")
    try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let kept = inside.appendingPathComponent("not-a-train-object")
    try Data([2, 3, 4]).write(to: kept)
    let link = root.appendingPathComponent("FROM-" + String(repeating: "0", count: 64))
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inside)

    var directory = TrainDirectory(path: root.path)
    #expect(!directory.withdrawTrain())
    #expect(FileManager.default.fileExists(atPath: kept.path))
    var isDirectory = ObjCBool(false)
    #expect(FileManager.default.fileExists(atPath: link.path, isDirectory: &isDirectory))
  }

  @Test func onePublicationDirectoryAdmitsOnePublisherAtATime() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    var first = TrainDirectory(path: root.path)
    var second = TrainDirectory(path: root.path)
    #expect(!second.withdrawTrain())
    #expect(!second.begin("BOOT-A.TIR"))
    #expect(first.begin("BOOT-A.TIR"))
    let bytes = [UInt8](repeating: 0x42, count: 16)
    #expect(bytes.withUnsafeBytes { first.append($0) })
    #expect(first.end())
    #expect(try Data(contentsOf: root.appendingPathComponent("BOOT-A.TIR")) == Data(bytes))
  }

  @Test func aPublicationLockEndsWithItsPublisher() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    func publishOnce() -> Bool {
      var directory = TrainDirectory(path: root.path)
      guard directory.begin("BOOT-A.TIR") else { return false }
      let bytes = [UInt8](repeating: 0x24, count: 8)
      return bytes.withUnsafeBytes { directory.append($0) } && directory.end()
    }
    #expect(publishOnce())
    #expect(publishOnce())
  }
}
