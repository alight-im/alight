import DocKit

/// Conceptual map of Tarwin's x64 architecture package: which machine facts
/// the port owns, which decisions remain composition and how host tests,
/// embedded compile gates and QEMU probes must be read as evidence.
@DocPage(title: "Tarwin x64 architecture port", path: "tarwin/arch-x64")
enum X64ArchitectureOverview {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The x64 architecture port is the kernel's exact interface to Intel/AMD machine behavior. It is not a hardware-abstraction layer in the permissive sense: every primitive names the architectural evidence it requires, refuses malformed state before touching the machine and leaves policy to the kernel composition that owns the CPU. The port therefore separates three things that are easy to conflate: CPUID or firmware evidence, the local machine register operation, and the cross-CPU or cross-subsystem decision that uses the result.
        """#)

        DocText("Ownership boundaries").docHeading(1).tocID("ownership-boundaries")

        DocText(#"""
        CPU-local state is owned by the CPU on which the primitive executes. Per-CPU blocks, local APIC programming, deadline programming, performance counters, debug registers, shadow-stack control and serializing instruction publication are never remote operations hidden behind a convenient function. A composition that needs another CPU to act uses the inter-processor interrupt or remote-call mechanism and then runs the architecture primitive there. This is what keeps execution evidence attributable to a processor rather than to whichever CPU happened to initiate the work.
        """#)

        DocText(#"""
        Machine-wide admission is different from local programming. The x64.v3 baseline, control-flow protection, invariant TSC, x2APIC and virtualization closures are evaluated per processor and intersected by boot composition. CPUID address widths are narrowed beside that closure rather than treated as feature bits: the machine may use only the physical and linear width every admitted processor proves. Runtime feature evidence extends tarboot's stable 44-word processor snapshot with the address-width and XSAVE-control rows composition needs, while leaf-coverage gates keep unsupported rows from manufacturing features. A local primitive may assume admission only after that composition has succeeded; it does not probe again or silently fall back. Where hardware is optional, the architecture surface carries explicit evidence types rather than booleans whose provenance is lost.
        """#)

        DocText(#"""
        Firmware-described machine behavior is not architectural merely because it is common on x64 machines. ACPI reset registers, port idle states, interrupt routing and VT-d tables are decoded as firmware evidence and then executed through exact x64 port, MMIO or MSI operations. Unsupported address spaces or malformed register geometry are refusal evidence, never guesses at a chipset-specific equivalent.
        """#)

        DocText("Failure discipline").docHeading(1).tocID("failure-discipline")

        DocText(#"""
        Operations that can mutate the machine are validate-then-write wherever the architecture permits it. A malformed address, noncanonical range, wrong vector, unsupported timer mode or incomplete feature closure leaves machine state unchanged. Where a write cannot be proved before it is issued, the primitive reads back the ownership-significant register state and disables the mechanism on failure. The answer distinguishes refusal before access from a write that was issued; terminal operations such as reset have no success result because an accepted reset ends this kernel instance.
        """#)

        DocText(#"""
        The same discipline applies to measurement. A performance counter whose control, interrupt or global-enable state no longer matches the meter's exact ownership image is not a zero measurement. It is missing evidence: widening stops, the total does not advance and the probe composition must not treat the hit as measured. This distinction is what lets Tarwin enforce a verified instruction budget without confusing broken machine ownership with a cheap probe.
        """#)

        DocText("Evidence ladder").docHeading(1).tocID("evidence-ladder")

        DocText(#"""
        Host tests prove the decoding, state machines, validation order and scale behavior of the port against architectural machine models. They do not prove that a physical CPU implements the registers correctly. Freestanding Embedded Swift compilation proves that the production module remains allocation-free and inside the kernel profile for x86-64. QEMU/KVM probes prove that linked machine code performs the operation on a real x64 execution environment as far as that virtual machine's feature set reaches. Physical-reference acceptance remains a separate release gate.
        """#)

        DocText(#"""
        A probe or host that lacks CET, MONITOR/MWAIT, architectural performance monitoring, five-level paging, x2APIC or a required emulator mode reports explicit missing evidence. That result is not a pass and not a failure of the implementation. It means the machine cannot answer the architectural question. Coverage claims must therefore name both the positive evidence and the equipment boundary instead of collapsing every green command into acceptance.
        """#)

        DocText("Subsystems").docHeading(1).tocID("subsystems")

        DocText(#"""
        The port's translation surfaces cover four- and five-level paging, canonical-address validation, PCID and broadcast invalidation forms, live table edits, exact accessed/dirty evidence, page-attribute memory-type publication, exact MTRR control/fixed/variable evidence reads and effective memory-type composition, VT-d stage translation and AMD-Vi host translation, shared-addressing PASID context-table and complete device-table encodings. Its execution surfaces cover entry frames, exceptions, FRED where available, user copy, user and supervisor control-flow state, stop-stack topology, XSAVE layout, lazy vector state, APX and AVX-512 optional state, cold-start VMX/SVM host-mode activation, nested-control evidence and the exact guest-entry instructions. Its processor surfaces cover identity, feature admission, cache-line writeback and placement maintenance, AMD confidential-computing capability/enablement evidence, memory-encryption leaf encoding and exact reverse-map-table update, read, smash, guest-validation and permission-adjustment instructions, entropy, inter-processor interrupts, hard lockup, machine check, corrected memory, idle wait, exact Intel HWP and AMD CPPC frequency-control evidence and publication, user timestamp-counter access and deadline programming. Its device-adjacent surfaces include exact port I/O, I/O permission bitmaps, MMIO, IOAPIC routes, remapped MSI messages, VT-d invalidation and AMD-Vi command/event/interrupt-remapping objects including EFR2-guided legacy and 2K interrupt-table geometry, exact AMD-Vi cold-start activation programs and event/enhanced-PPR overflow recovery programs.
        """#)

        DocText(#"""
        The observation surfaces are deliberately narrow. The hard-lockup source owns the NMI-delivered watchdog counter; the instruction meter owns one free-running kernel-mode retired-instruction counter for probe enforcement; generic statistical profiling belongs to the trace package. Call-chain capture supplies only x64's frame-record, canonical-bound and user shadow-stack walking machine facts so the trace package can compose its own authority and record policy. Keeping those owners separate prevents a profiling session, watchdog and probe meter from silently contending for the same architectural register. Native-probe execution likewise has only the machine facts it needs in this package: dense logical-processor publication, the CPU-local helper-frame lookup symbol and exact kernel-trap redirection. Probe images, helpers, maps and verdict policy stay in the probe and observability packages.
        """#)
    }
}
