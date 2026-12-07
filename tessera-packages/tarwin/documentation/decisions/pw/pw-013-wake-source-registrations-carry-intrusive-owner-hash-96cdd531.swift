import DocKit

/// DocKit conversion of `PW-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-013 — Wake-source registrations carry intrusive owner hash-bucket links in addition to the live-registration list.", path: "tarwin/decisions/pw/pw-013-wake-source-registrations-carry-intrusive-owner-hash-96cdd531")
enum DecisionPW013WakeSourceRegistrationsCarryIntrusiveOwner96CDD531 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wake-source registrations carry intrusive owner hash-bucket links in addition to the live-registration list. Process teardown follows the victim owner's bucket chain; arming and audit still follow live registrations, while interrupt/pattern activation remains generationed direct-index.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 requires wake sources and process attribution but not teardown indexing. The owner bucket is the narrow fixed-storage inverse index that prevents one process exit from scanning every unrelated wake registration, while retaining direct activation in interrupt context.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1107, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
