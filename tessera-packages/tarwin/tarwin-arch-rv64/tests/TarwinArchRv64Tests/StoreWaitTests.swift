import Testing
import TarwinArchRv64

@Test func storeWaitBlockValidationRequiresTheReservedKernelLine() {
  for sv57 in [false, true] {
    let kernel = rvKernelHalfBase(sv57: sv57)
    #expect(rv64StoreWaitBlockValid(kernel, sv57: sv57))
    #expect(rv64StoreWaitBlockValid(kernel + 64, sv57: sv57))
    #expect(!rv64StoreWaitBlockValid(0, sv57: sv57))
    #expect(!rv64StoreWaitBlockValid(kernel + 8, sv57: sv57))
    #expect(!rv64StoreWaitBlockValid(kernel + 32, sv57: sv57))
  }

  let sv57Only = rvKernelHalfBase(sv57: true)
  #expect(rv64StoreWaitBlockValid(sv57Only, sv57: true))
  #expect(!rv64StoreWaitBlockValid(sv57Only, sv57: false))
}

@Test func storeWaitBlockValidationAdmitsTheFinalCanonicalLine() {
  #expect(rv64StoreWaitBlockValid(UInt64.max - 63, sv57: false))
  #expect(!rv64StoreWaitBlockValid(UInt64.max, sv57: false))
}

@Test func storeWaitEncodingMatchesTheAssemblyContract() {
  #expect(Rv64StoreWaitTimeout.shortTimeout.rawValue == 0)
  #expect(Rv64StoreWaitTimeout.noTimeout.rawValue == 1)
  #expect(Rv64StoreWaitOutcome.refused.rawValue == 0)
  #expect(Rv64StoreWaitOutcome.signalled.rawValue == 1)
  #expect(Rv64StoreWaitOutcome.woke.rawValue == 2)
}
