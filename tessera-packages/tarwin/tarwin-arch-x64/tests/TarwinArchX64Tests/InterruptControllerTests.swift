import TarwinArchX64
import Testing

@Test func x2apicStateAndCommandEncodings() {
  let enabled = X64APICBase.x2APICEnable | X64APICBase.apicGlobalEnable
  #expect(X64APICBase.tarwinStateValid(enabled))
  #expect(!X64APICBase.tarwinStateValid(X64APICBase.apicGlobalEnable))
  #expect(X64X2APICMSR.interruptCommand == 0x830)
  #expect(X64X2APICMSR.interruptCommandLow == X64X2APICMSR.interruptCommand)
  guard let fixed = X64InterruptCommand(fixedPhysicalVector: 32, destination: 0x1020_3040) else {
    Issue.record("fixed IPI")
    return
  }
  #expect(fixed.low == 32)
  #expect(fixed.high == 0x1020_3040)
  #expect(fixed.value == (UInt64(0x1020_3040) << 32) | 32)
  #expect(X64InterruptCommand(fixedPhysicalVector: 31, destination: 1) == nil)
  guard let nmi = X64InterruptCommand(vector: 0, deliveryMode: .nmi, destination: 7) else {
    Issue.record("nmi")
    return
  }
  #expect(nmi.low == UInt64(X64InterruptDeliveryMode.nmi.rawValue) << 8)
  #expect(X64InterruptCommand(vector: 9, deliveryMode: .nmi, destination: 7) == nil)
  #expect(X64InterruptCommand(vector: 0x20, deliveryMode: .startup, destination: 7) != nil)
  #expect(X64InterruptCommand(vector: 0, deliveryMode: .startup, destination: 7) == nil)
  #expect(X64InterruptCommand(vector: 48, shorthand: .allExcludingSelf, destination: 1) == nil)
  #expect(x64SelfIPIVectorValid(255))
  #expect(!x64SelfIPIVectorValid(31))
}

@Test func localAPICVectorEncodings() {
  #expect(X64LocalVector.spuriousValue(vector: 0xff) == 0x11ff)
  #expect(X64LocalVector.spuriousValue(vector: 0xff, suppressEOIBroadcast: false) == 0x1ff)
  #expect(X64LocalVector.spuriousValue(vector: 31) == nil)
  #expect(x64LVTimerEntry(vector: 0x40, mode: .tscDeadline, masked: false) == 0x40040)
  #expect(x64LVTimerEntry(vector: 0x40, mode: .periodic, masked: true) == 0x30040)
  #expect(x64LVTimerEntry(vector: 31, mode: .oneShot, masked: false) == nil)
  #expect(x64LVTEntry(vector: 0x41, masked: false) == 0x41)
  #expect(x64LVTEntry(vector: 0x41, masked: true, trigger: .level) == 0x1_8041)
  #expect(x64LVTEntry(vector: 0, deliveryMode: .nmi, masked: false) == 0x400)
  #expect(x64LVTEntry(vector: 1, deliveryMode: .nmi, masked: false) == nil)
}

@Test func ioapicRedirectionEntriesAreExact() {
  #expect(X64IOAPICWindow.registerSelect == 0)
  #expect(X64IOAPICWindow.registerData == 0x10)
  #expect(X64IOAPICWindow.eoi == 0x40)
  #expect(X64IOAPICRegister.redirectionLow(pin: 0, maximumPins: 24) == 0x10)
  #expect(X64IOAPICRegister.redirectionHigh(pin: 23, maximumPins: 24) == 0x3f)
  #expect(X64IOAPICRegister.redirectionLow(pin: 24, maximumPins: 24) == nil)
  let version = X64IOAPICVersion(rawValue: 0x0017_0020)
  #expect(version.maximumPins == 24)
  guard let entry = X64IOAPICRedirectionEntry(
    vector: 48, polarity: .low, trigger: .level, masked: true, destination: 7)
  else {
    Issue.record("route")
    return
  }
  #expect(entry.low == 48 | (1 << 13) | (1 << 15) | (1 << 16))
  #expect(entry.high == 7 << 24)
  #expect(X64IOAPICRedirectionEntry(vector: 31, destination: 0) == nil)
  #expect(X64IOAPICRedirectionEntry(vector: 48, deliveryMode: .smi, destination: 0) == nil)

  let remapped = X64IOAPICRemappableRedirectionEntry(
    subhandle: 3, polarity: .low, trigger: .level, masked: false,
    interruptRemappingIndex: 0x8123)
  #expect(remapped.low == 3 | (1 << 11) | (1 << 13) | (1 << 15))
  #expect(remapped.high == (1 << 16) | (UInt32(0x123) << 17))
  let directFormat = X64IOAPICRemappableRedirectionEntry(
    subhandle: 0, interruptRemappingIndex: 0x23)
  #expect(directFormat.high == (1 << 16) | (0x23 << 17))
}

@Test func interruptRemappingEntriesAndSerialization() {
  guard let irte = X64InterruptRemappingEntry(
    vector: 64, destination: 9, sourceID: 0x1234,
    sourceValidationType: 1, sourceValidationQualifier: 2)
  else {
    Issue.record("irte")
    return
  }
  #expect(irte.low == 1 | (UInt64(64) << 16) | (UInt64(9) << 32))
  #expect(irte.high == 0x1234 | (UInt64(2) << 16) | (UInt64(1) << 18))
  #expect(irte.low & (1 << 15) == 0)  // device remapping, never posted format
  #expect(X64InterruptRemappingEntry(vector: 31, destination: 9) == nil)
  #expect(X64InterruptRemappingEntry(vector: 64, destination: 9, deliveryMode: .smi) == nil)
  #expect(X64InterruptRemappingEntry(vector: 64, destination: 9, sourceID: 1) == nil)
  #expect(X64InterruptRemappingEntry(vector: 64, destination: 9, sourceValidationType: 1) == nil)

  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 16)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0)
  #expect(x64WriteInterruptRemappingEntry(into: storage, entry: irte, index: 1, capacity: 2))
  #expect(!x64WriteInterruptRemappingEntry(into: storage, entry: irte, index: 2, capacity: 2))
  #expect(storage.load(fromByteOffset: 16, as: UInt64.self) == irte.low)
  #expect(storage.load(fromByteOffset: 24, as: UInt64.self) == irte.high)
}
