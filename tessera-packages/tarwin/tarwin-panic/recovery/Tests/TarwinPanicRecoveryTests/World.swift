import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate

typealias Slot = TarwinBoot.BootSlot

/// A device as the recovery kernel finds it: the two slots' volumes, their
/// boot sets, protected slot state and the secure element's boot-set verifier.
final class RecoveryWorld {
  let world: InstallWorld
  let forA = makeWholeImageFixture(slot: .a)
  let forB = makeWholeImageFixture(slot: .b)
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let work: UnsafeMutableBufferPointer<UInt64>

  /// Both slots hold the train's system and its boot set; slot state is
  /// spent, which is why the device is in recovery.
  init(workWords: Int = 256) {
    work = .allocate(capacity: workWords)
    world = InstallWorld(forA)
    world.diskA = RamDisk(forA.targetImage)
    world.diskB = RamDisk(forB.targetImage)
    store(forA, .a)
    store(forB, .b)
    world.slots = ModelSlots(
      configuration: ProtectedSlotConfiguration(
        active: 0, a: SlotState(tries: 0, confirmed: false),
        b: SlotState(tries: 0, confirmed: false), recoveryRequested: false))
  }

  deinit {
    scratch.deallocate()
    page.deallocate()
    work.deallocate()
  }

  func store(_ fixture: TrainFixture, _ slot: Slot) {
    world.bootSets.stored[slot.rawValue] = fixture.bootSet
    world.bootSets.signatures[slot.rawValue] = fixture.bootSetSignature
  }

  func disk(_ slot: Slot) -> RamDisk { slot == .a ? world.diskA : world.diskB }

  func scrub(_ slot: Slot, root: Digest256? = nil) -> SystemScrub {
    scrubSystemSnapshot(
      media: disk(slot), root: root ?? (slot == .a ? forA : forB).targetRoot, scratch: scratch,
      page: page, work: work)
  }

  func repair(_ session: borrowing RecoverySession, _ slot: Slot) -> SlotRecoveryResult {
    var images = TrfsSlotImages(
      a: world.diskA, b: world.diskB, scratch: scratch, page: page, work: work)!
    return repairSlot(
      session: session, slot: slot, authority: world.authority, images: &images,
      bootSets: &world.bootSets, slots: &world.slots)
  }

  func reinstall(
    _ session: inout RecoverySession, _ slot: Slot, with train: TrainFixture? = nil
  ) -> SlotRecoveryResult {
    let fixture = train ?? (slot == .a ? forA : forB)
    var snapshots = world.volumes
    return fixture.manifest.withUnsafeBytes { manifest in
      fixture.signature.withUnsafeBytes { signature in
        fixture.bootSet.withUnsafeBytes { archive in
          fixture.bootSetSignature.withUnsafeBytes { bootSetSignature in
            fixture.delta.withUnsafeBytes { image in
              TarwinPanicRecovery.reinstallSlot(
                session: &session, slot: slot, manifest: manifest, signature: signature,
                bootSet: BootSetObjects(archive: archive, signature: bootSetSignature),
                image: image, authority: world.authority, drivers: world.drivers,
                snapshots: &snapshots, bootSets: &world.bootSets, slots: &world.slots)
            }
          }
        }
      }
    }
  }

  /// What `tarboot` would start now.
  func nextBoot() -> ProtectedBootSelection {
    var copy = world.slots
    return selectProtectedBootSlot(&copy, recoveryRequested: false)
  }

  /// Whether nothing but protected slot state differs from `before`.
  func contentsUnchanged(since before: Contents) -> Bool { contents == before }

  struct Contents: Equatable {
    var a: [UInt8]
    var b: [UInt8]
    var bootSets: [UInt8: [UInt8]]
    var signatures: [UInt8: [UInt8]]
  }

  var contents: Contents {
    Contents(
      a: world.diskA.live, b: world.diskB.live, bootSets: world.bootSets.stored,
      signatures: world.bootSets.signatures)
  }
}

