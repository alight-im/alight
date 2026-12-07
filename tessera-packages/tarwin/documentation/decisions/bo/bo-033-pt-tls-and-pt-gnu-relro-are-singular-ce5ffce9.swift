import DocKit

/// DocKit conversion of `BO-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-033 — PT_TLS and PT_GNU_RELRO are singular in the Tessera native-image profile and are…", path: "tarwin/decisions/bo/bo-033-pt-tls-and-pt-gnu-relro-are-singular-ce5ffce9")
enum DecisionBO033PtTlsAndPtGnuRelroCE5FFCE9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PT_TLS and PT_GNU_RELRO are singular in the Tessera native-image profile and are validated during ELF inspection. PT_TLS must be a nonzero contiguous template inside one PT_LOAD segment, with its file initializer at the same displacement; PT_GNU_RELRO may be empty, but a nonempty extent must be exactly covered by ordered PT_LOAD memory and its file-backed prefix must correspond to loaded file bytes. Both headers use ELF alignment congruence when aligned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.2 names both headers but does not define malformed duplicates or the relation between their extents and load segments. A TLS template is one object copied as a unit and RELRO denotes memory whose bytes are already loaded before relocation sealing; singular contiguous/coverage validation is therefore the smallest fail-closed interpretation, keeps validation linear in header count, and prevents later consumers from choosing among contradictory templates or sealing bytes that were never part of the image.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 307, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
