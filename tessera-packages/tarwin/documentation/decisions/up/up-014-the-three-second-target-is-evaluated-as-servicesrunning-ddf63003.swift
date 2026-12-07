import DocKit

/// DocKit conversion of `UP-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-014 — The three-second target is evaluated as servicesRunning − quiesceStarted on the…", path: "tarwin/decisions/up/up-014-the-three-second-target-is-evaluated-as-servicesrunning-ddf63003")
enum DecisionUP014TheThreeSecondTargetIsEvaluatedDDF63003 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The three-second target is evaluated as `servicesRunning − quiesceStarted` on the monotonic clock; the instant step 3 began is handed to the trampoline entry so the platform can carry it to the conformance probe.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.3 step 4 defines the interval but Appendix A.1 has no field for its start; a soft reboot does not reset the monotonic counter.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2100, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
