import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate

// Host inspection of the small canonical diagnostic artifacts recovery
// exports. The renderers here are deliberately evidence-first: validation of
// the whole artifact comes before interpretation, every line carries the
// artifact's raw numeric fields, and semantic decoding is additive rather than
// a replacement for those fields. Invalid evidence produces no partial report.

// Invariant: the caller passes a buffer whose count has been checked by the format validator before these indexed reads.
private func byte(_ bytes: UnsafeRawBufferPointer, _ index: Int) -> UInt8 {
  unsafe bytes[index]
}

// Invariant: the eight-byte range is inside an artifact already validated for size.
private func word64(_ bytes: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    value |= UInt64(unsafe bytes[offset + index]) << (UInt64(index) * 8)
  }
  return value
}

private func hexadecimal(_ value: UInt64, width: Int = 0) -> String {
  var digits = String(value, radix: 16)
  if digits.count < width {
    digits = String(repeating: "0", count: width - digits.count) + digits
  }
  return "0x" + digits
}

private func hexadecimalBytes(
  _ bytes: UnsafeRawBufferPointer, _ range: Range<Int>
) -> String {
  var rendered = ""
  rendered.reserveCapacity(range.count * 2)
  for index in range {
    let value = unsafe bytes[index]  // Invariant: the range is inside the validated artifact.
    rendered.append(contentsOf: hexadecimal(UInt64(value), width: 2).dropFirst(2))
  }
  return rendered
}

private func yesNo(_ value: Bool) -> String { value ? "true" : "false" }

private func bootSlotName(_ value: UInt64) -> String {
  // The boot information block's slot field (TarwinPanic.BootSlot, with its
  // recovery value), not the two normal slots of tarboot's selection state.
  guard value <= UInt64(UInt8.max), let slot = TarwinPanic.BootSlot(rawValue: UInt8(value)) else {
    return "unknown"
  }
  switch slot {
  case .a: return "A"
  case .b: return "B"
  case .recovery: return "recovery"
  }
}

private func imageKindName(_ value: UInt64) -> String {
  guard value <= UInt64(UInt8.max), let kind = KernelImageKind(rawValue: UInt8(value)) else {
    return "unknown"
  }
  switch kind {
  case .release: return "release"
  case .debug: return "debug"
  }
}

private func frameKindName(_ value: UInt64) -> String {
  guard value <= UInt64(UInt8.max), let kind = RecoveryFrameKind(rawValue: UInt8(value)) else {
    return "unknown"
  }
  switch kind {
  case .status: return "status"
  case .recover: return "recover"
  case .erase: return "erase"
  case .continueErase: return "continue-erase"
  case .export: return "export"
  case .restart: return "restart"
  case .trainData: return "train-data"
  case .trainUnavailable: return "train-unavailable"
  case .artifactVerdict: return "artifact-verdict"
  case .statusAnswer: return "status-answer"
  case .recoverAnswer: return "recover-answer"
  case .eraseAnswer: return "erase-answer"
  case .exportAnswer: return "export-answer"
  case .restartAnswer: return "restart-answer"
  case .rejected: return "rejected"
  case .trainRead: return "train-read"
  case .artifactBegin: return "artifact-begin"
  case .artifactData: return "artifact-data"
  case .artifactEnd: return "artifact-end"
  case .artifactAbandon: return "artifact-abandon"
  }
}

private func rejectionName(_ value: UInt64) -> String {
  guard value <= UInt64(UInt8.max), let rejection = RecoveryRejection(rawValue: UInt8(value)) else {
    return "unknown"
  }
  switch rejection {
  case .malformed: return "malformed"
  case .tooLong: return "too-long"
  case .checksum: return "checksum"
  case .unknownKind: return "unknown-kind"
  case .unexpected: return "unexpected"
  }
}

private func trainArtifactName(_ value: UInt64) -> String {
  guard value <= UInt64(UInt8.max), let artifact = TrainArtifact(rawValue: UInt8(value)) else {
    return "unknown"
  }
  switch artifact {
  case .manifest: return "manifest"
  case .signature: return "manifest-signature"
  case .bootSet: return "boot-set"
  case .delta: return "system-delta"
  case .bootSetSignature: return "boot-set-signature"
  }
}

