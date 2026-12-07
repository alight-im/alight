import DocKit

/// DocKit conversion of `GP-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-023 — Paravirtual queue notification is an explicit caller-bound edge composition, never an…", path: "tarwin/decisions/gp/gp-023-paravirtual-queue-notification-is-an-explicit-caller-bound-0d5141d0")
enum DecisionGP023ParavirtualQueueNotificationIsAnExplicit0D5141D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Paravirtual queue notification is an explicit caller-bound edge composition, never an implicit ring side effect. Endpoint and lane variants receive a platform doorbell or interrupt hook by `inout` generic parameter; the hook runs only after the corresponding ring write returns `.written`, meaning the complete slot copy and release position publication already happened. Fullness, malformed input, transport corruption, a retained backpressured completion and ordinary accepted-but-incomplete work produce no edge. The hook owns the exact granted doorbell byte-range write, interrupt masking/coalescing/delivery and serialization against reentry; the portable composition proves only ordering. A no-op interrupt hook preserves one device-lane implementation for users that compose notification externally.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 29.4 and MosaicDisplay transport profile 1 put notification outside ring bytes but do not define a portable MMIO or interrupt representation. Storing closures or platform objects in the embedded transport would add allocation or fake doorbell authority, while invoking a supplied hook before publication could signal work that never became visible. Generic `inout` composition is allocation-free and testable on the exact serialized lane, including failure receipts published internally by admission failure and receipts retained across valid completion-ring backpressure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1296, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
