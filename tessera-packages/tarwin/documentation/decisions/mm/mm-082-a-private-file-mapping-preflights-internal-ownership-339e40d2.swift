import DocKit

/// DocKit conversion of `MM-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-082 — A Private file mapping preflights internal ownership capacity for both its temporary file object and clone.", path: "tarwin/decisions/mm/mm-082-a-private-file-mapping-preflights-internal-ownership-339e40d2")
enum DecisionMM082APrivateFileMappingPreflightsInternal339E40D2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A Private file mapping preflights internal ownership capacity for both its temporary file object and clone. If the temporary object's destruction fails, both remain retryable and the file backing is released only after the clone and original object have both been destroyed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Both objects can refer to the same retained pager identity during failed publication. Releasing it after destroying only one would leave the other with a dangling backing; reserving two records prevents cleanup failure from losing either object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 802, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
