import Testing
import TarwinArchRv64

@Test func rvMachineIdentityPreservesTheSbiBaseFieldOrder() {
  let words: [UInt64] = [0x1122_3344_5566_7788, 0x99aa_bbcc_ddee_ff00, 42]
  let identity = words.withUnsafeBufferPointer { RvMachineIdentity(serialized: $0) }
  #expect(identity?.vendor == 0x1122_3344_5566_7788)
  #expect(identity?.architecture == 0x99aa_bbcc_ddee_ff00)
  #expect(identity?.implementation == 42)
}

@Test func rvMachineIdentityAcceptsZeroAsMachineEvidenceAndRejectsTruncation() {
  let zeros: [UInt64] = [0, 0, 0]
  #expect(zeros.withUnsafeBufferPointer { RvMachineIdentity(serialized: $0) } == RvMachineIdentity(
    vendor: 0, architecture: 0, implementation: 0))
  let truncated: [UInt64] = [1, 2]
  #expect(truncated.withUnsafeBufferPointer { RvMachineIdentity(serialized: $0) } == nil)
}
