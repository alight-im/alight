import DocKit

/// DocKit conversion of `PW-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-067 — acpiIdleStates refuses the whole read rather than reading in part: processors for a UID…", path: "tarwin/decisions/pw/pw-067-acpiidlestates-refuses-the-whole-read-rather-than-reading-b5140a9b")
enum DecisionPW067AcpiidlestatesRefusesTheWholeReadRatherB5140A9B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `acpiIdleStates` refuses the whole read rather than reading in part: `processors` for a UID list that names one twice or a CPU without exactly one processor object, `evaluation` for an idle object whose method fails, `malformedState` for a package of another shape (a count that is not the number of states, an unknown revision, a field that is no 32-bit integer, a register that is no Generic Register Descriptor, a `_CST` type outside 1…3, a latency sum or composite address that overflows), `capacity` when the pinned tables are too small, and `invalidTable` when `CPUIdleStateSet` would not take the result (two states of a CPU with one entry). A container's `_LPI` is read once however many processors lie under it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A partly read table would idle a CPU on guessed latencies; the same fail-closed rule as PW-060. Reading each container once keeps the read proportional to the namespace plus the processors, measured on 256 and 4,096 processors.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1851, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
