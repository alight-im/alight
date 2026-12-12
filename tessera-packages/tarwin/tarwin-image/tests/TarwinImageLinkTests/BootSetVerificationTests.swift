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
  _ role: ImageRole, metadataSections: [(name: String, content: [UInt8])] = [],
  trapTable: Bool = false,
  metadataMutation: (inout KernelImageMetadata) -> Void = { _ in }
) throws -> [UInt8] {
  var link = StaticLink(architecture: .aarch64)
  link.relocatedSlots = 64
  link.metadataSections = metadataSections
  if trapTable {
    func put32(_ value: UInt32, into bytes: inout [UInt8], at: Int) {
      for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }
    func put16(_ value: UInt16, into bytes: inout [UInt8], at: Int) {
      bytes[at] = UInt8(value & 0xff)
      bytes[at + 1] = UInt8(value >> 8)
    }
    var code = [UInt8](repeating: 0, count: 256)
    var table = [UInt8](repeating: 0, count: 4)
    put32(2, into: &table, at: 0)
    for (index, entry) in [16, 32].enumerated() {
      let trapCode = UInt16(index + 1)
      put32(0xd420_0000 | (UInt32(trapCode) << 5), into: &code, at: entry)
      let at = table.count
      table += [UInt8](repeating: 0, count: 8)
      put32(UInt32(link.codeAt) + UInt32(entry), into: &table, at: at)
      put16(trapCode, into: &table, at: at + 4)
    }
    link.code = code
    link.extraSection = (".tirtrap", 2)
    link.extraSectionAddress = link.readOnlyAt + UInt64(link.readOnlyBytes)
    link.extraSectionContent = table
  }
  var metadata = KernelImageMetadata.baseline(
    .aarch64, buildTrain: bootSetTrain, tirVersion: bootSetTrain,
    expiryTrain: bootSetTrain)!
  metadata.role = role
  metadataMutation(&metadata)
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

private func verificationBaselineFeatures() throws -> [UInt8] {
  var features = [UInt8](
    repeating: 0,
    count: Tarboot.baselineCPUFeatureSetByteCount(KernelImageArchitecture.aarch64.machine))
  let written = features.withUnsafeMutableBytes {
    Tarboot.writeBaselineCPUFeatureSet(KernelImageArchitecture.aarch64.machine, into: $0)
  }
  try #require(written == features.count)
  return features
}

private func verificationMachineEvidence(
  currentTrain: Tarboot.LoaderTrainVersion? = nil, processVScale: UInt8? = nil,
  architectureBaselineSupported: Bool = true
) throws -> BootSetMachineEvidence {
  let train: Tarboot.LoaderTrainVersion
  if let currentTrain {
    train = currentTrain
  } else {
    train = Tarboot.LoaderTrainVersion(year: 26, month: 11, week: 1)!
  }
  return BootSetMachineEvidence(
    currentTrain: train,
    architectureBaselineSupported: architectureBaselineSupported,
    trustedFeatures: try verificationBaselineFeatures(),
    processVScale: processVScale
      ?? Tarboot.bootVectorScale(machine: KernelImageArchitecture.aarch64.machine))
}

private func authenticateVerificationBootSet(_ bytes: [UInt8]) -> AuthenticatedBootSet? {
  bytes.withUnsafeBytes { raw in
    let archive = VerificationArchiveBytes(bytes: raw)
    let name = Array(bootDriverPath.utf8)
    return name.withUnsafeBytes { driver in
      [driver].withUnsafeBufferPointer { drivers in
        var scratch = [UInt8](repeating: 0, count: 4096)
        var digestScratch = BootBlake3Scratch()
        return scratch.withUnsafeMutableBytes { scratchBytes in
          switch authenticateBootSetWithBlake3(
            archive: archive, driverNames: drivers, scratch: scratchBytes,
            digestScratch: &digestScratch,
            allowedKernelOptions: { UInt64.max },
            flagBit: { _ in 0 },
            archiveSignature: { _ in true })
          {
          case .authenticated(let bootSet):
            return bootSet
          case .refused:
            return nil
          }
        }
      }
    }
  }
}

private func tarbootNativeAdmission(
  _ bootSet: AuthenticatedBootSet, archiveBytes: [UInt8], evidence: BootSetMachineEvidence
) -> BootSetNativeImageAdmission {
  archiveBytes.withUnsafeBytes { archive in
    evidence.trustedFeatures.withUnsafeBytes { trusted in
      admitBootSetNativeImages(
        bootSet, in: archive, machine: KernelImageArchitecture.aarch64.machine,
        currentTrain: evidence.currentTrain,
        trustedFeatures: trusted, processVScale: evidence.processVScale,
        standardInstallation: true, developerMode: false,
        nativeImageAdmission: { _, _, _ in .tesseraRelease })
    }
  }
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

func signVerificationImage(_ bytes: [UInt8], role: ImageRole) throws -> [UInt8] {
  let prepared = try prepareImageSignature(
    bytes, architecture: .aarch64, role: role, chain: testChain().chain)
  let proof = testSignatures(prepared.message)
  return try completeImageSignature(
    prepared, ed25519: proof.ed25519, mldsa65: proof.mldsa65)
}

func verificationBootSet(
  driver: [UInt8]? = nil, configuration: String = verificationBootConfiguration,
  kernel kernelOverride: [UInt8]? = nil,
  initProcess initOverride: [UInt8]? = nil,
  deviceKitManager deviceKitOverride: [UInt8]? = nil,
  libTessera libTesseraOverride: [UInt8]? = nil,
  extraMembers: [BootSetMember] = [],
  signed: Bool = false,
  unvalidatedArchive: Bool = false
) throws -> (archive: [UInt8], kernel: [UInt8]) {
  func member(_ override: [UInt8]?, _ role: ImageRole) throws -> [UInt8] {
    let unsigned = try override ?? bootSetImage(role)
    return signed ? try signVerificationImage(unsigned, role: role) : unsigned
  }
  let kernel = try member(kernelOverride, .kernel)
  let initImage = try member(initOverride, .systemExecutable)
  let deviceKitImage = try member(deviceKitOverride, .systemExecutable)
  let libTesseraImage = try member(libTesseraOverride, .systemFramework)
  let driverImage = try member(driver, .driver)
  let members = [

      BootSetMember(path: "kernel", bytes: kernel),
      BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
      BootSetMember(path: "tessera.init", bytes: initImage),
      BootSetMember(path: "devicekit.manager", bytes: deviceKitImage),
      BootSetMember(path: "LibTessera", bytes: libTesseraImage),
      BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
      BootSetMember(path: bootDriverPath, bytes: driverImage),
    ] + extraMembers
  let archive = unvalidatedArchive
    ? try packBootSetArchive(members)
    : try packCompleteBootSetArchive(members, driverNames: [bootDriverPath])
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
    let archive = try verificationBootSet(
      configuration: configuration, unvalidatedArchive: true).archive
    #expect(
      throws: BootSetVerificationRejection.inventory(.debugOnlyKernelOptionsOnNonDebugImage)
    ) {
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

  /// Independent machine evidence extends the artifact proof in the same
  /// direction tarboot takes it: every early native image agrees with the
  /// production admission primitive, and the kernel additionally passes its
  /// exact-train target evidence. Verification records that this stronger
  /// machine question was asked rather than silently treating architecture
  /// matching as device admission.
  @Test func machineAdmissionAdmitsTheSameNativeImagesAsTarboot() throws {
    let fixture = try verificationBootSet(signed: true)
    let evidence = try verificationMachineEvidence()
    let verified = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
      machineEvidence: evidence)
    let bootSet = try #require(authenticateVerificationBootSet(fixture.archive))
    #expect(
      verified.machineAdmitted
        && tarbootNativeAdmission(bootSet, archiveBytes: fixture.archive, evidence: evidence)
          == .admitted)
  }

  /// Machine admission is production boot evidence rather than a loose CPU
  /// compatibility check. An unsigned bring-up archive can still pass ordinary
  /// artifact verification, but tarboot's signed-native structural boundary is
  /// explicit when independent machine admission is requested.
  @Test func unsignedBringUpImagesAreNotMachineAdmissionEvidence() throws {
    let fixture = try verificationBootSet()
    let evidence = try verificationMachineEvidence()
    #expect(
      throws: BootSetVerificationRejection.machineAdmission(
        member: "tessera.init",
        failure: .nativeImage(.structuralInspection(.initProcess, .missingSignature))))
    {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
        machineEvidence: evidence)
    }
  }

  /// CPU-feature refusal is parity evidence, not merely a verifier opinion:
  /// the driver that explicitly requires a feature absent from the trusted
  /// complete-machine intersection is the first failure in both this package
  /// and tarboot's production boot-set admission, with the same role payload.
  @Test func unsupportedDriverFeatureMatchesTarbootAdmissionRefusal() throws {
    let driver = try bootSetImage(.driver) { metadata in
      metadata.target = "aarch64.v86"
      metadata.features = [
        "aes", "bf16", "bti", "crc", "dotprod", "fcma", "fhm", "flagm", "flagm2",
        "fp16", "frintts", "i8mm", "jscvt", "lse", "lse2", "pauth", "pmull", "rcpc",
        "rcpc2", "rdm", "sb", "sha1", "sha2", "sha3", "sha512", "ssbs",
      ]
    }
    let fixture = try verificationBootSet(driver: driver, signed: true)
    let evidence = try verificationMachineEvidence()
    #expect(
      throws: BootSetVerificationRejection.machineAdmission(
        member: bootDriverPath,
        failure: .nativeImage(.unsupportedCPUFeature(.bootDriver(0)))))
    {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
        machineEvidence: evidence)
    }
    let bootSet = try #require(authenticateVerificationBootSet(fixture.archive))
    #expect(
      tarbootNativeAdmission(bootSet, archiveBytes: fixture.archive, evidence: evidence)
        == .refused(.unsupportedCPUFeature(.bootDriver(0))))
  }

  /// A kernel is not reusable native code across TIR trains. The artifact
  /// may remain structurally valid, but machine admission refuses it when
  /// the independently supplied current train is not the train note's exact
  /// kernel TIR version.
  @Test func kernelFromAnotherTrainIsRefusedByMachineAdmission() throws {
    let laterTrain = Tarboot.LoaderTrainVersion(year: 26, month: 11, week: 2)!
    func validAtLaterTrain(_ role: ImageRole) throws -> [UInt8] {
      try bootSetImage(role) { metadata in
        metadata.expiryTrain = KernelImageVersion(year: 26, month: 11, week: 2)
      }
    }
    // The deterministic early-image order runs before the kernel. Keep every
    // non-kernel member inside the later train window so the first refusal is
    // the kernel evidence this test isolates.
    let fixture = try verificationBootSet(
      driver: validAtLaterTrain(.driver),
      initProcess: validAtLaterTrain(.systemExecutable),
      deviceKitManager: validAtLaterTrain(.systemExecutable),
      libTessera: validAtLaterTrain(.systemFramework), signed: true)
    let evidence = try verificationMachineEvidence(currentTrain: laterTrain)
    #expect(
      throws: BootSetVerificationRejection.machineAdmission(
        member: "kernel", failure: .kernel(.builtForAnotherTrain)))
    {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
        machineEvidence: evidence)
    }
  }

  /// Early-process train evidence is part of tarboot's machine-time boundary
  /// rather than a launch-time surprise: a build after the independently
  /// supplied current train and an expiry before it both refuse the first
  /// early image in deterministic boot order, exactly as the production
  /// boot-set admission primitive does.
  @Test func earlyImageTrainEvidenceMatchesTarbootAdmissionRefusal() throws {
    let laterBuild = try bootSetImage(.systemExecutable) { metadata in
      metadata.buildTrain = KernelImageVersion(year: 26, month: 11, week: 3)
      metadata.expiryTrain = KernelImageVersion(year: 26, month: 11, week: 4)
    }
    for (initImage, memberFailure) in [
      (
        laterBuild,
        BootSetNativeImageRefusal.builtForAnotherTrain(.initProcess)
      ),
      (
        try bootSetImage(.systemExecutable),
        BootSetNativeImageRefusal.deliveryUnitExpired(.initProcess)
      ),
    ] {
      let fixture = try verificationBootSet(initProcess: initImage, signed: true)
      let laterTrain = Tarboot.LoaderTrainVersion(year: 26, month: 11, week: 2)!
      let evidence = try verificationMachineEvidence(currentTrain: laterTrain)
      #expect(
        throws: BootSetVerificationRejection.machineAdmission(
          member: "tessera.init", failure: .nativeImage(memberFailure)))
      {
        try verifyBootSetArtifact(
          fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
          machineEvidence: evidence)
      }
      let bootSet = try #require(authenticateVerificationBootSet(fixture.archive))
      #expect(
        tarbootNativeAdmission(bootSet, archiveBytes: fixture.archive, evidence: evidence)
          == .refused(memberFailure))
    }
  }

  /// Architecture baseline support is independent machine evidence, not a
  /// feature-name merge. A negative answer reaches the kernel after every
  /// early image has passed and refuses the exact measured-installation cause.
  @Test func unsupportedArchitectureBaselineRefusesTheKernel() throws {
    let fixture = try verificationBootSet(signed: true)
    let evidence = try verificationMachineEvidence(architectureBaselineSupported: false)
    #expect(
      throws: BootSetVerificationRejection.machineAdmission(
        member: "kernel", failure: .kernel(.architectureBaselineUnsupported)))
    {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
        machineEvidence: evidence)
    }
  }

  /// Fixed scalable-vector width is process-state evidence. When tarboot is
  /// being modelled at the wrong width, the first executable in deterministic
  /// boot order fails rather than the verifier comparing target text loosely
  /// or deferring the question to launch.
  @Test func incompatibleBootProcessVectorScaleRefusesTheFirstEarlyImage() throws {
    let fixture = try verificationBootSet(signed: true)
    let evidence = try verificationMachineEvidence(processVScale: 2)
    #expect(
      throws: BootSetVerificationRejection.machineAdmission(
        member: "tessera.init",
        failure: .nativeImage(.incompatibleProcessVScale(.initProcess))))
    {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
        machineEvidence: evidence)
    }
  }

  /// At the bounded maximum of sixteen boot drivers, machine admission adds
  /// no further archive-wide or member-extent copies. It reuses the exact
  /// member bytes already copied for image verification, so scaling by driver
  /// count remains the same bounded streaming pass shape as artifact proof.
  @Test func maximumDriverScaleMachineAdmissionAddsNoFurtherExtentCopies() throws {
    let driverNames = (0..<16).map { "drivers/d\($0)" }
    let driver = try signVerificationImage(try bootSetImage(.driver), role: .driver)
    var members = [
      BootSetMember(
        path: "kernel", bytes: try signVerificationImage(try bootSetImage(.kernel), role: .kernel)),
      BootSetMember(path: "boot.json", bytes: Array(verificationBootConfiguration.utf8)),
      BootSetMember(
        path: "tessera.init",
        bytes: try signVerificationImage(try bootSetImage(.systemExecutable), role: .systemExecutable)),
      BootSetMember(
        path: "devicekit.manager",
        bytes: try signVerificationImage(try bootSetImage(.systemExecutable), role: .systemExecutable)),
      BootSetMember(
        path: "LibTessera",
        bytes: try signVerificationImage(try bootSetImage(.systemFramework), role: .systemFramework)),
      BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
    ]
    for name in driverNames {
      members.append(BootSetMember(path: name, bytes: driver))
    }
    let archive = try packCompleteBootSetArchive(members, driverNames: driverNames)
    let unadmittedSource = BulkCountingArchiveBytes(bytes: archive)
    let unadmitted = try verifyBootSetArtifact(
      unadmittedSource, architecture: .aarch64, driverNames: driverNames)
    let admittedSource = BulkCountingArchiveBytes(bytes: archive)
    let admitted = try verifyBootSetArtifact(
      admittedSource, architecture: .aarch64, driverNames: driverNames,
      machineEvidence: verificationMachineEvidence())
    #expect(
      unadmitted.driverCount == 16 && admitted.machineAdmitted
        && admittedSource.extentCopies == unadmittedSource.extentCopies)
  }

  /// Independent protected-boot evidence composes tarboot's exact section
  /// 6.3/6.5 admission: equality with the anti-rollback floor is valid, the
  /// selected slot must be the configuration's slot, and verification records
  /// that this stronger question was asked rather than merely reporting the
  /// two artifact fields.
  @Test func protectedBootEvidenceAdmitsMatchingSlotAtTheSecurityFloor() throws {
    let fixture = try verificationBootSet()
    let evidence = BootSetBootAdmissionEvidence(selection: .slot(.a), securityFloor: 3)
    let verified = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
      bootAdmissionEvidence: evidence)
    #expect(verified.bootAdmissionEvidence == evidence && verified.slot == 0)
  }

  /// A boot set below the monotonic floor is rollback evidence even when its
  /// archive, configuration spelling, member digests and native images are
  /// otherwise valid. The refusal is tarboot's exact `.rollback` outcome.
  @Test func protectedBootEvidenceRefusesARollbackFloorAboveTheConfiguration() throws {
    let fixture = try verificationBootSet()
    #expect(throws: BootSetVerificationRejection.bootConfigurationAdmission(.rollback)) {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
        bootAdmissionEvidence: BootSetBootAdmissionEvidence(
          selection: .slot(.a), securityFloor: 4))
    }
  }

  /// Section 6.3 binds an archive to the exact slot protected state selected:
  /// a slot-A configuration is not boot evidence for slot B even when every
  /// byte authenticates.
  @Test func protectedBootEvidenceRefusesTheOtherSelectedSlot() throws {
    let fixture = try verificationBootSet()
    #expect(throws: BootSetVerificationRejection.bootConfigurationAdmission(.slotMismatch)) {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
        bootAdmissionEvidence: BootSetBootAdmissionEvidence(
          selection: .slot(.b), securityFloor: 3))
    }
  }

  /// Persistence uncertainty is not a positive or negative slot match. It is
  /// preserved as the exact protected-state refusal rather than coerced into
  /// either slot, so validation cannot turn uncertain storage into authority.
  @Test func uncertainProtectedSelectionRemainsSelectionUnavailable() throws {
    let fixture = try verificationBootSet()
    #expect(
      throws: BootSetVerificationRejection.bootConfigurationAdmission(.selectionUnavailable))
    {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
        bootAdmissionEvidence: BootSetBootAdmissionEvidence(
          selection: .persistenceUncertain, securityFloor: 3))
    }
  }

  /// A failed protected floor read is explicit negative evidence. Supplying
  /// it is stronger than omitting boot admission because verification must
  /// preserve tarboot's exact `.securityFloorUnavailable` refusal rather than
  /// silently weakening the question.
  @Test func unavailableSecurityFloorIsExactAdmissionFailureEvidence() throws {
    let fixture = try verificationBootSet()
    #expect(
      throws: BootSetVerificationRejection.bootConfigurationAdmission(.securityFloorUnavailable))
    {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath],
        bootAdmissionEvidence: BootSetBootAdmissionEvidence(
          selection: .slot(.a), securityFloor: nil))
    }
  }

  /// The archive path supplies LibTessera's policy identity, while the image
  /// supplies the singular executable interval section 10.1 later registers.
  /// Verification composes those two facts and reports a nonempty zero-based
  /// interval inside the same reservation extent the image proof measured.
  @Test func libTesseraCarriesTheSingularSystemCallInterval() throws {
    let fixture = try verificationBootSet()
    let verified = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    let interval = try #require(verified.libTessera.singularExecutableInterval)
    #expect(
      !interval.isEmpty && interval.upperBound <= verified.libTessera.imageExtentBytes)
  }

  /// Removing execute permission from LibTessera's only executable segment
  /// leaves a structurally plausible framework but destroys the system-call
  /// interval. The boot-set proof must refuse that exact member contract even
  /// when every archive digest and the generic image inspection still match.
  @Test func libTesseraWithoutAnExecutableIntervalIsNotBootSetEvidence() throws {
    let libTessera = try bootSetImage(.systemFramework)
    let invalid = try #require(
      restampUnsignedImageForValidationTests(libTessera) { bytes in
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int {
          var value = 0
          for index in 0..<4 { value |= Int(bytes[at + index]) << (index * 8) }
          return value
        }
        func u64(_ at: Int) -> Int {
          var value = 0
          for index in 0..<8 { value |= Int(bytes[at + index]) << (index * 8) }
          return value
        }
        let programsAt = u64(32)
        for index in 0..<u16(56) {
          let at = programsAt + index * 56
          guard at + 56 <= bytes.count, u32(at) == 1, u32(at + 4) & 1 != 0 else { continue }
          bytes[at + 4] = 4
          bytes[at + 5] = 0
          bytes[at + 6] = 0
          bytes[at + 7] = 0
          break
        }
      })
    let fixture = try verificationBootSet(libTessera: invalid)
    #expect(throws: BootSetVerificationRejection.invalidLibTesseraSystemCallInterval) {
      try verifyBootSetArtifact(
        fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    }
  }

  /// A system executable's startup ABI entry is artifact evidence: the fixed
  /// tag is checked before signature or boot-set composition, not discovered
  /// only after process installation. Corrupting that tag while honestly
  /// restamping note 1 makes the whole image fail independent verification.
  @Test func systemExecutableEntryMustBeTheStartupABITypeTag() throws {
    let executable = try bootSetImage(.systemExecutable)
    #expect(throws: Never.self) {
      try verifyImageArtifact(executable, architecture: .aarch64, role: .systemExecutable)
    }
    let invalid = try #require(
      restampUnsignedImageForValidationTests(executable) { bytes in
        var entry = 0
        for index in 0..<8 { entry |= Int(bytes[24 + index]) << (index * 8) }
        guard entry >= 4, entry < bytes.count else { return }
        bytes[entry - 4] ^= 1
      })
    #expect(throws: ImageVerificationRejection.notAnImage) {
      try verifyImageArtifact(invalid, architecture: .aarch64, role: .systemExecutable)
    }
  }

  /// The producer applies the same startup-entry proof before stamping a
  /// system executable. Corrupt source code therefore never becomes a
  /// well-formed artifact that independent verification would later reject.
  @Test func systemExecutableWithoutStartupPadNeverLeavesTheProducer() throws {
    var input = StaticLink(architecture: .aarch64).bytes()
    func inputU16(_ at: Int) -> Int { Int(input[at]) | Int(input[at + 1]) << 8 }
    func inputU64(_ at: Int) -> Int {
      var value = 0
      for index in 0..<8 { value |= Int(input[at + index]) << (index * 8) }
      return value
    }
    let inputEntry = inputU64(24)
    let sectionsAt = inputU64(40)
    for index in 0..<inputU16(60) {
      let section = sectionsAt + index * 64
      guard section + 64 <= input.count else { continue }
      let flags = inputU64(section + 8)
      guard flags & 4 != 0 else { continue }
      let address = inputU64(section + 16)
      let offset = inputU64(section + 24)
      guard inputEntry >= address + 4 else { continue }
      let tagAt = offset + (inputEntry - address) - 4
      guard tagAt < input.count else { continue }
      input[tagAt] ^= 1
      break
    }
    var metadata = KernelImageMetadata.baseline(
      .aarch64, buildTrain: bootSetTrain, tirVersion: bootSetTrain,
      expiryTrain: bootSetTrain)!
    metadata.role = .systemExecutable
    #expect(throws: KernelLinkError.rejectedByLoader) {
      try linkKernelImage(input, architecture: .aarch64, metadata: metadata)
    }
  }
}
