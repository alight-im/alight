import Testing
import TarwinArchX64

@Test func mmioAccessValidationRequiresCanonicalAlignedKernelAddresses() {
  for la57 in [false, true] {
    let kernel = x64KernelHalfBase(la57: la57)
    #expect(x64MMIOAccessValid(kernel, width: 1, la57: la57))
    #expect(x64MMIOAccessValid(kernel + 2, width: 2, la57: la57))
    #expect(x64MMIOAccessValid(kernel + 4, width: 4, la57: la57))
    #expect(x64MMIOAccessValid(kernel + 8, width: 8, la57: la57))

    #expect(!x64MMIOAccessValid(0, width: 1, la57: la57))
    #expect(!x64MMIOAccessValid(kernel + 1, width: 2, la57: la57))
    #expect(!x64MMIOAccessValid(kernel + 2, width: 4, la57: la57))
    #expect(!x64MMIOAccessValid(kernel + 4, width: 8, la57: la57))
    #expect(!x64MMIOAccessValid(kernel, width: 3, la57: la57))
  }

  // An address canonical only in LA57's larger kernel half is not retroactively
  // valid evidence for a four-level machine.
  let la57Only = x64KernelHalfBase(la57: true) + 8
  if la57Only < x64KernelHalfBase(la57: false) {
    #expect(x64MMIOAccessValid(la57Only, width: 8, la57: true))
    #expect(!x64MMIOAccessValid(la57Only, width: 8, la57: false))
  }
}
