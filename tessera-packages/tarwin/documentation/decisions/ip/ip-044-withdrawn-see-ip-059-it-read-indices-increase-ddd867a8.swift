import DocKit

/// DocKit conversion of `IP-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-044 — Withdrawn; see IP-059.", path: "tarwin/decisions/ip/ip-044-withdrawn-see-ip-059-it-read-indices-increase-ddd867a8")
enum DecisionIP044WithdrawnSeeIp059ItReadDDD867A8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Withdrawn; see IP-059. (It read "indices increase without wrapping" as an end of the ring at index `UInt32.max`, with a terminal exhausted state. TW-033 corrected Appendix A.4: indices wrap and a ring has no limit.)
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Kept so that references to the identifier still resolve.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1530, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
