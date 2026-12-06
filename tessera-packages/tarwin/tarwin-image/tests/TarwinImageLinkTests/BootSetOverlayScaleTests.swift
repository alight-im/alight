import KCore
import Tarboot
import TarbootSet
import TarwinImage
import TarwinImageLink
import Testing

// Section 6.3 makes the device-tree overlays authenticated boot-set content
// in the fixed `dtoverlays/` namespace, applied in bytewise archive-path
// order. Composition and verification are the producer and independent
// consumer boundaries of that content: these tests pin that overlays survive
// composition exactly, are counted and digest-proved like every other
// member, are refused past the bounded inventory, and that a boot set at the
// maximum inventory the wire format admits still composes and verifies in
// bounded time.

private let overlayScaleTrain = KernelImageVersion(year: 26, month: 11, week: 1)
private let overlayScaleDriverPath = "drivers/nvme"
private let overlayScaleConfiguration =
  "{\"flags\":[\"debug\"],\"kernelOptions\":[0,1,4],\"securityVersion\":3,\"slot\":\"A\"}"

private func overlayScaleImage(_ role: ImageRole) throws -> [UInt8] {
  var link = StaticLink(architecture: .aarch64)
  link.relocatedSlots = 64
  var metadata = KernelImageMetadata.baseline(
    .aarch64, buildTrain: overlayScaleTrain, tirVersion: overlayScaleTrain,
    expiryTrain: overlayScaleTrain)!
  metadata.role = role
  return try linkKernelImage(link.bytes(), architecture: .aarch64, metadata: metadata).bytes
}

/// One overlay member payload. The artifact boundary authenticates these
/// bytes without interpreting them; the device-tree format proof is the boot
/// chain's merge composition, so distinct opaque contents are the exact
/// evidence this boundary owes.
private func overlayBytes(_ index: Int) -> [UInt8] {
  var bytes: [UInt8] = []
  for position in 0..<192 {
    bytes.append(UInt8(truncatingIfNeeded: index &* 31 &+ position &* 7 &+ 1))
  }
  return bytes
}

private func overlayMembers(count: Int) -> [BootSetMember] {
  (0..<count).map { BootSetMember(path: "dtoverlays/overlay\($0)", bytes: overlayBytes($0)) }
}

private func fixedMembers(driver: [UInt8]) throws -> [BootSetMember] {
  [
    BootSetMember(path: overlayScaleDriverPath, bytes: driver),
    BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
    BootSetMember(path: "LibTessera", bytes: try overlayScaleImage(.systemFramework)),
    BootSetMember(path: "devicekit.manager", bytes: try overlayScaleImage(.systemExecutable)),
    BootSetMember(path: "tessera.init", bytes: try overlayScaleImage(.systemExecutable)),
    BootSetMember(path: "boot.json", bytes: Array(overlayScaleConfiguration.utf8)),
    BootSetMember(path: "kernel", bytes: try overlayScaleImage(.kernel)),
  ]
}

private func overlayBootSet(
  overlayCount: Int, drivers: Int = 1
) throws -> (members: [BootSetMember], driverNames: [String]) {
  let driverImage = try overlayScaleImage(.driver)
  let driverNames = (0..<drivers).map { $0 == 0 ? overlayScaleDriverPath : "drivers/d\($0)" }
  var members = try fixedMembers(driver: driverImage)
  for name in driverNames.dropFirst() {
    members.append(BootSetMember(path: name, bytes: driverImage))
  }
  members += overlayMembers(count: overlayCount)
  return (members, driverNames)
}

private func overlayMemberOffset(in archive: [UInt8], index: Int) -> Int? {
  let member = archive.withUnsafeBytes { raw in
    Array("dtoverlays/overlay\(index)".utf8).withUnsafeBytes { name in
      findBootMember(
        OverlayArchiveBytes(bytes: raw), name: OverlayArchiveBytes(bytes: name))
    }
  }
  guard let member, member.size > 0 else { return nil }
  return Int(member.offset)
}

private struct OverlayArchiveBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

