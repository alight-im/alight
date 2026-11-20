import TarwinArchX64
import Testing

@Test func startupIPIsEncodeTheClassicInitSIPISequenceCommands() {
  guard let start = X64StartupIPIs(trampolinePhysical: 0x9000, destination: 0x1020_3040) else {
    Issue.record("startup commands")
    return
  }
  #expect(start.startupVector == 9)
  #expect(start.initAssertCommand.low == (5 << 8) | (1 << 14) | (1 << 15))
  #expect(start.initAssertCommand.high == 0x1020_3040)
  #expect(start.initDeassertCommand.low == (5 << 8) | (1 << 15))
  #expect(start.initDeassertCommand.high == 0x1020_3040)
  #expect(start.startupCommand.low == 9 | (6 << 8))
  #expect(start.startupCommand.high == 0x1020_3040)
  #expect(X64StartupIPIs(trampolinePhysical: 0, destination: 1) == nil)
  #expect(X64StartupIPIs(trampolinePhysical: 0x1800, destination: 1) == nil)
  #expect(X64StartupIPIs(trampolinePhysical: 1 << 20, destination: 1) == nil)
}

@Test func acpiWakeupMailboxUsesTheExact4096ByteLayout() {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  #expect(X64ACPIWakeupMailbox.encodeWakeRequest(
    into: storage, apicID: 0x1020_3040, entryPhysical: 0x8000))
  let state = X64ACPIWakeupMailbox.decodeCommandState(UnsafeRawBufferPointer(storage))
  #expect(state?.command == X64ACPIWakeupMailbox.commandWake)
  #expect(state?.apicID == 0x1020_3040)
  #expect(state?.entryPhysical == 0x8000)
  #expect(storage.load(fromByteOffset: 2, as: UInt16.self) == 0)
  #expect(!X64ACPIWakeupMailbox.encodeWakeRequest(into: storage, apicID: 1, entryPhysical: 0))
  #expect(!X64ACPIWakeupMailbox.encodeWakeRequest(into: storage, apicID: 1, entryPhysical: 0x1800))
  #expect(!X64ACPIWakeupMailbox.encodeWakeRequest(into: storage, apicID: 1, entryPhysical: 1 << 52))
}