private func eraseStepName(_ value: UInt64) -> String {
  guard value <= UInt64(UInt8.max), let step = EraseStep(rawValue: UInt8(value)) else {
    return "unknown"
  }
  switch step {
  case .destroyKeys: return "destroy-keys"
  case .removeCredential: return "remove-credential"
  case .discardUserData: return "discard-user-data"
  case .finished: return "finished"
  }
}

private func sessionRefusalName(_ value: UInt64) -> String {
  switch value {
  case 1: return "not-a-system-slot"
  case 2: return "signature-invalid"
  case 3: return "below-rollback-version"
  case 4: return "wrong-target"
  case 5: return "slot-damaged"
  case 6: return "credential-not-confirmed"
  case 7: return "busy"
  default: return "unknown"
  }
}

private func credentialVerdictName(_ value: UInt64) -> String {
  switch value {
  case 0: return "confirmed"
  case 1: return "rejected"
  case 2: return "locked-out"
  case 3: return "not-enrolled"
  default: return "unknown"
  }
}

private func slotRecoveryName(_ value: UInt64) -> String {
  switch value {
  case 0: return "repaired"
  case 1: return "restored"
  case 2: return "unrecovered"
  default: return "unknown"
  }
}

private func artifactName(_ artifact: DiagnosticArtifact) -> String {
  switch artifact {
  case .panicRecord: return "panic-record"
  case .kernelDump: return "kernel-dump"
  case .measurementLog: return "measurement-log"
  case .slotState: return "slot-state"
  case .recoveryLog: return "recovery-log"
  }
}

private func artifactSetName(_ bits: UInt64) -> String {
  guard bits != 0 else { return "none" }
  var names: [String] = []
  var raw: UInt8 = 0
  while let artifact = DiagnosticArtifact(rawValue: raw) {
    if bits & (UInt64(1) << artifact.rawValue) != 0 { names.append(artifactName(artifact)) }
    raw += 1
  }
  let knownMask = UInt64((1 << raw) - 1)
  if bits & ~knownMask != 0 { names.append("unknown") }
  return names.joined(separator: "+")
}

private func auditKindName(_ kind: RecoveryAuditKind) -> String {
  switch kind {
  case .boot: return "boot"
  case .status: return "status"
  case .recover: return "recover"
  case .erase: return "erase"
  case .export: return "export"
  case .restart: return "restart"
  case .rejected: return "rejected"
  }
}

private func auditOutcomeName(_ outcome: RecoveryAuditOutcome) -> String {
  switch outcome {
  case .started: return "started"
  case .answered: return "answered"
  case .refused: return "refused"
  case .interrupted: return "interrupted"
  case .failed: return "failed"
  case .finished: return "finished"
  }
}

private func auditSemanticFields(_ entry: RecoveryLogEntry) -> String {
  switch (entry.kind, entry.outcome) {
  case (.boot, .started):
    return " boot-slot=\(bootSlotName(entry.subject)) image=\(imageKindName(entry.detail))"

  case (.status, .started), (.recover, .started), (.erase, .started), (.export, .started),
    (.restart, .started):
    return " request=\(frameKindName(entry.subject)) payload-bytes=\(entry.detail)"

  case (.recover, .finished):
    let a = entry.detail & 0xff
    let b = (entry.detail >> 8) & 0xff
    let rebuilt = (entry.detail >> 16) & 1 != 0
    return " next-slot=\(entry.subject == 0xff ? "recovery" : bootSlotName(entry.subject))"
      + " slot-a=\(slotRecoveryName(a)) slot-b=\(slotRecoveryName(b))"
      + " slot-state-rebuilt=\(yesNo(rebuilt))"
  case (.recover, .interrupted):
    let slot = entry.subject & 0xff
    let artifact = (entry.subject >> 8) & 0xff
    return " interrupted-slot=\(bootSlotName(slot)) artifact=\(trainArtifactName(artifact))"
      + " offset=\(hexadecimal(entry.detail))"
  case (.recover, .refused):
    return " refusal=\(sessionRefusalName(entry.detail))"

  case (.erase, .finished):
    return entry.subject == 0 ? " erased=true" : ""
  case (.erase, .refused) where entry.subject == 1:
    return " credential-verdict=\(credentialVerdictName(entry.detail))"
  case (.erase, .refused) where entry.subject == 2:
    return " refusal=\(sessionRefusalName(entry.detail))"
  case (.erase, .interrupted) where entry.subject == 3:
    return " stopped-at=\(eraseStepName(entry.detail))"

  case (.export, .finished), (.export, .failed):
    let exported = entry.subject & 0xff
    let absent = (entry.subject >> 8) & 0xff
    let withheld = entry.detail & 0xff
    let failed = (entry.detail >> 8) & 0xff
    return " exported=\(artifactSetName(exported)) absent=\(artifactSetName(absent))"
      + " withheld=\(artifactSetName(withheld)) failed=\(artifactSetName(failed))"

  case (.restart, .refused), (.restart, .answered):
    return " restart-refused=\(yesNo(entry.subject != 0))"

  case (.rejected, .refused):
    return " rejection=\(rejectionName(entry.subject))"

  default:
    return ""
  }
}

