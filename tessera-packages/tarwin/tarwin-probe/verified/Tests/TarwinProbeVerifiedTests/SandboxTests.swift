import TarwinProbe
import TarwinProbeEntries
import TarwinProbeVerified
import Testing

// The test process is not running a probe, so the architecture-port answer is
// empty. Providing the port symbol also proves that the helper entries link
// through exactly one composition-supplied current-frame function.
@_cdecl("tarwin_probe_current_frame")
func verifiedProbeTestCurrentFrame() -> UnsafeMutableRawPointer? { nil }

@Test func helperVectorIsInstalledBelowCanonicalTextOnly() {
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 2 * 4096, alignment: 4096)
  defer { memory.deallocate() }
  let text = UnsafeMutableRawBufferPointer(start: memory.baseAddress! + 4096, count: 16)
  #expect(installProbeHelperVector(belowText: text, stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000))
  guard let vector = probeHelperVectorPage(belowText: text) else {
    Issue.record("no helper vector page below aligned text")
    return
  }
  for raw in 0..<ProbeHelperVector.slots {
    let helper = ProbeHelper(rawValue: raw)!
    var word: UInt64 = 0
    for byte in 0..<8 {
      word |= UInt64(vector[Int(raw * 8) + byte]) << UInt64(byte * 8)
    }
    #expect(word == probeHelperEntryAddress(helper))
  }
  let guardOffset = Int(ProbeHelperVector.guardSlot * ProbeHelperVector.slotBytes)
  let failureOffset = Int(ProbeHelperVector.failureSlot * ProbeHelperVector.slotBytes)
  let zeroOffset = failureOffset + Int(ProbeHelperVector.slotBytes)
  #expect(vector.loadUnaligned(fromByteOffset: guardOffset, as: UInt64.self).littleEndian == 0x1122_3344_5566_7700)
  #expect(vector.loadUnaligned(fromByteOffset: failureOffset, as: UInt64.self).littleEndian == 0x9000)
  #expect(vector[zeroOffset...].allSatisfy { $0 == 0 })
  #expect(installedProbeHelperVectorIsExact(belowText: text, stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000))

  vector[8] ^= 1
  #expect(!installedProbeHelperVectorIsExact(belowText: text, stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000))
  #expect(installProbeHelperVector(belowText: text, stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000))
  #expect(installedProbeHelperVectorIsExact(belowText: text, stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000))
  vector[4095] = 1
  #expect(!installedProbeHelperVectorIsExact(belowText: text, stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000))

  let unalignedText = UnsafeMutableRawBufferPointer(start: memory.baseAddress! + 4097, count: 16)
  #expect(probeHelperVectorPage(belowText: unalignedText) == nil)
  #expect(!installProbeHelperVector(belowText: unalignedText, stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000))
}

@Test func executionHarnessOwnsFixedPerCPUState() throws {
  let bytes = try #require(ProbeDispatcher.storageBytes(cpus: 2))
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 16)
  defer { storage.deallocate() }
  guard let harness = ProbeExecutionHarness(storage: storage, cpus: 2) else {
    Issue.record("valid per-CPU dispatcher storage refused")
    return
  }
  let cpus = harness.cpus
  let frame0Empty = harness.currentFrame(cpu: 0) == nil
  let frame1Empty = harness.currentFrame(cpu: 1) == nil
  let frame2Invalid = harness.currentFrame(cpu: 2) == nil
  let trapEmpty = harness.trapResume(programCounter: 0x1000, cpu: 0) == nil
  var zeroCPUsRefused = false
  if case .none = ProbeExecutionHarness(storage: storage, cpus: 0) { zeroCPUsRefused = true }
  #expect(cpus == 2)
  #expect(frame0Empty)
  #expect(frame1Empty)
  #expect(frame2Invalid)
  #expect(trapEmpty)
  #expect(zeroCPUsRefused)
}
