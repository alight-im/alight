import DocKit

/// DocKit conversion of `PW-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-077 — _PCT, _PSD, _PPC and _CPC are read with the states. _PCT is required where there is a…", path: "tarwin/decisions/pw/pw-077-pct-psd-ppc-and-cpc-are-read-with-787fdc57")
enum DecisionPW077PctPsdPpcAndCpcAre787FDC57 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `_PCT`, `_PSD`, `_PPC` and `_CPC` are read with the states. `_PCT` is required where there is a `_PSS` and gives the control and status registers as `AcpiPerformanceRegister`, which the architecture port interprets. `_PSD` gives the domain, the coordination type (software-all, software-any, hardware-all) and the processor count; the kernel CPUs of one domain must state the same entry and not outnumber its count, and a domain may hold processors the kernel does not run. `_PPC` is not read at boot: `acpiPerformanceLimit` evaluates it on request and returns the highest frequency among the states at or after that position in the firmware's order, the whole table when the processor has no `_PPC`, and no answer when the evaluation fails or the position is outside the table.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The energy slice alone cannot be acted on: the port needs the registers to enter a state, the composition needs the domain to form the cluster whose frequency the thermal policy caps (§26.4 rule 1), and firmware's own ceiling changes at run time (Notify 0x80, ACPI 6.5 §8.4.5.3), so it is a read the port repeats rather than a boot value. No answer leaves the caller with the ceiling it had: a failed read must neither lift a limit nor invent one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1861, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
