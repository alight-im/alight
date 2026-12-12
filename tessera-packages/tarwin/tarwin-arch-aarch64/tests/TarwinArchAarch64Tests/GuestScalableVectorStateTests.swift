import Testing

@testable import TarwinArchAarch64

private func withGuestImage<R>(
  byteCount: Int, _ body: (UnsafeMutableRawBufferPointer) -> R
) -> R {
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 16)
  defer { storage.deallocate() }
  for index in 0..<byteCount { storage[index] = 0 }
  return body(storage)
}

private func sveSize(_ length: UInt64) -> Int {
  guard let size = ArmSVEStateLayout.size(vectorLengthBytes: length) else {
    Issue.record("invalid test vector length")
    return 0
  }
  return size
}

private func streamingSize(_ length: UInt64) -> Int {
  guard let size = ArmStreamingSVEStateLayout.size(vectorLengthBytes: length) else {
    Issue.record("invalid test vector length")
    return 0
  }
  return size
}

private func zaSize(_ length: UInt64) -> Int {
  guard let size = ArmSMEZAStateLayout.size(vectorLengthBytes: length) else {
    Issue.record("invalid test vector length")
    return 0
  }
  return size
}

@Test func sveTransferImageValidationIsExact() {
  let length: UInt64 = 32
  let size = sveSize(length)
  #expect(size == 64 + 32 * 32 + 17 * 4)
  withGuestImage(byteCount: size) { image in
    #expect(resetArmGuestSVETransferImage(into: image, vectorLengthBytes: length))
    #expect(armGuestSVETransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: [.sve2]))
    #expect(armGuestScalableVectorTransferLengthWord(UnsafeRawBufferPointer(image)) == length)

    // Machine-wide feature evidence is part of admission.
    #expect(!armGuestSVETransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: []))
    #expect(!armGuestSVETransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: [.mte2]))

    // A nonzero reserved header byte is not reproducible transfer state.
    image[9] = 1
    #expect(!armGuestSVETransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: [.sve2]))
    #expect(!armGuestScalableVectorHeaderReservedZero(UnsafeRawBufferPointer(image)))
    image[9] = 0

    // Every register byte is arbitrary architectural data.
    for index in ArmSVEStateLayout.z0Offset..<size { image[index] = 0xff }
    #expect(armGuestSVETransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: [.sve2]))
  }

  // Wrong sizes and nonarchitectural lengths never validate.
  withGuestImage(byteCount: size - 1) { short in
    #expect(!resetArmGuestSVETransferImage(into: short, vectorLengthBytes: length))
    #expect(!armGuestSVETransferImageValid(
      UnsafeRawBufferPointer(short), machineWideFeatures: [.sve2]))
  }
  withGuestImage(byteCount: size) { image in
    #expect(!resetArmGuestSVETransferImage(into: image, vectorLengthBytes: 24))
    #expect(!resetArmGuestSVETransferImage(into: image, vectorLengthBytes: 8))
    #expect(!resetArmGuestSVETransferImage(into: image, vectorLengthBytes: 512))
  }
}

@Test func streamingAndZAImageValidationFollowSME2Evidence() {
  let length: UInt64 = 16
  let streamBytes = streamingSize(length)
  let zaBytes = zaSize(length)
  #expect(streamBytes == 64 + 32 * 16 + 16 * 2)
  #expect(zaBytes == 128 + 16 * 16)

  withGuestImage(byteCount: streamBytes) { image in
    #expect(resetArmGuestStreamingSVETransferImage(into: image, vectorLengthBytes: length))
    #expect(armGuestStreamingSVETransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: [.sme2]))
    // Streaming state does not exist with SVE evidence alone.
    #expect(!armGuestStreamingSVETransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: [.sve2]))
    #expect(!armGuestStreamingSVETransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: []))
  }

  withGuestImage(byteCount: zaBytes) { image in
    #expect(resetArmGuestSMEZATransferImage(into: image, vectorLengthBytes: length))
    #expect(armGuestSMEZATransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: [.sme2]))
    #expect(!armGuestSMEZATransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: [.sve2]))
    image[ArmSMEZAStateLayout.reservedOffset + 4] = 0x80
    #expect(!armGuestSMEZATransferImageValid(
      UnsafeRawBufferPointer(image), machineWideFeatures: [.sme2]))
  }
}

