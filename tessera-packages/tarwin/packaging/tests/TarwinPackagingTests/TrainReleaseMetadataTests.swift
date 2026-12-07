import Foundation
import TarbootSet
import TarwinBoot
import TarwinImage
import TarwinUpdate
import TarwinUpdateAuthority
import XCTest

@testable import TarwinPackaging

private enum FixtureFailure: Error {
  case invalid
}

private func sha256(_ bytes: [UInt8]) -> Digest256 {
  bytes.withUnsafeBytes { SHA256.hash($0) }
}

private func makeManifest(
  train: TarwinTrainVersion, slot: BootSlot, bootSet: [UInt8], bootSignature: [UInt8],
  baseRoot: Digest256, targetRoot: Digest256, imageSize: UInt64, imageDigest: Digest256,
  window: TrainWindow? = nil, kernelChanged: Bool = true, firmwareChanged: Bool = false,
  tarbootChanged: Bool = false
) throws -> [UInt8] {
  let window = window ?? TrainWindow(first: train)
  let kernelDigest = try XCTUnwrap(bootSet.withUnsafeBytes { kernelImageDigest(ofBootSet: $0) })
  let manifest = TrainManifest(
    window: window, slot: slot, kernelChanged: kernelChanged, firmwareChanged: firmwareChanged,
    tarbootChanged: tarbootChanged, securityVersion: 7, bootSetSize: UInt64(bootSet.count),
    bootSetDigest: sha256(bootSet), bootSetSignatureSize: UInt64(bootSignature.count),
    bootSetSignatureDigest: sha256(bootSignature), kernelDigest: kernelDigest,
    systemCallTable: sha256([9]), baseRoot: baseRoot, targetRoot: targetRoot,
    deltaSize: imageSize, deltaDigest: imageDigest)
  guard let manifest else { throw FixtureFailure.invalid }
  var record = [UInt8](repeating: 0, count: trainManifestBytes)
  let wrote = record.withUnsafeMutableBytes { manifest.encode(into: $0) }
  guard wrote else { throw FixtureFailure.invalid }
  return record
}

private func write(_ root: URL, _ path: String, _ bytes: [UInt8]) throws {
  let url = root.appendingPathComponent(path)
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(bytes).write(to: url, options: .atomic)
}

private func hex(_ digest: Digest256) -> String {
  var text = ""
  for index in 0..<32 {
    let byte = digest.byte(index)
    for nibble in [byte >> 4, byte & 15] {
      text.unicodeScalars.append(Unicode.Scalar(nibble < 10 ? 0x30 + nibble : 0x57 + nibble))
    }
  }
  return text
}

private func imageBytes(_ seed: UInt8, count: Int) -> [UInt8] {
  var image = [UInt8](repeating: 0, count: count)
  for index in 0..<count { image[index] = UInt8(truncatingIfNeeded: index &* 13 &+ Int(seed)) }
  return image
}

private func makeMetadataBootSet(
  architecture: KernelImageArchitecture
) throws -> [UInt8] {
  try packBootSetArchive([
    BootSetMember(
      path: "kernel", bytes: packagingBootSetImage(.kernel, architecture: architecture))
  ])
}

/// A publication-shaped tree whose manifests truthfully describe their boot
/// objects and image objects, with the given delta editions.
private func makePublication(
  editionBases: [Digest256] = [], architectureA: KernelImageArchitecture = .aarch64,
  architectureB: KernelImageArchitecture = .aarch64,
  window: TrainWindow? = nil, kernelChanged: Bool = true, firmwareChanged: Bool = false,
  tarbootChanged: Bool = false
) throws -> (URL, Digest256) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let train = TarwinTrainVersion(year: 26, month: 11, week: 1)!
  let targetRoot = sha256([UInt8]("system root".utf8))
  let image = imageBytes(5, count: 300_000)
  let bootA = try makeMetadataBootSet(architecture: architectureA)
  let bootB = try makeMetadataBootSet(architecture: architectureB)
  let bootSignature = [UInt8]([11, 12, 13, 14])
  let manifestSignature = [UInt8]([21, 22, 23, 24])
  for slot in [BootSlot.a, BootSlot.b] {
    let letter = slot == .a ? "A" : "B"
    let manifest = try makeManifest(
      train: train, slot: slot, bootSet: slot == .a ? bootA : bootB,
      bootSignature: bootSignature, baseRoot: .zero, targetRoot: targetRoot,
      imageSize: UInt64(image.count), imageDigest: sha256(image),
      window: window, kernelChanged: kernelChanged, firmwareChanged: firmwareChanged,
      tarbootChanged: tarbootChanged)
    try write(root, "TRAIN-\(letter).MAN", manifest)
    try write(root, "TRAIN-\(letter).SIG", manifestSignature)
  }
  try write(root, "BOOT-A.TIR", bootA)
  try write(root, "BOOT-A.SIG", bootSignature)
  try write(root, "BOOT-B.TIR", bootB)
  try write(root, "BOOT-B.SIG", bootSignature)
  try write(root, "IMAGE-A.TDL", image)
  try write(root, "IMAGE-B.TDL", image)
  for (index, base) in editionBases.enumerated() {
    let delta = imageBytes(UInt8(90 + index), count: 40_000 + index)
    let prefix = "FROM-\(hex(base))/"
    for slot in [BootSlot.a, BootSlot.b] {
      let letter = slot == .a ? "A" : "B"
      let editionManifest = try makeManifest(
        train: train, slot: slot, bootSet: slot == .a ? bootA : bootB,
        bootSignature: bootSignature, baseRoot: base, targetRoot: targetRoot,
        imageSize: UInt64(delta.count), imageDigest: sha256(delta),
        window: window, kernelChanged: kernelChanged, firmwareChanged: firmwareChanged,
        tarbootChanged: tarbootChanged)
      try write(root, prefix + "TRAIN-\(letter).MAN", editionManifest)
      try write(root, prefix + "TRAIN-\(letter).SIG", manifestSignature)
    }
    try write(root, prefix + "IMAGE-A.TDL", delta)
    try write(root, prefix + "IMAGE-B.TDL", delta)
  }
  return (root, targetRoot)
}

