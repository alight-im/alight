import TRFS
import Tarboot
import TarwinArchHostedBoot
import TarwinArchHostedMachine
import TarwinBoot
import TarwinUpdate

// `boot.recovery`: Tarwin §6.5 rule 4 and §30.3 over the hosted machine.
// The reinstallation and repair decisions, train-object verification, TRFS
// publication and protected-slot arming are the production tarwin-update and
// tarwin-boot paths. The hosted part supplies real TRFS media with a power-
// cuttable write cache, boot-set storage and the platform-provisioned TPM NV
// index whose production byte object holds protected slot state.

private func hostedRecoveryBig(_ value: UInt64, _ width: Int) -> [UInt8] {
  (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64(width - 1 - $0))) }
}

private func hostedRecoverySized(_ bytes: [UInt8]) -> [UInt8] {
  hostedRecoveryBig(UInt64(bytes.count), 2) + bytes
}

private func hostedRecoveryTPMCommand(
  _ code: UInt32, handles: [UInt32] = [], passwords: [[UInt8]]? = nil,
  _ parameters: [UInt8] = []
) -> [UInt8] {
  var body = handles.flatMap { hostedRecoveryBig(UInt64($0), 4) }
  if let passwords {
    let area = passwords.flatMap {
      hostedRecoveryBig(0x4000_0009, 4) + [0, 0, 0] + hostedRecoverySized($0)
    }
    body += hostedRecoveryBig(UInt64(area.count), 4) + area
  }
  body += parameters
  return hostedRecoveryBig(passwords == nil ? 0x8001 : 0x8002, 2)
    + hostedRecoveryBig(UInt64(10 + body.count), 4) + hostedRecoveryBig(UInt64(code), 4) + body
}

private func hostedRecoveryDefineProtectedSlotCommand(authorization: [UInt8]) -> [UInt8] {
  let area = hostedRecoveryBig(UInt64(socProtectedSlotNVIndex), 4)
    + hostedRecoveryBig(0x000b, 2) + hostedRecoveryBig(0x6204_1004, 4)
    + hostedRecoverySized([]) + hostedRecoveryBig(16, 2)
  return hostedRecoveryTPMCommand(
    0x12a, handles: [0x4000_000c], passwords: [[]],
    hostedRecoverySized(authorization) + hostedRecoverySized(area))
}

private func hostedRecoveryTPMReplyCode(_ reply: [UInt8]?) -> UInt32? {
  guard let reply, reply.count >= 10 else { return nil }
  let declared = reply[2..<6].reduce(0) { $0 << 8 | Int($1) }
  guard declared == reply.count else { return nil }
  return reply[6..<10].reduce(0) { $0 << 8 | UInt32($1) }
}

/// One exclusive TPM FIFO transport and its pinned command storage.
private final class HostedRecoveryTPMTransport {
  typealias Port = TPMFIFO<HostedTPMWindow>

  let scratch: UnsafeMutableRawBufferPointer
  let port: UnsafeMutablePointer<Port>

  init?(tpm: HostedTPM) {
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    guard var first = TPMFIFO(
      registers: HostedTPMWindow(tpm), scratch: scratch, pollLimit: 4096)
    else {
      scratch.deallocate()
      return nil
    }
    self.scratch = scratch
    port = UnsafeMutablePointer<Port>.allocate(capacity: 1)
    port.initialize(to: first)
    // Startup is firmware's already-started answer on this machine. Sending
    // it here proves the transport before the NV provisioning commands.
    guard startSoCTPM(&first) else {
      port.deinitialize(count: 1)
      port.deallocate()
      scratch.deallocate()
      return nil
    }
    port.pointee = first
  }

  deinit {
    port.deinitialize(count: 1)
    port.deallocate()
    scratch.deallocate()
  }

  func command(_ bytes: [UInt8]) -> [UInt8]? {
    guard bytes.count <= scratch.count else { return nil }
    for index in bytes.indices { scratch[index] = bytes[index] }
    let count = port.pointee.submit(UInt64(bytes.count))
    guard count >= 10, count <= UInt64(scratch.count) else { return nil }
    return (0..<Int(count)).map { scratch[$0] }
  }
}

private typealias HostedRecoverySlotBytes = SoCProtectedSlotBytes<HostedRecoveryTPMTransport.Port>
private typealias HostedRecoveryEncodedSlots = EncodedProtectedSlotStore<HostedRecoverySlotBytes>

/// Protected slot state through the production TPM byte-object reader and
/// writer, with write attempts counted for refusal-before-write evidence.
private struct HostedRecoveryProtectedSlots: ProtectedSlotStore {
  var inner: HostedRecoveryEncodedSlots
  var writes = 0

  mutating func read() -> ProtectedSlotConfiguration? { inner.read() }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    writes &+= 1
    return inner.write(configuration)
  }
}

/// Sector media in memory with a write cache: a write is lost at a power cut
/// unless a flush completed after it. This is the media boundary TRFS and the
/// update path use; the failure behavior under test remains theirs.
private final class HostedRecoveryRamDisk: TrfsMedia, SectorMedia {
  let blocks: UInt64
  var stable: [UInt8]
  var live: [UInt8]
  var operationsBeforeCut: Int?
  var dead = false
  var torn: (sector: Int, bytes: [UInt8])?
  var writes = 0

