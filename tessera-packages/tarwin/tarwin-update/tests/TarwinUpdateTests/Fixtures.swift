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

func window(_ trains: [TarwinTrainVersion]) -> TrainWindow {
  trains.withUnsafeBufferPointer { TrainWindow(history: $0)! }
}

/// A model of the TRFS namespace: enough to give every tree a root digest.
enum Node: Equatable {
  case directory
  case file([UInt8])
  case link([UInt8])
}

func rootDigest(_ tree: [String: Node]) -> Digest256 {
  var stream: [UInt8] = []
  for path in tree.keys.sorted() {
    stream += Array(path.utf8) + [0]
    switch tree[path]! {
    case .directory: stream += [1]
    case .file(let content): stream += [2] + content + [0]
    case .link(let target): stream += [3] + target + [0]
    }
  }
  return digest(stream.isEmpty ? [0xff] : stream)
}

struct ModelSnapshots: SystemSnapshotStore {
  var retained: [[String: Node]]
  var slotRoots: [UInt8: Digest256] = [:]
  var head: [String: Node]? = nil
  var headSlot: BootSlot? = nil
  var sealed: Digest256? = nil
  var failApplyAfter: Int? = nil
  var failPublish = false
  var applied = 0
  var discards = 0

  mutating func branch(from base: Digest256, slot: BootSlot) -> Bool {
    guard let tree = retained.first(where: { rootDigest($0) == base }) else { return false }
    head = tree
    headSlot = slot
    return true
  }

  mutating func apply(_ operation: SystemDeltaOperation) -> Bool {
    if let limit = failApplyAfter, applied >= limit { return false }
    guard head != nil else { return false }
    let path = String(decoding: operation.path, as: UTF8.self)
    switch operation.kind {
    case .makeDirectory: head![path] = .directory
    case .putFile: head![path] = .file(Array(operation.payload))
    case .putLink: head![path] = .link(Array(operation.payload))
    case .remove:
      guard head!.removeValue(forKey: path) != nil else { return false }
    }
    applied += 1
    return true
  }

  mutating func seal() -> Digest256? {
    guard let head else { return nil }
    sealed = rootDigest(head)
    return sealed
  }

  mutating func publish() -> Bool {
    guard !failPublish, let head, let headSlot, let sealed else { return false }
    retained.append(head)
    slotRoots[headSlot.rawValue] = sealed
    self.head = nil
    return true
  }

  mutating func discard() {
    head = nil
    sealed = nil
    discards += 1
  }
}

struct ModelBootSets: BootSetStore {
  var stored: [UInt8: [UInt8]] = [:]
  var failWrite = false
  var corruptOnWrite = false

  mutating func write(_ bootSet: UnsafeRawBufferPointer, slot: BootSlot) -> Bool {
    guard !failWrite else { return false }
    var copy = Array(bootSet)
    if corruptOnWrite { copy[copy.count / 2] ^= 0x10 }
    stored[slot.rawValue] = copy
    return true
  }

