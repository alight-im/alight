import DocKit

/// DocKit conversion of `AA-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-056 — aarch64 enters firmware idle states (sections 12.7 and 26.1) through PSCI CPU_SUSPEND…", path: "tarwin/decisions/aa/aa-056-aarch64-enters-firmware-idle-states-sections-12-7-a16ceb71")
enum DecisionAA056Aarch64EntersFirmwareIdleStatesSectionsA16CEB71 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 enters firmware idle states (sections 12.7 and 26.1) through PSCI `CPU_SUSPEND`: `ArmPSCIClient.enterIdle(_:context:)` over `tarwin_aarch64_cpu_suspend`. Each CPU has a caller-owned, pinned, cache-line-aligned suspend block (`ArmSuspendContextLayout`, 464 bytes; offsets shared through `TarwinArchAarch64Layout.h`). The routine stores the callee-saved registers, SP and the EL2 host registers in it (SCTLR, TCR, MAIR, both TTBRs, VBAR, HCR, CPTR, MDCR, CNTHCTL, the four thread-ID registers, SP_EL0, the GICv3 CPU-interface controls, the EL2 physical timer, PAN/SSBS/DIT, and the banks named in `ArmSuspendRegisterBanks`: TCR2, PIR/PIRE0, the GCS registers, the MTE registers with TCO, ZCR, SMCR), cleans the block to memory and makes the call with the physical address of `tarwin_aarch64_suspend_resume_entry` and of the block. When firmware returns, the result is `woke(contextLost: false)` or firmware's error. When firmware restarts the CPU at the entry (EL2, MMU off), the entry accepts only a block the routine armed, restores HCR, reinstalls the kernel PAC keys from the key block, re-enters the upper half through `tarwin_aarch64_enable_translation` on the boot transition root (AA-044) with the stored SP, restores the rest, brings the CPU interface up through `tarwin_aarch64_gic_cpu_init` (stale active priorities cleared) and returns to the suspended caller with `woke(contextLost: true)`. The routine refuses, calling nothing and changing nothing, unless every DAIF exception is masked, translation is on in the E2H+TGE host regime, code, return address, stack, vectors and block are upper-half, SVE and SME access is trapped and no interrupt is active (ICC_RPR_EL1 idle). Not kept: the FP/SIMD and scalable register contents (the caller idles with none live and reloads lazily), debug, PMU and RAS selection registers, stage-two and guest state (TGE is required, so none is loaded) and distributor or redistributor state, which PSCI leaves to firmware. `ArmPSCIPowerState` admits a power-state word only in the layout `PSCI_FEATURES(CPU_SUSPEND)` reports and with its reserved bits zero; platform-coordinated mode is left in place.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names idle states and the governor but not how a port survives a state that removes power. Keeping the context in a block the resume entry can read with the MMU off, and returning to the caller either way, lets the idle loop treat a deep state like `wfi` and reuses the one audited MMU-enable path instead of a second one. The return address is signed (SP modifier) before it is stored, so a rewritten block cannot redirect the wake; an unarmed or foreign block parks the CPU. Requiring trapped vector access makes the unsaved registers provably dead rather than assumed dead. Proved by `tarwin-arch-aarch64/tests/FirmwareIdleProbe/run.sh` on QEMU against an EL3 firmware stand-in that overwrites every general register, SP and the listed system registers before restarting the CPU (QEMU's own PSCI has no power-down idle state), and by `PSCISuspendTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2381, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
