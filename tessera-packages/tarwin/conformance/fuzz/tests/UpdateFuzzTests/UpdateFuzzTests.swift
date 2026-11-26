import FuzzCore
import Testing
import UpdateFuzz

@Test func soundTrainsInstallAndEachMalformedOneIsRefused() {
  let engine = FuzzEngine<UpdateFuzz>(seed: 1)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  let reached = engine.knownEdges
  for outcome in [
    "outcome:manifest:accepted", "outcome:manifest:refused", "outcome:delta:accepted",
    "outcome:delta:refused", "outcome:writer:accepted", "outcome:writer:refused",
    "outcome:install:installed", "outcome:install:refused", "outcome:download:complete",
    "outcome:download:stopped", "outcome:download:no-staging", "outcome:volume:mounted",
    "outcome:volume:refused", "outcome:crash:interrupted", "outcome:crash:undisturbed",
    "outcome:journal:done", "outcome:http:done",
  ] {
    #expect(reached.contains(outcome), "seeds do not reach \(outcome)")
  }
  // Each rule of the manifest and of the delta is refused for its own
  // reason, each update path is chosen, each artifact is tampered with in
  // an installation and in a download, and an installation is interrupted
  // before and after its snapshot is published.
  var prefixes = [
    "manifest:refused:length", "manifest:refused:header", "manifest:refused:flags",
    "manifest:refused:reserved", "manifest:refused:slot", "manifest:refused:train", "manifest:refused:window",
    "manifest:refused:previous", "manifest:refused:inconsistent", "manifest:path:0",
    "manifest:path:1", "manifest:path:2", "delta:refused:header", "delta:refused:extent",
    "delta:refused:head", "delta:refused:size", "delta:refused:head-hash",
    "writer:refused:extent", "writer:refused:head", "writer:refused:roots",
    "writer:refused:size", "writer:finished:true", "writer:finished:false", "install:path:0",
    "install:path:1", "install:path:2", "install:refused:verifiedfalse",
    "install:refused:verifiedtrue", "download:lie", "download:stall",
    "download:refused:manifestSignature", "download:refused:stagingTooSmall",
    "download:refused:trainNotNewer", "download:refused:corrupt",
    "download:refused:baseNotHeld", "download:refused:systemImageInUse",
    "download:refused:truncated", "download:refused:transportFault", "volume:begin:append",
    "volume:begin:present", "volume:begin:unavailable", "volume:refused:anchors2",
    "esp:served:false:false", "esp:served:true:true", "esp:written:false:false",
    "esp:written:true:true", "esp:refused", "crash:installed",
    "crash:refused", "crash:volume:false:set:1:1", "crash:volume:true:set:0:0",
    "crash:volume:true:set:2:0", "crash:volume:true:set:2:2",
    "journal:record:true", "journal:record:false", "journal:staged:true", "journal:loaded",
    "journal:none", "journal:tombstoned", "journal:cut:", "journal:restart", "journal:faulted",
    "journal:discarded", "journal:slot-skipped",
    "http:read:delivered", "http:read:sound", "http:read:failed", "http:read:ended",
  ]
  for tamper in 0...15 { prefixes.append("install:refused:tamper\(tamper):") }
  for tamper in [1, 2, 3, 4, 5, 6, 13, 14, 15] { prefixes.append("download:tamper\(tamper):false") }
  for prefix in prefixes {
    #expect(reached.contains { $0.hasPrefix(prefix) }, "seeds do not reach \(prefix)")
  }
}

@Test func noMutatedTrainDownloadOrInterruptedInstallationGetsPastTheUpdateChecks() {
  var engine = FuzzEngine<UpdateFuzz>(seed: 0x7570_6474)
  let seeded = engine.corpusEntryCount
  _ = engine.run(iterations: 6_000)
  #expect(engine.failures.isEmpty, "\(engine.failures.sorted())")
  for input in engine.counterexampleInputs {
    Issue.record("counterexample \(fuzzHex(input))")
  }
  #expect(engine.corpusEntryCount > seeded)
}
