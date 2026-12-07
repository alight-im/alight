import TarwinArchAarch64
import Testing

private struct IndirectStage2Memory: ArmStage2TableMemory {
  var words: [UInt64: UInt64] = [:]
  mutating func readWord(at physicalAddress: UInt64) -> UInt64? { words[physicalAddress] }
  mutating func write(_ word: UInt64, at physicalAddress: UInt64) { words[physicalAddress] = word }
}

private func makeIndirectControl(indirection: Bool = true, overlay: Bool = false) throws
  -> ArmStage2TranslationControl
{
  var features: ArmOptionalProcessorFeatures = []
  if indirection { features.insert(.stage2PermissionIndirection) }
  if overlay { features.insert(.stage2PermissionOverlay) }
  return try #require(
    ArmStage2TranslationControl(
      inputAddressBits: 36,
      outputAddressBits: 40,
      vmidBits: 8,
      format: .bits48,
      hardwareAccessFlag: false,
      hardwareDirtyState: false,
      permissionIndirection: indirection,
      permissionOverlay: overlay,
      optionalFeatures: features))
}

@Test func stageTwoFeatureEvidenceDecodesExactS2PIEAndS2POEFields() throws {
  func snapshot(mmfr3: UInt64) -> ArmProcessorFeatures? {
    var raw = [UInt64](repeating: 0, count: 17)
    raw[0] = 8
    raw[9] = 24_000_000
    for (index, shift, value) in [
      (1, 16, 1), (1, 20, 1), (1, 8, 1), (1, 24, 1), (2, 4, 1), (2, 0, 1),
      (3, 16, 1), (3, 20, 2), (3, 28, 1), (3, 44, 1), (3, 52, 2), (4, 4, 1),
      (4, 20, 2), (4, 12, 1), (4, 16, 1), (4, 32, 1), (4, 36, 1), (6, 20, 1),
      (7, 8, 1), (7, 20, 2), (8, 32, 1),
    ] { raw[index] |= UInt64(value) << shift }
    raw[15] = mmfr3
    return raw.withUnsafeBufferPointer { ArmProcessorFeatures($0) }
  }

  let implemented = try #require(snapshot(mmfr3: UInt64(1) << 12 | UInt64(1) << 20))
  #expect(implemented.optionalFeatures.contains(.stage2PermissionIndirection))
  #expect(implemented.optionalFeatures.contains(.stage2PermissionOverlay))
  let reserved = try #require(snapshot(mmfr3: UInt64(2) << 12 | UInt64(2) << 20))
  #expect(!reserved.optionalFeatures.contains(.stage2PermissionIndirection))
  #expect(!reserved.optionalFeatures.contains(.stage2PermissionOverlay))
}

@Test func stageTwoIndirectPermissionEncodingMatchesReferenceBitPositionsAndMasks() throws {
  // TF-RMM scatters PIIndex through descriptor bits 6, 51, 53 and 54 and
  // places POIndex in bits [62:59]. Exercise a nontrivial parity pattern.
  let index: UInt8 = 0b1011
  let bits = try #require(ArmStage2PermissionEncoding.baseIndexBits(index))
  #expect(bits == (UInt64(1) << 6) | (UInt64(1) << 51) | (UInt64(1) << 54))
  #expect(ArmStage2PermissionEncoding.baseIndex(ofLeaf: bits) == index)
  let overlayBits = try #require(ArmStage2PermissionEncoding.overlayIndexBits(index))
  #expect(overlayBits == UInt64(index) << 59)
  #expect(ArmStage2PermissionEncoding.overlayIndex(ofLeaf: overlayBits) == index)

  #expect(ArmStage2PermissionEncoding.permission(
    in: ArmStage2PermissionEncoding.canonicalBaseRegister, index: ArmStage2BasePermissionIndex.readWrite.rawValue)
    == .readWrite)
  #expect(ArmStage2PermissionEncoding.permission(
    in: ArmStage2PermissionEncoding.canonicalBaseRegister, index: 15) == .noAccess)

  let masked = try #require(ArmStage2PermissionEncoding.flattenedPermissions(
    base: .readWriteExecute, overlay: .readWriteUserExecute))
  #expect(masked.permits(.write))
  #expect(masked.permits(.userInstructionFetch))
  #expect(!masked.permits(.privilegedInstructionFetch))
  #expect(ArmStage2PermissionEncoding.flattenedPermissions(base: .reserved1) == nil)
  #expect(ArmStage2PermissionEncoding.flattenedPermissions(base: .memoryReadOnly) == nil)
}

