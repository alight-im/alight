import TarwinArchRv64
import Testing

private struct GuestTransportCall {
  let extensionID: UInt32
  let functionID: UInt32
  let arguments: RvCoveArguments
}

private struct GuestFakeTransport: RvCoveTransport {
  var calls: [GuestTransportCall] = []
  var probeResult = true
  var result = RvSBIReturn(error: 0, value: 0)

  mutating func probeExtension(_ extensionID: UInt32) -> Bool { probeResult }

  mutating func call(
    extensionID: UInt32, functionID: UInt32, arguments: RvCoveArguments
  ) -> RvSBIReturn {
    calls.append(GuestTransportCall(
      extensionID: extensionID, functionID: functionID, arguments: arguments))
    return result
  }
}

private func withGuestRegionTables(
  _ body: (
    inout RvCoveMemoryRegionTable,
    inout RvCoveMemoryRegionTable,
    inout RvCoveMemoryRegionTable
  ) throws -> Void
) rethrows {
  let confidentialBacking = UnsafeMutableRawBufferPointer.allocate(
    byteCount: 32 * 5 * 8, alignment: 8)
  let sharedBacking = UnsafeMutableRawBufferPointer.allocate(
    byteCount: 32 * 5 * 8, alignment: 8)
  let mmioBacking = UnsafeMutableRawBufferPointer.allocate(
    byteCount: 32 * 5 * 8, alignment: 8)
  defer {
    confidentialBacking.deallocate()
    sharedBacking.deallocate()
    mmioBacking.deallocate()
  }
  guard var confidential = RvCoveMemoryRegionTable(
    backing: confidentialBacking.bindMemory(to: UInt64.self), guestPhysicalBits: 48),
    var shared = RvCoveMemoryRegionTable(
      backing: sharedBacking.bindMemory(to: UInt64.self), guestPhysicalBits: 48),
    var mmio = RvCoveMemoryRegionTable(
      backing: mmioBacking.bindMemory(to: UInt64.self), guestPhysicalBits: 48)
  else {
    Issue.record("guest region table construction")
    return
  }
  try body(&confidential, &shared, &mmio)
}

private func guestCapabilities(
  hash: RvCoveHashAlgorithm = .sha384,
  formats: RvCoveCertificateFormats = [.cbor, .x509],
  initialCount: UInt8 = 2,
  runtimeCount: UInt8 = 3
) -> RvCoveGuestAttestationCapabilities? {
  var descriptors = InlineArray<26, RvCoveMeasurementRegisterDescriptor>(repeating: .zero)
  for index in 0..<Int(initialCount) {
    descriptors[index] = RvCoveMeasurementRegisterDescriptor(
      hashAlgorithm: hash, measurementType: .initial, tcgPCRIndex: UInt8(index))
  }
  for offset in 0..<Int(runtimeCount) {
    descriptors[Int(initialCount) + offset] = RvCoveMeasurementRegisterDescriptor(
      hashAlgorithm: hash, measurementType: .runtime, tcgPCRIndex: 0xff)
  }
  return RvCoveGuestAttestationCapabilities(
    tcbSVN: 17, hashAlgorithm: hash, certificateFormats: formats,
    initialMeasurementCount: initialCount, runtimeMeasurementCount: runtimeCount,
    descriptors: descriptors)
}

@Test func coveGuestAttestationCapabilitiesRoundTripExactABIImage() {
  guard let capabilities = guestCapabilities() else {
    Issue.record("capabilities construction")
    return
  }
  let output = UnsafeMutableRawBufferPointer.allocate(
    byteCount: RvCoveAttestationCapabilitiesLayout.byteCount, alignment: 8)
  defer { output.deallocate() }
  #expect(unsafe rvCoveGuestSerializeAttestationCapabilities(capabilities, into: output))
  let decoded = rvCoveGuestAttestationCapabilities(from: UnsafeRawBufferPointer(output))
  #expect(decoded == capabilities)
  #expect(capabilities.measurementCount == 5)
  #expect(capabilities.measurementIndexIsActive(0))
  #expect(capabilities.measurementIndexIsActive(4))
  #expect(!capabilities.measurementIndexIsActive(5))
  #expect(!capabilities.measurementIndexIsRuntime(1))
  #expect(capabilities.measurementIndexIsRuntime(2))
  #expect(capabilities.measurementIndexIsRuntime(4))
}

