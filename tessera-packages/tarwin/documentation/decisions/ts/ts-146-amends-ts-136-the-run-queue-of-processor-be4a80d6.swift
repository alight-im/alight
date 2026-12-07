import DocKit

/// DocKit conversion of `TS-146` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-146 — Amends TS-136: the run queue of processor n in TarwinSchedKernel has identity n + 1…", path: "tarwin/decisions/ts/ts-146-amends-ts-136-the-run-queue-of-processor-be4a80d6")
enum DecisionTS146AmendsTs136TheRunQueueBE4A80D6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Amends TS-136: the run queue of processor `n` in `TarwinSchedKernel` has identity `n + 1`, which is also the processor number in its scheduler events and measures; `KernelScheduler.processorIndex(ofEventCPU:)` gives the index back.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `BootstrapCPU` parks no receiver on a run queue with identity zero (zero names no processor in a receiver token), so processor 0 could not serve a synchronous call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2483, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