/// Render a complete recovery-log artifact as canonical line-oriented
/// evidence. Nil unless `validateRecoveryLogArtifact` accepts the whole byte
/// string; no partial diagnosis is emitted for damaged evidence.
///
/// The first line states the revision and sequence window. Every following
/// line is one retained entry in chronological order and always includes the
/// raw kind, outcome, sequence, subject and detail values. Recognised packed
/// fields are then decoded after them, so an operator can distinguish the
/// artifact's facts from this renderer's interpretation.
///
/// Validation plus rendering is linear in the retained entries: the canonical
/// validator walks the artifact once and rendering walks the entries once.
// Invariant: every artifact index is within a buffer whose full extent the validator has already accepted.
public func renderRecoveryLogArtifact(_ artifact: UnsafeRawBufferPointer) -> String? {
  guard let count = recoveryLogArtifactEntryCount(artifact) else { return nil }
  let first = unsafe word64(artifact, 16)
  let next = unsafe word64(artifact, 24)
  var rendered = "recovery-log revision=1 entries=\(count) first-sequence=\(first)"
    + " next-sequence=\(next) dropped=\(first)\n"
  // The exact worst size is entry-dependent. Reserving the fixed part avoids
  // quadratic growth while semantic fields append only a small constant more.
  rendered.reserveCapacity(128 + Int(count) * 160)
  for index in 0..<count {
    guard let entry = unsafe readRecoveryLogArtifactEntry(artifact, index: index) else { return nil }
    rendered += "entry sequence=\(entry.sequence) kind=\(auditKindName(entry.kind))"
      + " outcome=\(auditOutcomeName(entry.outcome)) subject=\(hexadecimal(entry.subject))"
      + " detail=\(hexadecimal(entry.detail))"
      + auditSemanticFields(entry) + "\n"
  }
  return rendered
}

/// Render a revision-1 or revision-2 slot-state artifact as canonical
/// line-oriented evidence. Nil when `readSlotStateArtifact` refuses it. The
/// renderer preserves the difference between a false watchdog-reset
/// indication and an unknown one; unknown is never rendered as false.
// Invariant: the validated artifact's fixed size bounds every indexed read.
public func renderSlotStateArtifact(_ artifact: UnsafeRawBufferPointer) -> String? {
  guard let report = unsafe readSlotStateArtifact(artifact) else { return nil }
  let revision = unsafe byte(artifact, 4)
  let flags = unsafe byte(artifact, 5)
  var rendered = "slot-state revision=\(revision)"
    + " protected-state=\(report.slots == nil ? "absent" : "present")"
    + " slot-a-boot-set=\(report.versionA == nil ? "not-verified" : "verified")"
    + " slot-b-boot-set=\(report.versionB == nil ? "not-verified" : "verified")"
    + " watchdog-indication=\((revision == 2 && flags & 8 != 0) ? "known" : "unknown")\n"
  if let slots = report.slots {
    rendered += "active-slot=\(bootSlotName(UInt64(slots.active)))"
      + " recovery-requested=\(yesNo(slots.recoveryRequested))"
      + " developer-mode=\(yesNo(slots.developerMode))\n"
    for (name, state, version) in [
      ("A", slots.a, report.versionA),
      ("B", slots.b, report.versionB),
    ] {
      rendered += "slot \(name) tries=\(state.tries) confirmed=\(yesNo(state.confirmed))"
        + " boot-set-security-version="
        + (version.map { String($0) } ?? "absent") + "\n"
    }
  }
  rendered += "security-floor=\(report.securityFloor)\n"
  rendered += "watchdog-reset="
    + (report.watchdogReset.map(yesNo) ?? "unknown") + "\n"
  return rendered
}

