import TarwinArchRv64
import Testing

private func withNACLImage(
  _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) throws -> Void
) rethrows {
  let backing = UnsafeMutableRawBufferPointer.allocate(
    byteCount: RvCoveNACLLayout.byteCount, alignment: 8)
  defer { backing.deallocate() }
  backing.initializeMemory(as: UInt8.self, repeating: 0)
  let words = backing.bindMemory(to: UInt64.self)
  try body(backing, words)
}

@Test func naclCSRIndexTransformIsTheArchitecturalTenBitSelection() {
  #expect(RvCoveNACLLayout.csrIndex(RvCoveNACLLayout.vsieCSR) == 4)
  #expect(RvCoveNACLLayout.csrIndex(RvCoveNACLLayout.vstimecmpCSR) == 0x4d)
  #expect(RvCoveNACLLayout.csrIndex(RvCoveNACLLayout.htimedeltaCSR) == 0x105)
  #expect(RvCoveNACLLayout.csrIndex(RvCoveNACLLayout.htvalCSR) == 0x143)
  #expect(RvCoveNACLLayout.csrIndex(RvCoveNACLLayout.htinstCSR) == 0x14a)
  #expect(RvCoveNACLLayout.csrIndex(RvCoveNACLLayout.hgatpCSR) == 0x180)
  // Every representable HS/VS CSR maps into the ten-bit storage range.
  for csr: UInt32 in stride(from: 0x200, through: 0x2ff, by: 1) {
    let index = RvCoveNACLLayout.csrIndex(UInt16(csr))
    #expect(index != nil)
    if let index { #expect(index < RvCoveNACLLayout.csrWords) }
  }
  for csr: UInt32 in stride(from: 0x600, through: 0x6ff, by: 1) {
    #expect(RvCoveNACLLayout.csrIndex(UInt16(csr)) != nil)
  }
  // Supervisor, machine and custom quadrants are outside the disclosed array.
  #expect(RvCoveNACLLayout.csrIndex(0x143) == nil)
  #expect(RvCoveNACLLayout.csrIndex(0x305) == nil)
  #expect(RvCoveNACLLayout.csrIndex(0x7c0) == nil)
  #expect(RvCoveNACLLayout.csrIndex(0x000) == nil)
}

@Test func naclCSRAndGPRAccessRespectExactImageShape() {
  withNACLImage { backing, words in
    #expect(unsafe rvCoveNACLWriteCSR(
      into: words, csr: RvCoveNACLLayout.htvalCSR, value: 0x1234))
    #expect(rvCoveNACLReadCSR(
      from: UnsafeBufferPointer(words), csr: RvCoveNACLLayout.htvalCSR) == 0x1234)
    #expect(unsafe rvCoveNACLWriteCSR(into: words, csr: 0x143, value: 1) == false)
    #expect(rvCoveNACLReadCSR(from: UnsafeBufferPointer(words), csr: 0x143) == nil)

    #expect(unsafe rvCoveNACLWriteGPR(into: words, index: 31, value: .max))
    #expect(rvCoveNACLReadGPR(from: UnsafeBufferPointer(words), index: 31) == .max)
    #expect(unsafe rvCoveNACLWriteGPR(into: words, index: 32, value: 1) == false)
    #expect(rvCoveNACLReadGPR(from: UnsafeBufferPointer(words), index: 32) == nil)

    let short = UnsafeBufferPointer(rebasing: UnsafeBufferPointer(words)[..<1535])
    #expect(rvCoveNACLReadCSR(
      from: short, csr: RvCoveNACLLayout.htvalCSR) == nil)
    #expect(RvCoveNACLLayout.validImage(
      address: UInt64(UInt(bitPattern: backing.baseAddress)),
      wordCount: RvCoveNACLLayout.totalWords))
    #expect(!RvCoveNACLLayout.validImage(
      address: UInt64(UInt(bitPattern: backing.baseAddress)) + 1,
      wordCount: RvCoveNACLLayout.totalWords))
  }
}

