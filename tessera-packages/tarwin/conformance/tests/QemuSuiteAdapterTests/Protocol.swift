import Foundation
import Testing

@testable import QemuSuiteAdapter

private func transcript(
  collection: UUID,
  arch: String = "x64",
  build: String = "train",
  planHash: String,
  definitionsHash: String,
  machineProcessors: Int = 4, startedProcessors: Int = 4,
  frames: [(String, String, Data)],
  completion: String = "complete"
) -> Data {
  var data = Data(
    (qemuSuiteProtocolHeader + "\n"
      + "collection\t" + collection.uuidString + "\n"
      + "arch\t" + arch + "\n"
      + "build\t" + build + "\n"
      + "plan-sha256\t" + planHash + "\n"
      + "definitions-sha256\t" + definitionsHash + "\n"
      + "machine-processors\t" + String(machineProcessors) + "\n"
      + "started-processors\t" + String(startedProcessors) + "\n"
      + "begin\ttarwin-qemu-suite\n").utf8)
  for (key, result, capture) in frames {
    data.append(Data(("case-begin\t" + key + "\t" + result + "\t" + String(capture.count) + "\n").utf8))
    data.append(capture)
    data.append(Data(("\n" + "case-end\t" + key + "\n").utf8))
  }
  data.append(Data(("end\ttarwin-qemu-suite\t" + completion + "\n").utf8))
  return data
}

private func hash(_ text: String) -> String {
  sha256Hex(Data(text.utf8))
}

@Test func qemuSuitePlanAcceptsOnlyUniqueTarwinTrialRows() {
  #expect(parseQemuSuitePlan("ipc.channel\ttarwin\t1\nlimits.cpus\ttarwin\t1\n") == [
    "ipc.channel", "limits.cpus",
  ])
  #expect(parseQemuSuitePlan("ipc.channel\ttarwin\t2\n") == nil)
  #expect(parseQemuSuitePlan("ipc.channel\tlinux\t1\n") == nil)
  #expect(parseQemuSuitePlan("ipc.channel\ttarwin\t1\nipc.channel\ttarwin\t1\n") == nil)
  #expect(parseQemuSuitePlan("../ipc\ttarwin\t1\n") == nil)
  #expect(parseQemuSuitePlan("") == nil)
}

@Test func definitionsCollectionRequiresExactSealedHeaderSpelling() {
  let id = UUID()
  #expect(
    qemuSuiteDefinitionsCollection(
      "tarwin-conformance-definitions\tv8\t26.11.1\t" + id.uuidString + "\ncase\tx\n") == id)
  for stale in ["v4", "v7"] {
    #expect(
      qemuSuiteDefinitionsCollection(
        "tarwin-conformance-definitions\t" + stale + "\t26.11.1\t" + id.uuidString + "\n") == nil)
  }
  #expect(
    qemuSuiteDefinitionsCollection(
      "tarwin-conformance-definitions\tv8\t26.11.1\t" + id.uuidString.lowercased() + "\n") == nil)
}

@Test func transcriptParserBindsLengthFramedBinaryCapturesExactly() throws {
  let id = UUID()
  let planText = "ipc.channel\ttarwin\t1\nipc.port\ttarwin\t1\n"
  let definitionsText = "tarwin-conformance-definitions\tv8\t26.11.1\t" + id.uuidString + "\n"
  let binary = Data([0, 1, 10, 0xff, 0])
  let bytes = transcript(
    collection: id, planHash: hash(planText), definitionsHash: hash(definitionsText),
    frames: [
      ("ipc.channel", "pass", binary),
      ("ipc.port", "fail", Data("raw failure evidence\n".utf8)),
    ])
  let parsed = try #require(parseQemuSuiteTranscript(bytes))
  #expect(parsed.collection == id)
  #expect(parsed.cases.count == 2)
  #expect(parsed.cases[0].capture == binary)
  #expect(parsed.cases[1].result == .fail)
  #expect(
    validatedQemuSuiteTranscript(
      parsed, arch: "x64", build: "train", collection: id,
      planKeys: ["ipc.channel", "ipc.port"], planSHA256: hash(planText),
      definitionsSHA256: hash(definitionsText), processors: 4))
}