private struct MeasurementEvent {
  let index: Int
  let event: EventLogFormat.Entry
}

/// Validate a TCG crypto-agile measurement log as one complete artifact:
/// the specification header must be canonical and events must walk exactly
/// to the end with no trailing bytes. This validates structure and digest
/// placement, not whether the measurements match a particular boot set or
/// live TPM register.
// Invariant: walking uses the format owner's bounds-checked event parser.
public func validateMeasurementLogArtifact(_ log: UnsafeRawBufferPointer) -> Bool {
  guard let format = unsafe EventLogFormat(log) else { return false }
  var position = format.firstEvent
  while position < log.count {
    guard let event = unsafe format.event(log, at: position) else { return false }
    position = event.payload.upperBound
  }
  return position == log.count
}

private func measurementEvents(
  _ log: UnsafeRawBufferPointer
) -> (format: EventLogFormat, events: [MeasurementEvent])? {
  guard let format = unsafe EventLogFormat(log) else { return nil }
  var events: [MeasurementEvent] = []
  var position = format.firstEvent
  while position < log.count {
    guard let event = unsafe format.event(log, at: position) else { return nil }
    events.append(MeasurementEvent(index: events.count, event: event))
    position = event.payload.upperBound
  }
  guard position == log.count else { return nil }
  return (format, events)
}

private func printablePayloadText(
  _ log: UnsafeRawBufferPointer, payload: Range<Int>
) -> String? {
  var text = ""
  text.reserveCapacity(payload.count)
  for index in payload {
    let value = unsafe log[index]  // Invariant: the event parser proved this payload range inside the log.
    guard (0x20...0x7e).contains(value) else { return nil }
    if value == 0x5c || value == 0x22 {
      text.append(Character("\\"))
    }
    text.append(Character(Unicode.Scalar(value)))
  }
  return text
}

/// Render a complete TCG measurement log as canonical line-oriented
/// evidence. Every event carries its raw PCR, event type, SHA-256 digest and
/// exact payload bytes. A payload consisting entirely of printable ASCII is
/// additionally shown as escaped text; binary payloads remain hexadecimal
/// evidence and are never guessed.
///
/// Nil when the log is not structurally complete. The artifact is walked once
/// to validate and count events and once to render them.
// Invariant: digest and payload indexes come from the format owner's validated event ranges.
public func renderMeasurementLogArtifact(_ log: UnsafeRawBufferPointer) -> String? {
  guard let parsed = unsafe measurementEvents(log) else { return nil }
  var rendered = "measurement-log format=crypto-agile entries=\(parsed.events.count)"
    + " first-event-offset=\(parsed.format.firstEvent)\n"
  rendered.reserveCapacity(128 + parsed.events.count * 160)
  for item in parsed.events {
    let event = item.event
    let digest = unsafe hexadecimalBytes(log, event.sha256..<(event.sha256 + 32))
    let payload = unsafe hexadecimalBytes(log, event.payload)
    rendered += "event index=\(item.index) pcr=\(event.pcr) type=\(hexadecimal(UInt64(event.type), width: 8))"
      + " sha256=\(digest) payload-bytes=\(event.payload.count) payload=\(payload)"
    if let text = unsafe printablePayloadText(log, payload: event.payload) {
      rendered += " payload-text=\"\(text)\""
    }
    rendered += "\n"
  }
  return rendered
}
