import DocKit

/// DocKit conversion of `AR-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-056 — rv64 applies section 25.8 with instruction sequences chosen by one per-hart word…", path: "tarwin/decisions/ar/ar-056-rv64-applies-section-25-8-with-instruction-sequences-508fe8c2")
enum DecisionAR056Rv64AppliesSection258With508FE8C2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 applies section 25.8 with instruction sequences chosen by one per-hart word, `RvEntrySpeculationControl`, at offset 88 of the control block at tp (the block grows to 96 bytes): bits 15:0 are iterations of a branch-history loop of two taken branches each, bits 31:16 the number of calls that are never returned from and so replace every return-stack entry with the address of a jump to itself; zero means nothing is done. The macro `TARWIN_RV64_PREDICTOR_OVERWRITE` in `Entry.S` runs it at three boundaries: in the trap entry for entries from user mode only, after the frame is saved and before the first indirect branch or return; in `tarwin_rv64_context_switch_process`, which `switchRv64MachineContextBetweenJobs` takes unless both job identifiers are the same nonzero job; and in `tarwin_rv64_guest_run` before the entry's `sret` and at the exit before the host's first return. The calls link through ra and push nothing on the Zicfiss shadow stack. `rvSpeculationAdmission` resolves the word per hart from `mvendorid`/`marchid` through `RvSpeculationModelTable` (train 26.11.1, first match wins): no identity or a commercial vendor is unsupported (no row); among vendor zero, BOOM (`marchid` 2) and XiangShan (25) are unsupported because their branch-target buffers are trainable across the boundary and cannot be cleared; every other vendor-zero implementation, emulators included, gets `unidentified`, 256 iterations and 64 return entries. A control block holds `unidentified` from `initializeRv64PerCPUControlBlock` until `publishRv64EntrySpeculation` stores the admitted word.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.8 names branch-history clearing, return stack filling, a predictor barrier and vendor flushes; the RISC-V privileged architecture has no instruction, CSR or identification field for any of them, so the only mechanism a hart offers is overwriting the predictors with the kernel's own branches, and the only source of what a model needs is the table. A hart whose indirect-target predictor a sequence cannot overwrite is refused under section 1.4 rule 5 rather than run with a weaker boundary. The vendor-zero rows follow the security half (`CpuMitigationTable`), which requires every class of every non-commercial implementation, so an in-order core is over-mitigated rather than given an empty form the security admission would refuse. The default word is the longest form so a hart that reaches user mode before its admission is published is never unmitigated. One word keeps identification out of the entry path, as on aarch64 (AA-039) and x64 (AX-041). `tests/PreemptionProbe` takes the overwrite on every user entry and every switch to or from its user thread, and `tests/GuestEntryProbe` on a guest entry and exit, on QEMU; an emulator has no predictors, so the probes prove the sequences run where the section says and disturb nothing, not that a predictor is overwritten.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2435, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
