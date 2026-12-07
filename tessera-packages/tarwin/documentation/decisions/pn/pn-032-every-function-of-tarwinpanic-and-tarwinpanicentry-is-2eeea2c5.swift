import DocKit

/// DocKit conversion of `PN-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-032 — Every function of TarwinPanic and TarwinPanicEntry is declared callable in any context…", path: "tarwin/decisions/pn/pn-032-every-function-of-tarwinpanic-and-tarwinpanicentry-is-2eeea2c5")
enum DecisionPN032EveryFunctionOfTarwinpanicAndTarwinpanicentry2EEEA2C5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every function of `TarwinPanic` and `TarwinPanicEntry` is declared callable in any context, and `tests/check-kernel-profile.sh` holds both modules to the §8.1 profile on the three targets (context discipline, an invariant on every `unsafe` under strict memory safety, no floating point, no unwind tables).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Panics, lockup checks and stop handling run from interrupt and NMI context with interrupts masked; watchdog, critical-service and recovery code takes no sleeping lock either. Declaring the whole package any-context lets the checker refuse a call from it into anything that may sleep.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2796, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
