import DocKit

/// DocKit conversion of `PR-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-017 — A probe ring has one noncopyable service/user consumer cursor separate from the kernel producer.", path: "tarwin/decisions/pr/pr-017-a-probe-ring-has-one-noncopyable-service-user-90f4dbe9")
enum DecisionPR017AProbeRingHasOneNoncopyable90F4DBE9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A probe ring has one noncopyable service/user consumer cursor separate from the kernel producer. Consumption validates cursor monotonicity and producer distance, copies exactly one fixed-size record into 256-byte scratch before invoking the consumer callback, treats a missing byte as an invalid ring without a partial callback, and releases the shared tail only after the callback accepts the record; backpressure leaves cursor, tail and record ordering unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 requires ring output to user space but does not define the user-side cursor contract. Copy-before-callback is required because a shared-memory ring byte range can otherwise disappear or be observed partially after the consumer has begun processing it. A private noncopyable cursor prevents two consumers from double-releasing one tail, while release-after-accept makes output backpressure defined without dropping or reordering records. The callback is user/service composition code, not probe code, so it does not enlarge the probe instruction budget.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 348, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