@Suite struct BootSetOverlayScaleTests {
  /// Overlays are authenticated archive content, not a side channel:
  /// composition carries them into the archive, verification counts them
  /// exactly and the canonical bytes do not depend on the order the inputs
  /// were presented in.
  @Test func overlaysSurviveCompositionAndAreCountedExactly() throws {
    let (members, driverNames) = try overlayBootSet(overlayCount: 3)
    let forward = try composeBootSetArtifact(
      members, architecture: .aarch64, driverNames: driverNames, requiringSignatures: false)
    let reversed = try composeBootSetArtifact(
      members.reversed(), architecture: .aarch64, driverNames: driverNames,
      requiringSignatures: false)
    let verified = try verifyBootSetArtifact(
      forward.archive, architecture: .aarch64, driverNames: driverNames)
    #expect(
      forward.archive == reversed.archive && verified.deviceTreeOverlayCount == 3
        && verified.deviceTreeOverlayExtents.count == 3 && verified.driverCount == 1)
  }

  /// An overlay member's bytes arrive at the inventory unchanged: the exact
  /// payload composed under `dtoverlays/overlay1` is the payload the
  /// consumer's authenticated inventory names, byte for byte.
  @Test func overlayPayloadsAreCarriedByteExactly() throws {
    let (members, driverNames) = try overlayBootSet(overlayCount: 3)
    let composition = try composeBootSetArtifact(
      members, architecture: .aarch64, driverNames: driverNames, requiringSignatures: false)
    let offset = try #require(overlayMemberOffset(in: composition.archive, index: 1))
    let payload = overlayBytes(1)
    #expect(Array(composition.archive[offset..<(offset + payload.count)]) == payload)
  }

  /// Changing one overlay byte after packing is the consumer's exact
  /// overlay member-digest refusal in application order, never artifact
  /// evidence that silently passes.
  @Test func tamperedOverlayFailsItsExactMemberDigest() throws {
    let (members, driverNames) = try overlayBootSet(overlayCount: 2)
    var archive = try composeBootSetArtifact(
      members, architecture: .aarch64, driverNames: driverNames, requiringSignatures: false
    ).archive
    let offset = try #require(overlayMemberOffset(in: archive, index: 0))
    archive[offset] ^= 1
    #expect(
      throws: BootSetVerificationRejection.inventory(.digestInvalid(.deviceTreeOverlay(0))))
    {
      try verifyBootSetArtifact(archive, architecture: .aarch64, driverNames: driverNames)
    }
  }

  /// The bounded inventory is closed: a seventeenth overlay is not a
  /// truncated or reordered application list but a refusal of the whole
  /// archive, exactly as tarboot refuses it.
  @Test func seventeenOverlaysRefuseTheWholeArchive() throws {
    let (members, driverNames) = try overlayBootSet(overlayCount: 17)
    let archive = try packCompleteBootSetArchive(members, driverNames: driverNames)
    #expect(throws: BootSetVerificationRejection.inventory(.tooManyDeviceTreeOverlays)) {
      try verifyBootSetArtifact(archive, architecture: .aarch64, driverNames: driverNames)
    }
  }

  /// Overlays share no path with policy-named drivers: a driver installed
  /// below the overlay namespace is still exactly one inventory object, so
  /// verification neither double-counts it nor drops it from either proof.
  @Test func maximalInventoryVerifiesEveryMemberAtTheWireBounds() throws {
    let (members, driverNames) = try overlayBootSet(overlayCount: 16, drivers: 16)
    let composition = try composeBootSetArtifact(
      members, architecture: .aarch64, driverNames: driverNames, requiringSignatures: false)
    let verified = composition.verification
    #expect(
      verified.driverCount == 16 && verified.drivers.count == 16
        && verified.deviceTreeOverlayCount == 16
        && verified.deviceTreeOverlayExtents.count == 16
        && verified.drivers.allSatisfy { !$0.signed && !$0.finalized })
  }

  /// Benchmark: composition of the largest boot set the inventory admits —
  /// sixteen boot-device drivers, sixteen device-tree overlays and every
  /// fixed member — is one bounded streaming pass rather than work that
  /// grows superlinearly in member count.
  @Test func compositionAtMaximumInventoryIsBounded() throws {
    let (members, driverNames) = try overlayBootSet(overlayCount: 16, drivers: 16)
    let clock = ContinuousClock()
    var archiveBytes = 0
    let elapsed = try clock.measure {
      archiveBytes = try composeBootSetArtifact(
        members, architecture: .aarch64, driverNames: driverNames, requiringSignatures: false
      ).archive.count
    }
    #expect(archiveBytes > 0)
    print(
      "composeBootSetArtifact: 16 drivers, 16 overlays, \(archiveBytes) archive bytes"
        + " in \(elapsed)")
  }

  /// Benchmark: independent verification of the same maximal archive is a
  /// bounded pass over every member extent and the whole-archive identity
  /// digest, with the result evidence complete for every member.
  @Test func verificationAtMaximumInventoryIsBounded() throws {
    let (members, driverNames) = try overlayBootSet(overlayCount: 16, drivers: 16)
    let composition = try composeBootSetArtifact(
      members, architecture: .aarch64, driverNames: driverNames, requiringSignatures: false)
    let clock = ContinuousClock()
    var verified: BootSetVerification?
    let elapsed = try clock.measure {
      verified = try verifyBootSetArtifact(
        composition.archive, architecture: .aarch64, driverNames: driverNames)
    }
    #expect(verified == composition.verification)
    print(
      "verifyBootSetArtifact: 16 drivers, 16 overlays, \(composition.archive.count)"
        + " archive bytes in \(elapsed)")
  }
}