@Test func coveGuestAttestationCapabilitiesValidateMeaningfulFieldsOnly() {
  guard let capabilities = guestCapabilities() else {
    Issue.record("capabilities construction")
    return
  }
  let output = UnsafeMutableRawBufferPointer.allocate(
    byteCount: RvCoveAttestationCapabilitiesLayout.byteCount, alignment: 8)
  defer { output.deallocate() }
  #expect(unsafe rvCoveGuestSerializeAttestationCapabilities(capabilities, into: output))

  typealias Layout = RvCoveAttestationCapabilitiesLayout
  // C padding and unused fixed-array entries carry no ABI meaning. Even when
  // firmware leaves them nonzero, decoding canonicalizes the meaningful
  // counted descriptor prefix to the same capabilities value.
  output[Layout.countPadding] = 0xaa
  output[Layout.countPadding + 1] = 0xbb
  output[Layout.tailPadding] = 0xcc
  let firstRuntime = Layout.descriptors + 2 * Layout.descriptorBytes
  output[firstRuntime + Layout.descriptorPadding] = 0xdd
  let firstUnused = Layout.descriptors + 5 * Layout.descriptorBytes
  for offset in 0..<Layout.descriptorBytes { output[firstUnused + offset] = 0xff }
  #expect(rvCoveGuestAttestationCapabilities(from: UnsafeRawBufferPointer(output)) == capabilities)

  output[Layout.certificateFormats] |= 0x80
  let extendedFormats = rvCoveGuestAttestationCapabilities(
    from: UnsafeRawBufferPointer(output))
  #expect(extendedFormats != nil)
  #expect((extendedFormats?.certificateFormats.rawValue ?? 0) & 0x80 != 0)
  output[Layout.certificateFormats] = UInt8(capabilities.certificateFormats.rawValue & 0xff)

  output[Layout.hashAlgorithm] = 9
  #expect(rvCoveGuestAttestationCapabilities(from: UnsafeRawBufferPointer(output)) == nil)
  output[Layout.hashAlgorithm] = 0

  output[Layout.initialMeasurements] = 9
  #expect(rvCoveGuestAttestationCapabilities(from: UnsafeRawBufferPointer(output)) == nil)
  output[Layout.initialMeasurements] = capabilities.initialMeasurementCount
  output[Layout.runtimeMeasurements] = 19
  #expect(rvCoveGuestAttestationCapabilities(from: UnsafeRawBufferPointer(output)) == nil)
  output[Layout.runtimeMeasurements] = capabilities.runtimeMeasurementCount

  output[Layout.descriptors + Layout.descriptorMeasurementType] = 9
  #expect(rvCoveGuestAttestationCapabilities(from: UnsafeRawBufferPointer(output)) == nil)
  output[Layout.descriptors + Layout.descriptorMeasurementType] = 0
  output[Layout.descriptors + Layout.descriptorHashAlgorithm] = 1
  #expect(rvCoveGuestAttestationCapabilities(from: UnsafeRawBufferPointer(output)) == nil)
  output[Layout.descriptors + Layout.descriptorHashAlgorithm] = 0

  #expect(rvCoveGuestAttestationCapabilities(
    from: UnsafeRawBufferPointer(start: output.baseAddress, count: Layout.byteCount - 1)) == nil)
  #expect(rvCoveGuestAttestationCapabilities(from: UnsafeRawBufferPointer(output)) == capabilities)
}

@Test func coveGuestMeasurementIndexUsesDescriptorOrdinalNotPCRMetadata() {
  guard let capabilities = guestCapabilities(initialCount: 1, runtimeCount: 2) else {
    Issue.record("capabilities construction")
    return
  }
  // The runtime entries carry 0xff as unmapped PCR metadata in the fixture.
  // Their valid extend ordinals are still one and two because the array
  // position is the architectural measurement index.
  #expect(!capabilities.measurementIndexIsRuntime(0))
  #expect(capabilities.measurementIndexIsRuntime(1))
  #expect(capabilities.measurementIndexIsRuntime(2))
  #expect(!capabilities.measurementIndexIsRuntime(3))
  #expect(!capabilities.measurementIndexIsRuntime(0xff))
  #expect(RvCoveHashAlgorithm.sha384.digestBytes == 48)
  #expect(RvCoveHashAlgorithm.sha512.digestBytes == 64)
  #expect(RvCoveHashAlgorithm.sha3_384.digestBytes == 48)
  #expect(RvCoveHashAlgorithm.sha3_512.digestBytes == 64)
}