  init(_ image: [UInt8]) {
    precondition(image.count % 4096 == 0)
    blocks = UInt64(image.count / 4096)
    stable = image
    live = image
  }

  convenience init(blocks: Int) {
    self.init([UInt8](repeating: 0, count: blocks * 4096))
  }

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

  func read(_ block: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard !dead, block < blocks, output.count == 4096 else { return false }
    let start = Int(block) * 4096
    live[start..<(start + 4096)].withUnsafeBytes { output.copyMemory(from: $0) }
    return true
  }

  func write(_ block: UInt64, from input: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, input.count == 4096 else { return false }
    let start = Int(block) * 4096
    guard proceed() else {
      if torn == nil, operationsBeforeCut != nil {
        torn = (start, Array(input.prefix(512)))
      }
      return false
    }
    for index in 0..<4096 { live[start + index] = input[index] }
    writes += 1
    return true
  }

  func flush() -> Bool {
    guard proceed() else { return false }
    stable = live
    return true
  }

  /// What the media holds when power returns. Without a surviving cache only
  /// flushed writes exist, with the interrupted write's first 512 bytes on
  /// its sector when `tear`.
  func afterPowerCut(cacheSurvived: Bool, tear: Bool) -> HostedRecoveryRamDisk {
    var image = cacheSurvived ? live : stable
    if tear, let torn {
      for index in torn.bytes.indices { image[torn.sector + index] = torn.bytes[index] }
    }
    return HostedRecoveryRamDisk(image)
  }
}

