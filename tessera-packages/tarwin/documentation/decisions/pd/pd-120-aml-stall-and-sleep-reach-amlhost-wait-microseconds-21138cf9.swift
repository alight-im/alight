import DocKit

/// DocKit conversion of `PD-120` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-120 — AML Stall and Sleep reach AMLHost.wait(microseconds:); Sleep is converted from…", path: "tarwin/decisions/pd/pd-120-aml-stall-and-sleep-reach-amlhost-wait-microseconds-21138cf9")
enum DecisionPD120AmlStallAndSleepReachAmlhost21138CF9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AML `Stall` and `Sleep` reach `AMLHost.wait(microseconds:)`; `Sleep` is converted from milliseconds with overflow refused, zero-length waits need no clock, and every accepted wait is charged to one evaluation's bounded wait budget (train value 5 s). A host refusal is `AMLError.waitRefused` and stops the method before its later effects. `BusRegionHost` forwards waits to the machine host it wraps rather than treating them as GPIO or I2C work.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ACPI 6.4 makes `Stall` and `Sleep` real elapsed time; dropping them lets firmware touch hardware before it is ready, while firmware-controlled operands cannot be allowed to suspend enumeration forever. The host owns the clock and blocking mechanism because the AML interpreter is portable driver code with no clock or thread primitive of its own. The budget is the time analogue of the existing step budget; behavior is covered by `InterpreterTests` for conversion, ordering, refusal, zero waits and hostile looping, and `MachineHost` advances QEMU virtual time by the requested interval.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2728, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
