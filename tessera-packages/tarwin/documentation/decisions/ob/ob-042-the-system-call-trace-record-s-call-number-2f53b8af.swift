import DocKit

/// DocKit conversion of `OB-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-042 — The system-call trace record's call number is 24 bits (bits 8 to 31 of the value word)…", path: "tarwin/decisions/ob/ob-042-the-system-call-trace-record-s-call-number-2f53b8af")
enum DecisionOB042TheSystemCallTraceRecordS2F53B8AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The system-call trace record's call number is 24 bits (bits 8 to 31 of the value word), taking the eight bits OB-032 left reserved, and `KernelObserver.systemCallEntry` and `systemCallExit` take a 32-bit number. `KernelCallObserver` (`TarwinObserveSites`) is the adapter behind the system-call layer's `CallObserver` site: it reports the gathered argument words, zero for a word the call does not have, and reports a number register value above the field as zero, the number no train assigns. `systemCallExit` takes the whole status word: the trace record keeps its error code and a probe reads all of it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The train's call index numbers the Tarwin-only calls from 0x10000 (decision EX-002), so a 16-bit field would trace `Thread.create` as a public call of another name. The record's size and version are unchanged: a record written with the old width decodes to the same event. A probe's context has six argument lanes whatever the call's argument count (section 27.3). The status word's high half names the subsystem of the error, which a probe filtering on errors needs and the trace record has no room for.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 432, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
