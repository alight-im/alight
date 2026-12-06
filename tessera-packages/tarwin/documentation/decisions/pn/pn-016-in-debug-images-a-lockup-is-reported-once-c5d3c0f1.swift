import DocKit

/// DocKit conversion of `PN-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "PN-016 — In debug images a lockup is reported once per stall (with the same cause a release…", path: "tarwin/decisions/pn/pn-016-in-debug-images-a-lockup-is-reported-once-c5d3c0f1")
enum DecisionPN016InDebugImagesALockupIsC5D3C0F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        In debug images a lockup is reported once per stall (with the same cause a release image would panic with) and the kernel keeps running.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.2: "Both panic in release images." Debug images run under debuggers and heavy instrumentation where long stalls are expected; resetting them would destroy the session being debugged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2780, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
