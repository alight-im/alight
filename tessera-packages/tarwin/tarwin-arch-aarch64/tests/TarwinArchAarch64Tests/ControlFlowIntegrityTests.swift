import TarwinArchAarch64
import Testing

@Test func controlFlowSCTLRBitsMatchTheAssemblyContract() {
  // TARWIN_SCTLR_CFI_BITS in Entry.S is normative for both languages.
  #expect(ArmControlFlowSCTLR.kernelBits == 0x10_CC00_0000)
  #expect(ArmControlFlowSCTLR.kernelBits == (1 << 36) | (1 << 31) | (1 << 30) | (1 << 27) | (1 << 26))
  #expect(ArmControlFlowSCTLR.kernelBits & (1 << 35) == 0)  // BT0 stays composition policy.
  #expect(ArmControlFlowSCTLR.kernelControlFlowEnabled(in: ArmControlFlowSCTLR.kernelBits))
  #expect(ArmControlFlowSCTLR.kernelControlFlowEnabled(in: ArmControlFlowSCTLR.kernelBits | 0x3))
  #expect(!ArmControlFlowSCTLR.kernelControlFlowEnabled(in: ArmControlFlowSCTLR.kernelBits & ~(1 << 36)))
  #expect(!ArmControlFlowSCTLR.kernelControlFlowEnabled(in: 0))
}

@Test func userBranchTargetControlPreservesAllOtherSystemControlState() {
  let baseline: UInt64 = 0x30c5_0835 | ArmControlFlowSCTLR.kernelBits
  let written = ArmUserBranchTargetControl.controlWrite(current: baseline)
  #expect(written == baseline | ArmUserBranchTargetControl.bt0Bit)
  #expect(written & baseline == baseline)
  #expect(ArmUserBranchTargetControl.enabled(in: written))
  #expect(!ArmUserBranchTargetControl.enabled(in: baseline))
  #expect(ArmUserBranchTargetControl.controlWrite(current: written) == written)
}

@Test func epanControlIsExactAndConditionalEvidence() {
  let baseline: UInt64 = 0x30c5_0835
  let written = ArmEnhancedPrivilegedAccessControl.controlWrite(current: baseline)
  #expect(written == baseline | (UInt64(1) << 57))
  #expect(written & baseline == baseline)
  #expect(ArmEnhancedPrivilegedAccessControl.enabled(in: written))
  #expect(!ArmEnhancedPrivilegedAccessControl.enabled(in: baseline))
}

@Test func pacKeyLayoutMatchesTheAssemblyStorageOrder() {
  #expect(ArmKernelPACKeyLayout.size == 80)
  #expect(ArmKernelPACKeyLayout.apiaLo == 0 && ArmKernelPACKeyLayout.apiaHi == 8)
  #expect(ArmKernelPACKeyLayout.apibLo == 16 && ArmKernelPACKeyLayout.apibHi == 24)
  #expect(ArmKernelPACKeyLayout.apdaLo == 32 && ArmKernelPACKeyLayout.apdaHi == 40)
  #expect(ArmKernelPACKeyLayout.apdbLo == 48 && ArmKernelPACKeyLayout.apdbHi == 56)
  #expect(ArmKernelPACKeyLayout.apgaLo == 64 && ArmKernelPACKeyLayout.apgaHi == 72)
  #expect(ArmKernelPACKeyLayout.validateHandoff(keysPhysical: 0x1000))
  #expect(ArmKernelPACKeyLayout.validateHandoff(keysPhysical: 0x1008))
  #expect(!ArmKernelPACKeyLayout.validateHandoff(keysPhysical: 0))
  #expect(!ArmKernelPACKeyLayout.validateHandoff(keysPhysical: 0x1004))

  var words = [UInt64](repeating: 0, count: 10)
  words.withUnsafeBufferPointer { zero in
    #expect(!ArmKernelPACKeyLayout.keyMaterialIsNonzero(zero))
  }
  words[9] = 1
  words.withUnsafeBufferPointer { nonzero in
    #expect(ArmKernelPACKeyLayout.keyMaterialIsNonzero(nonzero))
  }
  let short = [UInt64](repeating: 1, count: 9)
  short.withUnsafeBufferPointer { slice in
    #expect(!ArmKernelPACKeyLayout.keyMaterialIsNonzero(slice))
  }
}

@Test func keyDerivationMatchesSplitmix64Reference() {
  // Independently computed vector for the probe seed's first output word:
  // input is seed[0] ^ seed[3] ^ pi-constant zero through the splitmix64
  // finalizer. The vector fixes the exact cross-language contract.
  var seed = [UInt64](repeating: 0, count: 8)
  seed[0] = 0x0123_4567_89AB_CDEF
  seed[1] = 0xFEDC_BA98_7654_3210
  seed[2] = 0x0F1E_2D3C_4B5A_6978
  seed[3] = 0x87A6_95B4_C3D2_E1F0
  seed[4] = 0xDEAD_BEEF_CAFE_BABE
  seed[5] = 0x1234_5678_90AB_CDEF
  seed[6] = 0xA5A5_A5A5_A5A5_A5A5
  seed[7] = 0x5A5A_5A5A_5A5A_5A5A

  let input0 = seed[0] ^ seed[3] ^ 0x243F_6A88_85A3_08D3
  var z = input0
  z = (z ^ (z &>> 30)) &* 0xBF58_476D_1CE4_E5B9
  z = (z ^ (z &>> 27)) &* 0x94D0_49BB_1331_11EB
  z = z ^ (z &>> 31)

  seed.withUnsafeBufferPointer { buffer in
    #expect(ArmKernelPACKeyDerivation.deriveWord(seed: buffer, outputIndex: 0) == z)
    #expect(ArmKernelPACKeyDerivation.deriveWord(seed: buffer, outputIndex: 10) == nil)
    #expect(ArmKernelPACKeyDerivation.deriveWord(seed: buffer, outputIndex: -1) == nil)

    var out = [UInt64](repeating: 0, count: 10)
    let ok = out.withUnsafeMutableBufferPointer { target in
      ArmKernelPACKeyDerivation.derive(seed: buffer, into: target)
    }
    #expect(ok)
    #expect(out[0] == z)
    // Key separation: every output word differs, and no word is the raw input.
    #expect(Set(out).count == 10)
    #expect(!out.contains(input0))
    #expect(
      out.withUnsafeBufferPointer { ArmKernelPACKeyLayout.keyMaterialIsNonzero($0) })
  }
}

