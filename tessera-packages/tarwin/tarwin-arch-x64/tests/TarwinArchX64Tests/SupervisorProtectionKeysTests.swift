import Testing
import TarwinArchX64

@Test func pksFeatureEvidenceIsOptionalAndExactCpuid() {
  var snapshot = [UInt64](repeating: 0, count: 32)
  snapshot[0] = 13
  snapshot[4] = 0x80000007
  let baseline = [
    (10, [0, 1, 9, 12, 13, 19, 20, 22, 23, 25, 26, 28, 29, 30]),
    (13, [3, 5, 7, 8, 9, 18, 20]), (14, [2, 7, 9, 10]), (15, [20]),
    (18, [0, 5]), (24, [0, 1, 2]),
  ]
  for (row, bits) in baseline {
    for bit in bits { snapshot[row] |= 1 << bit }
  }
  func read(_ words: [UInt64]) -> X64TargetFeatures {
    words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }

  #expect(read(snapshot).namedBaseline)
  #expect(!read(snapshot).supervisorProtectionKeys)
  snapshot[14] |= UInt64(1) << 31
  #expect(read(snapshot).supervisorProtectionKeys)
  #expect(read(snapshot).namedBaseline)
  #expect(X64CR4.pks == UInt64(1) << 24)
  #expect(X64CR4.tarwinMandatory & X64CR4.pks == 0)
}

@Test func pksKernelLeafEncodingUsesOnlyTheArchitecturalKeyField() {
  let base = x64KernelPageCached(
    0x200000, paBits: 48, write: false, execute: false, cachePolicy: .writeBack)
  #expect(base != 0)
  #expect(X64SupervisorProtectionKeys.protectionKey(of: base) == 0)

  let keyed = x64KernelPageCached(
    0x200000, paBits: 48, write: false, execute: false, cachePolicy: .writeBack,
    protectionKey: 13)
  #expect(keyed == base | (UInt64(13) << 59))
  #expect(X64SupervisorProtectionKeys.protectionKey(of: keyed) == 13)
  #expect(x64KernelPageCached(
    0x200000, paBits: 48, write: false, execute: false, cachePolicy: .writeBack,
    protectionKey: 16) == 0)

  let large = x64KernelLargePageCached(
    0x200000, paBits: 48, write: false, execute: false, cachePolicy: .writeBack,
    level: .page2MiB, protectionKey: 15)
  #expect(large & X64SupervisorProtectionKeys.leafKeyMask == UInt64(15) << 59)
  #expect(x64KernelLargePageCached(
    0x200000, paBits: 48, write: false, execute: false, cachePolicy: .writeBack,
    level: .page2MiB, protectionKey: 16) == 0)
}

@Test func pksLeafRetaggingPreservesEveryNonKeyBitAndRejectsUserLeaves() {
  let base = x64KernelPageCached(
    0x400000, paBits: 48, write: true, execute: false, cachePolicy: .writeCombining,
    global: true)
  #expect(base != 0)
  let key3 = X64SupervisorProtectionKeys.withProtectionKey(base, key: 3)
  #expect(key3 == (base & ~X64SupervisorProtectionKeys.leafKeyMask) | (UInt64(3) << 59))
  #expect(key3.map { X64SupervisorProtectionKeys.withProtectionKey($0, key: 0) } == base)

  let userLeaf = x64UserPageCached(
    0x400000, paBits: 48, write: true, execute: false, cachePolicy: .writeBack)
  #expect(userLeaf != 0)
  #expect(X64SupervisorProtectionKeys.withProtectionKey(userLeaf, key: 3) == nil)
  #expect(X64SupervisorProtectionKeys.withProtectionKey(base & ~UInt64(1), key: 3) == nil)
  #expect(X64SupervisorProtectionKeys.withProtectionKey(base, key: 16) == nil)
}

@Test func pkrsPairsAndGatedWriterOpeningAreExact() {
  #expect(X64SupervisorProtectionKeys.msr == 0x6e1)
  #expect(X64SupervisorProtectionKeys.pkrs() == 0)

  let value = X64SupervisorProtectionKeys.pkrs(
    accessDisabledKeys: (1 << 2) | (1 << 15), writeDisabledKeys: (1 << 2) | (1 << 7))
  #expect(value & 0xffff_ffff_0000_0000 == 0)
  let pair2 = X64SupervisorProtectionKeys.pkrsPair(value, key: 2)
  let pair15 = X64SupervisorProtectionKeys.pkrsPair(value, key: 15)
  let pair7 = X64SupervisorProtectionKeys.pkrsPair(value, key: 7)
  #expect(pair2?.accessDisabled == true && pair2?.writeDisabled == true)
  #expect(pair15?.accessDisabled == true && pair15?.writeDisabled == false)
  #expect(pair7?.accessDisabled == false && pair7?.writeDisabled == true)
  #expect(!X64SupervisorProtectionKeys.pkrsAllowsAccess(value, key: 2))
  #expect(!X64SupervisorProtectionKeys.pkrsAllowsWrite(value, key: 7))
  #expect(X64SupervisorProtectionKeys.pkrsAllowsWrite(value, key: 0))

  let opening = X64SupervisorProtectionKeys.pkrsOpeningKeyForWrite(value, key: 2)
  #expect(opening == value & ~(UInt64(3) << 4))
  #expect(opening.map { X64SupervisorProtectionKeys.pkrsAllowsWrite($0, key: 2) } == true)
  let opened15 = opening.flatMap { X64SupervisorProtectionKeys.pkrsPair($0, key: 15) }
  let opened7 = opening.flatMap { X64SupervisorProtectionKeys.pkrsPair($0, key: 7) }
  #expect(opened15?.accessDisabled == true && opened15?.writeDisabled == false)
  #expect(opened7?.accessDisabled == false && opened7?.writeDisabled == true)

  let closedZeroWrite = X64SupervisorProtectionKeys.pkrs(writeDisabledKeys: 1)
  #expect(X64SupervisorProtectionKeys.pkrsValid(closedZeroWrite))
  #expect(!X64SupervisorProtectionKeys.pkrsTarwinValid(closedZeroWrite))
  #expect(X64SupervisorProtectionKeys.pkrsOpeningKeyForWrite(closedZeroWrite, key: 2) == nil)
  #expect(X64SupervisorProtectionKeys.pkrsOpeningKeyForWrite(value, key: 0) == nil)
  #expect(X64SupervisorProtectionKeys.pkrsTarwinValid(value))

  let high = UInt64(1) << 32
  #expect(!X64SupervisorProtectionKeys.pkrsValid(high))
  #expect(!X64SupervisorProtectionKeys.pkrsTarwinValid(high))
  #expect(X64SupervisorProtectionKeys.pkrsOpeningKeyForWrite(high, key: 0) == nil)
  #expect(X64SupervisorProtectionKeys.pkrsOpeningKeyForWrite(value, key: 16) == nil)
}
