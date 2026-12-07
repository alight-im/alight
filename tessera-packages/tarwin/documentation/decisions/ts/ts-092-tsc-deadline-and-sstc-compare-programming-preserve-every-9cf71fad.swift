import DocKit

/// DocKit conversion of `TS-092` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-092 — TSC-deadline and Sstc compare programming preserve every representable nonzero UInt64…", path: "tarwin/decisions/ts/ts-092-tsc-deadline-and-sstc-compare-programming-preserve-every-9cf71fad")
enum DecisionTS092TscDeadlineAndSstcCompareProgramming9CF71FAD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TSC-deadline and Sstc compare programming preserve every representable nonzero UInt64 deadline, including UInt64.max. IA32_TSC_DEADLINE zero remains the sole rejected x64 compare word because the architecture defines that write as disarm rather than an armed immediate expiration; Sstc `stimecmp` has no such encoding and accepts zero through UInt64.max. A rejected or unrepresentable deadline is fail-closed after disarming and is never silently reported as programmed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-061 makes the nanosecond clock domain span UInt64, and section 17.2 requires one-shot architectural timer programming. Treating UInt64.max as invalid would impose an unwritten upper bound, while treating x64 zero as a successful arm would lose a deadline because hardware interprets the write as disarm. The exact architecture encoding therefore belongs at the comparator boundary rather than in the portable clock conversion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1602, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
