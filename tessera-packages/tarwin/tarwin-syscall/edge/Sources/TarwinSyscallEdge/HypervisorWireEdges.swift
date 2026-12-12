import TarwinSyscallExact

/// Exact wire edges of the train-private §23.3 hypervisor calls. These
/// validators cover facts carried directly by the trap words: creation
/// selector vocabularies and flags, mapping permission bits, bounded dirty
/// bitmap dimensions, interrupt-injection metadata shape, and the aligned
/// user word buffers used by exits and register transfers. Object existence,
/// type, rights, architecture/controller support, address-space capacity,
/// feature availability, device assignment policy, vCPU state and whether a
/// register set exists remain hypervisor implementation evidence.

public enum VirtualMachineCreateWireIssue: Equatable, Sendable {
  case unknownArchitecture(UInt64)
  case unknownInterruptController(UInt64)
  case unknownFlags(UInt64)
}

public enum VirtualMachineCreateWireAssessment: Equatable, Sendable {
  case valid(
    architecture: UInt64, interruptController: UInt64,
    addressBits: UInt64, cpuFeatures: UInt64, nested: Bool, confidential: Bool)
  case refused(VirtualMachineCreateWireIssue)
}

/// VirtualMachine.create's two closed enumerations and flag vocabulary.
/// Architecture values 1, 2 and 3 are aarch64, x64 and rv64; controller
/// values 1, 2 and 3 are vGICv3/ITS, local APIC and AIA/IMSIC. Bits 0 and 1
/// are nested and confidential. The pairing of architecture and controller,
/// the supported address-bit width and the feature word are implementation
/// feature evidence rather than malformed wire shape.
public func assessVirtualMachineCreateWire(
  architecture: UInt64, interruptController: UInt64,
  addressBits: UInt64, cpuFeatures: UInt64, flags: UInt64
) -> VirtualMachineCreateWireAssessment {
  guard architecture >= 1, architecture <= 3 else {
    return .refused(.unknownArchitecture(architecture))
  }
  guard interruptController >= 1, interruptController <= 3 else {
    return .refused(.unknownInterruptController(interruptController))
  }
  let unknownFlags = flags & ~UInt64(3)
  guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
  return .valid(
    architecture: architecture, interruptController: interruptController,
    addressBits: addressBits, cpuFeatures: cpuFeatures,
    nested: flags & 1 != 0, confidential: flags & 2 != 0)
}

public enum VirtualMachineMapWireIssue: Equatable, Sendable {
  case emptyPermissionSet
  case unknownPermissionBits(UInt64)
}

public enum VirtualMachineMapWireAssessment: Equatable, Sendable {
  case valid(permissions: UInt64)
  case refused(VirtualMachineMapWireIssue)
}

/// VirtualMachine.map's permission bits are read, write and execute
/// (bits 0...2) and the set must be nonempty. Offset, length, guest address
/// alignment, memory-object length and overlapping guest mappings are all
/// object-state evidence.
public func assessVirtualMachineMapWire(permissions: UInt64) -> VirtualMachineMapWireAssessment {
  guard permissions != 0 else { return .refused(.emptyPermissionSet) }
  let unknown = permissions & ~UInt64(7)
  guard unknown == 0 else { return .refused(.unknownPermissionBits(unknown)) }
  return .valid(permissions: permissions)
}

public enum VirtualMachineDirtyLogWireIssue: Equatable, Sendable {
  case emptyBitmap
  case tooManyWords(UInt64)
  case unalignedBitmapAddress
  case invalidBitmapSpan(UserSpanRefusal)
}

public enum VirtualMachineDirtyLogWireAssessment: Equatable, Sendable {
  case valid(wordCount: UInt64, byteCount: UInt64)
  case refused(VirtualMachineDirtyLogWireIssue)
}

