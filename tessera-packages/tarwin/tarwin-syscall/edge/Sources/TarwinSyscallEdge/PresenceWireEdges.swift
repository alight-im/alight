import TarwinSyscallExact

/// Exact wire edges of the grant, picker and interactive-authority calls of
/// LibTessera section 14. These validators cover only the scalar meanings,
/// fixed geometries and user span shapes carried by the call itself. Handle
/// authority, type and rights, the caller's main-process identity, job-tree
/// management, token validity, the widening comparison against the target
/// handle's current rights, grant state and everything the Presence service
/// decides remain implementation evidence.

/// The fixed 32-byte interaction-token record every interactive call names
/// by address. Its contents are the display system's proof and are opaque
/// at this boundary: the kernel copies them once and the service decides
/// their validity.
public func assessPresenceTokenWire(
  address: UInt64, userRange: Range<UInt64>
) -> UserSpanAssessment {
  assessUserByteSpan(address: address, byteCount: 32, userRange: userRange)
}

public enum PresenceTextField: Equatable, Sendable {
  case capability
  case setting
}

public enum PresenceWireIssue: Equatable, Sendable {
  case emptyRights
  case rightsOutsideValidMask(UInt64)
  case unknownLifetime(UInt64)
  case unknownPickerMode(UInt64)
  case invalidTokenSpan(UserSpanRefusal)
  case invalidOptionsSpan(UserSpanRefusal)
  case textTooLong(PresenceTextField)
  case emptyText(PresenceTextField)
  case invalidTextSpan(PresenceTextField, UserSpanRefusal)
  case parametersTooLong(UInt64)
  case invalidParametersSpan(UserSpanRefusal)
  case outputTooWide(UInt64)
  case invalidOutputSpan(UserSpanRefusal)
}

/// The outcome shape shared by every presence wire validator.
public enum PresenceWireAssessment: Equatable, Sendable {
  case valid
  case refused(PresenceWireIssue)
}

private func presenceRefused(_ issue: PresenceWireIssue) -> PresenceWireAssessment {
  .refused(issue)
}

private func assessPresenceRightsWord(_ rights: UInt64) -> PresenceWireIssue? {
  if rights == 0 { return .emptyRights }
  if rights & ~UInt64(0xffff_ffff) != 0 { return .rightsOutsideValidMask(rights) }
  return nil
}

/// Grant.request carries a nonempty rights word inside the 32-bit object
/// rights mask, a lifetime selector zero through two (once, session,
/// persistent) and the fixed 32-byte interaction-token span. Whether the
/// requested rights widen what the target handle already carries is a
/// comparison against live handle state and remains kernel evidence, as do
/// the target Node and the brokered process.
public func assessGrantRequestWire(
  rights: UInt64, lifetime: UInt64, tokenAddress: UInt64, userRange: Range<UInt64>
) -> PresenceWireAssessment {
  if let issue = assessPresenceRightsWord(rights) { return presenceRefused(issue) }
  guard lifetime <= 2 else { return presenceRefused(.unknownLifetime(lifetime)) }
  switch assessPresenceTokenWire(address: tokenAddress, userRange: userRange) {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    // The token record is fixed at 32 bytes; this case is unreachable.
    return .valid
  case .refused(let refusal):
    return presenceRefused(.invalidTokenSpan(refusal))
  }
}

/// Picker.present carries the closed mode selector zero through five, the
/// fixed 96-byte picker-option record span and the 32-byte token span. The
/// record's contents are validated separately after their entry copy.
public func assessPickerPresentWire(
  mode: UInt64, optionsAddress: UInt64, tokenAddress: UInt64, userRange: Range<UInt64>
) -> PresenceWireAssessment {
  guard mode <= 5 else { return presenceRefused(.unknownPickerMode(mode)) }
  switch assessUserByteSpan(address: optionsAddress, byteCount: 96, userRange: userRange) {
  case .valid:
    break
  case .zeroLengthNoAccess:
    // The option record is fixed at 96 bytes; this case is unreachable.
    break
  case .refused(let refusal):
    return presenceRefused(.invalidOptionsSpan(refusal))
  }
  switch assessPresenceTokenWire(address: tokenAddress, userRange: userRange) {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    return .valid
  case .refused(let refusal):
    return presenceRefused(.invalidTokenSpan(refusal))
  }
}

public enum PresencePickerBufferField: Equatable, Sendable {
  case suggestedName
  case allowedKinds
  case title
}

public enum PresencePickerContentsIssue: Equatable, Sendable {
  case copyFailed
  case emptyRights
  case rightsOutsideValidMask(UInt64)
  case unknownLifetime(UInt64)
  case flagsOutsideWireMask(UInt64)
  case reservedWordNonzero(index: Int, value: UInt64)
  case textTooLong(PresencePickerBufferField, UInt64)
  case invalidTextSpan(PresencePickerBufferField, UserSpanRefusal)
}

public enum PresencePickerContentsAssessment: Equatable, Sendable {
  /// The copied record is a well-formed version-1 picker request: scalar
  /// fields inside their vocabularies and every text buffer either empty or
  /// a bounded span inside user memory.
  case valid(rights: UInt64, lifetime: UInt64, flags: UInt64)
  case refused(PresencePickerContentsIssue)
}

