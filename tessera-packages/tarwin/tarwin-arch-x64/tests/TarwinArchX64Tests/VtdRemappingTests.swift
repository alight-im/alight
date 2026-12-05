import TarwinArchX64
import Testing

@Test func vtdInterruptRemappingAdmissionUsesCapabilityAndColdStatusEvidence() {
  let ir = X64VtdExtendedCapability.interruptRemapping
  let eim = X64VtdExtendedCapability.extendedInterruptMode
  #expect(x64VtdInterruptRemappingSupported(extendedCapabilities: ir | eim, x2APIC: true))
  #expect(x64VtdInterruptRemappingSupported(extendedCapabilities: ir, x2APIC: false))
  #expect(!x64VtdInterruptRemappingSupported(extendedCapabilities: ir, x2APIC: true))
  #expect(!x64VtdInterruptRemappingSupported(extendedCapabilities: eim, x2APIC: true))

  #expect(x64VtdColdInterruptRemappingStatus(0))
  #expect(x64VtdColdInterruptRemappingStatus(X64VtdGlobalControl.translationEnable))
  #expect(!x64VtdColdInterruptRemappingStatus(X64VtdGlobalControl.setInterruptRemappingTablePointer))
  #expect(!x64VtdColdInterruptRemappingStatus(X64VtdGlobalControl.interruptRemappingEnable))
  #expect(!x64VtdColdInterruptRemappingStatus(X64VtdGlobalControl.compatibilityFormatInterrupts))
}

@Test func vtdInterruptTablePointerCarriesExtentAndExtendedModeExactly() {
  let table = x64VtdInterruptRemappingTablePointer(
    physical: 0x32000, indexBits: 8, hostAddressBits: 48, x2APIC: true)
  #expect(table == 0x32000 | 7 | (1 << 11))
  #expect(x64VtdInterruptRemappingTablePointer(
    physical: 0x32000, indexBits: 8, hostAddressBits: 48, x2APIC: false) == 0x32000 | 7)
  #expect(x64VtdInterruptRemappingTablePointer(
    physical: 0x32001, indexBits: 8, hostAddressBits: 48, x2APIC: true) == nil)
  #expect(x64VtdInterruptRemappingTablePointer(
    physical: 0, indexBits: 8, hostAddressBits: 48, x2APIC: true) == nil)
  #expect(x64VtdInterruptRemappingTablePointer(
    physical: 0x32000, indexBits: 0, hostAddressBits: 48, x2APIC: true) == nil)
  #expect(x64VtdInterruptRemappingTablePointer(
    physical: 0x32000, indexBits: 17, hostAddressBits: 48, x2APIC: true) == nil)
  #expect(x64VtdInterruptRemappingTablePointer(
    physical: 0x32000, indexBits: 8, hostAddressBits: 31, x2APIC: true) == nil)
}

@Test func vtdInterruptTablePointerRejectsAnExtentBeyondHostEvidence() {
  let limit = UInt64(1) << 32
  let bytes = UInt64(16) << 8
  #expect(x64VtdInterruptRemappingTablePointer(
    physical: limit - bytes, indexBits: 8, hostAddressBits: 32, x2APIC: true) != nil)
  #expect(x64VtdInterruptRemappingTablePointer(
    physical: limit - bytes + 4096, indexBits: 8, hostAddressBits: 32, x2APIC: true) == nil)
}

@Test func vtdGlobalCommandDropsOldOneShotsWhilePreservingPersistentState() {
  let persistent = X64VtdGlobalControl.translationEnable
    | X64VtdGlobalControl.queuedInvalidationEnable
  let stale = X64VtdGlobalControl.setRootTablePointer
    | X64VtdGlobalControl.setFaultLogPointer
    | X64VtdGlobalControl.writeBufferFlush
    | X64VtdGlobalControl.setInterruptRemappingTablePointer
  let status = persistent | stale
  #expect(x64VtdGlobalCommand(status: status, request: .setTablePointer)
    == persistent | X64VtdGlobalControl.setInterruptRemappingTablePointer)
  #expect(x64VtdGlobalCommand(status: status, request: .enable)
    == persistent | X64VtdGlobalControl.interruptRemappingEnable)
}

