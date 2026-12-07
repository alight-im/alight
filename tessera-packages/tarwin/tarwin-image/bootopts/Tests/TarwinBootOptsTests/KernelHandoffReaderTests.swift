import TarwinBoot
import TarwinBootOpts
import TarwinImage
import Testing

private func wireHandoff(_ info: BootInfo, _ regions: [PhysicalRegion]) -> ([UInt8], [UInt8]) {
  var copy = info
  copy.mapCount = UInt64(regions.count)
  var block = [UInt8](repeating: 0, count: 4096)
  for offset in 0..<4096 {
    block[offset] = bootInfoByte(copy, offset: UInt64(offset))
  }
  var map = [UInt8](repeating: 0, count: regions.count * 32)
  for (index, region) in regions.enumerated() {
    for offset in 0..<32 {
      map[index * 32 + offset] = regionByte(region, offset: UInt64(offset))
    }
  }
  return (block, map)
}

private func readWire(
  _ info: BootInfo, _ regions: [PhysicalRegion]
) -> Result<KernelHandoff, KernelHandoffRejection> {
  let (block, map) = wireHandoff(info, regions)
  let history = [TarwinTrainVersion.current]
  return block.withUnsafeBytes { blockBytes in
    map.withUnsafeBytes { mapBytes in
      history.withUnsafeBufferPointer { trains in
        unsafe readKernelHandoff(
          block: blockBytes, at: testBlockAddress,
          map: mapBytes, at: 0x2_1000,
          geometry: testGeometry(),
          currentTrain: .current, trainHistory: trains)
      }
    }
  }
}

private func admitWire(
  _ info: BootInfo, _ regions: [PhysicalRegion]
) -> Result<KernelHandoff, KernelHandoffAdmissionFailure> {
  let (block, map) = wireHandoff(info, regions)
  let history = [TarwinTrainVersion.current]
  return block.withUnsafeBytes { blockBytes in
    map.withUnsafeBytes { mapBytes in
      history.withUnsafeBufferPointer { trains in
        unsafe admitKernelHandoff(
          block: blockBytes, at: testBlockAddress,
          map: mapBytes, at: 0x2_1000,
          geometry: testGeometry(),
          currentTrain: .current, trainHistory: trains)
      }
    }
  }
}

private func admitWireFailure(
  _ result: Result<KernelHandoff, KernelHandoffAdmissionFailure>
) -> KernelHandoffAdmissionFailure? {
  if case .failure(let failure) = result { return failure }
  return nil
}

@Suite struct KernelHandoffReaderTests {
  @Test func aWireHandoffReadsThroughByteAndDepthValidation() {
    switch readWire(handoffInfo(), handoffRegions()) {
    case .success(let handoff):
      #expect(handoff.boot.kernelPhysical == 0x5_0000)
      #expect(handoff.admission.kernelVirtualPosition == 7)
    case .failure(let rejection):
      Issue.record("wire handoff rejected: \(rejection)")
    }
  }

  @Test func depthValidationAppliesAfterTheWireDecode() {
    var info = handoffInfo()
    info.options = UInt64(1) << kernelCommandOptionAssignedCount
    switch readWire(info, handoffRegions()) {
    case .success:
      Issue.record("an unassigned command option survived handoff admission")
    case .failure(let rejection):
      #expect(rejection == .unassignedCommandOption)
    }
  }

  @Test func byteLevelReservedDamageIsStillRejectedBeforeDepthValidation() {
    var (block, map) = wireHandoff(handoffInfo(), handoffRegions())
    // Offset 216 begins the reserved tail of revision 1.
    block[216] = 1
    let history = [TarwinTrainVersion.current]
    let result = block.withUnsafeBytes { blockBytes in
      map.withUnsafeBytes { mapBytes in
        history.withUnsafeBufferPointer { trains in
          unsafe readKernelHandoff(
            block: blockBytes, at: testBlockAddress,
            map: mapBytes, at: 0x2_1000,
            geometry: testGeometry(),
            currentTrain: .current, trainHistory: trains)
        }
      }
    }
    if case .failure(let rejection) = result {
      #expect(rejection == .invalidBootInformation)
    } else {
      Issue.record("a block with a nonzero reserved byte was admitted")
    }
  }