@Test func transcriptParserRejectsNoiseTruncationWrongOrderAndReplayedInputs() throws {
  let id = UUID()
  let planText = "ipc.channel\ttarwin\t1\nipc.port\ttarwin\t1\n"
  let definitionsText = "tarwin-conformance-definitions\tv8\t26.11.1\t" + id.uuidString + "\n"
  let valid = transcript(
    collection: id, planHash: hash(planText), definitionsHash: hash(definitionsText),
    frames: [
      ("ipc.channel", "pass", Data("one".utf8)),
      ("ipc.port", "pass", Data("two".utf8)),
    ])
  let parsed = try #require(parseQemuSuiteTranscript(valid))
  #expect(parseQemuSuiteTranscript(Data(valid.dropLast())) == nil)
  #expect(parseQemuSuiteTranscript(valid + Data("noise".utf8)) == nil)
  #expect(
    !validatedQemuSuiteTranscript(
      parsed, arch: "aarch64", build: "train", collection: id,
      planKeys: ["ipc.channel", "ipc.port"], planSHA256: hash(planText),
      definitionsSHA256: hash(definitionsText), processors: 4))
  #expect(
    !validatedQemuSuiteTranscript(
      parsed, arch: "x64", build: "other", collection: id,
      planKeys: ["ipc.channel", "ipc.port"], planSHA256: hash(planText),
      definitionsSHA256: hash(definitionsText), processors: 4))
  #expect(
    !validatedQemuSuiteTranscript(
      parsed, arch: "x64", build: "train", collection: UUID(),
      planKeys: ["ipc.channel", "ipc.port"], planSHA256: hash(planText),
      definitionsSHA256: hash(definitionsText), processors: 4))
  #expect(
    !validatedQemuSuiteTranscript(
      parsed, arch: "x64", build: "train", collection: id,
      planKeys: ["ipc.port", "ipc.channel"], planSHA256: hash(planText),
      definitionsSHA256: hash(definitionsText), processors: 4))
  #expect(
    !validatedQemuSuiteTranscript(
      parsed, arch: "x64", build: "train", collection: id,
      planKeys: ["ipc.channel", "ipc.port"], planSHA256: hash(planText),
      definitionsSHA256: hash(definitionsText), processors: 3))
  #expect(
    parseQemuSuiteTranscript(
      transcript(
        collection: id, planHash: hash(planText), definitionsHash: hash(definitionsText),
        machineProcessors: 0, frames: [("ipc.channel", "pass", Data("one".utf8))])) == nil)
  #expect(
    parseQemuSuiteTranscript(
      transcript(
        collection: id, planHash: hash(planText), definitionsHash: hash(definitionsText),
        startedProcessors: 0, frames: [("ipc.channel", "pass", Data("one".utf8))])) == nil)
  #expect(
    parseQemuSuiteTranscript(
      transcript(
        collection: id, planHash: hash(planText), definitionsHash: hash(definitionsText),
        machineProcessors: 2, startedProcessors: 3,
        frames: [("ipc.channel", "pass", Data("one".utf8))])) == nil)

  var noise = Data("noise before the header\n".utf8)
  noise.append(valid)
  #expect(parseQemuSuiteTranscript(noise) == nil)

  let wrongLength = transcript(
    collection: id, planHash: hash(planText), definitionsHash: hash(definitionsText),
    frames: [("ipc.channel", "pass", Data("abc".utf8))])
  var corrupted = wrongLength
  corrupted[corrupted.firstIndex(of: 0x61)!] = 0x62
  #expect(parseQemuSuiteTranscript(corrupted) == nil)
}

