import Tarboot
import TarbootSet
import TarwinImage
import TarwinImageLink
import Testing

private let compositionTrain = KernelImageVersion(year: 26, month: 11, week: 1)
private let compositionDriverPath = "drivers/nvme"

private func compositionImage(_ role: ImageRole) throws -> [UInt8] {
  var link = StaticLink(architecture: .aarch64)
  link.relocatedSlots = 64
  var metadata = KernelImageMetadata.baseline(
    .aarch64, buildTrain: compositionTrain, tirVersion: compositionTrain,
    expiryTrain: compositionTrain)!
  metadata.role = role
  return try linkKernelImage(link.bytes(), architecture: .aarch64, metadata: metadata).bytes
}

private func compositionMembers(driver: [UInt8]? = nil) throws -> [BootSetMember] {
  let configuration =
    "{\"flags\":[\"debug\"],\"kernelOptions\":[0,1,4],\"securityVersion\":3,\"slot\":\"A\"}"
  let driverBytes: [UInt8]
  if let driver {
    driverBytes = driver
  } else {
    driverBytes = try compositionImage(.driver)
  }
  return [
    BootSetMember(path: compositionDriverPath, bytes: driverBytes),
    BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
    BootSetMember(path: "LibTessera", bytes: try compositionImage(.systemFramework)),
    BootSetMember(path: "devicekit.manager", bytes: try compositionImage(.systemExecutable)),
    BootSetMember(path: "tessera.init", bytes: try compositionImage(.systemExecutable)),
    BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
    BootSetMember(path: "kernel", bytes: try compositionImage(.kernel)),
  ]
}

private func signedCompositionImage(_ bytes: [UInt8], role: ImageRole) throws -> [UInt8] {
  let chain = try testChain().chain
  let prepared = try prepareImageSignature(bytes, architecture: .aarch64, role: role, chain: chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

private func signedCompositionMembers() throws -> [BootSetMember] {
  try compositionMembers().map { member in
    let role: ImageRole?
    switch member.path {
    case "kernel": role = .kernel
    case "tessera.init", "devicekit.manager": role = .systemExecutable
    case "LibTessera": role = .systemFramework
    case compositionDriverPath: role = .driver
    default: role = nil
    }
    guard let role else { return member }
    return BootSetMember(
      path: member.path, bytes: try signedCompositionImage(member.bytes, role: role))
  }
}

@Suite struct BootSetCompositionTests {
  /// Composition is a reproducible artifact boundary: input member order is
  /// not artifact order, and the bytes returned have already passed the
  /// inventory and native-image proof a consumer verification repeats.
  @Test func compositionIsInputOrderIndependentAndAlreadyVerified() throws {
    let members = try compositionMembers()
    let forward = try composeBootSetArtifact(
      members, architecture: .aarch64, driverNames: [compositionDriverPath],
      requiringSignatures: false)
    let reversed = try composeBootSetArtifact(
      members.reversed(), architecture: .aarch64, driverNames: [compositionDriverPath],
      requiringSignatures: false)
    let verified = try verifyBootSetArtifact(
      forward.archive, architecture: .aarch64, driverNames: [compositionDriverPath])
    let transcript = try prepareBootSetDetachedSignature(
      archive: forward.archive, chain: testChain().chain).message
    #expect(
      forward.archive == reversed.archive && forward.verification == verified
        && verified.kernel.signed == false && verified.driverCount == 1
        && verified.archiveBLAKE3Digest == Array(transcript.suffix(32)))
  }

  /// The producer's container checks do not know image roles, so composition
  /// must not emit an archive whose driver member is the wrong native role.
  @Test func wrongDriverRoleIsRejectedDuringComposition() throws {
    let members = try compositionMembers(driver: compositionImage(.systemExecutable))
    #expect(
      throws: BootSetCompositionRejection.verification(
        .image(member: compositionDriverPath, rejection: .roleMismatch(profile: 1, kind: 0))))
    {
      try composeBootSetArtifact(
        members, architecture: .aarch64, driverNames: [compositionDriverPath],
        requiringSignatures: false)
    }
  }

  /// Production composition defaults to signed artifacts: a structurally
  /// valid unsigned bring-up image is still not release evidence.
  @Test func productionCompositionRefusesUnsignedNativeImages() throws {
    #expect(throws: BootSetCompositionRejection.unsignedImage("kernel")) {
      try composeBootSetArtifact(
        compositionMembers(), architecture: .aarch64, driverNames: [compositionDriverPath])
    }
  }

  /// The signed production path is not merely the absence of the unsigned
  /// refusal: every member's hybrid proof verifies and remains the proof the
  /// composed archive carries.
  @Test func productionCompositionAdmitsValidlySignedNativeImages() throws {
    let composition = try composeBootSetArtifact(
      signedCompositionMembers(), architecture: .aarch64, driverNames: [compositionDriverPath])
    let verification = composition.verification
    #expect(
      verification.kernel.signed && verification.initProcess.signed
        && verification.deviceKitManager.signed && verification.libTessera.signed
        && verification.drivers.allSatisfy(\.signed))
  }

  /// A configuration emitted by the canonical producer is not merely
  /// parseable in isolation: the archive packer and independent verification
  /// consume it as boot authority inside a complete boot set.
  @Test func producedConfigurationComposesIntoAVerifiedBootSet() throws {
    let kernelOptions = [
      BootCommandOptionBit.suppressBootSplash, .suppressEarlyConsole, .extendedStartupChecks,
    ].reduce(UInt64(0)) { $0 | (UInt64(1) << $1.rawValue) }
    let produced = try produceBootConfiguration(
      slot: .a, flags: ["debug"], kernelOptions: kernelOptions, securityVersion: 3,
      signer: .tesseraRelease)
    var members = try compositionMembers()
    let configurationIndex = try #require(members.firstIndex(where: { $0.path == "boot.json" }))
    members[configurationIndex] = BootSetMember(path: "boot.json", bytes: produced.bytes)
    let composition = try composeBootSetArtifact(
      members, architecture: .aarch64, driverNames: [compositionDriverPath],
      requiringSignatures: false)
    #expect(
      composition.verification.kernelOptions == produced.configuration.kernelOptions
        && composition.verification.slot == produced.configuration.slot
        && composition.verification.flags == produced.configuration.flags)
  }
}