// Invariant: `bytes` is the caller's immutable snapshot of fixed wire
// bytes, read only inside the length it was made with; it is never used as
// live user memory.
private func presenceLittleEndianWireWord(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    value |= UInt64(unsafe bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

/// Validate the immutable 96-byte picker-option snapshot the kernel copies
/// once at entry. `copied` is exactly the bytes of the already-proved span;
/// nil models a failed fault-recoverable copy, which is malformed input
/// rather than service refusal. Word zero is the rights word, word one's
/// low half the lifetime and its high half the flags, words two and three
/// the cleared handle fields, word pairs four through nine the three text
/// buffers and words ten and eleven reserved. The bytes of the three texts
/// are copied later by the service, so their contents cannot be frozen as
/// trap facts: only their spans are wire shape. Which kind-list grammar or
/// title presentation the picker applies remains its policy.
// Invariant: `copied` is the immutable kernel snapshot of the fixed record,
// or nil when that copy failed; it is never used as live user memory.
public func assessPickerOptionsContents(
  copied: UnsafeRawBufferPointer?, userRange: Range<UInt64>
) -> PresencePickerContentsAssessment {
  guard let copied = unsafe copied, copied.count >= 96 else { return .refused(.copyFailed) }
  func word(_ index: Int) -> UInt64 {
    unsafe presenceLittleEndianWireWord(copied, index * 8)
  }
  let rights = word(0)
  if rights == 0 { return .refused(.emptyRights) }
  if rights & ~UInt64(0xffff_ffff) != 0 { return .refused(.rightsOutsideValidMask(rights)) }
  let lifetime = word(1) & 0xffff_ffff
  guard lifetime <= 2 else { return .refused(.unknownLifetime(lifetime)) }
  let flags = word(1) >> 32
  guard flags & ~UInt64(3) == 0 else { return .refused(.flagsOutsideWireMask(flags)) }
  for index in 10...11 {
    let reserved = word(index)
    guard reserved == 0 else { return .refused(.reservedWordNonzero(index: index, value: reserved)) }
  }
  let fields: [PresencePickerBufferField] = [.suggestedName, .allowedKinds, .title]
  for pair in 0..<3 {
    let address = word(4 + pair * 2)
    let count = word(4 + pair * 2 + 1)
    guard count <= 4096 else { return .refused(.textTooLong(fields[pair], count)) }
    if count != 0 {
      switch assessUserByteSpan(address: address, byteCount: count, userRange: userRange) {
      case .valid:
        break
      case .zeroLengthNoAccess:
        break
      case .refused(let refusal):
        return .refused(.invalidTextSpan(fields[pair], refusal))
      }
    }
  }
  return .valid(rights: rights, lifetime: lifetime, flags: flags)
}

/// The output shape shared by Grant.list and Grant.info: a byte count of at
/// most the UInt32 wire width, where a zero count is the valid no-access
/// form at every address and a nonzero count must be a whole valid span.
/// A short valid buffer is the completion's capacity result, not malformed
/// input, so capacity is deliberately unexamined here.
public func assessPresenceOutputWire(
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>
) -> PresenceWireAssessment {
  guard byteCount <= UInt64(UInt32.max) else {
    return presenceRefused(.outputTooWide(byteCount))
  }
  if byteCount == 0 { return .valid }
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    return .valid
  case .refused(let refusal):
    return presenceRefused(.invalidOutputSpan(refusal))
  }
}

/// One bounded nonempty name span: a capability of Authorization.request or
/// a setting of Settings.redirect. The wire shape is one to 4,096 bytes
/// wholly inside user memory; which names exist is service policy.
public func assessPresenceNameWire(
  _ field: PresenceTextField, address: UInt64, byteCount: UInt64, userRange: Range<UInt64>
) -> PresenceWireAssessment {
  guard byteCount != 0 else { return presenceRefused(.emptyText(field)) }
  guard byteCount <= 4096 else { return presenceRefused(.textTooLong(field)) }
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    return presenceRefused(.emptyText(field))
  case .refused(let refusal):
    return presenceRefused(.invalidTextSpan(field, refusal))
  }
}

/// Authorization.request carries a nonempty bounded capability name, a
/// parameter object of at most 65,536 bytes whose zero-length form performs
/// no access at any address, and the fixed token span. The capability's
/// meaning and the parameter object's grammar are service policy, as is the
/// brokered process.
public func assessAuthorizationRequestWire(
  capabilityAddress: UInt64, capabilityCount: UInt64,
  parametersAddress: UInt64, parametersCount: UInt64,
  tokenAddress: UInt64, userRange: Range<UInt64>
) -> PresenceWireAssessment {
  switch assessPresenceNameWire(
    .capability, address: capabilityAddress, byteCount: capabilityCount, userRange: userRange)
  {
  case .valid:
    break
  case .refused(let issue):
    return presenceRefused(issue)
  }
  guard parametersCount <= 65_536 else {
    return presenceRefused(.parametersTooLong(parametersCount))
  }
  if parametersCount != 0 {
    switch assessUserByteSpan(
      address: parametersAddress, byteCount: parametersCount, userRange: userRange)
    {
    case .valid:
      break
    case .zeroLengthNoAccess:
      break
    case .refused(let refusal):
      return presenceRefused(.invalidParametersSpan(refusal))
    }
  }
  switch assessPresenceTokenWire(address: tokenAddress, userRange: userRange) {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    return .valid
  case .refused(let refusal):
    return presenceRefused(.invalidTokenSpan(refusal))
  }
}

/// Settings.redirect carries a nonempty bounded setting name and the fixed
/// token span. Which settings exist remains Settings policy.
public func assessSettingsRedirectWire(
  settingAddress: UInt64, settingCount: UInt64, tokenAddress: UInt64, userRange: Range<UInt64>
) -> PresenceWireAssessment {
  switch assessPresenceNameWire(
    .setting, address: settingAddress, byteCount: settingCount, userRange: userRange)
  {
  case .valid:
    break
  case .refused(let issue):
    return presenceRefused(issue)
  }
  switch assessPresenceTokenWire(address: tokenAddress, userRange: userRange) {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    return .valid
  case .refused(let refusal):
    return presenceRefused(.invalidTokenSpan(refusal))
  }
}
