import DocKit

/// DocKit conversion of `MM-234` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-234 — File read-ahead context is optional input to the kernel memory space's fault entry, not…", path: "tarwin/decisions/mm/mm-234-file-read-ahead-context-is-optional-input-to-a28d4be1")
enum DecisionMM234FileReadAheadContextIsOptionalA28D4BE1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        File read-ahead context is optional input to the kernel memory space's fault entry, not state the memory manager guesses. `KernelMemorySpace.pageFault` forwards the trap layer's `FileReadAheadContext` unchanged into the composition; absent context means no speculative file read-ahead. The composition remains the only owner of access-pattern tracking and sizing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 13.5 sizes file read-ahead by access pattern and QoS but does not say where QoS enters the native kernel composition. The faulting thread's QoS is call/scheduler state, while the memory composition owns file access state; an optional boundary argument keeps that ownership split exact and leaves non-file faults with no policy input. `TranslationTests` now exercises the native fault entry with a context present, and the file-object tests cover the sizing behavior itself.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2905, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