@Test func machineLengthMatchIsExactEquality() {
  #expect(armGuestScalableVectorLengthMatchesMachine(
    imageLengthBytes: 32, machineVectorLengthBytes: 32))
  #expect(!armGuestScalableVectorLengthMatchesMachine(
    imageLengthBytes: 16, machineVectorLengthBytes: 32))
  #expect(!armGuestScalableVectorLengthMatchesMachine(
    imageLengthBytes: 32, machineVectorLengthBytes: 16))
  #expect(!armGuestScalableVectorLengthMatchesMachine(
    imageLengthBytes: 24, machineVectorLengthBytes: 24))
  #expect(!armGuestScalableVectorLengthMatchesMachine(
    imageLengthBytes: 0, machineVectorLengthBytes: 0))
}

@Test func svcrTransferValidationIsExactlyTwoBits() {
  #expect(armGuestSVCRValid(0, machineWideFeatures: [.sme2]))
  #expect(armGuestSVCRValid(1, machineWideFeatures: [.sme2]))
  #expect(armGuestSVCRValid(2, machineWideFeatures: [.sme2]))
  #expect(armGuestSVCRValid(3, machineWideFeatures: [.sme2]))
  #expect(!armGuestSVCRValid(4, machineWideFeatures: [.sme2]))
  #expect(!armGuestSVCRValid(UInt64(1) << 63, machineWideFeatures: [.sme2]))
  #expect(!armGuestSVCRValid(0, machineWideFeatures: [.sve2]))
  #expect(!armGuestSVCRValid(3, machineWideFeatures: []))
}

@Test func snapshotConsistencyFollowsTheStoppedLaneMode() {
  let vl: UInt64 = 32
  let svl: UInt64 = 16
  let features: ArmOptionalProcessorFeatures = [.sve2, .sme2]

  withGuestImage(byteCount: sveSize(vl)) { nonStreaming in
    withGuestImage(byteCount: streamingSize(svl)) { streaming in
      withGuestImage(byteCount: zaSize(svl)) { za in
        #expect(resetArmGuestSVETransferImage(into: nonStreaming, vectorLengthBytes: vl))
        #expect(resetArmGuestStreamingSVETransferImage(into: streaming, vectorLengthBytes: svl))
        #expect(resetArmGuestSMEZATransferImage(into: za, vectorLengthBytes: svl))
        let ns = UnsafeRawBufferPointer(nonStreaming)
        let st = UnsafeRawBufferPointer(streaming)
        let z = UnsafeRawBufferPointer(za)

        func snapshot(
          svcr: UInt64?, ns: UnsafeRawBufferPointer?,
          st: UnsafeRawBufferPointer?, z: UnsafeRawBufferPointer?,
          machineVL: UInt64, machineSVL: UInt64,
          features: ArmOptionalProcessorFeatures
        ) -> Bool {
          armGuestScalableVectorSnapshotValid(
            svcr: svcr, nonStreaming: ns, streaming: st, za: z,
            machineVectorLengthBytes: machineVL,
            machineStreamingVectorLengthBytes: machineSVL,
            machineWideFeatures: features)
        }

        // A vCPU that never used the units has no transfer state at all.
        #expect(snapshot(svcr: nil, ns: nil, st: nil, z: nil, machineVL: vl, machineSVL: svl, features: features))

        // Non-streaming lane used, SME never admitted.
        #expect(snapshot(svcr: nil, ns: ns, st: nil, z: nil, machineVL: vl, machineSVL: svl, features: features))
        #expect(snapshot(svcr: 0, ns: ns, st: nil, z: nil, machineVL: vl, machineSVL: svl, features: features))

        // Streaming-mode stop: the streaming image is mandatory, the
        // non-streaming image forbidden, and ZA follows SVCR.ZA exactly.
        #expect(snapshot(svcr: 1, ns: nil, st: st, z: nil, machineVL: vl, machineSVL: svl, features: features))
        #expect(snapshot(svcr: 3, ns: nil, st: st, z: z, machineVL: vl, machineSVL: svl, features: features))
        #expect(!snapshot(svcr: 1, ns: nil, st: nil, z: nil, machineVL: vl, machineSVL: svl, features: features))
        #expect(!snapshot(svcr: 1, ns: ns, st: st, z: nil, machineVL: vl, machineSVL: svl, features: features))
        #expect(!snapshot(svcr: 3, ns: nil, st: st, z: nil, machineVL: vl, machineSVL: svl, features: features))
        #expect(!snapshot(svcr: 1, ns: nil, st: st, z: z, machineVL: vl, machineSVL: svl, features: features))

        // A streaming image can never appear in a non-streaming stop.
        #expect(!snapshot(svcr: 0, ns: ns, st: st, z: nil, machineVL: vl, machineSVL: svl, features: features))
        #expect(!snapshot(svcr: 0, ns: nil, st: st, z: nil, machineVL: vl, machineSVL: svl, features: features))

        // Length evidence must equal the machine exactly.
        #expect(!snapshot(svcr: nil, ns: ns, st: nil, z: nil, machineVL: 16, machineSVL: svl, features: features))
        #expect(!snapshot(svcr: 3, ns: nil, st: st, z: z, machineVL: vl, machineSVL: 32, features: features))

        // Feature evidence gates the whole optional family.
        #expect(!snapshot(svcr: nil, ns: ns, st: nil, z: nil, machineVL: vl, machineSVL: svl, features: []))
        #expect(!snapshot(svcr: 0, ns: ns, st: nil, z: nil, machineVL: vl, machineSVL: svl, features: [.sve2]))
        #expect(snapshot(svcr: nil, ns: ns, st: nil, z: nil, machineVL: vl, machineSVL: svl, features: [.sve2]))
        #expect(!snapshot(svcr: nil, ns: nil, st: st, z: nil, machineVL: vl, machineSVL: svl, features: [.sve2]))
        #expect(snapshot(svcr: nil, ns: nil, st: nil, z: nil, machineVL: vl, machineSVL: svl, features: []))
        #expect(snapshot(svcr: nil, ns: nil, st: nil, z: nil, machineVL: vl, machineSVL: svl, features: [.sve2]))
      }
    }
  }
}

