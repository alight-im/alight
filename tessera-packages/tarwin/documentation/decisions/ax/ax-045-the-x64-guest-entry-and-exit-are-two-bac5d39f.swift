import DocKit

/// DocKit conversion of `AX-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-045 — The x64 guest entry and exit are two assembly routines in tarwin-arch-x64 (Entry.S…", path: "tarwin/decisions/ax/ax-045-the-x64-guest-entry-and-exit-are-two-bac5d39f")
enum DecisionAX045TheX64GuestEntryAndExitBAC5D39F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 guest entry and exit are two assembly routines in `tarwin-arch-x64` (`Entry.S`: `tarwin_x64_svm_run`, `tarwin_x64_vmx_run`; Swift `x64RunSVMGuest`, `x64RunVMXGuest` in `GuestEntry.swift`). The guest's integer registers the processor does not keep travel in the 14-word spill bank `tarwin-hv` already defines (RBX, RCX, RDX, RSI, RDI, RBP, R8 to R15); RAX is in the VMCB under SVM and in a caller's word under VMX. The SVM routine brackets VMRUN with CLGI/STGI and a VMSAVE/VMLOAD pair on each side, keeping the host's unswitched state in a per-CPU page the caller supplies. The VMX routine writes the host RSP, RIP and (when shadow stacks are active) SSP fields itself on every call and returns 0, 1 or 2 for an exit, VMfailInvalid and VMfailValid. Both take an `X64GuestSpeculationControl` word: bit 5 runs VERW as the last instruction before the entry, and the low bits reuse the user-to-kernel sequences after the exit. Both clear the caller-saved registers that held guest values.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23 needs a world switch and section 18 puts privileged assembly in the architecture package; until now the only VMRUN was in a test harness. Reusing `tarwin-hv`'s spill order makes integration a link. The routine owning the host fields that describe its own stack frame means no caller can state them wrongly; two VMWRITEs per entry is the cost, against an exit that already costs thousands of cycles. Section 25.8 asks for the vendor's flushes on VM exit and entry, and the after-exit work is exactly the user-to-kernel work, so one implementation serves both; VERW has to follow the last register load, so it cannot be the caller's. The guest's own IA32_SPEC_CTRL, vector state and debug registers are left to the hypervisor because the processor's own switch mechanisms (virtual SPEC_CTRL, MSR-load areas) carry them. `tests/GuestEntryProbe/run.sh` executes the SVM routine on QEMU's emulated AMD CPU and the VMX routine through KVM on an Intel host with nested virtualization; where no such host is available the VMX half is reported as not executed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2160, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
