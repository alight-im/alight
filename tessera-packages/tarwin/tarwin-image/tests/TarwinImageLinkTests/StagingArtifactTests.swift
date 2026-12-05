import TarbootSet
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

  /// The staging layout owns the archive's whole final page, keeps optional
  /// firmware evidence disjoint behind it and only then places x64's tables.
  @Test func handoffLayoutOwnsWholeArtifactPagesInOrder() throws {
    let page = KernelImageArchitecture.x64.pageBytes
    let bootSetBytes = page + 1
    let layout = try #require(
      StagedHandoffLayout(
        architecture: .x64, pageBytes: page, bootSetBytes: bootSetBytes,
        deviceTreeBytes: 100, dedicatedFirmwareStandin: true))

    #expect(layout.bootSetReservedBytes % page == 0)
    #expect(layout.bootSetReservedBytes >= bootSetBytes)
    #expect(layout.bootSetReservedBytes - bootSetBytes < page)
    let standin = try #require(layout.firmwareStandinOffset)
    #expect(standin == layout.bootSetOffset + layout.bootSetReservedBytes)
    #expect(layout.deviceTreeOffset == standin + page)
    #expect(layout.deviceTreeReservedBytes % page == 0)
    #expect(layout.deviceTreeReservedBytes >= 100)
    #expect(layout.deviceTreeReservedBytes - 100 < page)
    let tables = try #require(layout.architectureTableOffset)
    #expect(tables == layout.deviceTreeOffset + layout.deviceTreeReservedBytes)
    #expect(layout.bytes == tables + 6 * page)
    #expect(layout.pages * page == layout.bytes)
  }

  /// The historical empty boot set remains exactly one page and does not grow
  /// a second zero page: it is itself the firmware stand-in staged boots used.
  @Test func emptyBootSetKeepsTheExistingCompactLayout() throws {
    let page = KernelImageArchitecture.aarch64.pageBytes
    let layout = try #require(
      StagedHandoffLayout(
        architecture: .aarch64, pageBytes: page, bootSetBytes: page,
        deviceTreeBytes: 40, dedicatedFirmwareStandin: false))

    #expect(layout.bootSetReservedBytes == page)
    #expect(layout.firmwareStandinOffset == nil)
    #expect(layout.deviceTreeOffset == layout.bootSetOffset + page)
    #expect(layout.architectureTableOffset == nil)
  }
}
