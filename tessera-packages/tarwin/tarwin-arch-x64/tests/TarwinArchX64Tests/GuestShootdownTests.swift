import TarwinArchX64
import Testing

private let root: UInt64 = 0x1_0000_0000
private let eptp = root | 0x1e

private func capability(
  instruction: Bool = true, single: Bool = true, all: Bool = true
) -> X64EPTInvalidationCapabilities {
  var bits: UInt64 = 0
  if instruction { bits |= X64EPTInvalidationCapabilities.instructionBit }
  if single { bits |= X64EPTInvalidationCapabilities.singleContextBit }
  if all { bits |= X64EPTInvalidationCapabilities.allContextsBit }
  return X64EPTInvalidationCapabilities(rawValue: bits)
}

@Test func x64EPTInvalidationCapabilitiesAreExactMSRFields() {
  #expect(X64EPTInvalidationCapabilities.instructionBit == UInt64(1) << 20)
  #expect(X64EPTInvalidationCapabilities.singleContextBit == UInt64(1) << 25)
  #expect(X64EPTInvalidationCapabilities.allContextsBit == UInt64(1) << 26)

  let none = capability(instruction: false, single: false, all: false)
  #expect(!none.instruction && !none.singleContext && !none.allContexts)
  // Type bits alone do not manufacture INVEPT support.
  let inconsistent = capability(instruction: false, single: true, all: true)
  #expect(!inconsistent.instruction && !inconsistent.singleContext && !inconsistent.allContexts)

  let onlySingle = capability(single: true, all: false)
  #expect(onlySingle.instruction && onlySingle.singleContext && !onlySingle.allContexts)
  let onlyAll = capability(single: false, all: true)
  #expect(onlyAll.instruction && !onlyAll.singleContext && onlyAll.allContexts)
}

@Test func x64EPTPValidationUsesTheDiscoveredPhysicalWidth() {
  #expect(x64EPTPValid(eptp, physicalBits: 48))
  #expect(x64EPTPValid((UInt64(1) << 47) | 0x1e, physicalBits: 48))
  #expect(!x64EPTPValid(UInt64(1) << 48 | 0x1e, physicalBits: 48))
  #expect(x64EPTPValid(UInt64(1) << 48 | 0x1e, physicalBits: 52))
  #expect(!x64EPTPValid(UInt64(1) << 52 | 0x1e, physicalBits: 52))

  // Memory type must be WB, the walk length must be Tarwin's four-level
  // encoding, and the root frame must be page-aligned and nonzero.
  for bad in [eptp & ~UInt64(7), eptp & ~UInt64(0x38), root | 0x1e | 1, 0x1e, eptp + 8] {
    #expect(!x64EPTPValid(bad, physicalBits: 48))
  }
  // Accessed/dirty enable and reserved low control bits are not Tarwin's
  // present EPTP shape.
  #expect(!x64EPTPValid(eptp | (1 << 6), physicalBits: 48))
  #expect(!x64EPTPValid(eptp | (1 << 7), physicalBits: 48))
  #expect(!x64EPTPValid(eptp | (1 << 8), physicalBits: 48))
  // Physical width is hardware evidence, not a policy guess.
  #expect(!x64EPTPValid(eptp, physicalBits: 31))
  #expect(!x64EPTPValid(eptp, physicalBits: 53))
}

@Test func x64InveptDescriptorCarriesOnlyTheEPTP() {
  let exact = x64InveptDescriptor(.singleContext, eptp: eptp, physicalBits: 48)
  #expect(exact?.low == eptp && exact?.high == 0)
  #expect(x64InveptDescriptor(.singleContext, eptp: eptp | (1 << 6), physicalBits: 48) == nil)
  #expect(x64InveptDescriptor(.singleContext, eptp: eptp, physicalBits: 31) == nil)

  let all = x64InveptDescriptor(.allContexts, eptp: 0, physicalBits: 48)
  #expect(all?.low == 0 && all?.high == 0)
  #expect(x64InveptDescriptor(.allContexts, eptp: eptp, physicalBits: 48) == nil)
  // The existing width-preserving form remains the architectural 52-bit maximum.
  #expect(x64InveptDescriptor(.singleContext, eptp: eptp)?.low == eptp)
}

