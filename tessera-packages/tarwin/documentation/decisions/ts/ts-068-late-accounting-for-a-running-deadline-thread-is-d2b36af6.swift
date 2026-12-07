import DocKit

/// DocKit conversion of `TS-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-068 — Late accounting for a running deadline thread is compressed rather than iterated period…", path: "tarwin/decisions/ts/ts-068-late-accounting-for-a-running-deadline-thread-is-d2b36af6")
enum DecisionTS068LateAccountingForARunningDeadlineD2B36AF6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Late accounting for a running deadline thread is compressed rather than iterated period by period: budget and interactive phases are computed arithmetically across all missed periods, while each class clock is charged once with the aggregate weight that included the running thread during that phase. Thermal window rollover never skips unaccounted time; only service in the live window counts toward a cap.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.3 caps budget per period and section 12.7 caps classes thermally, but neither permits catch-up cost proportional to uptime or the number of missed periods. A running thread truly occupied the CPU until the next scheduler event, so service cannot be reassigned retroactively; the compressed reconstruction only determines which effective class that already-executed service used. Erasing pre-rollover execution would corrupt CPU-time and EEVDF accounting even though it must not count against the new thermal window.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1429, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
