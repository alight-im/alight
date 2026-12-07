import Foundation
import Tarboot
import TarbootSet
import TarwinBoot
import TarwinImage
import TarwinImageLink
import TarwinImageStage
import Testing

// Integration evidence for section 6.3 device-tree overlays at the staged
// handoff boundary. Verification must expose the exact authenticated member
// extents, and staging must turn those extents into the same merged tree
// tarboot's overlay primitives produce, in inventory application order.

private enum OverlayTreeItem {
  case property(String, [UInt8])
  case node(String, [OverlayTreeItem])
}

private func overlayText(_ text: String) -> [UInt8] { Array(text.utf8) + [0] }
private func overlayWord(_ value: UInt32) -> [UInt8] {
  [UInt8(value >> 24 & 255), UInt8(value >> 16 & 255), UInt8(value >> 8 & 255), UInt8(value & 255)]
}

private func flattenedTree(_ items: [OverlayTreeItem]) -> [UInt8] {
  var structure: [UInt8] = []
  var strings: [UInt8] = []
  var offsets: [String: Int] = [:]
  func appendWord(_ value: Int, to bytes: inout [UInt8]) {
    bytes += [UInt8(value >> 24 & 255), UInt8(value >> 16 & 255), UInt8(value >> 8 & 255), UInt8(value & 255)]
  }
  func pad(_ bytes: inout [UInt8]) {
    while bytes.count & 3 != 0 { bytes.append(0) }
  }
  func nameOffset(_ name: String) -> Int {
    if let offset = offsets[name] { return offset }
    let offset = strings.count
    offsets[name] = offset
    strings += Array(name.utf8) + [0]
    return offset
  }
  func emit(_ name: String, _ children: [OverlayTreeItem]) {
    appendWord(1, to: &structure)
    structure += Array(name.utf8) + [0]
    pad(&structure)
    for child in children {
      switch child {
      case .property(let name, let value):
        appendWord(3, to: &structure)
        appendWord(value.count, to: &structure)
        appendWord(nameOffset(name), to: &structure)
        structure += value
        pad(&structure)
      case .node(let childName, let grandchildren):
        emit(childName, grandchildren)
      }
    }
    appendWord(2, to: &structure)
  }
  emit("", items)
  appendWord(9, to: &structure)

  let header = 40
  let reservations = 16
  let total = header + reservations + structure.count + strings.count
  var result: [UInt8] = []
  for value in [
    0xd00dfeed, total, header + reservations,
    header + reservations + structure.count, header, 17, 16, 0,
    strings.count, structure.count,
  ] { appendWord(value, to: &result) }
  result += [UInt8](repeating: 0, count: reservations)
  result += structure + strings
  return result
}

private func overlayBaseTree() -> [UInt8] {
  flattenedTree([
    .property("compatible", overlayText("tessera,overlay-test")),
    .node("soc", [
      .property("compatible", overlayText("test,soc")),
      .node("serial@9000000", [
        .property("compatible", overlayText("arm,pl011")),
        .property("status", overlayText("disabled")),
      ]),
    ]),
  ])
}

private func overlayFragment(target: String, children: [OverlayTreeItem]) -> [UInt8] {
  flattenedTree([
    .node("fragment@0", [
      .property("target-path", overlayText(target)),
      .node("__overlay__", children),
    ])
  ])
}

private func referenceMergedTree(_ base: [UInt8], overlays: [[UInt8]]) -> [UInt8]? {
  var storage = [UInt8](repeating: 0, count: base.count + bootDeviceTreeOverlayRoom)
  var scratch = [UInt8](
    repeating: 0, count: bootDeviceTreeOverlayRoom + deviceTreeOverlayPathBytes)
  return storage.withUnsafeMutableBytes { storageRaw in
    guard base.withUnsafeBytes({ openDeviceTree($0, into: storageRaw) }) != nil else { return nil }
    for overlay in overlays {
      let refusal = overlay.withUnsafeBytes { overlayRaw in
        scratch.withUnsafeMutableBytes { scratchRaw in
          applyDeviceTreeOverlay(overlayRaw, to: storageRaw, scratch: scratchRaw)
        }
      }
      guard refusal == nil else { return nil }
    }
    guard let count = deviceTreeByteCount(UnsafeRawBufferPointer(storageRaw)) else { return nil }
    return Array(storageRaw[..<count])
  }
}

private func overlayStagedFileBytes(
  _ handle: FileHandle, at offset: UInt64, count: Int
) throws -> [UInt8] {
  try handle.seek(toOffset: offset)
  guard let data = try handle.read(upToCount: count), data.count == count else {
    throw CLIProcessFailure(detail: "the staged memory image ended inside the device tree")
  }
  return [UInt8](data)
}

