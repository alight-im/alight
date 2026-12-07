import DocKit

/// DocKit conversion of `PD-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-013 — AML is evaluated under fixed bounds (terms per load or evaluation, call depth, nested…", path: "tarwin/decisions/pd/pd-013-aml-is-evaluated-under-fixed-bounds-terms-per-1eef6e2c")
enum DecisionPD013AmlIsEvaluatedUnderFixedBounds1EEF6E2C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AML is evaluated under fixed bounds (terms per load or evaluation, call depth, nested terms, object bytes, package elements and depth); exceeding one fails that evaluation. Hardware is reached only through a host interface that may refuse; `Sleep`, `Stall`, mutexes and events do not wait; `Load`, bank fields and data-table regions are refused. A definition block that fails part-way keeps the objects defined before the failure, and the failure is reported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Firmware is untrusted input to a user-space driver: it must not hang, exhaust memory or the stack, or touch hardware the driver was not granted. Keeping the partial namespace matches what other ACPI implementations do and loses the fewest devices.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2329, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
