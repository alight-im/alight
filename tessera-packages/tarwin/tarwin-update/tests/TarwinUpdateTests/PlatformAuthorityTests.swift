import TarbootSet
import Tarboot
import TarwinBoot
import enum TarwinImage.KernelImageArchitecture
import TarwinKernelImageFixture
import TarwinSecurity
import TarwinTrainSigning
import TarwinUpdate
import TarwinUpdateAuthority
import Testing

/// The instant the tests' certificates are checked at, and their validity.
private let signingTime: Int64 = 1_800_000_000
private let validFrom = signingTime - 86400
private let validUntil = signingTime + 90 * 86400

private func identity(_ tag: UInt8, serial: [UInt8] = [0x21, 0x07]) -> TrainSigningIdentity {
  TrainSigningIdentity(
    rootSeed: [UInt8](repeating: tag, count: 32),
    ed25519Seed: [UInt8](repeating: tag &+ 1, count: 32),
    mldsa65Seed: [UInt8](repeating: tag &+ 2, count: 32),
    rootName: "Test root \(tag)", signerName: "Test train signer \(tag)", serial: serial,
    notBefore: validFrom, notAfter: validUntil)!
}

/// One identity for each root the tests enroll, made once: ML-DSA key
/// generation is the slow part.
private let release = identity(0x10)
private let user = identity(0x40)

/// The manifest signature the release publishes `fixture`'s train with,
/// holding a change log that records the train.
private func signed(_ signer: TrainSigningIdentity, _ fixture: TrainFixture) -> [UInt8] {
  signer.sign(
    manifest: fixture.manifest, changes: changeLog(recording: trains(of: fixture.decoded.window))
  ).signature!
}

/// The installation's trust store: the roots it enrolled, by class.
struct Roots: EnrolledSigningRoots {
  var enrolled: [(root: [UInt8], signer: BootSignerClass)] = [
    (release.root, .tesseraRelease), (user.root, .userPlatform),
  ]
  func signerClass(ofRoot root: UnsafeRawBufferPointer) -> BootSignerClass? {
    enrolled.first { $0.root == Array(root) }?.signer
  }
}

private func revocationList(serials: [(role: UInt8, serial: [UInt8])] = []) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 20)
  bytes.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  bytes[12] = UInt8(serials.count)
  for entry in serials {
    var record = [UInt8](repeating: 0, count: 24)
    record[0] = entry.role
    record[1] = UInt8(entry.serial.count)
    record.replaceSubrange(4..<4 + entry.serial.count, with: entry.serial)
    bytes += record
  }
  return bytes
}

/// A boot set as the release builds it for `slot`: every member `tarboot`
/// requires, the storage driver of this device, and the system root.
private func bootSetArchive(
  slot: String, securityVersion: UInt64, systemRoot: Digest256, driver: String = "drivers/nvme",
  debugImage: Bool = false,
  kernel: [UInt8] = (0..<4000).map { UInt8(truncatingIfNeeded: $0 &* 7) }
) -> [UInt8] {
  let flags = debugImage ? "\"debug\"" : ""
  let configuration =
    "{\"flags\":[\(flags)],\"kernelOptions\":[],\"securityVersion\":\(securityVersion),\"slot\":\"\(slot)\"}"
  return try! packBootSetArchive([
    BootSetMember(path: "kernel", bytes: kernel),
    BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
    BootSetMember(path: "tessera.init", bytes: [5, 6, 7]),
    BootSetMember(path: "devicekit.manager", bytes: [8, 9]),
    BootSetMember(path: "LibTessera", bytes: [10, 11]),
    BootSetMember(path: "system.trfs.root", bytes: bytes(of: systemRoot)),
    BootSetMember(path: driver, bytes: [12, 13, 14]),
  ])
}

/// A device: its trust store, what kind of installation it is, the clock and
/// the anti-rollback floor, and the train offered to it.
struct Device {
  var roots = Roots()
  var trust = InstallationTrust.certified
  var now = signingTime
  var floor: UInt64 = 5
  var revocations = revocationList()
  var drivers = ["drivers/nvme"]
  var fixture: TrainFixture