private func hostedRecoveryDigest(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func hostedRecoveryDigestBytes(_ digest: Digest256) -> [UInt8] {
  (0..<32).map { digest.byte($0) }
}

private func hostedRecoveryDigest256(_ digest: TrfsDigest) -> Digest256 {
  var raw = [UInt8](repeating: 0, count: 32)
  let ok = raw.withUnsafeMutableBytes { digest.encode(into: $0) }
  precondition(ok)
  return raw.withUnsafeBytes { Digest256($0, at: 0) }
}

private func hostedRecoveryTrfsDigest(_ digest: Digest256) -> TrfsDigest {
  hostedRecoveryDigestBytes(digest).withUnsafeBytes { TrfsDigest($0)! }
}

@discardableResult
private func hostedRecoveryWithVolume(
  _ disk: HostedRecoveryRamDisk,
  _ body: (inout TrfsVolume<HostedRecoveryRamDisk>) -> Void = { _ in }
) -> Digest256 {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  defer { scratch.deallocate() }
  var volume = TrfsVolume(media: disk, scratch: scratch)!
  if !volume.mount() { precondition(volume.formatBlank()) }
  body(&volume)
  return volume.snapshot.map { hostedRecoveryDigest256($0.digest) } ?? .zero
}

private func hostedRecoveryPutFile(
  _ volume: inout TrfsVolume<HostedRecoveryRamDisk>, _ parent: UInt64,
  _ name: String, _ content: [UInt8]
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

private func hostedRecoveryReadFile(
  _ volume: borrowing TrfsVolume<HostedRecoveryRamDisk>, _ path: [String]
) -> [UInt8]? {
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
    let valid = page.withUnsafeMutableBytes {
      volume.readPage(node, index: index, in: root, into: $0)
    }
    guard let valid, valid > 0 else { return nil }
    content += page[0..<valid]
    index += 1
  }
  return content
}

private struct HostedRecoveryImageContent: Equatable {
  var initProgram: [UInt8]?
  var kept: [UInt8]?
  var old: [UInt8]?
  var empty: [UInt8]?
}

private func hostedRecoveryContent(
  _ volume: borrowing TrfsVolume<HostedRecoveryRamDisk>
) -> HostedRecoveryImageContent {
  HostedRecoveryImageContent(
    initProgram: hostedRecoveryReadFile(volume, ["bin", "init"]),
    kept: hostedRecoveryReadFile(volume, ["lib", "kept.so"]),
    old: hostedRecoveryReadFile(volume, ["lib", "old.so"]),
    empty: hostedRecoveryReadFile(volume, ["share", "empty"]))
}

/// Mount `disk` as a system image pinned to `root`, the way the kernel does.
private func hostedRecoveryWithSystemMount<R>(
  _ disk: HostedRecoveryRamDisk, root: Digest256,
  _ body: (borrowing TrfsVolume<HostedRecoveryRamDisk>) -> R
) -> R? {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  defer { scratch.deallocate() }
  var volume = TrfsVolume(media: disk, scratch: scratch)!
  var measured: TrfsDigest?
  guard
    volume.mountSystem(
      expected: hostedRecoveryTrfsDigest(root),
      measure: {
        measured = $0
        return true
      }), measured.map(hostedRecoveryDigest256) == root
  else { return nil }
  return body(volume)
}

private let hostedRecoveryInitOfBase = (0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
private let hostedRecoveryInitOfTarget = (0..<9000).map {
  UInt8(truncatingIfNeeded: $0 &* 13 &+ 1)
}

private func hostedRecoveryPopulateBase(_ volume: inout TrfsVolume<HostedRecoveryRamDisk>) {
  let bin = volume.create(1, name: Array("bin".utf8), kind: .directory)!
  hostedRecoveryPutFile(&volume, bin, "init", hostedRecoveryInitOfBase)
  let lib = volume.create(1, name: Array("lib".utf8), kind: .directory)!
  hostedRecoveryPutFile(&volume, lib, "old.so", [9])
  hostedRecoveryPutFile(&volume, lib, "kept.so", [1, 2, 3])
  let etc = volume.create(1, name: Array("etc".utf8), kind: .directory)!
  precondition(volume.createSymlink(etc, name: Array("zone".utf8), target: Array("UTC".utf8)) != nil)
}

private func hostedRecoveryPopulateTarget(_ volume: inout TrfsVolume<HostedRecoveryRamDisk>) {
  guard
    case .directory(let bin) = volume.lookup(1, name: Array("bin".utf8), in: volume.snapshot!),
    case .directory(let lib) = volume.lookup(1, name: Array("lib".utf8), in: volume.snapshot!)
  else { preconditionFailure() }
  hostedRecoveryPutFile(&volume, bin, "init", hostedRecoveryInitOfTarget)
  precondition(volume.unlinkFile(lib, name: Array("old.so".utf8)))
  let share = volume.create(1, name: Array("share".utf8), kind: .directory)!
  hostedRecoveryPutFile(&volume, share, "empty", [])
}

private func hostedRecoveryPackDelta(
  base: HostedRecoveryRamDisk, target: HostedRecoveryRamDisk
) -> [UInt8]? {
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

private let hostedRecoverySystemVolumeBlocks = 160

/// The exact-authentication conformance key chain. Manifest signatures and
/// boot-set signatures are digest-bound and tamper-evident; platform key
/// enrollment itself is boot-policy evidence in the security cases.
private struct HostedRecoveryAuthority: TrainAuthority {
  var claims: BootSetClaims
  var floor: UInt64 = 5

  static func signManifest(_ manifest: [UInt8]) -> [UInt8] {
    hostedRecoveryDigestBytes(hostedRecoveryDigest(manifest + [0x4b]))
  }

  static func signBootSet(_ archive: [UInt8]) -> [UInt8] {
    hostedRecoveryDigestBytes(hostedRecoveryDigest(archive + [0x53]))
  }

  static func bootSet(
    securityVersion: UInt64, systemRoot: Digest256, slot: BootSlot, body: [UInt8]
  ) -> [UInt8] {
    var result = (0..<8).map { UInt8(truncatingIfNeeded: securityVersion >> ($0 * 8)) }
    result += hostedRecoveryDigestBytes(systemRoot) + [slot.rawValue]
    result += [UInt8](repeating: 0, count: 8) + [0]
    result += body
    return result
  }

  func manifestAuthentic(
    _ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> Bool {
    Array(signature) == Self.signManifest(Array(manifest))
  }

  func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims? {
    let archive = Array(bootSet.archive)
    guard archive.count >= 50,
      Array(bootSet.signature) == Self.signBootSet(archive),
      BootSlot(rawValue: archive[40]) == claims.slot
    else { return nil }
    var version: UInt64 = 0
    for index in 0..<8 { version |= UInt64(archive[index]) << (UInt64(index) * 8) }
    let root = archive.withUnsafeBytes { Digest256($0, at: 8) }
    guard version == claims.securityVersion, root == claims.systemRoot else { return nil }
    return claims
  }

  func securityFloor() -> UInt64 { floor }
}

private struct HostedRecoveryDrivers: RequiredDriverInventory {
  var requiredDriverCount: Int { 0 }
  func requiredDriver(at index: Int) -> RequiredDriver {
    preconditionFailure("the hosted recovery inventory is empty")
  }
}

private struct HostedRecoveryBootSets: BootSetStore {
  var stored: [UInt8: [UInt8]] = [:]
  var signatures: [UInt8: [UInt8]] = [:]
  var corruptOnWrite = false

  mutating func write(_ bootSet: BootSetObjects, slot: BootSlot) -> Bool {
    var archive = Array(bootSet.archive)
    if corruptOnWrite { archive[archive.count / 2] ^= 0x10 }
    stored[slot.rawValue] = archive
    signatures[slot.rawValue] = Array(bootSet.signature)
    return true
  }

  mutating func read(slot: BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool {
    guard let archive = stored[slot.rawValue], let signature = signatures[slot.rawValue] else {
      return false
    }
    return archive.withUnsafeBytes { archiveBytes in
      signature.withUnsafeBytes { signatureBytes in
        body(BootSetObjects(archive: archiveBytes, signature: signatureBytes))
      }
    }
  }
}

private struct HostedRecoveryFixture {
  var manifest: [UInt8]
  var signature: [UInt8]
  var bootSet: [UInt8]
  var bootSetSignature: [UInt8]
  var delta: [UInt8]
  var baseImage: [UInt8]
  var targetImage: [UInt8]
  var baseRoot: Digest256
  var targetRoot: Digest256
  var decoded: TrainManifest

  mutating func remanifest(_ change: (inout TrainManifest) -> Void) {
    change(&decoded)
    manifest = [UInt8](repeating: 0, count: trainManifestBytes)
    let ok = manifest.withUnsafeMutableBytes { decoded.encode(into: $0) }
    precondition(ok)
    signature = HostedRecoveryAuthority.signManifest(manifest)
  }

  mutating func resignBootSet(slot: BootSlot) {
    bootSet = HostedRecoveryAuthority.bootSet(
      securityVersion: decoded.securityVersion, systemRoot: targetRoot, slot: slot,
      body: (0..<999).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    bootSetSignature = HostedRecoveryAuthority.signBootSet(bootSet)
    let bootDigest = hostedRecoveryDigest(bootSet)
    let bootSize = UInt64(bootSet.count)
    let signatureDigest = hostedRecoveryDigest(bootSetSignature)
    let signatureSize = UInt64(bootSetSignature.count)
    remanifest {
      $0.slot = slot
      $0.bootSetDigest = bootDigest
      $0.bootSetSize = bootSize
      $0.bootSetSignatureDigest = signatureDigest
      $0.bootSetSignatureSize = signatureSize
    }
  }

  var authority: HostedRecoveryAuthority {
    HostedRecoveryAuthority(
      claims: BootSetClaims(
        securityVersion: decoded.securityVersion, systemRoot: targetRoot, slot: decoded.slot),
      floor: 5)
  }
}

private func hostedRecoveryWindow() -> TrainWindow? {
  guard let oldTrain = TarwinTrainVersion(year: 26, month: 11, week: 1),
    let newTrain = TarwinTrainVersion(year: 26, month: 11, week: 2)
  else { return nil }
  let trains = [oldTrain, newTrain]
  return trains.withUnsafeBufferPointer { TrainWindow(history: $0) }
}

/// A train recovery carries for `slot`: its whole system image as a delta
/// from a formatted, empty volume.
private func makeHostedRecoveryWholeFixture(
  slot: BootSlot,
  populate: (inout TrfsVolume<HostedRecoveryRamDisk>) -> Void = {
    hostedRecoveryPopulateBase(&$0)
    hostedRecoveryPopulateTarget(&$0)
  }
) -> HostedRecoveryFixture? {
  guard let window = hostedRecoveryWindow() else { return nil }
  let blank = HostedRecoveryRamDisk(blocks: hostedRecoverySystemVolumeBlocks)
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  defer { scratch.deallocate() }
  guard var volumes = TrfsSlotVolumes(
    a: blank, b: HostedRecoveryRamDisk(blocks: 4), scratch: scratch), volumes.format(slot: .a)
  else { return nil }
  let whole = HostedRecoveryRamDisk(blank.live)
  let root = hostedRecoveryWithVolume(whole, populate)
  guard !root.isZero, let image = hostedRecoveryPackDelta(base: blank, target: whole) else {
    return nil
  }
  let bootSet = HostedRecoveryAuthority.bootSet(
    securityVersion: 7, systemRoot: root, slot: slot,
    body: (0..<999).map { UInt8(truncatingIfNeeded: $0 &* 31) })
  let bootSetSignature = HostedRecoveryAuthority.signBootSet(bootSet)
  guard
    var decoded = TrainManifest(
      window: window, slot: slot, kernelChanged: false, firmwareChanged: false,
      tarbootChanged: false, securityVersion: 7,
      bootSetSize: UInt64(bootSet.count), bootSetDigest: hostedRecoveryDigest(bootSet),
      bootSetSignatureSize: UInt64(bootSetSignature.count),
      bootSetSignatureDigest: hostedRecoveryDigest(bootSetSignature),
      kernelDigest: hostedRecoveryDigest(Array("recovery kernel".utf8)),
      systemCallTable: hostedRecoveryDigest(Array("recovery system call table".utf8)),
      baseRoot: .zero, targetRoot: root, deltaSize: UInt64(image.count),
      deltaDigest: hostedRecoveryDigest(image))
  else { return nil }
  var fixture = HostedRecoveryFixture(
    manifest: [], signature: [], bootSet: bootSet, bootSetSignature: bootSetSignature,
    delta: image, baseImage: blank.live, targetImage: whole.live, baseRoot: .zero,
    targetRoot: root, decoded: decoded)
  fixture.remanifest { _ in }
  return fixture
}

/// The same train as an ordinary update carries it: a delta from the running
/// system rather than a whole image, which recovery must refuse.
private func makeHostedRecoveryUpdateFixture() -> HostedRecoveryFixture? {
  guard let window = hostedRecoveryWindow() else { return nil }
  let baseDisk = HostedRecoveryRamDisk(blocks: hostedRecoverySystemVolumeBlocks)
  let base = hostedRecoveryWithVolume(baseDisk, hostedRecoveryPopulateBase)
  let targetDisk = HostedRecoveryRamDisk(baseDisk.live)
  let target = hostedRecoveryWithVolume(targetDisk, hostedRecoveryPopulateTarget)
  guard !base.isZero, !target.isZero,
    let delta = hostedRecoveryPackDelta(base: baseDisk, target: targetDisk)
  else { return nil }
  let bootSet = HostedRecoveryAuthority.bootSet(
    securityVersion: 7, systemRoot: target, slot: .b,
    body: (0..<999).map { UInt8(truncatingIfNeeded: $0 &* 31) })
  let bootSetSignature = HostedRecoveryAuthority.signBootSet(bootSet)
  guard
    let decoded = TrainManifest(
      window: window, slot: .b, kernelChanged: false, firmwareChanged: false,
      tarbootChanged: false, securityVersion: 7,
      bootSetSize: UInt64(bootSet.count), bootSetDigest: hostedRecoveryDigest(bootSet),
      bootSetSignatureSize: UInt64(bootSetSignature.count),
      bootSetSignatureDigest: hostedRecoveryDigest(bootSetSignature),
      kernelDigest: hostedRecoveryDigest(Array("recovery kernel".utf8)),
      systemCallTable: hostedRecoveryDigest(Array("recovery system call table".utf8)),
      baseRoot: base, targetRoot: target, deltaSize: UInt64(delta.count),
      deltaDigest: hostedRecoveryDigest(delta))
  else { return nil }
  var fixture = HostedRecoveryFixture(
    manifest: [], signature: [], bootSet: bootSet, bootSetSignature: bootSetSignature,
    delta: delta, baseImage: baseDisk.live, targetImage: targetDisk.live, baseRoot: base,
    targetRoot: target, decoded: decoded)
  fixture.remanifest { _ in }
  return fixture
}

private func hostedRecoveryBootedFromA() -> ProtectedSlotConfiguration {
  ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 3, confirmed: true),
    b: SlotState(tries: 0, confirmed: false), recoveryRequested: false)
}

private func hostedRecoveryBothSlotsDead() -> ProtectedSlotConfiguration {
  ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 0, confirmed: false),
    b: SlotState(tries: 0, confirmed: false), recoveryRequested: false)
}

/// One recovery machine's slot volumes, boot-set objects and protected slot
/// object. The TPM object is external persistent state; slot writes through
/// the production store are what recovery itself performs.
private final class HostedRecoveryWorld {
  var authority: HostedRecoveryAuthority
  var drivers = HostedRecoveryDrivers()
  var diskA: HostedRecoveryRamDisk
  var diskB: HostedRecoveryRamDisk
  var bootSets = HostedRecoveryBootSets()
  var slots: HostedRecoveryProtectedSlots
  let baseImage: [UInt8]
  private let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)

  init?(
    slotBytes: HostedRecoverySlotBytes, fixture: HostedRecoveryFixture,
    configuration: ProtectedSlotConfiguration = hostedRecoveryBootedFromA()
  ) {
    authority = fixture.authority
    baseImage = fixture.baseImage
    diskA = HostedRecoveryRamDisk(fixture.baseImage)
    diskB = HostedRecoveryRamDisk(fixture.baseImage)
    slots = HostedRecoveryProtectedSlots(
      inner: EncodedProtectedSlotStore(backend: slotBytes))
    guard slots.write(configuration) else { return nil }
    slots.writes = 0
  }

  deinit { scratch.deallocate() }

  var volumes: TrfsSlotVolumes<HostedRecoveryRamDisk> {
    TrfsSlotVolumes(a: diskA, b: diskB, scratch: scratch)!
  }

  var configuration: ProtectedSlotConfiguration? {
    var copy = slots
    return copy.read()
  }

  /// What tarboot would select from the state now, without spending a try.
  /// Countdown and fallback selection themselves are `boot.ab-fallback`'s
  /// case; recovery uses this as a control observer while the writes under
  /// test remain the production arming path's.
  func nextBoot() -> ProtectedBootSelection {
    guard let configuration else { return .recovery }
    if configuration.recoveryRequested { return .recovery }
    let selection = chooseSlot(
      configuration.active, a: configuration.a, b: configuration.b, recover: false)
    guard let slot = BootSlot(rawValue: selection.slot) else { return .recovery }
    return .slot(slot)
  }

  func reinstall(
    _ fixture: HostedRecoveryFixture, slot: BootSlot, bootedSlot: UInt8 = 2
  ) -> SlotReinstallResult {
    var snapshots = volumes
    return fixture.manifest.withUnsafeBytes { manifest in
      fixture.signature.withUnsafeBytes { signature in
        fixture.bootSet.withUnsafeBytes { archive in
          fixture.bootSetSignature.withUnsafeBytes { bootSetSignature in
            fixture.delta.withUnsafeBytes { image in
              reinstallSlot(
                slot: slot, bootedSlot: bootedSlot, manifest: manifest,
                signature: signature,
                bootSet: BootSetObjects(archive: archive, signature: bootSetSignature),
                image: image, authority: authority, drivers: drivers,
                snapshots: &snapshots, bootSets: &bootSets, slots: &slots)
            }
          }
        }
      }
    }
  }

  func repair(
    _ fixture: HostedRecoveryFixture, slot: BootSlot, bootedSlot: UInt8 = 2
  ) -> SlotRepairResult {
    var snapshots = volumes
    return fixture.manifest.withUnsafeBytes { manifest in
      fixture.signature.withUnsafeBytes { signature in
        fixture.bootSet.withUnsafeBytes { archive in
          fixture.bootSetSignature.withUnsafeBytes { bootSetSignature in
            fixture.delta.withUnsafeBytes { image in
              repairSlot(
                slot: slot, bootedSlot: bootedSlot, manifest: manifest,
                signature: signature,
                bootSet: BootSetObjects(archive: archive, signature: bootSetSignature),
                image: image, authority: authority, drivers: drivers,
                snapshots: &snapshots, bootSets: &bootSets, slots: &slots)
            }
          }
        }
      }
    }
  }

  func holdsSystem(_ fixture: HostedRecoveryFixture, _ slot: BootSlot) -> Bool {
    let target = HostedRecoveryImageContent(
      initProgram: hostedRecoveryInitOfTarget, kept: [1, 2, 3], old: nil, empty: [])
    return hostedRecoveryWithSystemMount(
      slot == .a ? diskA : diskB, root: fixture.targetRoot, hostedRecoveryContent) == target
  }

  var untouched: Bool {
    diskA.live == baseImage && diskB.live == baseImage && bootSets.stored.isEmpty
      && slots.writes == 0
  }
}

private struct HostedRecoveryChecks {
  private(set) var failures: [String] = []
  var failureCount: Int { failures.count }

  mutating func expect(_ condition: Bool, _ failure: String) {
    if !condition { failures.append(failure) }
  }
}

private func hostedRecoveryEvidence(
  _ behavior: String, failuresBefore: Int, checks: HostedRecoveryChecks,
  rows: inout [String], failures: inout [String]
) {
  let passed = checks.failureCount == failuresBefore
  rows.append("boot-recovery\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
  if !passed { failures.append(behavior) }
}

/// Both dead slots are reinstalled in turn. Each becomes the next boot only
/// after its measured system image and exact boot-set objects are durable.
private func hostedRecoveryReinstallsBothSlots(
  slotBytes: HostedRecoverySlotBytes, checks: inout HostedRecoveryChecks
) {
  guard let forA = makeHostedRecoveryWholeFixture(slot: .a),
    let forB = makeHostedRecoveryWholeFixture(slot: .b),
    let world = HostedRecoveryWorld(
      slotBytes: slotBytes, fixture: forA, configuration: hostedRecoveryBothSlotsDead())
  else {
    checks.expect(false, "the recovery fixtures or world could not be constructed")
    return
  }
  world.diskA = HostedRecoveryRamDisk(
    (0..<(hostedRecoverySystemVolumeBlocks * 4096)).map {
      UInt8(truncatingIfNeeded: $0 &* 131 &+ 1)
    })
  world.diskB = HostedRecoveryRamDisk(
    (0..<(hostedRecoverySystemVolumeBlocks * 4096)).map {
      UInt8(truncatingIfNeeded: $0 &* 131 &+ 2)
    })

  checks.expect(world.nextBoot() == .recovery, "a device with two dead slots boots recovery")
  checks.expect(
    world.reinstall(forB, slot: .b) == .reinstalled(slot: .b),
    "recovery reinstalls slot B")
  checks.expect(world.nextBoot() == .slot(.b), "the reinstalled slot B boots next")
  checks.expect(
    world.reinstall(forA, slot: .a) == .reinstalled(slot: .a),
    "recovery reinstalls slot A")
  checks.expect(world.nextBoot() == .slot(.a), "the reinstalled slot A boots next")
  checks.expect(
    world.holdsSystem(forA, .a) && world.holdsSystem(forB, .b),
    "both reinstalled volumes mount their signed system roots")
  checks.expect(
    world.bootSets.stored[0] == forA.bootSet && world.bootSets.stored[1] == forB.bootSet
      && world.bootSets.signatures[0] == forA.bootSetSignature
      && world.bootSets.signatures[1] == forB.bootSetSignature,
    "both slots read back their exact boot-set archives and signatures")
  checks.expect(
    world.configuration?.b == SlotState(tries: 3, confirmed: false),
    "the first reinstalled slot remains the armed fallback with a full set of tries")
}

/// Every refusal that must precede destructive work does so: a kernel that
/// did not start from recovery, a train refused as an update and an update
/// delta that is not a whole image leave volume, boot set and slot state
/// untouched.
private func hostedRecoveryRefusalsWriteNothing(
  slotBytes: HostedRecoverySlotBytes, checks: inout HostedRecoveryChecks
) {
  guard let fixture = makeHostedRecoveryWholeFixture(slot: .b),
    let world = HostedRecoveryWorld(slotBytes: slotBytes, fixture: fixture)
  else {
    checks.expect(false, "the refusal fixture or world could not be constructed")
    return
  }

  for booted: UInt8 in [0, 1, 3, 255] {
    checks.expect(
      world.reinstall(fixture, slot: .b, bootedSlot: booted) == .refused(.notRecovery),
      "only a kernel started from the recovery boot set reinstalls")
  }
  checks.expect(world.untouched, "non-recovery refusal writes nothing")

  var forged = fixture
  forged.signature[3] ^= 1
  checks.expect(
    world.reinstall(forged, slot: .b) == .refused(.train(.manifestSignature)),
    "a forged manifest signature is refused")
  checks.expect(world.untouched, "manifest-signature refusal writes nothing")

  checks.expect(
    world.reinstall(fixture, slot: .a) == .refused(.train(.wrongSlot)),
    "a train published for another slot is refused")
  checks.expect(world.untouched, "wrong-slot refusal writes nothing")

  world.authority.floor = fixture.decoded.securityVersion + 1
  checks.expect(
    world.reinstall(fixture, slot: .b) == .refused(.train(.bootSetRollback)),
    "recovery does not downgrade below the anti-rollback floor")
  checks.expect(world.untouched, "rollback refusal writes nothing")
  world.authority.floor = 5

  var damaged = fixture
  damaged.delta[damaged.delta.count / 2] ^= 0x40
  checks.expect(
    world.reinstall(damaged, slot: .b) == .refused(.train(.deltaCorrupt)),
    "a damaged image is refused before it is interpreted")
  checks.expect(world.untouched, "damaged-image refusal writes nothing")

  guard let update = makeHostedRecoveryUpdateFixture() else {
    checks.expect(false, "the ordinary-update fixture could not be constructed")
    return
  }
  checks.expect(
    world.reinstall(update, slot: .b) == .refused(.notAWholeImage),
    "recovery refuses an update delta because it is not a whole image")
  checks.expect(world.untouched, "not-a-whole-image refusal writes nothing")
}

/// A power cut at every write, flush or publication point leaves the target
/// slot out of the boot order. When power returns, repeating the same
/// production reinstallation completes from stable, cache-surviving or torn
/// media and publishes exactly the small program the train signed for.
private func hostedRecoveryPowerCutsNeverBootHalfWritten(
  slotBytes: HostedRecoverySlotBytes, checks: inout HostedRecoveryChecks
) {
  guard let fixture = makeHostedRecoveryWholeFixture(slot: .b, populate: { volume in
    let bin = volume.create(1, name: Array("bin".utf8), kind: .directory)!
    hostedRecoveryPutFile(&volume, bin, "init", [1, 2, 3, 4])
  }) else {
    checks.expect(false, "the small power-cut fixture could not be constructed")
    return
  }

  var cut = 0
  var completed = false
  var cutsChecked = 0
  while !completed, cut < 512 {
    var cutCompleted = false
    for cacheSurvived in [false, true] {
      for tear in [false, true] {
        guard let world = HostedRecoveryWorld(slotBytes: slotBytes, fixture: fixture) else {
          checks.expect(false, "a power-cut world could not be constructed")
          return
        }
        world.diskB.operationsBeforeCut = cut
        let first = world.reinstall(fixture, slot: .b)
        if case .reinstalled = first {
          completed = true
          cutCompleted = true
          continue
        }
        cutsChecked += 1
        checks.expect(
          world.bootSets.stored.isEmpty,
          "an interrupted reinstallation writes no boot set")
        checks.expect(
          world.nextBoot() == .slot(.a),
          "an interrupted reinstallation never leaves the half-written slot bootable")
        checks.expect(
          world.configuration?.a == SlotState(tries: 3, confirmed: true),
          "the confirmed fallback slot is preserved across the interruption")
        world.diskB = world.diskB.afterPowerCut(cacheSurvived: cacheSurvived, tear: tear)
        checks.expect(
          world.reinstall(fixture, slot: .b) == .reinstalled(slot: .b),
          "repeating the reinstallation after power returns completes it")
        let program = hostedRecoveryWithSystemMount(world.diskB, root: fixture.targetRoot) {
          hostedRecoveryReadFile($0, ["bin", "init"])
        }
        checks.expect(
          program == [1, 2, 3, 4],
          "the recovered volume mounts the signed root and serves the exact program")
        checks.expect(
          world.nextBoot() == .slot(.b),
          "the completed slot is the one recovery arms")
      }
    }
    if cutCompleted { break }
    cut += 1
  }
  checks.expect(completed, "the power-cut scan reached a complete reinstallation")
  checks.expect(cutsChecked > 4, "the scan covered real write, flush and publication cut points")
}

/// Repair is the comparison form of recovery: an intact train is only armed,
/// a damaged system volume is formatted and rewritten whole, and a damaged
/// boot set alone is replaced without touching the intact volume.
private func hostedRecoveryRepairWritesOnlyDamage(
  slotBytes: HostedRecoverySlotBytes, checks: inout HostedRecoveryChecks
) {
  guard let fixture = makeHostedRecoveryWholeFixture(slot: .b) else {
    checks.expect(false, "the repair fixture could not be constructed")
    return
  }

  func repairedWorld() -> HostedRecoveryWorld? {
    guard let world = HostedRecoveryWorld(slotBytes: slotBytes, fixture: fixture),
      world.reinstall(fixture, slot: .b) == .reinstalled(slot: .b)
    else { return nil }
    var withdrawn = world.configuration
    withdrawn?.active = 0
    withdrawn?.b = SlotState(tries: 0, confirmed: false)
    if let withdrawn {
      _ = world.slots.write(withdrawn)
      world.slots.writes = 0
    }
    return world
  }

  guard let intact = repairedWorld() else {
    checks.expect(false, "an intact repair world could not be constructed")
    return
  }
  checks.expect(
    intact.repair(fixture, slot: .b)
      == .repaired(slot: .b, rewrote: SlotRepairWork()),
    "an intact slot is armed by comparison alone")
  checks.expect(
    intact.holdsSystem(fixture, .b) && intact.nextBoot() == .slot(.b),
    "the intact repaired slot mounts and boots")

  guard let damagedSystem = repairedWorld() else {
    checks.expect(false, "a damaged-system repair world could not be constructed")
    return
  }
  damagedSystem.diskB.live[9 * 4096 + 17] ^= 1
  damagedSystem.diskB.stable = damagedSystem.diskB.live
  var expectedWork = SlotRepairWork()
  expectedWork.systemImage = true
  checks.expect(
    damagedSystem.repair(fixture, slot: .b) == .repaired(slot: .b, rewrote: expectedWork),
    "a damaged system volume is rewritten whole")
  checks.expect(
    damagedSystem.holdsSystem(fixture, .b),
    "the rewritten volume again mounts the signed system")

  guard let damagedBootSet = repairedWorld() else {
    checks.expect(false, "a damaged-boot-set repair world could not be constructed")
    return
  }
  if var storedBootSet = damagedBootSet.bootSets.stored[1] {
    storedBootSet[100] ^= 0x20
    damagedBootSet.bootSets.stored[1] = storedBootSet
  }
  expectedWork = SlotRepairWork()
  expectedWork.bootSet = true
  checks.expect(
    damagedBootSet.repair(fixture, slot: .b) == .repaired(slot: .b, rewrote: expectedWork),
    "a damaged boot set alone is rewritten")
  checks.expect(
    damagedBootSet.bootSets.stored[1] == fixture.bootSet
      && damagedBootSet.bootSets.signatures[1] == fixture.bootSetSignature,
    "the exact boot-set objects are restored")
}

private func runHostedBootRecovery(
  context: HostedCaseContext
) -> (outcome: HostedCaseOutcome?, failure: String?) {
  guard let execution = context.onCPU(0, { () -> (rows: [String], failures: [String], provisioned: Bool) in
    var checks = HostedRecoveryChecks()
    var rows: [String] = []
    var failedBehaviors: [String] = []
    guard let transport = HostedRecoveryTPMTransport(tpm: context.machine.resetDomain.rootOfTrust),
      hostedRecoveryTPMReplyCode(
        transport.command(hostedRecoveryDefineProtectedSlotCommand(authorization: []))) == 0,
      let slotBytes = HostedRecoverySlotBytes(
        port: transport.port, authorization: UnsafeRawBufferPointer(start: nil, count: 0))
    else {
      return (rows, failedBehaviors, false)
    }

    var before = checks.failureCount
    hostedRecoveryReinstallsBothSlots(slotBytes: slotBytes, checks: &checks)
    hostedRecoveryEvidence(
      "reinstall-both-slots", failuresBefore: before, checks: checks,
      rows: &rows, failures: &failedBehaviors)

    before = checks.failureCount
    hostedRecoveryRefusalsWriteNothing(slotBytes: slotBytes, checks: &checks)
    hostedRecoveryEvidence(
      "refusals-write-nothing", failuresBefore: before, checks: checks,
      rows: &rows, failures: &failedBehaviors)

    before = checks.failureCount
    hostedRecoveryPowerCutsNeverBootHalfWritten(slotBytes: slotBytes, checks: &checks)
    hostedRecoveryEvidence(
      "power-cut-reinstall-atomicity", failuresBefore: before, checks: checks,
      rows: &rows, failures: &failedBehaviors)

    before = checks.failureCount
    hostedRecoveryRepairWritesOnlyDamage(slotBytes: slotBytes, checks: &checks)
    hostedRecoveryEvidence(
      "repair-writes-only-damage", failuresBefore: before, checks: checks,
      rows: &rows, failures: &failedBehaviors)

    let passed = failedBehaviors.isEmpty
    rows.append(
      "boot-update-behavior\trecovery\t\(passed ? "completed-passed" : "completed-failed")")
    return (rows, failedBehaviors, true)
  }) else {
    return (nil, "the hosted machine refused CPU entry for the recovery case")
  }
  guard execution.provisioned else {
    return (nil, "the hosted TPM refused the protected-slot index or its production transport")
  }
  let passed = execution.failures.isEmpty
  return (HostedCaseOutcome(
    status: passed ? .pass : .fail,
    summary: passed
      ? "recovery reinstalled and repaired both slots without a bootable half-written state"
      : execution.failures.joined(separator: ","),
    rows: execution.rows), nil)
}

/// The acceptance-keyed hosted recovery case. The slot object is the same
/// production TPM NV byte object tarboot uses, while TRFS media supplies the
/// power-cut and torn-write evidence recovery is specified to survive.
func makeBootRecoveryCase() -> HostedCase {
  HostedCase(
    key: "boot.recovery", suite: HostedSuiteName.bootUpdate,
    title: "recovery reinstallation and repair of both slots with power-cut atomicity",
    cpuCount: 1
  ) { context in
    let result = runHostedBootRecovery(context: context)
    if let failure = result.failure { return .notVerified(failure) }
    guard var outcome = result.outcome else {
      return .notVerified("the recovery case produced no outcome")
    }
    if context.machine.frameFaultCount != 0 {
      outcome = HostedCaseOutcome(
        status: .fail,
        summary: "machine-frame-faults:\(context.machine.frameFaultCount)",
        rows: outcome.rows)
    }
    return outcome
  }
}
