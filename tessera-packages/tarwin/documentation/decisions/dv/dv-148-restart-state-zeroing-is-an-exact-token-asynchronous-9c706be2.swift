import DocKit

/// DocKit conversion of `DV-148` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-148 — Restart-state zeroing is an exact-token asynchronous operation; an uncertain answer…", path: "tarwin/decisions/dv/dv-148-restart-state-zeroing-is-an-exact-token-asynchronous-9c706be2")
enum DecisionDV148RestartStateZeroingIsAnExact9C706BE2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Restart-state zeroing is an exact-token asynchronous operation; an uncertain answer retries the same idempotent erasure under a fresh token, and inability to zero the manager-held object is a shell invariant violation rather than a driver restart failure
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.5.2 requires the region to be zeroed when the driver version changes but does not describe an asynchronous memory operation or lost completion. Exact tokens prevent a stale answer from releasing the replacement; retrying is safe because every attempt writes the same zeros. Treating a manager memory failure as driver failure would consume the driver's restart budget for a fault it did not cause
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3088, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
