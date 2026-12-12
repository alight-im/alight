import Testing

@testable import TarwinArchX64

private func tdmrCapabilities(
  maximumTDMRs: UInt16 = 16,
  maximumReserved: UInt16 = 8,
  dynamicBits: UInt8? = nil
) -> X64TDXTDMRCapabilities {
  guard let capabilities = X64TDXTDMRCapabilities(
    maximumTDMRs: maximumTDMRs,
    maximumReservedAreasPerTDMR: maximumReserved,
    pamt4KEntryBytes: 16,
    pamt2MEntryBytes: 16,
    pamt1GEntryBytes: 16,
    dynamicPAMTPageBitmapEntryBits: dynamicBits)
  else {
    Issue.record("valid TDMR capabilities refused")
    return X64TDXTDMRCapabilities(
      maximumTDMRs: 1, maximumReservedAreasPerTDMR: 0,
      pamt4KEntryBytes: 1, pamt2MEntryBytes: 1, pamt1GEntryBytes: 1)!
  }
  return capabilities
}

private func range(_ base: UInt64, _ bytes: UInt64) -> X64TDXMemoryRange {
  guard let range = X64TDXMemoryRange(base: base, bytes: bytes) else {
    Issue.record("valid test memory range refused")
    return X64TDXMemoryRange(base: 4096, bytes: 4096)!
  }
  return range
}

private func keyEvidence() -> X64IntelTDXHostKeyIDEvidence? {
  X64IntelTDXHostKeyIDEvidence(
    activationMSR: 3 | UInt64(4) << 32,
    partitioningMSR: 2 | UInt64(4) << 32,
    hostAddressBits: 48)
}

