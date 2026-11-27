import KCore
import Testing

@Test func checkedArithmeticNeverWrapsIntoPermission() {
  #expect(checkedSum(UInt64(3), UInt64(4)) == 7)
  #expect(checkedSum(UInt64.max, UInt64(1)) == nil)
  #expect(checkedDifference(UInt64(3), UInt64(4)) == nil)
  #expect(checkedProduct(UInt64(1) << 32, UInt64(1) << 32) == nil)
  #expect(alignedUp(UInt64(0x1001), alignment: 0x1000) == 0x2000)
  #expect(alignedUp(UInt64.max, alignment: 0x1000) == nil)
  #expect(alignedUp(UInt64(8), alignment: 3) == nil)
  #expect(alignedDown(UInt64(0x1fff), alignment: 0x1000) == 0x1000)
  #expect(quotientRoundedUp(UInt64(65), divisor: 64) == 2)
  #expect(quotientRoundedUp(UInt64.max, divisor: 1) == UInt64.max)
  #expect(quotientRoundedUp(UInt64.max, divisor: 2) == nil)
}
