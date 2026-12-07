import TarwinProbe
import TarwinProbeVerified
import TarwinSecurity
import Testing

private func trainIdentifierBytes(_ value: UInt64) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 32)
  var index = 0
  while index < 8 {
    bytes[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    index += 1
  }
  return bytes
}

private func trainWire(
  year: UInt8, month: UInt8, week: UInt8,
  identifiers: [[UInt8]], deviceSerials: [[UInt8]]
) -> [UInt8] {
  var bytes: [UInt8] = [0x54, 0x52, 0x56, 0x31, year, month, week, 0]
  func appendCount(_ value: Int) {
    var shift = 0
    while shift < 32 {
      bytes.append(UInt8(truncatingIfNeeded: UInt32(value) >> UInt32(shift)))
      shift += 8
    }
  }
  appendCount(identifiers.count)
  appendCount(deviceSerials.count)
  appendCount(0)
  for identifier in identifiers { bytes.append(contentsOf: identifier) }
  for serial in deviceSerials {
    bytes.append(1)
    bytes.append(UInt8(serial.count))
    bytes.append(0)
    bytes.append(0)
    bytes.append(contentsOf: serial)
    bytes.append(contentsOf: [UInt8](repeating: 0, count: 20 - serial.count))
  }
  return bytes
}

final class LiveTrainDirectoryFixture {
  private let firstMemory: UnsafeMutableRawBufferPointer
  private let secondMemory: UnsafeMutableRawBufferPointer
  private let listMemory: UnsafeMutableBufferPointer<ProbeTrainRevocationListSlot>
  private let directoryMemory: UnsafeMutablePointer<ProbeTrainRevocationDirectory>

  var directory: UnsafeMutablePointer<ProbeTrainRevocationDirectory> { directoryMemory }

  init?(capacity: Int) {
    firstMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity, alignment: 8)
    secondMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity, alignment: 8)
    listMemory = UnsafeMutableBufferPointer<ProbeTrainRevocationListSlot>.allocate(capacity: 2)
    listMemory.baseAddress!.initialize(repeating: ProbeTrainRevocationListSlot(), count: 2)
    directoryMemory = UnsafeMutablePointer<ProbeTrainRevocationDirectory>.allocate(capacity: 1)
    guard let made = ProbeTrainRevocationDirectory(
      first: firstMemory, second: secondMemory, listStorage: listMemory)
    else {
      firstMemory.deallocate()
      secondMemory.deallocate()
      listMemory.baseAddress!.deinitialize(count: 2)
      listMemory.deallocate()
      directoryMemory.deallocate()
      return nil
    }
    directoryMemory.initialize(to: made)
  }

  deinit {
    directoryMemory.deinitialize(count: 1)
    directoryMemory.deallocate()
    listMemory.baseAddress!.deinitialize(count: 2)
    listMemory.deallocate()
    firstMemory.deallocate()
    secondMemory.deallocate()
  }

  func install(_ wire: [UInt8]) -> ProbeTrainRevocationInstall {
    wire.withUnsafeBytes { directoryMemory.pointee.install($0) }
  }

  func withTrust<R>(
    keys: VerifiedDeviceKeyFixture,
    serial: [UInt8],
    thisDevice: Bool = true,
    _ body: (ProbeTrainVerificationTrust) -> R
  ) -> R {
    keys.edPublic.withUnsafeBytes { ed in
      keys.mlPublic.withUnsafeBytes { ml in
        serial.withUnsafeBytes { serial in
          let trust = ProbeTrainVerificationTrust(
            ed25519Key: ed, mldsa65Key: ml, deviceKeySerial: serial,
            thisDevice: thisDevice, directory: UnsafePointer(directoryMemory))!
          return body(trust)
        }
      }
    }
  }
}