@Test func machineDescriptionAndPlanCrossCheckPlannedConditionals() throws {
  let machineText = "tarwin-qemu-machine\tv1\nnested\tno\nconfidential\tno\nbackend\tvmx\nend\ttarwin-qemu-machine\n"
  let machine = try #require(parseQemuSuiteMachineDescription(machineText, arch: "x64"))
  #expect(machine == QemuSuiteFeatureConfiguration(nested: false, confidential: false, backend: "vmx"))
  let keys = [
    "ipc.channel", "hv.reject-nested", "hv.reject-confidential", "hv.vmx-ept",
  ]
  #expect(qemuSuitePlanMatchesMachine(planKeys: keys, machine: machine))
  #expect(
    !qemuSuitePlanMatchesMachine(
      planKeys: keys,
      machine: QemuSuiteFeatureConfiguration(nested: true, confidential: false, backend: "vmx")))
  #expect(
    !qemuSuitePlanMatchesMachine(
      planKeys: keys,
      machine: QemuSuiteFeatureConfiguration(nested: false, confidential: false, backend: "svm")))
  #expect(parseQemuSuiteMachineDescription(machineText, arch: "aarch64") == nil)
  #expect(
    parseQemuSuiteMachineDescription(
      "tarwin-qemu-machine\tv1\nnested\tno\nconfidential\tno\nend\ttarwin-qemu-machine\n",
      arch: "aarch64")
      == QemuSuiteFeatureConfiguration(nested: false, confidential: false, backend: nil))
  #expect(parseQemuSuiteMachineDescription(machineText.replacingOccurrences(of: "backend\tvmx", with: "backend\tkvm"), arch: "x64") == nil)
}

@Test func rv64CPUSelectionTracksTheRatifiedQEMUExtensionSpelling() {
  #expect(
    qemuSuiteRV64CPU(
      versionOutput: "QEMU emulator version 6.2.0", override: nil) == "max,x-h=true")
  #expect(
    qemuSuiteRV64CPU(
      versionOutput: "QEMU emulator version 8.1.0", override: nil) == "max,h=true")
  #expect(
    qemuSuiteRV64CPU(
      versionOutput: "unrecognized", override: nil) == nil)
  #expect(
    qemuSuiteRV64CPU(
      versionOutput: "QEMU emulator version 8.1.0", override: "max,h=true,zicbom=on")
      == "max,h=true,zicbom=on")
  #expect(qemuSuiteRV64CPU(versionOutput: "", override: "rv64 h=true") == nil)
}

@Test func firmwarePreambleIsSkippedOnlyWhereFirmwareOwnsTheSerialPortFirst() throws {
  let id = UUID()
  let planText = "ipc.channel\ttarwin\t1\n"
  let definitionsText = "tarwin-conformance-definitions\tv8\t26.11.1\t" + id.uuidString + "\n"
  let body = transcript(
    collection: id, arch: "rv64", planHash: hash(planText), definitionsHash: hash(definitionsText),
    frames: [("ipc.channel", "pass", Data("one".utf8))])
  var booted = Data("\r\nfirmware banner\r\nboot hart 0\r\n".utf8)
  booted.append(body)

  // Only an architecture whose firmware prints first may have a preamble,
  // and what follows it is the same transcript as without one.
  #expect(qemuSuiteFirmwareOwnsSerialFirst(arch: "rv64"))
  #expect(!qemuSuiteFirmwareOwnsSerialFirst(arch: "aarch64"))
  #expect(!qemuSuiteFirmwareOwnsSerialFirst(arch: "x64"))
  #expect(parseQemuSuiteTranscript(booted) == nil)
  let parsed = try #require(parseQemuSuiteTranscript(booted, firmwarePreamble: true))
  #expect(parsed == parseQemuSuiteTranscript(body))
  #expect(
    validatedQemuSuiteTranscript(
      parsed, arch: "rv64", build: "train", collection: id, planKeys: ["ipc.channel"],
      planSHA256: hash(planText), definitionsSHA256: hash(definitionsText), processors: 4))

  // The preamble is bounded, must be whole lines, and never excuses output
  // after the header.
  var flooded = Data(repeating: 0x2e, count: qemuSuiteMaximumFirmwarePreambleBytes + 1)
  flooded.append(0x0a)
  flooded.append(body)
  #expect(parseQemuSuiteTranscript(flooded, firmwarePreamble: true) == nil)
  var joined = Data("banner without a line end ".utf8)
  joined.append(body)
  #expect(parseQemuSuiteTranscript(joined, firmwarePreamble: true) == nil)
  #expect(parseQemuSuiteTranscript(body + Data("trailing\n".utf8), firmwarePreamble: true) == nil)
}
