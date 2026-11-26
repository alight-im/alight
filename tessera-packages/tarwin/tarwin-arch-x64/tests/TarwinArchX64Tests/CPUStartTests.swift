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

private func validAPPublication(
  la57: Bool = false
) -> (cr0: UInt64, cr3: UInt64, cr4: UInt64, efer: UInt64, cet: UInt64,
  token: UInt64, stack: UInt64, perCPU: UInt64, entry: UInt64, cpu: UInt64,
  secondaryEntry: UInt64) {
  let high: UInt64 = 0xffff_8000_0000_0000
  return (
    cr0: X64CR0.tarwinRequired,
    cr3: 0x2000,
    cr4: X64CR4.pae | X64CR4.osfxsr | X64CR4.osxmmexcpt | X64CR4.osxsave
      | X64CR4.tarwinMandatory | (la57 ? X64CR4.la57 : 0),
    efer: X64EFER.tarwinMandatory,
    cet: X64SupervisorCET.tarwinKernel,
    token: high + 0x2ff8,
    stack: high + 0x6000,
    perCPU: high + 0x4000,
    entry: high + 0x1000,
    cpu: 7,
    secondaryEntry: high + 0x1800
  )
}

@Test func apTrampolinePublicationRoundTripsTheArchitecturalHandoff() {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64APTrampoline.bytes, alignment: 4096)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  let publication = validAPPublication()
  #expect(X64APTrampoline.valid(
    cr0: publication.cr0, cr3: publication.cr3, cr4: publication.cr4,
    efer: publication.efer, supervisorCET: publication.cet,
    shadowToken: publication.token, stackTop: publication.stack,
    perCPUBase: publication.perCPU, entry: publication.entry,
    cpuID: publication.cpu, la57: false, secondaryEntry: publication.secondaryEntry))
  #expect(X64APTrampoline.encode(
    into: storage, cr0: publication.cr0, cr3: publication.cr3,
    cr4: publication.cr4, efer: publication.efer,
    supervisorCET: publication.cet, shadowToken: publication.token,
    stackTop: publication.stack, perCPUBase: publication.perCPU,
    entry: publication.entry, cpuID: publication.cpu, la57: false,
    secondaryEntry: publication.secondaryEntry))
  guard let decoded = X64APTrampoline.decode(UnsafeRawBufferPointer(storage)) else {
    Issue.record("decode failed")
    return
  }
  #expect(decoded.cr0 == publication.cr0)
  #expect(decoded.cr3 == publication.cr3)
  #expect(decoded.cr4 == publication.cr4)
  #expect(decoded.efer == publication.efer)
  #expect(decoded.supervisorCET == publication.cet)
  #expect(decoded.shadowToken == publication.token)
  #expect(decoded.stackTop == publication.stack)
  #expect(decoded.perCPUBase == publication.perCPU)
  #expect(decoded.entry == publication.entry)
  #expect(decoded.cpuID == publication.cpu)
  #expect(decoded.status == 0)
  #expect(decoded.secondaryEntry == publication.secondaryEntry)
  #expect(X64APTrampoline.valid(
    cr0: decoded.cr0, cr3: decoded.cr3, cr4: decoded.cr4, efer: decoded.efer,
    supervisorCET: decoded.supervisorCET, shadowToken: decoded.shadowToken,
    stackTop: decoded.stackTop, perCPUBase: decoded.perCPUBase,
    entry: decoded.entry, cpuID: decoded.cpuID, la57: false,
    secondaryEntry: decoded.secondaryEntry))
}

@Test func apTrampolineValidationRejectsAnUnsafeOrUnexecutablePublication() {
  let publication = validAPPublication()
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64APTrampoline.bytes, alignment: 4096)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  func encodes(cr0: UInt64? = nil, cr3: UInt64? = nil, cr4: UInt64? = nil,
    efer: UInt64? = nil, cet: UInt64? = nil, token: UInt64? = nil,
    stack: UInt64? = nil, perCPU: UInt64? = nil, entry: UInt64? = nil,
    la57: Bool = false) -> Bool {
    X64APTrampoline.encode(
      into: storage, cr0: cr0 ?? publication.cr0, cr3: cr3 ?? publication.cr3,
      cr4: cr4 ?? publication.cr4, efer: efer ?? publication.efer,
      supervisorCET: cet ?? publication.cet, shadowToken: token ?? publication.token,
      stackTop: stack ?? publication.stack, perCPUBase: perCPU ?? publication.perCPU,
      entry: entry ?? publication.entry, cpuID: publication.cpu, la57: la57,
      secondaryEntry: publication.secondaryEntry)
  }
  #expect(!encodes(cr0: publication.cr0 | X64CR0.cacheDisable))
  #expect(!encodes(cr0: publication.cr0 & ~X64CR0.paging))
  #expect(!encodes(cr3: 0))
  #expect(!encodes(cr3: UInt64(1) << 32))
  #expect(!encodes(cr3: 0x2800))
  #expect(!encodes(cr4: publication.cr4 & ~X64CR4.cet))
  #expect(!encodes(cr4: publication.cr4 | X64CR4.la57))
  #expect(encodes(cr4: publication.cr4 | X64CR4.la57, la57: true))
  #expect(!encodes(efer: publication.efer & ~X64EFER.lme))
  #expect(!encodes(efer: publication.efer | X64EFER.lma))
  #expect(!encodes(cet: publication.cet & ~X64SupervisorCET.shadowStackEnable))
  #expect(!encodes(token: 0x1000))
  #expect(!encodes(token: publication.token + 4))
  #expect(!encodes(stack: publication.stack + 8))
  #expect(!encodes(perCPU: publication.perCPU + 32))
  #expect(!encodes(entry: 0x1000))
}

@Test func apTrampolineValidationRejectsAMissingOrUserHalfSecondaryEntry() {
  let publication = validAPPublication()
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: X64APTrampoline.bytes, alignment: 4096)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  func encodes(secondaryEntry: UInt64) -> Bool {
    X64APTrampoline.encode(
      into: storage, cr0: publication.cr0, cr3: publication.cr3,
      cr4: publication.cr4, efer: publication.efer,
      supervisorCET: publication.cet, shadowToken: publication.token,
      stackTop: publication.stack, perCPUBase: publication.perCPU,
      entry: publication.entry, cpuID: publication.cpu, la57: false,
      secondaryEntry: secondaryEntry)
  }
  #expect(encodes(secondaryEntry: publication.secondaryEntry))
  #expect(!encodes(secondaryEntry: 0))
  #expect(!encodes(secondaryEntry: 0x1000))
  #expect(!encodes(secondaryEntry: 0x7fff_ffff_ffff))
}
