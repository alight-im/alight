import DocKit

/// DocKit conversion of `MM-243` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-243 — A backing operation's lifecycle inside TarwinMMVirt is split into \"offered\" and…", path: "tarwin/decisions/mm/mm-243-a-backing-operation-s-lifecycle-inside-tarwinmmvirt-is-59f7f0ec")
enum DecisionMM243ABackingOperationSLifecycleInside59F7F0EC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A backing operation's lifecycle inside TarwinMMVirt is split into "offered" and "started". `finishRevocation` (or `begin` when no revocation is needed) returns the backing step as an offer; the caller marks it started only when the storage operation is genuinely in flight. Cancellation before start withdraws the operation entirely and cancels its handoff transfer; cancellation after start lets the operation finish its backing handoff but never publishes. `finishBacking` refuses a transaction never marked started.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.5 does not define the race between teardown-driven cancellation and a backing operation that has been handed to the caller but not yet begun. Without the distinction, either cancellation would strand an operation that was never startable, or it would have to pretend an unstarted copy/decompression owed a completion. The offer/start handshake is the exact serialized boundary. Tests: `VirtFaultDirectorTests.testCancelBeforeBackingStartWithdrawsTheOperationCleanly` and `testCanceledFaultCompletesBackingHandoffButNeverPublishes`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3009, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