@Test func transferCopyIsValidatedExactAndNonAliasing() {
  let length: UInt64 = 16
  let size = sveSize(length)
  withGuestImage(byteCount: size) { source in
    withGuestImage(byteCount: size) { destination in
      #expect(resetArmGuestSVETransferImage(into: source, vectorLengthBytes: length))
      for index in ArmSVEStateLayout.z0Offset..<size { source[index] = UInt8(index & 0xff) }
      for index in 0..<size { destination[index] = 0xaa }

      #expect(copyArmGuestSVETransferImage(
        from: UnsafeRawBufferPointer(source), into: destination,
        machineWideFeatures: [.sve2]))
      for index in 0..<size { #expect(destination[index] == source[index]) }

      // Overlapping ranges never copy.
      #expect(!copyArmGuestSVETransferImage(
        from: UnsafeRawBufferPointer(destination), into: destination,
        machineWideFeatures: [.sve2]))

      // Malformed input writes nothing.
      source[9] = 0xff
      for index in 0..<size { destination[index] = 0xaa }
      #expect(!copyArmGuestSVETransferImage(
        from: UnsafeRawBufferPointer(source), into: destination,
        machineWideFeatures: [.sve2]))
      #expect(destination.allSatisfy { $0 == 0xaa })
      source[9] = 0

      // Missing feature evidence writes nothing.
      #expect(!copyArmGuestSVETransferImage(
        from: UnsafeRawBufferPointer(source), into: destination,
        machineWideFeatures: []))
      #expect(destination.allSatisfy { $0 == 0xaa })
    }

    // A count mismatch never copies.
    withGuestImage(byteCount: size - 1) { short in
      #expect(!copyArmGuestSVETransferImage(
        from: UnsafeRawBufferPointer(source), into: short,
        machineWideFeatures: [.sve2]))
    }
  }
}

