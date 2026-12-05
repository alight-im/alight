import Foundation
import TarbootSet
import TarwinImage
import TarwinImageHost
import TarwinImageLink
import Testing

private let fileCompositionTrain = KernelImageVersion(year: 26, month: 11, week: 1)
private let fileCompositionDriverPath = "drivers/nvme"

private func fileCompositionImage(_ role: ImageRole) throws -> [UInt8] {
  var link = StaticLink(architecture: .aarch64)
  link.relocatedSlots = 64
  var metadata = KernelImageMetadata.baseline(
    .aarch64, buildTrain: fileCompositionTrain, tirVersion: fileCompositionTrain,
    expiryTrain: fileCompositionTrain)!
  metadata.role = role
  return try linkKernelImage(link.bytes(), architecture: .aarch64, metadata: metadata).bytes
}

private func signedFileCompositionImage(_ bytes: [UInt8], role: ImageRole) throws -> [UInt8] {
  let chain = try testChain().chain
  let prepared = try prepareImageSignature(bytes, architecture: .aarch64, role: role, chain: chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

private func fileCompositionMembers(signed: Bool) throws -> [BootSetMember] {
  let configuration =
    "{\"flags\":[\"debug\"],\"kernelOptions\":[0,1,4],\"securityVersion\":3,\"slot\":\"A\"}"
  func image(_ role: ImageRole) throws -> [UInt8] {
    let linked = try fileCompositionImage(role)
    return signed ? try signedFileCompositionImage(linked, role: role) : linked
  }
  return [
    BootSetMember(path: fileCompositionDriverPath, bytes: try image(.driver)),
    BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
    BootSetMember(path: "LibTessera", bytes: try image(.systemFramework)),
    BootSetMember(path: "devicekit.manager", bytes: try image(.systemExecutable)),
    BootSetMember(path: "tessera.init", bytes: try image(.systemExecutable)),
    BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
    BootSetMember(path: "kernel", bytes: try image(.kernel)),
  ]
}

private final class CompositionDirectory {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-compose-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: url)
  }

  /// Write the members in input order, returning their file-backed form.
  func write(_ members: [BootSetMember]) throws -> [BootSetFileMember] {
    try members.map { member in
      let file = url.appendingPathComponent(UUID().uuidString)
      try Data(member.bytes).write(to: file)
      return BootSetFileMember(path: member.path, file: file.path)
    }
  }

  var destination: String {
    url.appendingPathComponent("boot-set.tira").path
  }

  func fileExists(_ path: String) -> Bool {
    FileManager.default.fileExists(atPath: path)
  }

  func bytes(_ path: String) throws -> [UInt8] {
    [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
  }
}

@Suite struct BootSetFileCompositionTests {
  /// The streamed artifact is byte-identical to the in-memory composition of
  /// the same members: file backing changes residency, never the canonical
  /// archive bytes, and the returned proof matches an independent
  /// verification of the installed file.
  @Test func streamedCompositionMatchesInMemoryArtifactBytes() throws {
    let directory = try CompositionDirectory()
    let members = try fileCompositionMembers(signed: false)
    let files = try directory.write(members)
    let destination = directory.destination
    let verification = try composeBootSetArtifactFiles(
      files, architecture: .aarch64, driverNames: [fileCompositionDriverPath],
      requiringSignatures: false, to: destination)
    let memory = try composeBootSetArtifact(
      members, architecture: .aarch64, driverNames: [fileCompositionDriverPath],
      requiringSignatures: false)
    let installed = try directory.bytes(destination)
    let reproof = try verifyBootSetArtifact(
      installed, architecture: .aarch64, driverNames: [fileCompositionDriverPath])
    #expect(installed == memory.archive && verification == reproof)
  }

  /// A composition refused by the independent verification never installs an
  /// artifact: neither the destination nor the packing temporary survives.
  @Test func refusedCompositionLeavesNoDestination() throws {
    let directory = try CompositionDirectory()
    var members = try fileCompositionMembers(signed: false)
    if let index = members.firstIndex(where: { $0.path == fileCompositionDriverPath }) {
      members[index] = BootSetMember(
        path: fileCompositionDriverPath, bytes: try fileCompositionImage(.systemExecutable))
    }
    let files = try directory.write(members)
    let destination = directory.destination
    #expect(throws: BootSetCompositionRejection.self) {
      try composeBootSetArtifactFiles(
        files, architecture: .aarch64, driverNames: [fileCompositionDriverPath],
        requiringSignatures: false, to: destination)
    }
    #expect(!directory.fileExists(destination))
  }

  /// Production file composition enforces the same signed-artifact boundary
  /// as the in-memory form: unsigned bring-up members never install, signed
  /// members do.
  @Test func productionCompositionRequiresSignedMembers() throws {
    let directory = try CompositionDirectory()
    let unsigned = try directory.write(fileCompositionMembers(signed: false))
    let unsignedDestination = directory.destination
    #expect(throws: BootSetCompositionRejection.unsignedImage("kernel")) {
      try composeBootSetArtifactFiles(
        unsigned, architecture: .aarch64, driverNames: [fileCompositionDriverPath],
        to: unsignedDestination)
    }
    #expect(!directory.fileExists(unsignedDestination))

    let signed = try directory.write(fileCompositionMembers(signed: true))
    let signedDestination = directory.url.appendingPathComponent("signed.tira").path
    let verification = try composeBootSetArtifactFiles(
      signed, architecture: .aarch64, driverNames: [fileCompositionDriverPath],
      to: signedDestination)
    #expect(
      verification.kernel.signed && verification.drivers.allSatisfy(\.signed)
        && directory.fileExists(signedDestination))
  }

  /// A member path that names no readable file is exact refusal evidence,
  /// and the partial archive never reaches the destination.
  @Test func missingMemberFileIsRefusedWithoutArtifact() throws {
    let directory = try CompositionDirectory()
    var files = try directory.write(fileCompositionMembers(signed: false))
    files.append(
      BootSetFileMember(
        path: "dtoverlays/overlay0", file: directory.url.appendingPathComponent("absent").path))
    let destination = directory.destination
    #expect(throws: BootSetCompositionRejection.self) {
      try composeBootSetArtifactFiles(
        files, architecture: .aarch64, driverNames: [fileCompositionDriverPath],
        requiringSignatures: false, to: destination)
    }
    #expect(!directory.fileExists(destination))
  }

  /// Composing over an existing archive replaces it atomically with the new
  /// verified artifact rather than refusing or mixing bytes.
  @Test func compositionReplacesExistingDestination() throws {
    let directory = try CompositionDirectory()
    let files = try directory.write(fileCompositionMembers(signed: false))
    let destination = directory.destination
    try Data([UInt8](repeating: 0xFF, count: 64))
      .write(to: URL(fileURLWithPath: destination))
    let verification = try composeBootSetArtifactFiles(
      files, architecture: .aarch64, driverNames: [fileCompositionDriverPath],
      requiringSignatures: false, to: destination)
    let installed = try directory.bytes(destination)
    let reproof = try verifyBootSetArtifact(
      installed, architecture: .aarch64, driverNames: [fileCompositionDriverPath])
    #expect(UInt64(installed.count) == verification.archiveBytes && reproof == verification)
  }
}
