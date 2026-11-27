import TRFS
import TarwinBoot
import TarwinUpdate

func train(_ year: UInt8, _ month: UInt8, _ week: UInt8) -> TarwinTrainVersion {
  TarwinTrainVersion(year: year, month: month, week: week)!
}

func digest(_ bytes: [UInt8]) -> Digest256 { bytes.withUnsafeBytes { SHA256.hash($0) } }

func digest(_ text: String) -> Digest256 { digest(Array(text.utf8)) }

func bytes(of digest: Digest256) -> [UInt8] { (0..<32).map { digest.byte($0) } }

/// `count` consecutive trains, four per month, starting at 26.11.1.
func trainSequence(_ count: Int) -> [TarwinTrainVersion] {
  var result: [TarwinTrainVersion] = []
  var year: UInt8 = 26
  var month: UInt8 = 11
  var week: UInt8 = 1
  while result.count < count {
    result.append(train(year, month, week))
    week += 1
    if week > 4 {
      week = 1
      month += 1
      if month > 12 {
        month = 1
        year += 1
      }
    }
  }
  return result
}

/// A change log that records `trains`, oldest first, with every heading of
/// §33.6: what the release holds when it signs a fixture's train.
func changeLog(recording trains: [TarwinTrainVersion]) -> [UInt8] {
  var text = "# Tarwin changes\n\n"
  for train in trains {
    text += "## \(train.year).\(train.month).\(train.week)\n\n"
    for raw in 0..<UInt8(ChangeLogHeading.count) {
      text += "\(ChangeLogHeading(rawValue: raw)!.name): none.\n\n"
    }
  }
  return Array(text.utf8)
}

/// The trains of `window`, oldest first.
func trains(of window: TrainWindow) -> [TarwinTrainVersion] {
  (0..<window.count).map { window[$0] }
}

func window(_ trains: [TarwinTrainVersion]) -> TrainWindow {
  trains.withUnsafeBufferPointer { TrainWindow(history: $0)! }
}

/// Sector media in memory with a write cache: a write is lost at a power
/// cut unless a flush completed after it. Serves both real TRFS volumes and
/// the update path.
final class RamDisk: TrfsMedia, SectorMedia {
  let blocks: UInt64
  var stable: [UInt8]
  var live: [UInt8]
  /// Writes and flushes still allowed before the power goes; nil for no cut.
  var operationsBeforeCut: Int?
  var dead = false
  /// The sector whose write the cut interrupted, and what had reached it.
  var torn: (sector: Int, bytes: [UInt8])?
  var writes = 0
  /// Flip one bit of this sector whenever it is written.
  var corruptsSector: UInt64?
  /// Flushes that report failure and keep nothing, with the device alive.
  var flushFailures = 0
  /// Fail the first flush that follows this many writes.
  var failsFlushAfterWrites: Int?

  init(_ image: [UInt8]) {
    precondition(image.count % 4096 == 0)
    blocks = UInt64(image.count / 4096)
    stable = image
    live = image
  }

  convenience init(blocks: Int) { self.init([UInt8](repeating: 0, count: blocks * 4096)) }

