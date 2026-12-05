import Testing
import TarwinArchX64

private func protectionKeySnapshot() -> [UInt64] {
  var snapshot = [UInt64](repeating: 0, count: 32)
  snapshot[0] = 13
  snapshot[4] = 0x80000007
  let baseline = [
    (10, [0, 1, 9, 12, 13, 19, 20, 22, 23, 25, 26, 28, 29, 30]),
    (13, [3, 5, 7, 8, 9, 18, 20]), (14, [2, 7, 9, 10]), (15, [20]),
    (18, [0, 5]), (24, [0, 1, 2]),
  ]
  for (row, bits) in baseline {
    for bit in bits { snapshot[row] |= UInt64(1) << UInt64(bit) }
  }
  return snapshot
}

private func targetFeatures(_ words: [UInt64]) -> X64TargetFeatures {
  words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
}

@Test func pkuFeatureEvidenceRequiresBothInstructionsAndPKRUXsaveState() {
  var snapshot = protectionKeySnapshot()
  #expect(!targetFeatures(snapshot).userProtectionKeys)
  #expect(!targetFeatures(snapshot).userProtectionKeyState)
  #expect(!targetFeatures(snapshot).optionalFeatures.contains(.userProtectionKeys))

  snapshot[14] |= UInt64(1) << 3
  #expect(targetFeatures(snapshot).userProtectionKeys)
  #expect(!targetFeatures(snapshot).userProtectionKeyState)
  #expect(!targetFeatures(snapshot).optionalFeatures.contains(.userProtectionKeys))

  snapshot[24] |= UInt64(1) << 9
  #expect(targetFeatures(snapshot).userProtectionKeys)
  #expect(targetFeatures(snapshot).userProtectionKeyState)
  #expect(targetFeatures(snapshot).optionalFeatures.contains(.userProtectionKeys))
  #expect(targetFeatures(snapshot).namedBaseline)
}

@Test func pkuUserLeafEncodingUsesOnlyTheArchitecturalKeyField() {
  let base = x64UserPageCached(
    0x200000, paBits: 48, write: true, execute: false, cachePolicy: .writeBack)
  #expect(base != 0)
  #expect(X64UserProtectionKeys.protectionKey(of: base) == 0)

  let keyed = x64UserPageCached(
    0x200000, paBits: 48, write: true, execute: false, cachePolicy: .writeBack,
    protectionKey: 13)
  #expect(keyed == base | (UInt64(13) << 59))
  #expect(X64UserProtectionKeys.protectionKey(of: keyed) == 13)
  #expect(x64UserPageCached(
    0x200000, paBits: 48, write: true, execute: false, cachePolicy: .writeBack,
    protectionKey: 16) == 0)

  let large = x64UserLargePageCached(
    0x200000, paBits: 48, write: false, execute: true, cachePolicy: .writeCombining,
    level: .page2MiB, protectionKey: 15)
  #expect(large & X64UserProtectionKeys.leafKeyMask == UInt64(15) << 59)
  #expect(x64UserLargePageCached(
    0x200000, paBits: 48, write: false, execute: true, cachePolicy: .writeCombining,
    level: .page2MiB, protectionKey: 16) == 0)
}

@Test func pkuLeafRetaggingPreservesEveryNonKeyBitAndRejectsSupervisorLeaves() {
  let base = x64UserPageCached(
    0x400000, paBits: 48, write: true, execute: false, cachePolicy: .writeCombining)
  #expect(base != 0)
  let key3 = X64UserProtectionKeys.withProtectionKey(base, key: 3)
  #expect(key3 == (base & ~X64UserProtectionKeys.leafKeyMask) | (UInt64(3) << 59))
  #expect(key3.flatMap { X64UserProtectionKeys.withProtectionKey($0, key: 0) } == base)

  let supervisorLeaf = x64KernelPageCached(
    0x400000, paBits: 48, write: true, execute: false, cachePolicy: .writeBack)
  #expect(supervisorLeaf != 0)
  #expect(X64UserProtectionKeys.withProtectionKey(supervisorLeaf, key: 3) == nil)
  #expect(X64UserProtectionKeys.withProtectionKey(base & ~UInt64(1), key: 3) == nil)
  #expect(X64UserProtectionKeys.withProtectionKey(base, key: 16) == nil)
}

