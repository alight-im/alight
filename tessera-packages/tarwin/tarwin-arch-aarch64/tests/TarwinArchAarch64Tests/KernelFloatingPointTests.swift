import TarwinArchAarch64
import Testing

@Test func kernelFloatingPointLayoutMatchesAssemblyContract() {
  #expect(ArmKernelFloatingPointLayout.vectors == 0)
  #expect(ArmKernelFloatingPointLayout.fpcr == 512)
  #expect(ArmKernelFloatingPointLayout.fpsr == 520)
  #expect(ArmKernelFloatingPointLayout.size == 528)
  #expect(ArmKernelFloatingPointLayout.alignment == 16)
  #expect(ArmKernelFloatingPointLayout.validStorage(address: 0x1000, count: 528))
  #expect(ArmKernelFloatingPointLayout.validStorage(address: 0x1010, count: 529))
  #expect(!ArmKernelFloatingPointLayout.validStorage(address: 0x1008, count: 528))
  #expect(!ArmKernelFloatingPointLayout.validStorage(address: 0x1000, count: 527))
  #expect(!ArmKernelFloatingPointLayout.validStorage(address: 0, count: 528))
}