  private func proceed() -> Bool {
    if dead { return false }
    if let left = operationsBeforeCut {
      if left == 0 {
        dead = true
        return false
      }
      operationsBeforeCut = left - 1
    }
    return true
  }

  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    guard !dead, block < blocks, into.count == 4096 else { return false }
    let start = Int(block) * 4096
    live[start..<(start + 4096)].withUnsafeBytes { into.copyMemory(from: $0) }
    return true
  }

  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, from.count == 4096 else { return false }
    let start = Int(block) * 4096
    guard proceed() else {
      if torn == nil, operationsBeforeCut != nil {
        torn = (start, Array(from.prefix(512)))
      }
      return false
    }
    for i in 0..<4096 { live[start + i] = from[i] }
    if block == corruptsSector { live[start + 2000] ^= 4 }
    writes += 1
    return true
  }

  func flush() -> Bool {
    guard proceed() else { return false }
    if let after = failsFlushAfterWrites, writes >= after {
      failsFlushAfterWrites = nil
      return false
    }
    if flushFailures > 0 {
      flushFailures -= 1
      return false
    }
    stable = live
    return true
  }

  /// What the media holds after the power returns. `cacheSurvived` keeps
  /// every write the device had accepted; otherwise only flushed ones, with
  /// the interrupted write's first 512 bytes on its sector when `tear`.
  func afterPowerCut(cacheSurvived: Bool, tear: Bool) -> RamDisk {
    var image = cacheSurvived ? live : stable
    if tear, let torn {
      for i in 0..<torn.bytes.count { image[torn.sector + i] = torn.bytes[i] }
    }
    return RamDisk(image)
  }
}

func digest256(_ digest: TrfsDigest) -> Digest256 {
  var raw = [UInt8](repeating: 0, count: 32)
  let ok = raw.withUnsafeMutableBytes { digest.encode(into: $0) }
  precondition(ok)
  return raw.withUnsafeBytes { Digest256($0, at: 0) }
}

func trfsDigest(_ digest: Digest256) -> TrfsDigest {
  bytes(of: digest).withUnsafeBytes { TrfsDigest($0)! }
}

/// Run `body` on the real TRFS volume of `disk`, formatting a blank one, and
/// return the root it leaves published.
@discardableResult
func withVolume(
  _ disk: RamDisk, _ body: (inout TrfsVolume<RamDisk>) -> Void = { _ in }
) -> Digest256 {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  defer { scratch.deallocate() }
  var volume = TrfsVolume(media: disk, scratch: scratch)!
  if !volume.mount() { precondition(volume.formatBlank()) }
  body(&volume)
  return volume.snapshot.map { digest256($0.digest) } ?? .zero
}

/// Create or replace the file `name` in directory `parent`.
func putFile(
  _ volume: inout TrfsVolume<RamDisk>, _ parent: UInt64, _ name: String, _ content: [UInt8]
) {
  let bytes = Array(name.utf8)
  if case .file = volume.lookup(parent, name: bytes, in: volume.snapshot!) {
    precondition(volume.unlinkFile(parent, name: bytes))
  }
  let file = volume.create(parent, name: bytes, kind: .file)!
  var index: UInt64 = 0
  var rest = content[...]
  while !rest.isEmpty {
    let page = Array(rest.prefix(4096))
    precondition(page.withUnsafeBytes { volume.writePage(file, index: index, bytes: $0) })
    rest = rest.dropFirst(4096)
    index += 1
  }
}

/// The content of `path` below the root of the mounted system snapshot, or
/// nil when it is absent.
func readFile(_ volume: borrowing TrfsVolume<RamDisk>, _ path: [String]) -> [UInt8]? {
  guard let root = volume.snapshot else { return nil }
  var node: UInt64 = 1
  for (depth, name) in path.enumerated() {
    switch volume.lookup(node, name: Array(name.utf8), in: root) {
    case .directory(let id) where depth < path.count - 1: node = id
    case .file(let id) where depth == path.count - 1: node = id
    default: return nil
    }
  }
  guard let length = volume.length(node, in: root) else { return nil }
  var content: [UInt8] = []
  var page = [UInt8](repeating: 0, count: 4096)
  var index: UInt64 = 0
  while UInt64(content.count) < length {
    let valid = page.withUnsafeMutableBytes { volume.readPage(node, index: index, in: root, into: $0) }
    guard let valid, valid > 0 else { return nil }
    content += page[0..<valid]
    index += 1
  }
  return content
}