@Test func coveGuestMemoryAssignmentValidationUsesAllRegionEvidence() {
  withGuestRegionTables { confidential, shared, mmio in
    let confidentialInserted = confidential.insert(base: 0x20_0000, length: 0x20_0000)
    let sharedInserted = shared.insert(base: 0x50_0000, length: 0x10_0000)
    let mmioInserted = mmio.insert(base: 0x70_0000, length: 0x2000)
    #expect(confidentialInserted)
    #expect(sharedInserted)
    #expect(mmioInserted)

    #expect(rvCoveGuestMMIOAdditionValid(
      base: 0x80_0000, length: 0x1000, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio))
    #expect(!rvCoveGuestMMIOAdditionValid(
      base: 0x70_1000, length: 0x1000, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio))
    #expect(!rvCoveGuestMMIOAdditionValid(
      base: 0x20_0000, length: 0x1000, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio))
    #expect(!rvCoveGuestMMIOAdditionValid(
      base: 0x50_0000, length: 0x1000, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio))
    #expect(!rvCoveGuestMMIOAdditionValid(
      base: 0x80_0000, length: 0x1000, guestPhysicalBits: 57,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio))

    #expect(rvCoveGuestShareMemoryRegionValid(
      base: 0x21_0000, length: 0x3000, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio))
    #expect(!rvCoveGuestShareMemoryRegionValid(
      base: 0x1f_0000, length: 0x2000, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio))
    #expect(!rvCoveGuestShareMemoryRegionValid(
      base: 0x21_0000, length: 0, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio))

    #expect(rvCoveGuestUnshareMemoryRegionValid(
      base: 0x50_0000, length: 0x2000, guestPhysicalBits: 48,
      sharedRegions: shared, mmioRegions: mmio))
    #expect(!rvCoveGuestUnshareMemoryRegionValid(
      base: 0x50_0000, length: 0x11_0000, guestPhysicalBits: 48,
      sharedRegions: shared, mmioRegions: mmio))
    #expect(!rvCoveGuestUnshareMemoryRegionValid(
      base: 0x20_0000, length: 0x1000, guestPhysicalBits: 48,
      sharedRegions: shared, mmioRegions: mmio))
  }
}

@Test func coveGuestInterfaceValidatesBeforeFirmwareAndEmitsExactSelectors() {
  withGuestRegionTables { confidential, shared, mmio in
    let confidentialInserted = confidential.insert(base: 0x20_0000, length: 0x20_0000)
    #expect(confidentialInserted)
    let interface = RvCoveGuestInterface()
    var machine = GuestFakeTransport()
    #expect(interface.probeGuestSupport(machine: &machine))
    machine.probeResult = false
    #expect(!interface.probeGuestSupport(machine: &machine))

    let added = interface.addMMIORegion(
      base: 0x80_0000, length: 0x2000, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio,
      machine: &machine)
    #expect(added?.succeeded == true)
    #expect(machine.calls.count == 1)
    #expect(machine.calls[0].extensionID == RvCoveSBI.guestExtension)
    #expect(machine.calls[0].functionID == RvCoveGuestFunction.addMMIORegion)
    #expect(machine.calls[0].arguments.a0 == 0x80_0000)
    #expect(machine.calls[0].arguments.a1 == 0x2000)
    #expect(machine.calls[0].arguments.a2 == 0)

    let invalid = interface.addMMIORegion(
      base: 0x80_0001, length: 0x2000, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio,
      machine: &machine)
    #expect(invalid == nil)
    #expect(machine.calls.count == 1)

    let sharedCall = interface.shareMemoryRegion(
      base: 0x20_0000, length: 0x1000, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio,
      machine: &machine)
    #expect(sharedCall?.succeeded == true)
    #expect(machine.calls.count == 2)
    #expect(machine.calls[1].functionID == RvCoveGuestFunction.shareMemoryRegion)
    #expect(machine.calls[1].arguments.a0 == 0x20_0000)
  }
}

