import DocKit

/// DocKit conversion of `PW-126` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-126 — The conformance guest's power.10000-cycles enters the suspend idle state through the…", path: "tarwin/decisions/pw/pw-126-the-conformance-guest-s-power-10000-cycles-enters-fab0350b")
enum DecisionPW126TheConformanceGuestSPower10000FAB0350B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The conformance guest's `power.10000-cycles` enters the suspend idle state through the kernel's own idle entry path: the boot processor's wait is one `CPUIdleStateSet.enterIdle` pass per armed cycle iteration over a machine `IdleEntryPort` (the architectural wait and, where the firmware offers it, the PSCI/SBI retention state), with the machine's states the port cannot enter withdrawn once before the first cycle through `withdrawUnenterable`. The capture gains `withdrawn-idle-states`, and a state the port does not admit or an entry firmware refuses fails the case as before. Parked secondary processors keep the guest platform's own park loop, which answers to the suspend path's park and resume rather than to the idle governor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-059 built the machine's idle table but the case then reimplemented the entry by hand beside the kernel's path (PW-091, PW-092), so the on-target run proved nothing about withdrawal, residency accounting or the fallback ordering the kernel actually runs. A firmware refusal maps to `refused` rather than `rejected` because the machine's firmware answers no permanent denial for a state it reported, and the expectation of zero refusals keeps either answer from hiding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2934, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