/// Mount `disk` as a system image pinned to `root`, the way the kernel does,
/// and hand the read-only volume to `body`. Nil when TRFS refuses the mount.
func withSystemMount<R>(
  _ disk: RamDisk, root: Digest256, _ body: (borrowing TrfsVolume<RamDisk>) -> R
) -> R? {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  defer { scratch.deallocate() }
  var volume = TrfsVolume(media: disk, scratch: scratch)!
  var measured: TrfsDigest?
  guard
    volume.mountSystem(
      expected: trfsDigest(root),
      measure: {
        measured = $0
        return true
      }), measured.map(digest256) == root
  else { return nil }
  return body(volume)
}

let initOfBase: [UInt8] = (0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
let initOfTarget: [UInt8] = (0..<9000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) }

/// The system image of the running train.
func populateBase(_ volume: inout TrfsVolume<RamDisk>) {
  let bin = volume.create(1, name: Array("bin".utf8), kind: .directory)!
  putFile(&volume, bin, "init", initOfBase)
  let lib = volume.create(1, name: Array("lib".utf8), kind: .directory)!
  putFile(&volume, lib, "old.so", [9])
  putFile(&volume, lib, "kept.so", [1, 2, 3])
  let etc = volume.create(1, name: Array("etc".utf8), kind: .directory)!
  precondition(volume.createSymlink(etc, name: Array("zone".utf8), target: Array("UTC".utf8)) != nil)
}

/// What the new train changes in it.
func populateTarget(_ volume: inout TrfsVolume<RamDisk>) {
  guard case .directory(let bin) = volume.lookup(1, name: Array("bin".utf8), in: volume.snapshot!),
    case .directory(let lib) = volume.lookup(1, name: Array("lib".utf8), in: volume.snapshot!)
  else { preconditionFailure() }
  putFile(&volume, bin, "init", initOfTarget)
  precondition(volume.unlinkFile(lib, name: Array("old.so".utf8)))
  let share = volume.create(1, name: Array("share".utf8), kind: .directory)!
  putFile(&volume, share, "empty", [])
}

/// Pack the delta between two images with the release pipeline's packer.
func packDelta(base: RamDisk, target: RamDisk) -> [UInt8]? {
  var scratch = [UInt8](repeating: 0, count: 8192)
  return scratch.withUnsafeMutableBytes { scratch -> [UInt8]? in
    let page = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<4096])
    guard let extent = systemDeltaExtent(base: base, target: target, scratch: page),
      let size = extent.byteCount
    else { return nil }
    var delta = [UInt8](repeating: 0xee, count: size)
    let ok = delta.withUnsafeMutableBytes {
      packSystemDelta(base: base, target: target, scratch: scratch, output: $0)
    }
    return ok ? delta : nil
  }
}

let systemVolumeBlocks = 160

struct ModelBootSets: BootSetStore {
  /// Each slot's archive, and the detached signature beside it.
  var stored: [UInt8: [UInt8]] = [:]
  var signatures: [UInt8: [UInt8]] = [:]
  var failWrite = false
  var corruptOnWrite = false
  var corruptSignatureOnWrite = false

  mutating func write(_ bootSet: BootSetObjects, slot: BootSlot) -> Bool {
    guard !failWrite else { return false }
    var copy = Array(bootSet.archive)
    if corruptOnWrite { copy[copy.count / 2] ^= 0x10 }
    stored[slot.rawValue] = copy
    var signature = Array(bootSet.signature)
    if corruptSignatureOnWrite { signature[0] ^= 0x10 }
    signatures[slot.rawValue] = signature
    return true
  }

  mutating func read(slot: BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool {
    guard let copy = stored[slot.rawValue], let signature = signatures[slot.rawValue] else {
      return false
    }
    return copy.withUnsafeBytes { archive in
      signature.withUnsafeBytes { body(BootSetObjects(archive: archive, signature: $0)) }
    }
  }
}

struct ModelSlots: ProtectedSlotStore {
  var configuration: ProtectedSlotConfiguration?
  var failWrites = false
  var writes = 0

  mutating func read() -> ProtectedSlotConfiguration? { configuration }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    guard !failWrites else { return false }
    self.configuration = configuration
    writes += 1
    return true
  }
}

