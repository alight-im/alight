import TarwinTaskCore
import Testing

private func storeCreateReferenceUInt32(_ value: UInt32, into output: inout [UInt8], at offset: Int) {
  output[offset] = UInt8(truncatingIfNeeded: value)
  output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
  output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
  output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
}

private func storeCreateReferenceUInt64(_ value: UInt64, into output: inout [UInt8], at offset: Int) {
  storeCreateReferenceUInt32(UInt32(truncatingIfNeeded: value), into: &output, at: offset)
  storeCreateReferenceUInt32(UInt32(truncatingIfNeeded: value >> 32), into: &output, at: offset + 4)
}

private func createOptionsWire(
  executable: UInt64 = 21,
  bootstrap: UInt64 = 22,
  application: UInt64 = 0xaaaa,
  team: UInt64 = 0xbbbb,
  entitlements: UInt64 = 0xff00,
  stackSize: UInt64 = 96 * 1024,
  signingSource: UInt32 = 1,
  flags: UInt32 = ProcessCreateOptionsContract.mainProcessFlag,
  reserved: UInt64 = 0
) -> [UInt8] {
  var output = [UInt8](repeating: 0, count: ProcessCreateOptionsWire.byteCount)
  storeCreateReferenceUInt64(executable, into: &output, at: 0)
  storeCreateReferenceUInt64(bootstrap, into: &output, at: 8)
  storeCreateReferenceUInt64(application, into: &output, at: 16)
  storeCreateReferenceUInt64(team, into: &output, at: 24)
  storeCreateReferenceUInt64(entitlements, into: &output, at: 32)
  storeCreateReferenceUInt64(stackSize, into: &output, at: 40)
  storeCreateReferenceUInt32(signingSource, into: &output, at: 48)
  storeCreateReferenceUInt32(flags, into: &output, at: 52)
  storeCreateReferenceUInt64(reserved, into: &output, at: 56)
  return output
}

private func assessCreateOptions(
  _ wire: [UInt8], defaultStackSize: UInt64 = 128 * 1024
) -> ProcessCreateOptionsWireAssessment {
  wire.withUnsafeBytes { bytes in
    ProcessCreateOptionsWire.assess(bytes: bytes, defaultStackSize: defaultStackSize)
  }
}

@Test func processCreateOptionsNormalizeTheExactPrivateWire() {
  let assessment = assessCreateOptions(createOptionsWire())
  guard case .valid(let options) = assessment else {
    Issue.record("valid process-create options were refused: \(assessment)")
    return
  }
  #expect(
    options.executable == 21
      && options.bootstrapChannel == 22
      && options.application == 0xaaaa
      && options.team == 0xbbbb
      && options.requestedEntitlements == 0xff00
      && options.requestedStackBytes == 96 * 1024
      && options.signingSource == .userPlatform
      && !options.developerMode
      && options.isMain)
}

@Test func processCreateOptionsResolveOnlyTheSystemDefaultStack() {
  let assessment = assessCreateOptions(createOptionsWire(stackSize: 0))
  guard case .valid(let options) = assessment else {
    Issue.record("defaulted process-create options were refused")
    return
  }
  #expect(options.requestedStackBytes == 128 * 1024)
  #expect(options.usesDefaultStack)
}

@Test func processCreateOptionsComposeEntitlementsAndKernelAssignedIdentity() {
  let assessment = assessCreateOptions(createOptionsWire(entitlements: 0b1110))
  guard case .valid(let options) = assessment else {
    Issue.record("valid process-create options were refused")
    return
  }
  #expect(options.effectiveEntitlements(declaredByExecutable: 0b1010, jobCeiling: 0b0110) == 0b0010)
  #expect(options.identity(process: 77)?.process == 77)
  #expect(options.identity(process: 77)?.application == 0xaaaa)
  #expect(options.identity(process: 77)?.isMain == true)
  #expect(options.identity(process: 0) == nil)
}

@Test func processCreateOptionsWireMatchesTheVersionOneReferenceLayout() {
  let wire = createOptionsWire(
    executable: 0x1122_3344_5566_7788,
    bootstrap: 0x2122_3344_5566_7788,
    application: 0x3122_3344_5566_7788,
    team: 0x4122_3344_5566_7788,
    entitlements: 0x5122_3344_5566_7788,
    stackSize: 0x6122_3344_5566_7788,
    signingSource: 3,
    flags: 3)

  var encoded = [UInt8](repeating: 0xaa, count: ProcessCreateOptionsWire.byteCount)
  var encodedMatches = false
  encoded.withUnsafeMutableBytes { output in
    switch assessCreateOptions(wire) {
    case .valid(let options):
      encodedMatches = ProcessCreateOptionsWire.encode(options, into: output)
    case .refused:
      break
    }
  }
  #expect(encodedMatches)
  #expect(encoded == wire)
}

@Test func processCreateOptionsRefuseEveryMalformedFixedShape() {
  #expect(
    assessCreateOptions(Array(createOptionsWire().dropLast()))
      == .refused(.inexactByteCount(expected: 64, actual: 63)))
  #expect(assessCreateOptions(createOptionsWire(executable: 0)) == .refused(.zeroExecutableHandle))
  #expect(assessCreateOptions(createOptionsWire(bootstrap: 0)) == .refused(.zeroBootstrapHandle))
  #expect(assessCreateOptions(createOptionsWire(signingSource: 4)) == .refused(.unknownSigningSource(4)))
  #expect(assessCreateOptions(createOptionsWire(flags: 1 << 3)) == .refused(.unknownFlags(1 << 3)))
  #expect(assessCreateOptions(createOptionsWire(reserved: 1)) == .refused(.nonzeroReserved))
  #expect(
    assessCreateOptions(createOptionsWire(stackSize: 0), defaultStackSize: 0)
      == .refused(.absentDefaultStack))
  #expect(
    assessCreateOptions(createOptionsWire(signingSource: 2, flags: 0))
      == .refused(.developerSignatureWithoutDeveloperMode))
}

@Test func developerSignedProcessCreationRequiresDeveloperModeEvidence() {
  let refused = assessCreateOptions(createOptionsWire(signingSource: 2, flags: 0))
  #expect(refused == .refused(.developerSignatureWithoutDeveloperMode))

  let admitted = assessCreateOptions(
    createOptionsWire(signingSource: 2, flags: ProcessCreateOptionsContract.developerModeFlag))
  guard case .valid(let options) = admitted else {
    Issue.record("developer-signed creation with developer-mode evidence was refused")
    return
  }
  #expect(options.signingSource == .developer && options.developerMode)
}

@Test func processCreateOptionsDecodeStaysBoundedAtScale() {
  let wire = createOptionsWire()
  var valid = 0
  var entitlements: UInt64 = 0
  for _ in 0..<20_000 {
    if case .valid(let options) = assessCreateOptions(wire) {
      valid += 1
      entitlements &+= options.effectiveEntitlements(declaredByExecutable: 0xffff, jobCeiling: 0xffff)
    }
  }
  #expect(valid == 20_000)
  #expect(entitlements == UInt64(20_000) * 0xff00)
}
