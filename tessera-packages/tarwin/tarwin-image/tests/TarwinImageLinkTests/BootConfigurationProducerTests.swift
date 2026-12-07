import Foundation
import Tarboot
import TarwinImageLink
import Testing

private func consumerParse(
  _ bytes: [UInt8], signer: BootSignerClass?
) -> BootConfiguration? {
  bytes.withUnsafeBytes { raw in
    parseBootConfiguration(
      raw,
      allowedKernelOptions: allowedBootKernelOptions(signer: signer),
      flagBit: { bootFlagBit($0, signer: signer) })
  }
}

private func mask(_ bits: BootCommandOptionBit...) -> UInt64 {
  bits.reduce(0) { $0 | (UInt64(1) << $1.rawValue) }
}

@Suite struct BootConfigurationProducerTests {
  /// Production is artifact evidence, not string construction: the emitted
  /// member reparses through tarboot's production consumer under the same
  /// signer policy and carries exactly the requested slot, flags, options and
  /// anti-rollback version.
  @Test func producedConfigurationReparsesThroughTarbootConsumer() throws {
    let options = mask(.suppressBootSplash, .suppressEarlyConsole, .extendedStartupChecks)
    let produced = try produceBootConfiguration(
      slot: .b, flags: ["debug"], kernelOptions: options,
      securityVersion: bootConfigurationMaximumSecurityVersion, signer: .tesseraRelease)
    #expect(
      consumerParse(produced.bytes, signer: .tesseraRelease)
        == BootConfiguration(
          slot: 1, flags: debugImageBootFlag, kernelOptions: options,
          securityVersion: bootConfigurationMaximumSecurityVersion))
  }

  /// Canonical output is deterministic input evidence: the same request
  /// produces byte-identical configuration members for reproducible boot-set
  /// composition.
  @Test func productionIsByteReproducible() throws {
    let options = mask(.suppressBootSplash, .extendedStartupChecks)
    let first = try produceBootConfiguration(
      slot: .a, flags: [], kernelOptions: options, securityVersion: 7, signer: .userPlatform)
    let second = try produceBootConfiguration(
      slot: .a, flags: [], kernelOptions: options, securityVersion: 7, signer: .userPlatform)
    #expect(first.bytes == second.bytes)
  }

  /// A recovery artifact carries the separate recovery slot spelling rather
  /// than being representable as either update slot.
  @Test func recoverySlotSurvivesTheConsumerWireContract() throws {
    let produced = try produceBootConfiguration(
      slot: .recovery, flags: [], kernelOptions: 0, securityVersion: 0,
      signer: .tesseraRelease)
    #expect(consumerParse(produced.bytes, signer: .tesseraRelease)?.slot == 2)
  }

  /// Disclosure-bearing console and verbose-log options are not merely
  /// masked: production refuses them unless the same configuration carries
  /// the authenticated debug-image flag.
  @Test func debugOnlyOptionsRequireTheDebugFlag() throws {
    let options = mask(.keepEarlyConsole, .verboseBootstrapLog)
    #expect(throws: BootConfigurationProductionRejection.debugOptionsWithoutDebugImage) {
      try produceBootConfiguration(
        slot: .a, flags: [], kernelOptions: options, securityVersion: 1,
        signer: .tesseraRelease)
    }
  }

  /// The same disclosure options become valid boot authority when the debug
  /// flag is present, because the signer allowance and security relation then
  /// agree.
  @Test func debugImageCanRequestDebugOnlyOptions() throws {
    let options = mask(.keepEarlyConsole, .verboseBootstrapLog)
    let produced = try produceBootConfiguration(
      slot: .a, flags: ["debug"], kernelOptions: options, securityVersion: 1,
      signer: .tesseraRelease)
    #expect(produced.configuration.kernelOptions == options)
  }

  /// Unassigned handoff bits are malformed even for the strongest signer;
  /// they are not forward-compatible extension space.
  @Test func unassignedKernelOptionNeverLeavesTheProducer() throws {
    #expect(throws: BootConfigurationProductionRejection.unassignedKernelOptions(1 << 5)) {
      try produceBootConfiguration(
        slot: .a, flags: [], kernelOptions: 1 << 5, securityVersion: 1,
        signer: .tesseraRelease)
    }
  }

  /// Signer policy is enforced before artifact creation: a class that cannot
  /// authorize boot command options cannot produce a configuration asking for
  /// one, even when the bit itself is assigned by the train.
  @Test func signerWithoutOptionAllowanceCannotRequestOptions() throws {
    #expect(
      throws: BootConfigurationProductionRejection.kernelOptionsOutsideSignerAllowance(
        requested: 1, allowance: 0))
    {
      try produceBootConfiguration(
        slot: .a, flags: [], kernelOptions: mask(.suppressBootSplash), securityVersion: 1,
        signer: .device)
    }
  }

  /// The user-enrolled platform signer is a real boot-set signing class, not
  /// a lesser release signature: it can authorize the same debug flag and
  /// train-assigned option allowance, which is exactly what a standard
  /// installation's boot chain will later enforce.
  @Test func userPlatformProductionUsesTheBootSetSignerAllowance() throws {
    let produced = try produceBootConfiguration(
      slot: .b, flags: ["debug"], kernelOptions: bootCommandOptionAssignmentMask,
      securityVersion: 2, signer: .userPlatform)
    #expect(
      consumerParse(produced.bytes, signer: .userPlatform)
        == BootConfiguration(
          slot: 1, flags: debugImageBootFlag,
          kernelOptions: bootCommandOptionAssignmentMask, securityVersion: 2))
  }

  /// The release/platform debug flag is not universal text: a signer outside
  /// the boot-set signing classes cannot authorize it.
  @Test func signerWithoutFlagAllowanceCannotRequestDebug() throws {
    #expect(throws: BootConfigurationProductionRejection.unauthorizedFlag("debug")) {
      try produceBootConfiguration(
        slot: .a, flags: ["debug"], kernelOptions: 0, securityVersion: 1,
        signer: .developer)
    }
  }

  /// Flag spelling is closed wire input. Uppercase bytes are not normalized,
  /// because normalization would hide the difference between what a release
  /// pipeline requested and what the measured artifact actually carries.
  @Test func malformedFlagSpellingIsRefused() throws {
    #expect(throws: BootConfigurationProductionRejection.malformedFlag("Debug")) {
      try produceBootConfiguration(
        slot: .a, flags: ["Debug"], kernelOptions: 0, securityVersion: 1,
        signer: .tesseraRelease)
    }
  }

  /// Repeating one exact flag cannot become a second grant or a malformed
  /// duplicate array entry in canonical output.
  @Test func duplicateFlagsAreRefusedBeforeProduction() throws {
    #expect(throws: BootConfigurationProductionRejection.duplicateFlag("debug")) {
      try produceBootConfiguration(
        slot: .a, flags: ["debug", "debug"], kernelOptions: 0, securityVersion: 1,
        signer: .tesseraRelease)
    }
  }

  /// The anti-rollback integer follows the canonical JSON interoperability
  /// boundary exactly: one above the greatest representable interoperable
  /// integer is not silently truncated or serialized as a different value.
  @Test func nonCanonicalSecurityVersionIsRefused() throws {
    #expect(
      throws: BootConfigurationProductionRejection.securityVersionNotCanonicalJSONInteger(
        bootConfigurationMaximumSecurityVersion + 1))
    {
      try produceBootConfiguration(
        slot: .a, flags: [], kernelOptions: 0,
        securityVersion: bootConfigurationMaximumSecurityVersion + 1, signer: .tesseraRelease)
    }
  }

  /// Unsigned bring-up is explicit evidence with no signer allowance rather
  /// than an implicit release-signed artifact. The empty production policy is
  /// exactly the configuration an unauthenticated boot chain may admit.
  @Test func unsignedProductionHasNoFlagOrOptionAllowance() throws {
    let produced = try produceBootConfiguration(
      slot: .a, flags: [], kernelOptions: 0, securityVersion: 2, signer: nil)
    #expect(
      consumerParse(produced.bytes, signer: nil)
        == BootConfiguration(slot: 0, flags: 0, kernelOptions: 0, securityVersion: 2))
  }

  /// Even one ordinary output-suppression bit exceeds the zero allowance of
  /// an unsigned bring-up boot set, so it cannot be laundered into handoff
  /// authority before signature verification exists.
  @Test func unsignedProductionRefusesEveryKernelOption() throws {
    #expect(
      throws: BootConfigurationProductionRejection.kernelOptionsOutsideSignerAllowance(
        requested: 1, allowance: 0))
    {
      try produceBootConfiguration(
        slot: .a, flags: [], kernelOptions: mask(.suppressBootSplash), securityVersion: 2,
        signer: nil)
    }
  }

  /// Benchmark: production at the train's full current option assignment is
  /// a bounded byte proof repeated at release-pipeline scale. Every emitted
  /// configuration is byte-identical, so batching cannot hide a dependence on
  /// input order or accumulated producer state.
  @Test func productionAtFullTrainOptionPolicyIsBounded() throws {
    var reference: [UInt8] = []
    var producedCount = 0
    var allByteIdentical = true
    let elapsed = try ContinuousClock().measure {
      for _ in 0..<10_000 {
        let produced = try produceBootConfiguration(
          slot: .a, flags: ["debug"], kernelOptions: bootCommandOptionAssignmentMask,
          securityVersion: 1, signer: .tesseraRelease)
        if reference.isEmpty {
          reference = produced.bytes
        } else {
          allByteIdentical = allByteIdentical && produced.bytes == reference
        }
        producedCount += 1
      }
    }
    #expect(producedCount == 10_000 && allByteIdentical)
    print(
      "produceBootConfiguration: 10000 full-policy configurations"
        + " in \(elapsed)")
  }

  /// The command-line producer writes exactly the bytes the library proved,
  /// so release automation cannot drift into a separate configuration syntax.
  @Test func commandLineProducerWritesConsumerAdmittedConfiguration() throws {
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-bootconfig-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: output) }
    _ = try runImageToolSuccessfully(
      "tarwin-image-bootconfig",
      arguments: [
        "b", "--security-version", "41", "--signer", "release", "--debug",
        "--option", "suppress-boot-splash", "--option", "extended-startup-checks",
        output.path,
      ])
    let bytes = try readCLIFile(output.path)
    let expected = try produceBootConfiguration(
      slot: .b, flags: ["debug"],
      kernelOptions: mask(.suppressBootSplash, .extendedStartupChecks),
      securityVersion: 41, signer: .tesseraRelease)
    #expect(
      bytes == expected.bytes
        && consumerParse(bytes, signer: .tesseraRelease)
          == BootConfiguration(
            slot: 1, flags: debugImageBootFlag,
            kernelOptions: mask(.suppressBootSplash, .extendedStartupChecks),
            securityVersion: 41))
  }

  /// The command line can express the unsigned bring-up evidence level
  /// exactly, rather than forcing automation to label it with a release
  /// signature that does not exist.
  @Test func commandLineProducerWritesExplicitUnsignedConfiguration() throws {
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-bootconfig-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: output) }
    _ = try runImageToolSuccessfully(
      "tarwin-image-bootconfig",
      arguments: ["recovery", "--security-version", "0", "--unsigned", output.path])
    #expect(
      consumerParse(try readCLIFile(output.path), signer: nil)
        == BootConfiguration(slot: 2, flags: 0, kernelOptions: 0, securityVersion: 0))
  }

  /// CLI validation is fail-closed before output creation: inconsistent
  /// debug-only authority exits nonzero rather than writing a configuration a
  /// boot chain would later reject.
  @Test func commandLineProducerRefusesInconsistentDebugAuthority() throws {
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-bootconfig-\(UUID().uuidString)")
    let result = try runImageToolProcess(
      "tarwin-image-bootconfig",
      arguments: [
        "a", "--security-version", "41", "--signer", "release",
        "--option", "verbose-bootstrap-log", output.path,
      ])
    #expect(
      result.exitStatus != 0
        && !FileManager.default.fileExists(atPath: output.path))
  }
}