@Test func naclScratchClearingCannotExposeStaleHostWords() {
  withNACLImage { _, words in
    for index in 0..<RvCoveNACLLayout.scratchWords { unsafe words[index] = .max }
    let csrIndex = RvCoveNACLLayout.csrBase + 10
    unsafe words[csrIndex] = 0xfeed
    #expect(unsafe rvCoveNACLClearScratch(words))
    for index in 0..<RvCoveNACLLayout.scratchWords {
      #expect(unsafe words[index] == 0)
    }
    // CSR input outside scratch is preserved because promotion relies on it.
    #expect(unsafe words[csrIndex] == 0xfeed)
  }
}

@Test func naclForwardedCallsRoundTripOnlyThroughTheArchitecturalRegisters() {
  withNACLImage { _, words in
    #expect(unsafe rvCoveNACLWriteGPR(into: words, index: 10, value: 1))
    #expect(unsafe rvCoveNACLWriteGPR(into: words, index: 11, value: 2))
    #expect(unsafe rvCoveNACLWriteGPR(into: words, index: 12, value: 3))
    #expect(unsafe rvCoveNACLWriteGPR(into: words, index: 13, value: 4))
    #expect(unsafe rvCoveNACLWriteGPR(into: words, index: 14, value: 5))
    #expect(unsafe rvCoveNACLWriteGPR(into: words, index: 15, value: 6))
    #expect(unsafe rvCoveNACLWriteGPR(into: words, index: 16, value: 7))
    #expect(unsafe rvCoveNACLWriteGPR(into: words, index: 17, value: 8))
    guard let call = RvCoveForwardedCall(nacl: UnsafeBufferPointer(words)) else {
      Issue.record("forwarded call")
      return
    }
    #expect(call.a0 == 1 && call.a5 == 6 && call.a6 == 7 && call.a7 == 8)

    #expect(unsafe rvCoveNACLWriteForwardedResult(into: words, a0: .max, a1: 99))
    #expect(rvCoveNACLReadGPR(from: UnsafeBufferPointer(words), index: 10) == .max)
    #expect(rvCoveNACLReadGPR(from: UnsafeBufferPointer(words), index: 11) == 99)
    #expect(rvCoveNACLReadGPR(from: UnsafeBufferPointer(words), index: 12) == 3)
  }
}

@Test func coveExitClassificationAndFaultAddressFollowTheTSMContract() {
  #expect(RvCoveHostExit(scause: 10, resumable: true).kind == .forwardedEnvironmentCall)
  #expect(RvCoveHostExit(scause: 20, resumable: true).kind == .guestInstructionPageFault)
  #expect(RvCoveHostExit(scause: 21, resumable: true).kind == .guestLoadPageFault)
  #expect(RvCoveHostExit(scause: 22, resumable: true).kind == .virtualInstruction)
  #expect(RvCoveHostExit(scause: 23, resumable: true).kind == .guestStorePageFault)
  #expect(RvCoveHostExit(scause: UInt64(1) << 63 | 5, resumable: true).kind == .interrupt)
  #expect(RvCoveHostExit(scause: 9, resumable: false).kind == .otherException)
  #expect(RvCoveHostExit(scause: 21, resumable: true).usesDataFaultAddress)
  #expect(RvCoveHostExit(scause: 23, resumable: true).usesDataFaultAddress)
  #expect(!RvCoveHostExit(scause: 20, resumable: true).usesDataFaultAddress)

  #expect(rvCoveGuestFaultAddress(htval: 0x1000, stval: 2, guestPhysicalBits: 48) == 0x4002)
  #expect(rvCoveGuestFaultAddress(htval: (UInt64(1) << 46) - 1, stval: 3, guestPhysicalBits: 48) != nil)
  #expect(rvCoveGuestFaultAddress(htval: UInt64(1) << 46, stval: 0, guestPhysicalBits: 48) == nil)
  #expect(rvCoveGuestFaultAddress(htval: UInt64(1) << 62, stval: 0, guestPhysicalBits: 64) == nil)
  #expect(rvCoveGuestFaultAddress(htval: 0, stval: 0, guestPhysicalBits: 0) == nil)
}

