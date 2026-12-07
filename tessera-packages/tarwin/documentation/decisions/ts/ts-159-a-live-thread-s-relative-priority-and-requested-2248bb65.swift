import DocKit

/// DocKit conversion of `TS-159` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-159 — A live thread's relative priority and requested slice change closes its current EEVDF…", path: "tarwin/decisions/ts/ts-159-a-live-thread-s-relative-priority-and-requested-2248bb65")
enum DecisionTS159ALiveThreadSRelativePriority2248BB65 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A live thread's relative priority and requested slice change closes its current EEVDF request at the exact virtual-service position consumed under the old weight, carries the fractional remainder in the fixed lcm(1...32) denominator, and opens a fresh request under the new weight and slice. The mutation applies to runnable, sleeping and suspended threads; migration carries the same fixed-scale fraction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 gives every thread a relative priority and requested slice but does not specify transition semantics when either changes mid-request. Reinterpreting past service under the new weight would rewrite history, while deferring both values would leave the live thread misweighted. Closing the request is the only transition that preserves exact service already given and makes both policy values effective without fractional rounding drift.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2936, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