  /// The fixture train with a real boot set, signed by `signer`.
  init(signer: TrainSigningIdentity = release, slot: String = "B") {
    fixture = makeFixture()
    fixture.bootSet = bootSetArchive(
      slot: slot, securityVersion: fixture.decoded.securityVersion, systemRoot: fixture.targetRoot)
    sign(with: signer)
  }

  /// The same train with the kernel image a release links and signs for
  /// `architecture`: built for `kernelTrain` (by default the fixture's
  /// train) and signed by the user's platform key instead of the release
  /// key when `userSignedKernel`.
  init(
    kernelFor architecture: KernelImageArchitecture, kernelTrain: TarwinBoot.TarwinTrainVersion? = nil,
    userSignedKernel: Bool = false
  ) {
    fixture = makeFixture()
    fixture.bootSet = bootSetArchive(
      slot: "B", securityVersion: fixture.decoded.securityVersion, systemRoot: fixture.targetRoot,
      kernel: signedKernelImage(
        architecture, train: kernelTrain ?? fixture.decoded.train,
        signer: userSignedKernel ? user : release))
    trust = .standard
    sign(with: release)
  }

  /// Sign the boot set and a manifest naming it.
  mutating func sign(with signer: TrainSigningIdentity) {
    fixture.bootSetSignature = signer.sign(bootSet: fixture.bootSet)!
    let (archive, signature) = (fixture.bootSet, fixture.bootSetSignature)
    let kernel = archive.withUnsafeBytes { kernelImageDigest(ofBootSet: $0)! }
    fixture.remanifest {
      $0.kernelDigest = kernel
      $0.bootSetDigest = digest(archive)
      $0.bootSetSize = UInt64(archive.count)
      $0.bootSetSignatureDigest = digest(signature)
      $0.bootSetSignatureSize = UInt64(signature.count)
    }
    fixture.signature = signed(signer, fixture)
  }

  func withAuthority<R>(_ body: (borrowing PlatformTrainAuthority<Roots>) -> R) -> R {
    let work = UnsafeMutableRawBufferPointer.allocate(
      byteCount: platformTrainAuthorityWorkBytes(
        signatureBytes: max(fixture.signature.count, fixture.bootSetSignature.count)),
      alignment: 8)
    defer { work.deallocate() }
    let names = drivers.map { Array($0.utf8) }
    let buffers = names.map { name in
      let copy = UnsafeMutableRawBufferPointer.allocate(byteCount: name.count, alignment: 1)
      copy.copyBytes(from: name)
      return UnsafeRawBufferPointer(copy)
    }
    defer { buffers.forEach { $0.deallocate() } }
    return revocations.withUnsafeBytes { list in
      buffers.withUnsafeBufferPointer { policy in
        let authority = PlatformTrainAuthority(
          roots: roots, trust: trust, revocations: RevocationWireList(list)!, now: now,
          securityFloor: floor, bootDrivers: policy, work: work)!
        return body(authority)
      }
    }
  }

  /// What the installer's verification says of the train.
  func verify() -> TrainInstallRefusal? {
    withAuthority { authority in
      fixture.manifest.withUnsafeBytes { manifest in
        fixture.signature.withUnsafeBytes { signature in
          fixture.bootSet.withUnsafeBytes { archive in
            fixture.bootSetSignature.withUnsafeBytes { bootSetSignature in
              fixture.delta.withUnsafeBytes { delta in
                verifyTrain(
                  manifest: manifest, signature: signature,
                  bootSet: BootSetObjects(archive: archive, signature: bootSetSignature),
                  delta: delta, running: fixture.running, authority: authority,
                  drivers: ModelDrivers()
                ).refusal
              }
            }
          }
        }
      }
    }
  }
}