@Test func coveAIAParametersUseTheProductionIMSICLayoutRules() {
  #expect(RvCoveAIAParameters(
    imsicBase: 0x40_0000_0000,
    groupIndexBits: 3, groupIndexShift: 24,
    hartIndexBits: 5, guestIndexBits: 2,
    guestsPerHart: 3, nestedIMSICVirtualization: true) != nil)
  // Three guest files plus the supervisor file require two guest-index bits.
  #expect(RvCoveAIAParameters(
    imsicBase: 0x40_0000_0000,
    groupIndexBits: 3, groupIndexShift: 24,
    hartIndexBits: 5, guestIndexBits: 1,
    guestsPerHart: 3, nestedIMSICVirtualization: true) == nil)
  // Nested guest files need explicit implementation evidence.
  #expect(RvCoveAIAParameters(
    imsicBase: 0x40_0000_0000,
    groupIndexBits: 3, groupIndexShift: 24,
    hartIndexBits: 5, guestIndexBits: 2,
    guestsPerHart: 3, nestedIMSICVirtualization: false) == nil)
  // Without guest files, only the minimum supervisor-file position is needed.
  #expect(RvCoveAIAParameters(
    imsicBase: 0x40_0000_0000,
    groupIndexBits: 3, groupIndexShift: 24,
    hartIndexBits: 5, guestIndexBits: 0,
    guestsPerHart: 0, nestedIMSICVirtualization: false) != nil)
  #expect(RvCoveAIAParameters(
    imsicBase: 0x40_0000_0000,
    groupIndexBits: 3, groupIndexShift: 23,
    hartIndexBits: 5, guestIndexBits: 2,
    guestsPerHart: 3, nestedIMSICVirtualization: true) == nil)
}

@Test func coveAIASerializationRejectsPaddingAndMalformedWidths() {
  let image = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 8)
  defer { image.deallocate() }
  image.initializeMemory(as: UInt8.self, repeating: 0)
  func store32(_ offset: Int, _ value: UInt32) {
    image.baseAddress?.storeBytes(of: value, toByteOffset: offset, as: UInt32.self)
  }
  image.baseAddress?.storeBytes(
    of: UInt64(0x40_0000_0000), toByteOffset: RvCoveAIAParametersLayout.imsicBase,
    as: UInt64.self)
  store32(RvCoveAIAParametersLayout.groupIndexBits, 3)
  store32(RvCoveAIAParametersLayout.groupIndexShift, 24)
  store32(RvCoveAIAParametersLayout.hartIndexBits, 5)
  store32(RvCoveAIAParametersLayout.guestIndexBits, 2)
  store32(RvCoveAIAParametersLayout.guestsPerHart, 3)
  guard let decoded = RvCoveAIAParameters(
    from: UnsafeRawBufferPointer(image), nestedIMSICVirtualization: true)
  else {
    Issue.record("AIA parameters")
    return
  }
  #expect(decoded.guestsPerHart == 3)
  image[RvCoveAIAParametersLayout.padding] = 1
  #expect(RvCoveAIAParameters(
    from: UnsafeRawBufferPointer(image), nestedIMSICVirtualization: true) == nil)
  image[RvCoveAIAParametersLayout.padding] = 0
  store32(RvCoveAIAParametersLayout.guestIndexBits, 1)
  #expect(RvCoveAIAParameters(
    from: UnsafeRawBufferPointer(image), nestedIMSICVirtualization: true) == nil)
}

