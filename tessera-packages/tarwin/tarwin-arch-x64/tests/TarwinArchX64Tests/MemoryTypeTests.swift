import KCore
import TarwinArchX64
import Testing

/// The architectural reset PAT image. Its entry 6 is UC-, which is why the
/// kernel cannot use that index for write-combining memory before publication.
private let x64ResetPAT: UInt64 = 0x0007_0406_0007_0406

private struct PageAttributeRecordingMachine: X64PageAttributeRegisters {
  enum Event: Equatable {
    case read(UInt32)
    case write(UInt32, UInt64)
  }

  var value: UInt64
  var writeSticks = true
  private(set) var events: [Event] = []

  mutating func readMSR(_ number: UInt32) -> UInt64 {
    events.append(.read(number))
    return value
  }

  mutating func writeMSR(_ number: UInt32, _ newValue: UInt64) {
    events.append(.write(number, newValue))
    if writeSticks { value = newValue }
  }
}

private struct PageAttributeCountingMachine: X64PageAttributeRegisters {
  var value: UInt64
  private(set) var reads = 0
  private(set) var writes = 0

  mutating func readMSR(_ number: UInt32) -> UInt64 {
    reads += 1
    return value
  }

  mutating func writeMSR(_ number: UInt32, _ newValue: UInt64) {
    writes += 1
    value = newValue
  }
}

@Test func tarwinPATSuppliesEveryCachePolicyWhileTheResetImageCannotSupplyWriteCombining() {
  let policies: [MemoryCachePolicy] = [.writeBack, .writeCombining, .uncached, .device]
  #expect(policies.allSatisfy { x64PageAttributeImage(x64CachePat, supplies: $0) })

  // The architectural reset table is correct for ordinary WB/UC memory, but
  // entry 6 is UC-. A write-combining leaf encoded through that index would
  // silently produce the wrong memory type, which is the gap publication closes.
  #expect(x64PageAttributeImage(x64ResetPAT, supplies: .writeBack))
  #expect(x64PageAttributeImage(x64ResetPAT, supplies: .uncached))
  #expect(!x64PageAttributeImage(x64ResetPAT, supplies: .writeCombining))

  // Publication is a minimal architectural correction: every reset entry is
  // preserved except entry 6, where UC- becomes WC. Entry 5 in particular
  // remains WT; Tarwin does not appropriate an unrelated firmware-visible
  // index merely because its own leaf encoders do not use it.
  for rawIndex in 0..<8 {
    let index = UInt8(rawIndex)
    let resetEntry = x64PageAttributeEntry(x64ResetPAT, index: index)
    let publishedEntry = x64PageAttributeEntry(x64CachePat, index: index)
    if index == 6 {
      #expect(resetEntry == .uncacheableMinus)
      #expect(publishedEntry == .writeCombining)
    } else {
      #expect(publishedEntry == resetEntry)
    }
  }
}

@Test func pageAttributeDecodingRejectsReservedEntriesAndIndexes() {
  #expect(x64PageAttributeEntry(x64CachePat, index: 8) == nil)

  // Memory-type encoding 2 is reserved even when placed in the write-back
  // entry's slot; it must not be interpreted as a cache-policy answer.
  let reserved = (x64CachePat & ~UInt64(0xff)) | 2
  #expect(x64PageAttributeEntry(reserved, index: 0) == nil)
  #expect(!x64PageAttributeImage(reserved, supplies: .writeBack))

  // Changing entry 6 back to UC- removes the write-combining result without
  // disturbing the independent write-back and uncacheable entries.
  let withoutWC = (x64CachePat & ~(UInt64(0xff) << 48)) | (UInt64(7) << 48)
  #expect(!x64PageAttributeImage(withoutWC, supplies: .writeCombining))
  #expect(x64PageAttributeImage(withoutWC, supplies: .writeBack))
  #expect(x64PageAttributeImage(withoutWC, supplies: .device))
}

@Test func pageAttributePublicationWritesTheWholeImageOnceAndProvesItByReadback() {
  var machine = PageAttributeRecordingMachine(value: x64ResetPAT)
  let outcome = x64PublishPageAttributeTable(
    evidence: X64PageAttributeEvidence(cpuid1EDX: UInt64(1) << 16),
    registers: &machine)

  #expect(outcome == .installed)
  #expect(machine.events == [
    .read(X64PageAttributeMSR.pat),
    .write(X64PageAttributeMSR.pat, x64CachePat),
    .read(X64PageAttributeMSR.pat),
  ])
  #expect(x64PageAttributeImage(machine.value, supplies: .writeCombining))
}

@Test func exactPageAttributePublicationIsIdempotentAndDoesNotRewriteTheMSR() {
  var machine = PageAttributeRecordingMachine(value: x64CachePat)
  let outcome = x64PublishPageAttributeTable(
    evidence: X64PageAttributeEvidence(cpuid1EDX: UInt64(1) << 16),
    registers: &machine)

  #expect(outcome == .alreadyExact)
  #expect(outcome.exact)
  #expect(machine.events == [.read(X64PageAttributeMSR.pat)])
}

@Test func pageAttributePublicationRefusesMissingEvidenceBeforeTouchingTheMachine() {
  var machine = PageAttributeRecordingMachine(value: x64ResetPAT)
  let outcome = x64PublishPageAttributeTable(
    evidence: X64PageAttributeEvidence(cpuid1EDX: 0),
    registers: &machine)

  #expect(outcome == .missingEvidence)
  #expect(!outcome.exact)
  #expect(machine.events.isEmpty)
  #expect(machine.value == x64ResetPAT)
}

@Test func pageAttributeReadbackMismatchIsFailureEvidenceRatherThanInstallation() {
  var machine = PageAttributeRecordingMachine(value: x64ResetPAT, writeSticks: false)
  let outcome = x64PublishPageAttributeTable(
    evidence: X64PageAttributeEvidence(cpuid1EDX: UInt64(1) << 16),
    registers: &machine)

  guard case .readbackMismatch(let observed) = outcome else {
    Issue.record("PAT publication did not report its readback mismatch")
    return
  }
  #expect(observed == x64ResetPAT)
  #expect(!outcome.exact)
  #expect(machine.events == [
    .read(X64PageAttributeMSR.pat),
    .write(X64PageAttributeMSR.pat, x64CachePat),
    .read(X64PageAttributeMSR.pat),
  ])
}

@Test func pageAttributePublicationRunsAtScale() {
  let evidence = X64PageAttributeEvidence(cpuid1EDX: UInt64(1) << 16)
  var machine = PageAttributeCountingMachine(value: x64ResetPAT)
  var installed = 0
  let clock = ContinuousClock()
  let elapsed = clock.measure {
    for _ in 0..<100_000 {
      machine.value = x64ResetPAT
      if x64PublishPageAttributeTable(evidence: evidence, registers: &machine) == .installed {
        installed += 1
      }
    }
  }
  #expect(installed == 100_000)
  #expect(machine.writes == 100_000)
  print("x64 PAT publication: 100000 exact installations in \(elapsed)")
}