@Test func stageTwoIndirectLeafRoundTripsAndPreservesExactDirtyAndOverlayState() throws {
  let state = try #require(ArmStage2IndirectPermissionState(
    baseRegister: ArmStage2PermissionEncoding.canonicalBaseRegister,
    overlayRegister: 0))
  let descriptor = try #require(armStage2IndirectLeafDescriptor(
    physicalAddress: 0x6000_0000,
    level: 3,
    baseIndex: .readWrite,
    overlayIndex: 7,
    memoryType: .normalWriteBack,
    format: .bits48,
    contiguous: true))
  let leaf = try #require(armStage2IndirectLeafDecode(
    descriptor,
    level: 3,
    format: .bits48,
    permissions: state,
    overlayEnabled: false,
    dirtyStateTracking: true))
  #expect(leaf.access == .readWrite)
  #expect(leaf.permissionEncoding == .indirect(baseIndex: 2, overlayIndex: 7))
  #expect(leaf.dirtyState == .dirty)
  #expect(leaf.effectivePermissions.permits(.write))
  #expect(descriptor & (UInt64(1) << 7) != 0)

  let clean = try #require(armStage2IndirectLeafDescriptor(
    physicalAddress: 0x6000_0000,
    level: 3,
    baseIndex: .readWrite,
    memoryType: .normalWriteBack,
    format: .bits48,
    dirtyState: .clean))
  #expect(clean & (UInt64(1) << 7) == 0)
  let cleanLeaf = try #require(armStage2IndirectLeafDecode(
    clean,
    level: 3,
    format: .bits48,
    permissions: state,
    overlayEnabled: false,
    dirtyStateTracking: true))
  #expect(cleanLeaf.dirtyState == .clean)

  let dirty = try #require(armStage2IndirectDirtyAfterWriteEntry(
    clean,
    level: 3,
    format: .bits48,
    permissions: state,
    overlayEnabled: false))
  #expect(dirty & (UInt64(1) << 7) != 0)
  let rearmed = try #require(armStage2IndirectDirtyRearmedEntry(
    dirty,
    level: 3,
    format: .bits48,
    permissions: state,
    overlayEnabled: false))
  #expect(rearmed == clean)
  let sealed = try #require(armStage2IndirectDirtySealedReadOnlyEntry(
    dirty,
    level: 3,
    format: .bits48,
    permissions: state,
    overlayEnabled: false,
    dirtyStateTracking: true))
  let sealedLeaf = try #require(armStage2IndirectLeafDecode(
    sealed,
    level: 3,
    format: .bits48,
    permissions: state,
    overlayEnabled: false,
    dirtyStateTracking: true))
  #expect(sealedLeaf.access == .readOnly)
  #expect(sealedLeaf.dirtyState == .notTracked)

  let foreignS2PIR = ArmStage2PermissionEncoding.canonicalBaseRegister
    | UInt64(ArmStage2PermissionValue.readWrite.rawValue) << 20
  #expect(ArmStage2IndirectPermissionState(baseRegister: foreignS2PIR) == nil)
}

