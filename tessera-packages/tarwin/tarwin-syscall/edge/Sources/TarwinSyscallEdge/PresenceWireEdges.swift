import TarwinSyscallExact

/// Exact wire edges of the grant, picker and interactive-authority calls of
/// LibTessera section 14. These validators cover only the scalar meanings,
/// fixed geometries and user span shapes carried by the call itself. Handle
/// authority, type and rights, the caller's main-process identity, job-tree
/// management, token validity, grant state and everything the Presence
/// service decides remain implementation evidence. The submission oracle
/// below models the exact order in which that current evidence — including
/// the widening comparison against the target handle's rights — is consumed.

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

// MARK: - Submission evidence ordering

/// What one exact handle lookup proved at the Presence boundary. The oracle
/// does not model the handle table; it models what the call is permitted to
/// learn from a lookup and in which order that evidence may be consumed.
/// `.granted` carries the rights word because both the fixed capability
/// requirement and Grant.request's widening comparison are externally exact.
public enum PresenceHandleEvidence: Equatable, Sendable {
  case invalidHandle
  case wrongType
  case accessDenied
  case granted(rights: UInt64)
}

/// What a nonzero `forProcess` lookup proved. Zero is the caller itself and
/// performs no lookup at all.
public enum PresenceBrokeredEvidence: Equatable, Sendable {
  case managed
  case invalidHandle
  case wrongType
  case accessDenied
}

/// The Presence service router's answer once every kernel edge has admitted
/// the request. Service policy after submission is intentionally outside the
/// kernel wire oracle.
public enum PresenceForwardEvidence: Equatable, Sendable {
  case submitted
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  case notEntitled
  case notFound
  case quotaExceeded
  case notMainProcess
  case unsupported
  case internalError
}

private func presenceForwardError(_ evidence: PresenceForwardEvidence) -> SyscallErrorCode? {
  switch evidence {
  case .submitted: return nil
  case .invalidArgument: return .invalidArgument
  case .invalidHandle: return .invalidHandle
  case .wrongType: return .wrongType
  case .accessDenied: return .accessDenied
  case .notEntitled: return .notEntitled
  case .notFound: return .notFound
  case .quotaExceeded: return .quotaExceeded
  case .notMainProcess: return .notMainProcess
  case .unsupported: return .unsupported
  case .internalError: return .internal
  }
}

/// The ordered evidence edges of one interactive-authority submission. The
/// admission and publication handle proofs are separate because the channel
/// forward deliberately revalidates every capability after the first fixed
/// input validation: a racing close or replacement is answered from current
/// evidence instead of stale admission evidence.
public enum PresenceSubmissionStep: Equatable, Sendable {
  case validateWireShape
  case provePresence
  case proveCompletionPort
  case proveTargetNode
  case proveBrokeredProcess
  case reproveCompletionPort
  case reprovePresence
  case reproveTargetNode
  case compareWideningRights
  case copyPickerOptions
  case validatePickerOptions
  case provePickerStartNode
  case reproveBrokeredProcess
  case copyInteractionToken
  case forwardToPresenceService
}

public enum PresenceSubmissionOutcome: Equatable, Sendable {
  case submitted
  case refused(SyscallErrorCode)
}

/// Which fixed user records the submission boundary attempted to copy after
/// capability evidence. Output buffers of Grant.list/info are not copied by
/// the submission call: they belong to the later service completion.
public enum PresenceUserCopyEdge: Equatable, Sendable {
  case none
  case interactionToken
  case pickerOptions
  case pickerOptionsThenInteractionToken
}

public struct PresenceSubmissionPlan: Equatable, Sendable {
  public var outcome: PresenceSubmissionOutcome
  public var steps: [PresenceSubmissionStep]
  public var copyEdge: PresenceUserCopyEdge

