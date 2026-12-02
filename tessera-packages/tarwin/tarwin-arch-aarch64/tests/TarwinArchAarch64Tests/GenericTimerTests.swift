import TarwinArchAarch64
import Testing

@Test func el2PhysicalTimerControlUsesExactWriteableAndStatusBits() {
  let enabled = ArmEL2PhysicalTimerControl(enable: true, interruptMasked: false)
  #expect(enabled.rawValue == 1)
  #expect(enabled.enabled)
  #expect(!enabled.interruptIsMasked)
  #expect(!enabled.interruptIsAsserted)

  let masked = ArmEL2PhysicalTimerControl(enable: true, interruptMasked: true)
  #expect(masked.rawValue == 3)
  #expect(masked.enabled)
  #expect(masked.interruptIsMasked)

  guard let asserted = ArmEL2PhysicalTimerControl(rawValue: 5) else {
    Issue.record("architected control plus status rejected")
    return
  }
  #expect(asserted.enabled)
  #expect(!asserted.interruptIsMasked)
  #expect(asserted.interruptIsAsserted)

  // Constructed write values never carry the read-only ISTATUS bit, while
  // reserved bits in a hardware read are rejected rather than preserved.
  #expect(ArmEL2PhysicalTimerControl(enable: false, interruptMasked: false).rawValue == 0)
  #expect(ArmEL2PhysicalTimerControl(rawValue: 8) == nil)
  #expect(ArmEL2PhysicalTimerControl(rawValue: UInt64.max) == nil)
}
