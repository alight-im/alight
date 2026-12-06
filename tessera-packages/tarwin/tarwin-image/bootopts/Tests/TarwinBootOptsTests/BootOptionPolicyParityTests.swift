import Tarboot
import TarwinBootOpts
import Testing

// BO-095 makes tarboot's signing-policy mirror exactly the kernel-side
// command-option assignment because a package cycle prevents either side
// from importing the other. These tests compare behavior across the two
// public surfaces rather than restating the train's bit numbers: every bit
// either has the same meaning on both sides or is unassigned on both sides,
// and every admissible signer allowance remains inside the kernel's own
// assignment.

@Suite struct BootOptionPolicyParityTests {
  @Test func tarbootMirrorsTheKernelMeaningForEveryBitPosition() {
    let meanings: [(boot: BootCommandOptionBit, kernel: KernelCommandOptionBit)] = [
      (.suppressBootSplash, .suppressBootSplash),
      (.suppressEarlyConsole, .suppressEarlyConsole),
      (.keepEarlyConsole, .keepEarlyConsole),
      (.verboseBootstrapLog, .verboseBootstrapLog),
      (.extendedStartupChecks, .extendedStartupChecks),
    ]
    for meaning in meanings {
      #expect(meaning.boot.rawValue == meaning.kernel.rawValue)
    }

    for bit in 0..<UInt8(64) {
      let mask = UInt64(1) << bit
      let bootAssigned = (bootCommandOptionAssignmentMask & mask) != 0
      let kernelAssigned = (kernelCommandOptionAssignmentMask & mask) != 0
      #expect(bootAssigned == kernelAssigned)
    }
  }

  @Test func signerAllowancesComposeWithTheKernelAdmissionRule() {
    let bootSetSigners: [BootSignerClass] = [.tesseraRelease, .userPlatform]
    for signer in bootSetSigners {
      let allowance = allowedBootKernelOptions(signer: signer)
      #expect(allowance == kernelCommandOptionAssignmentMask)
      #expect(kernelCommandOptionsAdmissible(requested: allowance, allowance: allowance))

      // The assignment is small enough to test exhaustively: every subset a
      // configuration can request is admissible under these signers' full
      // allowance, while the first unassigned bit never becomes admissible.
      for subset in UInt64(0)..<(UInt64(1) << kernelCommandOptionAssignedCount) {
        #expect(kernelCommandOptionsAdmissible(requested: subset, allowance: allowance))
      }
      let unassigned = UInt64(1) << kernelCommandOptionAssignedCount
      #expect(!kernelCommandOptionsAdmissible(requested: unassigned, allowance: allowance))
    }

    let nonBootSetSigners: [BootSignerClass?] = [.device, .developer, nil]
    for signer in nonBootSetSigners {
      #expect(allowedBootKernelOptions(signer: signer) == 0)
    }
  }

  @Test func debugOnlyMeaningsRemainKernelHandoffFacts() {
    // tarboot's policy may allow every assigned bit because only the same
    // signers can also sign the debug-image flag. The kernel remains the
    // authority that binds those two facts together in the handed-off block.
    for bit in [KernelCommandOptionBit.keepEarlyConsole, .verboseBootstrapLog] {
      let word = UInt64(1) << bit.rawValue
      #expect(bit.debugOnly)
      #expect(decodeKernelBootOptions(word, debugImage: false) == .failure(.debugBitOnNonDebugImage))
      if case .failure(let rejection) = decodeKernelBootOptions(word, debugImage: true) {
        Issue.record("a debug-only bit was rejected on a debug image: \(rejection)")
      }
    }

    let releaseSafeWord = kernelCommandOptionAssignmentMask & ~kernelCommandOptionDebugOnlyMask
    if case .failure(let rejection) = decodeKernelBootOptions(releaseSafeWord, debugImage: false) {
      Issue.record("a non-debug subset was rejected on a non-debug image: \(rejection)")
    }
  }
}
