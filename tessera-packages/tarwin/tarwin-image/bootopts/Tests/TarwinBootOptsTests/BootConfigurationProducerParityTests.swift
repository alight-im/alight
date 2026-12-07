import Tarboot
import TarwinBootOpts
import TarwinImageLink
import Testing

@Suite struct BootConfigurationProducerParityTests {
  /// The hosted producer, tarboot's measured-configuration consumer and the
  /// kernel's closed option decoder are three surfaces of one boot-options
  /// contract. Exercise every train-assigned option subset rather than
  /// comparing source-level constants: a subset the producer emits must
  /// survive tarboot's parse and the kernel's lossless encode/decode round
  /// trip with exactly the same bit authority.
  @Test func everyProducedOptionSubsetSurvivesConsumerAndKernelDecode() throws {
    let subsetCount = 1 << Int(kernelCommandOptionAssignedCount)
    var admittedSubsets = 0
    for word in 0..<subsetCount {
      let produced = try produceBootConfiguration(
        slot: .a, flags: ["debug"], kernelOptions: UInt64(word), securityVersion: 1,
        signer: .tesseraRelease)
      let parsed = produced.bytes.withUnsafeBytes { raw in
        parseBootConfiguration(
          raw,
          allowedKernelOptions: allowedBootKernelOptions(signer: .tesseraRelease),
          flagBit: { bootFlagBit($0, signer: .tesseraRelease) })
      }
      guard let parsed, parsed.kernelOptions == UInt64(word),
        parsed.flags & debugImageBootFlag != 0
      else { continue }
      if case .success(let decoded) = decodeKernelBootOptions(parsed.kernelOptions, debugImage: true),
        encodeKernelBootOptions(decoded) == parsed.kernelOptions
      {
        admittedSubsets += 1
      }
    }
    #expect(admittedSubsets == subsetCount)
  }

  /// The unsigned evidence level has no signer allowance, but the zero
  /// configuration it can produce remains the same production default on the
  /// kernel side rather than a special second meaning.
  @Test func unsignedZeroConfigurationDecodesAsTheKernelDefault() throws {
    let produced = try produceBootConfiguration(
      slot: .a, flags: [], kernelOptions: 0, securityVersion: 1, signer: nil)
    let parsed = produced.bytes.withUnsafeBytes { raw in
      parseBootConfiguration(
        raw,
        allowedKernelOptions: allowedBootKernelOptions(signer: nil),
        flagBit: { bootFlagBit($0, signer: nil) })
    }
    let decoded: KernelBootOptions?
    if let parsed,
      case .success(let options) = decodeKernelBootOptions(
        parsed.kernelOptions, debugImage: false)
    {
      decoded = options
    } else {
      decoded = nil
    }
    #expect(decoded == KernelBootOptions.none)
  }
}