  mutating func read(slot: BootSlot, _ body: (UnsafeRawBufferPointer) -> Bool) -> Bool {
    guard let copy = stored[slot.rawValue] else { return false }
    return copy.withUnsafeBytes { body($0) }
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
/// followed by the key byte; a boot set is "signed" when it ends with the
/// digest of everything before, and carries its claims in its first 40 bytes.
struct ModelAuthority: TrainAuthority {
  var floor: UInt64 = 5

  static func sign(_ manifest: [UInt8]) -> [UInt8] { bytes(of: digest(manifest + [0x4b])) }

  static func bootSet(securityVersion: UInt64, systemRoot: Digest256, body: [UInt8]) -> [UInt8] {
    var result = (0..<8).map { UInt8(truncatingIfNeeded: securityVersion >> ($0 * 8)) }
    result += bytes(of: systemRoot) + body
    return result + bytes(of: digest(result))
  }

  func manifestAuthentic(
    _ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool {
    Array(signature) == ModelAuthority.sign(Array(manifest))
  }

  func authenticateBootSet(_ bootSet: UnsafeRawBufferPointer) -> BootSetClaims? {
    let all = Array(bootSet)
    guard all.count >= 72, Array(all.suffix(32)) == bytes(of: digest(Array(all.dropLast(32))))
    else { return nil }
    var version: UInt64 = 0
    for i in 0..<8 { version |= UInt64(all[i]) << (UInt64(i) * 8) }
    let root = all.withUnsafeBytes { Digest256($0, at: 8) }
    return BootSetClaims(securityVersion: version, systemRoot: root)
  }

  func securityFloor() -> UInt64 { floor }
}

struct ModelDrivers: RequiredDriverInventory {
  var drivers: [RequiredDriver] = []
  var requiredDriverCount: Int { drivers.count }
  func requiredDriver(at index: Int) -> RequiredDriver { drivers[index] }
}

struct DeltaStep {
  var kind: SystemDeltaKind
  var path: String
  var payload: [UInt8] = []
}

func encodeDelta(base: Digest256, target: Digest256, steps: [DeltaStep]) -> [UInt8] {
  var storage = [UInt8](repeating: 0xee, count: 1 << 16)
  let used = storage.withUnsafeMutableBytes { output -> Int in
    var writer = SystemDeltaWriter(output: output, baseRoot: base, targetRoot: target)!
    for step in steps {
      let path = Array(step.path.utf8)
      let ok = path.withUnsafeBytes { p in
        step.payload.withUnsafeBytes { writer.append(step.kind, path: p, payload: $0) }
      }
      precondition(ok)
    }
    return writer.used
  }
  return Array(storage[0..<used])
}

/// A complete downloadable train and the system it applies to.
struct TrainFixture {
  var manifest: [UInt8]
  var signature: [UInt8]
  var bootSet: [UInt8]
  var delta: [UInt8]
  var baseTree: [String: Node]
  var targetTree: [String: Node]
  var running: RunningSystem
  var decoded: TrainManifest

  var targetRoot: Digest256 { rootDigest(targetTree) }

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
  firmwareChanged: Bool = false, tarbootChanged: Bool = false, securityVersion: UInt64 = 7
) -> TrainFixture {
  let baseTree: [String: Node] = [
    "bin": .directory, "bin/init": .file([1, 2, 3]), "lib": .directory,
    "lib/old.so": .file([9]), "etc": .directory, "etc/zone": .link(Array("UTC".utf8)),
  ]
  let steps = [
    DeltaStep(kind: .putFile, path: "bin/init", payload: [4, 5, 6, 7]),
    DeltaStep(kind: .remove, path: "lib/old.so"),
    DeltaStep(kind: .makeDirectory, path: "share"),
    DeltaStep(kind: .putFile, path: "share/empty"),
    DeltaStep(kind: .putLink, path: "etc/zone", payload: Array("Europe/Paris".utf8)),
  ]
  var targetTree = baseTree
  targetTree["bin/init"] = .file([4, 5, 6, 7])
  targetTree["lib/old.so"] = nil
  targetTree["share"] = .directory
  targetTree["share/empty"] = .file([])
  targetTree["etc/zone"] = .link(Array("Europe/Paris".utf8))
  let base = rootDigest(baseTree)
  let target = rootDigest(targetTree)
  let delta = encodeDelta(base: base, target: target, steps: steps)
  let bootSet = ModelAuthority.bootSet(
    securityVersion: securityVersion, systemRoot: target,
    body: (0..<999).map { UInt8(truncatingIfNeeded: $0 &* 31) })
  let runningKernel = digest("kernel of the running train")
  let runningTable = digest("system-call table of the running train")
  let decoded = TrainManifest(
    window: window(trains), kernelChanged: kernelChanged, firmwareChanged: firmwareChanged,
    tarbootChanged: tarbootChanged, securityVersion: securityVersion,
    bootSetSize: UInt64(bootSet.count), bootSetDigest: digest(bootSet),
    kernelDigest: kernelChanged ? digest("kernel of the new train") : runningKernel,
    systemCallTable: kernelChanged ? digest("table of the new train") : runningTable,
    baseRoot: base, targetRoot: target, deltaSize: UInt64(delta.count),
    deltaDigest: digest(delta))!
  var fixture = TrainFixture(
    manifest: [], signature: [], bootSet: bootSet, delta: delta, baseTree: baseTree,
    targetTree: targetTree,
    running: RunningSystem(
      train: trains[trains.count - 2], slot: .a, kernelDigest: runningKernel,
      systemCallTable: runningTable, softRebootAvailable: true),
    decoded: decoded)
  fixture.remanifest { _ in }
  return fixture
}

struct InstallWorld {
  var authority = ModelAuthority()
  var drivers = ModelDrivers()
  var snapshots: ModelSnapshots
  var bootSets = ModelBootSets()
  var slots = bootedFromA()

  init(_ fixture: TrainFixture) { snapshots = ModelSnapshots(retained: [fixture.baseTree]) }

  mutating func install(_ fixture: TrainFixture) -> TrainInstallResult {
    fixture.manifest.withUnsafeBytes { manifest in
      fixture.signature.withUnsafeBytes { signature in
        fixture.bootSet.withUnsafeBytes { bootSet in
          fixture.delta.withUnsafeBytes { delta in
            installTrain(
              manifest: manifest, signature: signature, bootSet: bootSet, delta: delta,
              running: fixture.running, authority: authority, drivers: drivers,
              snapshots: &snapshots, bootSets: &bootSets, slots: &slots)
          }
        }
      }
    }
  }

  /// Whether the inactive slot and the slot selection are exactly as booted.
  var untouched: Bool {
    snapshots.slotRoots.isEmpty && bootSets.stored.isEmpty && slots.writes == 0
      && snapshots.head == nil
  }
}
