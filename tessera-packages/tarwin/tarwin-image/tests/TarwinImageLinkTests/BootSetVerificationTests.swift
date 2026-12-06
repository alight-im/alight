import KCore
import Tarboot
import TarbootSet
import TarwinImage
import TarwinImageLink
import TarwinLoader
import Testing

private let bootSetTrain = KernelImageVersion(year: 26, month: 11, week: 1)
private let verificationBootConfiguration =
  "{\"flags\":[\"debug\"],\"kernelOptions\":[0,1,4],\"securityVersion\":3,\"slot\":\"A\"}"
let bootDriverPath = "drivers/nvme"

func bootSetImage(
  _ role: ImageRole, metadataSections: [(name: String, content: [UInt8])] = []
) throws -> [UInt8] {
  var link = StaticLink(architecture: .aarch64)
  link.relocatedSlots = 64
  link.metadataSections = metadataSections
  var metadata = KernelImageMetadata.baseline(
    .aarch64, buildTrain: bootSetTrain, tirVersion: bootSetTrain,
    expiryTrain: bootSetTrain)!
  metadata.role = role
  return try linkKernelImage(link.bytes(), architecture: .aarch64, metadata: metadata).bytes
}

private func bootSetFinalizationEvidence() -> LoaderFinalizationEvidence {
  func cv(_ base: UInt32) -> BlakeCv {
    BlakeCv(
      w0: base, w1: base &+ 1, w2: base &+ 2, w3: base &+ 3,
      w4: base &+ 4, w5: base &+ 5, w6: base &+ 6, w7: base &+ 7)
  }
  return LoaderFinalizationEvidence(tvisaInput: cv(0x5100_0001), libtirrtBuild: cv(0x5200_0001))
}

private struct VerificationArchiveBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private final class BulkCountingArchiveBytes: BulkByteSource {
  let bytes: [UInt8]
  private(set) var extentCopies = 0

  init(bytes: [UInt8]) { self.bytes = bytes }

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }

  func bytesAt(_ offset: UInt64, count: Int) -> [UInt8]? {
    guard offset <= UInt64(bytes.count), count >= 0, UInt64(count) <= UInt64(bytes.count) - offset
    else { return nil }
    extentCopies += 1
    return Array(bytes[Int(offset)..<(Int(offset) + count)])
  }
}

func kernelOffset(in archive: [UInt8]) -> Int? {
  let member = archive.withUnsafeBytes { raw in
    Array("kernel".utf8).withUnsafeBytes { name in
      findBootMember(
        VerificationArchiveBytes(bytes: raw), name: VerificationArchiveBytes(bytes: name))
    }
  }
  guard member.validArchive, member.found, member.offset <= UInt64(Int.max) else { return nil }
  return Int(member.offset)
}

func verificationBootSet(
  driver: [UInt8]? = nil, configuration: String = verificationBootConfiguration,
  kernel kernelOverride: [UInt8]? = nil,
  initProcess initOverride: [UInt8]? = nil,
  deviceKitManager deviceKitOverride: [UInt8]? = nil,
  libTessera libTesseraOverride: [UInt8]? = nil
) throws -> (archive: [UInt8], kernel: [UInt8]) {
  let kernel = try kernelOverride ?? bootSetImage(.kernel)
  let archive = try packCompleteBootSetArchive(
    [
      BootSetMember(path: "kernel", bytes: kernel),
      BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
      BootSetMember(path: "tessera.init", bytes: initOverride ?? bootSetImage(.systemExecutable)),
      BootSetMember(
        path: "devicekit.manager", bytes: deviceKitOverride ?? bootSetImage(.systemExecutable)),
      BootSetMember(path: "LibTessera", bytes: libTesseraOverride ?? bootSetImage(.systemFramework)),
      BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
      BootSetMember(path: bootDriverPath, bytes: driver ?? bootSetImage(.driver)),
    ], driverNames: [bootDriverPath])
  return (archive, kernel)
}

