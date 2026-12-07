import DocKit

/// DocKit conversion of `AA-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-002 — aarch64 dispatch uses a bounded noncopyable trap-frame view that permits mutation of…", path: "tarwin/decisions/aa/aa-002-aarch64-dispatch-uses-a-bounded-noncopyable-trap-frame-7edbbf21")
enum DecisionAA002Aarch64DispatchUsesABoundedNoncopyable7EDBBF21 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 dispatch uses a bounded noncopyable trap-frame view that permits mutation of x0...x3 alone as call results. Exception syndromes preserve the architected raw EC/IL/ISS/ISS2 encoding and decode named fields without collapsing future exception classes into a fallback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 11.4 and 18.4 require exact interrupted-register delivery and fault dispatch but do not define the in-kernel frame or syndrome API. Restricting writable result registers prevents accidental reconstruction of unrelated user state, while preserving unknown architected encodings keeps diagnostics and future CPU behavior lossless.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1180, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