@Suite("Intel TDX module TDMR and host-configuration geometry")
struct IntelTDXModuleTests {
  @Test("Metadata selectors and structure arithmetic use architectural fields")
  func metadataSelectorsAndStructureArithmetic() {
    let fields = [
      X64TDXModuleMetadataField.minorVersion,
      X64TDXModuleMetadataField.majorVersion,
      X64TDXModuleMetadataField.updateVersion,
      X64TDXModuleMetadataField.features0,
      X64TDXModuleMetadataField.maximumTDMRs,
      X64TDXModuleMetadataField.maximumReservedAreasPerTDMR,
      X64TDXModuleMetadataField.pamt4KEntryBytes,
      X64TDXModuleMetadataField.pamt2MEntryBytes,
      X64TDXModuleMetadataField.pamt1GEntryBytes,
      X64TDXModuleMetadataField.dynamicPAMTPageBitmapEntryBits,
      X64TDXModuleMetadataField.tdrBaseBytes,
      X64TDXModuleMetadataField.tdcsBaseBytes,
      X64TDXModuleMetadataField.tdvpsBaseBytes,
      X64TDXModuleMetadataField.attributesFixed0,
      X64TDXModuleMetadataField.attributesFixed1,
      X64TDXModuleMetadataField.xfamFixed0,
      X64TDXModuleMetadataField.xfamFixed1,
      X64TDXModuleMetadataField.cpuidConfigurationCount,
      X64TDXModuleMetadataField.maximumVCPUsPerTD,
      X64TDXModuleMetadataField.moduleHandoff,
    ]
    #expect(Set(fields).count == fields.count)
    #expect(X64TDXModuleTDConfigurationMetadata.cpuidConfigurationLeafField(index: 0)
      == 0x9900_0003_0000_0400)
    #expect(X64TDXModuleTDConfigurationMetadata.cpuidConfigurationLeafField(index: 127)
      == 0x9900_0003_0000_047f)
    #expect(X64TDXModuleTDConfigurationMetadata.cpuidConfigurationLeafField(index: 128) == nil)
    #expect(X64TDXModuleTDConfigurationMetadata.cpuidConfigurationValueField(
      index: 3, word: 1) == 0x9900_0003_0000_0507)
    #expect(X64TDXModuleTDConfigurationMetadata.cpuidConfigurationValueField(
      index: 3, word: 2) == nil)

    let cpuid = X64TDXCPUIDConfiguration(
      leafField: 0x0000_0002_0000_0007,
      valueWord0: 0x2222_2222_1111_1111,
      valueWord1: 0x4444_4444_3333_3333)
    #expect(cpuid.leaf == 7)
    #expect(cpuid.subleaf == 2)
    #expect(cpuid.eax == 0x1111_1111)
    #expect(cpuid.ebx == 0x2222_2222)
    #expect(cpuid.ecx == 0x3333_3333)
    #expect(cpuid.edx == 0x4444_4444)

    let decoded = X64TDXTDMRCapabilities(
      metadataMaximumTDMRs: 16, metadataMaximumReservedAreasPerTDMR: 2,
      pamt4KEntryBytes: 16, pamt2MEntryBytes: 16, pamt1GEntryBytes: 16,
      dynamicPAMTPageBitmapEntryBits: 2)
    #expect(decoded?.maximumTDMRs == 16)
    #expect(decoded?.maximumReservedAreasPerTDMR == 2)
    #expect(X64TDXTDMRCapabilities(
      metadataMaximumTDMRs: 65536, metadataMaximumReservedAreasPerTDMR: 2,
      pamt4KEntryBytes: 16, pamt2MEntryBytes: 16, pamt1GEntryBytes: 16) == nil)
    #expect(X64TDXTDMRCapabilities(
      metadataMaximumTDMRs: 16, metadataMaximumReservedAreasPerTDMR: 2,
      pamt4KEntryBytes: 16, pamt2MEntryBytes: 16, pamt1GEntryBytes: 16,
      dynamicPAMTPageBitmapEntryBits: 65) == nil)

    #expect(X64TDXModuleVersion(metadataMinor: 1, metadataMajor: 5, metadataUpdate: 9)
      == X64TDXModuleVersion(metadataMinor: 1, metadataMajor: 5, metadataUpdate: 9))
    #expect(X64TDXModuleVersion(metadataMinor: 65536, metadataMajor: 5, metadataUpdate: 9) == nil)
    #expect(X64TDXControlStructureSizes(
      metadataTDRBaseBytes: 4096, metadataTDCSBaseBytes: 8192,
      metadataTDVPSBaseBytes: 12288)?.tdvpsBaseBytes == 12288)
    #expect(X64TDXControlStructureSizes(
      metadataTDRBaseBytes: 4096, metadataTDCSBaseBytes: 0,
      metadataTDVPSBaseBytes: 12288) == nil)
    #expect(X64TDXModuleHandoffVersion(metadataValue: 65535)?.rawValue == 65535)
    #expect(X64TDXModuleHandoffVersion(metadataValue: 65536) == nil)
    #expect(X64TDXModuleTDConfigurationEvidence(
      attributesFixed0: 1, attributesFixed1: 2, xfamFixed0: 3, xfamFixed1: 4,
      metadataCPUIDConfigurationCount: 128, metadataMaximumVCPUsPerTD: 16)?
      .cpuidConfigurationCount == 128)
    #expect(X64TDXModuleTDConfigurationEvidence(
      attributesFixed0: 1, attributesFixed1: 2, xfamFixed0: 3, xfamFixed1: 4,
      metadataCPUIDConfigurationCount: 129, metadataMaximumVCPUsPerTD: 16) == nil)
    #expect(X64TDXModuleTDConfigurationEvidence(
      attributesFixed0: 1, attributesFixed1: 2, xfamFixed0: 3, xfamFixed1: 4,
      metadataCPUIDConfigurationCount: 1, metadataMaximumVCPUsPerTD: 0) == nil)

    let capabilities = tdmrCapabilities(maximumReserved: 2)
    #expect(capabilities.tdmrInfoStride == 512)
    #expect(capabilities.tdmrPhysicalAddressArrayBytes(count: 1) == 512)
    #expect(capabilities.tdmrPhysicalAddressArrayBytes(count: 16) == 512)
    #expect(capabilities.tdmrPhysicalAddressArrayBytes(count: 17) == nil)

    let wide = tdmrCapabilities(maximumTDMRs: 128)
    #expect(wide.tdmrPhysicalAddressArrayBytes(count: 64) == 512)
    #expect(wide.tdmrPhysicalAddressArrayBytes(count: 65) == 1024)
    #expect(wide.tdmrPhysicalAddressArrayBytes(count: 0) == nil)
  }

  @Test("Host execution evidence requires every independent TDX prerequisite")
  func hostExecutionEvidenceIsExact() throws {
    var snapshot = [UInt64](repeating: 0, count: 32)
    snapshot[0] = 13
    snapshot[4] = 0x80000007
    snapshot[10] = (UInt64(1) << 5) | (UInt64(1) << 26) // VMX, XSAVE
    snapshot[11] = UInt64(1) << 27          // self-snoop
    snapshot[14] = (UInt64(1) << 13) | (UInt64(1) << 28) // TME, MOVDIR64B
    func features(_ words: [UInt64]) -> X64TargetFeatures {
      words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
    }
    let evidence = try #require(keyEvidence())

    #expect(X64TDXHostExecutionEvidence(
      features: features(snapshot), keyIDEvidence: evidence) != nil)
    for (row, bit) in [(10, 5), (10, 26), (11, 27), (14, 13), (14, 28)] {
      var lacking = snapshot
      lacking[row] &= ~(UInt64(1) << UInt64(bit))
      #expect(X64TDXHostExecutionEvidence(
        features: features(lacking), keyIDEvidence: evidence) == nil)
    }

    let noGuestCapacity = try #require(X64IntelTDXHostKeyIDEvidence(
      activationMSR: 3 | UInt64(4) << 32,
      partitioningMSR: 2 | UInt64(1) << 32,
      hostAddressBits: 48))
    #expect(noGuestCapacity.partition.tdxGlobalKeyID != nil)
    #expect(!noGuestCapacity.hasGuestKeyIDCapacity)
    #expect(X64TDXHostExecutionEvidence(
      features: features(snapshot), keyIDEvidence: noGuestCapacity) == nil)
  }

  @Test("Convertible memory expands to exact one GiB aligned TDMR extents")
  func convertibleMemoryExpandsToArchitecturalExtents() throws {
    let gib = UInt64(1) << 30
    let memory = [
      range(gib + 4096, 4096),
      range(gib + gib / 2, gib / 2),
      range(3 * gib + 8192, gib - 8192),
    ]
    var output = Array(
      repeating: X64TDXTDMRExtent(base: 0, bytes: X64TDXTDMRLayout.regionAlignment)!,
      count: 4)
    let count = try #require(
      output.withUnsafeMutableBufferPointer { buffer in
        memory.withUnsafeBufferPointer { input in
          x64TDXTDMRExtents(
            convertibleMemory: input, maximumTDMRs: 4, output: buffer)
        }
      })

    #expect(count == 2)
    #expect(output[0].base == gib)
    #expect(output[0].bytes == gib)
    #expect(output[1].base == 3 * gib)
    #expect(output[1].bytes == gib)

    let unordered = [range(2 * gib, gib), range(gib, gib)]
    #expect(
      output.withUnsafeMutableBufferPointer { buffer in
        unordered.withUnsafeBufferPointer { input in
          x64TDXTDMRExtents(
            convertibleMemory: input, maximumTDMRs: 4, output: buffer)
        }
      } == nil)
    let touching = [range(gib + 4096, gib / 2), range(2 * gib, 4096)]
    #expect(
      touching.withUnsafeBufferPointer { input in
        output.withUnsafeMutableBufferPointer { buffer in
          x64TDXTDMRExtents(
            convertibleMemory: input, maximumTDMRs: 4, output: buffer)
        }
      } == 1)
    #expect(output[0].base == gib)
    #expect(output[0].bytes == 2 * gib)

    #expect(
      memory.withUnsafeBufferPointer { input in
        output.withUnsafeMutableBufferPointer { buffer in
          x64TDXTDMRExtents(
            convertibleMemory: input, maximumTDMRs: 1, output: buffer)
        }
      } == nil)
  }

  @Test("PAMT sizing uses per-granularity metadata or the dynamic bitmap")
  func pamtSizingUsesExactModuleMetadata() throws {
    let gib = UInt64(1) << 30
    let tdmr = try #require(X64TDXTDMRExtent(base: gib, bytes: gib))
    let capabilities = tdmrCapabilities()

    let fixed = try #require(x64TDXPAMTLayout(
      tdmr: tdmr, backingBase: 0x4000_0000, capabilities: capabilities,
      moduleFeatures0: 0))
    #expect(fixed.pamt4KBase == 0x4000_0000)
    #expect(fixed.pamt4KBytes == 4 * 1024 * 1024)
    #expect(fixed.pamt2MBase == fixed.pamt4KBase + fixed.pamt4KBytes)
    #expect(fixed.pamt2MBytes == 8192)
    #expect(fixed.pamt1GBase == fixed.pamt2MBase + fixed.pamt2MBytes)
    #expect(fixed.pamt1GBytes == 4096)
    #expect(fixed.backingBytes == fixed.pamt4KBytes + fixed.pamt2MBytes + fixed.pamt1GBytes)

    let dynamicCapabilities = tdmrCapabilities(dynamicBits: 2)
    let dynamic = try #require(x64TDXPAMTLayout(
      tdmr: tdmr, backingBase: 0x4000_0000, capabilities: dynamicCapabilities,
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT))
    #expect(dynamic.pamt4KBytes == 65536)
    #expect(dynamic.pamt4KBytes < fixed.pamt4KBytes)
    #expect(
      x64TDXPAMTLayout(
        tdmr: tdmr, backingBase: 0x4000_0001, capabilities: capabilities,
        moduleFeatures0: 0) == nil)
    #expect(
      x64TDXPAMTLayout(
        tdmr: tdmr, backingBase: 0x4000_0000, capabilities: capabilities,
        moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT) == nil)
  }

  @Test("Reserved areas merge memory holes and PAMT intersections in ascending order")
  func reservedAreasMergeHolesAndPAMTs() throws {
    let gib = UInt64(1) << 30
    let tdmr = try #require(X64TDXTDMRExtent(base: gib, bytes: gib))
    let memory = [
      range(gib, 4096),
      range(gib + 8192, gib - 8192),
    ]
    let pamts = [range(0x1000_0000, 4096), range(gib + 16384, 4096)]
    var output = Array(
      repeating: X64TDXReservedArea(offset: 0, bytes: 4096)!, count: 8)

    let count = try #require(
      output.withUnsafeMutableBufferPointer { buffer in
        memory.withUnsafeBufferPointer { memoryInput in
          pamts.withUnsafeBufferPointer { pamtInput in
            x64TDXTDMRReservedAreas(
              tdmr: tdmr, convertibleMemory: memoryInput, pamtBacking: pamtInput,
              maximumReservedAreas: 8, output: buffer)
          }
        }
      })

    #expect(count == 2)
    #expect(output[0].offset == 4096)
    #expect(output[0].bytes == 4096)
    #expect(output[1].offset == 16384)
    #expect(output[1].bytes == 4096)

    let overlappingPAMT = [range(gib + 4096, 4096)]
    #expect(
      output.withUnsafeMutableBufferPointer { buffer in
        memory.withUnsafeBufferPointer { memoryInput in
          overlappingPAMT.withUnsafeBufferPointer { pamtInput in
            x64TDXTDMRReservedAreas(
              tdmr: tdmr, convertibleMemory: memoryInput, pamtBacking: pamtInput,
              maximumReservedAreas: 8, output: buffer)
          }
        }
      } == nil)
    #expect(
      output.withUnsafeMutableBufferPointer { buffer in
        memory.withUnsafeBufferPointer { memoryInput in
          pamts.withUnsafeBufferPointer { pamtInput in
            x64TDXTDMRReservedAreas(
              tdmr: tdmr, convertibleMemory: memoryInput, pamtBacking: pamtInput,
              maximumReservedAreas: 1, output: buffer)
          }
        }
      } == nil)
  }

  @Test("System configure operands bind exact array count global KeyID and dynamic flag")
  func systemConfigureOperandsAreExact() throws {
    let capabilities = tdmrCapabilities(maximumTDMRs: 16, dynamicBits: 2)
    let evidence = try #require(keyEvidence())
    let operands = try #require(X64TDXSystemConfigureOperands(
      tdmrAddressArrayPhysical: 0x2000_0000,
      tdmrCount: 3,
      capabilities: capabilities,
      keyIDEvidence: evidence,
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT))

    #expect(operands.rcx == 0x2000_0000)
    #expect(operands.rdx == 3)
    #expect(operands.r8 & 0xffff == 3)
    #expect(operands.r8 & X64TDXSystemConfigureOperands.dynamicPAMTFlag != 0)

    #expect(X64TDXSystemConfigureOperands(
      tdmrAddressArrayPhysical: 0x2000_0001,
      tdmrCount: 3,
      capabilities: capabilities,
      keyIDEvidence: evidence,
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT) == nil)
    #expect(X64TDXSystemConfigureOperands(
      tdmrAddressArrayPhysical: 0x2000_0000,
      tdmrCount: 17,
      capabilities: capabilities,
      keyIDEvidence: evidence,
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT) == nil)
    let staticOperands = try #require(X64TDXSystemConfigureOperands(
      tdmrAddressArrayPhysical: 0x2000_0000,
      tdmrCount: 3,
      capabilities: capabilities,
      keyIDEvidence: evidence,
      moduleFeatures0: 0))
    #expect(staticOperands.r8 & X64TDXSystemConfigureOperands.dynamicPAMTFlag == 0)
    let noDynamicMetadata = tdmrCapabilities(maximumTDMRs: 16)
    #expect(X64TDXSystemConfigureOperands(
      tdmrAddressArrayPhysical: 0x2000_0000,
      tdmrCount: 3,
      capabilities: noDynamicMetadata,
      keyIDEvidence: evidence,
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT) == nil)
    #expect(X64TDXSystemConfigureOperands(
      tdmrAddressArrayPhysical: UInt64(1) << 44,
      tdmrCount: 3,
      capabilities: capabilities,
      keyIDEvidence: evidence,
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT) == nil)
  }

  @Test("TDMR initialization operands and progress arithmetic are exact")
  func tdmrInitializationProgressIsExact() throws {
    let gib = UInt64(1) << 30
    let tdmr = try #require(X64TDXTDMRExtent(base: gib, bytes: gib))
    let operands = X64TDXTDMRInitializationOperands(tdmr: tdmr)
    #expect(operands.rcx == gib)
    #expect(x64TDXTDMRInitializationIncomplete(
      nextToInitializeRDX: gib + 4096, tdmr: tdmr))
    #expect(x64TDXTDMRInitializationIncomplete(
      nextToInitializeRDX: 0, tdmr: tdmr))
    #expect(!x64TDXTDMRInitializationIncomplete(
      nextToInitializeRDX: tdmr.end, tdmr: tdmr))
    #expect(!x64TDXTDMRInitializationIncomplete(
      nextToInitializeRDX: tdmr.end + 4096, tdmr: tdmr))
  }

  @Test("TDMR information serialization writes exact fields records and zero padding")
  func tdmrInformationSerializationIsExact() throws {
    let gib = UInt64(1) << 30
    let tdmr = try #require(X64TDXTDMRExtent(base: gib, bytes: gib))
    let capabilities = tdmrCapabilities(maximumReserved: 4)
    let pamt = try #require(x64TDXPAMTLayout(
      tdmr: tdmr, backingBase: gib + 32768, capabilities: capabilities,
      moduleFeatures0: 0))
    let pamtBytes = pamt.backingBytes
    let reserved = [
      X64TDXReservedArea(offset: 4096, bytes: 4096)!,
      X64TDXReservedArea(offset: 16384, bytes: 8192)!,
      X64TDXReservedArea(offset: 32768, bytes: pamtBytes)!,
    ]
    var words = Array(repeating: UInt64(0xaa), count: 64)

    #expect(
      words.withUnsafeMutableBufferPointer { output in
        reserved.withUnsafeBufferPointer { input in
          x64TDXWriteTDMRInfo(
            tdmr: tdmr, pamt: pamt, reservedAreas: input,
            capabilities: capabilities, into: output)
        }
      })

    #expect(words[0] == tdmr.base)
    #expect(words[1] == tdmr.bytes)
    #expect(words[2] == pamt.pamt1GBase)
    #expect(words[3] == pamt.pamt1GBytes)
    #expect(words[4] == pamt.pamt2MBase)
    #expect(words[5] == pamt.pamt2MBytes)
    #expect(words[6] == pamt.pamt4KBase)
    #expect(words[7] == pamt.pamt4KBytes)
    #expect(words[8] == 4096)
    #expect(words[9] == 4096)
    #expect(words[10] == 16384)
    #expect(words[11] == 8192)
    #expect(words[12] == 32768)
    #expect(words[13] == pamtBytes)
    #expect(words[14] == 0)
    #expect(words[63] == 0)

    let overlapping = [
      X64TDXReservedArea(offset: 4096, bytes: 8192)!,
      X64TDXReservedArea(offset: 8192, bytes: 4096)!,
    ]
    words = Array(repeating: UInt64(0xaa), count: 64)
    #expect(
      !words.withUnsafeMutableBufferPointer { output in
        overlapping.withUnsafeBufferPointer { input in
          x64TDXWriteTDMRInfo(
            tdmr: tdmr, pamt: pamt, reservedAreas: input,
            capabilities: capabilities, into: output)
        }
      })
    #expect(words.allSatisfy { $0 == 0xaa })

    let missingPAMTReservation = [
      X64TDXReservedArea(offset: 4096, bytes: 4096)!,
      X64TDXReservedArea(offset: 16384, bytes: 8192)!,
    ]
    #expect(
      !words.withUnsafeMutableBufferPointer { output in
        missingPAMTReservation.withUnsafeBufferPointer { input in
          x64TDXWriteTDMRInfo(
            tdmr: tdmr, pamt: pamt, reservedAreas: input,
            capabilities: capabilities, into: output)
        }
      })
  }

  @Test("TDMR physical-address arrays are exact power-of-two images")
  func tdmrPhysicalAddressArraySerializationIsExact() {
    let capabilities = tdmrCapabilities(maximumTDMRs: 128)
    let addresses: [UInt64] = [0x1000_0000, 0x1000_0200, 0x1000_0400]
    var words = Array(repeating: UInt64(0xaa), count: 64)
    #expect(
      words.withUnsafeMutableBufferPointer { output in
        addresses.withUnsafeBufferPointer { input in
          x64TDXWriteTDMRPhysicalAddressArray(
            physicalAddresses: input, capabilities: capabilities, output: output)
        }
      })
    #expect(words[0] == addresses[0])
    #expect(words[1] == addresses[1])
    #expect(words[2] == addresses[2])
    #expect(words[3] == 0)
    #expect(words[63] == 0)

    let misaligned: [UInt64] = [0x1000_0001]
    #expect(
      !words.withUnsafeMutableBufferPointer { output in
        misaligned.withUnsafeBufferPointer { input in
          x64TDXWriteTDMRPhysicalAddressArray(
            physicalAddresses: input, capabilities: capabilities, output: output)
        }
      })
  }


  @Test("Module startup ordering requires system initialization before logical processors")
  func moduleStartupOrderingIsExact() throws {
    var order = try #require(X64TDXModuleStartupOrder(logicalProcessorCount: 3))

    #expect(order.systemInitializePermitted)
    #expect(!order.logicalProcessorInitializePermitted)
    let prematureProcessor = order.recordLogicalProcessorInitializationComplete()
    #expect(!prematureProcessor)
    #expect(!order.everyLogicalProcessorInitialized)

    let initialized = order.recordSystemInitializeSuccess()
    let repeatedInitialize = order.recordSystemInitializeSuccess()
    #expect(initialized)
    #expect(!repeatedInitialize)
    #expect(order.logicalProcessorInitializePermitted)

    let first = order.recordLogicalProcessorInitializationComplete()
    let second = order.recordLogicalProcessorInitializationComplete()
    #expect(first)
    #expect(second)
    #expect(!order.everyLogicalProcessorInitialized)
    let third = order.recordLogicalProcessorInitializationComplete()
    let repeatedProcessor = order.recordLogicalProcessorInitializationComplete()
    #expect(third)
    #expect(order.everyLogicalProcessorInitialized)
    #expect(!order.logicalProcessorInitializePermitted)
    #expect(!repeatedProcessor)
    #expect(order.initializedLogicalProcessors == 3)

    #expect(X64TDXModuleStartupOrder(logicalProcessorCount: 0) == nil)
  }

  @Test("Module initialization ordering requires configure key then every TDMR")
  func moduleInitializationOrderingIsExact() throws {
    let capabilities = tdmrCapabilities(maximumTDMRs: 4)
    var order = try #require(X64TDXModuleInitializationOrder(
      tdmrCount: 2, capabilities: capabilities))

    #expect(order.systemConfigurePermitted)
    #expect(!order.keyConfigurePermitted)
    #expect(!order.tdmrInitializationPermitted)
    let prematureKey = order.recordGlobalKeyConfigurationSuccessOnEveryPackage()
    let prematureTDMR = order.recordTDMRInitializationComplete()
    #expect(!prematureKey)
    #expect(!prematureTDMR)

    let configured = order.recordSystemConfigureSuccess()
    let repeatedConfigure = order.recordSystemConfigureSuccess()
    #expect(configured)
    #expect(!repeatedConfigure)
    #expect(order.keyConfigurePermitted)
    #expect(!order.tdmrInitializationPermitted)

    let keyConfigured = order.recordGlobalKeyConfigurationSuccessOnEveryPackage()
    let repeatedKey = order.recordGlobalKeyConfigurationSuccessOnEveryPackage()
    #expect(keyConfigured)
    #expect(!repeatedKey)
    #expect(order.tdmrInitializationPermitted)
    #expect(!order.initializationComplete)

    let firstTDMR = order.recordTDMRInitializationComplete()
    #expect(firstTDMR)
    #expect(!order.initializationComplete)
    let secondTDMR = order.recordTDMRInitializationComplete()
    let repeatedTDMR = order.recordTDMRInitializationComplete()
    #expect(secondTDMR)
    #expect(order.initializationComplete)
    #expect(!repeatedTDMR)
    #expect(order.phase == .initialized)
    #expect(order.completedTDMRs == 2)

    #expect(X64TDXModuleInitializationOrder(
      tdmrCount: 5, capabilities: capabilities) == nil)
    #expect(X64TDXModuleInitializationOrder(
      tdmrCount: 0, capabilities: capabilities) == nil)
  }


  @Test("Host SEAMCALL register images clear unused cells and place exact operands")
  func hostSEAMCallRegisterImagesAreExact() throws {
    let capabilities = tdmrCapabilities(maximumTDMRs: 16, dynamicBits: 2)
    let evidence = try #require(keyEvidence())
    let configure = try #require(X64TDXSystemConfigureOperands(
      tdmrAddressArrayPhysical: 0x2000_0000,
      tdmrCount: 3,
      capabilities: capabilities,
      keyIDEvidence: evidence,
      moduleFeatures0: X64TDXModuleFeatures0.dynamicPAMT))
    var cells = Array(repeating: UInt64(0xaa), count: 6)

    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteSystemConfigureRegisterImage(configure, into: image)
    })
    #expect(cells[0] == configure.rcx)
    #expect(cells[1] == configure.rdx)
    #expect(cells[2] == configure.r8)
    #expect(cells[3] == 0)
    #expect(cells[4] == 0)
    #expect(cells[5] == 0)

    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteSystemInitializeRegisterImage(into: image)
    })
    #expect(cells.allSatisfy { $0 == 0 })

    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteLogicalProcessorInitializeRegisterImage(into: image)
    })
    #expect(cells.allSatisfy { $0 == 0 })

    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteSystemReadRegisterImage(
        X64TDXSystemReadOperands(field: X64TDXModuleMetadataField.maximumTDMRs),
        into: image)
    })
    #expect(cells[0] == 0)
    #expect(cells[1] == X64TDXModuleMetadataField.maximumTDMRs)
    #expect(cells[2] == 0)

    let tdmr = try #require(X64TDXTDMRExtent(base: 1 << 30, bytes: 1 << 30))
    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteTDMRInitializationRegisterImage(
        X64TDXTDMRInitializationOperands(tdmr: tdmr), into: image)
    })
    #expect(cells[0] == 1 << 30)
    #expect(cells[1] == 0)

    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteKeyConfigureRegisterImage(into: image)
    })
    #expect(cells.allSatisfy { $0 == 0 })

    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteSystemShutdownRegisterImage(
        X64TDXSystemShutdownOperands(handoffVersion: X64TDXModuleHandoffVersion(metadataValue: 7)!), into: image)
    })
    #expect(cells[0] == 7)
    #expect(cells[1] == 0)
    #expect(cells[5] == 0)

    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteSystemUpdateRegisterImage(into: image)
    })
    #expect(cells.allSatisfy { $0 == 0 })
    cells = Array(repeating: UInt64(0xaa), count: 6)
    #expect(cells.withUnsafeMutableBufferPointer { image in
      x64TDXWriteSystemDisableRegisterImage(into: image)
    })
    #expect(cells.allSatisfy { $0 == 0 })

    var short = Array(repeating: UInt64(0xaa), count: 5)
    #expect(!short.withUnsafeMutableBufferPointer { image in
      x64TDXWriteSystemConfigureRegisterImage(configure, into: image)
    })
    #expect(short.allSatisfy { $0 == 0xaa })
  }

}
