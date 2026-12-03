import FuzzCore
import Testing
import UsbFuzz

/// Failures the packages under test are known to have; see "Open findings"
/// in the README. Everything else must hold.
private let knownDescriptors: Set<String> = []
private let knownStorage: Set<String> = []
private let knownBlocks: Set<String> = []

private func expectEdges<T: FuzzTarget>(_ engine: FuzzEngine<T>, _ edges: [String]) {
  for edge in edges { #expect(engine.knownEdges.contains(edge), "\(edge)") }
}

private func report<T: FuzzTarget>(_ engine: FuzzEngine<T>, _ target: T.Type, known: Set<String>) {
  let failures = engine.failures.subtracting(known)
  #expect(failures.isEmpty, "\(failures.sorted())")
  for input in engine.counterexampleInputs.prefix(3)
  where !T.evaluate(input).failures.subtracting(known).isEmpty {
    Issue.record("counterexample \(fuzzHex(input)) -> \(T.evaluate(input).failures.sorted())")
  }
}

@Test func seedDescriptorsAreReadAsTheSpecificationReadsThem() {
  let engine = FuzzEngine<UsbDescriptorFuzz>(seed: 1)
  report(engine, UsbDescriptorFuzz.self, known: knownDescriptors)
  expectEdges(engine, [
    "device:sound:full", "device:sound:low", "device:sound:high", "device:sound:superSpeed",
    "device:malformed:no-configuration", "device:malformed:packet-zero",
    "configuration:sound:low", "configuration:sound:full", "configuration:sound:high",
    "configuration:sound:superSpeed", "configuration:malformed:companion-missing",
    "configuration:malformed:endpoint-shared", "configuration:malformed:header",
    "configuration:malformed:lengths", "configuration:malformed:endpoint-count",
    "storage:certain", "storage:found", "network:certain", "network:networkControl:idle:true",
    "network:ethernetControl:idle:true", "address:sound", "address:refused",
  ])
}

@Test func tamperedDescriptorsNeverYieldAnInterfaceTheBytesDoNotHold() {
  var engine = FuzzEngine<UsbDescriptorFuzz>(seed: 0x7573_6264)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 12_000)
  report(engine, UsbDescriptorFuzz.self, known: knownDescriptors)
  #expect(engine.corpusEntryCount > seeded)
}

@Test func seedDisksAttachAndLyingOnesAreCaught() {
  let engine = FuzzEngine<UsbStorageFuzz>(seed: 1)
  report(engine, UsbStorageFuzz.self, known: knownStorage)
  expectEdges(engine, [
    "outcome:attached", "outcome:refused", "read:done:wire:true", "write:done:wire:true",
    "flush:done:wire:true", "discard:done:wire:true", "read:bounds:wire:false",
    "write:readOnly:wire:false", "capacity:wide", "reset-recovery", "data-stalled-on-failure",
    "read:detached:wire:false", "lie:statusTag", "lie:stall", "lie:long",
  ])
}

@Test func aLyingDiskNeverGetsUnsentBytesToAClient() {
  var engine = FuzzEngine<UsbStorageFuzz>(seed: 0x7573_6273)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 4_000)
  report(engine, UsbStorageFuzz.self, known: knownStorage)
  #expect(engine.corpusEntryCount > seeded)
}

@Test func seedBlocksAreSplitAndBuiltAsTheFormatSays() {
  let engine = FuzzEngine<UsbNetBlocksFuzz>(seed: 1)
  report(engine, UsbNetBlocksFuzz.self, known: knownBlocks)
  expectEdges(engine, [
    "block:sound:1", "block:sound:3", "block:sound:4", "block:sound:0",
    "block:malformed:table-loop", "block:malformed:frame-outside-block",
    "block:malformed:block-length", "block:malformed:table-unterminated", "built:3", "built:4",
    "append:false", "parameters:refused", "built:empty",
  ])
}

@Test func tamperedBlocksNeverDeliverBytesOutsideTheBlock() {
  var engine = FuzzEngine<UsbNetBlocksFuzz>(seed: 0x6e63_6d30)
  let seeded = engine.corpusEntryCount
  engine.run(iterations: 12_000)
  report(engine, UsbNetBlocksFuzz.self, known: knownBlocks)
  #expect(engine.corpusEntryCount > seeded)
}