private func overlayDecodedStagedBootInfo(_ bytes: [UInt8], at address: UInt64) -> BootInfo? {
  guard bytes.count == 4096 else { return nil }
  var decoder = beginBootInfo(address, capacity: UInt64(bytes.count))
  for byte in bytes {
    guard acceptBootByte(&decoder, byte: byte) else { return nil }
  }
  return decoder.decoded
}

@Suite struct StagedDeviceTreeOverlayTests {
  @Test func verificationPublishesExactlyTheAuthenticatedOverlayExtentsInOrder() throws {
    let first = overlayFragment(
      target: "/soc",
      children: [.property("merge-order", overlayText("first"))])
    let second = overlayFragment(
      target: "/soc",
      children: [.property("merge-order", overlayText("second"))])
    let fixture = try verificationBootSet(extraMembers: [
      BootSetMember(path: "dtoverlays/overlay1", bytes: second),
      BootSetMember(path: "dtoverlays/overlay0", bytes: first),
    ])

    let verified = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    var extents: [[UInt8]] = []
    for extent in verified.deviceTreeOverlayExtents {
      extents.append(Array(fixture.archive[Int(extent.lowerBound)..<Int(extent.upperBound)]))
    }
    #expect(extents == [first, second])
  }

  @Test func stagedTreeIsTheReferenceMergeOfTheVerifiedInventoryOrder() throws {
    let first = overlayFragment(
      target: "/soc",
      children: [.property("merge-order", overlayText("first"))])
    let second = overlayFragment(
      target: "/soc",
      children: [
        .property("merge-order", overlayText("second")),
        .node("added@1000", [.property("reg", overlayWord(0x1000) + overlayWord(0x1000))]),
      ])
    let fixture = try verificationBootSet(extraMembers: [
      BootSetMember(path: "dtoverlays/overlay1", bytes: second),
      BootSetMember(path: "dtoverlays/overlay0", bytes: first),
    ])
    let verified = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    let base = overlayBaseTree()

    let staged = try stageDeviceTreeWithBootSetOverlays(
      baseTree: base, archive: fixture.archive,
      overlayExtents: verified.deviceTreeOverlayExtents)
    let reference = try #require(referenceMergedTree(base, overlays: [first, second]))
    let reversed = try #require(referenceMergedTree(base, overlays: [second, first]))

    #expect(staged.tree == reference)
    #expect(staged.tree != reversed)
    #expect(staged.storageBytes == base.count + bootDeviceTreeOverlayRoom)
    #expect(staged.overlayCount == 2)
  }

  @Test func stagingCanonicalizesThePlatformTreeEvenWithoutOverlays() throws {
    let fixture = try verificationBootSet()
    let verified = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    let base = overlayBaseTree()
    let staged = try stageDeviceTreeWithBootSetOverlays(
      baseTree: base, archive: fixture.archive,
      overlayExtents: verified.deviceTreeOverlayExtents)
    let reference = try #require(referenceMergedTree(base, overlays: []))
    #expect(staged.tree == reference && verified.deviceTreeOverlayExtents.isEmpty)
  }