@Test func keyDerivationRejectsZeroSeedAndShortStorage() {
  let zero = [UInt64](repeating: 0, count: 8)
  var out = [UInt64](repeating: 0, count: 10)
  zero.withUnsafeBufferPointer { seed in
    let ok = out.withUnsafeMutableBufferPointer { target in
      ArmKernelPACKeyDerivation.derive(seed: seed, into: target)
    }
    #expect(!ok)
    #expect(out == [UInt64](repeating: 0, count: 10))
  }

  let seed = [UInt64](repeating: 1, count: 8)
  seed.withUnsafeBufferPointer { buffer in
    var short = [UInt64](repeating: 0, count: 9)
    let ok = short.withUnsafeMutableBufferPointer { target in
      ArmKernelPACKeyDerivation.derive(seed: buffer, into: target)
    }
    #expect(!ok)

    let shortSeed = [UInt64](repeating: 1, count: 7)
    shortSeed.withUnsafeBufferPointer { truncated in
      let wrong = out.withUnsafeMutableBufferPointer { target in
        ArmKernelPACKeyDerivation.derive(seed: truncated, into: target)
      }
      #expect(!wrong)
    }
  }
}

@Test func derivationInputPairsCoverEverySeedWord() {
  #expect(ArmKernelPACKeyDerivation.outputWordCount == 10)
  var constants = Set<UInt64>()
  var covered = Set<Int>()
  for index in 0..<ArmKernelPACKeyDerivation.outputWordCount {
    let constant = ArmKernelPACKeyDerivation.separationConstant(at: index)
    let pair = ArmKernelPACKeyDerivation.inputPair(at: index)
    #expect(constant != nil)
    #expect(pair != nil)
    if let constant {
      #expect(constant != 0)
      constants.insert(constant)
    }
    if let (a, b) = pair {
      #expect(a >= 0 && a < 8 && b >= 0 && b < 8 && a != b)
      covered.insert(a)
      covered.insert(b)
    }
  }
  #expect(constants.count == ArmKernelPACKeyDerivation.outputWordCount)
  #expect(covered.count == 8)
  #expect(ArmKernelPACKeyDerivation.separationConstant(at: ArmKernelPACKeyDerivation.outputWordCount) == nil)
  #expect(ArmKernelPACKeyDerivation.inputPair(at: ArmKernelPACKeyDerivation.outputWordCount) == nil)
}

@Test func userPACKeyBankBindingStoresOnlyThePinnedBankAddress() throws {
  var bank = [UInt64](repeating: 0, count: ArmKernelPACKeyLayout.wordCount)
  for index in bank.indices { bank[index] = UInt64(0x1000 + index * 0x111) }
  let frame = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { frame.deallocate() }
  for index in frame.indices { frame[index] = 0 }
  var bankAddress: UInt64 = 0
  let bound = bank.withUnsafeBufferPointer { keys in
    guard let base = keys.baseAddress else { return false }
    bankAddress = UInt64(UInt(bitPattern: base))
    return unsafe bindArmUserPACKeyBank(keys, toFrame: frame)
  }
  #expect(bound)
  let frameBase = try #require(frame.baseAddress)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.userPACKeyBank, as: UInt64.self) == bankAddress)
  #expect(frameBase.load(fromByteOffset: ArmTrapLayout.userPACKeyBank + 8, as: UInt64.self) == 0)
}

@Test func userPACKeyBankBindingRefusesMissingZeroOrShortBanks() {
  let frame = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { frame.deallocate() }
  let zero = [UInt64](repeating: 0, count: ArmKernelPACKeyLayout.wordCount)
  zero.withUnsafeBufferPointer { keys in
    #expect(unsafe !bindArmUserPACKeyBank(keys, toFrame: frame))
  }
  let short = [UInt64](repeating: 1, count: ArmKernelPACKeyLayout.wordCount - 1)
  short.withUnsafeBufferPointer { keys in
    #expect(unsafe !bindArmUserPACKeyBank(keys, toFrame: frame))
  }
  let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
  #expect(unsafe !bindArmUserPACKeyBank(empty, toFrame: frame))
}

@Test func userPACKeyBankBindingRefusesShortOrUnderalignedFrames() throws {
  let bank = [UInt64](repeating: 1, count: ArmKernelPACKeyLayout.wordCount)
  let frame = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { frame.deallocate() }
  let base = try #require(frame.baseAddress)
  let short = UnsafeMutableRawBufferPointer(start: base, count: ArmTrapLayout.size - 1)
  let underaligned = UnsafeMutableRawBufferPointer(start: base + 8, count: ArmTrapLayout.size)
  bank.withUnsafeBufferPointer { keys in
    #expect(unsafe !bindArmUserPACKeyBank(keys, toFrame: short))
    #expect(unsafe !bindArmUserPACKeyBank(keys, toFrame: underaligned))
  }
}
