import DocKit

/// Conceptual documentation for x64 device-vector ownership and allocation.
@DocPage(title: "x64 device interrupt vectors", path: "tarwin/arch-x64/device-interrupt-vectors")
enum X64DeviceInterruptVectorGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        An x64 interrupt vector is not an arbitrary small integer that each subsystem may pick. It is the architectural identifier through which the local APIC, IDT or FRED event machinery, IOAPIC redirection entries and interrupt-remapping table entries all agree on one delivered interrupt. Tarwin divides the 256-vector space into architectural exceptions, device vectors, two fixed kernel IPIs and the spurious vector. The device portion is exactly vectors 32 through 251: it starts after the processor exception range and stops before the remote-call and reschedule IPIs at 252 and 253.
        """#)

        DocText("Architecture ownership").docHeading(1).tocID("architecture-ownership")

        DocText(#"""
        The architecture port owns the boundary because it is fixed by the x64 event-delivery design, not because allocation policy is universally architectural. `X64DeviceVectorSpace` names the admissible range and the admissible spurious positions. `X64DeviceVectorAllocator` is fixed-storage mechanics for the device range: it allocates the lowest suitable contiguous run, refuses impossible or colliding requests before mutation and releases only the exact run that previously owned the vectors.
        """#)

        DocText(#"""
        The allocator deliberately does not know driver handles, leases, CPU topology, IOAPIC pins or VT-d units. Those facts belong to device composition. Architecture ownership stops at the invariant every composition must preserve: no device allocation may overlap an exception, kernel IPI, spurious vector or another device run. Giving this narrow invariant one implementation prevents otherwise-correct device code from silently developing several incompatible vector policies.
        """#)

        DocText("Runs and reuse").docHeading(1).tocID("runs-and-reuse")

        DocText(#"""
        Wired interrupts and single-message MSI-X entries use one-vector runs. A multiple-message MSI capability uses a contiguous power-of-two run whose first position is aligned to that power of two. Interrupt remapping does not require vector alignment because every remapping entry carries its own vector; the alignment is the stricter direct-MSI shape, retained so one allocation remains usable for a compatibility-format route. The table index named by a VT-d remappable message is different: message number `n` forms `index + n`, so an in-range consecutive power-of-two table block need not have an aligned first index.
        """#)

        DocCode(#"""
        lease admitted -> allocate vector run -> program device/IOMMU routes
        lease teardown quiesces interrupts -> release exact run -> vectors reusable
        """#, language: "text")

        DocText(#"""
        Release is an ownership transition, not a convenience clear operation. Composition must first stop the device from raising further messages, retire or invalidate remapping entries, and account for interrupts already forwarded to a CPU. Only then may it release the exact run. The allocator cannot prove that sequencing by itself; it provides the non-mutating refusal boundary for malformed runs and double releases so misuse cannot partially erase live ownership.
        """#)

        DocText("Scale behavior").docHeading(1).tocID("scale")

        DocText(#"""
        The device-vector space is architecturally closed at 220 vectors. Allocation therefore has a hard architectural bound rather than a cost that grows with system history, driver count or interrupt-delivery volume. The allocator stores the space and its run boundaries in twelve machine words and performs no dynamic allocation. Its behavioral scale test repeats aligned allocation and release after hundreds of thousands of prior operations and requires the late cost to remain in the same bounded class rather than drifting with history.
        """#)

        DocText(#"""
        This bounded allocator is not a replacement for indexed lease lookup. A hot interrupt-completion path must still resolve an already-delivered vector through direct object association, never by searching allocations. The allocator runs only during vector acquisition and teardown, where validation and ownership transitions belong.
        """#)

        DocText("Evidence boundaries").docHeading(1).tocID("evidence-boundaries")

        DocText(#"""
        Host tests prove exact boundaries, deterministic lowest-fit allocation, collision exclusion, MSI vector-run shape, correct treatment of unaligned VT-d table indexes, refusal before mutation, double-release rejection, exhaustion at the kernel-IPI boundary, fragmentation behavior and bounded repeated-use cost. They do not prove that a particular machine's IOAPIC or interrupt-remapping unit accepts a programmed route. That physical behavior remains probe and hardware evidence, just as vector ownership and table-entry programming remain distinct layers.
        """#)
    }
}
