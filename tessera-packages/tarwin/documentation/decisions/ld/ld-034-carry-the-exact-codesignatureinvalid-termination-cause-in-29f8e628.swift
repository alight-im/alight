import DocKit

/// DocKit conversion of `LD-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-034 — Carry the exact CodeSignatureInvalid termination cause in the first failed native…", path: "tarwin/decisions/ld/ld-034-carry-the-exact-codesignatureinvalid-termination-cause-in-29f8e628")
enum DecisionLD034CarryTheExactCodesignatureinvalidTerminationCause29F8E628 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Carry the exact `CodeSignatureInvalid` termination cause in the first failed native code-page verification result. Permanent image invalidation is still reported once, and every later page attempt is only `alreadyInvalid` with no additional termination event.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.3 requires the owning process to be terminated with `CodeSignatureInvalid` when an executable page fails its build-identifier proof. A boolean invalidation result lets a pager forget the mandated cause; carrying it in the result makes the exact termination evidence explicit while process delivery remains the caller's kernel responsibility.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1011, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