  @Test func kernelDepthValidationAgreesWithBootOwnershipOnReadableBacking() {
    func outcomes(_ info: BootInfo, _ regions: [PhysicalRegion]) -> (kernel: Bool, boot: Bool) {
      let (block, map) = wireHandoff(info, regions)
      let history = [TarwinTrainVersion.current]
      return block.withUnsafeBytes { blockBytes in
        map.withUnsafeBytes { mapBytes in
          history.withUnsafeBufferPointer { trains in
            let kernel = unsafe readKernelHandoff(
              block: blockBytes, at: testBlockAddress,
              map: mapBytes, at: 0x2_1000,
              geometry: testGeometry(),
              currentTrain: .current, trainHistory: trains)
            let boot = unsafe admitHandoffOwnership(
              block: blockBytes, at: testBlockAddress,
              map: mapBytes, at: 0x2_1000)
            func admitted<Success, Failure>(_ result: Result<Success, Failure>) -> Bool {
              if case .success = result { return true }
              return false
            }
            return (kernel: admitted(kernel), boot: admitted(boot))
          }
        }
      }
    }

    #expect(outcomes(handoffInfo(), handoffRegions()) == (kernel: true, boot: true))

    var info = handoffInfo()
    info.deviceTree = 0x8_0000
    var regions = handoffRegions()
    regions.append(PhysicalRegion(base: 0x8_0000, length: 0x1000, kind: 3, attributes: 0x2000))
    // Both sides must fail closed for read-protected backing. This parity is
    // behavioral: the kernel-side exact-geometry proof must not admit table
    // bytes TarwinBoot's ownership proof knows the kernel cannot read.
    #expect(outcomes(info, regions) == (kernel: false, boot: false))

    regions = handoffRegions()
    regions.append(PhysicalRegion(base: 0x8_0000, length: 0x1000, kind: 3, attributes: 0))
    #expect(outcomes(info, regions) == (kernel: true, boot: true))
  }

  @Test func checkedAdmissionPreservesExactWireFailureEvidence() {
    var (block, map) = wireHandoff(handoffInfo(), handoffRegions())
    // Offset 216 begins the reserved tail of revision 1. TarwinBoot's byte
    // decoder validates one little-endian word when its eighth byte arrives,
    // so the checked API preserves the exact detection byte rather than
    // collapsing the decode into a nil handoff.
    block[216] = 1
    let history = [TarwinTrainVersion.current]
    let malformed = block.withUnsafeBytes { blockBytes in
      map.withUnsafeBytes { mapBytes in
        history.withUnsafeBufferPointer { trains in
          unsafe admitKernelHandoff(
            block: blockBytes, at: testBlockAddress,
            map: mapBytes, at: 0x2_1000,
            geometry: testGeometry(),
            currentTrain: .current, trainHistory: trains)
        }
      }
    }
    #expect(admitWireFailure(malformed) == .wire(.malformedBootInformation(byteOffset: 223)))

    var foreignTrain = handoffInfo()
    foreignTrain.year = 25
    foreignTrain.month = 1
    foreignTrain.week = 1
    #expect(admitWireFailure(admitWire(foreignTrain, handoffRegions())) == .wire(.producerTrainOutsideWindow))

    var regions = handoffRegions()
    regions.removeAll { $0.kind == KernelHandoffMemoryKind.bootSet.rawValue }
    #expect(admitWireFailure(admitWire(handoffInfo(), regions)) == .wire(.uncoveredBootSet))
  }

  @Test func checkedAdmissionKeepsKernelDepthFailureEvidenceDistinct() {
    var info = handoffInfo()
    info.options = UInt64(1) << kernelCommandOptionAssignedCount
    #expect(
      admitWireFailure(admitWire(info, handoffRegions()))
        == .kernel(.unassignedCommandOption))
  }
}
