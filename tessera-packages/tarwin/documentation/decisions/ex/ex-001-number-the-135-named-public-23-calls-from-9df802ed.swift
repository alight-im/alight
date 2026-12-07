import DocKit

/// DocKit conversion of `EX-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-001 — Number the 135 named public §23 calls from 1 in ASCII lexical order; zero is invalid.", path: "tarwin/decisions/ex/ex-001-number-the-135-named-public-23-calls-from-9df802ed")
enum DecisionEX001NumberThe135NamedPublic239DF802ED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Number the 135 named public §23 calls from 1 in ASCII lexical order; zero is invalid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The introductory count disagrees with the named list. Preamble aliases are not extra calls.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 308, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
