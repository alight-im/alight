import Foundation
import ProbeAnalysis
import ProbeBuild
import TarwinProbe
import Testing

private func packageFolder(filePath: String = #filePath) -> URL {
  URL(fileURLWithPath: filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
}

@Test func sourceBuildProducesASignedBoundProbeImage() {
  let package = packageFolder()
  let source = package.appendingPathComponent("tests/ProbeFrontendTests/Fixtures/filter.swift").path
  let kit = package.appendingPathComponent("kit/ProbeKit.swift").path
  let train = ProbeTrainVersion(year: 26, month: 11, week: 1)
  let hardening = ProbeHardeningPolicy.minimumWord(for: .x64)
  var messages: [[UInt8]] = []
  let result = buildAndSignProbe(
    source: source, kit: kit, architecture: .x64, hook: .packet, hookIdentifier: 443,
    train: train, hardening: hardening,
    ed25519Sign: { message in
      messages.append(Array(message))
      return [UInt8](repeating: 0x45, count: 64)
    },
    mldsa65Sign: { message in
      messages.append(Array(message))
      return [UInt8](repeating: 0x4d, count: 3309)
    })

  guard case .success(let signed) = result else {
    if case .failure(.compiler) = result { return }  // This host has no embedded x64 compiler.
    Issue.record("verified source did not reach a signed image: \(result)")
    return
  }

  #expect(messages.count == 2 && messages[0] == messages[1] && !messages[0].isEmpty)
  #expect(signed.signature.count == 64 + 3309)
  #expect(signed.image.count > signed.artifact.count)

  guard let bound = parseBoundProbeVerificationArtifact(
    length: UInt64(signed.artifact.count), byte: { signed.artifact[Int($0)] })
  else {
    Issue.record("emitted evidence artifact does not parse")
    return
  }
  #expect(!bound.terms.isEmpty)

  guard let layout = parseProbeELFImage(
    length: UInt64(signed.image.count), architecture: .x64,
    read: { signed.image[Int($0)] }),
    let manifest = parseProbeManifest(
      layout.manifestLength, { signed.image[Int(layout.manifestOffset + $0)] },
      architecture: .x64, hardening: hardening, train: train)
  else {
    Issue.record("signed image does not parse")
    return
  }
  #expect(manifest.hook == ProbeHook.packet && manifest.hookIdentifier == 443)
  #expect(manifest.worstCaseCost == signed.worstCaseCost)
  #expect(layout.entry == 0x1000 + signed.entryOffset)
}

@Test func failedPrivateKeyOperationProducesNoSignedBuild() {
  let package = packageFolder()
  let source = package.appendingPathComponent("tests/ProbeFrontendTests/Fixtures/filter.swift").path
  let kit = package.appendingPathComponent("kit/ProbeKit.swift").path
  let result = buildAndSignProbe(
    source: source, kit: kit, architecture: .x64, hook: .packet, hookIdentifier: 443,
    train: ProbeTrainVersion(year: 26, month: 11, week: 1),
    hardening: ProbeHardeningPolicy.minimumWord(for: .x64),
    ed25519Sign: { _ in nil },
    mldsa65Sign: { _ in [UInt8](repeating: 0x4d, count: 3309) })

  if case .failure(.compiler) = result { return }  // This host has no embedded x64 compiler.
  guard case .failure(.signing(.signingFailed)) = result else {
    Issue.record("a failed device-key operation still produced a build: \(result)")
    return
  }
}
