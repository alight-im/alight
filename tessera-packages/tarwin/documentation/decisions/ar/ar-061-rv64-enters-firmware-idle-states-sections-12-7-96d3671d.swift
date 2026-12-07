import DocKit

/// DocKit conversion of `AR-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-061 — rv64 enters firmware idle states (sections 12.7 and 26.1) through SBI HSM hart_suspend…", path: "tarwin/decisions/ar/ar-061-rv64-enters-firmware-idle-states-sections-12-7-96d3671d")
enum DecisionAR061Rv64EntersFirmwareIdleStatesSections96D3671D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 enters firmware idle states (sections 12.7 and 26.1) through SBI HSM `hart_suspend`: `enterRvFirmwareIdle(_:context:)` over `tarwin_rv64_hart_suspend`, mirroring aarch64 (AA-056). `RvHartSuspendType` admits the two default states and the two platform ranges and no reserved value. Each hart has a caller-owned, pinned, cache-line-aligned suspend block (`RvSuspendContextLayout`, 640 bytes; offsets shared with `Entry.S` and checked by `HartSuspendTests`). A retentive type (bit 31 clear) is a plain call: SBI preserves every register but a0 and a1, so nothing is stored but firmware's result. A non-retentive type stores s0 to s11, ra, sp, gp, tp, satp, stvec, sscratch, sie, sstatus, senvcfg, scounteren, ssp when shadow stacks are in force, and the banks named in `RvSuspendRegisterBanks` (stimecmp; hstatus, hedeleg, hideleg, hie, hcounteren, henvcfg, hgeie; eidelivery, eithreshold and the eie registers in use of the hart's supervisor interrupt file), arms the block and calls with the physical address of `tarwin_rv64_suspend_resume_entry` and the block's as the opaque word. When firmware returns, the result is `woke(contextLost: false)` or firmware's error. When firmware restarts the hart at the entry (S-mode, satp = 0), the entry sets the same security state as every hart entry (AR-057), accepts only a block the routine armed that names its own physical address, re-enters the upper half through `tarwin_rv64_enter_translation` on the transition root (AR-051) on the suspended stack, restores the rest with sie last and returns to the suspended caller with `woke(contextLost: true)`. The return address is pushed on the shadow stack before the call and checked with `sspopchk` on both ways back, and a hart whose firmware no longer grants the control-flow integrity it suspended with is parked rather than resumed. The routine refuses, calling nothing and changing nothing, unless sstatus.SIE is clear, translation is on in Sv48 or Sv57, code, return address, stack, trap vector and block are upper-half, stack and block are aligned, the block is idle and, for a non-retentive type, its caller words are well formed and its transition root is of the live mode. Not kept: floating-point and vector register contents (the caller idles with none live), debug triggers and counters, guest state (vs* CSRs, hgatp, htimedelta, hvip: no guest is loaded on an idle hart), and pending bits of the interrupt file. The composition must keep the transition root while harts can idle; the context takes its physical address (`transitionRoot:sv57:`) because the finished root value does not cross the translation switch. `tests/FirmwareIdleProbe/run.sh` runs it on QEMU against a machine-mode firmware stand-in whose non-retentive state rewrites every integer register, the supervisor and hypervisor CSRs, the interrupt file and the firmware's control-flow grant: retentive default and platform states, three non-retentive suspends, an early wake, unsupported types and the refusals, with a timer comparator as the wake source. It needs a hart with Sstc, AIA, H, Zicfilp and Zicfiss (QEMU 9.2 or later through `RV64_QEMU`) and reports not run otherwise.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SBI specifies what firmware does and where the hart restarts, not what a kernel must keep. The set is what `tarwin_rv64_kernel_entry` and the secondary entry establish plus what the composition programs per hart afterwards; registers a thread switch reloads anyway are left out so the hot retentive path stores one word. The opaque word is the block's physical address because the restarted hart has no translation to reach anything else, and the entry trusts nothing in it beyond the armed mark and the self-address until the shadow stack has vouched for the return. sie is restored last so that not even a wait can observe a half-restored hart. Not run on physical firmware (OpenSBI on hardware with a non-retentive state).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2523, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
