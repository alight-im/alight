import TarwinObject
import Testing

// Central section 34 object/IPC conformance pins for the implemented
// handle-table primitive. These are host component evidence, not native or
// QEMU suite results; the acceptance controller still requires the complete
// on-target objects.types-rights-signals case.

@Test func objectKindNumberingAndHolesAreSpecExact() {
  #expect(TarwinKind.none == 0)
  #expect(TarwinKind.port == 1)
  #expect(TarwinKind.event == 2)
  #expect(TarwinKind.eventPair == 3)
  #expect(TarwinKind.timer == 4)
  #expect(TarwinKind.channel == 5)
  #expect(TarwinKind.memory == 6)
  #expect(TarwinKind.thread == 7)
  #expect(TarwinKind.process == 8)
  #expect(TarwinKind.job == 9)
  #expect(TarwinKind.node == 10)
  #expect(TarwinKind.file == 11)
  #expect(TarwinKind.watch == 12)
  #expect(TarwinKind.endpoint == 13)
  #expect(TarwinKind.stream == 14)
  #expect(TarwinKind.wakeLock == 15)
  #expect(TarwinKind.presence == 16)
  #expect(TarwinKind.interrupt == 19)
  #expect(TarwinKind.mmioRange == 20)
  #expect(TarwinKind.dmaBuffer == 21)
  #expect(TarwinKind.iommuDomain == 22)
  #expect(TarwinKind.deviceSlot == 23)
  #expect(TarwinKind.virtualMachine == 24)
  #expect(TarwinKind.virtualCpu == 25)
  #expect(TarwinKind.probe == 26)
  #expect(TarwinKind.resource == 27)
  #expect(TarwinKind.service == 28)
  #expect(TarwinKind.ring == 29)
  #expect(TarwinKind.workInterval == 30)
  #expect(TarwinKind.performanceSession == 31)
  #expect(TarwinKind.fence == 32)
  for kind: UInt32 in 1...16 { #expect(objectKindAllocated(kind)) }
  #expect(!objectKindAllocated(0))
  #expect(!objectKindAllocated(17))
  #expect(!objectKindAllocated(18))
  for kind: UInt32 in 19...32 { #expect(objectKindAllocated(kind)) }
  #expect(!objectKindAllocated(33))
}

@Test func genericRightAndSignalBitAssignmentsAreSpecExact() {
  #expect(TarwinRights.duplicate == 1 << 0)
  #expect(TarwinRights.transfer == 1 << 1)
  #expect(TarwinRights.read == 1 << 2)
  #expect(TarwinRights.write == 1 << 3)
  #expect(TarwinRights.map == 1 << 4)
  #expect(TarwinRights.execute == 1 << 5)
  #expect(TarwinRights.signal == 1 << 6)
  #expect(TarwinRights.wait == 1 << 7)
  #expect(TarwinRights.inspect == 1 << 8)
  #expect(TarwinRights.manage == 1 << 9)
  #expect(TarwinRights.setProperty == 1 << 10)
  #expect(TarwinRights.enumerate == 1 << 11)
  #expect(TarwinRights.create == 1 << 12)
  #expect(TarwinRights.delete == 1 << 13)
  #expect(TarwinRights.traverse == 1 << 14)
  #expect(TarwinRights.grant == 1 << 15)
  #expect(TarwinRights.genericMask == 0xffff)
  #expect(TarwinRights.validMask == 0xffff_ffff)
  #expect(TarwinRights.same == UInt64.max)
  #expect(TarwinSignal.readable == 1 << 0)
  #expect(TarwinSignal.writable == 1 << 1)
  #expect(TarwinSignal.peerClosed == 1 << 2)
  #expect(TarwinSignal.signaled == 1 << 3)
  #expect(TarwinSignal.terminated == 1 << 4)
  #expect(TarwinSignal.error == 1 << 5)
  #expect(TarwinSignal.overrun == 1 << 6)
  #expect(TarwinSignal.user0 == 1 << 24)
  #expect(TarwinSignal.userMask == 0xff00_0000)
}

@Test func handleNameLayoutAndGenerationRulesAreSpecExact() {
  #expect(HandleLayout.maximumSlots == 1_048_576)
  #expect(HandleLayout.defaultSlots == 65_536)
  #expect(HandleLayout.indexMask == 0xfffff)
  #expect(HandleLayout.lastGeneration == 0xf_ffff_ffff)
  var slot = unusedHandleSlot()
  let installed = slot.install(42, TarwinKind.channel, TarwinRights.read, TarwinRights.validMask)
  #expect(installed)
  let index: UInt32 = 0xabcde
  let salt: UInt8 = 0xa5
  let name = slot.name(salt, index)
  #expect(name == (UInt64(salt) << 56) | (UInt64(1) << 20) | UInt64(index))
  #expect(handleIndex(name) == index)
  #expect(slot.check(name, salt, index, TarwinKind.channel, TarwinRights.read) == .allowed)
  #expect(slot.check(0, salt, index, TarwinKind.channel, TarwinRights.read) == .invalidHandle)
  #expect(slot.check(name, salt, index, TarwinKind.port, TarwinRights.read) == .wrongType)
  #expect(slot.check(name, salt, index, TarwinKind.channel, TarwinRights.write) == .accessDenied)
  #expect(slot.revoke() == 42)
  #expect(slot.generation == 2)
  #expect(slot.name(salt, index) == 0)

}

@Test func rightsDerivationNeverExpandsAndSameIsOnlyADuplicateSentinel() {
  let source = TarwinRights.duplicate | TarwinRights.read | TarwinRights.transfer
  #expect(handleMayDerive(source, TarwinRights.read, false))
  #expect(handleMayDerive(source, TarwinRights.read | TarwinRights.transfer, true))
  #expect(!handleMayDerive(source, TarwinRights.write, false))
  #expect(!handleMayDerive(source & ~TarwinRights.duplicate, TarwinRights.read, true))
  #expect(handleMayDerive(source, TarwinRights.same, true))
  #expect(!handleMayDerive(source, TarwinRights.same, false))
}
