import DocKit

/// DocKit conversion of `PN-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-038 — A composition fills the panic record's tails from tarwin-trace's own rings in its…", path: "tarwin/decisions/pn/pn-038-a-composition-fills-the-panic-record-s-tails-37846afe")
enum DecisionPN038ACompositionFillsThePanicRecord37846AFE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A composition fills the panic record's tails from `tarwin-trace`'s own rings in its decision OB-047's format: the log tail is the kernel log ring's tail followed by one more log record, category `panic`, level `fault`, stamped with the panic's time, whose payload is the PN-002 encoding of the cause; the trace tail is the per-CPU trace rings' tail. The cause record is composed beside the ring, never written into it, and is composed in `writeRecord`, after the other CPUs have stopped. In `publish`, before the stop request, the composition only reports the cause to the kernel log as a section 35 diagnostic report (code, program counter, address), which the ring may lose. When a tail is as long as its ring, the composition leaves out its oldest log record or oldest trace row. `tests/LivePanicProbe` does all of this on real rings and checks both tails after the reset; `tests/HostedPanic`, which keeps no rings, has the cause record as its whole log tail.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §28.4 gives the record a tail of the kernel log and of the trace rings; §30.1 has the cause published before the CPUs are stopped. A ring that is full, or that the failing CPU was in the middle of writing, takes no further record, so the one entry a reader of the record cannot do without is not left to the ring, and it reads back with the tail's own entry reader rather than a second format. Composing it costs a whole log record's copy, which nothing needs until the record is written; every instruction ahead of the stop request is one the other CPUs keep running through. A CPU stopped inside a write to a full ring has already begun overwriting the ring's oldest slot without publishing it, and the ring's tail still presents that slot as its oldest: seen on the live probe as a trace row newer than the rows after it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2802, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
