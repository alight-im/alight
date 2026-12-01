import Testing

@testable import TarwinProbe

private let runtimeShape = ProbeMapShape(kind: .arrayMap, capacity: 1, elementSize: 1)
private func runtimeMap(_ index: UInt64) -> ProbeMapShape? {
  index == 0 ? runtimeShape : nil
}
private func runtimeVerify(_ module: UInt64, _ hook: UInt64) -> UInt64 { 9 }
private func runtimePublish(_ hook: UInt64, _ image: UInt64) -> Bool { true }
private func runtimeUnpin(_ image: UInt64) {}

private func attachedProbe(_ hook: ProbeHook, cost: UInt64 = 10) -> ProbeAttachment {
  var attachment = ProbeAttachment()
  let request = ProbeAttachmentRequest(
    module: 1, hookToken: 2, hook: hook, declaredHook: hook,
    worstCaseCost: cost, mapCount: 1, cpus: 1, byteQuota: 1)
  let attached = attachment.attach(
    true, request, runtimeMap, runtimeMap, runtimeVerify, runtimePublish, runtimeUnpin)
  #expect(attached)
  return attachment
}

private func verdictName(_ result: ProbeHitResult) -> String {
  switch result {
  case .inactive: return "inactive"
  case .wrongHook: return "wrongHook"
  case .invalidVerdict: return "invalidVerdict"
  case .budgetExceeded: return "budgetExceeded"
  case .completed(.none): return "none"
  case .completed(.pass): return "pass"
  case .completed(.drop): return "drop"
  case .completed(.redirect): return "redirect"
  case .completed(.mark): return "mark"
  }
}

private func meteredHit(
  _ attachment: ProbeAttachment, _ hook: ProbeHook, _ token: UInt64,
  _ before: UInt64, _ after: UInt64, _ verdict: ProbeVerdict, entries: inout Int
) -> ProbeHitResult {
  var first = true
  return runProbe(
    attachment, hook, token,
    {
      let value = first ? before : after
      first = false
      return value
    },
    {
      entries += 1
      return verdict
    })
}

@Test
func hookHitRunsOnlyMatchingAttachmentAndAcceptsOnlyItsVerdictDomain() {
  var attachment = attachedProbe(.packet)
  var entries = 0
  #expect(verdictName(meteredHit(attachment, .endpoint, 2, 0, 1, .pass, entries: &entries)) == "wrongHook")
  #expect(verdictName(meteredHit(attachment, .packet, 3, 0, 1, .pass, entries: &entries)) == "wrongHook")
  #expect(entries == 0)
  #expect(verdictName(meteredHit(attachment, .packet, 2, 10, 20, .drop, entries: &entries)) == "drop")
  #expect(verdictName(meteredHit(attachment, .packet, 2, 10, 20, .none, entries: &entries)) == "invalidVerdict")
  #expect(verdictName(meteredHit(attachment, .packet, 2, 10, 21, .pass, entries: &entries)) == "budgetExceeded")
  #expect(verdictName(meteredHit(attachment, .packet, 2, 20, 10, .pass, entries: &entries)) == "budgetExceeded")
  #expect(entries == 4)
  let detached = attachment.detach({ _, _ in true }, runtimeUnpin)
  #expect(detached)
  #expect(verdictName(meteredHit(attachment, .packet, 2, 0, 0, .pass, entries: &entries)) == "inactive")
}

@Test
func observingHookHasNoVerdict() {
  let attachment = attachedProbe(.audit)
  var entries = 0
  #expect(verdictName(meteredHit(attachment, .audit, 2, 0, 7, .none, entries: &entries)) == "none")
  #expect(verdictName(meteredHit(attachment, .audit, 2, 0, 7, .pass, entries: &entries)) == "invalidVerdict")
  #expect(entries == 2)
}