@Test func coveInterruptBindingMasksAndSequencingAreExact() {
  // Four files mean four hgeie bits and never bit zero. Holes are legal
  // because the mask names assigned physical files.
  #expect(rvCoveAIABindMaskValid(0b11110, guestsPerHart: 3))
  #expect(!rvCoveAIABindMaskValid(0b11111, guestsPerHart: 3))
  #expect(!rvCoveAIABindMaskValid(0b11110, guestsPerHart: 2))
  #expect(rvCoveInjectedInterruptValid(1))
  #expect(rvCoveInjectedInterruptValid(2047))
  #expect(!rvCoveInjectedInterruptValid(0))
  #expect(!rvCoveInjectedInterruptValid(2048))

  var binding = RvCoveInterruptBinding()
  let initialUnbind = binding.beginUnbind(processor: 3)
  let initialBind = binding.bind(mask: 0b11110, guestsPerHart: 3, processor: 3)
  #expect(!initialUnbind)
  #expect(initialBind)
  #expect(binding.phase == .bound)
  let overlappingBind = binding.bind(mask: 0b10, guestsPerHart: 3, processor: 3)
  let rebindStarted = binding.beginRebind(mask: 0x5a, guestsPerHart: 3, processor: 7)
  let earlyClone = binding.cloneAfterFence(processor: 3, tvmFenceCompleted: false)
  let earlyRebindEnd = binding.endRebind(processor: 7)
  let fencedClone = binding.cloneAfterFence(processor: 3, tvmFenceCompleted: true)
  let rebindEnded = binding.endRebind(processor: 7)
  #expect(!overlappingBind)
  #expect(rebindStarted)
  #expect(!earlyClone)
  #expect(!earlyRebindEnd)
  #expect(fencedClone)
  #expect(rebindEnded)
  #expect(binding.phase == .bound)
  #expect(binding.mask == 0x5a)
  #expect(binding.boundProcessor == 7)
  let foreignUnbind = binding.beginUnbind(processor: 3)
  #expect(!foreignUnbind)

  let unbindStarted = binding.beginUnbind(processor: 7)
  let earlyUnbindEnd = binding.endUnbind(processor: 7, tvmFenceCompleted: false)
  let fencedUnbindEnd = binding.endUnbind(processor: 7, tvmFenceCompleted: true)
  #expect(unbindStarted)
  #expect(!earlyUnbindEnd)
  #expect(fencedUnbindEnd)
  #expect(binding.phase == .unbound)
  #expect(binding.mask == 0)
}

private struct CoveInterruptCall {
  let functionID: UInt32
  let arguments: RvCoveArguments
}

private struct CoveInterruptTransport: RvCoveTransport {
  var calls: [CoveInterruptCall] = []
  var result = RvSBIReturn(error: 0, value: 0)
  mutating func probeExtension(_ extensionID: UInt32) -> Bool { true }
  mutating func call(
    extensionID: UInt32, functionID: UInt32, arguments: RvCoveArguments
  ) -> RvSBIReturn {
    #expect(extensionID == RvCoveSBI.interruptExtension)
    calls.append(CoveInterruptCall(functionID: functionID, arguments: arguments))
    return result
  }
}