  public init(
    outcome: PresenceSubmissionOutcome, steps: [PresenceSubmissionStep],
    copyEdge: PresenceUserCopyEdge
  ) {
    self.outcome = outcome
    self.steps = steps
    self.copyEdge = copyEdge
  }
}

private let presenceWriteRight: UInt64 = 1 << 3
private let presenceInspectRight: UInt64 = 1 << 8
private let presenceGrantRight: UInt64 = 1 << 15

/// First-stage capability evidence. These values represent lookups made
/// before the boundary asks the forwarding layer to republish the request.
public struct PresenceAdmissionEvidence: Equatable, Sendable {
  public var callerIsMainProcess: Bool
  public var presence: PresenceHandleEvidence
  public var port: PresenceHandleEvidence
  public var target: PresenceHandleEvidence
  /// The completion port as the target preflight proves it again after the
  /// target. Keeping this edge independent admits a race between the two
  /// port lookups instead of pretending admission is one immutable snapshot.
  public var portAfterTarget: PresenceHandleEvidence
  public var brokered: PresenceBrokeredEvidence

  public init(
    callerIsMainProcess: Bool = true,
    presence: PresenceHandleEvidence = .granted(rights: (1 << 15) | (1 << 8)),
    port: PresenceHandleEvidence = .granted(rights: 1 << 3),
    target: PresenceHandleEvidence = .granted(rights: 0),
    portAfterTarget: PresenceHandleEvidence = .granted(rights: 1 << 3),
    brokered: PresenceBrokeredEvidence = .managed
  ) {
    self.callerIsMainProcess = callerIsMainProcess
    self.presence = presence
    self.port = port
    self.target = target
    self.portAfterTarget = portAfterTarget
    self.brokered = brokered
  }
}

/// Current evidence at forwarding time. The default is the uninterrupted
/// fast path: every capability still resolves, every fixed copy succeeds and
/// the service route accepts the request.
public struct PresencePublicationEvidence: Equatable, Sendable {
  public var port: PresenceHandleEvidence
  public var presence: PresenceHandleEvidence
  public var target: PresenceHandleEvidence
  public var pickerStart: PresenceHandleEvidence
  public var brokered: PresenceBrokeredEvidence
  public var tokenCopySucceeds: Bool
  public var pickerOptionsCopySucceeds: Bool
  public var service: PresenceForwardEvidence

  public init(
    port: PresenceHandleEvidence = .granted(rights: 1 << 3),
    presence: PresenceHandleEvidence = .granted(rights: (1 << 15) | (1 << 8)),
    target: PresenceHandleEvidence = .granted(rights: 0),
    pickerStart: PresenceHandleEvidence = .granted(rights: 0),
    brokered: PresenceBrokeredEvidence = .managed,
    tokenCopySucceeds: Bool = true,
    pickerOptionsCopySucceeds: Bool = true,
    service: PresenceForwardEvidence = .submitted
  ) {
    self.port = port
    self.presence = presence
    self.target = target
    self.pickerStart = pickerStart
    self.brokered = brokered
    self.tokenCopySucceeds = tokenCopySucceeds
    self.pickerOptionsCopySucceeds = pickerOptionsCopySucceeds
    self.service = service
  }
}

private func presencePlan(
  _ outcome: PresenceSubmissionOutcome, _ steps: [PresenceSubmissionStep],
  _ copyEdge: PresenceUserCopyEdge = .none
) -> PresenceSubmissionPlan {
  PresenceSubmissionPlan(outcome: outcome, steps: steps, copyEdge: copyEdge)
}

private func presenceHandleFailure(
  _ evidence: PresenceHandleEvidence, requiredRights: UInt64
) -> SyscallErrorCode? {
  switch evidence {
  case .invalidHandle: return .invalidHandle
  case .wrongType: return .wrongType
  case .accessDenied: return .accessDenied
  case .granted(let rights):
    return rights & requiredRights == requiredRights ? nil : .accessDenied
  }
}