@Suite struct PlatformAuthorityTests {
  @Test func aTrainSignedByTheEnrolledReleaseKeyInstallsAndArmsItsSlot() {
    let device = Device()
    let world = InstallWorld(device.fixture)
    var snapshots = world.volumes
    let fixture = device.fixture
    let result = device.withAuthority { authority in
      fixture.manifest.withUnsafeBytes { manifest in
        fixture.signature.withUnsafeBytes { signature in
          fixture.bootSet.withUnsafeBytes { archive in
            fixture.bootSetSignature.withUnsafeBytes { bootSetSignature in
              fixture.delta.withUnsafeBytes { delta in
                installTrain(
                  manifest: manifest, signature: signature,
                  bootSet: BootSetObjects(archive: archive, signature: bootSetSignature),
                  delta: delta, running: fixture.running, authority: authority,
                  drivers: world.drivers, snapshots: &snapshots, bootSets: &world.bootSets,
                  slots: &world.slots)
              }
            }
          }
        }
      }
    }
    #expect(result == .installed(slot: .b, path: .softReboot))
    #expect(world.root(of: .b) == fixture.targetRoot)
    #expect(world.slots.configuration?.active == BootSlot.b.rawValue)
  }

  @Test func theAuthorityReportsWhatTheSignedBootSetSays() {
    let device = Device()
    let claims = device.withAuthority { authority in
      device.fixture.bootSet.withUnsafeBytes { archive in
        device.fixture.bootSetSignature.withUnsafeBytes {
          authority.authenticateBootSet(BootSetObjects(archive: archive, signature: $0))
        }
      }
    }
    #expect(
      claims
        == BootSetClaims(
          securityVersion: device.fixture.decoded.securityVersion,
          systemRoot: device.fixture.targetRoot, slot: .b,
          kernel: device.fixture.decoded.kernelDigest))
  }

  @Test func theAuthorityReportsTheSignedDebugImageFact() {
    var device = Device()
    device.fixture.bootSet = bootSetArchive(
      slot: "B", securityVersion: device.fixture.decoded.securityVersion,
      systemRoot: device.fixture.targetRoot, debugImage: true)
    device.sign(with: release)

    let claims = device.withAuthority { authority in
      device.fixture.bootSet.withUnsafeBytes { archive in
        device.fixture.bootSetSignature.withUnsafeBytes {
          authority.authenticateBootSet(BootSetObjects(archive: archive, signature: $0))
        }
      }
    }
    #expect(claims?.debugImage == true)
    // This train defines no kernel command options, so the signed word is empty.
    #expect(claims?.kernelOptions == 0)
  }

  @Test func aManifestNamingAnotherKernelThanItsBootSetCarriesIsRefused() {
    var device = Device()
    #expect(device.verify() == nil)
    device.fixture.remanifest { $0.kernelDigest = digest("some other kernel") }
    device.fixture.signature = signed(release, device.fixture)
    #expect(device.verify() == .bootSetMismatch)
  }

  @Test func aRootTheInstallationNeverEnrolledSignsNothing() {
    var device = Device(signer: identity(0x70))
    #expect(device.verify() == .manifestSignature)
    // The manifest alone from the release key does not carry a stranger's boot set.
    let strangers = (device.fixture.bootSet, device.fixture.bootSetSignature)
    device.sign(with: release)
    #expect(device.verify() == nil)
    (device.fixture.bootSet, device.fixture.bootSetSignature) = strangers
    let signature = strangers.1
    device.fixture.remanifest {
      $0.bootSetSignatureDigest = digest(signature)
      $0.bootSetSignatureSize = UInt64(signature.count)
    }
    device.fixture.signature = signed(release, device.fixture)
    #expect(device.verify() == .bootSetSignature)
  }

  @Test func aUserPlatformKeySignsTrainsOnlyOnAStandardInstallation() {
    var device = Device(signer: user)
    #expect(device.verify() == .manifestSignature)
    device.trust = .standard
    #expect(device.verify() == nil)
    // Tessera's trains still install there.
    device.sign(with: release)
    #expect(device.verify() == nil)
  }

  @Test func deviceAndDeveloperChainsNeverSignATrain() {
    for signer in [BootSignerClass.device, .developer] {
      var device = Device()
      device.trust = .standard
      device.roots.enrolled = [(release.root, signer)]
      #expect(device.verify() == .manifestSignature)
    }
  }

  @Test func certificatesAreCheckedAtTheTrustedInstant() {
    var device = Device()
    device.now = validUntil
    #expect(device.verify() == nil)
    device.now = validUntil + 1
    #expect(device.verify() == .manifestSignature)
    device.now = validFrom - 1
    #expect(device.verify() == .manifestSignature)
  }

  @Test func aRevokedSigningCertificateSignsNothing() {
    var device = Device()
    // Another role's entry with the same serial revokes nothing here.
    device.revocations = revocationList(serials: [(1, [0x21, 0x07])])
    #expect(device.verify() == nil)
    device.revocations = revocationList(serials: [(0, [0x21, 0x07])])
    #expect(device.verify() == .manifestSignature)
  }

  @Test func aSignatureOfOneObjectAuthenticatesNoOther() {
    var device = Device()
    // The boot set's signature offered for the manifest, and the reverse.
    let good = device.fixture
    device.fixture.signature = good.bootSetSignature
    #expect(device.verify() == .manifestSignature)
    device.fixture = good
    device.fixture.bootSetSignature = good.signature
    let signature = good.signature
    device.fixture.remanifest {
      $0.bootSetSignatureDigest = digest(signature)
      $0.bootSetSignatureSize = UInt64(signature.count)
    }
    device.fixture.signature = signed(release, device.fixture)
    #expect(device.verify() == .bootSetSignature)
  }

  @Test func anyChangedBitOfASignedObjectIsRefused() {
    let good = Device()
    for position in [0, 4, 17, 300, 511] {
      var device = good
      device.fixture.manifest[position] ^= 0x10
      #expect(device.verify() == .manifestSignature, "manifest byte \(position)")
    }
    let count = good.fixture.signature.count
    for position in [9, count / 2, count - 3400, count - 3000, count - 1] {
      var device = good
      device.fixture.signature[position] ^= 1
      #expect(device.verify() == .manifestSignature, "signature byte \(position)")
    }
    for position in [30, 2000, good.fixture.bootSet.count - 1] {
      var device = good
      device.fixture.bootSet[position] ^= 1
      let archive = device.fixture.bootSet
      device.fixture.remanifest { $0.bootSetDigest = digest(archive) }
      device.fixture.signature = signed(release, device.fixture)
      #expect(device.verify() == .bootSetSignature, "boot set byte \(position)")
    }
  }

  @Test func aBootSetIsAcceptedOnlyForTheSlotItsConfigurationNames() {
    #expect(Device(slot: "B").verify() == nil)
    #expect(Device(slot: "A").verify() == .bootSetMismatch)
    // A recovery boot set is not something an update installs.
    #expect(Device(slot: "recovery").verify() == .bootSetSignature)
  }

  @Test func aBootSetBelowTheRollbackFloorOrWithoutThisDevicesStorageDriverIsRefused() {
    var device = Device()
    device.floor = device.fixture.decoded.securityVersion
    #expect(device.verify() == nil)
    device.floor += 1
    #expect(device.verify() == .bootSetRollback)

    var other = Device()
    other.drivers = ["drivers/ufs"]
    #expect(other.verify() == .bootSetSignature)
  }

  @Test func workMemoryThatCannotHoldTheChainRefusesRatherThanOverrunning() {
    let device = Device()
    let small = UnsafeMutableRawBufferPointer.allocate(
      byteCount: platformTrainAuthorityWorkBytes(signatureBytes: 0), alignment: 8)
    defer { small.deallocate() }
    let list = revocationList()
    let authentic = list.withUnsafeBytes { list in
      let authority = PlatformTrainAuthority(
        roots: device.roots, trust: .certified, revocations: RevocationWireList(list)!,
        now: signingTime, securityFloor: 0, bootDrivers: .init(start: nil, count: 0), work: small)!
      return device.fixture.manifest.withUnsafeBytes { manifest in
        device.fixture.signature.withUnsafeBytes {
          authority.manifestAuthentic(manifest, signature: $0)
        }
      }
    }
    #expect(!authentic)
    #expect(
      list.withUnsafeBytes {
        PlatformTrainAuthority(
          roots: device.roots, trust: .certified, revocations: RevocationWireList($0)!,
          now: signingTime, securityFloor: 0, bootDrivers: .init(start: nil, count: 0),
          work: .init(rebasing: small[1...])) == nil
      })
  }
}