func bootedFromA() -> ModelSlots {
  ModelSlots(
    configuration: ProtectedSlotConfiguration(
      active: 0, a: SlotState(tries: 3, confirmed: true),
      b: SlotState(tries: 0, confirmed: false), recoveryRequested: false))
}

/// The test key chain: a manifest signature is the digest of the manifest
/// followed by the key byte; a boot set's detached signature is the digest
/// of its archive followed by another key byte, and the archive carries its
/// claims in its first 41 bytes.
struct ModelAuthority: SoftRebootAuthority {
  var floor: UInt64 = 5
  /// Whether a boot set's kernel image carries the signature its boot set
  /// does.
  var kernelSigned = true

  func kernelImageSigned(kernel: UnsafeRawBufferPointer, bootSet: BootSetObjects) -> Bool {
    kernelSigned
  }

  static func sign(_ manifest: [UInt8]) -> [UInt8] { bytes(of: digest(manifest + [0x4b])) }

  static func bootSet(
    securityVersion: UInt64, systemRoot: Digest256, slot: BootSlot = .b,
    kernelOptions: UInt64 = 0, debugImage: Bool = false, body: [UInt8]
  ) -> [UInt8] {
    var result = (0..<8).map { UInt8(truncatingIfNeeded: securityVersion >> ($0 * 8)) }
    result += bytes(of: systemRoot) + [slot.rawValue]
    result += (0..<8).map { UInt8(truncatingIfNeeded: kernelOptions >> ($0 * 8)) }
    result.append(debugImage ? 1 : 0)
    result += body
    return result
  }

  static func signBootSet(_ archive: [UInt8]) -> [UInt8] { bytes(of: digest(archive + [0x53])) }

  func manifestAuthentic(
    _ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool {
    Array(signature) == ModelAuthority.sign(Array(manifest))
  }

  func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims? {
    let all = Array(bootSet.archive)
    guard all.count >= 50, Array(bootSet.signature) == ModelAuthority.signBootSet(all),
      let slot = BootSlot(rawValue: all[40])
    else { return nil }
    var version: UInt64 = 0
    for i in 0..<8 { version |= UInt64(all[i]) << (UInt64(i) * 8) }
    var options: UInt64 = 0
    for i in 0..<8 { options |= UInt64(all[41 + i]) << (UInt64(i) * 8) }
    let root = all.withUnsafeBytes { Digest256($0, at: 8) }
    return BootSetClaims(
      securityVersion: version, systemRoot: root, slot: slot, kernelOptions: options,
      debugImage: all[49] != 0)
  }

  func securityFloor() -> UInt64 { floor }
}

struct ModelDrivers: RequiredDriverInventory {
  var drivers: [RequiredDriver] = []
  var requiredDriverCount: Int { drivers.count }
  func requiredDriver(at index: Int) -> RequiredDriver { drivers[index] }
}

/// A complete downloadable train and the system it applies to.
struct TrainFixture {
  var manifest: [UInt8]
  var signature: [UInt8]
  var bootSet: [UInt8]
  var bootSetSignature: [UInt8]
  var delta: [UInt8]
  /// The system volume every device of the running train holds, and the
  /// one the release pipeline built for the new train.
  var baseImage: [UInt8]
  var targetImage: [UInt8]
  var baseRoot: Digest256
  var targetRoot: Digest256
  var running: RunningSystem
  var decoded: TrainManifest

  /// Replace the delta and re-sign a manifest that names it.
  mutating func redelta(_ delta: [UInt8], base: Digest256? = nil) {
    self.delta = delta
    remanifest {
      $0.deltaDigest = digest(delta)
      $0.deltaSize = UInt64(delta.count)
      if let base { $0.baseRoot = base }
    }
  }

