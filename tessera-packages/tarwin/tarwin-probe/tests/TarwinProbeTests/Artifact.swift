import TarwinSecurity
import TarwinSyscall
import Testing

@testable import TarwinProbe

private func put64(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64) {
  for index in 0..<8 { bytes[at + index] = UInt8((value >> (UInt64(index) * 8)) & 255) }
}

private func manifestBytes(
  hook: ProbeHook = .audit, architecture: ProbeArchitecture = .x64,
  train: ProbeTrainVersion = ProbeTrainVersion(year: 26, month: 11, week: 1),
  hardening: UInt64 = x64ProbeHardening, cost: UInt64 = 1000, hookIdentifier: UInt64 = 5,
  maps: [ProbeMapShape] = [ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)]
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 40 + maps.count * 24)
  bytes[0] = 84
  bytes[1] = 80
  bytes[2] = 77
  bytes[3] = 70
  bytes[4] = 1
  bytes[5] = hook.rawValue
  bytes[6] = architecture.rawValue
  bytes[7] = UInt8(maps.count)
  bytes[8] = train.year
  bytes[9] = train.month
  bytes[10] = train.week
  put64(&bytes, 12, hardening)
  put64(&bytes, 20, cost)
  put64(&bytes, 28, hookIdentifier)
  for (index, map) in maps.enumerated() {
    let at = 40 + index * 24
    bytes[at] = map.kind.rawValue
    put64(&bytes, at + 8, map.capacity)
    put64(&bytes, at + 16, map.elementSize)
  }
  return bytes
}

private let artifactTrain = ProbeTrainVersion(year: 26, month: 11, week: 1)
private let x64ProbeHardening = ProbeHardeningPolicy.minimumWord(for: .x64)

private func parseBytes(_ bytes: [UInt8]) -> ProbeManifest? {
  parseProbeManifest(
    UInt64(bytes.count), { bytes[Int($0)] }, architecture: .x64, hardening: x64ProbeHardening,
    train: artifactTrain)
}

@Test func manifestEncoderEmitsTheCanonicalBytesTheKernelParses() {
  let shape = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
  var output = [UInt8](repeating: 0xaa, count: 64)
  let written = encodeProbeManifest(
    hook: .audit, hookIdentifier: 5, architecture: .x64, train: artifactTrain, hardening: x64ProbeHardening,
    worstCaseCost: 1000, mapCount: 1, map: { $0 == 0 ? shape : nil },
    write: { at, byte in
      output[Int(at)] = byte
      return true
    })
  #expect(written)
  #expect(output == manifestBytes())
  #expect(parseBytes(output) != nil)

  var failing = [UInt8](repeating: 0xaa, count: 64)
  #expect(
    !encodeProbeManifest(
      hook: .audit, hookIdentifier: 5, architecture: .x64, train: artifactTrain, hardening: x64ProbeHardening,
      worstCaseCost: 1000, mapCount: 1, map: { $0 == 0 ? shape : nil },
      write: { at, byte in
        failing[Int(at)] = byte
        return at != 63
      }))
  #expect(
    !encodeProbeManifest(
      hook: .audit, hookIdentifier: 5, architecture: .x64, train: artifactTrain, hardening: x64ProbeHardening,
      worstCaseCost: ProbeLimit.instructions + 1, mapCount: 1, map: { _ in shape },
      write: { _, _ in true }))
  #expect(
    !encodeProbeManifest(
      hook: .audit, hookIdentifier: 0, architecture: .x64, train: artifactTrain, hardening: x64ProbeHardening,
      worstCaseCost: 1000, mapCount: 1, map: { _ in shape },
      write: { _, _ in true }))
}

@Test func signedProbeManifestParsesExactlyAndRereadsImmutableMaps() {
  let bytes = manifestBytes()
  guard let manifest = parseBytes(bytes) else {
    Issue.record("parse")
    return
  }
  #expect(manifest.hook == .audit && manifest.architecture == .x64)
  #expect(manifest.train == artifactTrain && manifest.hardening == x64ProbeHardening)
  #expect(manifest.hookIdentifier == 5)
  #expect(manifest.worstCaseCost == 1000 && manifest.mapCount == 1 && manifest.byteCount == 64)
  let map = manifest.map(0, read: { bytes[Int($0)] })
  #expect(map?.kind == .arrayMap && map?.capacity == 4 && map?.elementSize == 8)
  #expect(manifest.map(1, read: { bytes[Int($0)] }) == nil)
  #expect(parseBytes(manifestBytes(maps: []))?.mapCount == 0)
}