private func presenceBrokeredFailure(_ evidence: PresenceBrokeredEvidence) -> SyscallErrorCode? {
  switch evidence {
  case .managed: return nil
  case .invalidHandle: return .invalidHandle
  case .wrongType: return .wrongType
  case .accessDenied: return .accessDenied
  }
}

private func presenceAdmissionFailure(
  steps: inout [PresenceSubmissionStep], evidence: PresenceAdmissionEvidence,
  requiredPresenceRights: UInt64
) -> SyscallErrorCode? {
  steps.append(.provePresence)
  guard evidence.callerIsMainProcess else { return .notMainProcess }
  if let failure = presenceHandleFailure(evidence.presence, requiredRights: requiredPresenceRights) {
    return failure
  }
  steps.append(.proveCompletionPort)
  return presenceHandleFailure(evidence.port, requiredRights: presenceWriteRight)
}

private func presencePortOnlyAdmissionFailure(
  steps: inout [PresenceSubmissionStep], evidence: PresenceAdmissionEvidence
) -> SyscallErrorCode? {
  steps.append(.proveCompletionPort)
  return presenceHandleFailure(evidence.port, requiredRights: presenceWriteRight)
}

private func presenceRepublicationFailure(
  steps: inout [PresenceSubmissionStep], evidence: PresencePublicationEvidence,
  requiredPresenceRights: UInt64?
) -> SyscallErrorCode? {
  steps.append(.reproveCompletionPort)
  if let failure = presenceHandleFailure(evidence.port, requiredRights: presenceWriteRight) {
    return failure
  }
  if let requiredPresenceRights {
    steps.append(.reprovePresence)
    return presenceHandleFailure(evidence.presence, requiredRights: requiredPresenceRights)
  }
  return nil
}

private func presenceForwardPlan(
  steps: inout [PresenceSubmissionStep], service: PresenceForwardEvidence,
  copyEdge: PresenceUserCopyEdge
) -> PresenceSubmissionPlan {
  steps.append(.forwardToPresenceService)
  if let failure = presenceForwardError(service) {
    return presencePlan(.refused(failure), steps, copyEdge)
  }
  return presencePlan(.submitted, steps, copyEdge)
}

private func malformedPresenceWire(_ steps: [PresenceSubmissionStep]) -> PresenceSubmissionPlan {
  presencePlan(.refused(.invalidArgument), steps)
}

/// Evaluate Grant.request across admission and forwarding. Fixed scalar and
/// span shape is settled first without reading user memory. The target Node
/// and brokered process are then admission evidence; because submission and
/// forwarding are separate edges, the forwarding half revalidates port,
/// Presence, target and process before comparing widening rights and copying
/// the token. A copy fault is therefore later than every capability refusal,
/// never a probe that can hide one.
public func evaluateGrantRequestSubmissionWire(
  rights: UInt64, lifetime: UInt64, forProcess: UInt64, tokenAddress: UInt64,
  userRange: Range<UInt64>, admission: PresenceAdmissionEvidence,
  publication: PresencePublicationEvidence
) -> PresenceSubmissionPlan {
  var steps: [PresenceSubmissionStep] = [.validateWireShape]
  guard assessGrantRequestWire(
    rights: rights, lifetime: lifetime, tokenAddress: tokenAddress, userRange: userRange) == .valid
  else { return malformedPresenceWire(steps) }
  if let failure = presenceAdmissionFailure(
    steps: &steps, evidence: admission, requiredPresenceRights: presenceGrantRight)
  { return presencePlan(.refused(failure), steps) }
  steps.append(.proveTargetNode)
  if let failure = presenceHandleFailure(admission.target, requiredRights: 0) {
    return presencePlan(.refused(failure), steps)
  }
  // Target preflight is a handle-plus-completion-port proof in the provider.
  // It is deliberately a second, current lookup rather than reuse of the
  // Presence preflight's port evidence.
  steps.append(.proveCompletionPort)
  if let failure = presenceHandleFailure(admission.portAfterTarget, requiredRights: presenceWriteRight) {
    return presencePlan(.refused(failure), steps)
  }
  if forProcess != 0 {
    steps.append(.proveBrokeredProcess)
    if let failure = presenceBrokeredFailure(admission.brokered) {
      return presencePlan(.refused(failure), steps)
    }
  }

  if let failure = presenceRepublicationFailure(
    steps: &steps, evidence: publication, requiredPresenceRights: presenceGrantRight)
  { return presencePlan(.refused(failure), steps) }
  steps.append(.reproveTargetNode)
  if let failure = presenceHandleFailure(publication.target, requiredRights: 0) {
    return presencePlan(.refused(failure), steps)
  }
  steps.append(.compareWideningRights)
  guard case .granted(let targetRights) = publication.target,
    rights & targetRights == targetRights
  else { return presencePlan(.refused(.invalidArgument), steps) }
  if forProcess != 0 {
    steps.append(.reproveBrokeredProcess)
    if let failure = presenceBrokeredFailure(publication.brokered) {
      return presencePlan(.refused(failure), steps)
    }
  }
  steps.append(.copyInteractionToken)
  guard publication.tokenCopySucceeds else {
    return presencePlan(.refused(.invalidArgument), steps, .interactionToken)
  }
  return presenceForwardPlan(steps: &steps, service: publication.service, copyEdge: .interactionToken)
}

