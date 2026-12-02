import Testing

@testable import TarwinProbe

private let runtimeShape = ProbeMapShape(kind: .arrayMap, capacity: 1, elementSize: 1)
private func runtimeMap(_ index: UInt64) -> ProbeMapShape? {
  index == 0 ? runtimeShape : nil
}
private func runtimeObject(_ index: UInt64) -> ProbeMapObject? {
  index == 0 ? ProbeMapObject(object: 3, shape: runtimeShape) : nil
}
private func runtimePinMap(_ object: UInt64) -> UInt64 { object == 3 ? 4 : 0 }
private func runtimeUnpinMap(_ token: UInt64) {}
private func runtimeVerify(_ module: UInt64, _ hook: UInt64) -> UInt64 { 9 }
private func runtimePublish(_ hook: UInt64, _ image: UInt64) -> Bool { true }
private func runtimeUnpin(_ image: UInt64) {}

private func attachedProbe(_ hook: ProbeHook, cost: UInt64 = 10) -> ProbeAttachment {
  var attachment = ProbeAttachment()
  let request = ProbeAttachmentRequest(
    module: 1, hookToken: 2, hook: hook, declaredHook: hook,
    worstCaseCost: cost, mapCount: 1, cpus: 1, byteQuota: 1)
  let attached = attachment.attach(
    true, request, runtimeMap, runtimeObject, runtimePinMap, runtimeUnpinMap, runtimeVerify,
    runtimePublish, runtimeUnpin)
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
  _ attachment: borrowing ProbeAttachment, _ hook: ProbeHook, _ token: UInt64,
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
  let detached = attachment.detach({ _, _ in true }, runtimeUnpin, runtimeUnpinMap)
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

@Test
func packetRedirectVerdictRequiresAResolvedEndpointObject() {
  let attachment = attachedProbe(.packet)
  var queries: [UInt64] = []
  func hit(_ hook: ProbeHook, _ verdict: ProbeVerdict) -> ProbeHitResult {
    var meterValue: UInt64 = 0
    return runProbe(
      attachment, hook, 2,
      {
        meterValue += 1
        return meterValue
      },
      { verdict },
      redirectEndpointValid: { endpoint in
        queries.append(endpoint)
        return endpoint == 7
      })
  }

  #expect(verdictName(hit(.packet, .redirect(7))) == "redirect")
  #expect(verdictName(hit(.packet, .redirect(8))) == "invalidVerdict")
  #expect(verdictName(hit(.packet, .redirect(0))) == "invalidVerdict")
  #expect(verdictName(hit(.packet, .pass)) == "pass")
  #expect(verdictName(hit(.endpoint, .redirect(7))) == "wrongHook")
  #expect(queries == [7, 8])
}