@Test func coveGuestInterruptAllowDenyValidateWildcardAndImplementedIdentity() {
  let interface = RvCoveGuestInterface()
  var machine = GuestFakeTransport()
  #expect(rvCoveGuestInterruptIDValid(UInt64.max, maximumInterruptID: 2047))
  #expect(rvCoveGuestInterruptIDValid(1, maximumInterruptID: 2047))
  #expect(rvCoveGuestInterruptIDValid(2047, maximumInterruptID: 2047))
  #expect(!rvCoveGuestInterruptIDValid(0, maximumInterruptID: 2047))
  #expect(!rvCoveGuestInterruptIDValid(2048, maximumInterruptID: 2047))

  #expect(interface.allowExternalInterrupt(
    interruptID: UInt64.max, maximumInterruptID: 2047, machine: &machine)?.succeeded == true)
  #expect(interface.denyExternalInterrupt(
    interruptID: 42, maximumInterruptID: 2047, machine: &machine)?.succeeded == true)
  #expect(machine.calls.count == 2)
  #expect(machine.calls[0].functionID == RvCoveGuestFunction.allowExternalInterrupt)
  #expect(machine.calls[0].arguments.a0 == UInt64.max)
  #expect(machine.calls[1].functionID == RvCoveGuestFunction.denyExternalInterrupt)
  #expect(machine.calls[1].arguments.a0 == 42)
  #expect(interface.allowExternalInterrupt(
    interruptID: 0, maximumInterruptID: 2047, machine: &machine) == nil)
  #expect(machine.calls.count == 2)
}

@Test func coveGuestAttestationCallsValidateConfidentialExtentsBeforeTransport() {
  withGuestRegionTables { confidential, shared, mmio in
    let confidentialInserted = confidential.insert(base: 0x100_0000, length: 0x40_0000)
    #expect(confidentialInserted)
    guard let capabilities = guestCapabilities() else {
      Issue.record("capabilities construction")
      return
    }
    let interface = RvCoveGuestInterface()
    var machine = GuestFakeTransport()

    #expect(interface.getAttestationCapabilities(
      address: 0x100_0000, size: 0x1000, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine)?.succeeded == true)
    #expect(machine.calls.count == 1)
    #expect(machine.calls[0].functionID == RvCoveGuestFunction.getAttestationCapabilities)
    #expect(machine.calls[0].arguments.a0 == 0x100_0000)
    #expect(machine.calls[0].arguments.a1 == 0x1000)

    #expect(interface.extendMeasurement(
      address: 0x101_0000, length: 48, index: 2,
      capabilities: capabilities, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine)?.succeeded == true)
    #expect(machine.calls.count == 2)
    #expect(machine.calls[1].functionID == RvCoveGuestFunction.extendMeasurement)
    #expect(machine.calls[1].arguments.a2 == 2)

    #expect(interface.extendMeasurement(
      address: 0x101_0000, length: 48, index: 1,
      capabilities: capabilities, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine) == nil)
    #expect(interface.extendMeasurement(
      address: 0x101_0000, length: 64, index: 2,
      capabilities: capabilities, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine) == nil)
    #expect(machine.calls.count == 2)

    #expect(interface.retrieveSecret(
      address: 0x102_0000, size: 512, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine)?.succeeded == true)
    #expect(interface.retrieveSecret(
      address: 0x102_0000, size: 4097, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine) == nil)
    #expect(machine.calls.count == 3)

    #expect(interface.readMeasurement(
      address: 0x103_0000, size: 48, index: 0,
      capabilities: capabilities, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine)?.succeeded == true)
    #expect(interface.readMeasurement(
      address: 0x103_0000, size: 47, index: 0,
      capabilities: capabilities, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine) == nil)
    #expect(machine.calls.count == 4)
  }
}

@Test func coveGuestEvidenceCallUsesConfidentialExtentsAndExactlyOneFormat() {
  withGuestRegionTables { confidential, shared, mmio in
    let confidentialInserted = confidential.insert(base: 0x100_0000, length: 0x40_0000)
    #expect(confidentialInserted)
    guard let capabilities = guestCapabilities(formats: [.cbor]) else {
      Issue.record("capabilities construction")
      return
    }
    let interface = RvCoveGuestInterface()
    var machine = GuestFakeTransport()

    let answer = interface.getEvidence(
      publicKeyAddress: 0x100_0000, publicKeySize: 256,
      challengeAddress: 0x101_0000,
      certificateFormat: UInt64(RvCoveCertificateFormats.cbor.rawValue),
      certificateAddress: 0x102_0000, certificateSize: 2048,
      capabilities: capabilities, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine)
    #expect(answer?.succeeded == true)
    #expect(machine.calls.count == 1)
    #expect(machine.calls[0].functionID == RvCoveGuestFunction.getEvidence)
    #expect(machine.calls[0].arguments.a0 == 0x100_0000)
    #expect(machine.calls[0].arguments.a1 == 256)
    #expect(machine.calls[0].arguments.a2 == 0x101_0000)
    #expect(machine.calls[0].arguments.a3 == UInt64(RvCoveCertificateFormats.cbor.rawValue))
    #expect(machine.calls[0].arguments.a4 == 0x102_0000)
    #expect(machine.calls[0].arguments.a5 == 2048)

    #expect(interface.getEvidence(
      publicKeyAddress: 0x100_0000, publicKeySize: 256,
      challengeAddress: 0x101_0000,
      certificateFormat: UInt64(RvCoveCertificateFormats.x509.rawValue),
      certificateAddress: 0x102_0000, certificateSize: 2048,
      capabilities: capabilities, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine) == nil)
    #expect(interface.getEvidence(
      publicKeyAddress: 0x100_0000, publicKeySize: 256,
      challengeAddress: 0x101_0000,
      certificateFormat: 3,
      certificateAddress: 0x102_0000, certificateSize: 2048,
      capabilities: capabilities, guestPhysicalBits: 48,
      confidentialRegions: confidential, machine: &machine) == nil)
    #expect(machine.calls.count == 1)
  }
}

