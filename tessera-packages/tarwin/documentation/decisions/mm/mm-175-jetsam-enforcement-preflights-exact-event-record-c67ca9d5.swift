import DocKit

/// DocKit conversion of `MM-175` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-175 — Jetsam enforcement preflights exact event-record representability before terminating a process.", path: "tarwin/decisions/mm/mm-175-jetsam-enforcement-preflights-exact-event-record-c67ca9d5")
enum DecisionMM175JetsamEnforcementPreflightsExactEventRecordC67CA9D5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Jetsam enforcement preflights exact event-record representability before terminating a process. A full or exhausted jetsam ledger produces `eventRecordingFailed` without consuming the victim or invoking termination; victim consumption still precedes the termination callback once recording is known representable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.10.3 and 13.10.4 require a jetsam event for every jetsam termination. Checking ledger capacity only after termination created an unrecoverable state in which the process was gone but the mandatory event could not exist. Preflight is sufficient because ledger capacity, victim selection and termination are inside one serialized pressure operation; it preserves fail-closed resource exhaustion without sacrificing the process or victim ordering evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1539, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
