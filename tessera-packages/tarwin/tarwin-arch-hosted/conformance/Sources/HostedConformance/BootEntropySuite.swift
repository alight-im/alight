import TarwinArchHostedBoot
import TarwinArchHostedMachine
import TarwinBoot

// Supplemental hosted boot-security evidence: the production tarwin-boot
// entropy transfer running through the hosted machine's entropy instruction.
// This is not an acceptance-catalog key because section 34.1 has no boot
// entropy row; the key's `hosted.` prefix keeps the evidence out of target
// acceptance while still exercising the kernel composition rather than a
// model of it.

private func bootEntropyWords(_ info: BootInfo) -> [UInt64] {
  [
    info.entropy0, info.entropy1, info.entropy2, info.entropy3,
    info.entropy4, info.entropy5, info.entropy6, info.entropy7,
  ]
}

private func bootEntropyVerdict(_ holds: Bool) -> String {
  holds ? "completed-passed" : "completed-failed"
}

/// The boot information block is seeded only on a machine CPU, exactly eight
/// instruction words are enough for the seed, and a bounded partial refill
/// never publishes half of one.
private func hostedBootEntropySequence(_ context: HostedCaseContext) -> (
  offCPURefused: Bool, seeded: Bool, partialRefused: Bool, wordCountExact: Bool
) {
  let machine = context.machine
  var info = emptyBootInfo()
  // A caller misuse is isolated from the source health used by the real
  // seed transfer. Drawing off a CPU is a composition failure, not evidence
  // that the machine's conditioner itself is broken.
  var misuseHealth = HostedEntropyHealth()
  var health = HostedEntropyHealth()

  let offCPURefused = !transferHostedMachineBootEntropy(
    into: &info, machine: machine, health: &misuseHealth, draws: 8)
    && bootEntropyWords(info).allSatisfy { $0 == 0 }
    && machine.entropyWordCount == 0

  var filled = false
  var entered = false
  if let result = context.onCPU(0, {
    transferHostedMachineBootEntropy(into: &info, machine: machine, health: &health, draws: 8)
  }) {
    entered = true
    filled = result
  }
  let seededWords = bootEntropyWords(info)
  let seeded = entered && filled && !health.failed
    && seededWords.contains { $0 != 0 }
    && machine.entropyWordCount == 8

  // A conditioner with one ready word and no elapsed refill time cannot
  // complete eight words inside an eight-draw budget. The production fill
  // must erase the partial words and leave the boot block's published seed
  // untouched.
  let limitedInstalled = machine.installEntropySource(
    HostedEntropySource(capacityWords: 1, refillTicksPerWord: 1_000_000))
  var limitedHealth = HostedEntropyHealth()
  var partialAccepted = false
  if limitedInstalled {
    _ = context.onCPU(0, {
      partialAccepted = transferHostedMachineBootEntropy(
        into: &info, machine: machine, health: &limitedHealth, draws: 8)
    })
  }
  let partialRefused = limitedInstalled && !partialAccepted
    && bootEntropyWords(info) == seededWords
  let wordCountExact = machine.entropyWordCount == 9
  return (offCPURefused, seeded, partialRefused, wordCountExact)
}

func makeHostedBootEntropyCase() -> HostedCase {
  HostedCase(
    key: "hosted.security.boot-entropy", suite: HostedSuiteName.security,
    title: "boot seed transfer through the hosted entropy instruction"
  ) { context in
    let result = hostedBootEntropySequence(context)
    let rows = [
      "boot-entropy\toff-cpu-refused\t" + bootEntropyVerdict(result.offCPURefused),
      "boot-entropy\tmachine-instruction-seed\t" + bootEntropyVerdict(result.seeded),
      "boot-entropy\tpartial-fill-refused\t" + bootEntropyVerdict(result.partialRefused),
      "boot-entropy\tbounded-draw-accounting\t" + bootEntropyVerdict(result.wordCountExact),
    ]
    let holds = result.offCPURefused && result.seeded && result.partialRefused
      && result.wordCountExact
    let row = "security-behavior\tboot-entropy-transfer\t" + bootEntropyVerdict(holds)
    return holds
      ? .passed(
        "the production boot entropy transfer seeded exactly through the hosted instruction",
        rows: rows + [row])
      : .failed("the hosted boot entropy transfer violated its seed boundary", rows: rows + [row])
  }
}
