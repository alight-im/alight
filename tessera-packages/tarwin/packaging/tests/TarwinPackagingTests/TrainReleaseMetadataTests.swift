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
  baseRoot: Digest256, targetRoot: Digest256, imageSize: UInt64, imageDigest: Digest256
) throws -> [UInt8] {
  let window = TrainWindow(first: train)
  let kernelDigest = try XCTUnwrap(bootSet.withUnsafeBytes { kernelImageDigest(ofBootSet: $0) })
  let manifest = TrainManifest(
    window: window, slot: slot, kernelChanged: true, firmwareChanged: false,
    tarbootChanged: false, securityVersion: 7, bootSetSize: UInt64(bootSet.count),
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
  architectureB: KernelImageArchitecture = .aarch64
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
      imageSize: UInt64(image.count), imageDigest: sha256(image))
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
        imageSize: UInt64(delta.count), imageDigest: sha256(delta))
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
