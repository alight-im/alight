import DocKit

/// Conceptual contract of hosted NVM Express validation: how the hosted
/// controller, IOMMU, machine clock and production driver fit together, and
/// what the resulting host-side evidence does and does not prove.
@DocPage(title: "Hosted NVMe validation", path: "tarwin/arch-hosted/nvme-validation")
enum HostedNVMeValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The hosted NVM Express validation surface exists to run the production NVMe driver against behavior it cannot distinguish from hardware in the ways that matter: register state transitions, queue doorbells, DMA translation, command timing, completion phase bits, sparse namespace media and exact queue ownership. Discovery is part of that hardware contract: entry-size constraints and NVM command-set Write Zeroes and Dataset Management limits are Identify bytes delivered by DMA, never transport special cases. This is not a second implementation of the driver. `NVMeController` still forms every command, validates every completion, chooses namespaces, discovers limits and owns queue recovery; `HostedNVMeController` still acts as the device.
        """#)

        DocText("Boundary objects").docHeading(1).tocID("boundary-objects")

        DocText(#"""
        `TarwinArchHostedNVMe` supplies the boundary in three pieces. `HostedNVMeDmaWindow` is one contiguous, zeroed host allocation published into an IOMMU domain with device-read and device-write authority. It exposes dense 4 KiB controller pages even when the host or IOMMU granule is larger, so tests use one queue layout on every supported host. `HostedNVMeAccess` is the driver's `NVMeAccess`: BAR operations are machine MMIO, coherent-memory operations are little-endian accesses inside the window, acquire and release are real memory-ordering fences, time is the machine counter, and a pause advances a manual machine counter. `HostedNVMeDriverComposition` wires those pieces into the simple standalone topology used when the subject is NVMe rather than PCI enumeration.
        """#)

        DocText(#"""
        The division of authority is deliberate. The access object does not know NVMe opcodes, queue cursors or block semantics. It refuses to redirect stray memory accesses into unrelated host memory: an out-of-window read returns all ones, an out-of-window store goes nowhere and both are counted as driver-visible evidence. The driver remains responsible for using only grants it has pinned. The IOMMU remains responsible for device-side permission, translation-cache and fault behavior.
        """#)

        DocText("Time and completion").docHeading(1).tocID("time-completion")

        DocText(#"""
        A manual hosted counter is essential evidence. The controller completes commands when machine time reaches their execution deadline, not because a register happened to be polled. When the production driver waits in its transport pause, `HostedNVMeAccess` advances that counter. Startup therefore proves enable timing, admin Identify commands, feature negotiation and queue creation through the same clocked device path as later reads and writes. A host-counter composition instead yields to the host scheduler while real time passes.
        """#)

        DocText(#"""
        Completion data is still read by the production driver from coherent memory. The hosted controller reaches that memory through the IOMMU under its requester identity. This catches two different classes of mistake without conflating them: a driver mistake in queue interpretation appears as missing or malformed completion evidence, while a translation or permission mistake appears as the controller's data-transfer error and an IOMMU fault.
        """#)

        DocText("Queue layout and multi-queue evidence").docHeading(1).tocID("queue-layout")

        DocText(#"""
        `makeQueueLayout` gives the production driver a deterministic memory layout: admin submission and completion rings, the first I/O pair, Identify scratch, private PRP-list pools and any additional queue pairs, each in distinct memory. The layout reports the first page after that driver-owned region so tests can place vector lists and payload pages without overlapping queue storage. Additional pairs are not aliases or model shortcuts; startup creates their completion and submission queues in queue-identifier order on the hosted controller.
        """#)

        DocText(#"""
        The behavioral tests boot the production driver on the controller, perform a three-page write/read round trip through the sparse medium using a private PRP-list page, prove Write Zeroes through a subsequent medium read, complete Flush and Dataset Management deallocation through the same production submission path and route writes independently through three hardware queues. The assertions are about observable behavior: the completion belongs to the same queue, carries the submitted identifier and succeeds only after the controller's machine-time execution; bytes written through one block range are the bytes read back; zeroing and deallocation change the medium rather than only the driver's bookkeeping.
        """#)

        DocText("Teardown and scale").docHeading(1).tocID("teardown-scale")

        DocText(#"""
        Window teardown follows the DMA quarantine order. The owner must first shut down or drain the production controller. `teardown` then blocks the requester before removing the kernel's register mapping. Composition destruction repeats the requester block while the window is still alive, so even a missed explicit teardown cannot put memory release before detachment; it still never pretends to drain live commands. When the window is destroyed it unmaps the pages, invalidates the domain and the device's own translation cache, and only then frees host memory. This ordering is part of the contract because a stale translation must never become a silent write into reused memory and a removed device must never remain kernel-addressable because a validation object is still alive.
        """#)

        DocText(#"""
        Address translation in the access object is arithmetic over one contiguous window, not a scan of pages. Queue-layout construction allocates only the pages the requested queue shape needs. The scale benchmark exercises coherent accesses at small and large window populations to guard that shape. As with every hosted result, these are development facts: they do not replace reference-ISA QEMU or physical-storage acceptance, but they make driver regressions deterministic long before those slower gates run.
        """#)

        DocText(#"""
        The executable conformance registry carries the supplemental `hosted.devices.nvme-driver` row. It boots the production driver on a fresh manual-time machine, requires startup limits discovered from controller Identify data, completes a multi-block write and read through the IOMMU-backed medium, proves Write Zeroes and Flush through production submissions, shuts the driver down and then requires requester detach before register unmapping. A completion is never synthesized by the case: missing machine-time completion evidence is a failed row. This makes the NVMe port part of the same continuously executed hosted evidence surface as the device, boot, power and system-call ports rather than a package-local example.
        """#)
    }
}