@Test func coveInterruptInterfaceOrdersFirmwareBeforeBindingState() throws {
  guard let domains = RvCoveActiveDomains(bitmap: 1 | 1 << 7),
    let interface = RvCoveInterruptInterface(
      domain: 7, activeDomains: domains, aiaCapable: true)
  else {
    Issue.record("COVI interface")
    return
  }
  #expect(RvCoveInterruptInterface(domain: 7, activeDomains: domains, aiaCapable: false) == nil)
  var machine = CoveInterruptTransport()
  var binding = RvCoveInterruptBinding()

  machine.result = RvSBIReturn(error: -1, value: 0)
  #expect(interface.bind(
    guestID: 4, vcpuID: 2, mask: 0b11110, guestsPerHart: 3,
    maximumVCPUs: 4, processor: 3, binding: &binding, machine: &machine) != nil)
  #expect(binding.phase == .unbound)
  #expect(machine.calls.count == 1)

  machine.result = RvSBIReturn(error: 0, value: 0)
  #expect(interface.bind(
    guestID: 4, vcpuID: 2, mask: 0b11110, guestsPerHart: 3,
    maximumVCPUs: 4, processor: 3, binding: &binding, machine: &machine)?.succeeded == true)
  #expect(binding.phase == .bound)
  #expect(machine.calls.count == 2)
  #expect(machine.calls[1].functionID == (UInt32(7) << 26) | RvCoveInterruptFunction.bindIMSIC)
  #expect(machine.calls[1].arguments.a2 == 0b11110)

  #expect(interface.beginRebind(
    guestID: 4, vcpuID: 2, mask: 0x5a, guestsPerHart: 3,
    maximumVCPUs: 4, processor: 7, binding: &binding, machine: &machine)?.succeeded == true)
  #expect(binding.phase == .rebindAwaitingClone)
  #expect(binding.mask == 0b11110)
  #expect(interface.cloneRebind(
    guestID: 4, vcpuID: 2, maximumVCPUs: 4, processor: 7, tvmFenceCompleted: true,
    binding: &binding, machine: &machine) == nil)
  #expect(interface.endRebind(
    guestID: 4, vcpuID: 2, maximumVCPUs: 4, processor: 3,
    binding: &binding, machine: &machine) == nil)
  #expect(interface.cloneRebind(
    guestID: 4, vcpuID: 2, maximumVCPUs: 4, processor: 3, tvmFenceCompleted: false,
    binding: &binding, machine: &machine) == nil)
  #expect(interface.cloneRebind(
    guestID: 4, vcpuID: 2, maximumVCPUs: 4, processor: 3, tvmFenceCompleted: true,
    binding: &binding, machine: &machine)?.succeeded == true)
  #expect(interface.endRebind(
    guestID: 4, vcpuID: 2, maximumVCPUs: 4, processor: 3,
    binding: &binding, machine: &machine) == nil)
  #expect(interface.endRebind(
    guestID: 4, vcpuID: 2, maximumVCPUs: 4, processor: 7,
    binding: &binding, machine: &machine)?.succeeded == true)
  #expect(binding.phase == .bound)
  #expect(binding.mask == 0x5a)

  #expect(interface.injectInterrupt(
    guestID: 4, vcpuID: 2, identity: 0, maximumVCPUs: 4,
    machine: &machine) == nil)
  #expect(interface.injectInterrupt(
    guestID: 4, vcpuID: 2, identity: 42, maximumVCPUs: 4,
    machine: &machine)?.succeeded == true)
  #expect(machine.calls.last?.arguments.a2 == 42)
}

@Test func coveInterruptInterfaceValidatesIMSICPagesAndCPUAddresses() throws {
  guard let domains = RvCoveActiveDomains(bitmap: 1),
    let interface = RvCoveInterruptInterface(domain: 0, activeDomains: domains, aiaCapable: true),
    let parameters = RvCoveAIAParameters(
      imsicBase: 0x40_0000_0000,
      groupIndexBits: 0, groupIndexShift: 24,
      hartIndexBits: 5, guestIndexBits: 2,
      guestsPerHart: 3, nestedIMSICVirtualization: true),
    let cpuAddress = RvIMSIC.interruptFileAddress(
      base: parameters.imsicBase,
      guestIndexBits: parameters.guestIndexBits,
      hartIndexBits: parameters.hartIndexBits,
      groupIndexBits: parameters.groupIndexBits,
      groupIndexShift: parameters.groupIndexShift,
      hartIndex: 2, guestIndex: 0, groupIndex: 0)
  else {
    Issue.record("COVI values")
    return
  }
  var machine = CoveInterruptTransport()
  var conversion = RvCovePageConversion()
  #expect(interface.convertIMSIC(
    pageAddress: 0x2000, hostPhysicalBits: 56,
    conversion: &conversion, machine: &machine)?.succeeded == true)
  #expect(conversion.phase == .awaitingGlobalFence)
  #expect(interface.reclaimIMSIC(
    pageAddress: 0x2001, hostPhysicalBits: 56, machine: &machine) == nil)
  #expect(interface.setCPUIMSICAddress(
    guestID: 1, vcpuID: 2, address: cpuAddress, parameters: parameters,
    hartIndex: 2, groupIndex: 0, maximumVCPUs: 8,
    machine: &machine)?.succeeded == true)
  #expect(interface.setCPUIMSICAddress(
    guestID: 1, vcpuID: 2, address: cpuAddress + 4096, parameters: parameters,
    hartIndex: 2, groupIndex: 0, maximumVCPUs: 8,
    machine: &machine) == nil)
  #expect(machine.calls.count == 2)
}
