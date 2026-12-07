import DocKit

/// DocKit conversion of `IM-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-027 — The boot processor's run queue is a global of the composition module, initialized on…", path: "tarwin/decisions/im/im-027-the-boot-processor-s-run-queue-is-a-3c318f30")
enum DecisionIM027TheBootProcessorSRunQueue3C318F30 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The boot processor's run queue is a global of the composition module, initialized on first use at the start of the scheduler stage; the stage's other state is carved from the memory stage's metadata.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The queue is about 20 KiB and a kernel stack is 24 KiB (32 on aarch64) with 80 % usable (§8.3). Initializing it through a pointer builds the value in the caller's frame and copies it out, which the link-time stack-depth check refuses; a global's initializer fills the global in place.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        `pointer.initialize(to:)` into carved storage (rejected: a 20 KiB frame).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2270, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
