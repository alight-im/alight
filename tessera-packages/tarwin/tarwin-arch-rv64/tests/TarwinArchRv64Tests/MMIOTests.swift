import Testing
import TarwinArchRv64

@Test func mmioAccessValidationRequiresCanonicalAlignedKernelAddresses() {
  for sv57 in [false, true] {
    let kernel = rvKernelHalfBase(sv57: sv57)
    #expect(rvMMIOAccessValid(kernel, width: 1, sv57: sv57))
    #expect(rvMMIOAccessValid(kernel + 2, width: 2, sv57: sv57))
    #expect(rvMMIOAccessValid(kernel + 4, width: 4, sv57: sv57))
    #expect(rvMMIOAccessValid(kernel + 8, width: 8, sv57: sv57))

    #expect(!rvMMIOAccessValid(0, width: 1, sv57: sv57))
    #expect(!rvMMIOAccessValid(kernel + 1, width: 2, sv57: sv57))
    #expect(!rvMMIOAccessValid(kernel + 2, width: 4, sv57: sv57))
    #expect(!rvMMIOAccessValid(kernel + 4, width: 8, sv57: sv57))
    #expect(!rvMMIOAccessValid(kernel, width: 3, sv57: sv57))
  }

  let sv57Only = rvKernelHalfBase(sv57: true) + 8
  if sv57Only < rvKernelHalfBase(sv57: false) {
    #expect(rvMMIOAccessValid(sv57Only, width: 8, sv57: true))
    #expect(!rvMMIOAccessValid(sv57Only, width: 8, sv57: false))
  }
}