/// Evaluate Picker.present. The option record is user memory, so its contents
/// cannot be validated during the register-only first phase. They are copied
/// exactly once after the admission and republication capability chain;
/// only then can the start-location and brokered-process handle words inside
/// the record be resolved.
public func evaluatePickerPresentSubmissionWire(
  mode: UInt64, optionsAddress: UInt64, tokenAddress: UInt64,
  pickerOptionsCopied: UnsafeRawBufferPointer?, userRange: Range<UInt64>,
  admission: PresenceAdmissionEvidence, publication: PresencePublicationEvidence
) -> PresenceSubmissionPlan {
  var steps: [PresenceSubmissionStep] = [.validateWireShape]
  guard assessPickerPresentWire(
    mode: mode, optionsAddress: optionsAddress, tokenAddress: tokenAddress,
    userRange: userRange) == .valid
  else { return malformedPresenceWire(steps) }
  if let failure = presenceAdmissionFailure(
    steps: &steps, evidence: admission, requiredPresenceRights: presenceGrantRight)
  { return presencePlan(.refused(failure), steps) }
  if let failure = presenceRepublicationFailure(
    steps: &steps, evidence: publication, requiredPresenceRights: presenceGrantRight)
  { return presencePlan(.refused(failure), steps) }

  steps.append(.copyPickerOptions)
  guard publication.pickerOptionsCopySucceeds else {
    return presencePlan(.refused(.invalidArgument), steps, .pickerOptions)
  }
  steps.append(.validatePickerOptions)
  guard case .valid = unsafe assessPickerOptionsContents(
    copied: pickerOptionsCopied, userRange: userRange)
  else {
    return presencePlan(.refused(.invalidArgument), steps, .pickerOptions)
  }
  guard let copiedOptions = unsafe pickerOptionsCopied, copiedOptions.count >= 96 else {
    return presencePlan(.refused(.invalidArgument), steps, .pickerOptions)
  }
  let forProcess = unsafe presenceLittleEndianWireWord(copiedOptions, 16)
  let startLocation = unsafe presenceLittleEndianWireWord(copiedOptions, 24)
  if startLocation != 0 {
    steps.append(.provePickerStartNode)
    if let failure = presenceHandleFailure(publication.pickerStart, requiredRights: 0) {
      return presencePlan(.refused(failure), steps, .pickerOptions)
    }
  }
  if forProcess != 0 {
    steps.append(.reproveBrokeredProcess)
    if let failure = presenceBrokeredFailure(publication.brokered) {
      return presencePlan(.refused(failure), steps, .pickerOptions)
    }
  }
  steps.append(.copyInteractionToken)
  guard publication.tokenCopySucceeds else {
    return presencePlan(.refused(.invalidArgument), steps, .pickerOptionsThenInteractionToken)
  }
  return presenceForwardPlan(
    steps: &steps, service: publication.service, copyEdge: .pickerOptionsThenInteractionToken)
}