@Test func signedProbeManifestRejectsNoncanonicalOrWrongTargetBytes() {
  let good = manifestBytes()
  for (at, value): (Int, UInt8) in [
    (0, 0), (4, 2), (5, 0), (6, ProbeArchitecture.rv64.rawValue), (9, 13), (10, 6),
    (11, 1), (39, 1), (41, 1),
  ] {
    var bytes = good
    bytes[at] = value
    #expect(parseBytes(bytes) == nil)
  }
  for cost in [UInt64(0), ProbeLimit.instructions + 1] {
    #expect(parseBytes(manifestBytes(cost: cost)) == nil)
  }
  #expect(parseBytes(Array(good.dropLast())) == nil)
  #expect(parseBytes(good + [0]) == nil)
  #expect(parseBytes(manifestBytes(hardening: 0x32)) == nil)
  #expect(parseBytes(manifestBytes(hookIdentifier: 0)) == nil)
  #expect(
    parseBytes(
      manifestBytes(maps: [ProbeMapShape(kind: .arrayMap, capacity: 0, elementSize: 8)])) == nil)
  #expect(
    parseBytes(
      manifestBytes(maps: [ProbeMapShape(kind: .ring, capacity: 3, elementSize: 8)])) == nil)
  #expect(
    parseBytes(
      manifestBytes(maps: [ProbeMapShape(kind: .hashTable, capacity: 4, elementSize: 8)])) == nil)
}

@Test func hashManifestAndAttachmentUseTheCanonicalSlotSize() {
  let hash = ProbeMapShape(kind: .hashTable, capacity: 4, elementSize: ProbeHashMap.entryBytes)
  let bytes = manifestBytes(maps: [hash])
  guard let manifest = parseBytes(bytes) else {
    Issue.record("parse canonical hash")
    return
  }
  #expect(manifest.map(0, read: { bytes[Int($0)] }) == hash)
  #expect(validMap(hash, 1, 4 * ProbeHashMap.entryBytes))
  #expect(!validMap(ProbeMapShape(kind: .hashTable, capacity: 4, elementSize: 8), 1, 96))

  var output = [UInt8](repeating: 0, count: 64)
  #expect(
    encodeProbeManifest(
      hook: .audit, hookIdentifier: 5, architecture: .x64, train: artifactTrain, hardening: x64ProbeHardening,
      worstCaseCost: 10, mapCount: 1, map: { $0 == 0 ? hash : nil },
      write: { at, byte in
        output[Int(at)] = byte
        return true
      }))
  #expect(
    !encodeProbeManifest(
      hook: .audit, hookIdentifier: 5, architecture: .x64, train: artifactTrain, hardening: x64ProbeHardening,
      worstCaseCost: 10, mapCount: 1,
      map: { $0 == 0 ? ProbeMapShape(kind: .hashTable, capacity: 4, elementSize: 8) : nil },
      write: { _, _ in true }))
}

@Test func signedAttachTakesHookCostAndMapsOnlyFromTheAuthenticatedManifest() {
  let bytes = manifestBytes(cost: 77)
  var verifies = 0
  var mapPins = 0
  var attachment = ProbeAttachment()
  func objectMap(_ index: UInt64) -> ProbeMapObject? {
    index == 0
      ? ProbeMapObject(
        object: 9, shape: ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8))
      : nil
  }
  let attached = attachSignedProbe(
    TarwinCall.probeAttach, &attachment, true,
    module: 4, hookToken: 5, hook: .audit,
    manifestLength: UInt64(bytes.count), manifestRead: { bytes[Int($0)] },
    architecture: .x64, hardening: x64ProbeHardening, train: artifactTrain,
    cpus: 1, byteQuota: 32,
    attachmentMap: objectMap,
    pinMap: { object in
      mapPins += 1
      return object == 9 ? 19 : 0
    },
    unpinMap: { _ in mapPins -= 1 },
    verifyAndPin: { module, hook in
      verifies += 1
      return module == 4 && hook == 5 ? 12 : 0
    },
    publish: { _, _ in true }, unpin: { _ in })
  #expect(attached && verifies == 1 && mapPins == 1)
  #expect(attachment.image == 12 && attachment.hook == .audit && attachment.verifiedCost == 77)
  #expect(attachment.mapPinCount == 1 && attachment.pinnedMap(0) == 19)

  var wrongToken = ProbeAttachment()
  verifies = 0
  let tokenAttached = attachSignedProbe(
    TarwinCall.probeAttach, &wrongToken, true,
    module: 4, hookToken: 6, hook: .audit,
    manifestLength: UInt64(bytes.count), manifestRead: { bytes[Int($0)] },
    architecture: .x64, hardening: x64ProbeHardening, train: artifactTrain,
    cpus: 1, byteQuota: 32,
    attachmentMap: objectMap,
    pinMap: { _ in 19 }, unpinMap: { _ in },
    verifyAndPin: { _, _ in
      verifies += 1
      return 12
    },
    publish: { _, _ in true }, unpin: { _ in })
  #expect(!tokenAttached)
  #expect(verifies == 0 && wrongToken.image == 0)

  var second = ProbeAttachment()
  verifies = 0
  let packetAttached = attachSignedProbe(
    TarwinCall.probeAttach, &second, true,
    module: 4, hookToken: 5, hook: .packet,
    manifestLength: UInt64(bytes.count), manifestRead: { bytes[Int($0)] },
    architecture: .x64, hardening: x64ProbeHardening, train: artifactTrain,
    cpus: 1, byteQuota: 32,
    attachmentMap: objectMap,
    pinMap: { _ in 19 }, unpinMap: { _ in },
    verifyAndPin: { _, _ in
      verifies += 1
      return 12
    },
    publish: { _, _ in true }, unpin: { _ in })
  #expect(!packetAttached)
  #expect(verifies == 0 && second.image == 0)
}

