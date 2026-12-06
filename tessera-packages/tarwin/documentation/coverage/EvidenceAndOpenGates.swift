import DocKit

/// Closing Tarwin evidence caveats, open gates, host-test repetition notes and required composition inputs.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2987-3085.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin evidence, open gates and test repetition", path: "tarwin/coverage/evidence-open-gates")
enum TarwinCoverageEvidenceAndOpenGates {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("I/O evidence and open gates").docHeading(1).tocID("i-o-evidence-and-open-gates").docAttribute("tarwin.coverage.section", "io-evidence-open-gates").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2987")

        DocMarkdown(#"""
        The [device package](../tarwin-device/README.md) documents the cold Arm firmware-style queue reset and SMMUv3 all-abort stream table. Both QEMU PCI requesters are denied their former queue pages with either low MMIO or the pinned 512 GiB high MMIO window.
        """#).docAttribute("tarwin.coverage.section", "io-evidence-open-gates").docAttribute("tarwin.coverage.item", "paragraph-1").docAttribute("tarwin.coverage.source-lines", "2989-2992").docAttribute("tarwin.coverage.link-base", "tessera-packages/tarwin/docs")

        DocMarkdown(#"""
        In the separate [Arm EFI guest fixture](../tarboot/tests/FirmwareProbe/README.md), the platform owner observed `streamsDenied` after EDK2 ExitBootServices and before copying the detached signature bytes on **both** layouts. With high MMIO enabled, the guest checked all eight pages of the two BAR4s with `AT S1E2W` for writable, identity-mapped Device memory before touching either endpoint. This checks the CPU mappings; the hosted QEMU traces above test DMA denial. Low-only remains the default. This gate-only run stops before kernel installation. In a [separate fixed, single-CPU, non-restorable Arm debug run](https://cairn.sunday-cloud.com/tessera/changesets/4096), the signed kernel entered at EL2, reverified the boot set and extended PCR 10. Neither run demonstrates signed init or EL0 entry, a guest-profile boot, a production signer or DMA exclusion across restore. The platform's separate read-only VMGENID aperture test exercises generation rotation, not restored DMA exclusion. No hotplug, passthrough or physical DMA/ATC evidence. DeviceRoot manager acquisition, native syscall/VM pins, IRQ delivery, suspend/wake, hardware storage recovery, production TCP/IP, native KMetal/MosaicDisplay integration and same-hardware Linux budgets remain open. The [TRFS fixture](../trfs/TRFS.md) is also exercised by the [three-guest storage check](../conformance/check-storage-guest.sh). Each guest authenticates and checks the intact 4096-byte file page and rejects a changed payload. Its backing is a read-only plaintext monitor disk, not a signed boot set, physical controller or recovery test. The [sector encryption check](https://cairn.sunday-cloud.com/tessera/changesets/4160) is separate; the guest run did not mount an encrypted volume.
        """#).docAttribute("tarwin.coverage.section", "io-evidence-open-gates").docAttribute("tarwin.coverage.item", "paragraph-2").docAttribute("tarwin.coverage.source-lines", "2994-3016").docAttribute("tarwin.coverage.link-base", "tessera-packages/tarwin/docs")

        DocMarkdown(#"""
        On the [hosted q35 NVMe model](../drivers/nvme/README.md), a translated Write Zeroes cleared three interior blocks. A separate DSM discard covered eight blocks at LBA 64; every byte outside that range was unchanged. Discard does not establish zeroing or flash reclamation. The [GPU doorbell grant](../tarwin-gpu/README.md) retains the process until CPU unmap and translation invalidation are acknowledged. That result uses a mock VM, not native page tables or GPU hardware. Whether a doorbell page may be granted at all is decided from what the client's translation and the page's backing enforce: ordinary device memory is refused for a native process, and the paravirtual GPU's trapped page is granted. Those are host-test results against the device-model type. On the aarch64 QEMU machine the conformance guest is the hosting machine itself (below); tvmm does not trap the page for a guest yet.
        """#).docAttribute("tarwin.coverage.section", "io-evidence-open-gates").docAttribute("tarwin.coverage.item", "paragraph-3").docAttribute("tarwin.coverage.source-lines", "3018-3028").docAttribute("tarwin.coverage.link-base", "tessera-packages/tarwin/docs")

        DocMarkdown(#"""
        `sh conformance/check-gpu-guest.sh` boots the conformance guest on the aarch64, x64 and rv64 QEMU machines and runs the §22 GPU cases there (memory charging, the device-local aperture, fences, address spaces, the user-mode queue pair, presentation deadlines) and the KMetal driver contract presenting through the paravirtual GPU, with waiters, the queue's device end and the paravirtual GPU's device model on processors of their own. This is emulator evidence with no address space and no GPU hardware. The same script then runs `gpu.doorbell-revocation` on all three machines: the image (at EL2, in HS-mode on a hart whose hypervisor extension the plan turns on, or as the host of an SVM guest on an emulated processor with nested paging) runs a kernel (EL1, VS-mode, CPL 0) and a client (EL0, VU-mode, CPL 3) under a second-stage translation that leaves the doorbell page unbacked and gives each access to the paravirtual GPU's doorbell model. The client's stores complete as one coalesced edge, its load and its fetch come back to the kernel as faults, and after the slot's grant record revokes the mapping a store faults in the client's own translation and reaches no device (decisions GP-046, GP-057, GP-058). The x64 run is QEMU's emulation of SVM, not a hardware one, and there is no Intel VMX case.
        """#).docAttribute("tarwin.coverage.section", "io-evidence-open-gates").docAttribute("tarwin.coverage.item", "paragraph-4").docAttribute("tarwin.coverage.source-lines", "3030-3045")

        DocMarkdown("Hosted QEMU (arm64, x64, rv64)").docHeading(2).tocID("hosted-qemu-arm64-x64-rv64").docAttribute("tarwin.coverage.section", "hosted-qemu-matrix").docAttribute("tarwin.coverage.item", "table-heading").docAttribute("tarwin.coverage.source-lines", "3047")

        DocMarkdown(#"""
        The source table is unfolded below. Its columns are `Hosted QEMU (arm64, x64, rv64)`, `Demonstrated` and `Still unverified`. Each device cell is a heading and preserves the two evidence columns exactly as labelled fields.
        """#)

        DocMarkdown("[virtio-net](../drivers/virtio/README.md)").docHeading(3).tocID("hosted-qemu-virtio-net").docAttribute("tarwin.coverage.table", "hosted-qemu").docAttribute("tarwin.coverage.row", "1").docAttribute("tarwin.coverage.column", "device").docAttribute("tarwin.coverage.source-lines", "3049").docAttribute("tarwin.coverage.link-base", "tessera-packages/tarwin/docs")

        DocMarkdown(#"""
        Demonstrated: Stable MAC, carrier, MTU; isolated two-NIC UDP, including [IPv6 with padding-only Hop-by-Hop and Destination Options](../tarwin-net/README.md); ARP/ND, SLAAC, active/passive TCP against libslirp.
        """#).docAttribute("tarwin.coverage.table", "hosted-qemu").docAttribute("tarwin.coverage.row", "1").docAttribute("tarwin.coverage.column", "demonstrated").docAttribute("tarwin.coverage.source-lines", "3049").docAttribute("tarwin.coverage.link-base", "tessera-packages/tarwin/docs")

        DocMarkdown(#"""
        Still unverified: Other IPv6 extension options, multi-queue/RSS, offloads, native guest bindings, full TCP conformance and physical line rate.
        """#).docAttribute("tarwin.coverage.table", "hosted-qemu").docAttribute("tarwin.coverage.row", "1").docAttribute("tarwin.coverage.column", "still-unverified").docAttribute("tarwin.coverage.source-lines", "3049")

        DocMarkdown("[virtio-gpu](../drivers/virtio/README.md)").docHeading(3).tocID("hosted-qemu-virtio-gpu").docAttribute("tarwin.coverage.table", "hosted-qemu").docAttribute("tarwin.coverage.row", "2").docAttribute("tarwin.coverage.column", "device").docAttribute("tarwin.coverage.source-lines", "3050").docAttribute("tarwin.coverage.link-base", "tessera-packages/tarwin/docs")

        DocMarkdown(#"""
        Demonstrated: Fenced 2D resource and backing lifecycle; every pixel of the captured QEMU scanout matches.
        """#).docAttribute("tarwin.coverage.table", "hosted-qemu").docAttribute("tarwin.coverage.row", "2").docAttribute("tarwin.coverage.column", "demonstrated").docAttribute("tarwin.coverage.source-lines", "3050")

        DocMarkdown(#"""
        Still unverified: 3D/Venus and live Metal/MosaicDisplay, native guest services, physical fences, presentation deadlines and bandwidth.
        """#).docAttribute("tarwin.coverage.table", "hosted-qemu").docAttribute("tarwin.coverage.row", "2").docAttribute("tarwin.coverage.column", "still-unverified").docAttribute("tarwin.coverage.source-lines", "3050")

        DocMarkdown("[virtio-input](../drivers/virtio/README.md)").docHeading(3).tocID("hosted-qemu-virtio-input").docAttribute("tarwin.coverage.table", "hosted-qemu").docAttribute("tarwin.coverage.row", "3").docAttribute("tarwin.coverage.column", "device").docAttribute("tarwin.coverage.source-lines", "3051").docAttribute("tarwin.coverage.link-base", "tessera-packages/tarwin/docs")

        DocMarkdown(#"""
        Demonstrated: Serialized ids/name/serial/absolute configuration decode, whole-record event/status queue validation, completion clamping, drain-before-release retirement, multi-buffer out-of-order completion ownership, fail-closed consumption of malformed used entries even with no live buffer, and deterministic device-response fuzzing of completion timing/content and pin ownership.
        """#).docAttribute("tarwin.coverage.table", "hosted-qemu").docAttribute("tarwin.coverage.row", "3").docAttribute("tarwin.coverage.column", "demonstrated").docAttribute("tarwin.coverage.source-lines", "3051")

        DocMarkdown(#"""
        Still unverified: QTest device-model execution, force-feedback upload, input subsystem and MosaicDisplay integration, physical interrupt, continuous watchdog-protected fuzz deployment and booted-guest evidence.
        """#).docAttribute("tarwin.coverage.table", "hosted-qemu").docAttribute("tarwin.coverage.row", "3").docAttribute("tarwin.coverage.column", "still-unverified").docAttribute("tarwin.coverage.source-lines", "3051")

        DocMarkdown("How to repeat host tests").docHeading(1).tocID("how-to-repeat-host-tests").docAttribute("tarwin.coverage.section", "how-to-repeat-host-tests").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "3053")

        DocMarkdown(#"""
        The [Mac presentation check](../conformance/metal-integration) runs the actual guest-driver encoder, TVMM grant and sequence checks, and the MosaicMetal hosted-backend render/blit executor on a Metal command queue. The bounded hosted pass also covers failure recovery and adversarial input: stale completions, out-of-order release, indeterminate or never-submitted commands, expired deadlines, GPU failure and drain timeout preserve exact lease ownership; malformed TMS1 wire input, wrong epoch, surface, source or dimensions, and source-target aliasing are rejected before pinning. All 3,072 BGRA8 pixels matched for each offscreen frame on the Apple paravirtual GPU, both in the original surface and in the separate compositor output. TMC1 phase 1 follows rendering; phase 2 comes from the completed offscreen copy in the I/O v5 Mosaic compositor. No display latch is inferred. In a second run, allocation-disabled debug kernels on Arm, x64 and RV64 emitted the commands and consumed both host receipts over a fixed-buffer monitor relay. The guest's driver checked that the frame became reusable only after release. These are real guest instructions and offscreen GPU work, not a signed W1 boot, native display service, physical scanout or W4/W11 acceptance.
        """#).docAttribute("tarwin.coverage.section", "how-to-repeat-host-tests").docAttribute("tarwin.coverage.item", "paragraph-1").docAttribute("tarwin.coverage.source-lines", "3055-3068").docAttribute("tarwin.coverage.link-base", "tessera-packages/tarwin/docs")

        DocMarkdown(#"""
        Arm and RV64 protection diagnostics also collect two successive CPU write epochs: a store faults on a write-protected RAM page, the monitor marks it dirty and retries at the original PC. Re-arming breaks the leaf mapping, waits for invalidation, installs the new access and waits again without dropping its original pin. Multi-CPU and device DMA tracking remain open.
        """#).docAttribute("tarwin.coverage.section", "how-to-repeat-host-tests").docAttribute("tarwin.coverage.item", "paragraph-2").docAttribute("tarwin.coverage.source-lines", "3070-3073")

        DocMarkdown(#"""
        The three-ISA emulator matrix is `swiftq run swift run --package-path conformance tarwin-qemu-matrix <tarwin-tree> <new-output-directory>`; it executes the freestanding QEMU diagnostics sequentially and writes machine-readable development rows, never acceptance evidence. From this directory's parent, run only the filtered tests for the change being evaluated (for example `swiftq run swift test --package-path conformance --filter AcceptanceTests`); full package runs belong to CI. Relevant packages include `tarwin-hv`, `tvmm`, `tarwin-probe`, `tarwin-probe/compiler`, `tarwin-trace`, `tarwin-trace/export`, `tarwin-trace/debug-image` and `conformance`. On the Mac, SwiftPM uses the shared generated TarwinSyscall library. With a Swift toolchain that includes Embedded standard libraries, run `SWIFTC=<swiftc> sh conformance/check-embedded.sh`; the script queues each compiler job through `swiftq`. This compiles the kernel module set in dependency order — syscall ABI, KCore, the target's architecture module, time, scheduler, objects, synchronization, memory management, boot/bootstrap, security/loader, task core, IPC, hypervisor, probe, trace/debug-image, device, block, network, GPU, power and TRFS — to freestanding objects for all three ISAs with heap allocation disabled. It does not link, boot or certify the kernel, or replace the Embedded Swift kernel profile. At validation on sequence 1653 this gate was **red** on every ISA. At the current validation TarwinMM compiles with allocation disabled for aarch64, x64 and rv64 in dependency order; it no longer blocks the debug-guest kernel diagnostics on that account. TarwinSecurity and TarwinLoader compile as complete allocation-free modules for aarch64, x64 and rv64 in their package gates. TarwinArchAarch64 now compiles as a complete allocation-free aarch64 module in the gate's exact dependency sequence. TarwinDevice now compiles as a complete allocation-free module for aarch64, x64 and rv64 with the gate's flags and dependency order, and its package gate (`tarwin-device/check-profile.sh`) holds the whole module to that (DV-091); firmware interpretation moved to `TarwinFirmware`, which allocates and is not in the gate (DV-092). The overall gate remains red on network conversion coverage, but no longer on `TcpConnection`'s admission. NET-113 closed that conversion: current `-no-allocations` diagnostics named real capture-box heap traffic in nested functions in `RssKey.hash` and `TcpConnection.nextDeadline`; both are capture-free, `TcpConnection` is in the compiled list, the shaped-list machinery is retired and the whole converted set compiles allocation-free for all three targets. NET-114 then put `TcpListener` in the same allocation-free compiled set by making promoted-connection memory a composition-supplied factory and moving hosted slab allocation outside the profile. The unconverted pump/worker owner graph, MPTCP pipe, Ethernet link and endpoint mailboxes still keep the complete network module out of the kernel profile. TRFS and TRFSBlock compile as complete allocation-free modules for the three targets in the gate's own dependency order, and `trfs/kernel/check-embedded.sh` holds TRFS and TRFSKernel to the same on all three ISAs. Modules depending on the unconverted network surfaces remain unverifiable where the gate cannot reach them.
        """#).docAttribute("tarwin.coverage.section", "how-to-repeat-host-tests").docAttribute("tarwin.coverage.item", "paragraph-3").docAttribute("tarwin.coverage.source-lines", "3075")

        DocMarkdown(#"""
        On Linux (Ubuntu 22.04, Swift 6.4.3, QEMU 6.2) the matrix passes the aarch64 stage-two and interrupt-timer rows and the x64 stage-two row with real emulator executions. Two environment-and-integration gaps remain visible there, neither inside the harness: the rv64 rows need the ratified hypervisor extension (`-cpu rv64,h=true`), which QEMU 6.2 exposes only as the experimental `x-h`; and the `kernel`-profile diagnostics do not compile because the debug-guest build omits the `RawLayout` and `-enable-builtin-module` feature gates the kernel packages require in their own manifests, independent of the remaining module compile failures above.
        """#).docAttribute("tarwin.coverage.section", "how-to-repeat-host-tests").docAttribute("tarwin.coverage.item", "paragraph-4").docAttribute("tarwin.coverage.source-lines", "3077")

        DocMarkdown(#"""
        In the debug package, only checksummed stop-query, captured-register and detach replies are tested; no live connection or arbitrary memory access is implied.
        """#).docAttribute("tarwin.coverage.section", "how-to-repeat-host-tests").docAttribute("tarwin.coverage.item", "paragraph-5").docAttribute("tarwin.coverage.source-lines", "3079")

        DocMarkdown("Required composition inputs").docHeading(1).tocID("required-composition-inputs").docAttribute("tarwin.coverage.section", "required-composition-inputs").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "3081")

        DocMarkdown(#"""
        The single-port virtio-console PCI model services both split queues. Its Mac tests submit RX and TX through the guest BAR, fill and release host-side buffers, and retry without a second guest kick. The on-target `tvmm.console` case requires actual bidirectional traffic between a booted guest and its grant-scoped host console under backpressure.
        """#).docAttribute("tarwin.coverage.section", "required-composition-inputs").docAttribute("tarwin.coverage.item", "paragraph-1").docAttribute("tarwin.coverage.source-lines", "3083")

        DocMarkdown(#"""
        Panic capture uses the physical CPU limit (4,096), not the guest vCPU limit. It preserves complete register banks and at least the top frame of each available stack before sharing the remaining space among deeper frames. If the mandatory data cannot fit in 1 MiB it leaves the last committed record intact. This was tested with frozen snapshots, not a physical warm reset.
        """#).docAttribute("tarwin.coverage.section", "required-composition-inputs").docAttribute("tarwin.coverage.item", "paragraph-2").docAttribute("tarwin.coverage.source-lines", "3085")
    }
}
