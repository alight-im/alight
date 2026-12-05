import TarwinArchAarch64
import Testing

@Test func userCounterAccessUsesExactVHEHostGrantBits() {
  #expect(ArmUserCounterAccess.physicalCounter.rawValue == 1)
  #expect(ArmUserCounterAccess.virtualCounter.rawValue == 2)
  #expect(ArmUserCounterAccess.virtualTimer.rawValue == 1 << 8)
  #expect(ArmUserCounterAccess.physicalTimer.rawValue == 1 << 9)
  #expect(ArmUserCounterAccess.validBits == 0x303)
  #expect(ArmUserCounterAccess.processMonotonicCounter == [.virtualCounter])
  #expect(ArmUserCounterAccess.processMonotonicCounter.isArchitecturallyExact)
  #expect(!ArmUserCounterAccess(rawValue: 1 << 10).isArchitecturallyExact)
}

@Test func counterControlWriteReplacesOnlyTheOwnedAccessField() {
  let current = UInt64(1) << 12 | UInt64(1) << 19 | 0x201
  let access: ArmUserCounterAccess = [.virtualCounter, .virtualTimer]
  #expect(armCounterControlWriteValue(current: current, access: access) == current & ~UInt64(0x303) | 0x102)
  #expect(
    armCounterControlWriteValue(
      current: current, access: ArmUserCounterAccess(rawValue: 1 << 10)) == nil)
  #expect(
    armCounterControlWriteValue(
      current: current, access: ArmUserCounterAccess(rawValue: UInt64(1) << 63)) == nil)
}

@Test func virtualCounterOffsetPreservesEverySignedBitPattern() {
  #expect(ArmVirtualCounterOffset.zero.rawValue == 0)
  #expect(ArmVirtualCounterOffset(signed: -1).rawValue == UInt64.max)
  #expect(ArmVirtualCounterOffset(rawValue: UInt64.max).signed == -1)
  #expect(ArmVirtualCounterOffset(signed: Int64.min).rawValue == 1 << 63)
  #expect(ArmVirtualCounterOffset(rawValue: 1 << 63).signed == Int64.min)
}