  @Test func anOverlayFailureNamesItsApplicationOrderIndex() throws {
    let base = overlayBaseTree()
    let valid = overlayFragment(
      target: "/soc", children: [.property("valid", overlayText("yes"))])
    let missing = overlayFragment(
      target: "/absent", children: [.property("invalid", overlayText("no"))])
    var extents = [UInt64(0)..<UInt64(valid.count), UInt64(0)..<UInt64(missing.count)]
    extents[0] = 0..<UInt64(valid.count)
    extents[1] = UInt64(valid.count)..<UInt64(valid.count + missing.count)
    let archive = valid + missing

    #expect(
      throws: StagedDeviceTreeOverlayRejection.overlayRefused(index: 1, refusal: .targetMissing)
    ) {
      try stageDeviceTreeWithBootSetOverlays(
        baseTree: base, archive: archive, overlayExtents: extents)
    }
  }

  @Test func malformedTreesAndEvidenceExtentsFailClosed() throws {
    let base = overlayBaseTree()
    #expect(throws: StagedDeviceTreeOverlayRejection.malformedBaseTree) {
      try stageDeviceTreeWithBootSetOverlays(
        baseTree: Array(base.dropLast()), archive: [], overlayExtents: [])
    }
    #expect(throws: StagedDeviceTreeOverlayRejection.invalidOverlayExtent(0)) {
      try stageDeviceTreeWithBootSetOverlays(
        baseTree: base, archive: [1, 2], overlayExtents: [1..<3])
    }
  }

  @Test func anOverlayPastTarbootsFixedScratchBoundIsRefusedBeforeAllocation() throws {
    let base = overlayBaseTree()
    let archive = [UInt8](repeating: 0, count: bootDeviceTreeOverlayRoom + 1)
    #expect(
      throws: StagedDeviceTreeOverlayRejection.overlayRefused(index: 0, refusal: .scratchTooSmall)
    ) {
      try stageDeviceTreeWithBootSetOverlays(
        baseTree: base, archive: archive,
        overlayExtents: [0..<UInt64(archive.count)])
    }
  }

  @Test func theVerifyCommandPublishesTheSameOverlayEvidenceExtents() throws {
    let overlay = overlayFragment(
      target: "/soc", children: [.property("verified", overlayText("yes"))])
    let fixture = try verificationBootSet(extraMembers: [
      BootSetMember(path: "dtoverlays/overlay0", bytes: overlay)
    ])
    let verified = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-overlay-verify-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let archiveURL = directory.appendingPathComponent("boot-set.tira")
    try Data(fixture.archive).write(to: archiveURL)

    let result = try runImageToolSuccessfully("tarwin-image-verify", arguments: [
      "aarch64", "--boot-set", "--driver", bootDriverPath, archiveURL.path,
    ])
    let extent = try #require(verified.deviceTreeOverlayExtents.first)
    let evidenceLine =
      "device-tree-overlay.0=0x\(String(extent.lowerBound, radix: 16))"
      + ":0x\(String(extent.upperBound, radix: 16))"
    #expect(result.stdout.contains("device-tree-overlays=1\n"))
    #expect(result.stdout.contains(evidenceLine))
  }

  @Test func aResidentTreeCannotBypassBootSetOverlayMerging() throws {
    let overlay = overlayFragment(
      target: "/soc", children: [.property("required", overlayText("yes"))])
    let fixture = try verificationBootSet(extraMembers: [
      BootSetMember(path: "dtoverlays/overlay0", bytes: overlay)
    ])
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-overlay-resident-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let archiveURL = directory.appendingPathComponent("boot-set.tira")
    let kernelURL = directory.appendingPathComponent("kernel.timg")
    let outputURL = directory.appendingPathComponent("memory.image")
    try Data(fixture.archive).write(to: archiveURL)
    try Data(fixture.kernel).write(to: kernelURL)

    let result = try runImageToolProcess("tarwin-image-stage", arguments: [
      "aarch64", kernelURL.path, outputURL.path,
      "--load", "0x100000", "--ram", "0x100000:0x4000000",
      "--seed", String(repeating: "ff", count: 64),
      "--firmware-table", "0x3000000",
      "--boot-set", archiveURL.path, "--driver", bootDriverPath,
    ])
    #expect(result.exitStatus != 0)
    #expect(result.stderr.contains("overlays need --device-tree"))
  }

  @Test func theStagingCommandHandsOverTheMergedBootSetTree() throws {
    let first = overlayFragment(
      target: "/soc",
      children: [.property("merge-order", overlayText("first"))])
    let second = overlayFragment(
      target: "/soc",
      children: [.property("merge-order", overlayText("second"))])
    let fixture = try verificationBootSet(extraMembers: [
      BootSetMember(path: "dtoverlays/overlay1", bytes: second),
      BootSetMember(path: "dtoverlays/overlay0", bytes: first),
    ])
    let verified = try verifyBootSetArtifact(
      fixture.archive, architecture: .aarch64, driverNames: [bootDriverPath])
    let base = overlayBaseTree()
    let expected = try stageDeviceTreeWithBootSetOverlays(
      baseTree: base, archive: fixture.archive,
      overlayExtents: verified.deviceTreeOverlayExtents)

    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-image-overlay-stage-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let archiveURL = directory.appendingPathComponent("boot-set.tira")
    let kernelURL = directory.appendingPathComponent("kernel.timg")
    let treeURL = directory.appendingPathComponent("platform.dtb")
    let outputURL = directory.appendingPathComponent("memory.image")
    try Data(fixture.archive).write(to: archiveURL)
    try Data(fixture.kernel).write(to: kernelURL)
    try Data(base).write(to: treeURL)

    let load: UInt64 = 0x100000
    _ = try runImageToolSuccessfully("tarwin-image-stage", arguments: [
      "aarch64", kernelURL.path, outputURL.path,
      "--load", "0x100000", "--ram", "0x100000:0x4000000",
      "--seed", String(repeating: "ff", count: 64),
      "--device-tree", treeURL.path,
      "--boot-set", archiveURL.path, "--driver", bootDriverPath,
    ])

    let input = try FileHandle(forReadingFrom: outputURL)
    defer { try? input.close() }
    let page = KernelImageArchitecture.aarch64.pageBytes
    let blockBytes = try overlayStagedFileBytes(input, at: page, count: 4096)
    let info = try #require(overlayDecodedStagedBootInfo(blockBytes, at: load + page))
    let stagedTree = try overlayStagedFileBytes(
      input, at: info.deviceTree - load, count: expected.tree.count)
    let unusedRoomByte = try overlayStagedFileBytes(
      input, at: info.deviceTree - load + UInt64(expected.tree.count), count: 1)

    #expect(stagedTree == expected.tree)
    #expect(unusedRoomByte == [0])
  }
}