/// VirtualMachine.dirtyLog names a nonzero, eight-byte-aligned caller bitmap
/// of at most the provider's fixed 64-word scratch. The word count is proved
/// before multiplication; the guest address range and whether any dirty bits
/// exist are VM state evidence.
public func assessVirtualMachineDirtyLogWire(
  bitmapAddress: UInt64, wordCount: UInt64, userRange: Range<UInt64>
) -> VirtualMachineDirtyLogWireAssessment {
  guard wordCount != 0 else { return .refused(.emptyBitmap) }
  guard wordCount <= 64 else { return .refused(.tooManyWords(wordCount)) }
  let byteCount = wordCount * 8
  if bitmapAddress & 7 != 0 { return .refused(.unalignedBitmapAddress) }
  switch assessUserByteSpan(
    address: bitmapAddress, byteCount: byteCount, userRange: userRange)
  {
  case .valid:
    return .valid(wordCount: wordCount, byteCount: byteCount)
  case .zeroLengthNoAccess:
    return .refused(.invalidBitmapSpan(.emptyUserRange))
  case .refused(let refusal):
    return .refused(.invalidBitmapSpan(refusal))
  }
}

public enum VirtualMachineInterruptWireIssue: Equatable, Sendable {
  case unknownKind(UInt64)
  case nonzeroTrailingMetadata(second: UInt64, third: UInt64)
}

public enum VirtualMachineInterruptWireAssessment: Equatable, Sendable {
  case valid(kind: UInt64, first: UInt64, second: UInt64, third: UInt64)
  case refused(VirtualMachineInterruptWireIssue)
}

/// Interrupt kind zero is the plain vector form and carries only `first`;
/// kind one is the extended form whose remaining two metadata words are
/// meaningful to the interrupt-controller implementation. Whether either
/// interrupt can be injected is controller state evidence.
public func assessVirtualMachineInterruptWire(
  kind: UInt64, first: UInt64, second: UInt64, third: UInt64
) -> VirtualMachineInterruptWireAssessment {
  guard kind <= 1 else { return .refused(.unknownKind(kind)) }
  guard kind == 1 || (second == 0 && third == 0) else {
    return .refused(.nonzeroTrailingMetadata(second: second, third: third))
  }
  return .valid(kind: kind, first: first, second: second, third: third)
}

public enum VirtualCpuExitWireIssue: Equatable, Sendable {
  case unalignedExitAddress
  case invalidExitSpan(UserSpanRefusal)
}

public enum VirtualCpuExitWireAssessment: Equatable, Sendable {
  case valid
  case refused(VirtualCpuExitWireIssue)
}

/// VirtualCpu.run writes the fixed twelve-word, 96-byte exit record. The
/// output pointer is a word buffer and therefore must be eight-byte aligned
/// and wholly inside the user range before the vCPU is entered.
public func assessVirtualCpuExitWire(
  exitAddress: UInt64, userRange: Range<UInt64>
) -> VirtualCpuExitWireAssessment {
  if exitAddress & 7 != 0 { return .refused(.unalignedExitAddress) }
  switch assessUserByteSpan(address: exitAddress, byteCount: 96, userRange: userRange) {
  case .valid: return .valid
  case .zeroLengthNoAccess: return .refused(.invalidExitSpan(.emptyUserRange))
  case .refused(let refusal): return .refused(.invalidExitSpan(refusal))
  }
}

public enum VirtualCpuRegisterSelectorWireAssessment: Equatable, Sendable {
  /// A selector in the train's version-1 register-set numbering. Whether a
  /// vCPU backing offers it remains implementation evidence.
  case trainVocabulary(selector: UInt64)
  /// A selector outside the train vocabulary. This is Unsupported feature
  /// evidence, never malformed input.
  case unsupportedSelector(UInt64)
}

/// Classify the register-set selector before width or buffer validation.
/// Selectors 0...7 are the train numbering: integer, program, completion,
/// x64 system, three architecture-context surfaces and the machine-length
/// vector/scalable-vector surface. A backing may still answer Unsupported
/// for any one of them.
public func assessVirtualCpuRegisterSelectorWire(
  _ selector: UInt64
) -> VirtualCpuRegisterSelectorWireAssessment {
  selector <= 7 ? .trainVocabulary(selector: selector) : .unsupportedSelector(selector)
}

public enum VirtualCpuRegisterWireIssue: Equatable, Sendable {
  case emptyRegisterBank
  case zeroRegisterAddress
  case wrongWordCount(expected: UInt64, actual: UInt64)
  case byteCountOverflow(UInt64)
  case unalignedRegisterAddress
  case invalidRegisterSpan(UserSpanRefusal)
}

