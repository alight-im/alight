import TarwinObject
import TarwinProbe
import TarwinProbeKernel
import TarwinProbeVerified
import Testing

private struct CapacityBacking: ProbeVerifiedBacking {
  func sealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool { false }
  func unsealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) {}
  func sealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) -> Bool { false }
  func unsealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) {}
  func pinVerifiedProbeMap(
    _ memory: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> ProbeMapMemory? { nil }
  func unpinVerifiedProbeMap(_ token: UInt64) {}
  func verifiedProbeMapKey() -> (UInt64, UInt64) { (0, 0) }
  func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64) { (0, 0) }
  func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool { false }
}

@Test func integrationCapacityIsExactAndOverflowSafe() {
  typealias Integration = VerifiedProbeKernelIntegration<ProbeMemoryVerificationTrust, CapacityBacking>
  let signature = ProbeDeviceSignatureLayout.bytes
  #expect(Integration.validImageCapacity(maximumImageBytes: 4096, imageSlotBytes: 4096 + signature))
  #expect(!Integration.validImageCapacity(maximumImageBytes: 4096, imageSlotBytes: 4095 + signature))
  #expect(!Integration.validImageCapacity(maximumImageBytes: UInt64.max, imageSlotBytes: UInt64.max))
  #expect(!Integration.validImageCapacity(maximumImageBytes: 1, imageSlotBytes: signature))
  #expect(!Integration.validImageCapacity(maximumImageBytes: 0, imageSlotBytes: UInt64.max))
}