@Test func liveTrainDirectoryPublishesOnlyCanonicalMonotoneUpdates() throws {
  let first = trainWire(
    year: 26, month: 11, week: 1,
    identifiers: [trainIdentifierBytes(1)], deviceSerials: [[1, 2, 3]])
  let update = trainWire(
    year: 26, month: 11, week: 2,
    identifiers: [trainIdentifierBytes(1), trainIdentifierBytes(2)],
    deviceSerials: [[1, 2, 3], [4, 5, 6]])
  let regression = trainWire(
    year: 26, month: 11, week: 3,
    identifiers: [trainIdentifierBytes(3)], deviceSerials: [[1, 2, 3], [4, 5, 6]])
  var malformed = update
  malformed[0] = 0

  let fixture = try #require(LiveTrainDirectoryFixture(capacity: update.count))
  let initialTrain = fixture.directory.pointee.currentTrain()
  #expect(initialTrain == nil)
  #expect(fixture.install(first) == .installed(TarwinTrainVersion(year: 26, month: 11, week: 1)!))
  let firstTrain = fixture.directory.pointee.currentTrain()
  #expect(firstTrain == TarwinTrainVersion(year: 26, month: 11, week: 1))
  #expect(fixture.install(update) == .installed(TarwinTrainVersion(year: 26, month: 11, week: 2)!))
  #expect(fixture.install(regression) == .nonMonotone)
  #expect(fixture.install(malformed) == .malformed)
  #expect(fixture.install([UInt8](repeating: 0, count: update.count + 1)) == .tooLarge)
  let updatedTrain = fixture.directory.pointee.currentTrain()
  #expect(updatedTrain == TarwinTrainVersion(year: 26, month: 11, week: 2))

  let keys = try #require(VerifiedDeviceKeyFixture())
  fixture.withTrust(keys: keys, serial: [1, 2, 3]) { trust in
    let firstDigest = ProbeBuildIdentifier(w0: 1, w1: 0, w2: 0, w3: 0)
    let secondDigest = ProbeBuildIdentifier(w0: 2, w1: 0, w2: 0, w3: 0)
    let thirdDigest = ProbeBuildIdentifier(w0: 3, w1: 0, w2: 0, w3: 0)
    #expect(trust.probeImageRevoked(firstDigest))
    #expect(trust.probeImageRevoked(secondDigest))
    #expect(!trust.probeImageRevoked(thirdDigest))
    #expect(trust.probeDeviceKeyRevoked())
    #expect(!trust.probeImageRevoked(ProbeBuildIdentifier(w0: 0, w1: 0, w2: 0, w3: 0)))
    #expect(
      trust.probeAdmissionFacts(image: secondDigest) == ProbeAdmissionFacts(
        train: ProbeTrainVersion(year: 26, month: 11, week: 2),
        deviceKeyRevoked: true, imageRevoked: true))
    #expect(
      trust.probeAdmissionFacts(image: thirdDigest) == ProbeAdmissionFacts(
        train: ProbeTrainVersion(year: 26, month: 11, week: 2),
        deviceKeyRevoked: true, imageRevoked: false))
  }
  fixture.withTrust(keys: keys, serial: [9, 8, 7]) { trust in
    #expect(!trust.probeDeviceKeyRevoked())
  }
}

@Test func initialTrainInstallPublishesOnlyTheExactTrainOnce() throws {
  let wire = trainWire(year: 26, month: 1, week: 1, identifiers: [], deviceSerials: [])
  let wrong = trainWire(year: 26, month: 1, week: 2, identifiers: [], deviceSerials: [])
  let expected = try #require(TarwinTrainVersion(year: 26, month: 1, week: 1))
  let fixture = try #require(LiveTrainDirectoryFixture(capacity: wire.count))

  let wrongResult = wrong.withUnsafeBytes {
    fixture.directory.pointee.installInitial($0, expectedTrain: expected)
  }
  let trainAfterWrongInitial = fixture.directory.pointee.currentTrain()
  #expect(wrongResult == .unexpectedTrain)
  #expect(trainAfterWrongInitial == nil)

  let installed = wire.withUnsafeBytes {
    fixture.directory.pointee.installInitial($0, expectedTrain: expected)
  }
  let trainAfterInitial = fixture.directory.pointee.currentTrain()
  #expect(installed == .installed(expected))
  #expect(trainAfterInitial == expected)

  let second = wire.withUnsafeBytes {
    fixture.directory.pointee.installInitial($0, expectedTrain: expected)
  }
  let trainAfterSecondInitial = fixture.directory.pointee.currentTrain()
  #expect(second == .alreadyInstalled)
  #expect(trainAfterSecondInitial == expected)
}