  /// Sign the boot set again and re-sign a manifest that names both objects.
  mutating func resignBootSet() {
    bootSetSignature = ModelAuthority.signBootSet(bootSet)
    let (archive, signature) = (bootSet, bootSetSignature)
    remanifest {
      $0.bootSetDigest = digest(archive)
      $0.bootSetSize = UInt64(archive.count)
      $0.bootSetSignatureDigest = digest(signature)
      $0.bootSetSignatureSize = UInt64(signature.count)
    }
  }

  /// The same train as its release publishes it for `slot`: the boot set
  /// names that slot and so does the manifest.
  mutating func retarget(_ slot: BootSlot) {
    bootSet[40] = slot.rawValue
    resignBootSet()
    remanifest { $0.slot = slot }
  }

  /// Re-encode and re-sign after `change` edits the manifest.
  mutating func remanifest(_ change: (inout TrainManifest) -> Void) {
    change(&decoded)
    manifest = [UInt8](repeating: 0, count: trainManifestBytes)
    let ok = manifest.withUnsafeMutableBytes { decoded.encode(into: $0) }
    precondition(ok)
    signature = ModelAuthority.sign(manifest)
  }
}

func makeFixture(
  trains: [TarwinTrainVersion] = trainSequence(3), kernelChanged: Bool = true,
  firmwareChanged: Bool = false, tarbootChanged: Bool = false, securityVersion: UInt64 = 7,
  bootKernelOptions: UInt64 = 4, bootDebugImage: Bool = false
) -> TrainFixture {
  let baseDisk = RamDisk(blocks: systemVolumeBlocks)
  let base = withVolume(baseDisk, populateBase)
  let targetDisk = RamDisk(baseDisk.live)
  let target = withVolume(targetDisk, populateTarget)
  let delta = packDelta(base: baseDisk, target: targetDisk)!
  let bootSet = ModelAuthority.bootSet(
    securityVersion: securityVersion, systemRoot: target,
    kernelOptions: bootKernelOptions, debugImage: bootDebugImage,
    body: (0..<999).map { UInt8(truncatingIfNeeded: $0 &* 31) })
  let bootSetSignature = ModelAuthority.signBootSet(bootSet)
  let runningKernel = digest("kernel of the running train")
  let runningTable = digest("system-call table of the running train")
  let decoded = TrainManifest(
    window: window(trains), slot: .b, kernelChanged: kernelChanged, firmwareChanged: firmwareChanged,
    tarbootChanged: tarbootChanged, securityVersion: securityVersion,
    bootSetSize: UInt64(bootSet.count), bootSetDigest: digest(bootSet),
    bootSetSignatureSize: UInt64(bootSetSignature.count),
    bootSetSignatureDigest: digest(bootSetSignature),
    kernelDigest: kernelChanged ? digest("kernel of the new train") : runningKernel,
    systemCallTable: kernelChanged ? digest("table of the new train") : runningTable,
    baseRoot: base, targetRoot: target, deltaSize: UInt64(delta.count),
    deltaDigest: digest(delta))!
  var fixture = TrainFixture(
    manifest: [], signature: [], bootSet: bootSet, bootSetSignature: bootSetSignature,
    delta: delta,
    baseImage: baseDisk.live, targetImage: targetDisk.live, baseRoot: base, targetRoot: target,
    running: RunningSystem(
      train: trains[trains.count - 2], slot: .a, kernelDigest: runningKernel,
      systemCallTable: runningTable, softRebootAvailable: true),
    decoded: decoded)
  fixture.remanifest { _ in }
  return fixture
}

let initOfFollowing: [UInt8] = (0..<7000).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) }

