import Tarboot
import TarbootSet
import TarwinBoot
import TarwinImage
import TarwinImageLink
import TarwinImageStage
import Testing

private let stagingTrain = KernelImageVersion(year: 26, month: 11, week: 1)

private func stagingKernelImage() throws -> [UInt8] {
  var link = StaticLink(architecture: .aarch64)
  link.relocatedSlots = 64
  return try linkKernelImage(
    link.bytes(), architecture: .aarch64,
    metadata: KernelImageMetadata.baseline(
      .aarch64, buildTrain: stagingTrain, tirVersion: stagingTrain,
      expiryTrain: stagingTrain)!
  ).bytes
}

private func stagingBootSet(kernel: [UInt8]) throws -> [UInt8] {
  let configuration =
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":3,\"slot\":\"A\"}"
  return try packBootSetArchive([
    BootSetMember(path: "kernel", bytes: kernel),
    BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
    BootSetMember(path: "tessera.init", bytes: [1, 2, 3]),
    BootSetMember(path: "devicekit.manager", bytes: [4, 5]),
    BootSetMember(path: "LibTessera", bytes: [6, 7, 8]),
    BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
  ])
}

@Suite struct StagingArtifactTests {
  /// A staged boot set is evidence only when its kernel member is the image
  /// the staging tool installs; tarboot never measures one kernel and enters
  /// another.
  @Test func bootSetKernelMustBeTheStagedImage() throws {
    let kernel = try stagingKernelImage()
    let archive = try stagingBootSet(kernel: kernel)
    let staged = try StagedBootSet(archive: archive, kernelImage: kernel)
    #expect(staged.archive[staged.kernel].elementsEqual(kernel))

    var otherKernel = kernel
    otherKernel[otherKernel.count / 2] ^= 1
    #expect(throws: StagedBootSetRejection.kernelMismatch) {
      try StagedBootSet(archive: archive, kernelImage: otherKernel)
    }
  }

  /// The scan behind admission is tarboot's complete-archive scan and the
  /// fixed members prove their directory digests before any bytes are staged.
  @Test func incompleteOrTamperedBootSetsAreNotStaged() throws {
    let kernel = try stagingKernelImage()
    let archive = try stagingBootSet(kernel: kernel)
    let staged = try StagedBootSet(archive: archive, kernelImage: kernel)

    var damaged = archive
    damaged[staged.kernel.lowerBound] ^= 1
    #expect(throws: StagedBootSetRejection.digestInvalid("kernel")) {
      try StagedBootSet(archive: damaged, kernelImage: kernel)
    }

    let kernelOnly = try packBootSetArchive([BootSetMember(path: "kernel", bytes: kernel)])
    #expect(throws: StagedBootSetRejection.missingMember("boot.json")) {
      try StagedBootSet(archive: kernelOnly, kernelImage: kernel)
    }
  }

  /// A verified staged boot set hands the kernel the configuration tarboot
  /// would publish: its admitted option word and selected slot verbatim, and
  /// its debug-image security bit without disturbing the platform's other
  /// security evidence.
  @Test func verifiedBootSetConfigurationPopulatesTheHandoff() throws {
    let configuration =
      "{\"flags\":[],\"kernelOptions\":[4],\"securityVersion\":9,\"slot\":\"B\"}"
    let fixture = try verificationBootSet(configuration: configuration)
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    var initial = emptyBootInfo()
    initial.security = 1 | 2 | 8

    let handoff = bootInfoForVerifiedStagedBootSet(initial, bootSet: admitted)
    #expect(handoff.options == 0x10 && handoff.slot == 1 && handoff.security == (1 | 8))
  }

  /// A signed debug configuration sets the handoff's debug-image bit while
  /// preserving the platform security evidence around it.
  @Test func debugBootSetConfigurationSetsTheDebugHandoffBit() throws {
    let fixture = try verificationBootSet()
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    var initial = emptyBootInfo()
    initial.security = 1 | 8

    let handoff = bootInfoForVerifiedStagedBootSet(initial, bootSet: admitted)
    #expect(handoff.security == (1 | 2 | 8))
  }

  /// The installation's driver policy is part of staging admission: an
  /// archive carrying a boot driver cannot be staged as a driverless set.
  @Test func verifiedBootSetRequiresTheInstallationDriverPolicy() throws {
    let fixture = try verificationBootSet()
    #expect(throws: StagedBootSetRejection.self) {
      try VerifiedStagedBootSet(
        archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
        driverNames: [])
    }
  }

  /// The staged log is not a label-only artifact: the kernel consumer's own
  /// replay proves the exact archive and canonical configuration digests in
  /// PCR order over the bytes the handoff copies.
  @Test func measuredBootEventLogReplaysTheExactBootSetMeasurements() throws {
    let fixture = try verificationBootSet()
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    let log = try #require(stagedBootEventLog(admitted))
    let archiveDigest = try #require(
      fixture.archive.withUnsafeBytes { bootMeasurementSHA256($0) })
    let configurationBytes = Array(fixture.archive[admitted.staged.configuration])
    let configurationDigest = try #require(
      configurationBytes.withUnsafeBytes { bootMeasurementSHA256($0) })

    let replay = log.withUnsafeBytes {
      replayColdFirmwarePCRs(
        $0, archive: archiveDigest, configuration: configurationDigest, dedicatedBanks: false)
    }
    #expect(replay != nil && log.count == Int(socBootEventLogBytes(developerMode: false)))
  }

  /// Explicitly staged developer mode is measured exactly once behind the
  /// configuration, so its handoff evidence differs from a normal boot in
  /// the same way tarboot's TPM boot does.
  @Test func developerModeBootEventLogRecordsItsMeasuredStatement() throws {
    let fixture = try verificationBootSet()
    let admitted = try VerifiedStagedBootSet(
      archive: fixture.archive, kernelImage: fixture.kernel, architecture: .aarch64,
      driverNames: [bootDriverPath])
    let log = try #require(stagedBootEventLog(admitted, developerMode: true))

    let developerMode = log.withUnsafeBytes { eventLogDeveloperMode($0) }
    #expect(
      developerMode == true && log.count == Int(socBootEventLogBytes(developerMode: true)))
  }

  /// The staging layout owns the archive's whole final page, keeps optional
  /// firmware evidence disjoint behind it and only then places x64's tables.
  @Test func handoffLayoutOwnsWholeArtifactPagesInOrder() throws {
    let page = KernelImageArchitecture.x64.pageBytes
    let bootSetBytes = page + 1
    let layout = try #require(
      StagedHandoffLayout(
        architecture: .x64, pageBytes: page, bootSetBytes: bootSetBytes,
        eventLogBytes: 200, deviceTreeBytes: 100, dedicatedFirmwareStandin: true))

    #expect(layout.bootSetReservedBytes % page == 0)
    #expect(layout.bootSetReservedBytes >= bootSetBytes)
    #expect(layout.bootSetReservedBytes - bootSetBytes < page)
    let standin = try #require(layout.firmwareStandinOffset)
    #expect(standin == layout.bootSetOffset + layout.bootSetReservedBytes)
    #expect(layout.eventLogOffset == standin + page)
    #expect(layout.eventLogReservedBytes == page)
    #expect(layout.deviceTreeOffset == layout.eventLogOffset + page)
    #expect(layout.deviceTreeReservedBytes % page == 0)
    #expect(layout.deviceTreeReservedBytes >= 100)
    #expect(layout.deviceTreeReservedBytes - 100 < page)
    let tables = try #require(layout.architectureTableOffset)
    #expect(tables == layout.deviceTreeOffset + layout.deviceTreeReservedBytes)
    #expect(layout.bytes == tables + stagedX64IdentityTablePages * page)
    #expect(layout.pages * page == layout.bytes)
  }

  /// The historical empty boot set remains exactly one page and does not grow
  /// a second zero page: it is itself the firmware stand-in staged boots used.
  @Test func emptyBootSetKeepsTheExistingCompactLayout() throws {
    let page = KernelImageArchitecture.aarch64.pageBytes
    let layout = try #require(
      StagedHandoffLayout(
        architecture: .aarch64, pageBytes: page, bootSetBytes: page,
        eventLogBytes: 0, deviceTreeBytes: 40, dedicatedFirmwareStandin: false))

    #expect(layout.bootSetReservedBytes == page)
    #expect(layout.firmwareStandinOffset == nil)
    #expect(layout.eventLogReservedBytes == 0)
    #expect(layout.deviceTreeOffset == layout.bootSetOffset + page)
    #expect(layout.architectureTableOffset == nil)
  }

  /// The x64 transition map is exact: entered bytes translate to themselves,
  /// while memory outside them has no translation even when a coarse 2 MiB
  /// page would have rounded it in. A fully covered aligned 2 MiB run still
  /// uses one large page.
  @Test func x64IdentityTablesMapOnlyTheEnteredExtents() throws {
    let tableBase: UInt64 = 0x40_0000
    let handoff: Range<UInt64> = 0x10_0000..<0x10_3000
    let kernel: Range<UInt64> = 0x20_0000..<0x40_0000
    let tables = try #require(
      StagedX64IdentityTables(tableBase: tableBase, handoff: handoff, kernel: kernel))
    let addressMask: UInt64 = 0x000f_ffff_ffff_f000

    func entry(at physical: UInt64, index: UInt64) -> UInt64 {
      let at = Int(physical - tableBase + index * 8)
      var value: UInt64 = 0
      for byte in 0..<8 { value |= UInt64(tables.bytes[at + byte]) << (byte * 8) }
      return value
    }
    func translate(_ address: UInt64) -> UInt64? {
      let root = entry(at: tableBase, index: address >> 39 & 511)
      guard root & 1 != 0 else { return nil }
      let pointers = entry(at: root & addressMask, index: address >> 30 & 511)
      guard pointers & 1 != 0 else { return nil }
      let directory = entry(at: pointers & addressMask, index: address >> 21 & 511)
      guard directory & 1 != 0 else { return nil }
      if directory & 0x80 != 0 {
        return (directory & 0x000f_ffff_ffe0_0000) + (address & 0x1f_ffff)
      }
      let small = entry(at: directory & addressMask, index: address >> 12 & 511)
      guard small & 1 != 0 else { return nil }
      return (small & addressMask) + (address & 0xfff)
    }

    #expect(translate(handoff.lowerBound) == handoff.lowerBound)
    #expect(translate(handoff.upperBound - 1) == handoff.upperBound - 1)
    #expect(translate(handoff.upperBound) == nil)
    #expect(translate(handoff.upperBound + 4096) == nil)
    #expect(translate(kernel.lowerBound) == kernel.lowerBound)
    #expect(translate(kernel.upperBound - 1) == kernel.upperBound - 1)
    #expect(translate(kernel.upperBound) == nil)
  }

  /// Two disjoint extents can each cross a 2 MiB boundary without covering a
  /// whole aligned block. The reserved table extent still covers the four
  /// edge page tables their exact small-page map needs.
  @Test func x64IdentityTablesCoverTheWorstEdgeTableShape() throws {
    let first: Range<UInt64> = 0x10_0000..<0x38_0000
    let second: Range<UInt64> = 0x4010_0000..<0x4038_0000
    let tables = try #require(
      StagedX64IdentityTables(tableBase: 0x40_0000, handoff: first, kernel: second))

    func hasPresentEntry(page: UInt64) -> Bool {
      let at = Int(page * 4096)
      for index in 0..<512 {
        var value: UInt64 = 0
        for byte in 0..<8 { value |= UInt64(tables.bytes[at + index * 8 + byte]) << (byte * 8) }
        if value & 1 != 0 { return true }
      }
      return false
    }
    #expect((6..<10).allSatisfy { hasPresentEntry(page: UInt64($0)) })
  }
}