@Test func stageTwoWalkerFlattensOverlayPermissionsAndRequiresRegisterEvidence() throws {
  let control = try makeIndirectControl(indirection: true, overlay: true)
  let root: UInt64 = 0x10_0000
  let table: UInt64 = 0x20_0000
  let frame: UInt64 = 0x80_0000
  let ipa: UInt64 = 0x0123_4567
  let walker = try #require(ArmStage2Walker(physicalRoot: root, control: control))
  var memory = IndirectStage2Memory()
  let rootIndex = try #require(control.geometry.walkIndex(ipa: ipa, level: control.geometry.startLevel))
  let leafIndex = try #require(control.geometry.walkIndex(ipa: ipa, level: 3))
  let leafAddress = table + leafIndex * 8
  memory.write(
    try #require(armStage2TableDescriptor(physicalTable: table, level: 2, format: .bits48)),
    at: root + rootIndex * 8)
  memory.write(
    try #require(armStage2IndirectLeafDescriptor(
      physicalAddress: frame,
      level: 3,
      baseIndex: .readWrite,
      overlayIndex: 1,
      memoryType: .normalWriteBack,
      format: .bits48)),
    at: leafAddress)

  switch walker.translate(intermediatePhysicalAddress: ipa, operation: .read, memory: &memory) {
  case .failed(.missingPermissionEvidence): break
  case let other: Issue.record("missing S2PIR/S2POR evidence must fail closed, got \(other)")
  }

  // Overlay entry one is read-only with execution at both lower exception
  // levels: it masks write off the canonical read-write base but cannot widen
  // that base's no-execute permission.
  let overlay = UInt64(ArmStage2PermissionValue.readOnlyExecute.rawValue) << 4
  let state = try #require(ArmStage2IndirectPermissionState(
    baseRegister: ArmStage2PermissionEncoding.canonicalBaseRegister,
    overlayRegister: overlay))
  switch walker.translate(
    intermediatePhysicalAddress: ipa,
    operation: .read,
    memory: &memory,
    permissions: state)
  {
  case .translated(let leaf, let hostAddress):
    #expect(hostAddress == frame + (ipa & 0x3fff))
    #expect(leaf.permissionEncoding == .indirect(baseIndex: 2, overlayIndex: 1))
  case let other: Issue.record("masked read must translate, got \(other)")
  }
  for operation in [ArmStage2AccessOperation.write, .userInstructionFetch, .privilegedInstructionFetch] {
    switch walker.translate(
      intermediatePhysicalAddress: ipa,
      operation: operation,
      memory: &memory,
      permissions: state)
    {
    case .failed(.permissionFault(leaf: _, operation: _)): break
    case let other: Issue.record("overlay must not widen \(operation), got \(other)")
    }
  }
}

@Test func stageTwoControlRequiresMachineEvidenceAndRoundTripsS2PIES2POE() throws {
  var none: ArmOptionalProcessorFeatures = []
  #expect(
    ArmStage2TranslationControl(
      inputAddressBits: 36,
      outputAddressBits: 40,
      vmidBits: 8,
      format: .bits48,
      hardwareAccessFlag: false,
      hardwareDirtyState: false,
      permissionIndirection: true,
      optionalFeatures: none) == nil)
  #expect(
    ArmStage2TranslationControl(
      inputAddressBits: 36,
      outputAddressBits: 40,
      vmidBits: 8,
      format: .bits48,
      hardwareAccessFlag: false,
      hardwareDirtyState: false,
      permissionOverlay: true,
      optionalFeatures: none) == nil)

  none.formUnion([.stage2PermissionIndirection, .stage2PermissionOverlay])
  let control = try #require(
    ArmStage2TranslationControl(
      inputAddressBits: 36,
      outputAddressBits: 40,
      vmidBits: 8,
      format: .bits48,
      hardwareAccessFlag: false,
      hardwareDirtyState: false,
      permissionIndirection: true,
      permissionOverlay: true,
      optionalFeatures: none))
  #expect(control.rawValue & (UInt64(1) << 36) != 0)
  #expect(control.rawValue & (UInt64(1) << 37) != 0)
  let decoded = try #require(ArmStage2TranslationControl(rawValue: control.rawValue))
  #expect(decoded.permissionIndirection)
  #expect(decoded.permissionOverlay)
}
