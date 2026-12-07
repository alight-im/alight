import TarwinProbe
import TarwinProbeVerified
import Testing

@Test func aCanonicalProbeImageParsesWithItsManifest() throws {
  let maps = [
    ProbeMapShape(kind: .arrayMap, capacity: 16, elementSize: 8),
    ProbeMapShape(kind: .perCpu, capacity: 32, elementSize: 8),
  ]
  let image = try #require(canonicalProbeImage(maps: maps))
  let inspection = image.withUnsafeBytes { raw in
    inspectCanonicalProbeImage(
      length: UInt64(image.count), architecture: .x64,
      hardening: verifiedTestHardening, train: verifiedTestTrain,
      read: { raw[Int($0)] })
  }
  guard case .valid(let canonical) = inspection else {
    Issue.record("canonical image refused: \(inspection)")
    return
  }
  #expect(canonical.length == UInt64(image.count))
  #expect(canonical.layout.executableBytes == UInt64(verifiedX64Text.count))
  #expect(canonical.manifest.hook == .audit)
  #expect(canonical.manifest.hookIdentifier == ProbeCanonicalHookSet.kernelWide.audit)
  #expect(canonical.manifest.mapCount == 2)
}

@Test func imageAndManifestRefusalsStayDistinct() throws {
  let image = try #require(canonicalProbeImage())
  func inspect(_ bytes: [UInt8], train: ProbeTrainVersion = verifiedTestTrain)
    -> CanonicalProbeImageInspection
  {
    bytes.withUnsafeBytes { raw in
      inspectCanonicalProbeImage(
        length: UInt64(bytes.count), architecture: .x64,
        hardening: verifiedTestHardening, train: train,
        read: { raw[Int($0)] })
    }
  }

  var malformed = image
  malformed[0x80] = 1  // canonical ELF padding is signed structure, not slack
  #expect(inspect(malformed) == .malformedImage)
  #expect(inspect(image, train: ProbeTrainVersion(year: 26, month: 2, week: 1)) == .malformedManifest)
}

@Test func attachWireSplitKeepsSignatureOutsideTheImage() throws {
  let image = try #require(canonicalProbeImage())
  var wire = image
  wire.append(contentsOf: [UInt8](repeating: 0xa5, count: Int(ProbeDeviceSignatureLayout.bytes)))
  let inspection = wire.withUnsafeBytes {
    inspectCanonicalProbeAttachWire(
      $0, architecture: .x64, hardening: verifiedTestHardening, train: verifiedTestTrain)
  }
  guard case .valid(let canonical) = inspection else {
    Issue.record("wire image refused: \(inspection)")
    return
  }
  #expect(canonical.length == UInt64(image.count))

  wire.withUnsafeBytes { raw in
    let parts = splitProbeAttachWire(raw)
    #expect(parts?.image.count == image.count)
    #expect(parts?.signature.count == Int(ProbeDeviceSignatureLayout.bytes))
  }
  let short = [UInt8](repeating: 0, count: Int(ProbeDeviceSignatureLayout.bytes))
  #expect(short.withUnsafeBytes { splitProbeAttachWire($0) == nil })
}

@Test func canonicalMapValidationUsesTheAuthenticatedManifestExactly() throws {
  let declared = [
    ProbeMapShape(kind: .arrayMap, capacity: 16, elementSize: 8),
    ProbeMapShape(kind: .perCpu, capacity: 32, elementSize: 8),
  ]
  let imageBytes = try #require(canonicalProbeImage(maps: declared))
  let inspection = imageBytes.withUnsafeBytes { raw in
    inspectCanonicalProbeImage(
      length: UInt64(imageBytes.count), architecture: .x64,
      hardening: verifiedTestHardening, train: verifiedTestTrain,
      read: { raw[Int($0)] })
  }
  let canonical = try #require(inspection.admittedCanonicalImage)

  let accepted = canonicalProbeMapsAccepted(
    canonical, cpus: 4, byteQuota: 4096,
    imageRead: { imageBytes[Int($0)] },
    attachmentMap: { index in index < 2 ? declared[Int(index)] : nil })
  #expect(accepted)

  var wrong = declared
  wrong[1] = ProbeMapShape(kind: .perCpu, capacity: 31, elementSize: 8)
  #expect(
    !canonicalProbeMapsAccepted(
      canonical, cpus: 4, byteQuota: 4096,
      imageRead: { imageBytes[Int($0)] },
      attachmentMap: { index in index < 2 ? wrong[Int(index)] : nil }))
  #expect(
    !canonicalProbeMapsAccepted(
      canonical, cpus: 4, byteQuota: 100,
      imageRead: { imageBytes[Int($0)] },
      attachmentMap: { index in index < 2 ? declared[Int(index)] : nil }))
}

extension CanonicalProbeImageInspection {
  var admittedCanonicalImage: CanonicalProbeImage? {
    if case .valid(let image) = self { return image }
    return nil
  }
}