/// Evaluate Authorization.request. Capability, parameter and token spans are
/// fixed wire shape; service recognition of the capability and the grammar of
/// its parameter object are not kernel evidence.
public func evaluateAuthorizationRequestSubmissionWire(
  capabilityAddress: UInt64, capabilityCount: UInt64,
  parametersAddress: UInt64, parametersCount: UInt64,
  forProcess: UInt64, tokenAddress: UInt64, userRange: Range<UInt64>,
  admission: PresenceAdmissionEvidence, publication: PresencePublicationEvidence
) -> PresenceSubmissionPlan {
  var steps: [PresenceSubmissionStep] = [.validateWireShape]
  guard assessAuthorizationRequestWire(
    capabilityAddress: capabilityAddress, capabilityCount: capabilityCount,
    parametersAddress: parametersAddress, parametersCount: parametersCount,
    tokenAddress: tokenAddress, userRange: userRange) == .valid
  else { return malformedPresenceWire(steps) }
  if let failure = presenceAdmissionFailure(
    steps: &steps, evidence: admission, requiredPresenceRights: presenceGrantRight)
  { return presencePlan(.refused(failure), steps) }
  if forProcess != 0 {
    steps.append(.proveBrokeredProcess)
    if let failure = presenceBrokeredFailure(admission.brokered) {
      return presencePlan(.refused(failure), steps)
    }
  }
  if let failure = presenceRepublicationFailure(
    steps: &steps, evidence: publication, requiredPresenceRights: presenceGrantRight)
  { return presencePlan(.refused(failure), steps) }
  if forProcess != 0 {
    steps.append(.reproveBrokeredProcess)
    if let failure = presenceBrokeredFailure(publication.brokered) {
      return presencePlan(.refused(failure), steps)
    }
  }
  steps.append(.copyInteractionToken)
  guard publication.tokenCopySucceeds else {
    return presencePlan(.refused(.invalidArgument), steps, .interactionToken)
  }
  return presenceForwardPlan(steps: &steps, service: publication.service, copyEdge: .interactionToken)
}

/// Evaluate Settings.redirect's fixed name/token shape and forwarding chain.
public func evaluateSettingsRedirectSubmissionWire(
  settingAddress: UInt64, settingCount: UInt64, tokenAddress: UInt64,
  userRange: Range<UInt64>, admission: PresenceAdmissionEvidence,
  publication: PresencePublicationEvidence
) -> PresenceSubmissionPlan {
  var steps: [PresenceSubmissionStep] = [.validateWireShape]
  guard assessSettingsRedirectWire(
    settingAddress: settingAddress, settingCount: settingCount,
    tokenAddress: tokenAddress, userRange: userRange) == .valid
  else { return malformedPresenceWire(steps) }
  if let failure = presenceAdmissionFailure(
    steps: &steps, evidence: admission, requiredPresenceRights: presenceGrantRight)
  { return presencePlan(.refused(failure), steps) }
  if let failure = presenceRepublicationFailure(
    steps: &steps, evidence: publication, requiredPresenceRights: presenceGrantRight)
  { return presencePlan(.refused(failure), steps) }
  steps.append(.copyInteractionToken)
  guard publication.tokenCopySucceeds else {
    return presencePlan(.refused(.invalidArgument), steps, .interactionToken)
  }
  return presenceForwardPlan(steps: &steps, service: publication.service, copyEdge: .interactionToken)
}

