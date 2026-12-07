import DocKit

/// DocKit conversion of `AH-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-052 — The CPU's entropy instruction on the hosted machine (HardwareEntropy.swift).…", path: "tarwin/decisions/ah/ah-052-the-cpu-s-entropy-instruction-on-the-hosted-c47e54c3")
enum DecisionAH052TheCpuSEntropyInstructionOnC47E54C3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The CPU's entropy instruction on the hosted machine (`HardwareEntropy.swift`). `hardwareRandomSeedWord(into:)` is one attempt on the calling CPU: it stores one word drawn from the host's entropy, or fails leaving the word unchanged, and never waits or retries. `installEntropySource` says what the processors have: a conditioner holding a number of words that makes one more per so many counter ticks (so a loop runs it dry, counted in `entropyUnderflowCount`), or no instruction at all; `failEntropySource` takes the source out for the rest of the machine's life. A machine never told has a source that does not run dry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 lists FEAT_RNG, RDSEED and Zkr as entropy sources, and the hardware ports expose each as a single attempt that reports the architecture's transient failure, leaving retry and fallback to the composition. Kernel code that seeds from it can only have its retry bound and its fallback to another source tested on the host if the hosted instruction can fail in the same two ways, transiently and for good. The refill is on the machine counter so a manual-counter test is deterministic.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2060, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
