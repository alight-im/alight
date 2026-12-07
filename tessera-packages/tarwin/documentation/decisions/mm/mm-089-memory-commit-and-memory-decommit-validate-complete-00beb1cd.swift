import DocKit

/// DocKit conversion of `MM-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-089 — Memory.commit and Memory.decommit validate complete mapping coverage, NoCommit…", path: "tarwin/decisions/mm/mm-089-memory-commit-and-memory-decommit-validate-complete-00beb1cd")
enum DecisionMM089MemoryCommitAndMemoryDecommitValidate00BEB1CD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.commit` and `Memory.decommit` validate complete mapping coverage, NoCommit restrictions and backing-page seals before changing any covered object. A sealed page reports AccessDenied; a later resource failure can still leave earlier backing changes in place.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Preflight prevents an already-known hole or denial from silently changing earlier mappings, while the existing backing operations cannot guarantee rollback after a resource failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 809, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