@Test func disjointnessEvidenceIsExact() {
  withGuestImage(byteCount: 64) { first in
    withGuestImage(byteCount: 64) { second in
      #expect(armGuestScalableVectorImagesDisjoint(
        UnsafeRawBufferPointer(first), UnsafeRawBufferPointer(second)))
      #expect(!armGuestScalableVectorImagesDisjoint(
        UnsafeRawBufferPointer(first), UnsafeRawBufferPointer(first)))
    }
  }
}

@Test func eraseZeroesTheWholeSuppliedRange() {
  withGuestImage(byteCount: 96) { image in
    for index in 0..<image.count { image[index] = 0xff }
    eraseArmGuestScalableVectorTransferImage(image)
    #expect(image.allSatisfy { $0 == 0 })
  }
}

@Test func exposurePairsAreCompleteFeatureGatedAndNeverPartial() {
  let unrelated = (UInt64(1) << 31) | (UInt64(1) << 3)

  guard let base = ArmGuestScalableVectorExposure.cptrValue(
    current: unrelated, sve: false, sme: false, machineWideFeatures: [])
  else {
    Issue.record("base exposure must construct without optional units")
    return
  }
  #expect(base & unrelated == unrelated)
  #expect(ArmGuestScalableVectorExposure.exposed(base, unit: .ordinaryFloatingPoint))
  #expect(!ArmGuestScalableVectorExposure.exposed(base, unit: .sve))
  #expect(!ArmGuestScalableVectorExposure.exposed(base, unit: .sme))
  #expect(ArmGuestScalableVectorExposure.pairsExact(base))

  // SVE exposure requires machine-wide SVE2 evidence.
  #expect(ArmGuestScalableVectorExposure.cptrValue(
    current: 0, sve: true, sme: false, machineWideFeatures: []) == nil)
  guard let sveOnly = ArmGuestScalableVectorExposure.cptrValue(
    current: 0, sve: true, sme: false, machineWideFeatures: [.sve2])
  else {
    Issue.record("SVE exposure must construct with SVE2 evidence")
    return
  }
  #expect(ArmGuestScalableVectorExposure.exposed(sveOnly, unit: .sve))
  #expect(!ArmGuestScalableVectorExposure.exposed(sveOnly, unit: .sme))

  // SME exposure requires SME2 evidence and the shared SVE lane.
  #expect(ArmGuestScalableVectorExposure.cptrValue(
    current: 0, sve: false, sme: true, machineWideFeatures: [.sve2, .sme2]) == nil)
  #expect(ArmGuestScalableVectorExposure.cptrValue(
    current: 0, sve: true, sme: true, machineWideFeatures: [.sve2]) == nil)
  guard let both = ArmGuestScalableVectorExposure.cptrValue(
    current: 0, sve: true, sme: true, machineWideFeatures: [.sve2, .sme2])
  else {
    Issue.record("SME exposure must construct with SME2 evidence")
    return
  }
  #expect(ArmGuestScalableVectorExposure.exposed(both, unit: .sve))
  #expect(ArmGuestScalableVectorExposure.exposed(both, unit: .sme))

  // Clearing previously exposed pairs is exact.
  guard let revoked = ArmGuestScalableVectorExposure.cptrValue(
    current: both, sve: false, sme: false, machineWideFeatures: [.sve2, .sme2])
  else {
    Issue.record("exposure revocation must construct")
    return
  }
  #expect(!ArmGuestScalableVectorExposure.exposed(revoked, unit: .sve))
  #expect(!ArmGuestScalableVectorExposure.exposed(revoked, unit: .sme))
  #expect(ArmGuestScalableVectorExposure.exposed(revoked, unit: .ordinaryFloatingPoint))

  // Partial pair encodings are inconsistent machine state.
  #expect(!ArmGuestScalableVectorExposure.pairsExact(UInt64(1) << 16))
  #expect(!ArmGuestScalableVectorExposure.pairsExact(UInt64(1) << 20))
  #expect(!ArmGuestScalableVectorExposure.pairsExact(UInt64(2) << 24))
  #expect(ArmGuestScalableVectorExposure.pairsExact(0))
  #expect(!ArmGuestScalableVectorExposure.exposed(UInt64(1) << 16, unit: .sve))
}