/// Grant.restore carries no fixed input record. Its only input evidence is
/// the Presence plus completion-port chain, revalidated at forwarding time.
public func evaluateGrantRestoreSubmissionWire(
  admission: PresenceAdmissionEvidence, publication: PresencePublicationEvidence
) -> PresenceSubmissionPlan {
  var steps: [PresenceSubmissionStep] = [.validateWireShape]
  if let failure = presenceAdmissionFailure(
    steps: &steps, evidence: admission, requiredPresenceRights: presenceGrantRight)
  { return presencePlan(.refused(failure), steps) }
  if let failure = presenceRepublicationFailure(
    steps: &steps, evidence: publication, requiredPresenceRights: presenceGrantRight)
  { return presencePlan(.refused(failure), steps) }
  return presenceForwardPlan(steps: &steps, service: publication.service, copyEdge: .none)
}

/// Grant.release names no Presence. The writable completion port is the only
/// capability edge, and it is still revalidated before forwarding.
public func evaluateGrantReleaseSubmissionWire(
  admission: PresenceAdmissionEvidence, publication: PresencePublicationEvidence
) -> PresenceSubmissionPlan {
  var steps: [PresenceSubmissionStep] = [.validateWireShape]
  if let failure = presencePortOnlyAdmissionFailure(steps: &steps, evidence: admission) {
    return presencePlan(.refused(failure), steps)
  }
  if let failure = presenceRepublicationFailure(
    steps: &steps, evidence: publication, requiredPresenceRights: nil)
  { return presencePlan(.refused(failure), steps) }
  return presenceForwardPlan(steps: &steps, service: publication.service, copyEdge: .none)
}

/// Grant.list shares the UInt32-width output shape with Grant.info but is
/// the one listing operation that requires Inspect on the caller's Presence.
public func evaluateGrantListSubmissionWire(
  outputAddress: UInt64, outputCount: UInt64, userRange: Range<UInt64>,
  admission: PresenceAdmissionEvidence, publication: PresencePublicationEvidence
) -> PresenceSubmissionPlan {
  var steps: [PresenceSubmissionStep] = [.validateWireShape]
  guard assessPresenceOutputWire(
    address: outputAddress, byteCount: outputCount, userRange: userRange) == .valid
  else { return malformedPresenceWire(steps) }
  if let failure = presenceAdmissionFailure(
    steps: &steps, evidence: admission, requiredPresenceRights: presenceInspectRight)
  { return presencePlan(.refused(failure), steps) }
  if let failure = presenceRepublicationFailure(
    steps: &steps, evidence: publication, requiredPresenceRights: presenceInspectRight)
  { return presencePlan(.refused(failure), steps) }
  return presenceForwardPlan(steps: &steps, service: publication.service, copyEdge: .none)
}

/// Grant.info is available to a holder of a Node from the grant and therefore
/// has no Presence capability edge at all. Its output span is still fixed
/// input shape before the completion-port evidence.
public func evaluateGrantInfoSubmissionWire(
  outputAddress: UInt64, outputCount: UInt64, userRange: Range<UInt64>,
  admission: PresenceAdmissionEvidence, publication: PresencePublicationEvidence
) -> PresenceSubmissionPlan {
  var steps: [PresenceSubmissionStep] = [.validateWireShape]
  guard assessPresenceOutputWire(
    address: outputAddress, byteCount: outputCount, userRange: userRange) == .valid
  else { return malformedPresenceWire(steps) }
  if let failure = presencePortOnlyAdmissionFailure(steps: &steps, evidence: admission) {
    return presencePlan(.refused(failure), steps)
  }
  if let failure = presenceRepublicationFailure(
    steps: &steps, evidence: publication, requiredPresenceRights: nil)
  { return presencePlan(.refused(failure), steps) }
  return presenceForwardPlan(steps: &steps, service: publication.service, copyEdge: .none)
}
