import DocKit

/// DocKit conversion of `EX-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-034 — TRFS directory enumeration is snapshot-scoped and returns live entries in…", path: "tarwin/decisions/ex/ex-034-trfs-directory-enumeration-is-snapshot-scoped-and-returns-6eeeb58b")
enum DecisionEX034TrfsDirectoryEnumerationIsSnapshotScoped6EEEB58B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS directory enumeration is snapshot-scoped and returns live entries in backward-chain newest-first order as a format artifact, not a namespace ordering contract. A whiteout suppresses every older entry with the same byte-exact name; integrity or I/O failure makes enumeration damaged, never an empty directory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS.md requires rights-checked enumeration but does not define result ordering. The chain already defines newest-first traversal; distinguishing damage from emptiness follows the rule that corruption is not absence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 716, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