@Test func probeHardeningPolicyRequiresTheKernelWordAndExactTargetFeatures() {
  let x64 = ProbeHardeningPolicy.minimumWord(for: .x64)
  #expect(ProbeHardeningPolicy.validWord(x64, architecture: .x64))
  #expect(
    !ProbeHardeningPolicy.validWord(
      x64 & ~TarwinSecurity.KernelHardening.stackProtector.rawValue, architecture: .x64))
  #expect(
    !ProbeHardeningPolicy.validWord(
      x64 | TarwinSecurity.KernelHardening.codePointerAuthentication.rawValue,
      architecture: .x64))
  #expect(!ProbeHardeningPolicy.validWord(x64 | (UInt64(1) << 32), architecture: .x64))

  let aarch64 = ProbeHardeningPolicy.minimumWord(for: .aarch64)
  #expect(ProbeHardeningPolicy.validWord(aarch64, architecture: .aarch64))
  #expect(
    ProbeHardeningPolicy.validWord(
      aarch64 | TarwinSecurity.KernelHardening.memoryTagging.rawValue
        | TarwinSecurity.KernelHardening.heapQuarantine.rawValue,
      architecture: .aarch64))

  let x64Features: TarwinSecurity.CpuFeatures = [
    .x64v3, .cetUser, .cetSupervisor, .smep, .smap, .umip, .x2apic,
    .invariantTsc, .tscDeadline, .vmxEptUnrestrictedPosted,
  ]
  #expect(ProbeHardeningPolicy.requiredWord(for: .x64, features: x64Features) == x64)
  #expect(ProbeHardeningPolicy.word(x64, matches: .x64, features: x64Features))
  #expect(
    !ProbeHardeningPolicy.word(
      x64, matches: .x64, features: x64Features.subtracting(.tscDeadline)))

  let x64Overlay = x64
    | TarwinSecurity.KernelHardening.protectedDataPermissionOverlay.rawValue
    | TarwinSecurity.KernelHardening.enhancedUserAccessSeparation.rawValue
  #expect(
    ProbeHardeningPolicy.requiredWord(
      for: .x64, features: x64Features.union([.pks, .lass])) == x64Overlay)
  #expect(
    !ProbeHardeningPolicy.validWord(
      x64 | TarwinSecurity.KernelHardening.faultingPointerAuthentication.rawValue,
      architecture: .x64))
  #expect(
    !ProbeHardeningPolicy.validWord(
      x64 | TarwinSecurity.KernelHardening.hardwareShadowStack.rawValue,
      architecture: .x64))

  let aarch64Features: TarwinSecurity.CpuFeatures = [
    .aarch64Base, .aarch64VHE, .aarch64PAN, .aarch64PAN2, .aarch64TGran16,
    .gicv3, .genericTimer, .psci11,
  ]
  #expect(ProbeHardeningPolicy.requiredWord(for: .aarch64, features: aarch64Features) == aarch64)
  let tagged = aarch64
    | TarwinSecurity.KernelHardening.memoryTagging.rawValue
  #expect(
    ProbeHardeningPolicy.requiredWord(
      for: .aarch64, features: aarch64Features.union(.mte)) == tagged)
  #expect(!ProbeHardeningPolicy.word(tagged, matches: .aarch64, features: aarch64Features))
  let aarch64Optional = tagged
    | TarwinSecurity.KernelHardening.faultingPointerAuthentication.rawValue
    | TarwinSecurity.KernelHardening.hardwareShadowStack.rawValue
    | TarwinSecurity.KernelHardening.protectedDataPermissionOverlay.rawValue
    | TarwinSecurity.KernelHardening.enhancedUserAccessSeparation.rawValue
  #expect(
    ProbeHardeningPolicy.requiredWord(
      for: .aarch64,
      features: aarch64Features.union([.mte, .fpac, .gcs, .s1poe, .aarch64EPAN])) == aarch64Optional)
  #expect(
    !ProbeHardeningPolicy.validWord(
      aarch64 | TarwinSecurity.KernelHardening.userModeInstructionPrevention.rawValue,
      architecture: .aarch64))
  #expect(!encodeProbeManifest(
    hook: .audit, hookIdentifier: 5, architecture: .x64, train: artifactTrain, hardening: 0,
    worstCaseCost: 10, mapCount: 0, map: { _ in nil }, write: { _, _ in true }))
}