/// §33.6 where a train is published: its manifest is signed only with a
/// change log that records the train.
@Suite struct TrainSigningChangeLogTests {
  @Test func aTrainIsSignedOnlyWithAChangeLogThatRecordsIt() {
    var device = Device()
    let manifest = device.fixture.manifest
    let train = device.fixture.decoded.train
    let recorded = trains(of: device.fixture.decoded.window)
    // Recorded with the trains before it, in either order: signed, and the
    // installation takes the signature.
    for log in [changeLog(recording: recorded), changeLog(recording: recorded.reversed())] {
      let outcome = release.sign(manifest: manifest, changes: log)
      guard case .signed(let signature) = outcome else {
        Issue.record("not signed: \(outcome)")
        continue
      }
      device.fixture.signature = signature
      #expect(device.verify() == nil)
    }
    // No entry for the train, or no log at all.
    #expect(
      release.sign(manifest: manifest, changes: changeLog(recording: Array(recorded.dropLast())))
        == .changeLog(.missingEntry(train)))
    #expect(release.sign(manifest: manifest, changes: []) == .changeLog(.missingEntry(train)))
  }

  /// §33.4: the trains a manifest lists are the ones the log records.
  @Test func aManifestWhoseTrainsAreNotTheLogsIsNotSigned() {
    let device = Device()
    let manifest = device.fixture.manifest
    let recorded = trains(of: device.fixture.decoded.window)
    #expect(recorded.count >= 2)
    // The log has a train the manifest leaves out though its window still
    // reaches it.
    let older = train(25, 1, 1)
    #expect(
      release.sign(manifest: manifest, changes: changeLog(recording: [older] + recorded))
        == .trainWindow)
    // The manifest lists a train the log never recorded.
    #expect(
      release.sign(manifest: manifest, changes: changeLog(recording: Array(recorded.dropFirst())))
        == .trainWindow)
    // Trains after the manifest's own are not its concern.
    let later = train(recorded.last!.year + 1, 1, 1)
    #expect(
      release.sign(manifest: manifest, changes: changeLog(recording: recorded + [later]))
        .signature != nil)
  }

  @Test func anIncompleteEntryOfAnyTrainInTheLogSignsNothing() {
    let device = Device()
    let train = device.fixture.decoded.train
    let complete = changeLog(recording: [train])
    for raw in 0..<UInt8(ChangeLogHeading.count) {
      let heading = ChangeLogHeading(rawValue: raw)!
      // The same log with one heading's line removed.
      let lines = String(decoding: complete, as: UTF8.self).split(
        separator: "\n", omittingEmptySubsequences: false)
      let kept = lines.filter { !$0.hasPrefix("\(heading.name):") }
      #expect(kept.count == lines.count - 1)
      let outcome = release.sign(
        manifest: device.fixture.manifest, changes: Array(kept.joined(separator: "\n").utf8))
      #expect(outcome == .changeLog(.missingHeading(train, heading)))
      #expect(outcome.signature == nil)
    }
  }

  @Test func bytesThatAreNotAManifestAreNotSigned() {
    let device = Device()
    let log = changeLog(recording: [device.fixture.decoded.train])
    #expect(release.sign(manifest: [], changes: log) == .malformedManifest)
    var damaged = device.fixture.manifest
    damaged[0] ^= 0xff
    #expect(release.sign(manifest: damaged, changes: log) == .malformedManifest)
  }
}
