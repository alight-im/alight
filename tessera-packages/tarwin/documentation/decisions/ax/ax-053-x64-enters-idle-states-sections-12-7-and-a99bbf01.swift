import DocKit

/// DocKit conversion of `AX-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-053 — x64 enters idle states (sections 12.7 and 26.1) with MONITOR and MWAIT…", path: "tarwin/decisions/ax/ax-053-x64-enters-idle-states-sections-12-7-and-a99bbf01")
enum DecisionAX053X64EntersIdleStatesSections12A99BBF01 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 enters idle states (sections 12.7 and 26.1) with MONITOR and MWAIT: `x64MonitorWait(_:capabilities:word:expected:delivery:clearBuffers:)` over `tarwin_x64_monitor_wait`. `X64MonitorWaitCapabilities` is CPUID.1:ECX bit 3 and leaf 5; `X64IdleHint` is MWAIT's EAX word, the same word ACPI `_CST` and `_LPI` carry for a functional-fixed-hardware state. C1 sub-state 0 is admitted on every CPU that has the instructions; any other hint only when leaf 5 EDX counts its sub-state. Each CPU has a caller-owned, pinned wake word alone in whole monitored lines and at least a cache line (`X64IdleWakeWord`, `wakeBlockBytes`); any CPU ends a wait by advancing it with one locked instruction (`signal`), so a wake needs no IPI. The routine arms the monitor, then compares the word with the value the caller last read and waits only if it is unchanged, so a wake sent after the caller's last look is seen by the comparison or by the monitor and never lost; a wait may still end for no visible reason and callers loop on their own condition. The caller has interrupts masked on entry and return. With `.heldPending` (the default) MWAIT is given ECX bit 0 and the interrupt that ends the wait stays pending until the caller unmasks, which needs the interrupt-break extension (leaf 5 ECX bits 0 and 1); with `.taken`, for CPUs without it, STI is the instruction directly before MWAIT and CLI the one after, so the interrupt is taken inside the call and none is recognized between the comparison and the wait. `clearBuffers` executes VERW as the last thing before the wait (section 25.8, same-core siblings). The call is refused, executing nothing, with interrupts unmasked or for a hint or delivery the CPU does not admit. Unlike aarch64 (AA-056) and rv64 (AR-061) there is no suspend block and no resume entry: no MWAIT state loses a register the kernel uses. What a state can stop is reported by `X64IdleRetention`: the local APIC timer without ARAT (CPUID.6:EAX bit 2) in states deeper than C1, the time-stamp counter without the invariant TSC. A CPU that has the instructions but reports no monitor line size (QEMU's emulation) is usable with a 64-byte block. `tests/MonitorWaitProbe/run.sh` runs it on one QEMU CPU with the local APIC timer as the wake source and the package's exception path taking the interrupt: wake blocks refused, the refusals, a wake sent before the wait, waits that take the interrupt with and without VERW, each with the callee-saved registers checked. Not executed anywhere: the `.heldPending` waits (QEMU's emulation enumerates the extension and raises #GP for ECX bit 0; the probe runs them under KVM with `-overcommit cpu-pm=on` on a host CPU that has MONITOR, which this machine's has not), a wake by another CPU's store (QEMU's emulation does not wait at all with more than one CPU), and any state deeper than C1. ACPI idle states entered by reading a system I/O port (the `_CST` form of AMD and older Intel platforms) and the halt of a CPU without the instructions are AX-056.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names idle states and their latency but not the x64 entry. MWAIT with a monitored word is what both vendors document for it and lets the scheduler wake an idle CPU with a store. Holding the interrupt pending lets the idle loop account the residency and re-read its state before a handler runs; the STI form exists because the extension is not universal. The zero line size is accepted because the size only bounds false wakes. I/O-port states are AX-056.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2526, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
