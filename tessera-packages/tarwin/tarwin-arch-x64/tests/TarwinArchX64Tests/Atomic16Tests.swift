import Testing
import TarwinArchX64

@Test func atomic16AccessValidationRequiresAlignedCanonicalKernelAddresses() {
  for la57 in [false, true] {
    let kernel = x64KernelHalfBase(la57: la57)
    #expect(x64Atomic16AccessValid(kernel, la57: la57))
    #expect(x64Atomic16AccessValid(kernel + 16, la57: la57))
    #expect(x64Atomic16AccessValid(UInt64.max - 15, la57: la57))

    #expect(!x64Atomic16AccessValid(0, la57: la57))
    #expect(!x64Atomic16AccessValid(kernel - 16, la57: la57))
    #expect(!x64Atomic16AccessValid(kernel + 1, la57: la57))
    #expect(!x64Atomic16AccessValid(kernel + 8, la57: la57))
    #expect(!x64Atomic16AccessValid(UInt64.max, la57: la57))
  }

  // LA57 admits a larger canonical kernel half. That evidence is not a
  // four-level canonical address and must not be widened retroactively.
  let la57Only = x64KernelHalfBase(la57: true) + 16
  if la57Only < x64KernelHalfBase(la57: false) {
    #expect(x64Atomic16AccessValid(la57Only, la57: true))
    #expect(!x64Atomic16AccessValid(la57Only, la57: false))
  }
}