public enum VirtualCpuRegisterWireAssessment: Equatable, Sendable {
  case valid(wordCount: UInt64, byteCount: UInt64)
  case refused(VirtualCpuRegisterWireIssue)
}

/// Validate the user word-buffer shape of VirtualCpu.getRegisters and
/// setRegisters when `expectedWordCount` is the backing's exact width for
/// the offered selector. The register selector itself is not a
/// malformed-input fact: selectors outside the train vocabulary and valid
/// selectors a backing does not implement both surface as Unsupported before
/// width validation. Once the backing has supplied the width, however, the
/// caller's count must equal it exactly; multiplication must then be exact,
/// and the nonzero user span must be word aligned.
public func assessVirtualCpuRegisterBufferWire(
  address: UInt64, wordCount: UInt64, expectedWordCount: UInt64, userRange: Range<UInt64>
) -> VirtualCpuRegisterWireAssessment {
  guard wordCount != 0 else { return .refused(.emptyRegisterBank) }
  guard wordCount == expectedWordCount else {
    return .refused(.wrongWordCount(expected: expectedWordCount, actual: wordCount))
  }
  guard address != 0 else { return .refused(.zeroRegisterAddress) }
  let (byteCount, overflow) = wordCount.multipliedReportingOverflow(by: 8)
  guard !overflow else { return .refused(.byteCountOverflow(wordCount)) }
  if address & 7 != 0 { return .refused(.unalignedRegisterAddress) }
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid:
    return .valid(wordCount: wordCount, byteCount: byteCount)
  case .zeroLengthNoAccess:
    return .refused(.invalidRegisterSpan(.emptyUserRange))
  case .refused(let refusal):
    return .refused(.invalidRegisterSpan(refusal))
  }
}

/// The fixed widths that are independent of a backing's machine-specific
/// state once its selector is offered. Program state is two words and
/// stopped-exit completion one word on every architecture; selector three
/// is the fixed 24-word x64 system-state surface. Integer banks are sixteen
/// or thirty-two words by machine type, while in-vocabulary selectors four
/// through seven remain architecture- or machine-length-specific backing
/// evidence; selectors above seven are outside the train numbering.
public func virtualCpuFixedRegisterWordCount(selector: UInt64) -> UInt64? {
  switch selector {
  case 1: 2
  case 2: 1
  case 3: 24
  default: nil
  }
}

/// Validate one program-state register transfer. Selector 1 has the
/// universal two-word width, independent of architecture.
public func assessVirtualCpuProgramRegisterWire(
  address: UInt64, wordCount: UInt64, userRange: Range<UInt64>
) -> VirtualCpuRegisterWireAssessment {
  guard wordCount == 2 else {
    return .refused(.wrongWordCount(expected: 2, actual: wordCount))
  }
  return assessVirtualCpuRegisterBufferWire(
    address: address, wordCount: wordCount, expectedWordCount: 2, userRange: userRange)
}

/// Validate one stopped-exit completion transfer. Selector 2 has the
/// universal one-word width, independent of architecture.
public func assessVirtualCpuCompletionRegisterWire(
  address: UInt64, wordCount: UInt64, userRange: Range<UInt64>
) -> VirtualCpuRegisterWireAssessment {
  guard wordCount == 1 else {
    return .refused(.wrongWordCount(expected: 1, actual: wordCount))
  }
  return assessVirtualCpuRegisterBufferWire(
    address: address, wordCount: wordCount, expectedWordCount: 1, userRange: userRange)
}

/// Validate one x64 system-state transfer. Selector three has the fixed
/// 24-word width of that architecture's system register surface.
public func assessVirtualCpuSystemRegisterWire(
  address: UInt64, wordCount: UInt64, userRange: Range<UInt64>
) -> VirtualCpuRegisterWireAssessment {
  guard wordCount == 24 else {
    return .refused(.wrongWordCount(expected: 24, actual: wordCount))
  }
  return assessVirtualCpuRegisterBufferWire(
    address: address, wordCount: wordCount, expectedWordCount: 24, userRange: userRange)
}
