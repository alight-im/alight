import DocKit

/// DocKit conversion of `SE-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-014 — User executable mapping admission is the conjunction of the protected page role/W^X…", path: "tarwin/decisions/se/se-014-user-executable-mapping-admission-is-the-conjunction-of-57c2a7b8")
enum DecisionSE014UserExecutableMappingAdmissionIsThe57C2A7B8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        User executable mapping admission is the conjunction of the protected page role/W^X invariant and explicit producer authority: the authenticated kernel loader for signed-image code or the compile-service role for a sealed code object. The hypervisor never produces host-executable mappings, because guest memory is never executable by the host.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.4 names the only executable-memory producers but not the portable decision boundary. Keeping provenance separate from page role prevents a correctly typed code page from becoming executable without loader or compile-service evidence, while preserving the specification's guest-memory exclusion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 512, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
