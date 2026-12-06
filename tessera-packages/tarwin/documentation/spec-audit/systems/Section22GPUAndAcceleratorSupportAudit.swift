import DocKit

/// Specification audit for §22, GPU and accelerator support. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 25973–26797.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§22 GPU and accelerator support — Partial", path: "tarwin/spec-audit/systems/22-gpu-and-accelerator-support")
enum Section22GPUAndAcceleratorSupportAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 25973–26797. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "25973-26797")
            .docAttribute("audit-source-sha256", "c91643a9176aaa9883cbfce5798f3c94ecdcdfc417dd18cd77385cf8b02e3f6a")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17350 (the change of 17350; read, not run), §22.2 and the hosted
          display boundary. The macOS scanout path now has a cross-process transport
          over an already accepted and authenticated XPC connection. Version-1
          dictionaries carry frame, presentation, mode, removal, timing and
          generation-seed messages; frame IOSurfaces must be bounded nonplanar BGRA8
          scanout geometry, malformed dictionaries are dropped before touching output
          or GPU state, missing or stale generations are discarded so backing drains,
          and connection loss discards exactly the driver frames still waiting for
          scanout acknowledgement. When the GPU refuses a mode as stale or replayed,
          the driver returns its generation seed and the scanout advances a live or
          replacement output beyond it before republishing the unchanged physical
          mode. This is hosted user-mode wire mechanism, not native display service,
          physical scanout or guest graphics acceptance. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "25975-25987")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16170; read, not run), §22.1. Device-local
          aperture registration, physical Memory object creation, kernel-object minting
          and koid publication are one serialized transaction: failure discards the
          unpublished identity, destroys the fresh object and releases or retains the
          exact span fail-closed before reuse. This removes a same-size substitution
          window in GPU memory publication, but hardware, native-provider and target
          execution composition remain untested here. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "25989-25995")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 16153 and 16161; read, not run), §22 with
          §24.3. Adreno KMetal discovery now carries exact device facts for the GMEM
          extent, counter width and placement evidence instead of treating the hardware
          as a generic renderer. tvmm's virtio-gpu stopped state now records the
          host-resource-free boundary, making snapshot ownership explicit where a host
          GPU resource can disappear independently of the device model. No physical
          Adreno/KMetal composition or guest graphics conformance ran. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "25997-26004")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15791, GP-085; read, not run), §22.1
          and §22.7. KMetal memory composition now validates the memory
          manager's exact object rather than a driver-restated one. System-memory
          publication resolves the Memory kernel object to its memory-manager
          handle, reads byte count and RAM/device-memory character from that
          object, requires the DMA span in memory-manager page units, treats an
          executable fetch as device-read DMA, and carries device plus slot epoch
          in a non-owning proof. Device-local memory is registered as exact
          `.physical`/`.mmioRange` Memory objects over the trusted aperture;
          CPU-visible BAR cache attributes are chosen at mapping time rather
          than frozen into the object proof
          (`tarwin-gpu/memory/Sources/TarwinGPUMemoryObjects`). Host tests only;
          no real GPU driver or device composition exercised the proof. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "26006-26019")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15757; read, not run), §22.9 and
          §24.3. `KMetalParavirtualMachineWireTests` now drives the W4 chain
          through the real paravirtual wire rather than direct object calls:
          the guest driver's control client probes and negotiates over
          exact-width MMIO, registers a surface lane, presents through the
          KMetal contract backend and rings the doorbell as a trapped 32-bit
          store; the machine-hosted `tessera.tvgpu` device binds the lane from
          those wire events, executes copied commands into readable pixels and
          returns the distinct release to the client
          (`tarwin-gpu/kmetal-driver/Tests/TarwinKMetalTests/ParavirtualMachineWire.swift`).
          This is end-to-end host wire evidence, not execution on a GPU or a
          linked kernel. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "26021-26032")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15376; read, not run), §22.4 and
          §22.5. Shared-virtual user queues now validate power-of-two 64..65,536
          rings with 64/128-byte slots, separate submission from completion use,
          carry exact Memory/DmaBuffer/IOMMU or CPU-visible aperture proofs,
          require submission doorbells and expire with ring/context/process/slot
          epochs (`tarwin-gpu/Sources/TarwinGPU/UserQueue.swift:1` to `:88`,
          `:200` to `:259`). No production GPU driver composition was found
          publishing such a queue. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "26035-26042")

        DocMarkdown(#"""
        Folded at 15319 (the change of 15271, GP-082; read, not run), §22.8
          and §22.10. A valid command that reaches a negotiated `tessera.tvgpu`
          lane before any surface registration is no longer queued for
          reinterpretation: `TvGpuPreSurfaceServiceLane` copies at most the oldest
          exact command, never executes it, publishes or retains one terminal
          failure receipt naming its epoch/serial/surface, and consumes no further
          command; malformed ring bytes or doorbell violations are transport or
          protocol corruption, while reset/power-down preserve exactly-once
          ownership (`drivers/tvgpu/Sources/TvGpuGuest/PreSurfaceService.swift:1`
          to `:23`, `:94` to `:126`, `:149` to `:187`). `LaneBinding` opens this
          terminal lane only for the pre-surface case. This sharpens failure
          semantics but remains device-model mechanism with host evidence, not a
          KMetal conformance composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "26044-26056")

        DocMarkdown(#"""
        Folded at 15225 (the change of 15134; read, not run), §22.8 to
          §22.10 and §22.12. A tvgpu service lane can now rebind to a fresh live
          surface registration without ending the lane: the new backing must be
          exact device-visible memory, disjoint from command/completion scratch
          and counters, and is validated before `rebindSurface`; rings, doorbell,
          interrupt and serial generation survive the rebind
          (`drivers/tvgpu/Sources/TvGpuGuest/LaneBinding.swift:48` to `:80`,
          `:162` to `:185`). This addresses recovery/reconfiguration mechanics
          without weakening the §22.8 rule that geometry never comes from mutable
          ring bytes. It remains guest-driver mechanism with host tests and a
          scale benchmark, not a completed KMetal presentation conformance run.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "26059-26070")

        DocMarkdown(#"""
        Folded at 14948 (the change of 14927, GP-080; read, not run): the host
          binding of a live `tessera.tvgpu` lane resolves only exact byte spans
          from the machine memory resolver — never a larger allocation silently
          sliced — and where registered image backing is larger than the tightly
          packed linear BGRA8 image, only the first `width * height * 4` bytes are
          the image and later bytes are owned padding, not pixels. GP-079's
          transport-memory ownership evaluation is rewritten in the same change as
          exact half-open guest-physical spans across both rings and every live
          image backing, completed before any ring byte is zeroed. This is the
          service-memory half of the tvgpu device interface of GP-074/GP-075; the
          standing gap that neither kernel names a type of the section is
          unchanged. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "26072-26083")

        DocMarkdown(#"""
        Folded at 14593 (the change of 14588, GP-079; the focused device-interface
          test run here, 1 passed), §22.12 with §22.8 rule 5. `TvGpuDeviceInterface`
          now evaluates transport-memory ownership before publication or ring
          zeroing: a negotiation ring may not overlap any live, quarantined or
          draining lane's rings or registered image backing, and image backing may
          not overlap ring memory or another lane's backing
          (`drivers/tvgpu/Sources/TvGpuGuest/DeviceInterface.swift:473` to `:482`).
          The ownership refusal happens before zeroing, so a refused negotiation
          cannot corrupt memory it failed to claim; same-lane aliases remain
          admissible while blit source/destination disjointness remains a command
          admission rule (`drivers/tvgpu/Tests/TvGpuGuestTests/DeviceInterface.swift:367`
          to `:417`). This implements the ownership clauses of
          `tarwin-gpu/MosaicDisplay.md:222` to `:225` and `:263` to `:267` in host
          package form. **Standing gaps:** no hosting machine or tvmm composition
          exposes the register file, lane interrupts or DTSpec inventory, and this
          is not a booted-guest W4 result. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "26086-26101")

        DocMarkdown(#"""
        Folded at 13808 (the changes of 13753 and 13803, GP-076; tests run here),
          §22.12. `TvGpuDeviceInterface`
          (`drivers/tvgpu/Sources/TvGpuGuest/DeviceInterface.swift:77` to `:123`)
          is now an implementation of the documented `tessera.tvgpu` register file:
          exact control-page widths and alignments, atomic lane negotiation with
          validated disjoint ring memory zeroed before publication, fresh lane
          epochs, doorbell routing only for live lanes, exact image registration
          and retirement, quarantine, drain-gated teardown and per-lane storage
          owned by the caller. The change of 13803 makes a store of 3 register the
          lane's one presentation surface and refuses a second live surface
          (`DeviceInterface.swift:456` to `:505`), matching the contract now stated
          in `tarwin-gpu/MosaicDisplay.md`. Run here: `nice -n 10 swift test -j 2
          --filter DeviceInterface` in `drivers/tvgpu`, 16 tests passed.
          **Gaps:** the register file is not composed by tvmm or another hosting
          machine, no DTSpec-described machine device is discovered, live lanes are
          not yet bound to `TvGpuDeviceServiceLane` instances with interrupts, and
          the evidence is host tests plus a scale benchmark. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "26103-26119")

        DocMarkdown(#"""
        Folded at 13659 (the change of 13607, GP-074/GP-075; read, not run),
          §22.12's otherwise undefined device boundary. `tarwin-gpu/MosaicDisplay.md`
          now states the `tessera.tvgpu` device interface: a DTSpec-described
          memory-mapped platform device, never virtio or PCI, with page 0 as the
          control page, one trapped doorbell page in each lane's 64 KiB slot, exact
          naturally aligned accesses, one completion interrupt per lane, atomic
          whole-request lane negotiation and atomic image registration/retirement.
          Ring bytes remain client memory, refusal leaves a lane idle and rebindable,
          and reset/quarantine drain before reuse. **Gap:** this is contract and
          decision evidence only — no implementation outside the document yet names
          `TVG1`, `LANE_SELECT` or the request registers, so the existing
          shared-memory ring and KMetal paravirtual evidence still has no discovered
          machine device beneath it. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "26121-26133")

        DocMarkdown(#"""
        Folded at 13072 (the changes of 13004 and 13065, GP-071; read, not
          run), §22.7 rules 3 and 4. `KMetalBufferAccess.permitted`
          (`tarwin-gpu/kmetal-driver/Sources/TarwinKMetal/Buffer.swift:13`)
          rejects a translation that is both device-writable and executable and
          now requires device-read access wherever device execution is claimed,
          as the rule's fetch direction requires. `KMetalTextureTable`
          (`tarwin-gpu/kmetal-driver/Sources/TarwinKMetal/Texture.swift`) carries
          exact dimensions, layer and mip counts, sample count, nonzero family
          format/layout tokens, compression metadata and the seven explicit usage
          bits; creation validates the usage mask against the context's operation
          classes and use is refused when the object's usage set lacks it.
          **Gaps:** format, layout, compression and family support remain the
          hardware family's validation boundary, no hardware family or composed
          kernel driver is proven here, and the table is still package/host
          evidence rather than a device epoch running under Tarwin.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "26135-26149")

        DocMarkdown(#"""
        §22.1: `tarwin-gpu/Sources/TarwinGPU/Memory.swift:40`. §22.2:
          `FenceObject.swift:12`. §22.3: `Doorbell.swift:2`,
          `tarwin-device/Sources/TarwinDevice/DoorbellCall.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "26150-26152")

        DocMarkdown(#"""
        §22.4: fence waits carry the waiter's priority into a per-timeline heap
          and donate the maximum to the driver's completion threads
          (`Timeline.swift`, `FenceObject.swift`); presentation deadlines become
          work-interval deadlines (`Presentation.swift`). Ember.md contract pieces
          the kernel side owns: output protection (`OutputProtection.swift`),
          program admission (`Program.swift`), recovery and epochs
          (`Recovery.swift`), counter access, capture and debugging rules
          (`Observability.swift`, GP-042), shared virtual addressing admission
          and retirement order (`SharedVirtual.swift`, GP-043).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "26153-26161")

        DocMarkdown(#"""
        §22.1 with §13.9 and Appendix A.2: `AddressReservation.swift` (GP-048)
          draws where a process GPU address space sits, one of 2^24 positions in
          `2^46` to `2^47 − 2^36`, and keeps one process's reservations apart;
          `AddressReservationScaleBenchmark.swift` holds reserve and release flat
          beside 16,384 reservations. Host tests, and `gpu.address-spaces` on the
          three QEMU machines with fixed words in place of a generator.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "26162-26167")

        DocMarkdown(#"""
        §22.2 system calls: `tarwin-gpu/Sources/TarwinGPU/FenceCalls.swift`
          (GP-047). `FenceCalls` decodes `Fence.wait` and `Fence.signal` in register
          form; `KernelFences` holds the fences in pinned storage and
          `KernelFenceContext` blocks the calling thread until its value is
          signalled, its wait cancelled or the driver's slot revoked. Host tests
          (`tests/TarwinGPUTests/FenceCalls.swift`) run it with sleeping threads
          and the real handle table; `FenceCallsScaleBenchmark.swift` holds the
          call, lifetime and revocation costs flat beside 4,096 fences.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "26168-26175")

        DocMarkdown(#"""
        Narrowed by GP-049: `tarwin-gpu/gpu-kernel` (`TarwinGPUKernel`) joins
          the fence pool to the native call context and the device slots.
          `KernelFenceSpace` (`Sources/TarwinGPUKernel/KernelFenceSpace.swift`)
          conforms `FenceMachine` to the kernel's `CallMachine` (waits sleep in
          the object space's address wait table, lookups run in its read epoch),
          ties a slot's fences to its lease and revokes them by group;
          `KernelGpuFenceContext.createFence`
          (`Sources/TarwinGPUKernel/KernelFenceContext.swift`) makes a fence for
          the holder of a `DeviceSlot` over a pinned word of a Memory object.
          Verified by `gpu-kernel/Tests/TarwinGPUKernelTests/FenceSpaceTests.swift`
          (sleeping threads over the real task, handle, device and wait tables;
          `Cancelled` on a stop, `DeviceLost` on slot close and surprise removal,
          donation, reclamation) and `FenceSpaceBenchmarkTests.swift` (flat beside
          4,000 fences on 4,000 slots); `gpu-kernel/check-embedded.sh` compiles it
          without allocation for the three targets.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "26176-26190")

        DocMarkdown(#"""
        Narrowed by GP-053: `tarwin-gpu/gpu-donation` (`TarwinGPUDonation`,
          `Sources/TarwinGPUDonation/FenceDonation.swift`) is the section 22.4
          half of `FenceCallMachine`: `FenceDonation.donate` and `addWorker`
          answer `donate(fence:group:priority:)` and
          `completionThread(group:register:)`, and the floor a group's fences
          lend reaches the scheduler through the wait-donation graph
          (`lending(_:)`), so it also crosses a lock a completion thread waits
          for. `KernelGpuFenceContext.setCompletionThread` is the driver's entry.
          Verified by `gpu-donation/Tests/TarwinGPUDonationTests` over
          `SchedulerHeart` and the real `WaitDonation` (a randomized run against a
          reference model; flat beside 16,384 devices),
          `gpu-kernel/Tests/TarwinGPUKernelTests/FenceSpaceTests.swift` (the group
          a donation names, registration and its refusals) and
          `gpu-donation/check-embedded.sh`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "26191-26204")

        DocMarkdown(#"""
        Narrowed by GP-055: `tarwin-gpu/gpu-memory` (`TarwinGPUMemory`,
          `Sources/TarwinGPUMemory/FenceWordPins.swift`) is the memory half of
          `FenceCallMachine`: `FenceWordPins.pin` answers `pinFenceWord` over a
          `MemoryComposition` of `tarwin-mm` (the page made resident, the
          object's own and pinned; the word's kernel address inside frame
          memory) and `release` answers `unpinFenceWord` from any context, the
          unpinning itself done by the memory worker's `drain`. Verified by
          `gpu-memory/Tests/TarwinGPUMemoryTests/FenceWordPinTests.swift` over
          the real `MemoryObjectSpace` and `MemoryComposition` (the kernel's word
          is the word the object reads; decommit and destruction refused while
          pinned; a retired object destroyed after the drain; a clone's frame not
          written; refusals leave nothing pinned; releases from eight threads
          each drained once), `FenceWordPinBenchmarkTests.swift` (flat beside
          8,192 pins) and `gpu-memory/check-embedded.sh`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "26205-26218")

        DocMarkdown(#"""
        Gap: no kernel image registers `FenceCalls` over `KernelGpuFenceContext`
          in its dispatcher yet, and none implements `FenceCallMachine`: nothing
          composes `FenceDonation` with a kernel's scheduler or `FenceWordPins`
          with its memory worker. `createFence` and `setCompletionThread` have no call number
          (the private call bank has no such calls), so nothing in user mode
          reaches them.
          `GpuRecoveryEvidence` (`Recovery.swift`) is implemented only by host
          tests.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "26219-26226")

        DocMarkdown(#"""
        Evidence on a target: `conformance/check-gpu-guest.sh` boots the
          conformance guest on the aarch64, x64 and rv64 QEMU machines and runs
          memory charging, the device-local aperture, fences (waiters on other
          processors, donation, cancellation, removal), GPU address spaces, the
          user-mode queue pair across two processors with a corrupted producer
          position, presentation deadlines, and Ember presenting through the
          paravirtual GPU with the device model and compositor path on a second
          processor. Emulator evidence only. `gpu.fences` also makes the two
          system calls through `FenceCalls` with the callers blocked on other
          processors: success at the value and not before, Cancelled, DeviceLost
          on slot revocation, donation, and destruction with the last handle. The
          waiters there are processors parked in the call, not threads of a
          kernel scheduler.
          `gpu.doorbell-revocation` runs on the aarch64, rv64 and x64 machines
          (`conformance/guest/Sources/GuestCases/GpuDoorbell.swift`, GP-046,
          GP-057, GP-058): the image hosts a kernel (EL1, VS-mode, CPL 0 of an SVM
          guest) and a client (EL0, VU-mode, CPL 3) under a second-stage
          translation (`ArmStageTwo`, Sv48x4 or nested-paging `GuestRadixTables`)
          that leaves the doorbell page unbacked, and hands each access to
          `TvGpuDoorbellPage`. The rv64 machine of that plan has the hypervisor
          extension turned on and the x64 machine is an emulated processor with
          SVM and nested paging (`conformance/check-gpu-guest.sh`). The client's
          leaf is the one `armUserPageCached`, `rvUserPageCached` or
          `x64UserPageCached` makes, the grant goes through `DoorbellEnforcement`,
          `grantDoorbell` and `DoorbellMappings`, and the kernel's own exception
          state shows stores completing, loads and fetches faulting, and a
          fault of the client's own translation with nothing reaching the device
          after `DoorbellMappings.revoke`. Gap: the x64 evidence is QEMU's
          emulation of SVM; no Intel VMX machine and no hardware run.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "26227-26255")

        DocMarkdown(#"""
        §22.3 attributes: `tarwin-gpu/Sources/TarwinGPU/Doorbell.swift`
          (`DoorbellEnforcement`, GP-044). No supported instruction set can make a
          native process's page store-only, so ordinary device memory is refused as
          a doorbell and only a page trapped by a device model that faults loads
          and fetches is granted; the paravirtual GPU's doorbell page is specified
          that way (`drivers/tvgpu/Sources/TvGpuGuest/Doorbell.swift`, GP-045).
          Gap: outside the conformance guest's aarch64 and rv64 case no architecture port or
          VM hook consults the decision yet, and tvmm does not yet expose the
          paravirtual doorbell page to a guest.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "26256-26264")

        DocMarkdown(#"""
        §22.3 over the native call context (GP-052):
          `tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelDoorbellContext.swift`
          (`KernelGpuDoorbellContext`, the context of `DoorbellGrantCall` for
          `MmioRange.grantDoorbell`) and `KernelDoorbellSpace.swift` (the grant
          records). "Only pages the driver designates": the page must be one
          `DoorbellCallMachine.doorbellBacking` reports, else AccessDenied. "The
          range is one page": a whole register page inside the range's aperture,
          else InvalidArgument. "Records the grant so it is revoked with the
          driver's slot": `revoke(group:)`, called from `GroupTeardown.revokeMaps`,
          unmaps every grant of the group and holds the teardown until each is
          unmapped. Verified by
          `gpu-kernel/Tests/TarwinGPUKernelTests/DoorbellSpaceTests.swift` over the
          real task, handle and device tables (slot close, surprise removal, an
          unmapping that is not finished, a second lease, a handle in another
          process, client withdrawal) and `DoorbellSpaceBenchmarkTests.swift` (flat
          beside 4,000 grants on 4,000 slots); `check-embedded.sh` compiles it
          without allocation for the three targets. Gap: no kernel image registers
          the provider or implements `DoorbellCallMachine`; the mapping and
          unmapping of the page and the designation exist only in the host tests'
          machine.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "26265-26284")

        DocMarkdown(#"""
        Re-read clause by clause at 2707. Who calls what: outside its own
          tests, `TarwinGPU` is imported by the conformance guest
          (`conformance/guest/Sources/GuestCases/Gpu.swift`, `GpuDoorbell.swift`)
          and by the hosted drivers (`drivers/metal-gpu`, `drivers/mac-display`).
          It is in the module list of the kernel image
          (`tessera/build/tarwin-kernel/build-kernel.sh:123`), but no source of
          `TarwinKernel` names a type of it, so `GpuFootprint`,
          `DeviceMemoryTable`, `GpuAddressReservations`, `PresentationQueue` and
          `KernelFences` run only in the guest cases and host tests.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "26286-26294")

        DocMarkdown(#"""
        §22.1 rule 1 ("which the driver maps into client processes (for
          CPU access through resizable BARs) on Ember's request"): implemented
          for the native call context by `KernelDeviceMemorySpace` and
          `KernelGpuMemoryContext`
          (`tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelDeviceMemorySpace.swift`,
          `KernelDeviceMemoryContext.swift`; GP-054): a driver describes whole
          pages of a memory aperture of its slot for a client, the bytes are
          charged to that client (rule 2) through
          `DeviceMemoryCallMachine.chargeDeviceMemory`, and the memory is mapped
          into client processes and unmapped with the slot (§19.6 step 1) or the
          client. Tests: `DeviceMemorySpaceTests`,
          `DeviceMemorySpaceBenchmarkTests`, which reach the operations by
          their call numbers (bank `0x10500`, GP-060; `DriverCallTests` for the
          decoding). Gap: no kernel image implements
          `DeviceMemoryCallMachine`, so the footprint (§13.13; its ledger over
          the job tree is `KernelGpuFootprints`, GP-059) and the client
          address space are reached only in host tests. The portable
          `DeviceMemoryTable.mapCpu`
          (`tarwin-gpu/Sources/TarwinGPU/DeviceMemory.swift:242`) still hands
          its mapping to a platform callback the guest cases supply.
          §19.3 had forbidden the sharing that this rule requires; corrected
          (TW-036).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "26295-26316")

        DocMarkdown(#"""
        §22.1 rule 2 and §22.3 with TW-037 ("DeviceKit passes it without
          `Manage` or `Inspect` ..., and the kernel requires neither"): closed by
          GP-050. `GpuFootprint.charge` (`tarwin-gpu/Sources/TarwinGPU/Memory.swift`)
          and `DoorbellMappings.grant`
          (`tarwin-device/Sources/TarwinDevice/DoorbellMappings.swift`) had both
          resolved the client's `Process` handle with `need: TarwinRights.manage`;
          they now ask no right and check that the handle is live and names the
          process. Verified by
          `tarwin-gpu/tests/TarwinGPUTests/Memory.swift`
          (`testOnlyLiveHandleForLedgerOwnerCanChargeAndNeedsNoRight`),
          `tarwin-device/tests/TarwinDeviceTests/DoorbellMappings.swift` and
          `DoorbellCall.swift`, with handles that carry no rights; the guest case
          `gpu.doorbell-revocation` grants with such a handle too.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "26317-26329")

        DocMarkdown(#"""
        §22.2 ("a 64-bit value in memory visible to CPUs and devices"):
          `FenceObject` and `KernelFences.create` take the word's address from
          their caller and store the initial value before a handle exists. In the
          native kernel the word is one of a Memory object, pinned by
          `FenceWordPins` (GP-055), so every mapping of that object, the driver's
          and a client's read-only one, reads what the kernel signals; mapping
          the object into a client and programming its address into the device
          are the driver's ordinary Memory and DMA calls. "Fences can be exported to other processes": a handle derived with
          fewer rights reaches the same timeline
          (`tests/TarwinGPUTests/FenceObject.swift:30`), and the fence handles of
          `tests/TarwinGPUTests/FenceCalls.swift` carry `Transfer`. The trace
          event of §28.2 for a fence signal leaves the pool through
          `FenceMachine.signaled(fence:value:)` and, in the native kernel,
          `FenceCallMachine.fenceSignaled(fence:value:)` (GP-051): once per
          `Fence.signal` that advanced the timeline, with the fence's KOID and the
          value. Verified by `tests/TarwinGPUTests/FenceCalls.swift`,
          `gpu-kernel/Tests/TarwinGPUKernelTests/FenceSpaceTests.swift` and the
          guest case `gpu.fences`. Gap: no kernel image implements
          `FenceCallMachine`, so nothing yet passes the event to
          `KernelObserver.fenceSignal` (see §28).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "26330-26349")

        DocMarkdown(#"""
        §22.4 ("presentation deadlines ... are passed to the driver as
          work-interval deadlines"): `PresentationQueue` (`Presentation.swift`)
          owns a `TarwinSched.WorkInterval` and sets each frame's deadline on it;
          it is built by the guest case `gpu.presentation-deadline` and the tests
          only.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "26350-26354")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 6045 (read;
          `DoorbellSpaceTests`, `FenceSpaceTests` and `DeviceMemorySpaceTests`
          of `tarwin-gpu/gpu-kernel` run here, 48 tests passed; the guest cases
          were not rerun). Status stays Partial. No change to `tarwin-gpu` has
          landed since GP-054 (5740), so what follows is about who calls it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "26356-26360")

        DocMarkdown(#"""
        Who calls what now. `TarwinGPU` is imported, outside its own
            packages and tests, by the conformance guest
            (`conformance/guest/Sources/GuestCases/Gpu.swift`,
            `GpuDoorbell.swift`), the hosted drivers (`drivers/metal-gpu`,
            `drivers/mac-display`), the macOS host application
            (`apps/tessera-mac/Sources/TesseraHostKit/PreviewGPU.swift`, for the
            presentation result only) and the trace sites
            (`tarwin-trace/observe/Sources/TarwinObserveSites/KernelPathSites.swift:1`).
            `TarwinGPUKernel` and `TarwinGPUDonation` are imported by nothing
            but their own tests. The linked kernel still lists
            `tarwin-gpu/Sources/TarwinGPU` among its modules
            (`tessera/build/tarwin-kernel/build-kernel.sh:152`; `gpu-kernel`
            and `gpu-donation` are not listed) and no source of `TarwinKernel`
            names a fence, a doorbell or a GPU type; the hosted kernel
            (`tessera/build/tarwin-hosted`) has none either. So the 2707
            finding stands for both kernels: every rule of this section runs in
            the guest cases and host tests only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "26361-26377")

        DocMarkdown(#"""
        The three calls of this section (`Fence.signal` 65802, `Fence.wait`
            65803, `MmioRange.grantDoorbell` 65805,
            `tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:172`, `:173`,
            `:175`) have their user side in LibTessera
            (`libtessera/Sources/LibTesseraNative/DeviceKit.swift:216`, `:245`,
            `:252`), tested against `FenceCalls` and `DoorbellGrantCall` over
            contexts the tests supply
            (`libtessera/Tests/LibTesseraNativeTests/DeviceKernelTests.swift:211`,
            `:253`). **Gap:** none of the three is among the 35 calls the
            on-target System calls suite serves
            (`conformance/syscall-boundary.tsv` has no row for them; section
            34's entry of AC-041), and `gpu.fences` enters `FenceCalls` from
            the guest image, not through a trap from user mode.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "26378-26390")

        DocMarkdown(#"""
        §22.1 rule 1 ("allocate system memory for GPUs as Memory objects
            and map them into devices through `DmaBuffer`s"):
            `GpuAllocation.validateSystemBinding`
            (`tarwin-gpu/Sources/TarwinGPU/Memory.swift:152`) checks one
            Memory, DmaBuffer and IommuDomain composition against
            `GpuSystemMemoryMappingFacts` (`:17`), which its comment says are
            "read from a live DMA mapping by the device registry". **Gap:** no
            source of `tarwin-device` builds those facts; the only
            constructions are the guest case
            (`conformance/guest/Sources/GuestCases/Gpu.swift:162`) and the
            tests, from values they choose, so nothing ties a GPU allocation to
            a `DmaBuffer` the kernel's `DmaBuffer.create` made.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "26391-26402")

        DocMarkdown(#"""
        §22.1 rule 2 ("charged to that process's footprint (section
            13.13)"): `GpuFootprint.charge` (`Memory.swift:190`) adds the bytes
            to the job tree's record of the process
            (`tarwin-object/Sources/TarwinObject/JobTree.swift:667`,
            `resizeFootprint`), which is where a job's memory limit is
            enforced, and takes the process's other memory as an argument
            (`nonGpu`). **Gap:** `GpuFootprint` is constructed by the guest
            cases and tests only; no other source calls `resizeFootprint`; and
            the one function that sums a GPU term into a process's footprint,
            `processFootprint(... gpuBytes:)`
            (`tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1563`), has no
            caller (section 13's entry on §13.13). For the native call
            context the footprint now has an owner, `KernelGpuFootprints`
            (`tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelGpuFootprints.swift`,
            GP-059): it holds each process's GPU bytes and the memory
            package's bytes and sets their sum with
            `KernelTaskSpace.setFootprint`, answers
            `DeviceMemoryCallMachine.chargeDeviceMemory` and
            `releaseDeviceMemory`, and supplies `gpuBytes(of:)` for
            `processFootprint`. Tests: `GpuFootprintsTests` (a real job limit,
            termination, a random history against a model, two writers at
            once), `GpuFootprintsBenchmarkTests`, and `DeviceMemorySpaceTests`
            now charge through it. **Still a gap:** it is constructed by the
            package's tests only; no kernel image holds one, `tarwin-mm` does
            not call `setMemoryBytes`, and `ProcessInfo` does not read it. The
            hosted kernel's
            footprint (`tessera/build/tarwin-hosted/Sources/TarwindKernel/MemoryFootprint.swift`)
            has no GPU term. So no reader of a footprint (`ProcessInfo`, the
            pressure policy of §13.10) sees GPU memory in any kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "26403-26431")

        DocMarkdown(#"""
        §22.1 rule 3 ("for shared virtual addressing they use the
            process's page tables (section 13.12)"): the admission and the
            retirement order exist (`SharedVirtual.swift`, `AddressSpace.swift`,
            GP-043), and `GpuSharedVirtualSpace`
            (`tarwin-gpu/gpu-memory/Sources/TarwinGPUMemory/SharedVirtualSpace.swift`,
            GP-056) joins them to a PASID of `tarwin-device`'s `SvaDomain` and
            to `tarwin-mm`'s `SharedVirtualAddressingTable`: it binds the
            process's page tables, admits a range from the mapping the
            process's `UserAddressSpace` holds at the address (not from stated
            facts), turns device page requests into the memory manager's, and
            runs one retirement over both orders. Tested over the real domain,
            address space, object space and binding table
            (`gpu-memory/Tests/TarwinGPUMemoryTests/SharedVirtualSpaceTests.swift`),
            with a scale benchmark, and compiled without allocation for the
            three targets (`gpu-memory/check-embedded.sh`). **Gap:** no kernel
            image constructs a `GpuSharedVirtualSpace`; no architecture port
            implements `GpuSharedVirtualHardware` (the IOMMU's attach and the
            six retirement steps); no call binds a PASID (open question 29);
            there is no on-target case.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "26432-26450")

        DocMarkdown(#"""
        §22.2 ("Ember's shared events are fences"): Ember's client-side
            shared event is a value of its own
            (`ember/Sources/Ember/SharedEvent.swift:17`; its comment has the
            exported event be "a Tarwin fence that the driver's completion
            handling signals"). No source under `ember/Sources` imports
            `TarwinGPU` or makes a `Fence`; the paravirtual presentation that
            signals a fence is a test (`ember/Tests/EmberTests/ParavirtualPresentation.swift`).
            Since GP-061 a presentation queue's event is exported through
            `EmberExportedPresentation` (`ember/Sources/Ember/SharedEvent.swift`)
            and the fence is `EmberTarwinFence`
            (`ember/ember-tarwin/Sources/EmberTarwin/EventFence.swift`), made with
            `Fence.create` (GP-060). `ExportedEventTests` (`tarwin-gpu/gpu-kernel`)
            runs a queue against the kernel's fence space: a client holding the
            fence with Wait alone wakes on exactly the frame's completion or
            failure. What stands: the paravirtual driver's process does not make
            the fence in any image, because no kernel image registers the fence
            providers.
            The trace sites now turn a signal's reply into the event of §28.2
            (`KernelPathSites.swift:59`: only a reply that advanced the
            timeline is recorded); its callers are its tests, so the 2707 gap
            (nothing passes a signal to `KernelObserver.fenceSignal`) stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "26451-26471")

        DocMarkdown(#"""
        §22.3: `MmioRange.grantDoorbell` has two native contexts, as
            section 19's entry of DV-101 records: `KernelGpuDoorbellContext`
            (GP-052, above) and `KernelDeviceContext`
            (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceDoorbells.swift:12`,
            with `DeviceDoorbellHardware`, `DeviceDoorbells.swift:7`). They
            differ in how they answer this section: the first asks the machine
            what stands behind the page (`doorbellBacking`) and decides
            write-only itself with `DoorbellEnforcement.decide`
            (`tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelDoorbellContext.swift:95`;
            the decision is `tarwin-gpu/Sources/TarwinGPU/Doorbell.swift:87`);
            the second asks `designates` and leaves the attributes to the
            hardware's `install`, which by its contract refuses where it cannot
            enforce them, so there the decision of GP-044 is each
            composition's to make again. No composition registers either
            context; `DoorbellCallMachine` is conformed to by the tests' machine
            alone, `DeviceDoorbellHardware` by `NoDeviceDoorbells` and the test
            board.
            **Specification corrected (TW-048):** §22.3 required a write-only
            mapping and did not say what a kernel does where no translation is
            store-only, which GP-044 found is every native process on the three
            architectures; it now has the kernel refuse the grant there, as
            Ember.md §29.4 already did, and names never-executable.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "26472-26493")

        DocMarkdown(#"""
        §22.4: unchanged. `FenceDonation` (GP-053) and `PresentationQueue`
            are composed with a scheduler by tests and the guest cases only;
            the waiters of `gpu.fences` are processors parked in the call.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "26494-26496")

        DocMarkdown(#"""
        **Corrected at 9368 (TW-050): the GPU driver contract is KMetal's,
          not Ember's.** By direction of the project's owner, every reference
          of §22 (and of §1.2, §4.2, §9.5, §10.4, §12.4, §13.9, §13.12,
          §24.3, §25.4, §28.1, §34.1, §36.2 and A.2) to Ember or to a section of
          `Ember.md` now names KMetal or states the rule itself: §22.1 rule 1
          ("on KMetal's request"), rule 3 ("a KMetal allocation's GPU address
          comes from the driver's allocator"), §22.2 ("KMetal's shared events
          (`MTLSharedEvent`) are fences"), §22.3 (the refusal of a doorbell
          grant stands without its citation), §22.4 ("the time a KMetal
          drawable is to be presented"). Wherever an entry of this ledger
          written before 9368 quotes §22 with "Ember" in it, the quotation is
          of the text as it then stood. What main implements against the
          corrected text:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "26497-26509")

        DocMarkdown(#"""
        The kernel side (`tarwin-gpu`, its `gpu-kernel` providers,
            `drivers/tvgpu`) names no API above it and is unaffected: every
            status of this section stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "26510-26512")

        DocMarkdown(#"""
        Above it, the only user of §22 on main is still Ember: the
            package `tessera-packages/ember` and `ember/ember-tarwin`'s fence
            (GP-061, the change of 9333). That code is written against
            `Ember.md`, which is now superseded.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "26513-26516")

        DocMarkdown(#"""
        **Gap.** KMetal does not use §22. Its one hardware family has a
            Tarwin adapter
            (`kios/KMetal/Sources/KMetal/Driver/Hardware/Adreno/Kernel/Tarwin/`,
            three files behind the protocol `AdrenoTarwinProvider`,
            `AdrenoTarwinProvider.swift:84`) that imports no Tarwin or
            DeviceKit module, and `kios/KMetal/Drivers/README.md` has the
            adapter "unassigned until staffed". No KMetal source makes a
            `Fence`, takes a doorbell grant or maps a `DmaBuffer`; the
            rows of §34.1 and §36.2 that now read "KMetal presentation
            on the paravirtual GPU" and "KMetal on the paravirtual GPU" have
            nothing behind them, where the Ember rows had a test
            (`ember/Tests/EmberTests/ParavirtualPresentation.swift`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "26517-26528")

        DocMarkdown(#"""
        The entitlement names `tessera.ember.*` are unchanged in the text
            and in `tarwin-security` (open question 45).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "26529-26530")

        DocMarkdown(#"""
        The status stays Partial.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "26531-26531")

        DocMarkdown(#"""
        Read at 9418: the sentences above on GP-061 (written by the change
          of 9333) were compared with their sources and stand:
          `EmberExportedPresentation` (`ember/Sources/Ember/SharedEvent.swift`),
          `EmberTarwinFence` (`ember/ember-tarwin/Sources/EmberTarwin/EventFence.swift`)
          and `ExportedEventTests` (`tarwin-gpu/gpu-kernel`) exist as cited.
          The change landed before TW-050 (9406): what it adds is on the Ember
          side, which that correction supersedes, and the kernel's fence it
          runs against is unaffected.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "26532-26539")

        DocMarkdown(#"""
        Folded at 9598 (FZ-030, the change of 9525; read, not run), §22.1 with §13.9 and
          Appendix A.2. A fuzz target, `gpu-memory`
          (`conformance/fuzz/Sources/GpuFuzz/GpuMemoryFuzz.swift`, with
          `GpuMemoryModel.swift`, `GpuScript.swift` and `GpuSeeds.swift`),
          plays a driver and its client asking for one process's GPU memory
          and judges every answer against a model written from the three
          sections, not from `tarwin-gpu`. Its tests are
          `tests/GpuFuzzTests/GpuMemoryFuzzTests.swift` (three). Host evidence
          only; the target's README row lists no open finding for it
          (`conformance/fuzz/README.md:38`). It changes no status.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "26540-26549")

        DocMarkdown(#"""
        Folded at 9959 (GP-062; read; `TarwinKMetalTests` run here, 20
          passed, and `KMetalTarwinFenceTests`, 1 passed), the
          correction of 9368 followed by the packages. The package
          `tessera-packages/ember` is gone; its sources are
          `tarwin-gpu/kmetal-driver` (modules `TarwinKMetal` and
          `TarwinKMetalTvGpu`; types `KMetalContext`, `KMetalTextureTable`,
          `KMetalSharedEvent`, `KMetalPresentationQueue`,
          `KMetalPresentationBackend`, `KMetalExportedPresentation`,
          `KMetalEventFence`, `KMetalTvGpuPresentation`) and
          `ember/ember-tarwin` is `kmetal-driver/tarwin-fence` (module
          `TarwinKMetalFence`, type `KMetalTarwinFence`). Every path and type
          the entries above give under `ember/` and `Ember…` is now there
          under the new name: `EmberExportedPresentation` is
          `KMetalExportedPresentation`
          (`tarwin-gpu/kmetal-driver/Sources/TarwinKMetal/SharedEvent.swift`),
          `EmberTarwinFence` is `KMetalTarwinFence`
          (`kmetal-driver/tarwin-fence/Sources/TarwinKMetalFence/EventFence.swift`),
          and the paravirtual presentation test is
          `kmetal-driver/Tests/TarwinKMetalTests/ParavirtualPresentation.swift`.
          The behavior is the row's to call unchanged; the tests that ran
          here are the ones the Ember package had. The kernel side
          (`tarwin-gpu`, `drivers/tvgpu`, `MosaicDisplay.md`, the guest case
          and `check-gpu-guest.sh`) changed in comments and prose only, as
          far as this read found.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "26551-26574")

        DocMarkdown(#"""
        **What this does and does not change of the gap of 9368.** The
            rows of §34.1 and §36.2, "KMetal presentation on the paravirtual
            GPU" and "KMetal on the paravirtual GPU", again have the
            presentation test and the guest case behind them, under a KMetal
            name. They do not have KMetal behind them: the modules are "the
            Tarwin side of the contract, what a KMetal family's
            `Kernel/Tarwin/` adapter is written against" (GP-062), and "no
            KMetal family in `kios/KMetal` uses these modules yet: KMetal has
            no `tessera.tvgpu` family, so nothing here has run beneath
            KMetal's `MTL4Driver`" (`tarwin-gpu/kmetal-driver/README.md`).
            No source under `kios/KMetal` names `TarwinKMetal` or
            `kmetal-driver` (searched here), and `kios/KMetal/Drivers/README.md:39`
            still has the adapter "unassigned until staffed". The gap of
            9368, KMetal does not use §22, stands as written.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "26575-26588")

        DocMarkdown(#"""
        **Finding, the GPU package's owner's: the row misstates the
            specification.** GP-062 says "The spec text still says Ember in
            all of those places and is not edited here; the spec-audit ledger
            follows." The text has not said Ember in any of them since TW-050
            (9368): the word stands in `Tarwin.md` only in the §1.2 row
            ("KMetal supersedes Ember (TW-050)"), in the entitlement prefix
            `tessera.ember.*` of §25.4, which TW-050 keeps on purpose, and
            in three decision rows (TW-036, TW-048 and TW-050).
            The row also takes its authority from "the user's direction of
            2026-12-04" where the specification's own decision is the thing
            to cite.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "26589-26599")

        DocMarkdown(#"""
        **Finding, the same owner's: the rules are cited from a document
            that is no longer normative.** GP-062 keeps `Ember.md section N`
            "wherever a rule is taken from that document, because the rule's
            text exists nowhere else yet", and `tarwin-gpu/README.md`,
            `kmetal-driver/README.md` and the sources do so (user-mode queues
            29.4, address spaces 8 and 29.3, shared events 11 and 12,
            presentation 13, 14 and 21, entitlements 32). `Ember.md` opens
            with "Nothing below is normative for Tarwin or DeviceKit any
            longer". Where TW-050 restated a rule in `Tarwin.md` (§10.4,
            §13.12, §22.1 to §22.4, §25.4, §28.1), that sentence is the one
            to cite; for the rest of what the package's README lists (textures
            with drain-gated destruction, serial presentation queues with
            separate GPU completion and compositor release, contexts and
            epochs), the packages implement rules whose only statement is
            that document. This is part (c) of open question 45, which GP-062
            answers for the code (the Tarwin side lives in
            `tarwin-gpu/kmetal-driver`) and not for the text.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "26600-26616")

        DocMarkdown(#"""
        The names GP-062 leaves alone are as it says: the entitlement
            family `tessera.ember.*` (`TarwinEntitlement.ember`), DeviceKit's
            `ember` client class and the case identifiers
            `device.ember-paravirtual-gpu`, `tvmm.tvgpu-ember` and
            `tvmm.ember-*`
            (`conformance/Sources/HostSuites/Registry.swift:124`, `:159`,
            `:164`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "26617-26623")

        DocMarkdown(#"""
        Folded at 11219 (GP-063 to GP-065, the change of 11197; read,
          the new tests not run here), §13.9, §22.1 and §8.1. The reservation
          tree no longer recurses: `GpuAddressReservations` keeps the path
          from the root in a fixed 48-entry `TreePath`
          (`tarwin-gpu/Sources/TarwinGPU/AddressReservation.swift`), so the
          file left `tessera/build/tarwin-kernel/kernel-profile.pending` and
          a profile diagnostic in it now fails the kernel build. The private
          call surface gained `DeviceSlot.reserveAddresses` and
          `DeviceSlot.releaseAddresses` (GP-064): the kernel draws the base of
          a client's GPU address range with at least 2^24 positions, keeps one
          reservation table per client process in pinned storage, ends a
          device's reservations with its group and a process's with its exit,
          and costs the logarithm of the client's own count
          (`tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelAddressReservationSpace.swift`).
          On the driver side `KMetalAddressAllocator` and
          `KMetalTarwinAddressSpace` (GP-065,
          `tarwin-gpu/kmetal-driver/Sources/TarwinKMetal/AddressAllocator.swift`,
          `kmetal-driver/tarwin-address/Sources/TarwinKMetalAddress/AddressSpace.swift`)
          allocate lowest-fit ranges from exactly the kernel-reserved space
          and do not free one while the device or IOMMU may still translate
          it. **Gaps that stand:** no kernel image implements
          `AddressReservationCallMachine` or registers the two calls (GP-064's
          own gap), no driver places allocations through
          `KMetalTarwinAddressSpace` (GP-065's own gap), and the larger KMetal
          gap of 9368 is unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "26624-26648")

        DocMarkdown(#"""
        Folded at 11264 (GP-066, the change of 11234; read, not run),
          §22.1 with the KMetal driver contract. `KMetalBufferTable`
          (`tarwin-gpu/kmetal-driver/Sources/TarwinKMetal/Buffer.swift`) ties
          a buffer to the driver-managed GPU address the space's allocator
          gave it, validates a command's range by buffer or address against a
          live buffer of the asking context and epoch, refuses writable and
          executable together, and returns the addresses only after GPU work,
          CPU mappings, DMA mappings and translations have drained. On Tarwin
          it uses `KMetalTarwinAddressSpace.withAllocator`, so the kernel's
          reservation cannot go back while a closed buffer drains. **Gap:** no
          command encoder or family backend names buffers yet, so `beginUse`
          has no caller outside tests; no hardware driver uses the table.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "26650-26661")

        DocMarkdown(#"""
        Folded at 12061 (the specification's own change of 11887 with the
          implementation of the same landing and the citation cleanup of
          11919; read clause by clause, the sources cited run in their
          packages' suites, not rerun here beyond `DeviceSpaceTests`), §22.5
          to §22.12, which this landing added to the specification.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "26663-26667")

        DocMarkdown(#"""
        §22.5 rule 4 and §22.11 rule 2 (no compiler in a driver; no
            source text, intermediate IR or unverified machine code):
            `tarwin-gpu/Sources/TarwinGPU/Program.swift:9`-`:10` names
            `intermediate` and `unverifiedMachineCode` as admission refusals,
            `:154`-`:155` refuses them and source text, and `:115` has the
            family code identify the compiler backend whose binaries the
            device executes.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "26668-26674")

        DocMarkdown(#"""
        §22.8 rules 3 to 5 (the ring geometry, the position discipline,
            the bidirectional-control composition): the geometry guard of
            `UserQueue.swift:15`-`:16` is exactly power-of-two 64 to 65,536
            with 64- or 128-byte slots and `:23` lays slots from byte 128;
            `initializeMemoryImage` (`:166`) zeroes the image before either
            endpoint is published, with geometry from the trusted registration
            and never the image; `validatePair` (`:137`-`:163`) refuses one
            allocation's overlapping storage as two rings and binds both to
            the same client, context, device and live slot epoch; the
            completion direction requires bidirectional device access (`:251`)
            and the submission direction a doorbell grant of the same process
            and live epoch. The position discipline itself is the transport
            endpoints', and the one endpoint implementation of the contract is
            the paravirtual guest driver's: `drivers/tvgpu/Sources/TvGpuGuest/Ring.swift:17`-`:24`
            is byte 0 the producer position, byte 64 the consumer position,
            byte 128 the slots, release after the copy and acquire before it,
            and `:44`-`:45` latches a position outside the capacity window as
            corruption rather than consuming it. No hardware driver endpoint
            exists.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "26675-26693")

        DocMarkdown(#"""
        §22.9 rules 4 and 5 (the deadline is one value; a compositor
            release distinct from GPU completion): `kmetal-driver`'s
            `Presentation.swift` holds a frame through GPU completion into
            `.released` (`:29`, `:97`-`:98`, `:254`-`:259`) and makes the
            drawable reusable only then, which the MosaicDisplay profile
            entries above already record on the kernel side.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "26694-26699")

        DocMarkdown(#"""
        §22.11 rule 1 (explicit video sessions): `VideoSession.swift:18`-`:36`
            binds codec, profile, level, resolution range, reference-frame
            capacity, output format and protectedness as exact session facts.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "26700-26702")

        DocMarkdown(#"""
        §22.10: recovery scope, quarantine and fresh epochs are
            `Recovery.swift` (already in this entry from GP-042's fold);
            output protection `OutputProtection.swift`; the counter,
            capture and debugging rules `Observability.swift`; completion
            ordering `CompletionOrder.swift`, whose lane faults noncanonical
            evidence (`:46`, `:81`, `:203`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "26703-26708")

        DocMarkdown(#"""
        **Gaps that stand:** §22.5 rules 1 to 3 are duties of a hardware
            driver, and there is still no hardware family driver — the only
            endpoints are the paravirtual guest's and the portable software
            device — so the validation-on-private-copies and no-trust-in-client
            rules have no conformer beyond `kmetal-driver`'s own tables;
            §22.7 rule 6's registration over the trusted aperture and
            resizable-BAR window is `DeviceMemory.swift` on the kernel side
            (GP-054's fold above) with no driver caller; nothing of §22.12's
            W4 exit runs end to end, and no kernel image registers the queue,
            doorbell or fence providers. The status stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "26709-26718")

        DocMarkdown(#"""
        Folded at 12129 (the change of 12051; read, tests not run), §22.12
          with §22.8 and §22.9. `TvGpuDeviceServiceLane`
          (`drivers/tvgpu/Sources/TvGpuGuest/DeviceService.swift:27` to `:41`)
          composes one negotiated presentation lane's trapped doorbell page,
          software execution lane and completion interrupt as one serialized
          object, refusing construction when their immutable negotiation facts
          differ. A doorbell edge is only a hint; ring positions remain
          authoritative, an invalid store closes the page and revokes the lane
          as protocol corruption, one service pass drains retained completions
          before taking at most one command, and revocation stops notification
          before giving accepted work exact failure ownership (`:64` to `:115`).
          **Decision-record warning:** the central row for this mechanism is
          numbered GP-067 at 12129, but GP-067 was already the KMetal contract
          decision of 11887; see §38. The mechanism itself narrows the §22.12
          composition gap only inside the paravirtual guest package. No host
          compositor, kernel image or W4 end-to-end run uses it yet.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "26720-26735")

        DocMarkdown(#"""
        Folded at 12750 (GP-070, the change of 12722; read, tests not run),
          §22.5's power-management duty with §22.2 and §22.9's exact timeline
          ownership in the `tessera.tvgpu` profile. A power loss is terminal for
          each affected lane epoch: the device service closes the trapped
          doorbell before lane power loss, fails a release-published but
          unconsumed command without executing it, fails an uncompleted accepted
          frame exactly once, keeps completion backpressure and requires a fresh
          lane epoch after power returns (`drivers/tvgpu/Sources/TvGpuGuest/DeviceService.swift`,
          `SoftwareDevice.swift`). **Gaps:** this is still the paravirtual
          guest/software-device mechanism; no hardware family driver uses the
          rule, no host compositor or kernel image composes the lane, and the
          W4 end-to-end exit remains unrun. The status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "26737-26748")

        DocMarkdown(#"""
        Folded at 13131 (GP-072, the change of 13131; read, tests not run),
          §22.9 rules 4 and 5 with §22.12's checked presentation profile.
          `KMetalTextureRequirement`
          (`tarwin-gpu/kmetal-driver/Sources/TarwinKMetal/Presentation.swift:35`
          to `:79`) states the exact optional width, height, depth, layer,
          mip-level, sample-count, format, layout and compression facts a family
          copy source must have. `KMetalPresentationQueue.present` resolves the
          source texture, checks its `presentSource` usage and refuses a metadata
          mismatch before reservation, encoding, doorbell notification or command
          publication (`:208` to `:250`). The `tessera.tvgpu` backend publishes
          MosaicDisplay profile 1 as an uncompressed linear BGRA8 two-dimensional
          texture of one layer, one mip level and one sample
          (`Sources/TarwinKMetalTvGpu/Backend.swift:6` to `:30`), and its negative
          test shows that a wrong format reaches no command ring
          (`Tests/TarwinKMetalTests/ParavirtualPresentation.swift:102` to `:137`).
          This implements part of §22.12's "unsupported ... features fail
          negotiation rather than falling back" for copy sources and, with the
          source retained until copy retirement, protects the ownership separation
          of §22.9 rule 5. **Gaps:** it is driver-package
          evidence only; no linked kernel composes the GPU objects or this
          presentation path, and pixels/exact compositor output on a guest remain
          unconformed. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "26750-26771")

        DocMarkdown(#"""
        Folded at 13481 (GP-073 and the changes of 13330, 13355, 13394, 13455
          and 13461; the entitlement and paravirtual tests run here), §25.4 with
          §22.6, §22.10 rule 3 and §22.12. The seven operation entitlements are the
          exact `tessera.kmetal.*` names, canonical signed-note translation sets
          process entitlement bits 32 through 38 in operation order, an exact query
          requires the name in both the signed set and the job ceiling, and DeviceKit
          and the paravirtual driver use the KMetal names rather than the superseded
          Ember spellings. `signedEntitlementNamesGrantExactlyTheObjectLayerAuthority`
          and `everySignedGrantSurvivesTheObjectLayerIntersection` passed in
          `tarwin-security`'s parity target; `testKernelValidatedParavirtualPresentationEndToEnd`
          and the eight `KMetalParavirtualPresentationTests` passed on the host. The
          booted evidence was run here as
          `TARWIN_GUEST_ARCHS=aarch64 TARWIN_QEMU_TIMEOUT_SECONDS=600
          sh conformance/guest/run-plan.sh
          "kmetal paravirtual gpu" device.kmetal-paravirtual-gpu`: the aarch64 machine
          executed 1 of 1 cases and every capture passed the adapter parser and the
          controller's checker. Before that run the guest case was brought up to the
          exact texture facts of GP-072: one layer, one mip level, one sample, linear
          BGRA8 and no compression. The build still fell back to the guest heap for
          TarwinFirmware, VirtioGuest and VirtioBlockService, none of which this case
          exercises. **Gaps unchanged:** this is the Tarwin-side KMetal contract in a
          freestanding conformance image, not `kios/KMetal`'s `MTL4Driver`; no KMetal
          family uses the Tarwin modules, no kernel image registers the queue,
          doorbell, fence or address-reservation providers, and the W4 exit therefore
          remains unconformed end to end. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "26773-26797")

    }
}
