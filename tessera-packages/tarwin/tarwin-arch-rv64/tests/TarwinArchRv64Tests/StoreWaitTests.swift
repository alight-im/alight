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

@Test func idleWakeWordRefusalIsNonMutating() {
  let storage = UnsafeMutableRawPointer.allocate(byteCount: 128, alignment: 64)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0xa5, count: 128)

  // Hosted memory is in the user/low half rather than an rv64 kernel-half
  // reservation block. Rejection must happen before the initializer's zeroing
  // so a failed publication cannot destroy caller memory.
  #expect(unsafe Rv64IdleWakeWord(storage: storage, bytes: 128) == nil)
  #expect(unsafe Rv64IdleWakeWord(storage: storage, bytes: Rv64IdleWakeWord.blockBytes - 1) == nil)
  for offset in 0..<128 {
    #expect(storage.load(fromByteOffset: offset, as: UInt8.self) == 0xa5)
  }
}