@Test func pkruPairsPreserveArchitecturalUserKeyPolicy() {
  #expect(X64UserProtectionKeys.pkru() == 0)
  let value = UInt64(X64UserProtectionKeys.pkru(
    accessDisabledKeys: (1 << 0) | (1 << 2) | (1 << 15),
    writeDisabledKeys: (1 << 2) | (1 << 7)))
  #expect(X64UserProtectionKeys.pkruValid(value))

  let pair0 = X64UserProtectionKeys.pkruPair(value, key: 0)
  let pair2 = X64UserProtectionKeys.pkruPair(value, key: 2)
  let pair15 = X64UserProtectionKeys.pkruPair(value, key: 15)
  let pair7 = X64UserProtectionKeys.pkruPair(value, key: 7)
  #expect(pair0?.accessDisabled == true && pair0?.writeDisabled == false)
  #expect(pair2?.accessDisabled == true && pair2?.writeDisabled == true)
  #expect(pair15?.accessDisabled == true && pair15?.writeDisabled == false)
  #expect(pair7?.accessDisabled == false && pair7?.writeDisabled == true)
  #expect(!X64UserProtectionKeys.pkruAllowsAccess(value, key: 2))
  #expect(!X64UserProtectionKeys.pkruAllowsWrite(value, key: 7))
  #expect(X64UserProtectionKeys.pkruAllowsWrite(0, key: 0))

  #expect(!X64UserProtectionKeys.pkruValid(UInt64(1) << 32))
  #expect(X64UserProtectionKeys.pkruPair(UInt64(1) << 32, key: 2) == nil)
  #expect(X64UserProtectionKeys.pkruPair(value, key: 16) == nil)
}

@Test func pkuXCR0PublicationAddsOnlyThePKRUComponentToACompleteBaseline() {
  #expect(X64UserProtectionKeys.xsaveComponent == 9)
  #expect(!x64XCR0UserProtectionKeysEnabled(x64XSaveOrdinaryComponentMask))
  #expect(x64XCR0UserProtectionKeysMachineValue(current: 0, usableState: true) == nil)
  #expect(x64XCR0UserProtectionKeysMachineValue(
    current: x64XSaveOrdinaryComponentMask, usableState: false) == nil)

  let withAVX512 = x64XSaveOrdinaryComponentMask | x64XSaveAVX512ComponentMask
  let published = x64XCR0UserProtectionKeysMachineValue(
    current: withAVX512, usableState: true)
  #expect(published == withAVX512 | X64UserProtectionKeys.xsaveComponentMask)
  #expect(published.map(x64XCR0UserProtectionKeysEnabled) == true)
}

@Test func pkuOptionalMachineEvidenceIntersectsInstructionsAndXsaveIndependently() {
  func evidence(instructions: Bool, xsaveComponent: Bool) -> X64OptionalMachineFeatureEvidence {
    X64OptionalMachineFeatureEvidence(
      cpuid7EBX: 0, cpuid7EDX: 0, cpuid7Subleaf1EAX: 0, cpuid7Subleaf1EDX: 0,
      xsaveSubleaf0EAX: x64XSaveOrdinaryComponentMask
        | (xsaveComponent ? X64UserProtectionKeys.xsaveComponentMask : 0),
      xsaveSubleaf1EAX: 0, avx10Subleaf0EBX: 0,
      cpuid7ECX: instructions ? UInt64(1) << 3 : 0)
  }

  let complete = evidence(instructions: true, xsaveComponent: true)
  #expect(complete.userProtectionKeys)
  #expect(complete.userProtectionKeyXSAVEComponent)
  #expect(complete.userProtectionKeyState)
  #expect(complete.intersected(with: complete).userProtectionKeyState)

  let noState = evidence(instructions: true, xsaveComponent: false)
  let noInstructions = evidence(instructions: false, xsaveComponent: true)
  let missingState = complete.intersected(with: noState)
  let missingInstructions = complete.intersected(with: noInstructions)
  #expect(missingState.userProtectionKeys)
  #expect(!missingState.userProtectionKeyXSAVEComponent)
  #expect(!missingState.userProtectionKeyState)
  #expect(!missingInstructions.userProtectionKeys)
  #expect(missingInstructions.userProtectionKeyXSAVEComponent)
  #expect(!missingInstructions.userProtectionKeyState)
}

@Test func keyedUserTranslationsPublishTheKeyOnBaseAndLargeLeaves() {
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8 * 4096, alignment: 16)
  defer { backing.deallocate() }
  guard var user = X64UserTranslation(backing: backing, physical: 0x200000, paBits: 44)
  else {
    Issue.record("missing user translation")
    return
  }
  let baseVA = UInt64(1) << 32
  let insertedBase = user.insert(
    virtual: baseVA, physical: 0x500000, write: true, execute: false, protectionKey: 5)
  let insertedLarge = user.insertLarge(
    virtual: baseVA + (UInt64(1) << 21), physical: 0x600000, write: false, execute: false,
    level: .page2MiB, protectionKey: 6)
  #expect(insertedBase)
  #expect(insertedLarge)

  #expect(X64UserProtectionKeys.protectionKey(of: user.leaf(baseVA) ?? 0) == 5)
  #expect(X64UserProtectionKeys.protectionKey(
    of: user.largeLeaf(baseVA + (UInt64(1) << 21), level: .page2MiB) ?? 0) == 6)
  let invalidKey = user.insert(
    virtual: baseVA + 4096, physical: 0x501000, write: true, execute: false, protectionKey: 16)
  #expect(!invalidKey)
}