/// The train after `previous`'s, as its release publishes it for a system
/// whose inactive slot holds `previous`'s train: the delta builds on that
/// train's snapshot. `running` is what such a system reports.
func makeFollowing(
  _ previous: TrainFixture, running: RunningSystem, kernelChanged: Bool = true
) -> TrainFixture {
  let trains = trainSequence(4)
  let baseDisk = RamDisk(previous.targetImage)
  let targetDisk = RamDisk(previous.targetImage)
  let target = withVolume(targetDisk) { volume in
    guard
      case .directory(let bin) = volume.lookup(1, name: Array("bin".utf8), in: volume.snapshot!)
    else { preconditionFailure() }
    putFile(&volume, bin, "init", initOfFollowing)
  }
  let delta = packDelta(base: baseDisk, target: targetDisk)!
  let bootSet = ModelAuthority.bootSet(
    securityVersion: 8, systemRoot: target,
    body: (0..<1500).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 5) })
  let bootSetSignature = ModelAuthority.signBootSet(bootSet)
  let decoded = TrainManifest(
    window: window(trains), slot: .b, kernelChanged: kernelChanged, firmwareChanged: false,
    tarbootChanged: false, securityVersion: 8,
    bootSetSize: UInt64(bootSet.count), bootSetDigest: digest(bootSet),
    bootSetSignatureSize: UInt64(bootSetSignature.count),
    bootSetSignatureDigest: digest(bootSetSignature),
    kernelDigest: kernelChanged ? digest("kernel of the following train") : running.kernelDigest,
    systemCallTable: kernelChanged
      ? digest("table of the following train") : running.systemCallTable,
    baseRoot: previous.targetRoot, targetRoot: target, deltaSize: UInt64(delta.count),
    deltaDigest: digest(delta))!
  var fixture = TrainFixture(
    manifest: [], signature: [], bootSet: bootSet, bootSetSignature: bootSetSignature,
    delta: delta, baseImage: previous.targetImage, targetImage: targetDisk.live,
    baseRoot: previous.targetRoot, targetRoot: target, running: running, decoded: decoded)
  fixture.remanifest { _ in }
  return fixture
}

final class InstallWorld {
  var authority = ModelAuthority()
  var drivers = ModelDrivers()
  var diskA: RamDisk
  var diskB: RamDisk
  var bootSets = ModelBootSets()
  var slots = bootedFromA()
  let baseImage: [UInt8]
  private let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)

  /// Both slots hold the running train's system image.
  init(_ fixture: TrainFixture) {
    baseImage = fixture.baseImage
    diskA = RamDisk(fixture.baseImage)
    diskB = RamDisk(fixture.baseImage)
  }

  deinit { scratch.deallocate() }

  var volumes: TrfsSlotVolumes<RamDisk> { TrfsSlotVolumes(a: diskA, b: diskB, scratch: scratch)! }

  func install(_ fixture: TrainFixture, pending: PendingTrainPolicy = .keep) -> TrainInstallResult {
    var snapshots = volumes
    return fixture.manifest.withUnsafeBytes { manifest in
      fixture.signature.withUnsafeBytes { signature in
        fixture.bootSet.withUnsafeBytes { archive in
          fixture.bootSetSignature.withUnsafeBytes { bootSetSignature in
            fixture.delta.withUnsafeBytes { delta in
              installTrain(
                manifest: manifest, signature: signature,
                bootSet: BootSetObjects(archive: archive, signature: bootSetSignature),
                delta: delta, running: fixture.running, authority: authority, drivers: drivers,
                snapshots: &snapshots, bootSets: &bootSets, slots: &slots, pending: pending)
            }
          }
        }
      }
    }
  }

  func root(of slot: BootSlot) -> Digest256? { volumes.state(of: slot)?.root }

  /// Whether no byte of either slot's volume, no boot set and no slot state
  /// has changed since boot.
  var untouched: Bool {
    diskA.live == baseImage && diskB.live == baseImage && bootSets.stored.isEmpty
      && slots.writes == 0
  }
}

extension Array where Element == UInt8 {
  /// This image with the two anchor sectors of `other`: anchors carry a
  /// volume's own generation, everything after them is the image.
  func replacingAnchors(of other: [UInt8]) -> [UInt8] { Array(other[0..<8192] + self[8192...]) }
}
