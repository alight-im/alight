import FuzzCore
import Testing
import VirtioFuzz

/// Failures the package under test is known to have; see "Open findings"
/// in the README. Everything else must hold.
private let known: Set<String> = ["transmit-header-differs-from-layout"]

@Test func seedDevicesAreJudgedOnEverySurface() {
  let engine = FuzzEngine<VirtioGuestFuzz>(seed: 1)
  #expect(engine.failures.subtracting(known).isEmpty, "\(engine.failures.sorted())")
  for edge in [
    "outcome:ring", "outcome:mmio", "outcome:pci", "outcome:block", "outcome:net",
    "outcome:checksum-position", "outcome:input-discovery", "outcome:input-decode",
    "outcome:input-events", "outcome:input-status", "outcome:stream-entropy",
    "outcome:block-configuration", "outcome:net-configuration", "ring:consume:completed",
    "ring:consume:broken", "negotiate:negotiated", "queue:true:true", "queue:false:false",
    "ready:true", "pci:invalid", "snapshot:true:0", "snapshot:false:0", "snapshot:true:2",
  ] {
    #expect(engine.knownEdges.contains(edge), "\(edge)")
  }
  #expect(engine.knownEdges.contains { $0.hasPrefix("pci:found") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("discovery:found") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("block:read:true") })
  #expect(engine.knownEdges.contains { $0.hasPrefix("net:true:true") })
}

@Test func hostileDevicesNeverMoveADriverOffItsOwnBuffers() {
  var engine = FuzzEngine<VirtioGuestFuzz>(seed: 0x7669_7274)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 6_000)
  let failures = engine.failures.subtracting(known)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !VirtioGuestFuzz.evaluate(input).failures.subtracting(known).isEmpty {
    Issue.record(
      "counterexample \(fuzzHex(input)) -> \(VirtioGuestFuzz.evaluate(input).failures.sorted())")
  }
  #expect(engine.corpusEntryCount > seeded)
  withKnownIssue("open findings in drivers/virtio") {
    #expect(engine.failures.isDisjoint(with: known))
  }
}
