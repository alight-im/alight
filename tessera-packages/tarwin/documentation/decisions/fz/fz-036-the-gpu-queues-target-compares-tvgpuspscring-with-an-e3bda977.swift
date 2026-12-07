import DocKit

/// DocKit conversion of `FZ-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-036 — The gpu-queues target compares TvGpuSpscRing with an independent serialized model of…", path: "tarwin/decisions/fz/fz-036-the-gpu-queues-target-compares-tvgpuspscring-with-an-e3bda977")
enum DecisionFZ036TheGpuQueuesTargetComparesTvgpuspscringE3BDA977 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `gpu-queues` target compares `TvGpuSpscRing` with an independent serialized model of one producer endpoint, one consumer endpoint, monotonic positions and slot bytes. Scripts mix valid operations with caller-memory malformation, direct position rewrites (including regressions, peer movement, impossible capacity windows and arbitrary values) and direct payload rewrites. The oracle reproduces endpoint-private exact-position and peer-high-water state rather than inferring legitimacy from the current shared bytes; corruption must latch per endpoint. Payload bytes themselves are not ordering evidence, so a rewritten but otherwise validly published slot copies as its current bytes and leaves payload validation to the higher wire contract.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 22.5 and 22.8 make shared-memory bytes transport only and section 34.1's GPU row requires the user-mode queue transport under fault injection. A crash-only harness would miss the central defect: accepting a rewritten position as ordering evidence. Modeling both endpoint-private views matters because one peer may legitimately batch positions while the other must reject regression or external rewrite; the target covers valid, full, empty, malformed, corrupted-payload and latched-violation classes (`GpuQueueFuzzTests`; `tarwin-fuzz --target gpu-queues`, in `--benchmark`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2759, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