private func baseRoot(_ byte: UInt8) -> Digest256 {
  sha256([UInt8]("base".utf8) + [byte])
}

private func packFixture(editionBases: [Digest256] = []) throws -> (String, URL) {
  let (root, _) = try makePublication(editionBases: editionBases)
  let archive = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).path
  try packTrainPublication(directory: root.path, output: archive)
  return (archive, root)
}

final class TrainReleaseMetadataTests: XCTestCase {
  func testMetadataRoundTripsThroughCanonicalBytes() throws {
    let base = baseRoot(1)
    let (archive, root) = try packFixture(editionBases: [base])
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }

    let emitted = try emitTrainReleaseMetadata(package: archive, output: output)
    XCTAssertEqual(emitted.kernelArchitecture, .aarch64)
    XCTAssertEqual(emitted.editions.count, 2)
    XCTAssertTrue(emitted.editions[0].baseRoot.isZero)
    XCTAssertEqual(emitted.editions[1].baseRoot, base)

    let decoded = try verifyTrainReleaseMetadata(path: output)
    XCTAssertEqual(decoded, emitted)
    XCTAssertEqual(
      FileManager.default.contents(atPath: output).map { [UInt8]($0) },
      encodeTrainReleaseMetadata(emitted))
  }

  func testMetadataCarriesTheSignedUpdatePathFacts() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let previous = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 4))
    let window = try XCTUnwrap([previous, train].withUnsafeBufferPointer { TrainWindow(history: $0) })
    let (root, _) = try makePublication(
      editionBases: [baseRoot(1)], window: window, kernelChanged: false,
      firmwareChanged: true, tarbootChanged: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }

    let emitted = try emitTrainReleaseMetadata(package: archive, output: output)
    XCTAssertFalse(emitted.kernelChanged)
    XCTAssertTrue(emitted.firmwareChanged)
    XCTAssertFalse(emitted.tarbootChanged)
    XCTAssertEqual(emitted.trainWindow, window)
    XCTAssertEqual(try verifyTrainReleaseMetadata(path: output), emitted)
  }

  func testMetadataUpdatePathAgreesWithTheSignedManifest() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let previous = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 4))
    let outside = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 3))
    let window = try XCTUnwrap([previous, train].withUnsafeBufferPointer { TrainWindow(history: $0) })
    let (root, _) = try makePublication(
      editionBases: [baseRoot(1)], window: window, kernelChanged: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    let metadata = try emitTrainReleaseMetadata(package: archive, output: output)
    guard let manifestBytes = FileManager.default.contents(
      atPath: root.appendingPathComponent("TRAIN-A.MAN").path)
    else { throw FixtureFailure.invalid }
    let manifest = try XCTUnwrap(
      manifestBytes.withUnsafeBytes { TrainManifest(decoding: $0) })

    func running(
      kernelDigest: Digest256, systemCallTable: Digest256,
      kernelTrain: TarwinTrainVersion, softReboot: Bool
    ) -> RunningSystem {
      RunningSystem(
        train: previous, slot: .a, kernelDigest: kernelDigest,
        systemCallTable: systemCallTable, softRebootAvailable: softReboot,
        kernelTrain: kernelTrain)
    }
    let cases = [
      running(
        kernelDigest: metadata.kernelDigest, systemCallTable: metadata.systemCallTable,
        kernelTrain: previous, softReboot: false),
      running(
        kernelDigest: sha256([99]), systemCallTable: metadata.systemCallTable,
        kernelTrain: previous, softReboot: true),
      running(
        kernelDigest: sha256([99]), systemCallTable: metadata.systemCallTable,
        kernelTrain: previous, softReboot: false),
      running(
        kernelDigest: sha256([99]), systemCallTable: metadata.systemCallTable,
        kernelTrain: outside, softReboot: true),
    ]
    let expected: [UpdatePath] = [.liveActivation, .softReboot, .fullReboot, .fullReboot]
    for (runningSystem, expectedPath) in zip(cases, expected) {
      XCTAssertEqual(updatePath(manifest: manifest, running: runningSystem), expectedPath)
      XCTAssertEqual(
        updatePath(release: metadata, running: runningSystem), expectedPath)
    }

    var firmwareMetadata = metadata
    firmwareMetadata.firmwareChanged = true
    var firmwareManifest = manifest
    firmwareManifest.firmwareChanged = true
    for runningSystem in cases {
      XCTAssertEqual(
        updatePath(release: firmwareMetadata, running: runningSystem),
        updatePath(manifest: firmwareManifest, running: runningSystem))
    }
  }

  func testMetadataRejectsReservedUpdateFlagBits() throws {
    let (archive, root) = try packFixture()
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    try emitTrainReleaseMetadata(package: archive, output: output)
    guard var bytes = FileManager.default.contents(atPath: output).map({ [UInt8]($0) }) else {
      throw FixtureFailure.invalid
    }
    bytes[12] |= 0x80
    var hash = SHA256()
    bytes[0..<bytes.count - trainReleaseMetadataTrailerBytes].withUnsafeBytes { hash.update($0) }
    let trailer = hash.finish()
    for index in 0..<32 {
      bytes[bytes.count - trainReleaseMetadataTrailerBytes + index] = trailer.byte(index)
    }
    XCTAssertThrowsError(try decodeTrainReleaseMetadata(bytes)) { error in
      guard case TrainReleaseMetadataError.malformedMetadata = error else {
        return XCTFail("expected reserved-flag refusal, got \(error)")
      }
    }
  }

  func testMetadataRejectsAWindowThatDoesNotEndAtTheTrain() throws {
    let (archive, root) = try packFixture()
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    try emitTrainReleaseMetadata(package: archive, output: output)
    guard var bytes = FileManager.default.contents(atPath: output).map({ [UInt8]($0) }) else {
      throw FixtureFailure.invalid
    }
    // The one-entry window starts at byte 168. Moving its week forward makes
    // the window's current train different from the header's train.
    bytes[170] = 2
    var hash = SHA256()
    bytes[0..<bytes.count - trainReleaseMetadataTrailerBytes].withUnsafeBytes { hash.update($0) }
    let trailer = hash.finish()
    for index in 0..<32 {
      bytes[bytes.count - trainReleaseMetadataTrailerBytes + index] = trailer.byte(index)
    }
    XCTAssertThrowsError(try decodeTrainReleaseMetadata(bytes)) { error in
      guard case TrainReleaseMetadataError.malformedMetadata = error else {
        return XCTFail("expected train-window refusal, got \(error)")
      }
    }
  }

  func testMetadataRejectsANonAscendingWindow() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let previous = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 4))
    let window = try XCTUnwrap([previous, train].withUnsafeBufferPointer { TrainWindow(history: $0) })
    let metadata = TrainReleaseMetadata(
      train: train, securityVersion: 7, kernelArchitecture: .aarch64,
      systemRoot: sha256([1]), kernelDigest: sha256([2]), systemCallTable: sha256([3]),
      packageDigest: sha256([4]), packageBytes: 5, kernelChanged: true,
      firmwareChanged: false, tarbootChanged: false, trainWindow: window,
      editions: [TrainReleaseEdition(baseRoot: .zero, imageSize: 6, imageDigest: sha256([6]))])
    var bytes = encodeTrainReleaseMetadata(metadata)
    // Duplicating the current train in the first slot preserves a valid train
    // version and the correct final entry, but the window is no longer the
    // strictly ascending history the signed manifest format carries.
    bytes[168] = train.year
    bytes[169] = train.month
    bytes[170] = train.week
    var hash = SHA256()
    bytes[0..<bytes.count - trainReleaseMetadataTrailerBytes].withUnsafeBytes { hash.update($0) }
    let trailer = hash.finish()
    for index in 0..<32 {
      bytes[bytes.count - trainReleaseMetadataTrailerBytes + index] = trailer.byte(index)
    }
    XCTAssertThrowsError(try decodeTrainReleaseMetadata(bytes)) { error in
      guard case TrainReleaseMetadataError.malformedMetadata = error else {
        return XCTFail("expected non-ascending-window refusal, got \(error)")
      }
    }
  }

  func testMetadataRejectsAFirstTrainClaimingNoKernelChange() throws {
    let (archive, root) = try packFixture()
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    try emitTrainReleaseMetadata(package: archive, output: output)
    guard var bytes = FileManager.default.contents(atPath: output).map({ [UInt8]($0) }) else {
      throw FixtureFailure.invalid
    }
    bytes[12] &= ~1
    var hash = SHA256()
    bytes[0..<bytes.count - trainReleaseMetadataTrailerBytes].withUnsafeBytes { hash.update($0) }
    let trailer = hash.finish()
    for index in 0..<32 {
      bytes[bytes.count - trainReleaseMetadataTrailerBytes + index] = trailer.byte(index)
    }
    XCTAssertThrowsError(try decodeTrainReleaseMetadata(bytes)) { error in
      guard case TrainReleaseMetadataError.malformedMetadata = error else {
        return XCTFail("expected first-train refusal, got \(error)")
      }
    }
  }

  func testEmissionRefusesExistingOutputWithoutReplacingIt() throws {
    let (archive, root) = try packFixture()
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    try Data([55, 66]).write(to: URL(fileURLWithPath: output))
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      XCTAssertEqual(error as? TrainReleaseMetadataError, .outputConflict(output))
    }
    XCTAssertEqual(FileManager.default.contents(atPath: output), Data([55, 66]))
  }

  func testMetadataIsReproducibleAcrossRuns() throws {
    let (archive, root) = try packFixture(editionBases: [baseRoot(1), baseRoot(2)])
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let first = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    let second = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer {
      try? FileManager.default.removeItem(atPath: first)
      try? FileManager.default.removeItem(atPath: second)
    }
    try emitTrainReleaseMetadata(package: archive, output: first)
    try emitTrainReleaseMetadata(package: archive, output: second)
    XCTAssertEqual(
      FileManager.default.contents(atPath: first),
      FileManager.default.contents(atPath: second))
  }

  func testEditionsAreInCanonicalOrder() throws {
    // The lexicographically larger base root is handed in first; the record
    // must order by base root bytes regardless.
    var lowBytes = [UInt8](repeating: 1, count: 32)
    lowBytes[0] = 1
    let low = lowBytes.withUnsafeBytes { Digest256($0, at: 0) }
    var highBytes = [UInt8](repeating: 1, count: 32)
    highBytes[0] = 2
    let high = highBytes.withUnsafeBytes { Digest256($0, at: 0) }
    let (archive, root) = try packFixture(editionBases: [high, low])
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    let metadata = try emitTrainReleaseMetadata(package: archive, output: output)
    XCTAssertEqual(metadata.editions.count, 3)
    XCTAssertTrue(metadata.editions[0].baseRoot.isZero)
    XCTAssertEqual(metadata.editions[1].baseRoot, low)
    XCTAssertEqual(metadata.editions[2].baseRoot, high)
  }

  func testMetacheckAcceptsTheEmittedPair() throws {
    let (archive, root) = try packFixture(editionBases: [baseRoot(1)])
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    try emitTrainReleaseMetadata(package: archive, output: output)
    let checked = try checkTrainReleaseMetadata(metadata: output, package: archive)
    XCTAssertEqual(checked.editions.count, 2)
  }

  func testMetacheckRejectsForeignMetadata() throws {
    let (archive, root) = try packFixture(editionBases: [baseRoot(1)])
    let (otherArchive, otherRoot) = try packFixture(editionBases: [baseRoot(2)])
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(atPath: otherArchive)
      try? FileManager.default.removeItem(at: otherRoot)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    try emitTrainReleaseMetadata(package: otherArchive, output: output)
    XCTAssertThrowsError(try checkTrainReleaseMetadata(metadata: output, package: archive)) {
      error in
      guard case TrainReleaseMetadataError.metadataDigestMismatch = error else {
        return XCTFail("expected metadataDigestMismatch, got \(error)")
      }
    }
  }

  func testDerivationReprovesEveryObjectItConsumes() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let digest = sha256([1])
    let names = [
      "BOOT-A.TIR", "BOOT-A.SIG", "BOOT-B.TIR", "BOOT-B.SIG",
      "TRAIN-A.MAN", "TRAIN-A.SIG", "IMAGE-A.TDL",
      "TRAIN-B.MAN", "TRAIN-B.SIG", "IMAGE-B.TDL",
    ]
    let entries = names.map {
      TrainPackageEntry(path: $0, size: 1, digest: digest, dataOffset: 0)
    }
    let contents = TrainPackageContents(
      train: train, securityVersion: 7, systemRoot: sha256([2]), entries: entries,
      packageDigest: sha256([3]), packageBytes: 1)
    XCTAssertThrowsError(
      try deriveTrainReleaseMetadata(contents: contents) { _ in [0] }
    ) { error in
      XCTAssertEqual(error as? TrainReleaseMetadataError, .archiveUnverified("BOOT-A.TIR"))
    }
  }

  func testMetadataReaderRefusesBytesBeyondTheFormatBound() throws {
    let path = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: path) }
    try Data(repeating: 0, count: trainReleaseMetadataMaximumBytes + 1)
      .write(to: URL(fileURLWithPath: path))
    XCTAssertThrowsError(try verifyTrainReleaseMetadata(path: path)) { error in
      guard case TrainReleaseMetadataError.malformedMetadata = error else {
        return XCTFail("expected bounded-size refusal, got \(error)")
      }
    }
  }

  func testMetadataTamperingIsDetected() throws {
    let (archive, root) = try packFixture()
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    try emitTrainReleaseMetadata(package: archive, output: output)
    guard var bytes = FileManager.default.contents(atPath: output).map({ [UInt8]($0) }) else {
      throw FixtureFailure.invalid
    }
    bytes[70] ^= 0xFF
    let copy = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: copy) }
    try Data(bytes).write(to: URL(fileURLWithPath: copy), options: .atomic)
    XCTAssertThrowsError(try verifyTrainReleaseMetadata(path: copy)) { error in
      guard case TrainReleaseMetadataError.metadataDigestMismatch = error else {
        return XCTFail("expected metadataDigestMismatch, got \(error)")
      }
    }
  }

  func testEmissionRefusesAnArchiveWhoseManifestDisagreesWithItsImage() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    // Rewrite the manifest's image claim so the archive's index, hashed from
    // the real bytes, can never agree with it. The archive format does not
    // authenticate either slot's manifest; the mismatch itself is what
    // emission must refuse.
    let image = imageBytes(5, count: 300_000)
    let train = TarwinTrainVersion(year: 26, month: 11, week: 1)!
    let targetRoot = sha256([UInt8]("system root".utf8))
    let bootA = try makeMetadataBootSet(architecture: .aarch64)
    let wrong = try makeManifest(
      train: train, slot: .a, bootSet: bootA, bootSignature: [11, 12, 13, 14],
      baseRoot: .zero, targetRoot: targetRoot,
      imageSize: UInt64(image.count) + 1, imageDigest: sha256(image))
    try write(root, "TRAIN-A.MAN", wrong)
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      guard case TrainReleaseMetadataError.imageInconsistent = error else {
        return XCTFail("expected imageInconsistent, got \(error)")
      }
    }
  }

  func testEmissionRefusesMismatchedKernelArchitectures() throws {
    let (root, _) = try makePublication(architectureB: .x64)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      guard case TrainReleaseMetadataError.bootSetInconsistent = error else {
        return XCTFail("expected bootSetInconsistent, got \(error)")
      }
    }
  }

  func testEmissionRefusesABootObjectItsManifestDoesNotName() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    try write(root, "BOOT-A.SIG", [99, 98, 97, 96])
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      guard case TrainReleaseMetadataError.bootSetInconsistent = error else {
        return XCTFail("expected bootSetInconsistent, got \(error)")
      }
    }
  }

  func testMetadataRequiresTheWholeImageEdition() throws {
    let (archive, root) = try packFixture(editionBases: [baseRoot(1)])
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    var metadata = try emitTrainReleaseMetadata(package: archive, output: output)
    metadata.editions.removeFirst()
    XCTAssertThrowsError(try decodeTrainReleaseMetadata(encodeTrainReleaseMetadata(metadata))) {
      error in
      guard case TrainReleaseMetadataError.malformedMetadata(let detail) = error,
        detail == "missing whole-image edition"
      else { return XCTFail("expected missing whole-image refusal, got \(error)") }
    }
  }

  func testMetadataCannotCarryMoreEditionsThanTheSignedTrainWindow() throws {
    let (archive, root) = try packFixture()
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    var metadata = try emitTrainReleaseMetadata(package: archive, output: output)
    func digest(_ byte: UInt8) -> Digest256 {
      var raw = [UInt8](repeating: 0, count: 32)
      raw[0] = byte
      return raw.withUnsafeBytes { Digest256($0, at: 0) }
    }
    metadata.editions = [metadata.editions[0]] + (1...53).map { index in
      TrainReleaseEdition(
        baseRoot: digest(UInt8(index)), imageSize: 1, imageDigest: sha256([UInt8(index)]))
    }
    XCTAssertThrowsError(try decodeTrainReleaseMetadata(encodeTrainReleaseMetadata(metadata))) {
      error in
      guard case TrainReleaseMetadataError.malformedMetadata = error else {
        return XCTFail("expected malformedMetadata, got \(error)")
      }
    }
  }

  func testEmissionRefusesMoreEditionsThanMetadataCanPublish() throws {
    let bases = try (1...53).map { index in baseRoot(try XCTUnwrap(UInt8(exactly: index))) }
    let (root, _) = try makePublication(editionBases: bases)
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      guard case TrainReleaseMetadataError.manifestInconsistent = error else {
        return XCTFail("expected edition-bound refusal, got \(error)")
      }
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testEmissionRefusesTheWholeImageBaseAsADeltaEdition() throws {
    let (root, _) = try makePublication(editionBases: [.zero])
    defer { try? FileManager.default.removeItem(at: root) }
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      guard case TrainReleaseMetadataError.manifestInconsistent = error else {
        return XCTFail("expected zero-base refusal, got \(error)")
      }
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: output))
  }

  func testEmissionRefusesAnEditionWhoseSignedWindowDiffers() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let previous = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 4))
    let window = try XCTUnwrap([previous, train].withUnsafeBufferPointer { TrainWindow(history: $0) })
    let base = baseRoot(1)
    let (root, _) = try makePublication(editionBases: [base], window: window)
    defer { try? FileManager.default.removeItem(at: root) }
    let manifestPath = root.appendingPathComponent(
      "FROM-\(hex(base))/TRAIN-A.MAN")
    guard var manifest = FileManager.default.contents(atPath: manifestPath.path) else {
      throw FixtureFailure.invalid
    }
    // The first window train begins at manifest byte 232. Moving its week
    // backward keeps a valid strictly ascending two-train window, but it is no
    // longer the whole-image train's signed window.
    manifest[234] = 3
    try manifest.write(to: manifestPath, options: .atomic)
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      guard case TrainReleaseMetadataError.manifestInconsistent = error else {
        return XCTFail("expected train-window refusal, got \(error)")
      }
    }
  }

  func testEmissionRefusesEditionsWhoseUpdateFactsDiffer() throws {
    let base = baseRoot(1)
    let (root, _) = try makePublication(editionBases: [base])
    defer { try? FileManager.default.removeItem(at: root) }
    let manifestPath = root.appendingPathComponent(
      "FROM-\(hex(base))/TRAIN-A.MAN")
    guard var manifest = FileManager.default.contents(atPath: manifestPath.path) else {
      throw FixtureFailure.invalid
    }
    manifest[5] ^= 2
    try manifest.write(to: manifestPath, options: .atomic)
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      guard case TrainReleaseMetadataError.manifestInconsistent = error else {
        return XCTFail("expected update-fact refusal, got \(error)")
      }
    }
  }

  func testMetadataRejectsAnUnknownKernelArchitecture() throws {
    let (archive, root) = try packFixture()
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    try emitTrainReleaseMetadata(package: archive, output: output)
    guard var bytes = FileManager.default.contents(atPath: output).map({ [UInt8]($0) }) else {
      throw FixtureFailure.invalid
    }
    bytes[11] = 255
    var hash = SHA256()
    bytes[0..<bytes.count - trainReleaseMetadataTrailerBytes].withUnsafeBytes { hash.update($0) }
    let trailer = hash.finish()
    for index in 0..<32 {
      bytes[bytes.count - trainReleaseMetadataTrailerBytes + index] = trailer.byte(index)
    }
    XCTAssertThrowsError(try decodeTrainReleaseMetadata(bytes)) { error in
      guard case TrainReleaseMetadataError.malformedMetadata = error else {
        return XCTFail("expected malformedMetadata, got \(error)")
      }
    }
  }

  func testEmissionRefusesAMissingSlotBManifest() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.removeItem(at: root.appendingPathComponent("TRAIN-B.MAN"))
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      guard case TrainReleaseMetadataError.manifestInconsistent = error else {
        return XCTFail("expected manifestInconsistent, got \(error)")
      }
    }
  }

  func testEmissionRefusesSlotImageObjectsThatDiffer() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    var image = imageBytes(5, count: 300_000)
    image[17] ^= 0xFF
    try write(root, "IMAGE-B.TDL", image)
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      guard case TrainReleaseMetadataError.imageInconsistent = error else {
        return XCTFail("expected imageInconsistent, got \(error)")
      }
    }
  }

  func testEmissionRefusesSlotManifestsThatDescribeDifferentTrains() throws {
    let (root, _) = try makePublication()
    defer { try? FileManager.default.removeItem(at: root) }
    guard var manifest = FileManager.default.contents(
      atPath: root.appendingPathComponent("TRAIN-B.MAN").path)
    else { throw FixtureFailure.invalid }
    manifest[5] ^= 2
    try manifest.write(to: root.appendingPathComponent("TRAIN-B.MAN"), options: .atomic)
    let archive = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: archive) }
    try packTrainPublication(directory: root.path, output: archive)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: archive, output: output)) { error in
      guard case TrainReleaseMetadataError.manifestInconsistent = error else {
        return XCTFail("expected manifestInconsistent, got \(error)")
      }
    }
  }

  func testDownloadPlanSelectsThePublishedDeltaEvenWhenWholeReplacementIsImpossible() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let window = TrainWindow(first: train)
    let base = baseRoot(1)
    let whole = TrainReleaseEdition(baseRoot: .zero, imageSize: 100, imageDigest: sha256([1]))
    let delta = TrainReleaseEdition(baseRoot: base, imageSize: 20, imageDigest: sha256([2]))
    let metadata = TrainReleaseMetadata(
      train: train, securityVersion: 7, kernelArchitecture: .aarch64,
      systemRoot: sha256([3]), kernelDigest: sha256([4]), systemCallTable: sha256([5]),
      packageDigest: sha256([6]), packageBytes: 7, kernelChanged: true,
      firmwareChanged: false, tarbootChanged: false, trainWindow: window,
      editions: [whole, delta])

    let plan = try planTrainReleaseDownload(
      release: metadata, holding: base, volumeReplaceable: false)
    XCTAssertEqual(plan.edition, .delta(from: base))
    XCTAssertEqual(plan.image, delta)
    XCTAssertFalse(plan.usedWholeImageFallback)
  }

  func testDownloadPlanTakesTheWholeImageFallbackWhenNoHeldDeltaIsPublished() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let window = TrainWindow(first: train)
    let whole = TrainReleaseEdition(baseRoot: .zero, imageSize: 100, imageDigest: sha256([1]))
    let metadata = TrainReleaseMetadata(
      train: train, securityVersion: 7, kernelArchitecture: .aarch64,
      systemRoot: sha256([3]), kernelDigest: sha256([4]), systemCallTable: sha256([5]),
      packageDigest: sha256([6]), packageBytes: 7, kernelChanged: true,
      firmwareChanged: false, tarbootChanged: false, trainWindow: window,
      editions: [whole])

    let plan = try planTrainReleaseDownload(
      release: metadata, holding: baseRoot(99), volumeReplaceable: true)
    XCTAssertEqual(plan.edition, .wholeImage)
    XCTAssertEqual(plan.image, whole)
    XCTAssertTrue(plan.usedWholeImageFallback)
  }

  func testDownloadPlanRefusesWholeReplacementOfTheRunningImageVolume() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let window = TrainWindow(first: train)
    let whole = TrainReleaseEdition(baseRoot: .zero, imageSize: 100, imageDigest: sha256([1]))
    let metadata = TrainReleaseMetadata(
      train: train, securityVersion: 7, kernelArchitecture: .aarch64,
      systemRoot: sha256([3]), kernelDigest: sha256([4]), systemCallTable: sha256([5]),
      packageDigest: sha256([6]), packageBytes: 7, kernelChanged: true,
      firmwareChanged: false, tarbootChanged: false, trainWindow: window,
      editions: [whole])

    XCTAssertThrowsError(
      try planTrainReleaseDownload(
        release: metadata, holding: baseRoot(99), volumeReplaceable: false)
    ) { error in
      XCTAssertEqual(error as? TrainReleaseDownloadPlanningError, .systemImageInUse)
    }
  }

  func testDownloadPlanRequiresTheWholeImageFallback() throws {
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let window = TrainWindow(first: train)
    let base = baseRoot(1)
    let metadata = TrainReleaseMetadata(
      train: train, securityVersion: 7, kernelArchitecture: .aarch64,
      systemRoot: sha256([3]), kernelDigest: sha256([4]), systemCallTable: sha256([5]),
      packageDigest: sha256([6]), packageBytes: 7, kernelChanged: true,
      firmwareChanged: false, tarbootChanged: false, trainWindow: window,
      editions: [TrainReleaseEdition(baseRoot: base, imageSize: 20, imageDigest: sha256([2]))])

    XCTAssertThrowsError(
      try planTrainReleaseDownload(release: metadata, holding: base, volumeReplaceable: true)
    ) { error in
      XCTAssertEqual(error as? TrainReleaseDownloadPlanningError, .missingWholeImageEdition)
    }
  }

  func testUpdatePlanComposesThePathSlotAndPublishedDelta() throws {
    let previous = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 4))
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let window = try XCTUnwrap([previous, train].withUnsafeBufferPointer { TrainWindow(history: $0) })
    let base = baseRoot(1)
    let kernelDigest = sha256([4])
    let systemCallTable = sha256([5])
    let whole = TrainReleaseEdition(baseRoot: .zero, imageSize: 100, imageDigest: sha256([1]))
    let delta = TrainReleaseEdition(baseRoot: base, imageSize: 20, imageDigest: sha256([2]))
    let metadata = TrainReleaseMetadata(
      train: train, securityVersion: 7, kernelArchitecture: .aarch64,
      systemRoot: sha256([3]), kernelDigest: kernelDigest, systemCallTable: systemCallTable,
      packageDigest: sha256([6]), packageBytes: 7, kernelChanged: false,
      firmwareChanged: false, tarbootChanged: false, trainWindow: window,
      editions: [whole, delta])
    let running = RunningSystem(
      train: previous, slot: .a, kernelDigest: kernelDigest,
      systemCallTable: systemCallTable, softRebootAvailable: true)

    let plan = try planTrainReleaseUpdate(release: metadata, running: running, holding: base)
    XCTAssertEqual(
      plan,
      TrainReleaseUpdatePlan(
        targetSlot: .b, targetVolumeReplaceable: true, path: .liveActivation,
        download: TrainReleaseDownloadPlan(
          edition: .delta(from: base), image: delta, usedWholeImageFallback: false)))
  }

  func testUpdatePlanDerivesWholeReplacementRefusalFromTheRunningImageSlot() throws {
    let previous = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 4))
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let window = try XCTUnwrap([previous, train].withUnsafeBufferPointer { TrainWindow(history: $0) })
    let metadata = TrainReleaseMetadata(
      train: train, securityVersion: 7, kernelArchitecture: .aarch64,
      systemRoot: sha256([3]), kernelDigest: sha256([4]), systemCallTable: sha256([5]),
      packageDigest: sha256([6]), packageBytes: 7, kernelChanged: true,
      firmwareChanged: false, tarbootChanged: false, trainWindow: window,
      editions: [TrainReleaseEdition(baseRoot: .zero, imageSize: 100, imageDigest: sha256([1]))])
    var running = RunningSystem(
      train: previous, slot: .a, kernelDigest: sha256([4]),
      systemCallTable: sha256([5]), softRebootAvailable: true)
    running.imageSlot = .b

    XCTAssertThrowsError(
      try planTrainReleaseUpdate(release: metadata, running: running, holding: baseRoot(99))
    ) { error in
      XCTAssertEqual(error as? TrainReleaseDownloadPlanningError, .systemImageInUse)
    }
  }

  func testUpdatePlanRefusesAReleaseThatIsNotNewerBeforeOfferingIt() throws {
    let previous = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 4))
    let train = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 11, week: 1))
    let window = try XCTUnwrap([previous, train].withUnsafeBufferPointer { TrainWindow(history: $0) })
    let metadata = TrainReleaseMetadata(
      train: train, securityVersion: 7, kernelArchitecture: .aarch64,
      systemRoot: sha256([3]), kernelDigest: sha256([4]), systemCallTable: sha256([5]),
      packageDigest: sha256([6]), packageBytes: 7, kernelChanged: true,
      firmwareChanged: false, tarbootChanged: false, trainWindow: window,
      editions: [TrainReleaseEdition(baseRoot: .zero, imageSize: 100, imageDigest: sha256([1]))])
    let running = RunningSystem(
      train: train, slot: .a, kernelDigest: sha256([4]),
      systemCallTable: sha256([5]), softRebootAvailable: true)

    XCTAssertThrowsError(
      try planTrainReleaseUpdate(release: metadata, running: running, holding: nil)
    ) { error in
      XCTAssertEqual(error as? TrainReleaseUpdatePlanningError, .trainNotNewer)
    }
  }

  func testMaximumEditionMetadataAndUpdatePlanBenchmark() throws {
    let bases = try (1...52).map { index in baseRoot(try XCTUnwrap(UInt8(exactly: index))) }
    let (archive, root) = try packFixture(editionBases: bases)
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }

    let start = Date()
    let emitted = try emitTrainReleaseMetadata(package: archive, output: output)
    let decoded = try verifyTrainReleaseMetadata(path: output)
    let runningTrain = try XCTUnwrap(TarwinTrainVersion(year: 26, month: 10, week: 4))
    let running = RunningSystem(
      train: runningTrain, slot: .a, kernelDigest: sha256([8]),
      systemCallTable: sha256([9]), softRebootAvailable: true)
    var plannedBytes: UInt64 = 0
    for _ in 0..<256 {
      for base in bases {
        let plan = try planTrainReleaseUpdate(release: decoded, running: running, holding: base)
        plannedBytes &+= plan.download.image.imageSize
      }
    }
    let elapsed = Date().timeIntervalSince(start)
    print(
      "TarwinPackaging metadata benchmark: \(decoded.editions.count) editions emitted, decoded "
        + "and update-planned \(256 * bases.count) times in \(elapsed) s")
    XCTAssertEqual(decoded, emitted)
    XCTAssertEqual(decoded.editions.count, trainReleaseMetadataMaximumEditions)
    XCTAssertGreaterThan(plannedBytes, 0)
  }

  func testEmissionRefusesACorruptArchive() throws {
    let (archive, root) = try packFixture()
    defer {
      try? FileManager.default.removeItem(atPath: archive)
      try? FileManager.default.removeItem(at: root)
    }
    guard var bytes = FileManager.default.contents(atPath: archive).map({ [UInt8]($0) }) else {
      throw FixtureFailure.invalid
    }
    bytes[bytes.count - trainPackageTrailerBytes - 1] ^= 0xFF
    let copy = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: copy) }
    try Data(bytes).write(to: URL(fileURLWithPath: copy), options: .atomic)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path
    defer { try? FileManager.default.removeItem(atPath: output) }
    XCTAssertThrowsError(try emitTrainReleaseMetadata(package: copy, output: output)) { error in
      guard case TrainReleaseMetadataError.archiveUnverified = error else {
        return XCTFail("expected archiveUnverified, got \(error)")
      }
    }
  }
}
