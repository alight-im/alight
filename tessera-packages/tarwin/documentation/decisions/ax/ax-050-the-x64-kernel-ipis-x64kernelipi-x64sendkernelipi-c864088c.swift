import DocKit

/// DocKit conversion of `AX-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-050 — The x64 kernel IPIs (X64KernelIPI, x64SendKernelIPI, x64BroadcastStop) are proved live…", path: "tarwin/decisions/ax/ax-050-the-x64-kernel-ipis-x64kernelipi-x64sendkernelipi-c864088c")
enum DecisionAX050TheX64KernelIpisX64kernelipiX64sendkernelipiC864088C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 kernel IPIs (`X64KernelIPI`, `x64SendKernelIPI`, `x64BroadcastStop`) are proved live by `tests/IPIProbe/run.sh` on two QEMU CPUs: a reschedule reaches only the CPU named; a kcore remote call (KC-024) runs on the other CPU and its routine sends an IPI back; three calls posted while the target holds an `InterruptMaskingSpinLock` over `X64InterruptFlagMask` ask for one interrupt, which stays in the target's interrupt-request register until the unlock and then runs all three oldest first; a reschedule waits the same way; stop, an NMI, arrives inside that critical section with the reschedule still pending, only on the other CPU, after the sender published the request. The second CPU is started with `X64StartupIPIs` commands but through the probe's own real-mode trampoline, not `tarwin_x64_ap_real_entry`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 names the three IPIs, not how they are shown to work. The package's trampoline turns supervisor shadow stacks on (WRSS, RSTORSSP) before it enters the kernel, as section 5 requires, and the processors available to the probe have no CET, so that trampoline cannot run there; how the second CPU reaches long mode is not what the probe proves. The target reports its own pending IPIs because one CPU cannot read another's local APIC.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2399, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
