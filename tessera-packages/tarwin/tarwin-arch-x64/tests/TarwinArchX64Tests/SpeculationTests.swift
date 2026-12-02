import Testing
import TarwinArchX64

@Test func processPredictionBarrierFollowsJobObjectIdentity() {
  #expect(!x64ProcessPredictionBarrierRequired(fromJob: 41, toJob: 41))
  #expect(x64ProcessPredictionBarrierRequired(fromJob: 41, toJob: 42))
  #expect(x64ProcessPredictionBarrierRequired(fromJob: 0, toJob: 41))
  #expect(x64ProcessPredictionBarrierRequired(fromJob: 41, toJob: 0))
  #expect(x64ProcessPredictionBarrierRequired(fromJob: 0, toJob: 0))
}

@Test func branchPredictionBarrierDiscoveryUsesEitherVendorEnumeration() {
  var words = [UInt64](repeating: 0, count: 32)
  words[0] = 13
  words[4] = 0x80000007
  func features() -> X64TargetFeatures {
    words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }
  #expect(!features().indirectBranchPredictionBarrier)
  words[15] = 1 << 26
  #expect(features().indirectBranchPredictionBarrier)
  words[15] = 0
  words[29] = 1 << 12
  #expect(features().indirectBranchPredictionBarrier)
  words[29] = 0
  #expect(!features().indirectBranchPredictionBarrier)
}
