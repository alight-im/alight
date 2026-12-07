import DocKit

/// DocKit conversion of `AH-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-033 — The hosted port has virtualization hardware (Virtualization.swift), a…", path: "tarwin/decisions/ah/ah-033-the-hosted-port-has-virtualization-hardware-virtualization-c20014d0")
enum DecisionAH033TheHostedPortHasVirtualizationHardwareC20014D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted port has virtualization hardware (`Virtualization.swift`), a `HostedVirtualizationUnit` beside the machine, as the IOMMU (AH-029) and the kernel-maintained translation unit (AH-030) are. A `HostedGuestSpace` is a virtual machine's stage-two tables: page-granular mappings from guest physical addresses, below `2^guestAddressBits` (40 unless the unit is made otherwise), onto caller-owned host pages with read, write and execute access, and a dirty mark the hardware sets on the first store through an entry. The guest is code in guest memory: a `HostedGuestInstruction` is 16 little-endian bytes (move, add, load and store of 1, 2, 4 or 8 bytes, branches, hypercall, system-register read and write, wait for interrupt, counter read, interrupt mask, vector, acknowledge, end and return, breakpoint, shutdown, reset), and `enter(_:space:identifier:)` fetches and executes them through stage two on the calling CPU until a `HostedGuestExit`: a stage-two fault (address, access, translation or permission, and for a load or store the width, register and stored value), a hypercall, a system-register access, a wait with nothing pending, a pending physical interrupt, a list-register maintenance exit, a guest exception (bytes that are no instruction, a misaligned program counter), breakpoint, shutdown, reset, or the instruction budget running out. A trap leaves the program counter at the instruction, which entering again retries and `skipInstruction` completes; a hypercall is left behind. `enter` needs ordinary interrupts masked and a `HostedGuestCPU` not in the guest elsewhere; while it is in the guest its registers, program counter and list registers cannot be read or written. A physical interrupt pending for the CPU, masked or not (a line, the deadline comparator, the wake alarm, an inter-processor interrupt), ends the guest before its next instruction and is delivered at the kernel's next delivery point; a kick is an inter-processor interrupt. Four list registers hold the interrupts the kernel's controller has handed over (`empty`, `pending`, `active`); the guest takes a pending one at its vector while unmasked, a wait completes while one is pending, and ending the last one leaves the guest when `setMaintenanceExit` is on. The guest's counter is the machine's less `setCounterOffset`. Each CPU caches stage-two translations by identifier and guest page, with the dirty mark as it was walked; nothing is dropped until `invalidateLocal` or `invalidateBroadcast` (absent on a unit made without it), so an unmapped page stays reachable and a store after `collectDirty(clear:)` is not logged until the kernel has invalidated, and `staleTranslationCount` says whether any such translation is left.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23 says what the kernel's hypervisor does (stage-two tables, `run` and its exits, dirty logs, an in-kernel interrupt controller) and tarwin-hv takes the hardware as closures (`enter`, `kick`, `install`, `detach`, `flush`); host tests of it need hardware under those closures whose behaviour follows from what the kernel did, not a script of exits. A host cannot give host code a second translation stage, so the guest runs an instruction set of the port's own, kept small and fixed-width; it is fetched through stage two so that execute permission, unmapping the image and fetch faults are real. Leaving the program counter at a trapped instruction is what aarch64 does for aborts and system-register traps and lets the kernel repair a mapping and retry without knowing the instruction; a hypercall returns behind itself as HVC does. Ending the guest on any pending physical interrupt is what the hardware does with interrupts routed to the hypervisor, and it makes `requestExit`'s kick the reschedule interrupt the machine already has. List registers with one maintenance condition are the smallest form of the GIC's that still makes the kernel's controller refill them; posted and direct injection (section 23.4) are not modelled. Caching the dirty mark with the translation is the hardware's behaviour that makes a dirty-log clear need an invalidation, the mistake a host test should catch. An instruction costs a fetch and at most two translations through the per-CPU cache, a walk one dictionary lookup, so neither depends on how much the guest maps, how many identifiers or CPUs there are (benchmark `testGuestExecutionDoesNotGrowWithGuestMemoryIdentifiersOrMachineSize`: 1 and 200,000 pages, 1 and 512 CPUs); `collectDirty` reads the range asked for.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2041, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
