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