func recoverySession(_ image: KernelImageKind = .release) -> RecoverySession {
  RecoverySession(bootSlot: .recovery, image: image)!
}

/// Where `needle` first occurs in `haystack`.
func firstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
  guard !needle.isEmpty, haystack.count >= needle.count else { return nil }
  return haystack.withUnsafeBufferPointer { hay in
    for start in 0...(hay.count - needle.count) where hay[start] == needle[0] {
      var same = true
      for offset in 1..<needle.count where hay[start + offset] != needle[offset] {
        same = false
        break
      }
      if same { return start }
    }
    return nil
  }
}

/// The secure element and user-data volume of a device being erased.
struct ModelEraseDevice: EraseDevice {
  var enrolled: [UInt8]? = Array("correct horse".utf8)
  var keysPresent = true
  var userDataPresent = true
  var attemptsLeft = 3
  /// Steps performed, in order.
  var performed: [EraseStep] = []
  /// A step that fails this many more times.
  var failing: (step: EraseStep, times: Int)?

  mutating func checkCredential(_ credential: UnsafeRawBufferPointer) -> CredentialVerdict {
    guard let enrolled else { return .notEnrolled }
    guard attemptsLeft > 0 else { return .lockedOut }
    if Array(credential) == enrolled { return .confirmed }
    attemptsLeft -= 1
    return .rejected
  }

  private mutating func attempt(_ step: EraseStep) -> Bool {
    if let failure = failing, failure.step == step, failure.times > 0 {
      failing = (step, failure.times - 1)
      return false
    }
    performed.append(step)
    return true
  }

  mutating func destroyKeys() -> Bool {
    guard attempt(.destroyKeys) else { return false }
    keysPresent = false
    return true
  }

  mutating func removeCredential() -> Bool {
    guard attempt(.removeCredential) else { return false }
    enrolled = nil
    return true
  }

  mutating func discardUserData() -> Bool {
    guard attempt(.discardUserData) else { return false }
    userDataPresent = false
    return true
  }
}

struct ModelDiagnostics: DiagnosticSource {
  var held: [UInt8: [UInt8]] = [:]
  var unreadable: Set<UInt8> = []
  var asked: [DiagnosticArtifact] = []

  mutating func size(of artifact: DiagnosticArtifact) -> UInt64? {
    asked.append(artifact)
    return held[artifact.rawValue].map { UInt64($0.count) }
  }

  mutating func read(
    _ artifact: DiagnosticArtifact, at offset: UInt64, into bytes: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let content = held[artifact.rawValue], !unreadable.contains(artifact.rawValue),
      Int(offset) + bytes.count <= content.count
    else { return false }
    bytes.copyBytes(from: content[Int(offset)..<(Int(offset) + bytes.count)])
    return true
  }
}

struct ModelSink: DiagnosticSink {
  /// Artifacts completed, with the digest the export gave for each.
  var kept: [UInt8: [UInt8]] = [:]
  var digests: [UInt8: Digest256] = [:]
  var open: (artifact: DiagnosticArtifact, bytes: [UInt8], size: UInt64)?
  var abandoned: [DiagnosticArtifact] = []
  var refuseWrites = false

  mutating func begin(_ artifact: DiagnosticArtifact, size: UInt64) -> Bool {
    guard open == nil else { return false }
    open = (artifact, [], size)
    return true
  }

  mutating func write(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard !refuseWrites, open != nil else { return false }
    open!.bytes += Array(bytes)
    return true
  }

  mutating func end(_ artifact: DiagnosticArtifact, digest: Digest256) -> Bool {
    guard let current = open, current.artifact == artifact,
      UInt64(current.bytes.count) == current.size
    else { return false }
    kept[artifact.rawValue] = current.bytes
    digests[artifact.rawValue] = digest
    open = nil
    return true
  }

  mutating func abandon(_ artifact: DiagnosticArtifact) {
    abandoned.append(artifact)
    open = nil
  }
}