@Suite struct BootSetVerificationTests {
  /// A complete archive is evidence only when tarboot's inventory and every
  /// native image role verify together under the target architecture.
  @Test func completeBootSetVerifiesInventoryAndEveryNativeImage() throws {
    let fixture = try verificationBootSet()
    let verified = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    let kernel = try verifyImageArtifact(fixture.kernel, architecture: .aarch64, role: .kernel)
    #expect(
      verified.archiveBytes == UInt64(fixture.archive.count) && verified.kernel == kernel
        && verified.driverCount == 1 && verified.drivers.count == 1
        && verified.slot == 0 && verified.flags == 1 && verified.kernelOptions == 0x13
        && verified.securityVersion == 3 && verified.systemRootHash.count == 32)
  }

  /// Byte-source verification is the same inventory and native-image proof
  /// as the in-memory convenience form, while borrowing the archive rather
  /// than requiring a second archive-sized resident copy.
  @Test func byteSourceVerificationMatchesTheInMemoryProof() throws {
    let fixture = try verificationBootSet()
    let streamed = try verifyBootSetArtifact(
      ArchiveArrayBytes(bytes: fixture.archive), architecture: .aarch64,
      driverNames: [bootDriverPath])
    let buffered = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    #expect(streamed == buffered)
  }

  /// A source with bulk extents uses them for every member digest, every
  /// native-image member and the whole-archive identity digest, while the
  /// proof remains the same inventory and signature evidence. The copy count
  /// is the bounded pass count rather than any per-byte cost: twelve member
  /// digest and native-image extent copies plus the archive's own 1 MiB
  /// digest extents.
  @Test func bulkByteSourcesSupplyMemberDigestsAndNativeImageExtents() throws {
    let fixture = try verificationBootSet()
    let source = BulkCountingArchiveBytes(bytes: fixture.archive)
    let streamed = try verifyBootSetArtifact(
      source, architecture: .aarch64, driverNames: [bootDriverPath])
    let buffered = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    let archiveDigestExtents = (fixture.archive.count - 1) / (1 << 20) + 1
    #expect(streamed == buffered && source.extentCopies == 12 + archiveDigestExtents)
  }

  /// Changing a member after packing is the exact member-digest refusal of
  /// the boot consumer, not an image-format accident.
  @Test func tamperedBootSetMemberFailsItsDigest() throws {
    var archive = try verificationBootSet().archive
    let verified = try verifyBootSetArtifact(
      archive, architecture: .aarch64, driverNames: [bootDriverPath])
    #expect(verified.kernel.buildID.count == 32)
    let offset = try #require(kernelOffset(in: archive))
    archive[offset] ^= 1
    #expect(throws: BootSetVerificationRejection.inventory(.digestInvalid(.kernel))) {
      try verifyBootSetArtifact(archive, architecture: .aarch64, driverNames: [bootDriverPath])
    }
  }

  /// Early-image roles are part of the boot-set contract: a driver member
  /// carrying a system executable is refused as that member.
  @Test func wrongNativeImageRoleIsRefusedAsTheDriverMember() throws {
    let fixture = try verificationBootSet(driver: bootSetImage(.systemExecutable))
    #expect(
      throws: BootSetVerificationRejection.image(
        member: bootDriverPath, rejection: .roleMismatch(profile: 1, kind: 0)))
    {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    }
  }

  /// Multiple bad members still fail in BO-034's deterministic admission
  /// order. Even when the driver is invalid as well, tessera.init is the
  /// first refusal because tarboot validates it before DeviceKit manager,
  /// LibTessera and boot-device drivers.
  @Test func firstNativeImageRefusalFollowsTarbootAdmissionOrder() throws {
    let fixture = try verificationBootSet(
      driver: bootSetImage(.systemExecutable), initProcess: bootSetImage(.driver))
    #expect(
      throws: BootSetVerificationRejection.image(
        member: "tessera.init", rejection: .roleMismatch(profile: 2, kind: 3)))
    {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    }
  }

  /// Note 6 is valid image-format evidence outside the boot path, but a
  /// boot-set member must remain unfinalized native code. Archive validation
  /// refuses the exact member rather than silently widening boot authority.
  @Test func finalizedNativeImageIsNotABootSetMember() throws {
    let finalizedKernel = try finalizeNativeImage(
      bootSetImage(.kernel), architecture: .aarch64,
      evidence: bootSetFinalizationEvidence())
    let archive = try verificationBootSet(kernel: finalizedKernel).archive
    #expect(throws: BootSetVerificationRejection.finalizedNativeImage("kernel")) {
      try verifyBootSetArtifact(archive, architecture: .aarch64, driverNames: [bootDriverPath])
    }
  }

  /// Keeping the early console and verbose bootstrap detail exist only when
  /// the same signed configuration makes this a debug image; without that
  /// flag the artifact asks the kernel for a handoff it must refuse.
  @Test func debugOnlyKernelOptionsNeedTheDebugImageFlag() throws {
    let configuration =
      "{\"flags\":[],\"kernelOptions\":[2],\"securityVersion\":3,\"slot\":\"A\"}"
    let archive = try verificationBootSet(configuration: configuration).archive
    #expect(throws: BootSetVerificationRejection.debugKernelOptionsWithoutDebugImage) {
      try verifyBootSetArtifact(archive, architecture: .aarch64, driverNames: [bootDriverPath])
    }
  }

  /// The same debug-only effects are coherent artifact evidence when the
  /// signed configuration carries the debug-image flag.
  @Test func debugImageFlagAdmitsDebugKernelOptions() throws {
    let configuration =
      "{\"flags\":[\"debug\"],\"kernelOptions\":[2,3],\"securityVersion\":3,\"slot\":\"A\"}"
    let archive = try verificationBootSet(configuration: configuration).archive
    let verified = try verifyBootSetArtifact(
      archive, architecture: .aarch64, driverNames: [bootDriverPath])
    #expect(verified.flags == 1 && verified.kernelOptions == 0x0c)
  }

  /// Once the detached signature has authenticated, its enrolled signer
  /// class is the configuration policy: a device or developer root does not
  /// authorize the release signer's debug flag or any kernel option.
  @Test func authenticatedSignerClassBoundsConfigurationPolicy() throws {
    let archive = try verificationBootSet().archive
    #expect(throws: BootSetVerificationRejection.inventory(.malformed(.configuration))) {
      try verifyBootSetArtifact(
        archive, architecture: .aarch64, driverNames: [bootDriverPath],
        authenticatedSigner: .device)
    }
  }

  /// User-platform release authority admits the same assigned configuration
  /// effects as the Tessera release signer.
  @Test func userPlatformSignerAdmitsTheReleaseConfigurationPolicy() throws {
    let archive = try verificationBootSet().archive
    let verified = try verifyBootSetArtifact(
      archive, architecture: .aarch64, driverNames: [bootDriverPath],
      authenticatedSigner: .userPlatform)
    #expect(verified.flags == 1 && verified.kernelOptions == 0x13)
  }
}
