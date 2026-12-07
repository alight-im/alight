import DocKit

/// DocKit conversion of `AR-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-057 — Each rv64 hart turns supervisor control-flow integrity on in its entry…", path: "tarwin/decisions/ar/ar-057-each-rv64-hart-turns-supervisor-control-flow-integrity-a4c8bd9e")
enum DecisionAR057EachRv64HartTurnsSupervisorControlA4C8BD9E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each rv64 hart turns supervisor control-flow integrity on in its entry (`tarwin_rv64_kernel_entry`, `tarwin_rv64_secondary_entry`), before any other kernel code. It sets senvcfg.LPE and senvcfg.SSE for user mode and reads senvcfg.SSE back: a one means menvcfg.SSE is set, so firmware configured the hart and no SBI call is made. Otherwise it probes the SBI firmware-features extension and, where present, calls `set(LANDING_PAD, 1, LOCK)` and `set(SHADOW_STACK, 1, LOCK)`, then sets senvcfg again. The boot hart loads `ssp` with a 4 KiB boot shadow stack in the image when shadow stacks are in force; a secondary's continuation installs its own. No return value is trusted: `rv64SupervisorControlFlowIntegrity()` observes what is in force (landing pads by an indirect jump to a non-pad under a borrowed stvec, which must be software-check exception 18 with stval 2; shadow stacks by senvcfg.SSE reading one), and the composition refuses a hart that reports either false.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 has each CPU enable Zicfiss and Zicfilp before other kernel code and 5.1 requires them in supervisor mode, but both are menvcfg bits a supervisor cannot write and SBI 2.0, the required baseline, has no call for them (spec-audit open question 12). Asking through FWFT where firmware has it and accepting a hart firmware already configured covers both readings of the question without changing the baseline; observing rather than trusting makes either reading enforceable. The skip matters: a kernel entered from machine mode with no supervisor firmware (the staged boot check) has nothing to answer an SBI call. Landing pads have no trap-free observation from supervisor mode, so the entry keys on shadow stacks and the proof of pads is the explicit observation, which needs interrupts masked and is refused otherwise.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2450, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
