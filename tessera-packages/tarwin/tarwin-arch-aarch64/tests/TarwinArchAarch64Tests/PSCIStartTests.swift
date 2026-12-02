import TarwinArchAarch64
import Testing

@Test func psciAffinityExtractionDropsRawMPIDRControlBits() {
  // Raw MPIDR contains control/non-affinity bits outside Aff0...Aff3;
  // none are part of the PSCI affinity operand.
  let raw = UInt64(1 << 31 | 1 << 30 | 1 << 25) | 0x12 << 32 | 0x03 << 16 | 0x02 << 8 | 0x01
  #expect(armPSCIAffinityID(rawMPIDR: raw) == 0x0000_0012_0003_0201)
  #expect(armPSCIAffinityIDIsValid(armPSCIAffinityID(rawMPIDR: raw)))
  #expect(!armPSCIAffinityIDIsValid(raw))
  #expect(!armPSCIAffinityIDIsValid(1 << 40))
  #expect(!armPSCIAffinityIDIsValid(1 << 24))
}
