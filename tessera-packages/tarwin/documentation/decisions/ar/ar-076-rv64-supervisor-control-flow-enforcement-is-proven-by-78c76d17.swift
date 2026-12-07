import DocKit

/// DocKit conversion of `AR-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-076 — rv64 supervisor control-flow enforcement is proven by the entry itself after senvcfg is…", path: "tarwin/decisions/ar/ar-076-rv64-supervisor-control-flow-enforcement-is-proven-by-78c76d17")
enum DecisionAR076Rv64SupervisorControlFlowEnforcementIs78C76D17 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 supervisor control-flow enforcement is proven by the entry itself after senvcfg is written, before any kernel code that missing enforcement could protect. `TARWIN_RV64_REQUIRE_SUPERVISOR_CFI` runs in the primary, secondary and suspend-resume entries immediately after `TARWIN_RV64_ENABLE_SUPERVISOR_CFI`, preserves the architectural a0/a1 handoff in s2/s3, calls the same-object `tarwin_rv64_supervisor_cfi_state` observer, and terminates in `tarwin_rv64_bad_boot` unless both enforcement bits are observed active. The observer temporarily redirects stvec only for its probe instructions and restores sstatus, stvec, sepc, scause, stval and senvcfg exactly; it needs no kernel stack. The live control-flow probe now also proves that stval survives the observer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 makes Zicfiss and Zicfilp mandatory hardware and section 6.7 requires security features enabled before other kernel code, but does not say how firmware that ignores or partially applies senvcfg is treated. Since the mechanisms are mandatory rather than used-when-present, a write-and-assume entry would silently boot an unenforced kernel. The probe is intentionally architectural rather than a model check: a missing landing pad raises the software-check exception only when Zicfilp is enforced, and senvcfg.SSE reads back active only when the machine enabled Zicfiss. Restoring every trap-control register keeps the proof invisible to the boot/resume contract; a failure before a kernel stack exists can only be terminal. Evidence is the embedded/link-boundary assembly check and the updated ControlFlowProbe; positive execution still requires a machine or newer emulator with both CFI extensions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2873, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