@Test func liveTrainTrustAdmitsOnlyAgainstTheInstalledTrainAndRevocations() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let image = try #require(canonicalProbeImage())
  let signed = try #require(keys.signedWire(image: image))
  let clean = trainWire(year: 26, month: 1, week: 1, identifiers: [], deviceSerials: [])
  let fixture = try #require(LiveTrainDirectoryFixture(capacity: clean.count))
  #expect(fixture.install(clean) == .installed(TarwinTrainVersion(year: 26, month: 1, week: 1)!))

  fixture.withTrust(keys: keys, serial: [1]) { trust in
    #expect(trust.probeAdmissionTrain() == verifiedTestTrain)
    let scratchBytes = Int(
      ProbeSignatureVerifier<ProbeTrainVerificationTrust>.scratchBytes(imageBytes: 8192)!)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: scratchBytes, alignment: 16)
    let work = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2048)
    defer {
      scratch.deallocate()
      work.deallocate()
    }
    guard
      let verifier = ProbeSignatureVerifier(
        trust: trust, maximumImageBytes: 8192, scratch: scratch, work: work)
    else {
      Issue.record("live-trust verifier workspace refused")
      return
    }
    let admission = signed.withUnsafeBytes {
      admitVerifiedProbeAttachWire(
        $0, verifier: verifier, architecture: .x64,
        hardening: verifiedTestHardening, train: verifiedTestTrain)
    }
    guard case .admitted = admission else {
      Issue.record("a probe signed under live train trust was refused: \(admission)")
      return
    }

    var digestScratch = ProbeBlake3Scratch()
    guard
      let identifier = image.withUnsafeBytes({ probeBlake3($0, scratch: &digestScratch) })
    else {
      Issue.record("fixture image digest failed")
      return
    }
    #expect(!trust.probeImageRevoked(identifier))

    // Publishing a newer validated train immediately retires probes signed
    // for the old train, even though every byte of the image and hybrid
    // signature is unchanged. This is the exact train-private hook-layout
    // rule; it is not a revocation-list false positive.
    let newer = trainWire(year: 26, month: 1, week: 2, identifiers: [], deviceSerials: [])
    #expect(fixture.install(newer) == .installed(TarwinTrainVersion(year: 26, month: 1, week: 2)!))
    #expect(trust.probeAdmissionTrain() == ProbeTrainVersion(year: 26, month: 1, week: 2))
    let afterUpdate = signed.withUnsafeBytes {
      admitVerifiedProbeAttachWire(
        $0, verifier: verifier, architecture: .x64,
        hardening: verifiedTestHardening, train: verifiedTestTrain)
    }
    #expect(afterUpdate == .trainMismatch)
  }
}

@Test func keyringCopyInstallsBothProbeVerificationPublicKeysOrNeither() throws {
  let fixture = try #require(VerifiedDeviceKeyFixture())
  var slots = [KeyringSlot](repeating: KeyringSlot(), count: 4)
  try slots.withUnsafeMutableBufferPointer { storage in
    guard var keyring = KernelKeyring(storage: storage) else {
      Issue.record("test keyring storage refused")
      return
    }
    var edSeed = fixture.edSeed
    var mlSeed = fixture.mlSeed
    let classical = edSeed.withUnsafeMutableBytes {
      keyring.install(material: $0, as: .signing)
    }
    let postQuantum = mlSeed.withUnsafeMutableBytes {
      keyring.install(material: $0, as: .postQuantumSigning)
    }
    let classicalKey = try #require(classical)
    let postQuantumKey = try #require(postQuantum)

    var edOut = [UInt8](repeating: 0, count: 32)
    var mlOut = [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount)
    var work = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    let copied = edOut.withUnsafeMutableBytes { ed in
      mlOut.withUnsafeMutableBytes { ml in
        work.withUnsafeMutableBufferPointer { work in
          copyProbeDeviceVerificationKeys(
            keyring: keyring, classical: classicalKey, postQuantum: postQuantumKey,
            intoEd25519: ed, intoMLDSA65: ml, work: work)
        }
      }
    }
    #expect(copied)
    #expect(edOut == fixture.edPublic)
    #expect(mlOut == fixture.mlPublic)

    var badEd = [UInt8](repeating: 7, count: 32)
    var badMl = [UInt8](repeating: 9, count: mldsa65PublicKeyByteCount)
    let badCopy = badEd.withUnsafeMutableBytes { ed in
      badMl.withUnsafeMutableBytes { ml in
        work.withUnsafeMutableBufferPointer { work in
          copyProbeDeviceVerificationKeys(
            keyring: keyring, classical: 0, postQuantum: postQuantumKey,
            intoEd25519: ed, intoMLDSA65: ml, work: work)
        }
      }
    }
    #expect(!badCopy)
    #expect(badEd == [UInt8](repeating: 0, count: 32))
    #expect(badMl == [UInt8](repeating: 0, count: mldsa65PublicKeyByteCount))
  }
}