@Test func x64EPTShootdownAdmitsOnlyAnImplementedExtent() {
  let complete = capability()
  let single = X64EPTShootdown(
    .context(eptp: eptp), capabilities: complete, physicalBits: 48)
  #expect(single?.invalidation == .context(eptp: eptp))
  #expect(single?.invalidation.type == .singleContext)
  #expect(single?.descriptor?.low == eptp)
  #expect(single?.request == .context(eptp: eptp))

  let withoutSingle = capability(single: false, all: true)
  let broadened = X64EPTShootdown(
    .context(eptp: eptp), capabilities: withoutSingle, physicalBits: 48)
  #expect(broadened?.invalidation == .fallbackAllContexts)
  #expect(broadened?.invalidation.type == .allContexts)
  #expect(broadened?.invalidation.eptp == 0)
  #expect(broadened?.descriptor?.low == 0 && broadened?.descriptor?.high == 0)

  let noAll = capability(single: true, all: false)
  #expect(
    X64EPTShootdown(.allContexts, capabilities: noAll, physicalBits: 48) == nil)
  #expect(
    X64EPTShootdown(.context(eptp: eptp), capabilities: noAll, physicalBits: 48) != nil)

  let noInstruction = capability(instruction: false, single: true, all: true)
  #expect(
    X64EPTShootdown(.context(eptp: eptp), capabilities: noInstruction, physicalBits: 48) == nil)
  let noUsefulExtent = capability(single: false, all: false)
  #expect(
    X64EPTShootdown(.context(eptp: eptp), capabilities: noUsefulExtent, physicalBits: 48) == nil)
}

@Test func x64EPTShootdownRecordStartsWithoutAnOutcome() {
  let shootdown = X64EPTShootdown(
    .context(eptp: eptp), capabilities: capability(), physicalBits: 48)!
  let record = X64EPTShootdownRecord(shootdown)
  #expect(record.shootdown == shootdown)
  #expect(record.outcome() == nil)
  record.reset()
  #expect(record.outcome() == nil)
}

@Test func x64EPTShootdownRefusesInvalidRootsAndWidths() {
  let complete = capability()
  for request in [
    X64EPTShootdownRequest.context(eptp: 0x1e),
    .context(eptp: eptp + 8),
    .context(eptp: eptp | (1 << 6)),
    .context(eptp: (UInt64(1) << 48) | 0x1e),
  ] {
    #expect(X64EPTShootdown(request, capabilities: complete, physicalBits: 48) == nil)
  }
  #expect(
    X64EPTShootdown(.context(eptp: eptp), capabilities: complete, physicalBits: 31) == nil)
  #expect(
    X64EPTShootdown(.context(eptp: eptp), capabilities: complete, physicalBits: 53) == nil)
}

private func vpidCapability(
  instruction: Bool = true, individual: Bool = true, single: Bool = true,
  all: Bool = true, retaining: Bool = true
) -> X64VPIDInvalidationCapabilities {
  var bits: UInt64 = 0
  if instruction { bits |= X64VPIDInvalidationCapabilities.instructionBit }
  if individual { bits |= X64VPIDInvalidationCapabilities.individualAddressBit }
  if single { bits |= X64VPIDInvalidationCapabilities.singleContextBit }
  if all { bits |= X64VPIDInvalidationCapabilities.allContextsBit }
  if retaining { bits |= X64VPIDInvalidationCapabilities.singleContextRetainingGlobalsBit }
  return X64VPIDInvalidationCapabilities(rawValue: bits)
}

@Test func x64VPIDInvalidationCapabilitiesAreExactMSRFields() {
  #expect(X64VPIDInvalidationCapabilities.instructionBit == UInt64(1) << 32)
  #expect(X64VPIDInvalidationCapabilities.individualAddressBit == UInt64(1) << 40)
  #expect(X64VPIDInvalidationCapabilities.singleContextBit == UInt64(1) << 41)
  #expect(X64VPIDInvalidationCapabilities.allContextsBit == UInt64(1) << 42)
  #expect(X64VPIDInvalidationCapabilities.singleContextRetainingGlobalsBit == UInt64(1) << 43)

  let all = vpidCapability()
  for type in [
    X64InvvpidType.individualAddress, .singleContext, .allContexts,
    .singleContextRetainingGlobals,
  ] {
    #expect(all.supports(type))
  }
  let noInstruction = vpidCapability(instruction: false)
  #expect(!noInstruction.instruction && !noInstruction.supports(.allContexts))
  let narrowOnly = vpidCapability(single: false, all: false, retaining: false)
  #expect(narrowOnly.supports(.individualAddress))
  #expect(!narrowOnly.supports(.singleContext))
  #expect(!narrowOnly.supports(.allContexts))
  #expect(!narrowOnly.supports(.singleContextRetainingGlobals))
}

@Test func x64CanonicalLinearAddressIsByteGranularAndWidthAware() {
  #expect(x64CanonicalLinearAddress(0x12345, la57: false))
  #expect(x64CanonicalLinearAddress((UInt64(1) << 47) - 1, la57: false))
  #expect(!x64CanonicalLinearAddress(UInt64(1) << 47, la57: false))
  #expect(x64CanonicalLinearAddress(UInt64.max << 47, la57: false))
  #expect(x64CanonicalLinearAddress((UInt64(1) << 56) - 1, la57: true))
  #expect(!x64CanonicalLinearAddress(UInt64(1) << 56, la57: true))
  #expect(x64CanonicalLinearAddress(UInt64.max << 56, la57: true))
}