@Test func scalableVectorContractBindsFeatureSelectionToLengthAndExposure() {
  let machine = ArmGuestFeatureMachineEvidence(
    hostFeatures: .all, sveVectorLengthBits: 256, smeStreamingVectorLengthBits: 128)
  let vectorFeatures = ArmGuestFeatures(
    rawValue: ArmGuestFeatures.sve2.rawValue | ArmGuestFeatures.sme2.rawValue)
  guard let contract = ArmGuestScalableVectorContract(
    features: vectorFeatures, machine: machine)
  else {
    Issue.record("scalable-vector contract refused coherent evidence")
    return
  }
  #expect(contract.features == vectorFeatures)
  #expect(contract.sveVectorLengthBits == 256)
  #expect(contract.streamingVectorLengthBits == 128)
  #expect(contract.sveVectorLengthBytes == 32)
  #expect(contract.streamingVectorLengthBytes == 16)

  let current = UInt64(1) << 63 | ArmGuestScalableVectorExposure.zenPair
    | ArmGuestScalableVectorExposure.smenPair
  #expect(
    contract.cptrValue(current: current)
      == current | ArmGuestScalableVectorExposure.fpenPair)

  // A guest created without the vector groups does not inherit exposure or
  // transfer state merely because the machine implements them.
  guard let empty = ArmGuestScalableVectorContract(
    features: ArmGuestFeatures(rawValue: 0), machine: machine)
  else {
    Issue.record("empty scalable-vector contract refused")
    return
  }
  #expect(empty.sveVectorLengthBits == 0 && empty.streamingVectorLengthBits == 0)
  #expect(
    empty.cptrValue(current: current)
      == (current & ~(ArmGuestScalableVectorExposure.zenPair
        | ArmGuestScalableVectorExposure.smenPair))
        | ArmGuestScalableVectorExposure.fpenPair)

  withGuestImage(byteCount: sveSize(32)) { image in
    #expect(resetArmGuestSVETransferImage(into: image, vectorLengthBytes: 32))
    let raw = UnsafeRawBufferPointer(image)
    #expect(contract.snapshotValid(svcr: nil, nonStreaming: raw, streaming: nil, za: nil))
    #expect(!empty.snapshotValid(svcr: nil, nonStreaming: raw, streaming: nil, za: nil))
    #expect(empty.snapshotValid(svcr: nil, nonStreaming: nil, streaming: nil, za: nil))
    // SME state cannot appear in an SVE-only contract even though machine
    // evidence implements SME2.
    let sveOnlyFeatures = ArmGuestFeatures(rawValue: ArmGuestFeatures.sve2.rawValue)
    guard let sveOnly = ArmGuestScalableVectorContract(
      features: sveOnlyFeatures, machine: machine)
    else {
      Issue.record("SVE-only scalable-vector contract refused")
      return
    }
    #expect(sveOnly.snapshotValid(svcr: nil, nonStreaming: raw, streaming: nil, za: nil))
    #expect(!sveOnly.snapshotValid(svcr: 0, nonStreaming: raw, streaming: nil, za: nil))
  }

  // Missing host evidence and malformed lazy-state length evidence never
  // narrow into a smaller contract.
  let missingSME = ArmGuestFeatureMachineEvidence(
    hostFeatures: ArmGuestFeatures(rawValue: ArmGuestFeatures.sve2.rawValue),
    sveVectorLengthBits: 256, smeStreamingVectorLengthBits: 128)
  #expect(ArmGuestScalableVectorContract(features: vectorFeatures, machine: missingSME) == nil)
  let malformedLength = ArmGuestFeatureMachineEvidence(
    hostFeatures: .all, sveVectorLengthBits: 96, smeStreamingVectorLengthBits: 128)
  #expect(ArmGuestScalableVectorContract(features: vectorFeatures, machine: malformedLength) == nil)
  #expect(
    ArmGuestScalableVectorContract(
      features: ArmGuestFeatures(rawValue: ArmGuestFeatures.sme2.rawValue),
      machine: machine) == nil)
}