@Test func coveGuestValidationScalesToFullRegionTablesAndMeasurementMap() {
  withGuestRegionTables { confidential, shared, mmio in
    for index in 0..<31 {
      let base = UInt64(0x20_0000 + index * 0x2000)
      let confidentialInserted = confidential.insert(base: base, length: 0x1000)
      let sharedBase = UInt64(0x80_0000 + index * 0x2000)
      let sharedInserted = shared.insert(base: sharedBase, length: 0x1000)
      let mmioBase = UInt64(0x100_0000 + index * 0x2000)
      let mmioInserted = mmio.insert(base: mmioBase, length: 0x1000)
      #expect(confidentialInserted)
      #expect(sharedInserted)
      #expect(mmioInserted)
    }

    // Full tables exercise the deepest fixed-capacity AVL paths. Validation
    // remains a pure proof over the live evidence rather than truncating the
    // regions a guest can legally use.
    #expect(rvCoveGuestMMIOAdditionValid(
      base: 0x20_1000, length: 0x1000, guestPhysicalBits: 48,
      confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio))
    for index in 0..<31 {
      let base = UInt64(0x20_0000 + index * 0x2000)
      #expect(rvCoveGuestShareMemoryRegionValid(
        base: base, length: 0x1000, guestPhysicalBits: 48,
        confidentialRegions: confidential, sharedRegions: shared, mmioRegions: mmio))
      let sharedBase = UInt64(0x80_0000 + index * 0x2000)
      #expect(rvCoveGuestUnshareMemoryRegionValid(
        base: sharedBase, length: 0x1000, guestPhysicalBits: 48,
        sharedRegions: shared, mmioRegions: mmio))
    }

    guard let capabilities = guestCapabilities(initialCount: 8, runtimeCount: 18) else {
      Issue.record("maximum capabilities construction")
      return
    }
    let output = UnsafeMutableRawBufferPointer.allocate(
      byteCount: RvCoveAttestationCapabilitiesLayout.byteCount, alignment: 8)
    defer { output.deallocate() }
    #expect(unsafe rvCoveGuestSerializeAttestationCapabilities(capabilities, into: output))
    #expect(rvCoveGuestAttestationCapabilities(from: UnsafeRawBufferPointer(output)) == capabilities)
    #expect(capabilities.measurementIndexIsActive(25))
    #expect(!capabilities.measurementIndexIsActive(26))
    #expect(capabilities.measurementIndexIsRuntime(8))
    #expect(capabilities.measurementIndexIsRuntime(25))
    #expect(!capabilities.measurementIndexIsRuntime(7))

    let interface = RvCoveGuestInterface()
    var machine = GuestFakeTransport()
    let digestAddress: UInt64 = 0x20_0000
    for index in 8..<26 {
      #expect(interface.extendMeasurement(
        address: digestAddress, length: 48, index: UInt64(index),
        capabilities: capabilities, guestPhysicalBits: 48,
        confidentialRegions: confidential, machine: &machine)?.succeeded == true)
    }
    for index in 0..<26 {
      #expect(interface.readMeasurement(
        address: digestAddress, size: 48, index: UInt64(index),
        capabilities: capabilities, guestPhysicalBits: 48,
        confidentialRegions: confidential, machine: &machine)?.succeeded == true)
    }
    #expect(machine.calls.count == 44)
    #expect(machine.calls.allSatisfy { $0.extensionID == RvCoveSBI.guestExtension })
  }
}