@Test func x64InvvpidDescriptorIsTheArchitecturalPair() {
  let individual = x64InvvpidDescriptor(.individualAddress, vpid: 7, va: 0x12345, la57: false)
  #expect(individual?.low == 7 && individual?.high == 0x12345)
  #expect(x64InvvpidDescriptor(.individualAddress, vpid: 0, va: 0x12345, la57: false) == nil)
  #expect(
    x64InvvpidDescriptor(
      .individualAddress, vpid: 7, va: UInt64(1) << 47, la57: false) == nil)
  #expect(
    x64InvvpidDescriptor(
      .individualAddress, vpid: 7, va: UInt64(1) << 47, la57: true) != nil)

  for type in [X64InvvpidType.singleContext, .singleContextRetainingGlobals] {
    let context = x64InvvpidDescriptor(type, vpid: 7, va: 0, la57: false)
    #expect(context?.low == 7 && context?.high == 0)
    #expect(x64InvvpidDescriptor(type, vpid: 0, va: 0, la57: false) == nil)
    #expect(x64InvvpidDescriptor(type, vpid: 7, va: 0x1000, la57: false) == nil)
  }
  let allContexts = x64InvvpidDescriptor(.allContexts, vpid: 0, va: 0, la57: false)
  #expect(allContexts?.low == 0 && allContexts?.high == 0)
  #expect(x64InvvpidDescriptor(.allContexts, vpid: 7, va: 0, la57: false) == nil)
  #expect(x64InvvpidDescriptor(.allContexts, vpid: 0, va: 0x1000, la57: false) == nil)
}

@Test func x64VPIDShootdownChoosesTheNarrowestImplementedCorrectExtent() {
  let va: UInt64 = 0x12345
  let exact = X64VPIDShootdown(
    .address(vpid: 7, va: va), capabilities: vpidCapability(), la57: false)
  #expect(exact?.invalidation == .individualAddress(vpid: 7, va: va))
  #expect(exact?.descriptor?.low == 7 && exact?.descriptor?.high == va)

  let noIndividual = vpidCapability(individual: false)
  let contextFallback = X64VPIDShootdown(
    .address(vpid: 7, va: va), capabilities: noIndividual, la57: false)
  #expect(contextFallback?.invalidation == .fallbackSingleContext(vpid: 7))
  #expect(contextFallback?.invalidation.type == .singleContext)
  #expect(contextFallback?.descriptor?.low == 7 && contextFallback?.descriptor?.high == 0)

  let allOnly = vpidCapability(individual: false, single: false, retaining: false)
  let allFallback = X64VPIDShootdown(
    .address(vpid: 7, va: va), capabilities: allOnly, la57: false)
  #expect(allFallback?.invalidation == .fallbackAllContexts)
  #expect(allFallback?.descriptor?.low == 0 && allFallback?.descriptor?.high == 0)

  let singleExact = X64VPIDShootdown(
    .context(vpid: 7), capabilities: vpidCapability(individual: false), la57: false)
  #expect(singleExact?.invalidation == .context(vpid: 7))
  #expect(singleExact?.descriptor?.low == 7 && singleExact?.descriptor?.high == 0)
  #expect(
    X64VPIDShootdown(.context(vpid: 7), capabilities: allOnly, la57: false)?.invalidation
      == .fallbackAllContexts)

  let retaining = X64VPIDShootdown(
    .contextRetainingGlobals(vpid: 7), capabilities: vpidCapability(), la57: false)
  #expect(retaining?.invalidation == .contextRetainingGlobals(vpid: 7))
  let retainToSingle = X64VPIDShootdown(
    .contextRetainingGlobals(vpid: 7), capabilities: vpidCapability(retaining: false),
    la57: false)
  #expect(retainToSingle?.invalidation == .fallbackSingleContext(vpid: 7))
}

@Test func x64VPIDShootdownRefusesUnsupportedOrMalformedRequests() {
  let none = vpidCapability(instruction: false)
  #expect(X64VPIDShootdown(.allContexts, capabilities: none, la57: false) == nil)
  #expect(X64VPIDShootdown(.context(vpid: 0), capabilities: vpidCapability(), la57: false) == nil)
  #expect(
    X64VPIDShootdown(
      .address(vpid: 7, va: UInt64(1) << 47), capabilities: vpidCapability(),
      la57: false) == nil)
  #expect(
    X64VPIDShootdown(
      .address(vpid: 7, va: UInt64(1) << 47), capabilities: vpidCapability(),
      la57: true) != nil)
  let noAll = vpidCapability(all: false)
  #expect(X64VPIDShootdown(.allContexts, capabilities: noAll, la57: false) == nil)

  let shootdown = X64VPIDShootdown(
    .context(vpid: 7), capabilities: vpidCapability(), la57: false)!
  let record = X64VPIDShootdownRecord(shootdown)
  #expect(record.shootdown == shootdown)
  #expect(record.outcome() == nil)
}
