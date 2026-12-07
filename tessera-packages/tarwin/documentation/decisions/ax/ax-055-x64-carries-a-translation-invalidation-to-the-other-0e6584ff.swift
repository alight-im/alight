import DocKit

/// DocKit conversion of `AX-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-055 — x64 carries a translation invalidation to the other CPUs by a kcore remote call sent as…", path: "tarwin/decisions/ax/ax-055-x64-carries-a-translation-invalidation-to-the-other-0e6584ff")
enum DecisionAX055X64CarriesATranslationInvalidationTo0E6584FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 carries a translation invalidation to the other CPUs by a kcore remote call sent as the remote-call IPI (section 18.3; `Shootdown.swift`). An `X64Shootdown` is an `X64LiveEditInvalidation` with the address space it belongs to (PCID, identifier generation and the epoch the edit started), or none for the kernel half and on a machine without PCIDs. `x64LocalInvalidation` decides what one CPU executes from the PCID it has installed and whether it has INVPCID: for the installed address space INVLPG per page or a CR3 reload without the no-flush bit; for another address space INVPCID of the individual address or of the single context; for another address space on a CPU without INVPCID nothing (`deferredToSwitch`), and the CPU does not acknowledge the epoch, so `switchX64UserRoot` drops the PCID when it next installs it (AX-051); for the kernel half INVLPG per page, and for the wide forms INVPCID of everything including global or a CR4.PGE toggle. `x64RunShootdown` executes that and acknowledges the epoch in the CPU's `X64ProcessorPCIDs`; the initiating CPU calls it for itself, and `x64SendShootdown` posts a pinned request to another CPU's `KernelRemoteCallQueue` and sends the IPI only when the post asks for one, whose drain calls `x64ServeShootdown`. The edit is complete on a CPU when its call is idle again. `X64BroadcastInvalidationPlan` and `x64BroadcastShootdown` are the INVLPGB and TLBSYNC form for CPUs that enumerate it (`x64InvlpgbSupported`, `x64InvlpgbMaximumPages`): page runs in instructions of at most the CPU's count, 2 MiB strides as such and other strides one instruction per address, by PCID for an address space and including global for the kernel half. `tests/ShootdownProbe/run.sh` runs the IPI form on two QEMU CPUs in one address space, emulated and, where KVM exists, the host's: after an edit invalidated on CPU 0 only, CPU 1 still reads the old frame (the control); after the shootdown it reads the new frame, takes a protection fault on a page made read-only and a not-present fault on one unmapped, for single pages, two pages in one request and the whole address space; a mapping made from not-present needs no request. On a CPU with PCIDs it also edits an address space CPU 1 has left: with INVPCID CPU 1 invalidates the PCID it does not have installed and has seen the epoch before it switches back; told it has no INVPCID it defers, has not seen the epoch, and reads the new frame after the switch. Not executed anywhere: INVLPGB (no emulated or available CPU has it; its operand planning is unit-tested), and the probe image is x64.v3 code, so an emulator whose CPU model lacks AVX (QEMU before 7.2) reports the emulated run as not run. Which CPUs to send to (the CPUs an address space is installed on) is the caller's record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec says IPIs carry invalidation where no broadcast instruction exists but not what the receiving CPU executes; with PCIDs the answer depends on whether the address space is the installed one, and INVLPG cannot name another PCID. Deferring to the switch on a CPU without INVPCID costs one PCID flush there instead of a CR4.PGE toggle that drops every translation the CPU holds. A remote call rather than a dedicated vector reuses the queue, its coalescing of interrupts and its completion signal (KC-024).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2617, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
