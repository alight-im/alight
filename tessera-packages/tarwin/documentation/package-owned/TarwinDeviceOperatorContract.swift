import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-device/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "Tarwin device mechanisms (26.11.1)", path: "tarwin/device/operator-contract")
enum TarwinDeviceOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Use `swift test` for the portable package tests. They exercise ECAM traversal, range arithmetic, IOVA selection, retire ordering, interrupt backpressure configuration/Driver API filtering, resolved object rights and DMA quarantine. These are not tests of a booted kernel.

        Integration contract:

        - Run ECAM discovery from a firmware-validated segment. A faulting/absent read returns all ones. Reconcile identities and parent indices under the registry lock; a PCI function alone is not an IOMMU isolation group.
        - Create slots only through DeviceRoot and only after the complete group is attached to a fresh isolated hardware domain. Refuse uncovered devices (TARWIN-D0001): a creation refused because the node is in no IOMMU group raises the typed `TARWIN-D0001` event exactly once per refusal through `DeviceCallMachine.reportDeviceDiagnostic` — outside the device lock, attributed to the node with group and epoch zero because no lease can ever exist (DV-004). Take the domain lock and supply kernel randomness and the full occupied/retiring set to the IOVA selector. A rejected sample can be retried; never fall back to identity DMA.
        - Persist the retirement phase under that lock. The invalidation functions must wait for hardware completion, including all device ATCs. Do not recycle the interval or pages on timeout.
        - Slot operations resolve their handle, rights and epoch before entry. Invoke the interrupt methods under the binding lock. Revocation must complete before a replacement receives an interrupt or MMIO grant.
        - Configuration access policy comes from trusted enumeration, never a driver bitmap. Unknown/side-effect registers are not raw-writable. The version predicate covers released Driver API months only, starting 26.11.

        A legacy Intel VT-d backend is described below; architecture interrupt entry, MMU and capability-table bindings are not supplied here. Neither DMA isolation on physical hardware nor restart timing has been measured.
        """#)

        DocText("DeviceKit core and device-access interfaces").docHeading(1).tocID("devicekit-core-and-device-access-interfaces")

        DocMarkdown(#"""
        `TarwinDeviceKit` now carries the Swift core driver interface of DeviceKit.md sections 8.2, 9.1 and 9.4: opaque nonzero slot/memory/node/endpoint handles, `DriverError`, `ProbeResult`, `RestartInfo`, the `Driver` protocol, typed family registration/connection, and the manager-backed `DriverContext` boundary. The Driver API catalog is explicit and versioned: 26.11 contains the 47 family spellings named by sections 10 through 15 and 18.4, versions before that first version are unrepresentable, and later versions inherit earlier families until a catalog revision introduces more. The registry enforces family endpoint registration before mutation: only the driver bound to a node or its publisher may register, only a cataloged and manifest-declared family, never on a removed node, and never twice for one node/family pair. Package validation likewise rejects empty or uncataloged `offers`/`uses` names for the target Driver API version.

        Driver API windowing is exact monthly decision logic: binding admits only versions inside the twelve-version train window, train-update admission reports every required built-in driver the new window would strand, and the §19.4 maker-notification schedule computes the exact monthly train three months before a target leaves the window (DV-080). The pipeline still owns maker identities, notification delivery and migration tooling; the sunset calculation is constant-time calendar arithmetic with batch scaling evidence.

        The device-access wrappers of section 9.2 are present as validated portable interfaces with explicit backends for the platform primitives:

        - `Registers<Layout>` validates natural alignment, block bounds, exact access width, read/write direction and acquire/release ordering before calling the volatile MMIO backend. `VolatileMmioRegisterBackend` performs one experimental-Swift `_Volatile` access of the exact width and pairs it with public acquire/release or full fences; it is the user-space backend for a kernel-mapped device range.
        - `ConfigSpace` validates byte/word/double-word alignment and the 4 KiB extended PCIe configuration extent before entering the kernel-mediated filtered access.
        - `DmaPool` validates power-of-two alignment/boundary constraints, constructs exact boundary-safe scatter lists, rejects malformed backend mappings, and serializes CPU/device cache ownership before synchronous release.
        - `InterruptSource` binds once and pairs one port notification with one `complete`, keeping a failed completion pending; vector batches are exact, distinct and within the MSI-X 1...2048 limit.

        These are portable decision and protocol implementations plus the real volatile MMIO primitive. `devicekit/tarwin`'s native proxy carries the slot, MMIO, interrupt, configuration, power/reset, firmware-call and DMA selectors over LibTessera's gate; the DMA pin/map/invalidation backend inside a booted kernel and the RIDL transport remain integration evidence at the LibTessera/kernel boundary.

        PCIe Advanced Error Reporting decision logic implements the DeviceKit.md §10.1 policy boundary (DV-046): exact correctable/nonfatal/fatal bit sets are delivered first, correctable errors are informational, nonfatal uncorrectable errors request driver recovery, and any fatal bit enters transparent restart. Reserved or undefined AER bits reject the whole sample fail-closed. Enumeration and error-service configuration ownership now implement the next half of that row: the trusted extended-capability scan recognizes the version-one AER capability, rejects duplicates, truncated/overlapping capability blocks and reserved bits in the fixed status/mask/severity registers, protects those bytes from raw driver configuration writes, and `MachineInventory.pciAdvancedErrorFacts` publishes the exact capability location — or exact empty evidence — by function location. `PciAdvancedErrorReporter` (`Sources/TarwinDevice/PciAdvancedErrorReporting.swift`) consumes that enumeration fact rather than rescanning a mutable chain at interrupt time: it reads the five fixed registers in architectural order, rejects any non-completion or reserved-bit evidence with the exact offset, and acknowledges only the status bits captured in that validated sample (including masked status, because masking controls reporting rather than hardware ownership). Acknowledgement is RW1C-exact rather than an all-ones clear, verifies readback, leaves uncaptured newer bits for a later sample, and makes a still-set valid bit an idempotent `uncertain` retry while a non-completing transaction or malformed readback is exact failure evidence. `PciAdvancedErrorService` (`Sources/TarwinDeviceKit/AdvancedErrorService.swift`) is the serialized service adapter the PCI family runs behind its interrupt/configuration serialization: it emits the exact driver event before recovery or transparent-restart effects, acknowledges masked status without inventing driver evidence, retries an uncertain acknowledgement without resampling or duplicating the event, and fails closed exactly once on malformed evidence or a non-completing acknowledgement transaction. Root-error interrupt wiring/masking, ECRC and header-log policy, and the endpoint transport for the returned effects remain PCI-family shell obligations.

        SR-IOV and resizable-BAR decision logic implements the next DeviceKit.md §10.1 boundaries (DV-047, DV-048): NumVFs-specific requester geometry, page-size selection, bridge-bus and VF-BAR capacity are validated fail-closed before any VF is enabled, and a resizable BAR selects the largest device-supported size within the trusted platform maximum only during enumeration. Configuration writes, bus scanning, resource assignment, VF node publication and the 100 ms SR-IOV wait remain serialized PCI-family composition obligations.

        L1.2 timing decision logic implements the PCIe calculation behind the ASPM/L1-substate row (DV-050): link-partner common-mode restore and T_POWER_ON maxima, reserved-scale rejection and exact rounded LTR threshold encoding. Link capability intersection, device-class power policy, latency checks, configuration writes and the architected child/parent enable ordering remain serialized PCI-family composition obligations.

        ATS/PRI/PASID shared-virtual-addressing admission implements the remaining PCIe feature row (DV-062): all three capabilities and trusted platform support are mandatory only when the family needs SVA, ACS translation blocking and malformed PASID/PRI evidence refuse the feature, the widest common PASID width and exact nonzero PRI allocation are selected, enablement ends with ATS and teardown begins by disabling it. `PciSvaConfigurationFacts` (`Sources/TarwinDevice/PciSvaCapabilities.swift`, DV-155) implements the kernel-enumeration decoding half: the extended-capability chain is scanned with the same fail-closed rules that protect those registers from raw driver writes, duplicate SVA capabilities are ambiguous firmware evidence, reserved capability/control/status bits and contradictory permission enablement reject exactly the malformed capability, and ATS's zero queue-depth encoding means 32. The facts retain the initial enable/control/status state exactly, including firmware-left PRI faults, allocation and PASID-response requirement, without clearing or changing it; a zero-width PASID capability or zero-capacity PRI capability remains exact discovery evidence but converts to absence for SVA because neither can carry shared-address traffic. `PciSvaCapabilities(configurationFacts:)` is the bridge into the DV-062 admission decision. `probePciFunction` decodes the facts in the same enumeration pass as its protected-capability scan and carries either them or the exact chain or body decode rejection in `PciFunctionEvidence`; `MachineInventory` preserves both by device location in `pciSvaFacts` and `pciSvaDiscoveryRejections`, so neither enumeration nor the PCI family rescans a chain a device could mutate.

        `PciSvaFeatureProgrammer` (`Sources/TarwinDevice/PciSvaProgramming.swift`, DV-156) is the mediated register-transition half of the same feature. It never adopts firmware-enabled SVA state: live control is reread under the caller's hotplug/configuration serialization, ATS is disabled first, PRI is disabled and reset until its architected stopped evidence appears, stale Response Failure/Unexpected PRG Index events are cleared with exact RW1C writes, and PASID is disabled before reprogramming. The enable sequence then programs the ATS smallest-translation-unit field while ATS is off, enables PASID with only validated supported permission bits, writes the exact nonzero outstanding-page-request allocation while PRI is stopped and disabled, enables PRI, and enables ATS last. Teardown is the exact reverse ownership boundary: ATS off, PRI off/reset/stopped, allocation zero, PASID off. PCIe has no device register that programs a narrower PASID width; the selected width is validated against the capability and remains the IOMMU PASID allocator input. Every configuration write is read back exactly, reserved control/status bits fail closed, a non-completing transaction is a fault rather than guessed success, an unfinished PRI stop is explicit `uncertain` completion, and the opposite operation is `busy` while one serialized transition is in flight. Root-complex/IOMMU composition, VF/PF sharing composition and the binding gate that connects ATS use to `SvaDomain.bind` remain integration obligations; AMD-Vi PRI/PPR service itself is implemented by `AmdViPageRequestService`.
        """#)

        DocText("Developer-mode device recording").docHeading(1).tocID("developer-mode-device-recording")

        DocMarkdown(#"""
        `DeviceRecorder` implements the kernel-owned recording discipline of DeviceKit.md section 20.2 (DV-030). A session requires DeviceRoot authority, developer mode and an exact live group lease. Starting is refused unless platform composition has enabled register capture for the group: because drivers ordinarily own direct MMIO mappings, the platform must use synchronous trap emulation or a hardware register trace while recording. Interrupt delivery, mediated PCIe configuration access and successful DMA map creation have explicit hooks in `PortInterrupt`, `slotConfigCall` and `DmaBuffer.create`; final buffer retirement exposes the unmap event after synchronous invalidation and pin release. Events carry monotonic timestamps supplied by composition in a fixed preallocated ring. When the ring fills it overwrites the oldest event and exposes the overwrite count plus sequence gap; recording never allocates, blocks or changes the operation being observed. A failed capture drain keeps the session active and the group fenced rather than silently losing later MMIO. Actual trap emulation/hardware trace support and the `devicekit record` shell transport remain composition and tool integration evidence.

        `DeviceRecordingReplay` implements the response-matching half of section 20.3 for those recordings (DV-064). Loading accepts only a contiguous, monotonic, single-device capture; overwritten gaps and mixed groups fail before simulation rather than being repaired. Driver MMIO/configuration operations must match the next scripted entry exactly, asynchronous interrupts are delivered only at their recorded positions, and a mismatch never advances the cursor. Read values, outcomes and kernel-chosen DMA IOVAs come from the recording. DMA creation matches the portable pinned span and direction rather than execution-local Memory KOIDs, while unmapping matches the exact replayed IOVA. Consumption is constant-time cursor movement and reset reuses the validated recording. The simulator shell still owns device state, memory contents, timing control, object-ID translation, the driver transport and integration with family conformance suites.

        The separate hosted `TarwinDeviceSimulation` library connects that replay cursor to the actual `Registers` and `ConfigSpace` backends drivers use (DV-065). `DeviceRecordingSimulation` can mint several physical-range MMIO backends plus one PCIe configuration backend, all serialized through the same cursor so cross-interface ordering cannot drift. MMIO offsets are translated only after natural-alignment, extent and overflow validation; recorded read values and operation outcomes are reproduced exactly, and a mismatch leaves the cursor unmoved. This is real response-matching simulation machinery, not a device model by itself: the simulator shell still supplies register behavior not present in a recording, memory contents, DMA object translation, interrupt scheduling and conformance reporting.
        """#)

        DocText("AArch64 cold PCI abort diagnostic (not a W1 entry gate)").docHeading(1).tocID("aarch64-cold-pci-abort-diagnostic-not-a-w1-entry-gate")

        DocMarkdown(#"""
        On QEMU 11.1.3 TCG, `requestColdVirtPCIAbort` checks the fixed virt-11.1
        layout before it changes the SMMUv3 global bypass policy. It requires fw_cfg
        without DMA, a single idle GICv3 redistributor, empty virtio-MMIO transports,
        and a flat PCI bus with exactly GPEX, virtio-blk and virtio-rng, all with bus
        mastering off. It refuses active SMMU translation, queues and interrupts; it
        never disables an active unit. Its only SMMU write requests global abort for
        untranslated traffic. It checks the acknowledgement with a bounded poll.

        Run `BlockQTest /path/to/qemu-system-aarch64 --cold-virt-pci` from the virtio
        fixture. The Mac drives the registers with the TCG CPU stopped. The positive
        case reads back the changed policy; controls enable fw_cfg DMA or add a
        virtio-MMIO requester and require refusal with the policy unchanged. There
        is no EFI, Tarwin or EL0 execution in this test.

        The launch is part of the trust boundary, not something register reads can
        attest. It excludes restore, hotplug, passthrough, ITS, ramfb and VMGENID;
        the two modern PCI devices explicitly use `iommu_platform=on` and the root
        bus does not bypass the SMMU. An ordinary firmware probe is not this machine.
        The result is not a drain of previously submitted I/O or cached translations,
        a held exclusion through first entry, or evidence that a signed archive is
        safe to verify. Without live VM generation the RNG must not issue child keys.
        """#)

        DocText("Firmware virtio drain and SMMUv3 stream denial").docHeading(2).tocID("firmware-virtio-drain-and-smmuv3-stream-denial")

        DocMarkdown(#"""
        `denyVirtBootDMA` targets the same cold machine, but accepts firmware-enabled
        virtio-blk and virtio-rng functions. The default `.lowOnly` layout accepts
        only the low PCI MMIO window; use it with `highmem-mmio=off` (high ECAM
        unchanged). For the pinned `virt-11.1`, `-cpu max -m 512 -smp 1` profile
        with `highmem-mmio=on,highmem-mmio-size=512G`, the trusted caller may instead
        pass `layout: .virt11High512GiB`. Its accessors must map the assigned BARs as
        device memory. Neither a BAR value nor untrusted firmware metadata selects
        the layout. Check the launcher's generated DT: the PCI host's `ranges`
        must identity-map low [0x10000000,0x3eff0000) and, for the high profile,
        high [0x8000000000,0x10000000000); ECAM at 0x4010000000 is neither.
        Both complete 16 KiB BAR4s must fit and both 4 KiB MSI-X BAR1s must fit in
        the low window. All four decoders must be disjoint. The fence reads but never
        resizes or reassigns a BAR. It resets the devices through modern common_cfg, waits
        for zero device status, clears Bus Master Enable and reads the command back.
        On QEMU 11.1.3 the block reset drains the block backend before discarding its
        queue; the RNG callback checks DRIVER_OK and queue readiness before taking
        a guest buffer. The caller must have ended firmware submissions first.

        The operation then requests global abort, builds 64 abort-only stream entries,
        and installs a command queue. It synchronizes CFGI_ALL and TLBI_NSNH_ALL
        with CMD_SYNC before enabling translation. Out-of-table stream IDs fault.
        No page is allowed, including the two private 4 KiB work pages. They must be
        allocated from coherent guest RAM outside all protected extents; keep them
        pinned and inaccessible to untrusted code, including on failure. Do not
        roll back to bypass on timeout. The platform must serialize access to all
        device/SMMU controls and keep this configuration through entry.

        The cold QTest runs both layouts. For high MMIO it assigns the observed
        EDK2 BAR4s (0x8000000000 and 0x8000004000) and checks that low-only policy
        refuses before either requester is stopped. On each layout it starts both queues while the SMMU is still in bypass,
        drains and fences them, then reactivates the same queues in the harness.
        The QEMU translation trace must show the **same SID and IOVA** changing from
        bypass to abort for each device; both captured queue regions remain unchanged.
        This is model evidence, not EDK2 handoff, an overlapping outstanding block
        request test, restore support, or a booted Tarwin authorization. The earlier
        global-abort diagnostic alone does not supply this result.

        For a restorable machine, QEMU's VMGENID writes 16 bytes at a firmware-supplied
        physical address in post-load, outside the PCI SMMU. Its setup and ramfb use
        fw_cfg DMA. A safe design must bind the destination GUID slot to a dedicated
        non-aliasing page independently of migrated state, reject a mismatch **before**
        the write, and keep devices and vCPUs stopped while re-establishing DMA protection
        and rotating generation. A TBIB reservation or probe result does none of this.
        """#)

        DocText("Swift profiles").docHeading(1).tocID("swift-profiles")

        DocMarkdown(#"""
        Build the library as Embedded Swift; host tests run as regular Swift. `TarwinDevice` never allocates (DV-091): the registry, the recorder and an SVA domain run over storage their owner supplies (`storageBytes`, then `init(…storage:)`), answer every lookup from an index, and batch operations read caller buffers. The array-taking forms (`HardwareRegistry(limit:)`, `stage(_: [HardwareDevice])`, `changes`, `DeviceRecorder(capacity:)`, `events()`, `enumerateEcam`, …) exist only in hosted builds, for tests and tools. Firmware interpretation — the AML interpreter and the device-tree inventory — is the separate `TarwinFirmware` module (DV-092); it allocates and is compiled for the kernel profile without that restriction. The package gate compiles the whole of `TarwinDevice` with allocation disabled for the three targets, then `TarwinFirmware` and the profile probes:

        ```sh
        SWIFTC=/path/to/swift-6.3.3/usr/bin/swiftc ./check-profile.sh
        ```

        This emits freestanding ELF objects for arm64, x86-64, and riscv64. It neither links them into a kernel nor provides the allocator, stack guard, entropy, pinning, and device primitives needed at that boundary. Apple Xcode's compiler alone may not ship the Embedded standard library; the signed Swift.org macOS 6.3.3 release does.

        Native dispatch uses the generated TarwinSyscall call constants, not new ordinals. Under the caller's object-table read epoch, resolve its slot and call `withPinnedIoHandle` with the actual table salt/index and kernel pin/release functions. It checks the live name and kind, pins the object across the borrowing closure and releases it on return. Dispatch must still bind the actual device/domain and map remaining handles under their locks. A handle snapshot alone is not a lifetime guarantee.

        For PCI configuration, register `DeviceConfigCalls` as the provider for
        `DeviceSlot.configRead` and `configWrite`. Register words are the slot name,
        byte offset, width (1, 2 or 4), and write value for writes only. The first
        result word carries a successful, zero-extended read; writes return no data.
        The provider pins a typed handle in the submitting process, requires Read
        or Manage respectively, and checks ownership against the slot's grant epoch.
        Composition supplies the process read epoch and looks up the **retained
        header** in the slot registry; hold the hotplug/config lock across validation
        and the entire register transaction. Unknown or side-effect registers must
        never be classified as plain writable registers.

        Which registers are writable is decided by `PciConfigClassifier` (DV-106), not
        by the driver: `FilteredSlotConfigSpace(classifying:extendedSpace:storage:)`
        reads the function's header and capability lists and opens the command
        register's enable bits, the cache line size, vendor-specific capability
        bodies and PCI Express Device Control and Device Control 2, each at its exact
        offset and width. BARs, bridge registers, power management, MSI and MSI-X,
        function-level reset, ACS, ATS, PRI and PASID stay read-only. Return that
        space from `DeviceCallMachine.configSpace(of:)` over
        `PciConfigClassifier.registerCapacity` pinned records; it is nil for a
        function whose capability lists cannot be parsed, which then has no
        configuration access.

        `SlotDomainCall` implements `DeviceSlot.iommuDomain(slot)`. Its first result
        word is a new Manage-only handle in the calling process, not a hardware domain
        ID or an address. Record the domain binding after isolation succeeds; the
        registry owns both object headers. Hold the registry, job, process and handle
        writer locks across lookup and installation. A frozen registry, replaced slot
        or mismatched binding cannot issue a domain handle. The call does not attach
        devices or enable bus mastering; DMA creation must still validate the live
        slot epoch on every mapping.

        `DmaCreateCall` takes five register words: domain handle, Memory handle,
        byte offset, byte length, and device access (1 = read, 2 = write, 3 = both).
        It rechecks the live slot lease and Memory rights under the caller and
        registry locks. Success returns a Manage-only DmaBuffer handle and the
        kernel-selected IOVA in the first and second result words. Failure returns
        neither. Sixteen rejected random samples yield ShouldWait, not identity DMA.

        Composition supplies the locked VM extent and pin, kernel entropy, fresh
        object storage and permission-limited IOMMU installation. Failed installation
        must queue the private mapping for recovery. On final buffer release, retain
        the original domain and payload until `retireBuffer` has detached the mapping,
        completed IOTLB and device ATC invalidation, drained outstanding device writes,
        and received the allocator's acknowledgement for that pin. A failed drain must
        not call the allocator. A failed release keeps the interval reserved and the
        pin charged; on retry the allocator must resolve ownership of the same pin
        without freeing or charging it twice. Coordinate
        this with slot-wide teardown; a handle close by itself is not a DMA drain.
        During teardown, `SlotDomain.revokeAll` seals the original group and epoch.
        No mapping is detached before the requesters stop and drain. The sweep owns
        all remaining entries, including failed installations with no user handle.
        It reports each mapping and optional buffer KOID only after unpin, so the
        object registry can finish a racing last-close without a second drain.
        A timeout prevents reset and reassignment; retry resumes the stopped phase.
        The device suite exercises the register dispatcher, process table and registry
        with host pin/map callbacks, not a native VM, trap or physical device.
        """#)

        DocText("Peer-to-peer DMA").docHeading(1).tocID("peer-to-peer-dma")

        DocMarkdown(#"""
        `SlotDomain.createPeer` implements the kernel half of Tarwin.md §19.4(4). DeviceKit must mint one consent only after both live slot owners agree to the exact source group/epoch, target group/epoch, physical device-memory aperture and access. The domain operation then authenticates that consent and requires the platform's ACS/IOMMU verdict for the exact path; the groups must be distinct, the target lease must be the live owner of the domain, and a stale epoch never reaches the IOMMU. The IOVA is selected by the same unbiased random allocator as ordinary DMA and remains occupied after a failed installation.

        Peer entries carry their source group and epoch in the domain. Before a source slot's aperture can be reset or reassigned, the registry composition must sweep every target domain with `retirePeerSource`; target-domain teardown instead uses the existing `revokeAll`. Both paths use the mandatory synchronous sequence — detach, IOTLB invalidation, device ATC invalidation, write drain, consent-reservation release — and a timeout leaves the IOVA and aperture reservation quarantined for retry. There is no deferred invalidation or fallback to a direct peer address. Physical ACS behavior and cross-device timing remain hardware integration evidence.

        `PeerDmaConsentBroker` is the DeviceKit half of that boundary (DV-125). A transfer names only the source node, target node, exact physical source aperture and access; the manager supplies the live group, process and epoch from the registry. The broker records exact matching agreements from the drivers of both slots — one process that drives both ends satisfies both sides with one agreement — requires the source aperture to lie wholly inside one trusted device-memory aperture, and mints a consent only while the platform path is isolated. Re-submission is idempotent, consent identifiers are never reused, and withdrawal or a state/binding/lease change revokes the exact consent without erasing the other driver's surviving agreement. Consent is continuing authority until withdrawn or invalidated. `PeerDmaReservationLedger` is the kernel side's fixed-storage reference count for that continuing authority (DV-126): every installed mapping acquires the consent reservation, revocation closes it to new references without erasing live ones, and releasing the last mapping while consent remains live only drops the reference count to zero, because the same consent may be mapped again; the underlying aperture reservation is released exactly once when the consent is revoked and no reference remains. An uncertain release is retried unchanged: at revocation for a reference-free reservation, or after the final mapping retirement without dropping that reference. Lookup, authentication, revalidation and reservation access are indexed by transfer, consent identifier and node, with benchmark evidence beside 4,096 unrelated agreements or reservations. The manager shell still owns the agreement wire protocol, consent delivery, kernel registration/authentication and mapping-retirement transport.
        """#)

        DocText("Slot power and reset control").docHeading(1).tocID("slot-power-and-reset-control")

        DocMarkdown(#"""
        Firmware inventory must report D0 in every slot's power capability mask; a device without an operational state is not assignable. `DevicePowerController` serializes `DeviceSlot.setPowerState`: D0 is state 0 and D3cold state 4. Moving toward D0 configures the ACPI/device-tree power domain before the bus power write; moving deeper writes the bus state before changing the domain. Each platform primitive is idempotent, an uncertain answer retries the same step, and a definite readback mismatch becomes the current hardware state rather than being hidden. The generated call takes the slot handle and state, requires Manage and the live owner epoch, and returns ShouldWait while completion is uncertain.

        `DeviceResetController` serializes `DeviceSlot.reset` in the same ownership boundary. Its wire kinds are function = 1, bus = 2 and platform = 3; the kernel never substitutes a broader or narrower kind. A start whose completion is uncertain remains pending and is polled idempotently, so a second kind cannot overlap it. Kernel restart teardown still performs the interrupt, MMIO and DMA fencing of §19.6 before invoking the platform reset primitive; the driver-initiated reset call only serializes the exact request and its completion evidence. Physical power timing remains hardware integration evidence.

        `PciFunctionReset` (`Sources/TarwinDevice/PciReset.swift`, DV-115) is the `DeviceResetHardware` of a PCI function, over a mediated configuration bus and clock (`PciResetBus`). `PciResetRoutes.discover` reads the function's capability list once at enumeration: a PCI Express capability advertising FLR, else an Advanced Features capability advertising FLR and transactions pending, and whether the bridge's secondary bus holds only this isolation group (the condition for a bus reset). A function reset copies the configuration header, writes the command register to INTx-disable only, waits up to one second for pending transactions, initiates the reset, leaves the function alone for 100 ms, waits for it to answer with its own identity and writes the header back with bus mastering off; a bus reset does the same around the bridge's Secondary Bus Reset, held for 2 ms. The sequence never sleeps: it answers `uncertain` until the clock lets it go on, and an idle poll reads only the clock. A function that does not come back, or another identity answering at its address, is a `fault` and nothing is written to it. Platform resets are not offered here; they belong to platform drivers. The sequence is tested against a simulated function that enforces the PCI Express access rules; on the aarch64 QEMU machine it also resets QEMU's virtio-blk function below a root port, by function-level reset, in every restart of `device.restart-under-load` (`conformance/check-device-restart-guest.sh`). The bus reset has not run against a machine's bridge.

        `probePciFunction` retains the exact function-level reset capability offsets it decoded, and `MachineInventory.pciResetRoutes` publishes the complete reset route of every function that has one (DV-158). The inventory computes the exclusive-bus bit bottom-up from the parent-bridge tree after ACS, aliasing and multifunction evidence have formed IOMMU groups: a secondary-bus reset is admitted only when every function below that bridge belongs to the requesting function's own group. A bus shared with another isolation group has no such route, while a function-level route remains exact even when bus reset is inadmissible. Restart composition therefore builds `PciFunctionReset` from the same enumeration transaction instead of rescanning the capability list of a function that may already be failed or reset. Physical platform reset mechanisms remain platform-driver obligations.

        `PciFunctionPower` (`Sources/TarwinDevice/PciPower.swift`, DV-142) is the matching `DevicePowerHardware` of a PCI function. `PciPowerFacts.discover` reads the same mediated capability list once at enumeration: a function without the PCI Power Management capability exposes exactly D0; a malformed list or an unknown PMC version is refused rather than guessed, and a valid capability supplies D0/D3hot plus the advertised D1 and D2 bits and the PME state mask as wake evidence. D3cold is publishable only when the platform power domain can remove exactly this isolation group's main power. `probePciFunction` carries the validated facts in `PciFunctionEvidence.powerFacts`; malformed power evidence fails closed to D0 there, while firmware power-domain evidence still supplies the group's D3cold bit during machine-inventory composition. The endpoint preserves wake and data-control bits while writing PMCSR PowerState, never writes one to PME_Status, enforces the PCI direction rule by passing a shallower nonzero transition through D0 inside the serialized slot operation, and completes a bus write only after the mandatory D2/D3hot transition delay and exact readback. A D3hot-to-D0 transition with No_Soft_Reset clear is given configuration-readiness time before it can complete. Domain power-up must include the platform's power stabilization and configuration-readiness delay; ACPI/device-tree power-domain methods, physical timing, wake programming and restoration of function context after a soft reset remain platform and driver obligations. The suite drives a register-level simulated function and benchmarks idle polling as constant-cost clock reads.

        `MachineInventory.pciPowerFacts` publishes that validated power evidence by function location (DV-159). A valid function with no power capability carries an exact zero-capability entry; malformed, unreadable, duplicated or unknown-version evidence has no entry even though the device remains enumerated at D0. Power-control composition therefore constructs `PciFunctionPower` from the same enumeration transaction instead of rescanning a capability list a device or power transition may mutate, and a missing entry is a fail-closed power-access refusal rather than implicit D0 support.

        `MachineInventory.pciMessageSignaledInterrupts` publishes validated MSI/MSI-X geometry by function location (DV-160). `probePciFunction` decodes the conventional capability list during its enumeration transaction using the already trusted BAR extents: MSI keeps its exact multiple-message capability, address width and mask/pending placement; MSI-X keeps its exact table size and BAR-relative table/PBA extents after overlap and bounds validation. A valid function with neither capability carries an exact empty inventory, while malformed chains, duplicate capabilities, reserved bits, unreadable registers or invalid BAR placement are preserved in `pciMessageSignaledInterruptRejections`. Interrupt allocation therefore uses enumeration facts rather than rescanning a capability list a device, power transition or reset may mutate; malformed evidence is fail-closed absence of vector geometry, not guessed MSI or MSI-X support.

        `PciFunctionControl` (`Sources/TarwinDevice/PciControl.swift`, DV-143) composes that power endpoint with `PciFunctionReset` into the one control hardware type a PCI machine returns for a slot. The slot's serialized controllers exclude power and reset across asynchronous completion — including a power transition's domain-only phase before its first bus write — and the composed endpoint adds the visible hardware-sequence check as defense in depth. The type carries no allocation, sleep or lock; retaining its state between calls is a machine composition obligation, because an `uncertain` answer can mean the hardware sequence is already in flight.

        `PciHotPlugSlot` (`Sources/TarwinDevice/PciHotPlug.swift`, DV-117) is the controller of one PCI Express native hot-plug slot, over the same mediated bus (`.bridge` is the port, `.function` is function 0 below it). `PciHotPlugSlotFacts.discover` reads a port's capability list once and answers only for a root or downstream port whose slot is implemented and hot-plug capable. `start` acknowledges what the slot latched before, enables its events and adopts a card firmware left running; `service`, called on the port's interrupt and at `wake`, reports one event per call: `arrived` (powered, linked, settled for 100 ms and answering: enumerate below the port and stage the inventory), `removalRequested` (the attention button, after its five-second abort interval: stop the driver, then call `release`), `removed` (orderly after `release`, surprise as soon as presence, link or power is lost: stage the inventory without the card with that reason, which completes pending operations with `DeviceRemoved`) and `failed` (link never up, card never answering, power fault, or the port itself gone). `eject` is the software form of the button. One Slot Control command is outstanding at a time, a slot stays off for a second before it is powered again, and nothing sleeps, allocates or locks. The controller is tested against a simulated slot that enforces these rules, including ports with no button, power controller, indicators, link reporting or command completion, and a random hand that inserts, pulls and presses.

        `probePciFunction` decodes that same slot evidence during its enumeration capability scan and `MachineInventory.pciHotPlugSlotFacts` publishes it by the port's own hardware location (DV-157). Endpoint, upstream-port, slotless and non-hot-plug evidence has no entry, while a positive entry carries the exact PCI Express capability offset, button/power/indicator capabilities, command-completion and link-reporting shape and physical slot number the controller needs. The slot owner therefore constructs controllers from the inventory transaction rather than rescanning a capability list a device or hot-plug event may later change. Slot-controller interrupt delivery and execution on physical hot-plug hardware remain composition obligations; kernel registry publication is the boundary described below.

        `assignHotPluggedBars` (`Sources/TarwinFirmware/PciHotPlugResources.swift`, DV-118) is what the owner runs between `arrived` and the next enumeration: firmware gave the card no addresses, so its BARs read as unassigned and enumeration would publish it without a register range. It reads the port's two memory windows and reserved bus range (`PciBridgeMemoryWindows.read`), switches decode and bus mastering off in every discovered function and leaves them off, sizes each BAR and gives each memory BAR a range of its own inside a window its kind may use: prefetchable BARs in the prefetchable window, the others in the non-prefetchable one, a prefetchable BAR that found no room joining those only where none of them loses its place, a 32-bit BAR only below 4 GiB. Each BAR occupies whole granules (the caller's page size), so two apertures never share a page a driver could map. A BAR with no address (an I/O BAR, a malformed one, one without room, one behind an unconfigured bridge, or one that did not keep the address) stays zero and is named with its reason; the rest of the hierarchy is served.

        The first link remains point-to-point and probes only device 0. A bridge found there or deeper receives the next bus number firmware reserved below the hot-plug port, depth first and never past the port's subordinate number; buses below it are probed across their 32 device numbers, which is where a hot-plugged switch publishes downstream ports. Each bridge's subordinate number is written back to the exact end of the hierarchy found below it. Bridge memory windows are recursive routing objects inside the containing window: demand is the exact sum of aligned apertures and child windows below, rounded only to whole megabytes because bridge windows are megabyte-granular. The window base carries the strictest alignment of what it contains. When a child prefetchable window cannot be served, the whole child hierarchy falls back into the non-prefetchable window exactly as one prefetchable BAR would, provided that fallback costs no object already served there its place. Insufficient firmware space names the bridge `noRoom`, while no reserved bus names it `noBusNumbers`, and nothing below a failed bridge is half-configured. Empty downstream ports receive their bus numbers with both windows closed. A bridge without 64-bit prefetchable decode never receives a prefetchable window ending above 4 GiB. The work remains bounded by PCI's 256 bus numbers, 32 device numbers, eight functions and six BARs rather than by unrelated machine population. Tested over simulated configuration space, including a two-downstream-port switch and recursive prefetchable-to-memory fallback; not yet run against a machine's port.

        `PciHotPlugPortOwner` (`Sources/TarwinFirmware/PciHotPlugOwner.swift`) is the serialized machine-composition owner that joins those pieces for one port. `PciHotPlugAccess` is the exact mediated endpoint contract: dword enumeration access, an exact 16-bit configuration write for Slot Control/Status and the monotonic nanosecond clock. `PciHotPlugConfigAccess` adapts that endpoint to the slot controller's bridge/function-zero target pair without pretending a read-modify-write dword can write RW1C status safely. On `arrived` the owner performs BAR and bridge-window assignment before complete-machine enumeration in the same service call; on orderly or surprise removal it enumerates without touching the departed card; on an attention-button or software removal request it returns the request to DeviceKit and powers down only after `release`. Its outcome carries the exact assignment and inventory or the exact assignment/enumeration refusal. Register-level tests cover arrival with a real BAR assignment appearing in the published inventory, surprise removal publishing the card's absence, exact half-word slot writes and rejection of host input that cannot represent the port. The caller still serializes the owner under the hotplug/configuration lock and supplies interrupt/timer delivery and platform teardown primitives.

        `KernelDeviceSpace.publishHotplug` (`kernel/Sources/TarwinDeviceKernel/KernelDeviceRestarts.swift`) is the kernel-side ordering boundary that consumes the port owner's publication once the slot event is known. It freezes slot admission before the enumeration closure runs, requires the closure to return a complete caller-pinned `DeviceHotplugInventory`, stages that inventory itself and commits it through the restart-aware teardown path. The answer distinguishes a committed publication, a still-pending idempotent teardown and enumeration evidence that was refused before staging. A refusal leaves admission frozen because the hardware change has already been noticed; a later repaired publication uses the same path. The fixed-buffer handoff into this kernel boundary and execution on physical hot-plug hardware remain composition obligations.
        """#)

        DocText("Kernel slot objects").docHeading(1).tocID("kernel-slot-objects")

        DocMarkdown(#"""
        `kernel/` is a package of its own, `TarwinDeviceKernel` (DV-096): the owner of
        `DeviceSlot` objects in the native kernel. It is separate because the kernel
        call context it joins (`tarwin-syscall/providers`) is above this package.

        `KernelDeviceSpace` holds the registry, its lock and a fixed pool of slot
        objects in storage the composition supplies at boot. A slot object is one
        group lease. It is found from its header address by arithmetic and from its
        koid through a chained index, so no operation's cost grows with the number of
        devices or slots. Closing the last handle, or the death of the process that
        held it, only queues the object; `settle` then revokes the group in the
        section 19.2 order through the composition's `GroupTeardown` and leaves the
        object queued while a step cannot finish, so a group with DMA in flight stays
        unassignable. The object's storage returns to the pool after the object
        space's read epoch.

        `KernelDeviceContext` is the context of one thread's device calls.
        `DeviceRootCalls`, `DeviceConfigCalls`, `DevicePowerCall`, `DeviceResetCall`,
        `MmioCalls`, `SlotDomainCall`, `DmaCreateCall`, `FirmwareCalls` and
        `DoorbellGrantCall` compose over it directly.
        `DeviceRoot.createSlot(root, node, driver)` dispatches
        `createSlot(root:node:driver:)`: it assigns a node's group to a driver process
        and installs the slot handle in the manager's table; the slot answers only
        that driver process, and its handle cannot be duplicated. A composition supplies the hardware through
        `DeviceCallMachine` (configuration space, power and reset controls, register
        mapping, group isolation and teardown), routes `CallMachine.destroy` for
        `DeviceSlot`, `MmioRange`, `IommuDomain` and `DmaBuffer` and
        `CallMachine.lastHandleClosed` for
        `DeviceSlot` to the space, and calls `settle` and `reclaim` from its timer
        tick while `pendingCount` or `retiredCount` is nonzero.

        A slot carries the `MmioRange` objects of its device's register regions
        (DV-097), one per enumerated aperture. `DeviceSlot.mmioRanges` installs
        handles to them in the driver's table, all or none. `MmioRange.map` maps a
        page-aligned part of one region into the calling driver through
        `DeviceCallMachine.mapRegisters`, under the device lock, so the mapping is
        either removed by the group's revocation or refused. Once the lease is
        revoked a range handle answers `DeviceLost`, and the slot's storage is not
        reused until the last such handle is closed.

        A slot also carries its `IommuDomain` (DV-098) when the composition's
        `DeviceDmaHardware` (`DeviceCallMachine.dma()`) gives the group an aperture,
        and the space pools `DmaBuffer` objects. `DeviceSlot.iommuDomain` gives the
        slot's driver a domain handle. `DmaBuffer.create` pins a span of a Memory
        object and maps it at a random free address of the domain, under the device
        lock. Closing the buffer queues it, and `settle` detaches the mapping,
        invalidates the translation unit's and the devices' caches, drains writes and
        only then unpins; a step that cannot finish keeps the pin and the address and
        is retried. Revoking the group retires every mapping the same way after the
        composition has stopped the group's requesters and before the reset. A space
        built with the initializer that takes no DMA storage has no domains.

        `IommuDma` (DV-107) is the `DeviceDmaHardware` for a machine with a
        translation unit. It runs over any backend through `DmaTranslation`
        (`Smmuv3Translation`, `VtdLegacyTranslation`, `VtdScalableTranslation`,
        `AmdViTranslation`, `RiscvIommuTranslation`) and over `DmaMemoryPins`, which the memory manager
        supplies. `IommuDomains` keeps one domain per group in storage the
        composition pins: `attach` from `DeviceCallMachine.isolate` binds the
        group's requester IDs to its domain, `IommuTeardown` around the
        composition's `GroupTeardown` blocks them again after the reset, and
        `forget` returns the record when the group leaves the machine. Size the
        records to at most the unit's domain identifiers, the requester storage to
        a whole multiple of the records, and the index to a power of two of at
        least twice the records. A mapping, a retirement and a lease cost the same
        however many groups are attached.

        A machine whose memory manager may wait before a page is pinned pins ahead
        of the locks (DV-110): `DeviceDmaHardware.prepare` and `DmaMemoryPins.prepare`
        are called in the calling thread before `DmaBuffer.create` takes a lock, and
        answer the pin and the object's size or a refusal code. Under the locks the
        call is checked as on any machine and the pin is used only if the handle
        still names the same object; a pin the call did not map is released before
        it returns. [`device-memory/`](device-memory/README.md)
        (`TarwinDeviceMemory`, DV-111) is that memory manager's side: `DmaPagePins`
        and `MemoryDmaPins` over `tarwin-mm`'s `MemoryComposition`.

        The cost of a mapping does not depend on how many devices are assigned. It
        does scan the mappings of its own domain, which `mappingsPerSlot` bounds, and
        pinning and mapping run under the one device lock.

        A slot also carries its `Interrupt` objects (DV-099) when the space is built
        with interrupt storage: the device's wired interrupts, then the vectors its
        driver allocates. `DeviceSlot.interrupts` and `DeviceSlot.allocateVectors`
        give the driver handles with Manage, Signal and Wait, at most
        `interruptNamesPerCall` per call. A source stays masked until its handle
        exists. The interrupt handler calls `KernelDeviceSpace.deliver(route:…)` with
        the route the composition's `DeviceInterruptHardware`
        (`DeviceCallMachine.interrupts()`) was given; it takes no lock, masks the
        source and raises `signaled` on the object, which the driver waits on or
        binds to its port with `Object.waitAsync`. `Interrupt.complete` clears the
        signal and unmasks. Revoking the group raises `error` on every interrupt of
        the lease, and `GroupTeardown.maskInterrupts` must mask the group's sources,
        free its vectors and return only when no handler is running.

        `DeviceSlot.firmwareCall` (DV-100) reaches the composition's
        `DeviceFirmwareHardware` (`DeviceCallMachine.firmware()`), which reports the
        service table enumeration bound to a node and invokes one entry. The call is
        checked under the device lock, the input words are copied from the driver
        with no lock held, and the call is checked again under the lock before
        firmware runs under it, so a slot that was revoked, unplugged or put into
        reset meanwhile is not called, and a removal waits for an invocation in
        progress. The answer is copied out after the lock is released. A call during
        a reset or a power transition the kernel is carrying out is `Busy`. Firmware
        calls of all devices are serialized by the one device lock.

        `MmioRange.grantDoorbell` (DV-101) works when the space is built with
        doorbell records, an equal number per slot. The composition's
        `DeviceDoorbellHardware` (`DeviceCallMachine.doorbells()`) says whether a
        page is one the driver designated, maps it into the client write-only,
        uncached and never executable or refuses, and removes it. The space records
        each grant and holds a reference on the client's process. A page has one
        client until the lease ends. Revoking the slot removes the client mappings
        in the step that removes the driver's register mappings, before the reset; a
        mapping that cannot be removed keeps the group from being reset or
        reassigned. Call the `settle` overload that takes `doorbells:` and
        `dispose:`; the older overloads cannot remove a grant and leave such a group
        unfinished. Limits: a page whose client exited stays `Busy` until the lease
        ends, and the grants of a device that left the machine are removed only when
        its driver closes the slot or exits.

        `DeviceRoot.change`, `DeviceRoot.snapshotNode` and `DeviceRoot.changeEvent`
        (DV-123) are the manager's registry readout. The first answers whether the
        caller is current, owes a snapshot or owes the retained delta, with the
        revision and record count; the other two write one exact fixed-size node or
        event record of that revision. A reconciliation before a record read is
        `BadState`, so a reader never mixes revisions. Slot granting remains
        `createSlot` plus the manager's ordinary channel transfer of the one handle:
        there is no second authority path.

        No linked
        kernel composes the space or supplies its hardware, and no kernel implements
        `Object.waitAsync`.

        ```sh
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinDeviceKernelTests\.(DeviceSpaceTests|MmioRangeTests|DmaTests|FirmwareTests|DoorbellTests)'
        sh check-embedded.sh
        ```

        `DeviceSpaceBenchmarkTests` measures a configuration read through a slot, a
        slot's whole life (create, write, close with the full teardown), a register
        mapping and a listing of a slot's ranges, with 16 and with 4,000 other devices
        assigned, and a DMA mapping's whole life (create, close, retire) with 16 and
        with 2,000 other devices each holding mappings, and requires the cost not to
        grow with the population. `FirmwareTests` measures a two-word firmware call the same way,
        with 16 and with 4,000 devices assigned. `DoorbellTests` measures a doorbell's whole life
        (slot made, page granted, slot closed and torn down) with 16 and with 2,000
        other slots each holding a grant.
        """#)

        DocText("Transparent driver restart sequencing").docHeading(1).tocID("transparent-driver-restart-sequencing")

        DocMarkdown(#"""
        `DeviceRestartCoordinator` is the kernel-side ordering machine for Tarwin.md §19.6. The block and network implementations retain the requests; the coordinator proves that outstanding work is preserved, interrupts are quiesced, MMIO is revoked, DMA is retired and the device is reset before a replacement slot is admitted. Every platform step is idempotent and an uncertain result leaves the group fenced at that step for retry. A replacement must present the same IOMMU group and a strictly newer slot epoch. Replay restores ordered block work before network queues resume; only then do user-space streams receive one `OVERRUN` gap. Storage, network, display, audio and input downtimes are measured against their §19.6/DeviceKit budgets without converting a late restart into an application error. Termination and watchdog restarts produce one typed TARWIN-D0002 event; a restart caused by DMA outside the domain produces TARWIN-D0003 with the fenced group and epoch. Every device diagnostic event also carries the registry node it is about: the restart table attaches it where it reports, so exact failure ownership survives hot-plug replacement of a group's node (DV-004). Surprise removal instead completes every pending operation with `DeviceRemoved` and permanently rejects replacement for that coordinator. The device suite injects an uncertain acknowledgement at each teardown and resume primitive and proves only that primitive is retried: no earlier destructive operation repeats, no replacement is admitted early, and recovery does not become an application error. The data-path replay itself is supplied by `tarwin-block` and `tarwin-net`; physical reset timing remains hardware integration evidence.

        Over the native kernel's device space the sequencing is `KernelDeviceRestarts`
        (`tarwin-device/kernel`, DV-102, DV-103): one coordinator per leased group in
        caller-pinned records, found by group or by node through chained indexes. A
        composing kernel:

        - conforms a type to `DeviceRestartHardware` (the block, network and stream
          data paths by group, the clock, the diagnostic and budget sinks);
        - admits every lease from `DeviceCallMachine.slotCreated(lease:koid:)` with
          `admit(_:koid:budget:hardware:)`; the lease after a failed one is the
          replacement and its admission replays block requests, resumes network
          queues and signals the stream gap;
        - returns `RestartTeardown(restarts:inner:hardware:)` from
          `DeviceCallMachine.teardown()`, so a tracked group's requests are kept
          before its interrupts are masked and the registry's order then runs;
        - commits reconciliations with
          `KernelDeviceSpace.commit(restarts:teardown:hardware:)`, which completes a
          departed device's pending operations with `DeviceRemoved`;
        - calls `poll(limit:hardware:)` from the tick that calls `settle` while
          `waitingCount` is nonzero (a replacement whose data path was not ready);
        - calls `fail(group:failure:)` for a watchdog declaration or a DMA fault and,
          for the fault, `KernelDeviceSpace.withdraw(koid:)` with the koid it
          returns; `abandon(group:hardware:)` when DeviceKit gives the node up, and
          `release(group:)` before stopping a driver on purpose.

        `RestartTests` runs the sequences over the real task, handle and device
        tables; `DeviceSpaceBenchmarkTests` holds a whole restart and a failure
        declaration flat beside 4,000 tracked groups.

        `restart-paths/` (`TarwinDeviceRestartPaths`, decisions DV-104 and DV-105)
        carries those steps to the queues and stream-service ownership themselves:
        its `DeviceDataPathHardware` is the `DeviceRestartHardware` a composing
        kernel passes, over `PortBlockQueue` of `tarwin-block`, `InterfaceTxQueue`,
        `InterfaceRxQueue` and `InterfaceRegistration` of `tarwin-net`, and
        display/audio/input stream paths whose kind also selects the exact restart
        budget. See [its README](restart-paths/README.md).

        Limits: no linked kernel composes the two yet, and no restart time has
        been measured on hardware.
        """#)

        DocText("Driver rings").docHeading(1).tocID("driver-rings")

        DocMarkdown(#"""
        A fresh pinned, cache-coherent Memory mapping contains the A.4 ring pair. Initialize it before sharing, then open exactly one lane per direction and role. The mapping is initialized as atomic words and attaches TarwinIPC RingEndpoint directly: that shared implementation owns geometry validation, private cursors, record snapshots and the idle handshake. Use a latched Event so a notification just before sleeping is retained. Any impossible peer cursor poisons the lane. Reattach only to a **new**, quiesced epoch, never reset a live ring. Device-specific records, object grants and process mappings remain the subsystem's responsibility.
        """#)

        DocText("Port-bound interrupts").docHeading(1).tocID("port-bound-interrupts")

        DocMarkdown(#"""
        Arm a masked vector through `PortInterrupt` using the validated slot epoch, interrupt KOID and driver binding. A full/closed port refuses arming without unmasking. Each arm reserves one Device packet; IRQ entry acknowledges/masks before finishing it, and rearm requires a fresh credit. A cancelled or closed port never re-enables the line. Teardown must mask and drain; a failed drain keeps its reservation alive.

        The kernel's `IoPorts` implementation must retain the actual port object, serialize access under its lock and wake the number of waiters returned by `TarwinIPC.CompletionPort`. Enqueue cancellation work under the port lock and execute it outside that lock, never recursively acquire the device lock. Release a retained port after recording its last buffer access and notifying waiters.

        `InterruptCompleteCall` consumes the generated single-register Interrupt.complete selector. The calling process must hold Signal on the retained Interrupt and still own its IOMMU group at the original epoch. A delivered interrupt can rearm only its bound port, key and vector. If the notification port has no credit, the call returns ShouldWait without unmasking. Duplicate completion and rearm during drain are refused. The native registry owns the underlying port binding through revoke and supplies locking, trap entry and controller operations.

        `DeviceSlot.interrupts` publishes retained wired-interrupt objects through the same explicit total/short-output user array encoding as MMIO ranges. The object inventory is registry-owned and its count is re-checked against trusted live enumeration for every call. `DeviceSlot.allocateVectors` is atomic for publication: composition allocates 1...2,048 MSI/MSI-X vectors for the exact live group/epoch, routes them toward the driver process's CPUs and completes interrupt-remapping installation before returning. The kernel validates the exact lease, object kinds, count and vector/object uniqueness, preflights handle-table capacity, and releases the whole allocation if validation, handle installation or the user copy fails. Interrupt handles carry Manage, Signal and Wait (DV-099). `MessageSignaledInterruptInventory` now proves the PCI capability geometry before allocation (DV-043): an acyclic dword-aligned capability chain, at most one MSI and one MSI-X capability, MSI's exact power-of-two 1...32 allocation rule, and MSI-X table/PBA placement inside trusted non-overlapping BAR extents. `MsiVectorProgramming` treats MSI as the architecture's single function-wide exact allocation (DV-045): delivery is disabled, the base address/data and power-of-two count are written and verified, optional per-vector mask bits are set, and only then is MSI enabled; `MsiVectorActivation` clears one verified mask bit, while `MsiVectorRetirement` disables and masks the whole allocation. `MsiXVectorAllocator` atomically chooses and retires exact sparse vector-index batches without partial reuse. `PciMessageVectorAllocator` is the per-lease ownership core above it (DV-161): the controller's explicit policy chooses MSI-X or MSI before the first live vector — MSI-X first by default because it carries arbitrary counts and sparse indices — the choice is then locked because live MSI and MSI-X state is never mixed, an initial batch may fall back only while nothing is live, and MSI remains a single function-wide allocation. The allocator keeps a packed constant-time map from the kernel's non-reused allocation ordinals to function-local vector indices, so failed-publication retirement can free MSI-X indices while later ordinal batches still activate the exact reused table entry; ordinal conflicts, impossible counts, absent capabilities, exhaustion and malformed retirement are distinct atomic refusals. `MsiXVectorProgramming` serializes the safe table protocol of DV-044: function mask, ascending masked entry writes with exact readback, then enable/unmask; `MsiXVectorRetirement` masks the exact batch before vector or remapping release. Interrupt-remapping message formation, physical controller routing, synchronous platform config/BAR primitives and hardware latency remain integration evidence.

        `DeviceSlot.firmwareCall` mediates firmware services (ACPI methods, SCMI messages) only as trusted enumeration's per-device table entries: the driver names a service by index, arguments are scalar words with exact declared arity in each direction, and memory-carrying firmware contracts are not mediatable because the scalar wire cannot translate addresses into the device's IOMMU domain (DV-016). The kernel validates the live owner epoch, copies inputs with fault-recoverable unprivileged accesses, invokes the platform primitive once and never retries; an uncertain answer is a definite distinct error. Outputs are written only on definite completion, and a wrong-count platform answer is a fault that writes nothing. Power and reset methods the kernel serializes must not appear in a mediated table, the ACPI namespace interpreter and SCMI channel binding are composition inputs, and actual firmware round-trip timing remains integration evidence.
        """#)

        DocText("Shared virtual addressing").docHeading(1).tocID("shared-virtual-addressing")

        DocMarkdown(#"""
        `SvaDomain` is the serialized PASID-binding owner of Tarwin.md §19.4(5) and §13.12. One process holds at most one binding per domain; PASID zero is never allocated, and the kernel chooses the PASID, never the driver. Retirement follows the same rule as DMA unmapping — stop page requests, detach, IOTLB invalidation, device ATC invalidation, write drain, page-table pin release — idempotent at every step, quarantining the PASID and pin on uncertain completion rather than ever deferring invalidation (DV-017). `SvaPageRequest` validation fails malformed requests and requests of non-live PASIDs back to the device; a live request is serviced by composition as the bound process's own CPU-style fault with its own permissions. `SvaConsentBroker` (`Sources/TarwinDeviceKit/SvaConsent.swift`, DV-017) is the DeviceKit half of the process-consent wire that answers which handle proves the client asked the driver for shared virtual addressing. A consent is minted only by the client process's own manager-authenticated submission, never by the driver: the driver is a presenter, and Tarwin.md §22.5 forbids trusting process identifiers supplied inside client requests. The consent binds the exact client process to the exact live slot lease — node, group, driver process and epoch — only for a node whose trusted family facts need SVA, because consent to a non-SVA node is meaningless authority. Granting is idempotent per process/node pair so transport retries cannot multiply authority, withdrawal and process exit revoke immediately because consent is continuing authority rather than a one-time permission, and a state, binding or lease change — including a transparent restart's epoch change — invalidates exactly the affected consents, so the replacement driver instance must be consented to again through the reconnecting family client. Kernel authentication of a `SvaDomain.bind` request is implemented as a presented `SvaConsentProof` — consent identifier, client process and exact lease — whose fields must all validate against the composition-owned live lease and consent surfaces before the IOMMU attach operation is even invoked. A proof outside the domain group is rejected first, a stale or dead lease second and a forged or withdrawn consent third; none reaches hardware. The bound proof is retained in the kernel record, and process, revalidation, revocation and exact consent lookups are indexed probes, never registry scans; retirement removes both indexes with the PASID. AMD-Vi PRI/PPR logging, request grouping, live-binding admission and response retry are implemented in `AmdViPageRequestService`; the consent transport inside family wire protocols, the tarwin-mm process-fault closure that pins and services process pages, ATS invalidation integration with tarwin-mm's shootdown evidence and physical timing remain integration obligations.
        """#)

        DocText("Firmware platform and MMIO discovery").docHeading(1).tocID("firmware-platform-and-mmio-discovery")

        DocMarkdown(#"""
        `firmwarePlatformNodes` walks TarwinBoot's FDT cursor over a pinned immutable boot tree and returns the enabled non-root nodes that carry a compatible string list, parent before child. Node and parent identities are boot-local offsets in that tree, not stable device IDs. Alongside them the snapshot carries the canonical raw DTSpec path bytes (`/`-joined, bounded, duplicate-free) used directly as hardware bus-path evidence for stable-ID derivation (DV-058). A `reg` entry is a register range only when it is memory-mapped: the parent bus has one or two address and size cells and every bus up to the root carries `ranges`; it is then translated into root physical space through those bounded ranges, whatever the buses' compatible strings (DV-108). Child and parent address cells are per-node with the DTSpec defaults, an absent `ranges` is never identity, and an explicitly empty one is the device-tree identity translation. A `reg` below any other bus (a processor number under `/cpus`, an I2C address, a PCI function) is an address local to that bus: the node is inventoried without register ranges. Nodes with `device_type = "cpu"` are reported as processors and are kernel-owned in the machine inventory. The trees QEMU generates for the aarch64 and riscv64 `virt` boards are inventoried whole (`FirmwareBoardTreeTests`). The snapshot carries raw interrupt, clock, reset, power-domain, interconnect, wake, DMA-coherence and IOMMU mapping cells as immutable FDT byte spans. Resolving those phandle-and-cell formats, forming IOMMU groups and granting interrupts remains with the trusted subsystem owners. Malformed power or DMA properties, overlapping translated MMIO apertures, ambiguous translations and ambiguous canonical paths reject the whole inventory (DV-018, DV-058). This is not an ACPI namespace interpreter.

        `firmwareVirtioMmio` is the virtio-specific projection of that inventory. It stages only enabled `virtio,mmio` nodes with exactly one translated register window, carries the same canonical path evidence, rejects malformed or overlapping windows before probing, and keeps per-node interrupt fields as offsets in the tree, not grants. The interrupt-controller and IOMMU owners must resolve the actual route and isolation group before slot assignment.

        Device-tree interrupt-map translation resolves only the interrupt specifiers firmware actually gives a device (PD-123); it never invents PCI INTx resources from configuration-space pin numbers. The inventory carries every node's interrupt topology, including nexus-only bus nodes without a compatible list, plus each device node's untranslated first-`reg` unit-address cells. `FirmwareInterruptMapSet` parses rows once at enumeration as all five DTSpec components — child unit address, child specifier, parent phandle, parent unit address and parent specifier — walking variable-width rows because each parent supplies its own `#address-cells` and `#interrupt-cells`. Masked child keys are indexed in firmware first-match order, so lookup is logarithmic in one nexus's rows rather than a scan of unrelated rows; cascade translation carries the parent unit address into the next nexus. A missing child unit address, missing row, or cyclic, truncated, wrongly shaped, unknown-parent or over-capacity map evidence yields no interrupt resource for that specifier, never the untranslated child-domain number.

        Device-tree IOMMU stream-identifier resolution is the translation half of the same tree's DMA evidence (DV-149). The inventory now carries every node's `#iommu-cells` width as bounded evidence beside the raw `iommus`, `iommu-map` and `iommu-map-mask` cells it already staged. `FirmwareIommuSet` resolves that evidence once at enumeration against the same validating tree parse: a translation unit is any phandle-carrying node with `#iommu-cells` of one to four, indexed by phandle so lookup stays logarithmic beside hundreds of unrelated units. Direct `iommus` properties decode as variable-width records — one phandle then exactly the named unit's specifier width — eagerly per node, so a truncated record, an excess of specifiers or a reference to anything but a translation unit marks exactly that device's evidence malformed rather than being half-consumed or failing unrelated devices. Nexus `iommu-map` rows are the binding's fixed four-cell form: input base, unit phandle, output base and length. The mask applies to the requester before comparison and the output displacement is taken from the masked input. Rows are validated whole before any lookup: nonzero length, input and output arithmetic inside the 32-bit space, input coverage disjoint because a doubly claimed requester is ambiguous firmware rather than first-match routing, and a target that is not a translation unit — an absent node, an ordinary device or another nexus — refuses the whole nexus, exactly as the ACPI table readers refuse chained translation. Lookup is binary search over input-base-sorted rows, a covered requester answers its exact stream identifier, and an uncovered one is untranslated, never isolated by guessing.

        Device-tree PCI host enumeration now composes that translation evidence into machine inventory (DV-150). A `pci-host-ecam-generic` node is admitted only as the binding's `device_type = "pci"`/three-address-cell/two-size-cell shape, with exact `bus-range` and `linux,pci-domain` fields and validated non-overlapping memory rows of `ranges`; I/O rows are validated but never become memory windows, and a host with no memory window or ambiguous translation is not enumerated. `MachinePciHost(deviceTree:source:iommus:)` carries affirmative coverage as `.none` when the host has no `iommu-map`, or the resolved nexus when it has one. During ECAM inventory the function's bus/device/function requester is translated once per host: requesters arriving under one stream identifier are aliases in the same inseparable group, a requester outside every row has no coverage, malformed rows uncover the whole host, and one uncovered member uncovers its whole hardware group. A group-less inventory node is still listed with its resources but can never receive a slot, so coverage failure stays with the devices firmware failed to isolate rather than becoming identity DMA or a machine-wide enumeration failure.

        Direct non-PCI `iommus` specifiers compose into the same inventory when the caller supplies the tree's `FirmwareIommuSet`. The exact unit node and complete variable-width cells are published as the device's programming evidence; the implementation never assumes which binding-specific cell is the stream number. Every specifier of one device aliases the others because that device may use any of them, and two devices sharing one exact `(unit, specifier)` pair join one inseparable group through unioned transitive evidence. Explicit `dmaGroup` evidence joins the same union, so a conservative caller-supplied alias cannot split a stream pair. Malformed direct evidence uncovers exactly the device firmware described badly, never unrelated devices. A node carrying `#iommu-cells` is kernel-owned even when no reference reaches it or its width is malformed: it never receives a slot, and its register windows join the canonical kernel-owned MMIO evidence so an overlapping driver aperture is withheld. Devices without direct `iommus` evidence keep the inventory's existing per-device grouping because the device-tree binding carries no generic DMA-capable bit; platform integration still owns distinguishing non-DMA devices from firmware that violates the mandatory-IOMMU baseline. Stream-to-unit programming and execution on physical firmware remain trusted-platform integration obligations.

        `MachineIommuAttachmentSet` (`Sources/TarwinFirmware/MachineIommuAttachments.swift`, DV-154) turns that inventory into the exact group-attachment decision a translation-unit owner needs before `IommuDomains.attach`. It is built once beside an inventory transaction and indexed by group: PCI device-tree and IORT evidence attach their translated stream identifiers, VT-d attaches the scoped requester and IVRS the device-table index, never the bus/device/function number by default. Aliased members contribute one unique sorted requester list, so two functions firmware deliberately delivers as one stream attach that stream exactly once. Direct device-tree specifiers remain binding-specific: the trusted unit owner supplies a decoder from `(controller node, exact cells)` to the scalar its backend programs, with repeated evidence decoded once; without that evidence the specifier is opaque rather than interpreted by cell position. A group is refused as a whole when any member lacks translation evidence, when a direct specifier cannot be decoded, or when usable evidence names more than one translation unit, because the singular-domain slot boundary cannot represent that group. Refusal values carry the exact missing members, opaque specifiers and conflicting units. Lookup is direct per group, and composition is benchmarked linear while lookup stays flat beside 4,096 unrelated groups. Multi-unit domain coordination, backend-specific direct-specifier validation and execution on physical firmware remain integration obligations.

        ACPI IORT PCI enumeration composes the same coverage rules for machines whose firmware is ACPI (DV-151). `FirmwareIortSet` (`Sources/TarwinDevice/IortMap.swift`) validates and indexes the complete immutable table once: the structural rules are exactly those of the per-requester reader `firmwareIortSmmuv3` — unknown node types, SMMUv1/v2 units, chained translation targets, malformed mappings anywhere in the table and duplicate segment claims poison the whole table rather than letting one requester's translation be guessed — while overlapping DMA input coverage of one root complex refuses that root complex alone as ambiguous firmware. Rows are validated whole before any lookup: exact input arithmetic, output streams that cannot leave the 32-bit space, single-mapping rows covering exactly their input base, and interrupt-terminating mappings to ITS groups validated but never treated as DMA rows. A table that fails validation is representable evidence whose every translation is `malformed`, so composition keeps enumerating the machine while refusing the slots firmware cannot isolate rather than failing machine-wide enumeration. Translation is binary search over input-sorted disjoint rows per segment, benchmarked flat at the 256-row per-node mapping cap, and vector-tested to agree with the per-requester reader on every covered and uncovered identifier. `MachinePciHost` carries the set as `.iort` evidence: during ECAM inventory the function's segment-local requester is translated once per host, requesters arriving under one (unit, stream) pair are aliases in the same inseparable group — stream numbers being scoped to their SMMU, identical numbers at two units never join — a requester outside every row or behind a malformed table has no coverage, and one uncovered member uncovers its whole hardware group exactly as on the device-tree path. The inventory publishes each covered function's exact `(unit, stream)` programming identity and carries the units' register windows in its kernel-owned MMIO evidence. Named-component platform-device mappings, machine-owned unit drivers and execution on physical Arm firmware remain trusted-platform integration obligations.

        ACPI DMAR PCI enumeration composes x64 legacy VT-d coverage into the same machine inventory (DV-152). `FirmwareVtdSet` (`Sources/TarwinDevice/VtdMap.swift`) validates and indexes the complete immutable table once, using the conservative shape of the per-requester reader `firmwareVtd`: exact header, checksum, address-width, reserved-field and single-DRHD structure; direct endpoint scopes or INCLUDE_PCI_ALL; interrupt-source scopes; and no reserved-memory or unknown structures. Structural failure is representable evidence whose every translation is `malformed`, so enumeration still lists the machine while refusing slots firmware cannot isolate. A requester identifier firmware assigns to an I/O APIC or HPET is never endpoint coverage, even under INCLUDE_PCI_ALL. Direct endpoint rows are sorted once and answered by binary search; duplicating one endpoint scope makes exactly that requester's coverage ambiguous without inventing doubt about distinct validated endpoints. Because legacy VT-d translation keeps the requester identifier itself, `.vtd` evidence adds no stream aliases during ECAM inventory: covered functions keep the groups their PCI isolation evidence implies, an uncovered or ambiguous member uncovers its whole inseparable hardware group, and a malformed table refuses every function behind the host. The indexed resolver is vector-tested against the per-requester reader and benchmarked near the 64 KiB table bound. The inventory publishes each covered function's exact `(unit, requester)` programming identity and carries the unit register page in its kernel-owned MMIO evidence. VT-d unit programming, interrupt-remapping composition and execution on physical x64 firmware remain trusted-platform integration obligations.

        ACPI IVRS PCI enumeration composes AMD IOMMU coverage into machine inventory (DV-153). `FirmwareIvrsSet` (`Sources/TarwinDevice/IvrsMap.swift`) validates and indexes the complete immutable table once, using exactly the conservative shape of the per-requester reader `firmwareAmdVi`: IVHD blocks whose register windows are 16 KiB-aligned inside the architectural address space; endpoint, alias and range entries; special interrupt-source entries; and no unity-mapped memory blocks, unknown entries, unterminated ranges or pass-through settings on coverage the kernel would honor. Structural failure is representable evidence whose every translation is `malformed`, so enumeration still lists the machine while refusing slots firmware cannot isolate. Failure ownership stays exact where the table itself permits it: a duplicated or overlapping endpoint claim is ambiguous only for the requester it doubly covers, an endpoint entry with pass-through settings faults only the endpoint it names, and a device-table index firmware assigns to an I/O APIC or HPET is explicit non-endpoint use rather than slot coverage. Endpoint coverage is normalized once into disjoint rows that preserve the scanner's exact ordering rule for the idempotent all-endpoints entry, so translation is a bounded binary search per IVHD block rather than a table scan per function. Legacy and extended descriptions of one unit must agree on unit, ATS shape and device-table index; distinct units claiming one requester make that requester ambiguous. During ECAM inventory `.ivrs` evidence treats requesters firmware delivers under one `(unit, device-table index)` pair as aliases in one inseparable group, while identical indices at different units never join. An uncovered or malformed member uncovers its whole hardware group exactly as in the IORT and DMAR composition. The indexed resolver is vector-tested against `firmwareAmdVi` and benchmarked at thousands of endpoint rows. The inventory publishes each covered function's exact `(unit, device-table index)` programming identity and carries the unit register window in its kernel-owned MMIO evidence. IVRS unit programming, interrupt-remapping composition and execution on physical x64 firmware remain trusted-platform integration obligations.

        Device-tree wired-interrupt evidence is decoded one layer closer to the registry (DV-076, DV-078, PD-123). The inventory preserves unique phandle and interrupt-controller metadata. For plain `interrupts`, an explicit `interrupt-parent` wins; otherwise an immediate device-tree parent carrying `#interrupt-cells` is the interrupt-domain root, and only a parent which is not such a root uses the inherited root reference. `interrupts-extended` keeps its mandated precedence and per-entry parent. `firmwareInterruptControllers` builds one sorted controller index, and `decodeFirmwareInterrupts` parses each specifier in its immediate domain's width, translates it through `FirmwareInterruptMapSet`, decodes exact ARM GICv2/GICv3, RISC-V PLIC and AIA APLIC end specifiers (including extended GICv3 INTID ranges and per-domain APLIC source capacities), and fails malformed shapes closed while reporting unknown binding-specific controllers as unsupported rather than guessing. At most 64 wired interrupts are decoded per device; controller lookup cost is bounded by a twelve-comparison binary search even at 4,096 unrelated controllers, with benchmark evidence. Interrupt-controller routing, affinity resolution, PCI INTx discovery, interrupt object creation and machine-port validation remain trusted-platform integration obligations.
        """#)

        DocText("ACPI namespace and device enumeration").docHeading(1).tocID("acpi-namespace-and-device-enumeration")

        DocMarkdown(#"""
        `AcpiInterpreter` is the ACPI half of Tarwin.md §19.1 (DV-085, DV-086): it executes the AML of a DSDT and its SSDTs into a namespace and reports the devices that namespace describes. It is generic over an `AcpiHost`, the only way firmware code reaches the machine.

        1. Create one interpreter with the platform's host and call `load` with the DSDT, then each SSDT, in RSDT/XSDT order. A table loads whole or leaves nothing behind.
        2. Call `initialize` once, after every table is loaded and the host can serve region accesses. It runs `\_SB._INI` and each present device's `_INI` parent first and returns how many failed.
        3. Call `devices` for the inventory: each present or functioning device with its path, parent, `_HID`/`_CID`/`_UID`/`_ADR`, decoded `_CRS` (`acpiResources`), power states, wake capability, DMA coherence and, for a PCI root, its segment and base bus. Composition turns these into registry `HardwareDevice` records exactly as it does for `FirmwarePlatformNode`: it owns stable identity and IOMMU grouping. PCI functions are still found by walking configuration space (`Enumerate.swift`); the namespace supplies the roots and the per-function firmware objects.
        4. For wired PCI interrupts call `selectInterruptModel` once (it runs `\_PIC`), then `interruptRouting(of:)` for each PCI root and bridge device (DV-090). The result maps a device number and pin on the bus below to a global system interrupt with its trigger and polarity. A bridge without a table returns nil: take the function's pin through `pciBridgePin` and look it up in the table of the bridge above. A route whose interrupt is nil goes through a link device firmware left disabled; such a function has no wired interrupt.
        5. Bind a device's firmware-service table entries to methods found with `lookup`, and serve `SlotFirmwareCallQuery.issue`'s `invoke` with `firmwareService` (DV-087).

        Host obligations: serve `SystemMemory` accesses only inside `AcpiMemoryFence` ranges built from the boot memory map's firmware-reserved, ACPI NVS and device ranges, never RAM; serve `PCI_Config` through the same ECAM the registry uses; hold one lock around every interpreter call, since one evaluation runs at a time and no host callback may re-enter it; deliver `notify` to the registry's hot-plug reconciliation after the call returns.

        Each `AcpiDevice` also carries the Device Properties entries of its `_DSD` as typed values (DV-138): integer, string, buffer, package and namespace-reference forms with exact bytes and ordering. The decoder recognizes the Device Properties UUID, ignores other well-formed device data UUIDs for their owning subsystems, and faults a device whose `_DSD` shape, key list, reference or nesting is malformed rather than letting a driver match partial evidence.

        Behaviour is checked against ACPICA: `tests/AcpiFixtures/*.asl` are compiled by `iasl` and evaluated by `acpiexec` through `regenerate.py`, which writes the tables and ACPICA's results into `AcpiParityFixtures.swift`; the tests need neither tool. Run `python3 tests/AcpiFixtures/regenerate.py` after changing a corpus. Budgets, rollback, single-byte table mutation and the host's refusals are tested in `AcpiLimits.swift`, with benchmarks showing method evaluation flat from 64 to 20,000 devices and load plus enumeration linear in table size, and device-property enumeration linear in described properties. `tests/AcpiProfile.swift` instantiates the interpreter for the kernel profile in `check-profile.sh`. The interpreter and the device-tree inventory live in the `TarwinFirmware` module.

        Not implemented: dynamic table loading, serial-bus and IPMI regions (refused), embedded-controller and GPE event dispatch, and the sleep-state methods of §26; nothing has run on physical firmware.
        """#)

        DocText("Intel VT-d: legacy second-level translation").docHeading(1).tocID("intel-vt-d-legacy-second-level-translation")

        DocMarkdown(#"""
        The kernel-only backend binds an isolated PCI requester to a nonzero domain with 39-bit IOVAs and 4 KiB leaves. Table memory must be exclusively owned, pinned and walker-visible; never hand those frames to a driver. Installation requires stopped requesters, ATS disabled, a supported unit and a fresh root. Bind all requester aliases under the unit lock, flush their contexts and IOTLB, verify translation is active, and only then enable DMA. There is no pass-through fallback.

        Leaf permissions follow the pin's DMA direction. Clearing a leaf's permissions leaves its IOVA occupied until synchronous global IOTLB invalidation (including drain reads/writes) acknowledges. A failed invalidate quarantines it for retry. Context teardown similarly prevents requester reassignment until both caches acknowledge. The caller retains all frames, tables, domain IDs and group ownership until teardown succeeds. `VtdLegacyTranslation` adapts the backend to the kernel `DmaTranslation` boundary (DV-121): it publishes each context binding with synchronous context and IOTLB invalidation, refuses device-cache operations because this profile has no ATS, and uses exact read/write leaf permissions. This profile has no device ATCs, queued invalidation, PASIDs, interrupt remapping, reserved-region/ACPI discovery, or device assignment to guests. It does not admit an ATS-capable attachment unless ATS remains disabled at the requester.

        See the optional virtio QTest for a device-model readback with a fresh IOVA and a same-IOVA remap. Real platform route/group discovery, cache management, pinning, physical DMA and restart-time budgets remain unverified.
        """#)

        DocText("Intel VT-d: scalable mode").docHeading(1).tocID("intel-vt-d-scalable-mode")

        DocMarkdown(#"""
        `VtdScalableUnit`, `VtdScalableDomain` and `VtdScalableBinding` are the VT-d 3.0 scalable-mode backend that Tarwin.md §5 names (DV-083); the legacy profile above stays for units without scalable mode in emulation. The unit is refused unless it reports scalable mode, second-level translation, queued invalidation, a three-level walk, read and write draining, and no caching of non-present entries. `start` is a cold start with the same no-takeover rule as the legacy unit: it enables the invalidation queue with 256-bit descriptors, installs an empty scalable-mode root table, invalidates the context, PASID and translation caches globally and only then enables translation. No pass-through entry is ever written.

        A domain is the second-level tables of a `VtdDomain` reached through the PASID entry that requests without a PASID use, so device read, write and both are exact: a receive buffer is not device-readable. Every invalidation is a batch that ends in a wait descriptor whose completion the unit stores to kernel memory; the batch is polled to completion, and a timeout, a rejected descriptor or a device that does not answer leaves the IOVA, PASID or requester quarantined. Latched queue errors are acknowledged (a rejected descriptor is first replaced) so the queue keeps working while the operation still reports failure, and no batch is queued behind an unfinished one. `drainDetached` is page-selective when the unit supports it and domain-selective otherwise, always draining in-flight reads and writes. Requester retirement invalidates the context entry, the domain's PASID entries and translations, and the device TLB when it was offered, before the requester can be bound again.

        PASIDs carry §19.4(5): `installContext` binds a process's own CPU page-table root (four- or five-level) as first-level translation for user-privilege requests on a kernel-chosen PASID; `detachContext`, `invalidateContext`, per-requester `invalidateDeviceCache(requester:pasid:)` and `releaseContext` are the idempotent steps `SvaDomain` sequences, and `invalidateContextPage` is the unit's half of a process unmap. A domain's PASID space is at most 15 bits, the reach of a one-page directory.

        `nextFault` consumes the fault-recording registers without allocating and reports the requester, PASID, address and direction; overflow is reported, never hidden. Attribution is by requester: a fault of a bound requester is TARWIN-D0003 for its group, a fault of an unbound one is an unassigned device that stays blocked.

        `VtdInterruptRemapping` (`VtdInterrupts.swift`, DV-112) is the unit's interrupt-remapping table (§18.1 x64 row, §18.2 rule 3). `start` runs after the unit's own start, clears the whole table, latches it for x2APIC destinations, invalidates the entry cache and enables remapping without ever enabling compatibility-format requests; it takes over nothing firmware left enabled. From then on a device's interrupt request names a table index, and an entry is honoured only for the requester (or the bus range behind a conventional bridge) it was installed for. `install` fills a vacant position, `retarget` moves a live entry to another vector or CPU in one word and invalidates the unit's cached copy, and `retire` clears the entry, invalidates it and only then frees the position, leaving it quarantined when the unit does not answer. `message(index:count:)` gives the address and data to program into MSI, MSI-X or (through the architecture's remappable redirection entry) an I/O APIC pin. Indexes are the caller's, so no operation searches the table. A blocked interrupt is a fault record whose `interruptIndex` is set.

        The suite drives these against an independent model of the architectural root → context → PASID → table walk and of interrupt request handling with an entry cache. Page-request queue service, nested translation for guests, DMAR scope and reserved-region discovery, and execution against a physical or emulated unit remain composition and integration evidence.
        """#)

        DocText("Arm SMMUv3: stage 1 translation").docHeading(1).tocID("arm-smmuv3-stage-1-translation")

        DocMarkdown(#"""
        `Smmuv3Unit`, `Smmuv3Domain` and `Smmuv3Binding` are the kernel-only SMMUv3 backend for Tarwin.md §19.4 on aarch64 (DV-082). The unit is probed from its identification registers and refused unless it offers stage 1 with AArch64 4 KiB tables, software-placed little-endian structures and a fault model that can terminate. `start` is a cold start: it refuses an enabled unit, a unit that would let untranslated traffic through, a latched global error, or unblocked requesters, and it writes nothing when it refuses. It installs a linear or two-level stream table whose entries are all invalid (abort), enables the command queue, invalidates all cached configuration and translations, and only then enables the event queue and translation. The abort policy for untranslated traffic is never relaxed and no bypass entry is ever written.

        Each slot's domain is one stage 1 context (context 0 of the group's context table) with its own nonzero ASID, a 39-bit IOVA space and 4 KiB leaves. Stream entries become reachable only after `Smmuv3Binding.activate` has seen the unit consume the configuration invalidation. Unmapping follows the rule of §19.4(3): `detach` makes the leaf invalid but keeps it nonzero, `drainDetached` clears it only after the unit completed the address invalidation and its sync, and a failed or timed-out batch leaves the IOVA quarantined; a new batch is never queued behind an unfinished one. Device ATCs are invalidated with `invalidateDeviceCache`, whose completion is the device's answer; a device that does not answer latches a command error, which is acknowledged so the queue keeps working while the operation still reports failure. Binding retirement is the same resumable sequence — invalidate the entry, configuration cache, the ASID's translations, the device's whole ATC when ATS was offered — and the stream cannot be bound again before it finishes.

        AArch64 stage 1 has no write-only permission, so a device-write mapping is also device-readable. `mapPage` therefore refuses `.deviceWrite` unless the caller states it holds read authority over the same memory; composition passes whether the Memory handle carries Read.

        Substreams carry §19.4(5): `installContext` binds a process's own pinned stage 1 tables to a kernel-chosen PASID, and `detachContext`, `invalidateContext` (per bound stream) and `releaseContext` are the idempotent steps `SvaDomain` sequences. `invalidateContextPage` is the unit's half of a process unmap. Context tables are linear up to 64 substreams and two-level beyond when the unit implements it.

        `nextEvent` consumes the event queue without allocating: translation, permission, address-size, access, ATS and substream violations (including a substream nothing is bound to) are `outsideDomain` with the stream, substream, address and direction (composition raises TARWIN-D0003 and restarts the group); a transaction from a stream without an entry is `unassigned`; anything about the unit's own structures is `integrity` and is never attributed to a driver. Overflow is reported, never hidden.

        The suite drives these against an independent model of the architectural stream → context → table walk, so "a device reaches only what its domain maps" is checked by walking what was written rather than by reading it back. On the aarch64 QEMU machine the same backend runs against QEMU's SMMUv3 and two bus-mastering `edu` devices (`conformance/check-devices-guest.sh`, case `device.dma-isolation`): the unit is fenced with `Smmuv3Unit.abortUntranslated` — the boot fence for a unit firmware left idle and bypassing, which sets the global abort and writes nothing to a unit in use — started, and each mapping is made by `dma_buffer_create` through the dispatcher. Nested stage 2 for guests, PRI queue service, MSI routing of the unit's own interrupts, composition of the IORT discovery below into the machine inventory and execution against a physical unit remain composition and integration evidence.

        `firmwareIortSmmuv3` is the ACPI discovery half of that backend on machines
        that describe their topology through the I/O Remapping Table rather than the
        device tree. It reads a checksum-valid complete IORT and answers, for
        one PCI requester of one segment: the generic SMMUv3 unit whose translation
        the requester arrives under, the exact stream identifier the root complex's
        input-to-output mapping assigns it, the unit's register window (the
        architectural 128 KiB page pair, which the trusted memory map must reserve),
        its four wired interrupt numbers and the root complex's cache-coherence
        attribute. The walk is allocation-free and fail-closed in the shape of the
        DMAR and IVRS readers: malformed or overlapping mappings, mappings whose
        output is absent or cannot translate (a named component, another root
        complex, a performance-monitor group), duplicate coverage of the requester,
        SMMUv1/v2 units, vendor-specific SMMUv3 models, unknown node types, unknown
        flag bits and nonzero reserved fields each refuse the whole table rather than
        drive a device without the firmware's complete constraints. Mappings that
        terminate at an ITS group are validated and ignored because the kernel
        remaps every interrupt itself, so the ordinary pair of MSI and DMA mappings
        real firmware gives one input range neither shadows the translation answer
        nor refuses the table. A machine whose root complexes chain translation or
        whose table mixes unit generations is simply not one this kernel grants
        slots on; there is no identity fallback. ITS-group multi-MSI routing,
        named-component (platform-device) stream discovery, PMCG counter use and the
        node's proximity and PASID-capability fields remain composition obligations
        of the inventory, exactly as the PCI ECAM walk's hot-plug evidence does.
        """#)

        DocText("RISC-V IOMMU: first-stage translation").docHeading(1).tocID("risc-v-iommu-first-stage-translation")

        DocMarkdown(#"""
        `RiscvIommuUnit`, `RiscvIommuDomain` and `RiscvIommuBinding` are the RISC-V IOMMU backend for Tarwin.md §19.4 on riscv64 (DV-084), with the same shape and rules as the SMMUv3 backend. The unit is refused unless it is version 1 with Sv39 first-stage translation and little-endian structures. `start` is a cold start: the unit must be off, which disallows every transaction, with both queues disabled; a translating or pass-through unit is never taken over. It enables the command and fault queues, installs an empty device directory of the depth the routed device-ID width needs (base or extended device contexts as the unit reports) and invalidates every cached context and translation. A unit that does not accept that depth is refused.

        A slot's domain is a first-stage Sv39 address space with its own nonzero address-space ID and 4 KiB leaves. With process IDs it is process 0 of the group's process directory, which requests without a process ID use, and `installContext`, `detachContext`, `invalidateContext` (per bound device), `invalidateContextPage` and `releaseContext` bind and retire process address spaces (Sv39, Sv48 or Sv57 as the unit supports) for §19.4(5). Every command batch ends in a fence that also drains earlier reads and writes and is polled to completion; a timeout, an illegal command, a queue memory fault or a device that does not answer its ATS invalidation leaves the IOVA, process ID or device quarantined, and latched errors are acknowledged so the queue keeps working. As on AArch64, the tables cannot express write-only access, so `mapPage` refuses `.deviceWrite` unless the caller holds read authority over the same memory.

        `nextFault` consumes the fault queue without allocating: page faults, disallowed transaction types and unbound process IDs are `outsideDomain`; a device without a context is `unassigned`; anything about the unit's own structures is `integrity`. Overflow is reported, never hidden.

        The suite drives these against an independent model of the architectural device directory → process directory → table walk at every directory depth and both context formats. Second-stage translation for guests, MSI page tables, the page-request queue, device-ID discovery and execution against a physical or emulated unit remain composition and integration evidence.
        """#)

        DocText("AMD-Vi: host I/O page tables").docHeading(1).tocID("amd-vi-host-i-o-page-tables")

        DocMarkdown(#"""
        `firmwareAmdVi` reads a checksum-valid ACPI IVRS and returns the register window of the unit that covers a requester, whether that unit forwards address-translation-cache traffic, and the device-table index (the requester or its firmware-named alias) to bind. `AmdViUnit`, `AmdViDomain` and `AmdViBinding` (DV-088) follow the other backends' shape: `start` on a disabled unit with every device held off the bus writes the whole device table blocked, programs the command buffer and event log, enables the unit and invalidates everything; a domain is a three-level table with exact read/write leaf permissions; `bind` then `activate` replaces a blocked entry, and `retire` blocks the entry, invalidates the entry, the domain and the device's cache in order, and only then frees the entry for another slot. `detach` leaves a not-present marker that keeps the address quarantined until `drainDetached` has invalidated it. `nextFault` consumes one event and classifies it as device behaviour (outside its domain, unassigned, an invalid request, unresponsive to invalidation) or as the unit's own integrity failure, reporting lost records. `firmwareAmdViInterruptSource` answers the same for an I/O APIC or HPET block, from the special-device entry that names it (DV-114): the index its `AmdViInterruptTable` is attached under.

        Tests model the unit independently, including its device-entry, page and device caches, and check what a device can reach. Mapping and draining are benchmarked flat with 60,000 pages mapped.

        `AmdViSharedDomain` (DV-089) is the domain of a group that shares process address spaces. Its device-table entry turns host translation off and selects a v2 (processor-format) table by PASID: PASID 0, also used for transactions without a PASID, is the domain's own table of pinned DMA; `installContext` binds a process's four-level page-table root to another PASID, and `detachContext`, `invalidateContext`, `releaseContext` retire it in that order. A unit shares only if it reports guest translation, PASID 0 for untagged transactions and user/supervisor enforcement. A device-write mapping must be declared device-readable, and a context needs the caller's attestation that the function cannot issue privileged-mode requests. Context and mapping costs are benchmarked flat with about 30,000 contexts bound and 60,000 pages mapped.

        `AmdViInterruptTable` (`AmdViInterrupts.swift`, DV-113) is one device's interrupt table (§18.1 x64 row, §18.2 rule 3). `AmdViUnit.start` leaves every device's interrupt requests aborted, of every kind, so nothing is raised before a table is attached. `attach` clears the table and gives it to the device; from then on the device's request names a position of its own table, and a position holds one vector on one CPU by its x2APIC identifier. `install` fills a vacant position and invalidates what the unit cached of the table, `retarget` moves a live entry in one 16-byte store so that a request sees the old vector and CPU or the new ones, `retire` invalidates before the position is free and leaves it quarantined when the unit does not answer, and `detach` blocks the device again before the table's memory is reused. `message(index:count:)` gives the address and data for MSI, MSI-X or an I/O APIC pin. A unit without 128-bit entries and 32-bit destinations gets no table, and its devices stay blocked. A blocked request is a fault whose `interrupt` is set. Tests model the unit's request handling and its caches independently; entry operations are benchmarked flat with the table full.

        The AMD-Vi page-request service is implemented in two exact halves. `AmdViUnit` publishes a kernel-owned PPR ring when enhanced PASID-carrying page requests and PASID translation are usable, `nextPageRequest` consumes records exactly once and preserves overflow loss, malformed or privileged requests are never serviced, and `completePageRequest` submits the exact COMPLETE_PPR_REQUEST response through the serialized command queue. `AmdViPageRequestService` (`AmdViPageRequestService.swift`) is the serialized fault-service-side owner: exact `(requester, PASID, tag)` group identities are indexed through fixed storage, interleaved groups retain ring-order fault servicing, only live `SvaDomain` PASIDs reach the process fault closure, a group is answered only at its last record, and exact identity reuse while that response is uncertain cannot take the group's one response. Overflow fails every still-collecting group after the ring drains and remains explicit conservative evidence for identities that were never seen; uncertain command completion retries the same response rather than inventing a new identity. Still absent are the tarwin-mm closure that pins and services process pages and guest interrupt delivery. The bit layouts are unverified: nothing has run on physical hardware.
        """#)

        DocText("Interrupt link programming").docHeading(1).tocID("interrupt-link-programming")

        DocMarkdown(#"""
        `interruptRouting(of:)` reads a bridge's `_PRT` and changes nothing; a link firmware left disabled is a pin that delivers nothing. `interruptRouting(of:programming:)` also sets each such link to the least loaded interrupt its `_PRS` offers, through `_SRS`, and routes what `_CRS` reports afterwards (DV-094). The `AcpiInterruptLoad` it takes counts routed pins per interrupt and is carried across bridges. `tests/AcpiFixtures/links.asl` is the corpus (checked against ACPICA like the others) and `AcpiRouting.swift` the tests, with a benchmark showing the choice does not cost more as interrupts in use grow.
        """#)

        DocText("Machine inventory").docHeading(1).tocID("machine-inventory")

        DocMarkdown(#"""
        `enumerateMachine` (`Sources/TarwinFirmware/MachineInventory.swift`, DV-093) composes what section 19.1 asks the registry to hold. Its inputs are the firmware devices (`MachineFirmwareDevice`, made from an `AcpiDevice` or a device-tree `FirmwarePlatformNode`), the host bridges (`MachinePciHost`: segment, bus range, forwarded windows, requester aliases), the device tree's resolved IOMMU evidence when that firmware form is in use, each bus owner's interrupt routing (`MachinePciRouting`, from `_PRT`), the ranges the kernel keeps, configuration access (`PciEnumerationAccess`) and the identity owner's derivation. Its output is a `MachineInventory`: the parent-first `[HardwareDevice]` for `HardwareRegistry.stage`, each device's wired interrupts in slot order, the firmware companion of each PCI function, the exact translation-unit programming identity of each covered PCI function or direct-specifier platform device, the canonical kernel-owned MMIO range list, and every resource it withheld with the reason. Validated IORT, VT-d and IVRS unit windows join the caller's reserved ranges inside enumeration itself, as do the windows of device-tree translation units through kernel ownership: a driver aperture overlapping the unit it would be programmed through is withheld as an overlap, and repeated table or unit descriptions are one canonical reservation. Device-tree translations carry their controller node and either the PCI stream identifier or the exact direct specifier cells so later unit composition need not reparse or guess the firmware coverage.

        `probePciFunction` (`PciEvidence.swift`) reads one function: BARs sized with decode off and restored, interrupt pin, power-management states and PME, PCI Express port type, revision ID, and ACS switched on and read back. The machine inventory separates that revision ID from the upper class/subclass/prog-if bits, so the registry carries DeviceKit's `pci.revision` fact rather than discarding it with the class word (DV-127). `pciIsolationGroups` forms IOMMU groups from that evidence. Stable identifiers are not derived here: enumeration builds the canonical bus path (`pciBusPath`, or the firmware path) and the caller's derivation (DeviceKit's `deriveHardwareStableNodeID` under the device salt) turns it into the identifier.

        `tests/TarwinDeviceTests/MachineInventory.swift` runs it over a simulated configuration space and over the ACPI fixture namespace, checks the device-tree, IORT, VT-d and IVRS programming identities and unit-window reservations, stages the result in the registry and binds a device from it; its benchmark shows the cost growing with the machine (96 to 1,440 devices), not faster. `tests/AcpiProfile.swift` instantiates the composition for the kernel profile. A booted kernel image does not call it yet.
        """#)

        DocText("Physical device registry").docHeading(1).tocID("physical-device-registry")

        DocMarkdown(#"""
        The PCI walker takes reusable scratch for all 256 bus numbers and streams
        functions in parent-first order without heap allocation. A visitor may stop
        the scan before another config read; discard that partial snapshot. The array
        API collects the same visits. Neither API infers DMA groups from PCI ancestry.

        `firmwareEcam` validates a complete, immutable ACPI MCFG before returning the
        selected segment and bus window. It rejects overlapping bus claims, physical
        aliases, arithmetic overflow and malformed entries anywhere in the table.
        The platform independently authorizes the resulting MMIO extent. ECAM offsets
        from the walker are relative to the first bus; the MCFG base is relative to
        bus zero. Width, alignment, BDF and register bounds are checked per access.

        Hot-plug reconciliation is indexed cold-path decision logic (DV-054). It keys
        transaction-local membership, provider-child and IOMMU-alias adjacency tables
        by the already unique device location, node identifier or group while still
        using complete `HardwareDevice` equality as the preservation test. Each group's
        membership list is expanded at most once even when many members join or are
        invalidated together. The indexes are discarded with the transaction; they
        never become user-visible registry state. The 4,096-device whole-chain
        replacement benchmark proves validation, revocation propagation and event
        construction cost follows the input size rather than a full-registry scan per
        device or descendant, or repeated membership scans per group member.

        On a Mac with swift.org Swift 6.3.3, QEMU's EDK II images and built EDK II
        edk2-stable202408 BaseTools, set `EMBEDDED_SWIFTC`, `QEMU_FIRMWARE` and
        `EDK_BASETOOLS` as for the tarboot firmware probe. Then run:

            bash tests/FirmwarePCI/run.sh

        The same non-allocating Swift walk executes **inside** an unsigned EFI
        diagnostic on aarch64, x86-64 and riscv64. It reads PCI config via EFI's
        root-bridge protocol, finds the boot disk, and checks the RNG's parent
        against the discovered bridge. With a synthetic slot binding, the guest then
        reads the discovered RNG's PCI identity through the generated selector,
        native register dispatcher, object table and EFI config accessor. A BAR write
        and an access through the closed name must not reach that accessor. Moving
        the RNG onto the root bus must fail that check. On q35 the guest also reads
        MCFG from the ACPI SDT protocol, verifies its aperture against the enabled
        host bridge PCIEXBAR, and independently reads the RNG identity at its
        computed ECAM address via EFI CPU I/O. Both cases require a console verdict
        and a guest-requested shutdown. This tests firmware access and register
        dispatch, not a user trap, kernel MMIO mapping, DMA isolation, a booted
        Tarwin kernel or physical hardware.

        The kernel accepts a complete parent-first firmware/PCI inventory, not driver-reported MMIO, group membership or identity. The machine inventory supplies it with the salted stable ID from the identity owner (DV-093); the registry separately issues boot-local IDs that never repeat. Missing group coverage permits enumeration but never slot assignment. DeviceRoot holders may snapshot or read the latest delta; a lapped reader must take a full snapshot. A node record carries the hardware revision in word 15 — PCI's Revision ID for a PCI function, zero on a bus without that fact — so the manager can match `pci.revision` without trusting driver-reported identity (DV-127). This is the privileged inventory, not the public DeviceKit matching service.

        Freeze admission on any topology change before resampling, under the same hardware hotplug lock that stops bus mastering. The registry invalidates each changed node, its provider descendants and every inseparable group peer. It publishes removals leaf first and additions parent first. Before replacements can acquire slots it masks interrupts, revokes CPU mappings and drains DMA for all affected groups, resetting surviving groups. Failed drain keeps grants frozen. A notification during a retry requires another snapshot before thaw. A replacement at the same physical address receives a new boot ID even when the original group number or slot epoch would otherwise match.

        The q35 QTest now discovers its disk and NIC requester IDs through PCI header enumeration and a read-only registry snapshot rather than assuming device addresses. The synthetic inventory does not infer IOMMU groups from PCI addresses. Real platforms must verify ACS/alias topology and supply stable-ID generation, DeviceRoot resource lookup, hotplug notifications and synchronous group teardown. Physical hot-plug is not verified.

        The legacy VT-d backend accepts a checksum-valid ACPI DMAR revision 1 describing one DRHD register page for the selected segment. A direct endpoint scope must match the requester unless the segment is explicitly covered by INCLUDE_PCI_ALL. IOAPIC and HPET scopes cannot grant DMA access. The platform must independently confirm that the page is reserved as register memory. Ambiguous coverage, multiple units, bridge paths, reserved-memory requests (RMRR) and unsupported flags or structures are rejected; there is no identity fallback. This is not full ACPI namespace enumeration or hardware group discovery. `firmwareVtdInterruptSource` returns the unit and the source identifier of an I/O APIC or HPET block from the scope that names it (DV-114), for the entries `VtdInterruptRemapping` verifies.
        """#)

        DocText("Cold Arm fence across kernel entry").docHeading(2).tocID("cold-arm-fence-across-kernel-entry")

        DocMarkdown(#"""
        For the externally pinned single-CPU, no-restore virt-11.1 low-PCI profile,
        the boot owner must obtain `.streamsDenied` from `denyVirtBootDMA` before
        installing the verified image or jumping to it. Both private pages stay
        reserved and inaccessible to other writers across the jump. The kernel
        validates its handoff and page ownership, then calls
        `checkVirtBootDMAContinuity(table:commands:protected:bus:)` before using the
        protected bytes. Only `.matchesColdFence` matches the earlier configuration.
        Never retry a mismatch by running the installer from the intake path.

        The live reader supplies ordered 8/32/64-bit accesses to trusted MMIO and
        pinned RAM, plus selector/data (PIO-only) fw_cfg reads. It exposes no general
        write, reset or DMA method. The check requires parked bus masters, the cold
        inventory and disabled fw_cfg DMA, non-overlapping low BARs and reset endpoint
        status. It checks SMMU control and acknowledgement, abort policy, queue bases
        and completed producer/consumer indices, all 64 abort-only STEs and all eight
        command slots at the trusted addresses. QEMU checks both acceptance and
        refusal after endpoint reactivation. A snapshot of matching state does not
        prove that a fence was continuously held, authenticate a handoff or grant
        permission for first user entry; those are separate platform obligations.
        """#)

        DocText("DeviceKit manager core").docHeading(1).tocID("devicekit-manager-core")

        DocMarkdown(#"""
        `TarwinDeviceKit` is the manager's testable decision core. The registry publishes the bus-independent states of DeviceKit.md §16.1 (`On`, `Idle`, `Standby`, `Off`); PCI D-state numbering remains confined to the kernel `DeviceSlot` power call. Its power-plane ordering is deterministic and dependency-correct: dependents suspend before suppliers and suppliers resume before dependents. Runtime suspension decisions are pure functions of the family-supplied idle delay, the first continuously idle instant and the strictest client power assertion. `NodeSupervisor` serializes the resulting driver `suspend`/`resume` calls and commits the §8.3 state edge only for the exact successful answer; failure leaves the prior state, and crash/restart/removal invalidates a late answer (DV-052). A replacement instance whose `start` fails remains in the same candidate's restart budget and backoff ladder rather than becoming a false success or a new matching round (DV-061). `HealthPingScheduler` implements §8.4 as per-process-instance generation-bound timing: only a timely answer to the exact outstanding ping clears the miss streak, late or stale answers do not, and two consecutive expired pings enter the ordinary `.hung` restart path rather than a parallel teardown policy; in the shared process model the declaration fans out through exact process membership so every served node restarts while the process itself is killed once (DV-057). The shell still owns bootstrap-channel transport, family idle detection, assertion lifetimes, driver-call transport, wake arming and the §16.3 300 ms hardware measurement.

        Match forms (`MatchForm`, DeviceKit.md Appendix A.2) read a list-valued property as each of its elements: equality, any-of, range, mask and prefix match when the whole value or any one element satisfies them, so a manifest dictionary naming one `compatible` string or one `_CID` matches a node that carries several (DV-109). Ranking is unchanged; registry queries keep exact equality.

        `projectHardwareNode` is the trusted-inventory half of that matching surface (DV-128). It turns a kernel hardware record into the node name and typed Appendix A.3 properties: unsigned PCI vendor/device, subsystem, class, revision and location facts plus boolean `power.wakeCapable`. Machine enumeration now carries firmware textual evidence beside the fixed-size kernel record as strict-UTF-8-validated `FirmwareMatchEvidence`: ACPI `_HID`, `_CID`, `_UID` and `_ADR`, and the device-tree canonical path plus complete compatible list. Evidence of an ACPI object accompanying a PCI function is keyed to that function, because the object is not a separate hardware node. The projection publishes the registered `acpi.hid`/`acpi.cid`/`acpi.uid`/`acpi.adr`, `dt.path` and list-valued `dt.compatible` properties and drops malformed transport evidence as a whole. The shell still owns decoding DeviceRoot records and transporting this variable-length sidecar evidence across the kernel boundary.

        `DeviceRootInventoryMirror` is the manager-side reconciliation decision core for those records (DV-129). A complete parent-first snapshot or the retained delta events of one revision become an explicit plan: compacted hardware-subtree removals first, additions second. Its optional firmware-evidence sidecar is keyed by hardware location, is carried only for additions and is inserted into those nodes' match properties by the same reconciliation transaction. Batching the whole revision is required so a provider and child removed together participate in one two-phase orderly script rather than interleaving per-event prepares and stops. Each removal plan carries the exact section 8.7 prepare/stop script before any registry mutation, so the shell can execute driver lifecycle calls and only then apply the plan. Orderly hot-unplug keeps its kernel evidence; a resynchronizing snapshot after a DeviceRoot lap has lost that evidence and therefore treats disappeared nodes as surprise removals. The kernel boot-local node identifier is also the manager registry identifier, the same identifier `DeviceRoot.createSlot` later names, while the salted stable identity remains the cross-boot identity. Unchanged hardware is not reinserted or transitioned, driver-published children disappear with their hardware provider's subtree, and malformed snapshots (zero or duplicate IDs, or a child before its parent) are rejected without mutation. Event reconciliation of one parentless node is benchmarked flat beside 4,096 unrelated hardware nodes. The shell still owns DeviceRoot record transport, executing the scripts and holding the registry lock.

        `DeviceKitHardwareAdditionDiscovery` is the hot-add half of section 8.7's rule that hot-plugged devices are matched like any other. After the mirror commits additions and the external device-policy store installs any stable-identity overrides for them, it consumes the plan in parent-first order rather than scanning the registry: every mirrored live addition is matched from its trusted projected properties through the active Driver API window and the registry's section 6.5 overrides, enters exactly one `DeviceKitManagerRuntime` supervisor and one `DeviceKitDriverUpdateCenter` row for the same node lifetime, and when a runnable candidate exists commits the public Discovered-to-Matching edge before contributing that node's probe action to one ordered batch. A partial registry commit is exact per node rather than silently dropping the prefix already live; repeated presentation of the same addition is inert rather than a second probe, a node with no runnable candidate stays Discovered with the supervisor's one section 6.3 Notice, and a registry lifecycle mismatch fails closed before divergent runtime state is created. The shell still owns the interposed policy-store installation, probe transport, execution of later lifecycle actions and the driver installation/catalog inventory that supplies candidates. Discovery of one addition is benchmarked flat beside 3,840 unrelated supervised devices.

        `HardwareRemovalExecution` is the asynchronous execution core for one of those plans (DV-162). It serializes exactly one driver call per hardware subtree, mints nonzero monotonically increasing call generations itself, makes `start` idempotent while a call is alive, and lets the shell retry only a transport-lost call: the retry's fresh generation makes a late answer to the earlier attempt stale rather than ambiguous. Only the exact outstanding generation completes a step; stale or foreign answers are inert. A driver-visible failure does not veto removal because section 8.7 has no cancel or unprepare edge: the exact node, operation and bounded `DriverError` are recorded in order and the mandatory prepare/stop sequence proceeds rather than leaving a partially quiesced provider plane behind. Empty and finished scripts mint no work, completed work is counted exactly, and independent subtree executions may run concurrently without sharing tokens. Driver-call transport, process death after a failed stop, kernel removal completion and registry application timing remain manager-shell obligations.

        `HardwareRemovalBatchExecution` supplies that interleaving policy for one reconciliation batch (DV-163). Independent provider-plane subtrees start together in deterministic plan order because section 8.7 orders no edge between them, while each subtree keeps its own one-call serialization; a batch whose root or node ownership overlaps is rejected rather than being serialized by answer-order accident. The batch mints one nonzero generation space across every subtree, so the shell neither namespaces answers itself nor risks accepting subtree 1's generation as subtree 2's. Completion and retry are indexed by token and root rather than rescanning unrelated removals, and the unfinished-subtree count is maintained incrementally. A retry requires the exact outstanding batch token; late answers to lost transport attempts are stale across the whole batch, foreign answers are inert, and driver-visible failures are recorded in answer order with exact root, step and bounded error without vetoing either their own mandatory sequence or an independent peer. `.finished` is the batch-wide barrier: only after every removal script completes may the shell apply the reconciliation plan's registry mutation and publish its additions. Driver-call transport, process death after a failed stop, kernel removal completion and the registry mutation itself remain shell obligations. Completion cost is benchmarked flat beside 2,048 unrelated live removal subtrees.

        `planDriverLaunch` composes DeviceKit.md §8.1 as one validated decision before process membership changes (DV-079). It revalidates the exact signed package and Driver API window at the launch boundary, requires a hardware node's exact slot lease while refusing one for a software node, restricts endpoint grants to manifest-declared used families, requires at least one initial endpoint per declared used family, and treats each grant's node as the consumer node whose binding may use it. First launch authority contains the executable, nonzero job memory/thread limits, one restart-state region, exactly the package's declared firmware resources, the family QoS/deadline ceiling and the validated sandbox. A later binding in the shared process model is only a per-node attachment carrying that node's slot and endpoint grants; it never receives a second job or restart-state region. Validation precedes binding and inconsistent binding mutations are rolled back. The shell still owns Launcher/job creation, executable lookup, bootstrap-channel transport, endpoint target selection and must unbind the node if a later external launch effect fails; process-registry lookups are indexed and benchmarked flat at 4,096 unrelated bindings.

        Registry lookups are indexed rather than full-device scans. Family, lifecycle-state and property-key membership is committed in the same mutation as the node record, exact property values and the remaining conjuncts are still checked against the complete node snapshot, and removal deindexes every fact. A query starts from the narrowest exact conjunct; because the state list is ORed, its union is materialized only when it can beat an existing family/property seed or when state is the sole indexed constraint. Provider-plane adjacency is likewise persistent indexed state committed with insertion and removal, so leaf-first hot-unplug ordering follows only the affected subtree. The 4,096-node benchmarks prove a one-node family query and a three-node removal order remain flat as unrelated registry population grows.

        Device-policy overrides of section 6.5 are active registry state rather than supervisor-local input (DV-069). The manager commits one validated complete replacement per node with its certified-policy or developer-mode origin, rejects contradictory or unbounded sets before mutation, logs both the previous and current bounded policy, and drops the active record when the node physically leaves the registry; persistent cross-boot policy belongs to the external policy store. A pin is exact: a missing, excluded or non-matching pinned driver leaves no fallback candidate. Lookup is direct per node and benchmarked flat at 4,096 unrelated devices.

        Stable node identity derivation is implemented as exact canonical decision logic (DV-056): BLAKE3 `derive_key` over the nonzero 256-bit device salt and length-prefixed bus-path/parent, bus-local-address and serial evidence, with separate domain strings for hardware-enumerated and driver-published nodes and a nonzero 128-bit truncation. Publication validation applies the same 256-byte address/serial evidence bounds before a child can enter the registry. Device-tree inventory supplies its canonical hardware path bytes directly (DV-058), so no shell-side reencoding exists on that path. The implementation is vector-tested against the published BLAKE3 `derive_key` vectors and exact canonical-identity digests. ACPI and PCI path evidence comes from the machine inventory (`pciBusPath`, the ACPI namespace path; DV-093). The shell still owns obtaining the persistent device salt, supplying canonical path evidence for other buses, and installing the returned identity in the registry transaction.

        USB enumeration and configuration selection are implemented as the DeviceKit-side decision core of DeviceKit.md §10.2 (DV-071). Device descriptors expose speed-correct control-endpoint evidence; configuration parsing validates the complete interface/alternate/endpoint hierarchy, contiguous interface numbering, alternate-zero presence, device-global endpoint ownership, speed-specific packet and interval rules, and mandatory SuperSpeed endpoint companions fail-closed. The SuperSpeedPlus isochronous companion is modeled exactly: the primary companion's declaration bit is valid only at SuperSpeedPlus, admits the four-opportunity Mult encoding only when set and supersedes the primary 16-bit byte count, which must then be zero; the declared secondary descriptor must occupy the next position with both reserved bytes zero, and its 32-bit service-interval count is bounded by the exact packet/burst/opportunity capacity, which reaches 65,536 bytes and therefore genuinely exceeds the primary field. Power admission applies the USB 2 mA/8 mA unit split, deterministic selection chooses the lowest-valued admissible configuration, and publication constructs exact device and alternate-zero interface nodes with registered `usb.*` properties and routable hub port paths. The parser is linear in the 64 KiB configuration window and benchmarked at that maximum. The xHCI hardware driver still owns control transfers, string retrieval, hub/port state machines, bandwidth and link-power programming, and kernel device-node publication.

        The `devicekit status` projection of section 21.4 is implemented as an immutable deterministic snapshot in ascending boot-node order (DV-059). Each row carries the exact registry node snapshot — lifecycle, power state, driver process, package version/digest and Driver API — plus the candidate-local restart ordinal also passed as `RestartInfo.count`; the backoff window's decaying failure count is not presented as restart history. The shell still owns assembling supervisor counts, applying any interactive visibility policy, formatting the table and the command-line transport.

        Structured manager logging implements the DeviceKit.md §21 decision side (DV-031). Registry lifecycle mutations emit typed `tessera.devicekit`/`lifecycle` events only after a legal transition is committed, including the final removal transition. `NodeSupervisor` carries exact node identity and buffers typed match, launch and restart records: an empty candidate set is DK-0001, a probe decline carries its bounded driver reason as DK-0002, start failure is DK-0003, a completed restart carries cause, monotonic duration and restart ordinal, and budget exhaustion is DK-0011. The shell must drain the bounded buffer with the actions of every supervisor call and hand the events to KMetal's log transport, which owns timestamps, log-list filtering, persistence and crash-report delivery.

        `FamilySessionRecovery` implements the direct-client half of DeviceKit.md §8.5.3 as exact decision logic (DV-053). A family client library captures its ordered stream-format, open-handle and subscription inventory when a strictly newer replacement endpoint appears; every connect/restore step is idempotent, uncertainty retries the same step, definite refusal asks the manager to replace the nonconforming instance, and a repeated failure discards old-generation progress. All state restoration completes before each affected stream receives exactly one `OVERRUN`, and only then does the session resume. Device removal is the only terminal application-visible failure. Family wire operations, endpoint transport, client mutation queuing and application stream delivery remain client-library integration obligations.

        `DriverSandbox` implements the authority inventory of DeviceKit.md §18.1 as exact decision logic (DV-032). A valid launch carries exactly one restart-state region no larger than the §8.5.2 1 MiB cap, nonzero memory and thread job limits, synchronous MTE whenever the CPU has MTE, and no representable network, presence or broad file-system authority. Slot authority compares node, IOMMU group and epoch, so a replacement instance never satisfies the old lease; consumed family endpoints compare node and family, while package resources are exact bounded opaque paths. Shared-model processes extend authority only for a newly bound node and revoke that node's exact epoch and endpoints together. The Launcher, job engine, kernel handle tables and package-resource service still own the actual enforcement, accounting and MTE hardware state.

        `FamilyAuthority` implements the client-admission rules of §18.4 fail-closed: kernel-only block/network interfaces, exactly one authenticated system service for service families, KMetal only after its entitlement decision, declared driver uses for bus/platform families, and exact vendor/product plus user consent for application device access. All three camera families — service-facing `Camera` and the distinct `CameraSensor`/`ImageSignalProcessor` hardware families — admit only the camera service (DV-060), preserving the privacy boundary while keeping the mandated pipeline usable. Process authentication, entitlement evaluation, consent storage and endpoint transport remain shell obligations.

        Driver-side family connection admission closes the `DriverContext.connect` half of that boundary (DV-081). Package validation now rejects a `uses` family that section 18.4 does not allow any driver to consume, even when the family exists in the catalog. At connection time the manager requires the exact driver entry's declared use, an exact launch endpoint grant for the consumer node and family, a live target node, and an already registered target endpoint; authority is decided before target lookup so errors do not probe the registry. Grant lookup is indexed and benchmarked flat beside 4,096 unrelated shared-process grants. The shell still owns NodeHandle resolution, endpoint object construction, family-specific session policy and typed client transport.

        `DeviceKitManagerRuntime` is the manager lifecycle composition those pieces answer to: one serialized decision machine the DeviceKit manager shell puts behind its lock or actor. It owns every node's `NodeSupervisor`, the process membership registry, the per-instance health schedulers and the live restart backoff timers, applies section 6.5 overrides centrally at discovery, and answers every event — discovery, probe and start answers, power-call outcomes, process exit, health-timer evaluation, ping answers, restart-timer fires and removal — with one ordered batch of exact actions, bootstrap pings and timer armings. Failure ownership is exact: a process exit whose termination the manager already ordered (the kill after a hang or crash declaration, the stop of a removed node) is swallowed rather than consuming the section 8.5.4 budget twice, while an unordered exit is a failure of exactly the bound members of that process in ascending node order. Instance ownership is exact too: the shell's nonzero instance token distinguishes a replacement from the instance it replaces even though section 8.6 reuses the logical process key, so the old instance's late exit can never unbind the replacement's membership or end its health evidence. Restart backoff timers are owned per node with strictly increasing nonzero generations; a stale, superseded or never-armed fire is inert before it can launch a replacement the budget did not admit. Removal retires the timer, unbinds the membership, ends the last member's health evidence and forgets the terminal supervisor, so hot-plug history cannot grow the runtime. Lookups are indexed by node and process key: health evaluation and exit fan-out cost the one process's membership however many unrelated devices are supervised, benchmarked flat beside 4,096 other nodes. The shell still owns processes, channels, the monotonic clock, timers, kernel containment, the log transport and the launch/sandbox enforcement those actions describe.

        Hot-unplug commitment is exact across the asynchronous section 8.7 script (DV-165). `nodeRemovalBegan` commits each scripted node before the first prepare or stop driver call: the visible lifecycle still reaches Removed only after the script, but in-flight probe, start, power and restart answers become inert, any armed replacement timer is retired so its queued fire is stale, and a crash or hang orders only the idempotent kill rather than consuming the restart budget or launching a replacement for a device that is leaving. `DeviceKitHardwareRemovalCoordinator` composes that commitment with `HardwareRemovalBatchExecution`: it commits every scripted node before minting work, keeps independent subtrees concurrent and each subtree serialized, and at the batch-wide barrier retires every node from `DeviceKitManagerRuntime` exactly once in deterministic leaf-to-root order. The shell still transports the driver calls, executes process-stop effects and drains logs.

        `DeviceKitHotplugReconciliation` closes the whole hot-plug batch across that asynchronous boundary (DV-166). It is serialized with both `DeviceKitManagerRuntime` and `DeviceKitDriverUpdateCenter`: removal commitment retires every scripted node's update row before the first prepare or stop invocation, so a late idle timer or replacement answer can never start update work for hardware that is leaving. A removal batch that is not finished makes registry publication inert; the final driver answer is one serialized event that retires supervision and terminal update state, applies the DeviceRoot mirror plan, installs each committed addition's stable-identity override policy before its first match, and only then emits parent-first probe actions. Addition publication admits exactly the node lifetimes that enter matching or end unmatched into the update center before those effects can execute; nodes never committed to the registry acquire no update state. The merged lifecycle batch orders removal retirement before addition probes, immediate addition-only revisions publish at start because their barrier already exists, and a malformed policy snapshot fails closed before any addition mutation while already-removed hardware still leaves the registry. A partial registry application is neither hidden nor treated as complete: already committed additions are discovered exactly once, uncommitted additions are named per row, and the same transaction can be retried for the remaining suffix after the shell repairs capacity or inventory evidence. Publication of one addition is benchmarked flat beside 3,840 unrelated supervised devices.

        `DeviceKitHotplugShellExecutor` is the canonical invocation adapter around that transaction. It keeps the reconciliation pure while removing every shell's need to reinterpret its effect batches: the same serialized event carries the manager runtime and driver-update center, initial and subsequently issued prepare/stop calls reach exact driver-transport capabilities with their batch-wide generations, transport retry re-enters the transaction before a fresh token is invoked, stale answers invoke nothing, and removal-retirement, probe, process, ping and timer effects are dispatched in the transaction's merged causal order. Supervisor lifecycle actions are granular capability invocations, while restart-backoff actions remain diagnostic hooks and generationed timer rows remain the sole timer authority. Partial publication retries execute only the incremental lifecycle the retry itself produces because the underlying transaction is idempotent. The fan-out over independent removal subtrees is benchmarked linear in batch width. The shell still owns DeviceRoot transport, the driver/process/channel/timer implementations behind those capabilities, maintenance of the external policy/catalog snapshots it presents, and the manager serialization around each event.

        The runtime also owns exact outstanding-request accounting for the DK-0050 diagnostic of section 21 (DV-164). The shell reports every change of a node's outstanding client-request count — the same reports the update coordinator consumes — and the runtime keeps exact nonzero counts indexed by node, inert for devices it does not supervise. A removal with requests still outstanding emits exactly one typed `deviceRemovedWithOutstandingRequests` event at Notice in category `lifecycle`, attributed to the exact node and stable identity and carrying how much work was in flight, after the supervisor's own removal records so the log reads in causal order; the count is forgotten in the same event, post-removal reports are inert, and neither repeated removal events nor hot-plug churn can re-report or grow the record. `DeviceKitLogPayload.diagnosticCode` binds every diagnostic payload to its exact section 21 code — match failures to DK-0001 through DK-0003, restarts to DK-0010, budget exhaustion to DK-0011 and removal-with-outstanding-requests to DK-0050 — so no downstream transport can misfile the record. The kernel's independent completion of the outstanding requests themselves with `DeviceRemoved` (DV-020), the data-path meaning of a request and the log transport remain kernel and shell obligations.

        Its update coordinator implements DeviceKit.md §8.8 as pure decision logic. The shell reports installations, every zero/nonzero transition of a node's outstanding-request count, idle timers and replacement completion; the coordinator requires one continuous 100 ms idle interval, starts the ordinary restart path with `StopReason.update`, and zeroes restart state exactly when the version changes. Multiple updates before replacement collapse to the newest installed offer, and time spent inside one replacement never counts as idle time for a newer offer (DV-014).

        `DeviceKitDriverUpdateCenter` closes the fleet-wide asynchronous ownership of that update path (DV-167). Update state exists only for explicitly discovered live nodes; installation or request-count reports for unknown or removed hardware are inert and cannot allocate rows. The center arms exact nonzero idle-timer generations at the continuous idle deadline, rearms a consumed early fire rather than assuming completion, retires superseded deadlines by generation, and starts replacement only through one exact start token carrying the `StopReason.update` instruction and restart-state zeroing decision. Only that exact in-flight generation completes the replacement; completion of the old lifetime remains inert even if the boot-local node identifier is admitted again. A newer offer installed during replacement begins its own continuous 100 ms interval only at the exact completion and exact outstanding count. Removal commitment before hot-unplug's first driver call drops pending offers, timer ownership and replacement-completion ownership immediately, because removal has no cancel edge and a late timer or completion must never launch or account update work for hardware that is leaving. Installation is indexed by node and benchmarked flat beside 4,096 unrelated live nodes. Installation transactionality, process replacement, the kernel restart operation, boot-storage rollback and transport of the ordinary restart path remain shell/integration obligations.

        `DeviceKitDriverUpdateShellExecutor` is the canonical invocation half of the same boundary. Installation, request-count, idle-timer and replacement-completion events still enter the center first; only the exact decision they produce reaches shell capabilities, and the adapter invokes timer armings and replacement starts before returning the decision as bookkeeping evidence so no shell can confuse invocation with completion or dispatch one half while forgetting the other. Stale generations invoke nothing. The executor remains stateless and serialized with the center; the shell still owns the process-replacement machinery, monotonic timer implementation and exact completion report.

        The section 20.4 fuzzing boundary is implemented as deterministic campaign machinery (DV-066). `runDeviceKitFuzzCampaign` is explicitly two-sided — family-protocol bytes or simulated-device-response bytes — and owns bounded SplitMix64 mutation, edge-integer injection, coverage-based corpus admission, cooperative operation budgets and byte-exact failure reproduction. Adapters report wrong-client delivery, memory-canary corruption, loss, duplication, invariants or budget exhaustion as typed outcomes; a target that consumes no work cannot pass. Persistent corpora, continuous CI scheduling, process isolation and the live DeviceKit watchdog remain composition obligations, as does each family/device adapter's interpretation of the bytes.

        The low-speed bus families of DeviceKit.md section 10.3 are implemented as the DeviceKit-side admission decision core (`Sources/TarwinDeviceKit/LowSpeed.swift`). `GpioLineBroker` owns exact line arbitration: every line is exclusively owned by one consumer node and binding epoch, acquisition of an owned line is refused rather than silently idempotent, direction and interrupt-trigger configuration validate against per-line hardware capabilities, a direction change disarms any armed trigger because edge evidence never survives pin reconfiguration, arming requires a configured input, and hot-unplug revocation is indexed per consumer so it costs exactly the lines held, never the controller population; a replaced driver's stale epoch can neither reconfigure nor release the replacement's lines. I2C admission rejects the reserved seven-bit groups (general call, start byte, CBUS, high-speed master codes, ten-bit prefixes and the device-ID group), bounds ten-bit addressing to 0x3FF, requires the controller's speed mode, enforces per-segment byte limits, keeps the zero-length probe write as a whole-transfer-only form because a repeated start after a probe has no defined target meaning, and caps repeated-start chains at 64 segments; zero-length reads are unrepresentable. I3C admission bounds dynamic targets to seven bits, excludes the low reserved group, the broadcast address and every one-bit-away broadcast-collision address, and admits only nonzero bounded private-transfer payloads. SPI admission validates chip select, mode, word length and clock against exact controller shape evidence and requires the byte count to end on a whole word boundary because a partial final word cannot clock. UART line validation bounds baud rate and data bits and refuses the unrepresentable five-data-bit two-stop-bit frame. SDIO admission reserves function zero for the host driver's own maintenance channel, bounds register evidence to the 17-bit direct space, and admits only exact bounded transfers: byte mode is bounded by trusted effective function/host evidence inside the wire protocol's one-to-512-byte range (with the controller performing the wire encoding for 512), while block mode carries one to 511 blocks because block-count zero is the wire encoding's unbounded form, with each block bounded by trusted effective evidence inside the SDIO one-to-2,048-byte range. Transfers remain asynchronous with completion through ports: the controller driver owns the wire, the clocking, the transfer engine, dynamic address assignment, command sequencing and completion transport.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
