import DocKit

/// DocKit conversion of `EX-154` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-154 — The wait-on-address priority-inheritance boundary passes an already sampled 32-bit word…", path: "tarwin/decisions/ex/ex-154-the-wait-on-address-priority-inheritance-boundary-passes-a7386e99")
enum DecisionEX154TheWaitOnAddressPriorityInheritanceA7386E99 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The wait-on-address priority-inheritance boundary passes an already sampled 32-bit word value into live-owner resolution, never the user-memory accessor. `Sync.wait32` resolves the owner bits of its equality-checked expected word; requeue alone samples the target word lazily at the locked queue decision and resolves that single sample.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.2 ties donation to the owner thread identifier in the wait word. Passing the accessor into owner resolution permits a second user-memory read before the queue lock's equality check, so a concurrent user write can make PI silently disappear or describe a word other than the one that admitted the waiter. Encoding the one-sample rule in the provider interface removes that race class rather than relying on each integrator to avoid it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 944, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
