import DocKit

/// DocKit conversion of `AR-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-049 — The rv64 guest entry and exit are one assembly routine in tarwin-arch-rv64 (Entry.S…", path: "tarwin/decisions/ar/ar-049-the-rv64-guest-entry-and-exit-are-one-0d2c9dc4")
enum DecisionAR049TheRv64GuestEntryAndExit0D2C9DC4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 guest entry and exit are one assembly routine in `tarwin-arch-rv64` (`Entry.S`: `tarwin_rv64_guest_run`; Swift `rvRunGuest` in `GuestEntry.swift`) over a 39-word state block: x0 to x31 in the order `tarwin-hv` already uses, then pc, hstatus and sstatus (read on entry, written at the exit) and scause, stval, htval and htinst (written at the exit). While the guest runs, stvec is a private exit vector and sscratch holds the host stack pointer; the exit puts back the caller's stvec and sstatus and the kernel invariant sscratch = 0, restores the callee-saved registers, gp and tp, and clears the other registers that held guest values. The routine clears sstatus.SIE in the value it installs, and the Swift wrapper refuses a block whose hstatus lacks SPV. hgatp, the VS CSRs, delegation, and floating-point, vector and shadow-stack state stay with the hypervisor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23 needs a world switch and section 18 puts privileged assembly in the architecture package; until now it existed only in a test harness. A private vector rather than a branch in the kernel's trap entry keeps the common trap path free of a guest test and lets the exit save straight into the hypervisor's block. Clearing SIE closes the window in which a host interrupt would arrive at the exit vector before the guest was entered; refusing a missing SPV stops an `sret` that would continue in the host with guest registers. `tests/GuestEntryProbe/run.sh` executes a synchronous and a timer-interrupt exit on QEMU's hypervisor extension and bounds the round trip in retired instructions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2163, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