@Test func vtdTablePointerInvalidationPolicyUsesCapabilityEvidence() {
  let enhanced = X64VtdCapability.enhancedSetInterruptRemappingTablePointer
  #expect(x64VtdInterruptEntryInvalidationRequiredAfterTablePointer(capability: 0))
  #expect(!x64VtdInterruptEntryInvalidationRequiredAfterTablePointer(capability: enhanced))
  #expect(x64VtdInterruptEntryInvalidationRequiredAfterTablePointer(capability: enhanced - 1))
}

@Test func vtdQueuedInvalidationPointerAndIndicesUseArchitecturalByteOffsets() {
  #expect(x64VtdQueuedInvalidationSupported(
    extendedCapabilities: X64VtdExtendedCapability.queuedInvalidation))
  #expect(x64VtdInvalidationQueueEntries(sizeField: 0, wideDescriptors: false) == 256)
  #expect(x64VtdInvalidationQueueEntries(sizeField: 0, wideDescriptors: true) == 128)
  #expect(x64VtdInvalidationQueueEntries(sizeField: 8, wideDescriptors: false) == nil)

  let narrow = x64VtdInvalidationQueuePointer(
    physical: 0x45000, sizeField: 0, hostAddressBits: 48, wideDescriptors: false)
  #expect(narrow == 0x45000)
  #expect(x64VtdInvalidationQueuePointer(
    physical: 0x45000, sizeField: 0, hostAddressBits: 48, wideDescriptors: true)
    == 0x45000 | (1 << 11))
  #expect(x64VtdInvalidationQueuePointer(
    physical: 0x45001, sizeField: 0, hostAddressBits: 48, wideDescriptors: false) == nil)
  #expect(x64VtdInvalidationQueuePointer(
    physical: (UInt64(1) << 32) - 4096, sizeField: 1, hostAddressBits: 32,
    wideDescriptors: false) == nil)

  #expect(x64VtdInvalidationQueueTail(index: 3, capacity: 256, wideDescriptors: false) == 48)
  #expect(x64VtdInvalidationQueueTail(index: 3, capacity: 128, wideDescriptors: true) == 96)
  #expect(x64VtdInvalidationQueueTail(index: 256, capacity: 256, wideDescriptors: false) == nil)
  #expect(x64VtdInvalidationQueueIndex(48, capacity: 256, wideDescriptors: false) == 3)
  #expect(x64VtdInvalidationQueueIndex(96, capacity: 128, wideDescriptors: true) == 3)
  #expect(x64VtdInvalidationQueueIndex(49, capacity: 256, wideDescriptors: false) == nil)
  #expect(x64VtdInvalidationQueueIndex(4096, capacity: 256, wideDescriptors: false) == nil)
}

@Test func vtdInterruptEntryInvalidationAndWaitDescriptorsSerializeExactly() {
  let global = X64VtdQueuedInvalidationDescriptor.allInterruptEntries
  #expect(global.low == 4 && global.high == 0)
  let entry = X64VtdQueuedInvalidationDescriptor.interruptEntry(0x1234)
  #expect(entry.low == 4 | (UInt64(1) << 4) | (UInt64(0x1234) << 32))
  #expect(entry.high == 0)

  let statusAddress: UInt64 = 0x46004
  guard let wait = X64VtdQueuedInvalidationDescriptor.wait(
    token: 0xfeed0001, statusAddress: statusAddress, hostAddressBits: 48)
  else {
    Issue.record("wait")
    return
  }
  #expect(wait.low == 5 | (UInt64(1) << 5) | (UInt64(1) << 6)
    | (UInt64(0xfeed0001) << 32))
  #expect(wait.high == statusAddress)
  #expect(X64VtdQueuedInvalidationDescriptor.wait(
    token: 1, statusAddress: statusAddress | 1, hostAddressBits: 48) == nil)
  #expect(X64VtdQueuedInvalidationDescriptor.wait(
    token: 1, statusAddress: UInt64(1) << 32, hostAddressBits: 32) == nil)

  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { storage.deallocate() }
  #expect(x64WriteQueuedInvalidationDescriptor(
    into: storage, descriptor: entry, index: 7, capacity: 256))
  let low = storage.load(fromByteOffset: 7 * 16, as: UInt64.self)
  let high = storage.load(fromByteOffset: 7 * 16 + 8, as: UInt64.self)
  #expect(low == entry.low && high == entry.high)
  #expect(!x64WriteQueuedInvalidationDescriptor(
    into: storage, descriptor: entry, index: 256, capacity: 256))
  #expect(!x64WriteQueuedInvalidationDescriptor(
    into: storage, descriptor: entry, index: 255, capacity: 255))
}
