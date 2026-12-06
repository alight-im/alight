import DocKit

/// Specification audit for §19, Device access and the kernel side of DeviceKit. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 22338–24155.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§19 Device access and the kernel side of DeviceKit — Partial", path: "tarwin/spec-audit/systems/19-device-access-and-the-kernel-side-of-devicekit")
enum Section19DeviceAccessAndKernelSideOfDeviceKitAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 22338–24155. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "22338-24155")
            .docAttribute("audit-source-sha256", "93f1edcae802e55c02e4807536f4e80cfe8c355f2b4a337f692a2bf45116dc22")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the changes of 16163, 16182, 16197 and 16199; read, not
          run), §19.1 and §19.5. Virtio modern-MMIO multi-queue establishment now
          follows the network and block queue order exactly, publishes all queue memory
          before queue-ready and stops at the first failure. Hot-plug resource
          assignment recursively numbers bridge hierarchies within the reserved bus
          window, derives recursive megabyte-granular memory windows, falls back from
          prefetchable to non-prefetchable space as one hierarchy and fails closed with
          exact no-room/no-bus evidence. UFS exposes discard only behind READ
          CAPACITY(16) LBPME and Block Limits VPD evidence and emits bounded one-
          descriptor UNMAP commands from private control memory. HID sensors add
          linear acceleration, step counts, hinge angles and unit-exponent-correct
          temperature shifting. These remain simulated or host-tested driver
          mechanisms without physical-device acceptance. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "22340-22352")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15912, 15992, 15999, 16073, 16144, 16153 and
          16160; read, not run), §19 with DeviceKit §§8.5 and 10.2. USB configuration
          selection now falls back across bandwidth-refused configurations in
          deterministic power-plus-bandwidth order (PD-135), and over-current retracts
          the device, refuses further reset/enumeration while the condition persists
          and recovers when it clears (PD-136). Driver restart state zeroing is an
          exact-token idempotent asynchronous operation whose manager-side failure is
          shell invariant failure rather than driver failure (DV-148). virtio-blk
          multi-queue composition, virtio PCI transport establishment with MSI-X vector
          binding, Adreno device facts and the xHCI mass-storage boot transport add
          mechanism coverage. None is physical-device evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "22354-22364")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15836, PD-134; read, not run), USB
          power budgeting in DeviceKit §10.2. A bus-powered hub's upstream
          budget is now live aggregate state: the hub's selected-configuration
          and controller current are charged first, every configured descendant
          is charged upward through each consecutive bus-powered hub, charging
          stops at a self-powered hub, and removal releases exactly that
          charge. The downstream port keeps its USB 2 or USB 3 unit-load cap,
          so spare aggregate power never makes one port high-power. Host USB
          enumeration evidence only; no physical controller or device-tree
          composition exercised it. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "22366-22375")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15782, DV-147; read, not run),
          §19.6 and DeviceKit §8.5.4. Replacement-backoff timers are now
          shell-owned exact tokens in `DriverRestartTimerQueue`: at most one
          live timer per node, rearming or cancellation retires every older
          generation, due tokens are popped once in deadline order with equal
          deadlines in insertion order, and launching or failing the binding
          implicitly cancels the timer through the effect batch. Superseded
          entries are lazily discarded and compacted once they outnumber live
          work rather than retained as restart history
          (`tarwin-device/restart/Sources/TarwinDeviceRestart/Timers.swift`).
          Host tests and a scale benchmark only; no DeviceKit manager process or
          kernel composition runs the queue. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "22377-22388")

        DocMarkdown(#"""
        Folded at 15604 (the change of 15602, the PCI DV-143; read, not
          run), §19.2. PCI slot power and reset are now mutually exclusive at
          the serialized controllers: `KernelDeviceContext` refuses a power
          call with `busy` while the slot's reset controller is pending and a
          reset while the power controller has a pending target, controller
          state authoritative because a power transition can still be in its
          power-domain phase before the first bus write; `PciFunctionControl`
          is the single PCI endpoint composition behind
          `DeviceCallMachine.controlHardware`, adding the hardware-sequence
          exclusion as defense in depth
          (`tarwin-device/Sources/TarwinDevice/PciControl.swift`,
          `tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceContext.swift`).
          Host tests only. Note: the decision row landed as DV-143, an
          identifier the file already carries for the transparent-restart
          containment decision — the duplication is recorded in this round's
          header. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "22391-22406")

        DocMarkdown(#"""
        Folded at 15580 (the change of 15575; read, not run), §19.2. The
          driver-restart orchestrator now contains faults raised during restart
          startup, so a faulting driver does not take the restart composition
          with it
          (`tarwin-device/restart/Sources/TarwinDeviceRestart/Orchestrator.swift`).
          Host tests only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "22408-22413")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15457, 15506 and 15515; read, not
          run), §19.2. PCI power management is the PCI half of
          `DeviceSlot.setPowerState`: capability discovery, the D0-to-D3hot
          PMCSR state machine, the mandatory transition delays and the D3cold
          split between bus power and main power
          (`tarwin-device/Sources/TarwinDevice/PciPower.swift`), nothing
          sleeping, allocating or locking, transitions polled to completion
          through the idempotent platform endpoint. 15506 adds the
          driver-restart package: restart isolation and state handoff behind a
          `DriverRestartCenter`
          (`tarwin-device/restart/Sources/TarwinDeviceRestart/Center.swift:34`),
          its design decisions recorded at 15515. Host tests only; no device
          of the linked kernel is power-managed or restarted through either.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "22415-22428")

        DocMarkdown(#"""
        Folded at 15365 (the change of 15309; read, not run), §19.1. Platform
          enumeration now carries serial-bus connections: ACPI serial-bus resource
          descriptors distinguish SPI and UART with their controller/address
          facts, and devicetree child nodes behind SPI controllers or UARTs expose
          typed bus placements rather than being flattened into memory registers
          (`drivers/platform/Sources/PlatformDevices/ACPI.swift:154` to `:193`;
          `DeviceTree.swift:62` to `:64`, `:546`; `Node.swift:83` to `:91`).
          This is enumeration data only; no SPI/UART driver or DeviceKit service
          composition consumes it yet. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "22430-22438")

        DocMarkdown(#"""
        Folded at 14905 (the change of 14863, PD-133; read, not run): a native
          xHCI `UsbHostEnvironment` (`drivers/usb/Sources/NativeUsbHost/NativeUsbHost.swift`)
          now separates kernel resources from peer-service transport. It is
          constructed with the exact register-aperture length of the DeviceRoot
          record, maps exactly one MMIO range with device-register attributes,
          acquires the slot's own IOMMU domain, uses the wired interrupt or
          allocates one MSI/MSI-X vector and refuses any other inventory, and makes
          USB DMA a page-rounded device-shareable Memory object pinned once as a
          bidirectional IOVA span — contiguous in IOVA space, not physical. Release
          closes the DmaBuffer before the CPU unmap and Memory close, placing
          §19.4 rule 3's synchronous invalidation before page reuse. Input, sensor
          and client-stream construction stay behind `NativeUsbPeers`. This is the
          first driver-side composition of the §19.2 slot and §19.4 DMA rules for a
          real host controller outside tests; it runs on no hardware or linked
          kernel yet, and the peer transport is a boundary, not a service. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "22440-22455")

        DocMarkdown(#"""
        Folded at 14096 (the change of 14040, PD-129 and PD-130;
          `InterpreterTests.testBCDConversionsFollowTheTableWidthAndRejectBadDigits`
          run here, 1 passed): the driver-side AML interpreter's `Timer` is the
          machine host's monotonic 100 ns clock or a refusal, never the
          interpreter's progress count; `FromBCD` rejects a non-decimal nibble and
          `ToBCD` rejects decimal output wider than the definition table's integer
          width, both as `numericOverflow` before the target is written. This is
          firmware-enumeration correctness evidence for §19.1's rule against
          invented evidence. No composed kernel or device manager consumes the
          interpreter's namespace. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "22458-22467")

        DocMarkdown(#"""
        Folded at 13808 (the change of 13776, PD-125/PD-126; read, not run):
          `drivers/usb4` adds a regular-Swift USB4/Thunderbolt host-interface and
          control-channel mechanism. `Usb4ControlChannel`
          (`drivers/usb4/Sources/Usb4/HostInterface.swift`) programs the NHI ring
          pair, posts receive frames, serializes at most four sequence-numbered
          requests, validates CRC32C and frame shape before parsing, matches
          responses by route/port/space/offset/sequence rather than arrival order,
          retries and times out requests, and surfaces hot-plug events;
          `Usb4Enumerator` (`Topology.swift`) walks router and adapter
          configuration spaces once and records inaccessible fabric rather than
          guessing. **Gaps, by the package's own README:** tunnel establishment,
          the user-approval gate for PCIe tunnels, interdomain service, retimer
          access and the DeviceKit driver object that binds a PCI function are not
          here; this is simulation-tested user-space driver machinery, not a
          composed Tarwin device driver. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "22469-22483")

        DocMarkdown(#"""
        Folded at 13729 (the change of 13706; read, not run): the virtio hostile
          device fuzz harness now parameterizes the exact MMIO and PCI register
          layouts and access widths, judging transport accesses against the common
          layout rather than one fixed MMIO map. This strengthens negative evidence
          around device transport probing and queue installation; it adds no driver
          mechanism and no new open defect. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "22485-22490")

        DocMarkdown(#"""
        Folded at 13659 (the change of 13573; read, not run): the AML
          interpreter's predefined `_OSI` interface query now answers `Ones` at the
          caller table's integer width — all 64 bits for a revision-2/wide table
          and 32 bits for narrow firmware — rather than leaking bits a narrow caller
          cannot represent (`drivers/platform/Sources/PlatformDevices/AMLInterpreter.swift:977`).
          The tests evaluate both direct and in-method queries in both widths. This
          is small firmware-interface correctness evidence for platform device
          enumeration; no composed kernel consumes the result. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "22492-22499")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13358 and 13528; read, not run): USB HID
          input and sensor reports are now stamped in the host controller driver's
          interrupt path with the system monotonic clock
          (`drivers/usb/Sources/UsbHostDriver/Driver.swift:25`,
          `drivers/usb/Sources/UsbHID/UsbHID.swift:242`), not with the USB frame
          counter; and virtio-net negotiates HOST_TSO4/HOST_TSO6/HOST_ECN with exact
          feature dependencies and publishes TCP segmentation only after the whole
          superframe layout, pseudo-header seed, header length and family feature
          validate (DV-132). The first is driver-mechanism evidence for truthful
          input timestamps; the second implements part of §21.4 in a device driver.
          Neither reaches a composed Tarwin device stack. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "22501-22511")

        DocMarkdown(#"""
        Folded at 13072 (AH-080, the change of 13023; read, not run), §19.1's
          hot-plug evidence. The hosted PCI machine now models hot-plug slots as
          register behavior rather than a presence bit: slot-feature facts,
          link-training and command-completion timing, attention-button events,
          power faults and powered-off access in
          `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PCIExpress.swift`.
          `tarwin-arch-hosted/kernel-ports/Tests/TarwinArchHostedDeviceTests/HotPlugTests.swift`
          drives tarwin-device's real `PciHotPlugSlot` through discovery, card
          arrival, button-requested orderly removal and surprise power-fault
          removal over that model. **Gaps:** this is hosted-machine evidence, not
          target hardware; it does not compose hot-plug events into the hardware
          registry or DeviceKit manager, and the booted kernel still does not run
          the enumeration path.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "22513-22525")

        DocMarkdown(#"""
        §19.1: hardware registry and unplug
          `tarwin-device/Sources/TarwinDevice/HardwareRegistry.swift`, over caller
          storage with indexed lookups (DV-091). ACPI namespace enumeration by an AML
          interpreter checked against ACPICA
          `tarwin-device/Sources/TarwinFirmware/AcpiDevices.swift` (`devices`),
          `AcpiNamespace.swift` (`load`) (DV-085, DV-086); PCI wired-interrupt
          routing from `_PRT` `AcpiRouting.swift` (DV-090); device tree
          `FirmwareMmio.swift`. The inventory itself is composed by
          `enumerateMachine` `tarwin-device/Sources/TarwinFirmware/MachineInventory.swift`
          from the firmware devices, the ECAM walk of every host bridge, per-function
          BAR, power and ACS evidence `PciEvidence.swift` (`probePciFunction`,
          `pciIsolationGroups`) and `_PRT` routing, into the snapshot
          `HardwareRegistry.stage` takes (DV-093); tests
          `tests/TarwinDeviceTests/MachineInventory.swift`. **Gap:** no booted kernel
          image calls it yet (it needs the kernel's ECAM mapping and the security
          owner's device salt); ACS and BAR behaviour is checked against a simulated
          configuration space, not hardware; disabled interrupt link devices are programmed (DV-094)
          against fixture firmware only; `TarwinFirmware` uses allocating containers and is not held to
          the allocation-disabled compile (DV-092).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "22526-22544")

        DocMarkdown(#"""
        §19.1 registry record, read at 2449: `HardwareDevice`
          (`HardwareRegistry.swift:57`) carries identity, class, parent, IOMMU
          group, register apertures, wired interrupt count, power states and wake
          capability; `RegistryEvent` distinguishes orderly from surprise removal
          and `change(deviceRoot:after:)` refuses a reader without `DeviceRoot`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "22545-22549")

        DocMarkdown(#"""
        Folded at 11892 (DV-122, the change of 11852; read; the three focused
          tests run here, one passed each), §9.4's DeviceRoot row ("create
          `DeviceSlot`s and grant them to drivers") with §19.1–2.
          `deviceRootCreateSlot` is the same generated number, 68096, in the
          kernel and LibTessera tables
          (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:210`,
          `libtessera/app/Backend/Tarwin/CallNumbers.swift:210`). The provider
          has the fixed three-word shape and no tail arguments
          (`tarwin-device/Sources/TarwinDevice/DeviceRootCalls.swift:21` to
          `:41`). Its kernel context proves the resource handle through the
          caller's table, accepts it only when the device space recognizes the
          kernel-registered DeviceRoot authority, proves the driver handle as a
          Process with Manage, creates the node slot through the existing
          group-isolation path, notifies the machine and installs the new handle
          in the manager caller's table
          (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceContext.swift:190`
          to `:259`). The native manager proxy carries root, node and driver in
          that order and treats a successful answer with handle zero as
          malformed (`devicekit/tarwin/Sources/NativeDriverKit/NativeDeviceAccess.swift:64`
          to `:80`). `DeviceSpaceTests.testDeviceRootCreateSlotCallUsesTheKernelAuthorityPath`
          enters through the provider, uses the created slot and refuses another
          resource (`tarwin-device/kernel/Tests/TarwinDeviceKernelTests/DeviceSpaceTests.swift:228`
          to `:242`);
          `NativeDeviceAccessTests.testDeviceRootCreateSlotCarriesRootNodeAndDriver`
          checks the user-side wire order. **Gaps that stand:** outside that
          test nothing constructs a `DeviceRootCalls` provider, and neither the
          linked kernel nor the conformance guest routes the number; the
          hardware behind the passing test is the test board. The dispatched
          test proves only the success path and one wrong-resource refusal.
          Wrong types, dead names, unknown/unassignable nodes, failed isolation
          and a group already assigned are covered only through the lower
          direct-context test (`DeviceSpaceTests.swift:244` to `:284`), not
          through the new provider; no test found covers a driver Process handle
          without Manage or exhaustion of the slot/handle pools on either path.
          Enumeration/change-reading and
          any further grant surface still have no calls, as open question 14
          below says; transferring the created handle to the driver is the
          ordinary channel mechanism, so no complete manager-to-driver grant is
          yet exercised in a kernel.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "22550-22588")

        DocMarkdown(#"""
        §19.2: write filter `PciConfigWriteFilter.swift:13`; power and reset
          `PowerReset.swift:6`; firmware calls `FirmwareCall.swift:6`. Every row of
          the table has a call provider: `MmioCalls.swift` (`mmioRanges`, `map`),
          `Interrupts.swift` (`interrupts`, `allocateVectors`), `DomainCall.swift`
          (`iommuDomain`), `ConfigCalls.swift`, `PowerReset.swift`
          (`DevicePowerCall`, `DeviceResetCall`), `FirmwareCall.swift`.
          **Gap, read at 2449:** each provider ends at a context protocol
          (`MmioCallContext`, `InterruptsCallContext`, `SlotDomainCallContext`,
          `SlotConfigContext`, `SlotPowerContext`, `SlotResetContext`,
          `FirmwareCallContext`, `DmaCreateContext`, `DoorbellCallContext`) and at
          hardware protocols (`DevicePowerHardware`, `DeviceResetHardware`,
          `DmaCallPlatform`) that only host tests implement, so no slot operation
          reaches a device in a kernel. The same holds for the register and table
          memory of the four IOMMU backends (`VtdRegisters`, `VtdTableMemory`,
          `Smmuv3Registers`, `Smmuv3Memory`, `AmdViRegisters`, `AmdViMemory`,
          `RiscvIommuRegisters`, `RiscvIommuMemory`): §19.4 rule 1 has not run
          against an IOMMU, emulated or real, outside the cold-machine SMMUv3
          fence of the W1 bootstrap (`VirtBootFence.swift`).
          Narrowed by DV-096: `tarwin-device/kernel` (`TarwinDeviceKernel`) holds
          the native kernel's `DeviceSlot` objects
          (`Sources/TarwinDeviceKernel/KernelDeviceSpace.swift`) and
          `KernelDeviceContext` (`KernelDeviceContext.swift`) conforms to
          `SlotConfigContext`, `SlotPowerContext` and `SlotResetContext` over the
          real `KernelCallContext`, so `configRead`, `configWrite`, `setPowerState`
          and `reset` run from a handle name to the composition's hardware, and
          closing the handle or the driver's death revokes the group in the
          mandatory order (`kernel/Tests/TarwinDeviceKernelTests/DeviceSpaceTests.swift`).
          Narrowed by DV-097: the slot object carries its `MmioRange` objects and
          `KernelDeviceContext` conforms to `MmioCallContext`, so `mmioRanges` and
          `MmioRange.map` run from a handle name to the composition's
          `DeviceCallMachine.mapRegisters`
          (`kernel/Tests/TarwinDeviceKernelTests/MmioRangeTests.swift`).
          Narrowed by DV-098: the slot object carries its `IommuDomain` and the
          space pools `DmaBuffer` objects; `KernelDeviceContext` conforms to
          `SlotDomainCallContext` and `DmaCreateContext`, so
          `DeviceSlot.iommuDomain` and `DmaBuffer.create` run from a handle name to
          the composition's `DeviceDmaHardware`, and closing a buffer or revoking
          the group retires the mappings before unpinning and before reset
          (`kernel/Tests/TarwinDeviceKernelTests/DmaTests.swift`). The model
          behind those tests is the test board's, not an IOMMU.
          Narrowed by DV-107: `IommuDma`
          (`kernel/Sources/TarwinDeviceKernel/IommuDma.swift`) is a
          `DeviceDmaHardware` over a backend through
          `DmaTranslation` (`Sources/TarwinDevice/DmaTranslation.swift`), with
          `IommuDomains` holding a domain per group and `IommuTeardown` blocking
          the group's requesters after reset. The device calls now run over the
          kernel's RISC-V IOMMU driver against an emulated unit, and what a device
          reaches is read from that unit's walk
          (`kernel/Tests/TarwinDeviceKernelTests/IommuDmaTests.swift`); each
          backend's adapter is checked against its own emulated walk
          (`testServesTheKernelDmaPathAsATranslation` in
          `tests/TarwinDeviceTests/{Smmuv3,Vtd,VtdScalable,AmdVi,RiscvIommu}.swift`).
          Still open here: `DmaMemoryPins`, the boundary to `tarwin-mm`, has no
          conformer outside tests, and no kernel composes any of the backends.
          Narrowed by DV-099: the slot carries its `Interrupt` objects;
          `KernelDeviceContext` conforms to `InterruptsCallContext` and
          `InterruptCallContext`, so `DeviceSlot.interrupts`,
          `DeviceSlot.allocateVectors` and `Interrupt.complete` run from a handle
          name to the composition's `DeviceInterruptHardware`, and
          `KernelDeviceSpace.deliver` is the lock-free entry the interrupt handler
          calls (`kernel/Tests/TarwinDeviceKernelTests/InterruptTests.swift`). The
          port packet of §18.2 rule 1 is not exercised: the tests read the
          object's signals. (Corrected at 4111: the sentence said no kernel
          implements `Object.waitAsync`; since 4047 `TarwinIPCKernel` has the
          observers, section 9, and no test joins them to an `Interrupt`.)
          Narrowed by DV-100 (the change of 4490, folded at 4581):
          `KernelDeviceContext` conforms to `FirmwareCallContext`
          (`kernel/Sources/TarwinDeviceKernel/KernelDeviceFirmware.swift:47`),
          so `DeviceSlot.firmwareCall` runs from a handle name to the
          composition's `DeviceFirmwareHardware` (`:11`). The call is admitted
          under the device lock, the input words are copied with no lock held,
          and it is admitted again under the hold that covers the invocation,
          so a slot revoked, a device removed or a reset begun during the copy
          does not reach firmware; a pending reset or power transition answers
          `Busy`. `kernel/Tests/TarwinDeviceKernelTests/FirmwareTests.swift`
          (run here at 4581, 9 passed). The only `DeviceFirmwareHardware` other
          than `NoDeviceFirmware`, whose devices have no services, is the test
          board's (`Tests/TarwinDeviceKernelTests/Board.swift:358`): no source
          builds a service table from ACPI methods or SCMI messages, which is
          what the row of §19.2 names.
          Narrowed by GP-052 (the change of 4533): `KernelGpuDoorbellContext`
          conforms to `DoorbellCallContext`
          (`tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelDoorbellContext.swift:38`;
          section 22.3).
          Narrowed by DV-101 (the change of 4957, folded at 5046; read, tests
          not run): `KernelDeviceContext` conforms to `DoorbellCallContext`
          (`kernel/Sources/TarwinDeviceKernel/KernelDeviceDoorbells.swift:12`),
          so `MmioRange.grantDoorbell` runs from two handle names to the
          composition's `DeviceDoorbellHardware`
          (`kernel/Sources/TarwinDeviceKernel/DeviceDoorbells.swift:7`:
          `designates`, `install`, `unmap`), with the grant records in
          `KernelDeviceSpace`: made under the device lock, one client a page
          until the lease ends, and removed in the registry's `revokeMaps` step
          before the group is reset
          (`kernel/Tests/TarwinDeviceKernelTests/DoorbellTests.swift`, seven
          tests). The conformers of `DeviceDoorbellHardware` are
          `NoDeviceDoorbells` (`:30`), which grants nothing, and the test board
          (`Tests/TarwinDeviceKernelTests/Board.swift:324`). **Two providers:**
          `MmioRange.grantDoorbell` now has two native contexts,
          this one and `KernelGpuDoorbellContext` of `tarwin-gpu` (GP-052,
          above and section 22.3), each with grant records of its own (in
          `KernelDeviceSpace` here, in `KernelDoorbellSpace` there); no
          composition registers either, and a kernel that registered both
          would keep two records of who holds a page.
          Still open: the hardware behind
          `DeviceCallMachine` (`configSpace`, `controlHardware`, `mapRegisters`,
          `teardown`, `isolate`, `interrupts`) is supplied only by the package's tests (`dma` and the
          requester half of `isolate` and `teardown` have `IommuDma`, `IommuDomains.attach` and
          `IommuTeardown` since DV-107, over memory pins only tests supply); no linked kernel
          constructs the space; and no system call creates a slot (open
          question 14).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "22589-22699")

        DocMarkdown(#"""
        §19.3: cache policies `kcore/Sources/KCore/CachePolicy.swift:7`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "22700-22700")

        DocMarkdown(#"""
        §19.4: random IOVA and invalidation before reuse
          `tarwin-device/Sources/TarwinDevice/Dma.swift:9`; peer DMA `PeerDma.swift:15`;
          Intel VT-d tables. SMMUv3 `Smmuv3.swift`, RISC-V IOMMU `RiscvIommu.swift`,
          AMD-Vi `AmdVi.swift` and `Ivrs.swift` (DV-088), with v2 tables and
          PASID process contexts in `AmdViShared.swift` (DV-089). **Gap:** no
          backend services device page requests (PRI), so a shared process page
          must be pinned; AMD-Vi interrupt remapping is not implemented; the
          AMD-Vi bit layouts are unverified against hardware.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "22701-22708")

        DocMarkdown(#"""
        §19.3: `mapSlotRegisters` (`Slot.swift:89`) refuses a range outside the
          slot's aperture, write-combining for anything but an aperture marked as
          a frame buffer, and hands the mapping to a closure that must map it
          non-executable.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "22709-22712")

        DocMarkdown(#"""
        §19.5: see §37 A.4; the idle declaration that gates notifications is
          `tarwin-ipc/Sources/TarwinIPC/RingEndpoint.swift:53`. §19.6: the ordered
          stop (keep requests, quiesce interrupts, revoke MMIO, retire DMA, reset),
          resume (replay block requests, resume network queues, signal `OVERRUN`)
          and removal (`DeviceRemoved`) are `DeviceRestartCoordinator`
          (`tarwin-device/Sources/TarwinDevice/DriverRestart.swift:134`) with the
          budgets of rule 6 at line 67; backoff
          `tarwin-device/Sources/TarwinDeviceKit/RestartBudget.swift:20`; replay
          `tarwin-block/Sources/TarwinBlock/PortBlockQueue.swift:131`; lost
          transmissions `tarwin-net/Sources/TarwinNet/InterfaceTx.swift:53`.
          **Gap, read at 2449:** `DriverRestartPlatform` has no conformer outside
          `tarwin-device/tests/TarwinDeviceTests/DriverRestart.swift`, so nothing
          joins the coordinator to the block queue's replay or the network
          queues, and the restart times (500 ms and 1 s) are unmeasured.
          Since then `KernelDeviceRestarts` (DV-102) runs the coordinator in the
          native kernel's device space and
          `tarwin-device/restart-paths/Sources/TarwinDeviceRestartPaths/Hardware.swift`
          (DV-104) joins it to `PortBlockQueue`, `InterfaceTxQueue` and
          `InterfaceRxQueue`. Still open: no linked kernel composes them, and the
          restart times are unmeasured on hardware.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "22713-22732")

        DocMarkdown(#"""
        At 2467: `drivers/ps2` drives the 8042 controller and translates PS/2
          keyboards and mice to HID (decisions PD-024, PD-025). It reaches the
          controller through `PS2PortBackend`
          (`drivers/ps2/Sources/PS2Input/Controller.swift:14`), byte loads and
          stores on x64 I/O ports. **Gap:** nothing conforms to that protocol
          outside the package's tests, and the specification gives a driver no way
          to hold an I/O port: §19.2's `DeviceSlot` operations are MMIO ranges,
          interrupts, the IOMMU domain, configuration space, power, reset and
          firmware calls. The firmware inventory does read the ranges
          (`tarwin-device/Sources/TarwinFirmware/AcpiResources.swift:33`), and
          the x64 task state segment is written with its I/O map base at the
          segment's end, that is with no permission bitmap
          (`tarwin-arch-x64/Sources/TarwinArchX64/Segmentation.swift:62`), so
          user mode can reach no port. See open question 8.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "22733-22746")

        DocMarkdown(#"""
        User-space USB (DeviceKit.md section 10.2), at 2443: `drivers/usb`
          holds the xHCI driver and USB core (`Sources/UsbHost`), with alternate
          settings (`Interfaces.swift`) and isochronous transfers
          (`Isochronous.swift`), and the `UsbDevice` family for class drivers in
          other processes over an A.4 ring pair (`Sources/UsbDeviceRing`). Its
          README lists what it does not do: bulk streams and link power management
          (U1/U2, L1). Evidence is QEMU's xHCI model under qtest
          (`tests/UsbHostTests/ControllerTests.swift`), not hardware.
          At 2456 (DeviceKit.md section 16, decisions PD-022 and PD-023):
          `drivers/usb/Sources/UsbHost/Power.swift:70` suspends one device to U3
          with remote wakeup, a hub only after everything below it, and `:267`
          (`suspendController(wake:)`) puts the controller to sleep with its root
          ports armed and brings it back, from reset when it lost its state
          (`tests/UsbHostTests/PowerTests.swift`, on QEMU's xHCI model).
          `XHCIHostDriver` calls both, from the `UsbHost` family and from the
          driver's `suspend` and `resume` (next entry). Gap: no system sleep
          sequence calls the driver's `suspend` yet (see §26.3).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "22747-22763")

        DocMarkdown(#"""
        DeviceKit `Driver` conformers (DeviceKit.md section 8.2), at 2467: no
          driver in the tree conformed to `Driver` or took a `DriverContext`. The
          clocks now do: `drivers/rtc/Sources/RealTimeClockDriver/Driver.swift`
          (`RealTimeClockDeviceDriver`, decisions PD-026 and PD-027) probes,
          starts from its slot, registers the `RealTimeClock` family, services its
          interrupt, and answers stop, suspend, resume and removal
          (`tests/RealTimeClockDriverTests/DriverTests.swift`, on QEMU's PL031 and
          CMOS models). The keyboard controller does too:
          `drivers/ps2/Sources/PS2Input/Driver.swift` (`PS2ControllerDriver`,
          decision PD-028) publishes a child per device, registers the `Input`
          family (`drivers/input/Sources/HIDInput/Family.swift`) on it, takes both
          ports' interrupts, and maps suspend and resume onto the controller's
          wake arming (`tests/PS2InputTests/DriverTests.swift`, on QEMU's 8042).
          So does the xHCI controller:
          `drivers/usb/Sources/UsbHostDriver/Driver.swift` (`XHCIHostDriver`,
          decision PD-029) publishes device and interface nodes as the bus
          changes, registers `UsbHost`, `UsbDevice` and (for HID interfaces)
          `Input`, and maps `suspend` and `resume` onto `suspendController` and
          `resumeController`
          (`tests/UsbHostTests/DriverTests.swift`, on QEMU's xHCI).
          HID over I2C (DeviceKit.md 6.4, 13.2) is
          `drivers/i2c-hid/Sources/I2CHID/Driver.swift` (`I2CHIDDriver`, decisions
          PD-036 to PD-038): it connects to its provider's `I2C` family, registers
          `Input` on its own node, and sleeps and wakes the device
          (`tests/I2CHIDTests`, against the `I2CHIDSimulation` model). A device
          whose report descriptor is a sensor hub's gets `Sensors` (13.3) instead,
          through `drivers/hid-sensors` (`I2CHIDSensorDevice`, decision PD-071;
          `tests/I2CHIDTests/SensorHubTests.swift`); a hub on USB gets the same
          from the xHCI driver (`UsbHIDSensorDriver`, decision PD-072;
          `drivers/usb/tests/UsbHostTests/SensorHubTests.swift`). The `I2C` family is
          provided by `drivers/i2c-designware/Sources/DesignWareI2C/Driver.swift`
          (`DesignWareI2CDriver`, decisions PD-040 to PD-042), the DesignWare
          controller's driver, which registers an `I2CController` on the
          controller's node (`tests/DesignWareI2CTests`, against the
          `DesignWareI2CSimulation` register model, including the HID class driver
          through the controller). Gap: no other I2C controller has a driver,
          nothing has run against hardware or an emulator's model of the
          controller, nothing builds the `I2CScopedDevice` a device driver's
          `connect` should get, and `I2CHIDEnvironment` and
          `DesignWareI2CEnvironment` have no conformer outside the tests.
          The `GPIO` family (DeviceKit.md 10.3), through which such a device's
          interrupt line arrives, is `drivers/gpio/Sources/GPIOBus/GPIO.swift`
          (decision PD-043), provided by
          `drivers/gpio/Sources/PL061GPIO/Driver.swift` (`PL061Driver`, decision
          PD-044): a line's interrupt is an `InterruptSourceBackend` with the
          kernel's bind, mask and complete contract
          (`tests/PL061GPIOTests`, on the `PL061Simulation` model and on QEMU's
          PL061, with the model held to the emulator), and by
          `drivers/gpio/Sources/DesignWareGPIO/Driver.swift`
          (`DesignWareGPIODriver`, decision PD-094) for the Synopsys DesignWare
          APB controller in both of its register layouts, with both-edge
          triggers followed in software where the build does not detect them
          (`tests/DesignWareGPIOTests`, on the `DesignWareGPIOSimulation` model
          only: QEMU has no model of the controller). Gap: the Intel and AMD pad
          controllers that laptops' I2C devices use have no driver, the
          DesignWare driver has run against nothing but its own model, nothing
          builds the `GPIOScopedLine` a device driver's `connect` should get,
          and `PL061Environment` and `DesignWareGPIOEnvironment` have no
          conformer outside the tests. `I2CHIDDriver` takes its interrupt from
          the family when firmware wires it to a line (decision PD-048;
          `drivers/i2c-hid/Sources/I2CHID/Driver.swift`, `claim`), shown with the
          shipped PL061 driver between the two models
          (`drivers/i2c-hid/tests/I2CHIDTests/GPIOInterruptTests.swift`). What that environment needs from
          firmware the platform package describes (decision PD-039): the device's
          controller, address and speed, its GPIO interrupt, and the HID
          descriptor's register (`tests/PlatformDevicesTests/I2CDescriptionTests.swift`).
          Gap: `ClockSlot`, `PS2DriverEnvironment` and `UsbHostEnvironment`, which
          resolve the slot handle, have no conformer outside the tests, because
          the driver runtime that would supply them does not exist. The platform
          package is deliberately not a `Driver` (decision PD-030): the kernel
          registry owns firmware devices and their slots, and
          `PlatformInventory.bind` attaches the `dt.*` and `acpi.*` description to
          each registry node by stable identifier, withholding any description the
          record's resources contradict (`tests/PlatformDevicesTests/RegistryTests.swift`,
          in parity with `TarwinFirmware` on QEMU's PC and Q35 namespaces and on a
          built tree). Gap: nothing calls `bind`, because no DeviceKit manager
          package exists; `TarwinFirmware`'s device-tree inventory refuses the
          trees QEMU generates for the Arm and RISC-V `virt` boards, so those two
          parity tests skip until it accepts them (not this area's). Hot-plug on
          ACPI machines is followed from firmware's own `Notify`
          (`drivers/platform/Sources/PlatformDevices/ACPIChanges.swift`,
          `ACPIPlatform`, decision PD-034): a device or bus check re-enumerates the
          notified subtree and reports arrivals, removals and changed descriptions;
          eject requests and `_EJ0` are carried through
          (`tests/PlatformDevicesTests/HotPlugTests.swift`). The interpreter loads
          tables at run time, reads data table regions and bank fields, and agrees
          with ACPICA's `acpiexec` on the tested methods
          (`tests/PlatformDevicesTests/FirmwareTableTests.swift`). Gap: nothing
          delivers general-purpose events or applies the reported changes to the
          kernel registry, because the registry's ACPI event path is
          `tarwin-device`'s and no manager exists. DeviceKit's match forms
          compare a whole property, so a manifest entry cannot match one string of
          a multi-string `dt.compatible`; the drivers' `probe` accepts such nodes
          but the manager would never offer them (`tarwin-device`'s
          `MatchForm.matches`, not this area's).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "22764-22858")

        DocMarkdown(#"""
        At 2594, §19.4 rules 1 to 3 on a target. The statement above, read at
          2449, that §19.4 has run against no IOMMU outside the boot fence is out
          of date for SMMUv3. The conformance guest's `device.dma-isolation`
          (`conformance/guest/Sources/GuestCases/Devices.swift:891`, aarch64 only,
          run by `conformance/check-devices-guest.sh` on QEMU `virt` with
          `iommu=smmuv3` and two `edu` devices) has `tarwin-device`'s SMMUv3
          backend program the emulated unit and creates each mapping by
          `dma_buffer_create` through the system-call dispatcher. It checks that a
          requester with no domain is aborted and reported, that a mapping is
          reached byte for byte at an address the kernel chose, that nothing
          outside it is read or written, that direction is enforced, that the
          second slot's device cannot reach the first's mapping, that once the
          `DmaBuffer` is closed the address faults and the pages are unpinned
          (rule 3), and that a retired stream is aborted again. Not run here: the
          script needs QEMU 8.0 for the unit's global bypass register and this
          machine has 6.2. What it does not show: the `DmaCallPlatform` is the
          case's own (`Devices.swift:269`: its memory objects, pins and a
          xorshift word for the kernel's random source, so rule 2's "at random"
          is not exercised with the kernel's generator), not `tarwin-mm` in a
          kernel; rules 4 and 5 (peer-to-peer, PASIDs) have no on-target case;
          Intel VT-d has run only against QEMU's model under qtest
          (`drivers/virtio/Tools/BlockQTest/Sources/BlockQTest/TranslatedDisk.swift`),
          and `AmdViRegisters` and `RiscvIommuRegisters` have no conformer outside
          tests, so AMD-Vi and the RISC-V IOMMU have run against nothing.
          `DevicePowerHardware`, `DeviceResetHardware`, `MsiConfigPlatform` and
          `MsiXTablePlatform` still have no conformer outside tests (rechecked by
          search at 2594).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "22859-22885")

        DocMarkdown(#"""
        At 2594 (AH-029, landed at 2580), §5.2 and §19.4 on the hosted machine:
          `HostedIOMMU`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/IOMMU.swift:159`)
          holds domains and attached devices; a device model's `deviceRead` and
          `deviceWrite` (`:517`, `:529`) reach only what its own domain maps, in
          the mapped direction, and anything else is blocked and recorded
          (`takeFault`, `:542`). The unit and a device attached with a
          translation cache keep an unmapped page reachable until `invalidate`
          and `invalidateDevice` (`:388`, `:412`), and `staleTranslationCount`
          (`:430`) is the number rule 3 requires to be zero before a page is
          reused; tests `Tests/TarwinArchHostedMachineTests/IOMMUTests.swift`.
          It has no PASIDs and no interrupt remapping (the latter is
          `MessageVectors.swift`, §18.2). **Gap:** no source outside
          `tarwin-arch-hosted` uses it (searched for `HostedIOMMU`), so it is not
          yet a backend of `tarwin-device`'s `Dma.swift`, and the hosted kernel
          has no device that does DMA through it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "22886-22901")

        DocMarkdown(#"""
        At 2645, the hosted machine's hardware models landed since 2594, read
          together because the finding is the same for each. All are in
          `tarwin-arch-hosted/Sources/TarwinArchHostedMachine`:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "22902-22904")

        DocMarkdown(#"""
        §19.4 rule 5 with §13.12: PASIDs and page requests on the hosted
            IOMMU, `SharedAddressing.swift` (`enableSharedAddressing`, `bind`;
            AH-034, landed at 2620). This replaces "It has no PASIDs" above.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "22905-22907")

        DocMarkdown(#"""
        §19.4 rule 4 ("only when both slots' drivers agree through DeviceKit and
            the platform's ACS and IOMMU configuration keep the transfer
            isolated"): device
            apertures and switches that either redirect requests to the unit or
            route them to a peer themselves, `PeerApertures.swift`
            (`connect(devices:redirects:)` `:170`, `reachesDirectly` `:203`, the
            platform fact a kernel reads, `mapAperture` `:283`; AH-035, landed at
            2628).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "22908-22915")

        DocMarkdown(#"""
        §13.2: large pages in the kernel-maintained translation unit,
            `KernelTranslation.swift` (`mapLarge` `:170`, `split` `:218`, `merge`
            `:249`, `largePageOrders(forPageBytes:)` `:349`, and a CPU that holds
            two sizes for one address refuses the access,
            `translationConflictCount` `:659`; AH-036, landed at 2634).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "22916-22920")

        DocMarkdown(#"""
        §23: stage two, guest entry and exits and list registers,
            `Virtualization.swift` (`HostedGuestSpace` `:31`, `HostedGuestCPU`
            `:353`, `HostedVirtualizationUnit` `:485`; AH-033, landed at 2613).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "22921-22923")

        DocMarkdown(#"""
        §25.8 (the guest and same-core rows): buffer clearing at the guest
            boundary and a core topology that detects two jobs sharing a core,
            `SpeculationBoundaries.swift` (`hostedGuestSpeculationControl` `:28`,
            `hostedCoreSharingAllowed` `:37`, `installCores` `:173`,
            `setCoreOccupant` `:252`; AH-037, landed at 2642).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "22924-22928")

        DocMarkdown(#"""
        Each has host tests in `Tests/TarwinArchHostedMachineTests`. **Gap,
        the same for all five and for `HostedIOMMU` and `HostedTranslationUnit`
        above:** no source outside `tarwin-arch-hosted` names any of them
        (searched under `tarwin/` and `tessera/build/` for
        `HostedVirtualizationUnit`, `HostedGuestSpace`, `enableSharedAddressing`,
        `HostedAperture`, `.mapLarge`, `HostedProcessorModel`, `installCores`,
        `HostedTranslationUnit`, `HostedIOMMU`). They are hardware a kernel
        package could be tested against and none is: `tarwin-device`'s DMA,
        `tarwin-mm`'s large pages and revocation, `tarwin-hv` and the core
        scheduler of `tarwin-sched` have not run over them. What of the hosted
        machine other packages do use: its memory, traps and timers
        (`tarwin-mm/hosted`, `tarwin-loader/hosted`, `tarwin-security/hosted`,
        `tarwin-syscall/hosted/kernel-gate`), its idle and suspend states
        (`tarwin-power/Sources/TarwinPowerHosted`, 2627), its operating points
        and CPUs (`tarwin-sched/hosted`, 2639) and its panic paths
        (`tarwin-panic/tests/HostedPanic`).
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "22929-22944")

        DocMarkdown(#"""
        At 2679, the hosted machine models added since 2645: execution
          protection (AH-038,
          `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ExecutionProtection.swift`:
          executable pages, per-CPU execution controls, landing pads, pointer
          signing, for §6.7, §7.4, §10.3 and §25.2) and debug registers (AH-039,
          `DebugHardware.swift`: six breakpoints, four watchpoints and single-step
          a CPU, for §18.4 and §28.3). Both are models a host test runs a kernel
          path against; neither closes a gap of sections 6.7, 25.2 or 28.3, which
          are about the three instruction sets.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "22946-22954")

        DocMarkdown(#"""
        At 2839, the change of 2806 (decisions PD-045 to PD-047), §19 with
          DeviceKit.md 10.4 and 14.1: `drivers/acpi-ec` is the driver of the ACPI
          embedded controller (`PNP0C09`,
          `drivers/acpi-ec/Sources/EmbeddedController/Driver.swift:246`). It
          offers a family of its own, `EmbeddedController` (`Family.swift`:
          read and write of the controller's address space, and the events
          raised since the last take), and `EmbeddedControllerFirmware` joins it
          to the AML interpreter of `drivers/platform` (`EmbeddedControl`
          regions, `_REG`, `_Qxx`). Evidence is the register model
          `EmbeddedControllerSimulation` with firmware compiled by `iasl`, a
          device-response campaign (DeviceKit.md 20.4) and four cost tests
          (`tests/EmbeddedControllerTests`); not run for this audit. **Gaps:**
          nothing has run against a controller or an emulator's model of one
          (QEMU has none, PD-047); `ECDriverEnvironment` has no conformer
          outside the tests, for the reason of the other drivers (no driver
          runtime); no `Battery`, `Thermal` or lid driver (DeviceKit.md 14.1,
          14.2, 13.3) consumes what `serveEmbeddedController` returns; the SMBus
          host behind a controller and a controller without an interrupt are not
          served (its README). The family is not one DeviceKit.md names: open
          question 21.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "22956-22975")

        DocMarkdown(#"""
        Folded at 3028 (PD-049, PD-050 and PD-051, the changes of 3009 and
          3008; read, not run). `drivers/acpi-power` holds the ACPI power
          devices: the battery as DeviceKit.md 14.1's `Battery` family over
          `_BIX`, `_BIF`, `_BST` and `_BTP`, the adapter as its `Charger` over
          `_PSR`, the lid under `Sensors` (13.3) and the power and sleep
          buttons under `Input` (`Sources/ACPIPowerDevices/Battery.swift`,
          `Supply.swift`, `Button.swift`), with the methods evaluated through
          the ACPI namespace (`Sources/ACPIPowerFirmware/Platform.swift:28`).
          This narrows the gap of the entry above: a `Battery` and a lid driver
          now exist. **Gaps that stand:** `ACPIPowerEnvironment`
          (`Sources/ACPIPowerDevices/Firmware.swift:67`) has no conformer
          outside the tests (`tests/ACPIPowerDevicesTests/Machine.swift:88`);
          no source of the package names `EmbeddedController` or `acpi-ec`, so
          on a machine whose battery methods read controller fields nothing
          yet joins the two; its README has "Nothing here has run against
          hardware."; there is still no `Thermal` driver (14.2) over ACPI
          thermal zones. PD-051: a bus or device check (`Notify` 0, 1, 4) on a
          device that stays present is now also reported as
          `PlatformChange.notified`
          (`drivers/platform/Sources/PlatformDevices/ACPIChanges.swift:155`,
          `:161`), so a driver sees the notification its device was sent.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "22976-22996")

        DocMarkdown(#"""
        Folded at 3525 (PD-052 to PD-054, the change of 3106; read, not
          run). This closes "there is still no `Thermal` driver (14.2) over
          ACPI thermal zones" of the entry above. `drivers/acpi-thermal` holds
          DeviceKit.md 14.2's `Thermal` family
          (`Sources/ACPIThermalDevices/Family.swift:96`) with two
          implementations: a zone (`Zone.swift`: `_TMP`, `_CRT`, `_HOT`, `_PSV`,
          `_AC0` to `_AC9`, `_ALx`, `_TZP`, in millidegrees) and a cooling
          device (`Fan.swift`: `_FIF`, `_FPS`, `_FSL`, `_FST`, or the node's
          power state for a fan without `_FSL`), and the active-cooling policy
          that joins them in the platform process
          (`Sources/ACPIThermalFirmware/Cooling.swift:14`,
          `ACPIThermalCooling`: a fan does the most any zone naming it asks,
          and everything when a zone's temperature is unknown). A thermal zone
          is published as a node with `acpi.object = "ThermalZone"`
          (`Sources/ACPIThermalFirmware/Platform.swift:14`). **Gaps that
          stand:**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "22997-23012")

        DocMarkdown(#"""
        `ACPIThermalEnvironment` (`Sources/ACPIThermalDevices/Environment.swift:10`)
            has no conformer and `ACPIThermalCooling` no caller outside the
            tests (`tests/ACPIThermalDevicesTests/Machine.swift:40`, `:144`); no
            platform process is built that publishes the zone nodes. Its README
            has "Nothing here has run against hardware."
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "23013-23017")

        DocMarkdown(#"""
        14.2 has the family carry "zone temperatures, trip points from
            firmware, fans and their curves, skin temperature estimates" and
            "Tarwin's thermal policy (Tarwin.md section 26.4) consumes them
            through the power service". The family has no skin temperature
            estimate, and nothing carries a zone's reading from it to the
            kernel's registry: by PD-052 the kernel reads the same ACPI zones
            itself (`tarwin-power/Sources/TarwinPowerACPI/AcpiThermalZones.swift`)
            and the driver's readings are "for the system". So §26.4 rule 1's
            "and from sensor drivers" still has no driver behind it (section 26,
            the entry on that rule; open question 9), and on an ACPI machine a
            zone would be evaluated by two readers, the kernel's and the
            driver's, each through its own path to the interpreter.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "23018-23029")

        DocMarkdown(#"""
        Not implemented, as its README states: passive cooling (`_PSL`,
            `_TC1`, `_TC2`, `_TSP`), `_SCP`, `_ART` and `_TRT`; the driver does
            not act on `_HOT` or `_CRT` (left to the kernel's forced shutdown,
            §26.4).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "23030-23033")

        DocMarkdown(#"""
        Folded at 3633 (PD-055 and PD-056, the change of 3621; tests
          run here, `SCMITests`, 31 passed). `drivers/scmi` holds four of the eight families of
          DeviceKit.md 14.3, `Clock`, `Regulator`, `Reset` and `PowerDomain`
          (`drivers/scmi/Sources/PlatformServices/Families.swift:48`, `:82`,
          `:109`, `:141`: a controller's resources numbered from zero, every
          operation synchronous), and one driver that provides them, Arm's SCMI
          over the shared-memory transport (`Sources/SCMI/Channel.swift`,
          `Platform.swift`, `Driver.swift:205`: it matches `arm,scmi` and
          `arm,scmi-smc`, and registers a family for each of the clock, voltage,
          reset and power-domain protocols the platform has). The doorbell of
          the second compatible is a call into firmware, which PD-056 puts on
          §19.2's "Firmware services for the device (ACPI methods, SCMI
          messages)" through
          `DeviceSlot.firmwareCall` (DV-016). **Gaps that stand,** as its README
          states under "Not here":
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "23035-23049")

        DocMarkdown(#"""
        `SCMIEnvironment` has no conformer and no source outside
            `drivers/scmi` names it, `SCMIDoorbell` or any of the four controller
            protocols (searched in every package and in `tessera/build`): the
            driver runs against `SCMISimulation`, a model written from Arm DEN
            0056, and against no emulator or hardware.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "23050-23054")

        DocMarkdown(#"""
        14.3 has "Consumers reach them through `PowerControl` (section 9.2),
            never directly by register access": no manager code maps a device's
            `clocks`, `resets`, `power-domains` or supplies onto the families,
            so no `PowerControl` reaches them.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "23055-23058")

        DocMarkdown(#"""
        Of 14.3's families, `PinControl` and `Interconnect` still have no
            declaration under `drivers/`, and `Mailbox`, which 14.3 gives
            "Messages to co-processors and firmware (SCMI and vendor
            protocols)", is not what the SCMI driver sends through: it rings its
            own doorbell. Delayed responses, notifications, the other SCMI
            protocols and transports are not implemented.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "23059-23064")

        DocMarkdown(#"""
        §19.1 at 3633, found by the fuzzer (FZ-019, the change of 3610).
          **Defect:** `probePciFunction`
          (`tarwin-device/Sources/TarwinFirmware/PciEvidence.swift:126`), the
          kernel's read of a PCIe function during enumeration, walks the
          extended capability list at offsets up to `0xffc` (`:243`) and, at an
          access-control capability, reads and writes `offset + 4` (`:237`,
          `:239`, `:241`) without checking that the capability lies below
          `0x1000`. A function whose list ends in an ACS header in the last
          word of its space makes enumeration read and write offset `0x1000`,
          which under §19.1's "ECAM configuration space" is the first register
          of the next function, so a device that hot-plug brings from outside
          directs a kernel access at another function. Read
          here in the source at 3633 and still present; recorded by
          `conformance/fuzz/README.md` ("Open findings",
          `access-outside-configuration-space`) with a replayable seed, and
          held as a known issue by
          `conformance/fuzz/tests/FirmwareFuzzTests/FirmwareFuzzTests.swift:8`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "23065-23081")

        DocMarkdown(#"""
        Folded at 4111 (PD-057 to PD-061, the changes of 4021 and 4087; read,
          tests not run), DeviceKit.md 6.4 with §21.4: `drivers/usb-net`
          (`Sources/UsbNetwork`: `Function.swift`, `Blocks.swift`,
          `Driver.swift`) is a generic class driver for CDC ECM and NCM
          functions over a `UsbDevice` ring session, serving one network ring
          pair of `TarwinNetWire` records; `Sources/UsbNetworkSimulation` is the
          device its tests run it against. By PD-061 an interface node's
          `UsbDevice` endpoint reaches the whole function the interface leads
          (`usbFunctionInterfaces`, `drivers/usb/Sources/UsbHost/Functions.swift`),
          which DeviceKit.md 10.2 does not state. **Gaps:** the package has no
          executable and nothing outside it and its tests names its driver, so
          it runs against the simulation only, on no controller and under no
          DeviceKit launch; the scope of PD-061 is a choice where DeviceKit.md
          is silent, recorded as a decision and not in the specification.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "23082-23095")

        DocMarkdown(#"""
        Folded at 4400 (PD-062, PD-063, the change of 4286; read, tests not
          run), DeviceKit.md 6.4 and 11.2 with §21.4: `drivers/usb-net` now has
          the node driver the 4111 entry found missing
          (`Sources/UsbNetwork/NodeDriver.swift`: `UsbNetworkNodeDriver` binds
          the communication interface's node, takes its ring pair, frame memory
          and epoch from a `UsbNetworkEnvironment`, `:45`, and refuses to start
          when the node's `UsbDevice` scope does not cover the function) and a
          `NetworkInterface` family
          (`Sources/NetworkInterface/Family.swift:80`, `NetworkInterfaceEndpoint`:
          description, link, counters, receive filter and `framesWaiting`;
          frames travel the ring pair, never the endpoint). **Gaps that
          remain:** no source outside the package's tests conforms to
          `UsbNetworkEnvironment`, names `UsbNetworkNodeDriver` or imports
          `NetworkInterface` (searched in every package and `tessera/build`),
          and the package still has no executable, so the driver runs under no
          DeviceKit launch and `tarwin-net` reads no interface through the
          family. DeviceKit.md 11.2 lists what the family carries without a
          method surface; the surface is PD-062's choice, held "until a shared
          package holds it".
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "23097-23115")

        DocMarkdown(#"""
        Folded at 4484 (PD-064 and PD-065, the change of 4477; read, tests
          not run), §19.2 ("Clocks, resets, regulators and pin control that are
          not firmware-managed are provided by platform drivers in user space,
          themselves DeviceKit drivers, through DeviceKit's platform
          services"): the `PinControl` family now has a declaration
          (`drivers/scmi/Sources/PlatformServices/PinControl.swift`) and a
          driver, `PinctrlSingleDriver`
          (`drivers/pinctrl/Sources/PinctrlSingle/Driver.swift`), for the
          device-tree `pinctrl-single` and `pinconf-single` controller, with the
          binding read from a flattened device tree (`Description.swift`). The
          statement above that `PinControl` has no declaration under `drivers/`
          is closed by it; `Interconnect` still has none. **Gaps that stand:**
          the driver runs against `PinctrlSingleSimulation`, a model written
          from the binding ("nothing holds it to real hardware",
          `drivers/pinctrl/README.md`); no manager code selects a device's
          `pinctrl-0` state through the family, so it has no consumer; the
          binding's GPIO ranges and interrupt-controller part are not
          implemented.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "23116-23133")

        DocMarkdown(#"""
        Re-read at 4705, clause by clause, caller by caller. What the entries
          above record still holds where this entry does not say otherwise:
          `enumerateMachine`, `KernelDeviceSpace`, every `DeviceCallMachine`,
          `DevicePowerHardware`, `DeviceResetHardware`, `MsiConfigPlatform`,
          `MsiXTablePlatform`, `AmdViRegisters`, `RiscvIommuRegisters` and
          `DriverRestartPlatform` have no constructor, caller or conformer
          outside tests (searched in every package and `tessera/build`); a
          `HardwareRegistry` is made outside tests only by the conformance
          guest's device cases and the `BlockQTest` harness; the only reader of
          the registry outside `tarwin-device` is the device power plane of
          `tarwin-power` (`Sources/TarwinPowerDevices/DevicePowerPlane.swift:72`,
          section 26). `kernel/Tests/TarwinDeviceKernelTests` (`DeviceSpaceTests`,
          `MmioRangeTests`, `DmaTests`, `InterruptTests`) run here, 37 passed.
          What is new in this reading:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "23135-23148")

        DocMarkdown(#"""
        **Gap, §19.2 ("PCIe configuration access, filtered: writes that move
            BARs, change bus numbers, alter ACS or disable the IOMMU's control
            are refused"):** the filter is `PciConfigWriteFilter`
            (`tarwin-device/Sources/TarwinDevice/PciConfigWriteFilter.swift:276`).
            It refuses every write that is not to a register of a table of
            writable registers given at construction (`policy`, `:316`), and
            marks the BAR and bus-number bytes and the first eight bytes of each
            ACS, ATS, PRI and PASID capability as never writable. No source
            outside the tests constructs one (the only construction is the test
            extension `tests/TarwinDeviceTests/HostStorage.swift:63`), none
            makes a `PciWritableConfigRegister`, so no source classifies a
            register as writable, and `scanSecurityCapabilities` (`:233`) has no
            caller. Enumeration itself (`probePciFunction`,
            `Sources/TarwinFirmware/PciEvidence.swift:126`) finds the ACS
            capability only: `PciFunctionEvidence` (`:63`) carries the place of
            no ATS, PRI or PASID capability, which the filter needs for "disable
            the IOMMU's control". As built, a composition that wrapped a
            function's configuration space in the filter with an empty table
            would refuse a driver every configuration write, the command
            register's among them; DV-037 calls it the "trusted-enumeration
            write filter" and no decision records who classifies registers.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "23149-23169")

        DocMarkdown(#"""
        §19.3 ("Device-nGnRE on aarch64"), corrected at 14781 by AA-083
            (the change of 14724; `cachePolicyAttributes` and
            `translationCompositionSelectsTaggedMAIRAndTCROnlyForMTE` run here, 2
            passed): MAIR index 1 is now Device-nGnRE (`0x04`) for device memory,
            index 2 normal non-cacheable (`0x44`) for write-combining, and index 3
            normal non-cacheable for uncached ordinary RAM
            (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/StageOne.swift:3` to
            `:29`). Write-combining and uncached share the weakest ordinary-memory
            type because AArch64 has no write-combining type, while distinct
            AttrIndx values keep exact policy evidence; `armUserPageCached`
            selects the index in leaf bits [4:2] (`:85` to `:96`) and
            `armUserLeafMatchesCachePolicy` compares it exactly (`:225` to `:230`).
            The live object policy still reaches the leaf through the fault
            resolution (`tarwin-mm/Sources/TarwinMM/MemoryObject.swift:3400` to
            `:3403`; `UserTranslations.swift:125` to `:128`;
            `tarwin-arch-aarch64/Sources/TarwinArchAarch64/UserTranslation.swift:451`
            to `:464`). The former defect is therefore retired as an encoding
            rule: device memory is no longer Device-nGnRnE and uncached ordinary
            RAM is no longer device memory. **Remaining composition gaps:** the
            default `DeviceCallMachine.mapRegisters` still refuses and no target
            machine outside tests implements it (searched here), the conformance
            doorbell evidence predates this correction and was not rerun, and no
            linked kernel boots a memory/device composition exercising these
            policies. The x64 (UC) and rv64 (PBMT IO) encodings already agreed
            with the clause.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "23170-23194")

        DocMarkdown(#"""
        §19.3 ("never executable and never shared with another process"):
            `SlotMmioMapQuery.map` answers only the process of the slot's lease
            (`Sources/TarwinDevice/MmioCalls.swift:259`) and refuses
            write-combining for an aperture not marked as a frame buffer
            (`:270`); enumeration marks a prefetchable BAR of a display-class
            function so (`Sources/TarwinFirmware/MachineInventory.swift:603`)
            and no firmware device. That the mapping is not executable is left
            to the `mapRegisters` of a composition (first sub-item above).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "23195-23202")

        DocMarkdown(#"""
        **Gap, §19.4 rule 4 ("only when both slots' drivers agree through
            DeviceKit") and rule 5 ("PASIDs bound to process page tables"):**
            the mechanisms are `IoDomain.createPeer`
            (`Sources/TarwinDevice/Domain.swift:144`, over a `PeerDmaConsent`),
            `SvaDomain` (`Sva.swift:78`) and `tarwin-mm`'s
            `SharedVirtualAddressingTable`
            (`tarwin-mm/Sources/TarwinMM/SharedVirtualMemory.swift:72`). Outside
            tests `createPeer` and `SvaDomain` have no caller, and the table is
            made only by the conformance guest's memory cases
            (`conformance/guest/Sources/GuestCases/Memory.swift:1013`).
            `DmaCreateCall` is the only DMA provider, `KernelDeviceContext` has
            no context for either rule, and the ABI of `tarwin-syscall` names no
            call for a peer mapping or a PASID. The specification names none
            either: open question 29.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "23203-23216")

        DocMarkdown(#"""
        **Gap, §19.5 ("fixed-size descriptor rings in shared Memory")**: the
            kernel's initialization of a device ring is `IoRingMapping`
            (`Sources/TarwinDevice/IoRing.swift:7`), constructed only by the
            `BlockQTest` harness
            (`drivers/virtio/Tools/BlockQTest/Sources/BlockQTest/BlockChannel.swift:18`,
            `Network.swift:209`). No kernel source makes the Memory object of a
            ring, its `Event`s, or gives either to a driver; the consumers
            (`tarwin-block/Sources/TarwinBlock/Queue.swift:359`,
            `tarwin-net/Sources/TarwinNet/InterfaceTx.swift:420`,
            `NetRxDriver.swift:60`) take a `RingEndpoint` their caller made.
            How a driver registers a queue is the gap of section 20.1.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "23217-23227")

        DocMarkdown(#"""
        **Gap, §19.1 ("its changes (hot-plug, removal, surprise
            removal)")**: the registry records a change when its owner stages a
            new inventory (`HardwareRegistry.stage`, `commit`,
            `KernelDeviceSpace.reconcile`,
            `kernel/Sources/TarwinDeviceKernel/KernelDeviceSpace.swift:436`),
            and `reconcile` has no caller outside tests. No source of
            `tarwin-device` reads a PCIe slot's presence or link state, takes a
            hot-plug interrupt or receives an ACPI notification (searched for
            "hotplug", "presence" and "surprise" in its sources: comments and
            the `Unplug` reason only); the ACPI notifications are followed in
            user space by `drivers/platform` and applied to no registry (the
            entry above). So nothing decides that a removal was a surprise.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "23228-23239")

        DocMarkdown(#"""
        §19.1, the defect of FZ-019: read again, still present
            (`Sources/TarwinFirmware/PciEvidence.swift:236` to `:243`: the walk
            admits an offset of `0xffc` and reads and writes `offset + 4`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "23240-23242")

        DocMarkdown(#"""
        **Gap, §19.6 rules 2 to 4:** two mechanisms exist and are not
            joined. What runs when a driver dies or its slot is closed is the
            device space's revocation (`lastHandleClosed`,
            `KernelDeviceSpace.swift:1306`, then `settle`): rule 1's order
            through `GroupTeardown`. `DeviceRestartCoordinator`
            (`Sources/TarwinDevice/DriverRestart.swift:134`), which holds the
            kept requests, the replacement's epoch, the resume steps and the
            budgets of rule 6, is used by no source outside its tests, and the
            device space does not name it. So no source keeps a block or
            network queue across a driver's death, resubmits on the
            replacement, or reports the gap to a stream with `OVERRUN`; the
            per-driver replay (`drivers/virtio/Sources/VirtioBlockService/Restart.swift:11`,
            `tarwin-block/Sources/TarwinBlock/PortBlockQueue.swift:131`) is
            called by the `BlockQTest` harness only. "DeviceKit's watchdog
            declares it hung" has no source: no DeviceKit manager exists.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "23243-23257")

        DocMarkdown(#"""
        Folded at 5156 (PD-066 to PD-070, the change of 5115; read, tests not
          run). `drivers/hid-sensors` is the first driver of DeviceKit.md 13.3's
          `Sensors` family other than the ACPI lid: `HIDSensorLayout`
          (`drivers/hid-sensors/Sources/HIDSensors/Layout.swift:113`) finds the
          sensors of a HID report descriptor of the Sensors usage page,
          `HIDSensorHub` (`Hub.swift:34`) reads what each declares and
          configures rate, batching and wake (13.3 items 2 and 3), and samples
          go to the service as ring records (`SampleRing.swift:42`, `:85`),
          with `SensorsFamily` and `SensorHubEndpoint` (`Family.swift:73`,
          `:66`) as the control side. Kinds served: accelerometer, gyroscope,
          magnetometer, barometer, illuminance, proximity, gravity, rotation
          vector, temperature and humidity. **Gaps, as its README states:** no
          bus binding hands a hub to it (`drivers/i2c-hid` and the USB HID class
          driver bring every HID device up as an input device; no source
          outside the package names `HIDSensors`) and no `Driver` registers
          `SensorsFamily`, so the family has no instance; of 13.3 item 1's
          list, hinge angle, the tablet-mode switch and the colour of ambient
          light have no driver; the usage and unit numbers are "from the HID
          Sensor Usages tables as the author knows them", checked against no
          captured descriptor (PD-067); the sensor service of items 2 and 4
          does not exist. DeviceKit.md fixes neither the units of a sample nor
          the record of the ring; PD-066 and PD-068 choose them, with the kinds
          numbered as LibTessera 16.2 numbers them. Its temperature sensor is
          not a thermal zone: nothing carries a reading to the kernel's
          registry, so §26.4 rule 1's "and from sensor drivers" is where the
          acpi-thermal entry above left it.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "23259-23284")

        DocMarkdown(#"""
        Folded at 5363 (DV-102 and DV-103, the change of 5294;
          `RestartTests` run here, 14 tests passed). §19.6: the gap of rules 2
          to 4 above ("two mechanisms exist and are not joined") is closed
          inside `tarwin-device`. `KernelDeviceRestarts`
          (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceRestarts.swift:95`)
          keeps one `DeviceRestartCoordinator` per leased group, found by
          group or by node, and joins it to the device space's revocation:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "23286-23292")

        DocMarkdown(#"""
        Rule 1 and rule 2: the composition's group teardown is wrapped in
            `RestartTeardown` (`:539`), so the registry still orders the
            revocation and the coordinator follows it step by step; the data
            paths keep their requests (`DeviceRestartHardware.preserve`,
            `:21`) inside the first step, before interrupts are masked.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "23293-23297")

        DocMarkdown(#"""
        Rule 3: a lease is admitted from the new
            `DeviceCallMachine.slotCreated(lease:koid:)`
            (`KernelDeviceContext.swift:81`, called at `:244`); the next lease
            of the group with a newer epoch is the replacement, and `admit`
            (`:255`) replays block requests, resumes network queues and
            signals the stream gap; a step that cannot finish is retried by
            `poll` (`:477`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "23298-23304")

        DocMarkdown(#"""
        Rule 4: `signalStreamGap` (`:28`) is the hook for `OVERRUN`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "23305-23305")

        DocMarkdown(#"""
        Rule 5: `KernelDeviceSpace.commit(restarts:teardown:hardware:)`
            (`:600`) completes the pending operations of a lease whose node
            the registry reports removed with `DeviceRemoved`
            (`completeRemoved`, `:31`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "23306-23309")

        DocMarkdown(#"""
        Rule 6: the downtime is measured from the first failure and
            reported with `missedBudget`
            (`testARestartLongerThanItsBudgetIsReportedAsMissed`); a late
            restart still resumes (DV-103, point 5).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "23310-23313")

        DocMarkdown(#"""
        "DeviceKit's watchdog declares it hung": `fail(group:failure:)`
            (`:349`) takes the declaration; a DMA fault withdraws the live
            lease through `KernelDeviceSpace.withdraw(koid:)`
            (`KernelDeviceSpace.swift:1457`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "23314-23317")

        DocMarkdown(#"""
        A benchmark holds one whole restart and one declaration flat
            beside 4,000 tracked groups
            (`kernel/Tests/TarwinDeviceKernelTests/DeviceSpaceBenchmarkTests.swift:83`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "23318-23320")

        DocMarkdown(#"""
        **Gaps that stand:** `DeviceRestartHardware` has no conformer
            outside the tests' board, so no block queue is kept or replayed,
            no network queue resumed and no stream told `OVERRUN` by it
            (the package's README: "nothing composes it with `tarwin-block` or
            `tarwin-net` yet, and no restart time has been measured on
            hardware"); `slotCreated` has a default that does nothing and no
            machine outside tests overrides it; nothing calls `fail` with
            `.hung`, there being no DeviceKit manager; `TarwinDeviceKernel` is
            not in the linked kernel's module list. Rule 6's budgets are
            therefore measured against a test clock only.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "23321-23330")

        DocMarkdown(#"""
        **The decisions are not on main.** The rows DV-102 and DV-103 were
            added to `docs/decisions.md` by the change of 5294 and removed by
            the push that landed as 5338 (see "Editing this file"); the
            sources, `TARWIN-CHANGES.md:296` and
            `tarwin-device/README.md:306` cite them. What they decide, read
            from the file at 5319: the registry drives and the coordinator
            follows; the cause is `.terminated` unless declared; a full table
            leaves a lease untracked; removal is decided by the registry's
            events, and a device whose group changed is a removed node and a
            new one; `abandon` completes kept requests when DeviceKit starts
            no replacement; `release` makes a deliberate stop ordinary;
            budgets are measured, not enforced. Their owner has to put the
            rows back.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "23331-23343")

        DocMarkdown(#"""
        A question §19.6 leaves open, answered by DV-103 and recorded
            here until the rows return: rule 2 says "nothing returns an error
            to applications yet" and no rule says what happens to the kept
            requests when DeviceKit gives the node up (DeviceKit.md 8.5
            rule 4, the node `Failed`). See open question 32.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "23344-23348")

        DocMarkdown(#"""
        At 6174, the change of 6075 (AH-054) was folded in: the hosted
          machine models a PCI Express hierarchy. Read; `PCIExpressTests` run,
          13 passed.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "23350-23352")

        DocMarkdown(#"""
        What it is:
            `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PCIExpress.swift`
            (`HostedPCIFunction` `:208`, `HostedPCIHostBridge` `:510` with
            `addRootPort` `:675`, `addIntegratedEndpoint` `:695`, `insert`
            `:716`, `insertSwitch` `:738`, `remove(below:)` `:767`, and
            `HostedPCIConfigurationAccess` `:1050`) and `PCIExpressMemory.swift`:
            configuration space by segment and requester, base address
            registers that decode where they are programmed, MSI and MSI-X
            delivered to the interrupt controller model, the interrupt pin,
            hot-plug reported by a root port, resets (function, secondary bus,
            slot power) and the D0 and D3hot power states with their recovery
            times.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "23353-23364")

        DocMarkdown(#"""
        What the decision bounds (AH-054, `docs/decisions.md`): only the
            first 256 bytes of configuration space and no extended capability;
            one device or switch per slot; no power state other than D0 and
            D3hot. A driver or enumeration path that needs an extended
            capability (AER, SR-IOV, ACS, the extended part of §19's PCI
            evidence) finds none on this machine.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "23365-23370")

        DocMarkdown(#"""
        What has not happened: no source outside `tarwin-arch-hosted`
            names `HostedPCIHostBridge`, `HostedPCIFunction` or
            `HostedPCIConfigurationAccess`. The tests drive the model with a
            kernel written in the test file (`PCIKernel`,
            `Tests/TarwinArchHostedMachineTests/PCIExpressTests.swift`), and
            the package does not depend on `tarwin-device`. So §19.1 "buses
            ... enumerate their children", §19.2's matching on PCI evidence
            and §19.6's removal rules, as `tarwin-device` implements them
            (`PciEnumerationAccess`,
            `tarwin-device/Sources/TarwinFirmware/PciEvidence.swift:11`), have
            not run over this hierarchy: no conformer of `PciEnumerationAccess`
            reads the model, and the hosted kernel
            (`tessera/build/tarwin-hosted`) does not construct a bridge. The
            model is the hardware half; the status of §19 does not change.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "23371-23384")

        DocMarkdown(#"""
        Folded at 6370 (DV-106 and the closing of FZ-019, the change of 6268;
          read, `PciConfigClassification` tests run: 10 passed), §19.2 ("the
          kernel exposes it **filtered**") and §19.1.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "23385-23387")

        DocMarkdown(#"""
        **The defect of FZ-019 is closed.** The entries above ("§19.1 at
            3633, found by the fuzzer" and "the defect of FZ-019: read again,
            still present") are superseded. `probePciFunction`
            (`tarwin-device/Sources/TarwinFirmware/PciEvidence.swift:133`) no
            longer walks the extended capability list itself: it calls
            `PciConfigWriteFilter.scanSecurityCapabilities`
            (`tarwin-device/Sources/TarwinDevice/PciConfigWriteFilter.swift:233`)
            at `PciEvidence.swift:244`. The scan visits at most 64 capabilities,
            keeps a bitmap of visited dwords, refuses a next pointer outside
            `0x100...0xffc` or unaligned, and admits a security capability only
            through `PciConfigSecurityCapability.init?(kind:offset:)` (`:38`),
            which refuses an offset above `0xff8`; the `offset + 4` the probe
            then reads and writes for ACS (`PciEvidence.swift:251`–`:255`) is
            therefore inside the 4 KiB space. A chain the scan refuses gives
            `security = nil`, no ACS evidence, and so no filter for the
            function.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "23388-23403")

        DocMarkdown(#"""
        The function's ACS, ATS, PRI and PASID capabilities are now in its
            evidence (`PciFunctionEvidence.securityCapabilities`,
            `PciEvidence.swift:89`), which supersedes the sentence of the §19.2
            entry above that the evidence "carries the place of no ATS, PRI or
            PASID capability", and `scanSecurityCapabilities` has this caller.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "23404-23408")

        DocMarkdown(#"""
        `PciConfigClassifier`
            (`tarwin-device/Sources/TarwinDevice/PciConfigClassification.swift:33`,
            `classify` at `:74`) derives a function's writable registers from
            its configuration space (the command register's bits `0x0557`, the
            Device Control bits `0x791f`, Device Control 2 `0x041f`, MSI, MSI-X
            and power management), and
            `FilteredSlotConfigSpace.init?(classifying:extendedSpace:storage:)`
            (`:236`) builds the filtered view from it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "79")
            .docAttribute("audit-node-source-lines", "23409-23416")

        DocMarkdown(#"""
        **Gap that stands, §19.2.** The only callers of the `classifying:`
            initializer are tests
            (`tarwin-device/kernel/Tests/TarwinDeviceKernelTests/Board.swift:242`,
            `tarwin-device/tests/TarwinDeviceTests/PciConfigClassification.swift:92`).
            No kernel composition classifies a function it enumerated, so no
            driver host of a kernel has a filtered configuration space; the
            part of the §19.2 entry above that says so ("No source outside the
            tests constructs one") stands with the constructor now present.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "80")
            .docAttribute("audit-node-source-lines", "23417-23424")

        DocMarkdown(#"""
        **The rows DV-102 and DV-103 are back** (the change of 6268;
          `docs/decisions.md:1867`, `:1868` at 6370). The entry above headed
          "The decisions are not on main" is superseded, and what it copied
          from the file at 5319 is now what the rows say.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "81")
            .docAttribute("audit-node-source-lines", "23425-23428")

        DocMarkdown(#"""
        Folded at 6511 (PD-073 to PD-077, the change of 6421; read, tests
          not run), §19 and DeviceKit.md 10.2, 11.2. DeviceKit.md's family
          table lists `Serial` ("USB CDC-ACM and other serial devices",
          `tessera/roadmap/DeviceKit.md:576`) and defines no interface for it;
          `drivers/usb-serial` now gives it one and its first driver.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "82")
            .docAttribute("audit-node-source-lines", "23429-23433")

        DocMarkdown(#"""
        The family is the target `SerialPort`
            (`drivers/usb-serial/Sources/SerialPort/Family.swift:57`
            `SerialPortEndpoint`, `:65` `SerialFamily`;
            `Wire.swift:131` `SerialRequest`, `:225` `SerialEvent`): a control
            interface and one ring pair of 64-byte records with bytes inline
            (PD-073), a non-data request as a barrier in the byte stream
            (PD-074).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "83")
            .docAttribute("audit-node-source-lines", "23434-23440")

        DocMarkdown(#"""
        The class driver is `UsbSerialDriver`
            (`Sources/UsbSerial/Driver.swift:68`) over a `UsbDevice` ring
            session scoped to the function's interfaces, with
            `UsbSerialFunction` (`Function.swift:10`) reading the CDC ACM
            descriptors and `UsbSerialNodeDriver` (`NodeDriver.swift:224`) as
            the DeviceKit driver of the node. Bytes are held back, never
            dropped (PD-075).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "84")
            .docAttribute("audit-node-source-lines", "23441-23447")

        DocMarkdown(#"""
        **Gaps.** `UsbSerialEnvironment` (`NodeDriver.swift:35`) has one
            conformer, in the tests (`tests/UsbSerialTests/NodeDriverTests.swift:113`);
            the device is `UsbSerialSimulation`'s model on the simulated xHCI
            controller, so nothing has run against a device or an emulator's.
            No `Package.swift` or script other than its own names
            `usb-serial` or `UsbSerial`: no driver host loads it and no client
            of the family exists. The package states what it does not do
            (`drivers/usb-serial/README.md`, "Not written"): a class control
            request the device never answers stays outstanding after bring-up
            (PD-077: a `UsbDevice` ring session has no time limit on control
            requests), no remote wake, no vendor bridges. The package's tests
            are not in the host-suite registry (section 34).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "85")
            .docAttribute("audit-node-source-lines", "23448-23459")

        DocMarkdown(#"""
        Not a gap of §19: the kernel side of DeviceKit names no family.
            The family's interface is fixed here by PD-073 and not by
            DeviceKit.md; DeviceKit.md 11.2 is unchanged.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "86")
            .docAttribute("audit-node-source-lines", "23460-23462")

        DocMarkdown(#"""
        Folded at 7069 (PD-078, the change of 6809; read, tests not run),
          §19 with DeviceKit.md 10.2. The limitation the 6511 entry above
          quotes from PD-077 ("a `UsbDevice` ring session has no time limit on
          control requests") is closed: a control request queued on the
          default endpoint has the host's time limit, measured on the
          controller's microframe counter
          (`drivers/usb/Sources/UsbHost/Controller.swift:150`
          `controlDeadlines`, kept in queue order; `:551` and `:681` complete
          the expired request `timedOut` and those behind it `cancelled`;
          `:868` the sweep `service()` makes). Bulk, interrupt and isochronous
          transfers keep no limit of the host's. `UsbSerialDriver` now answers
          a line request the device never answers `failed`. The other gaps of
          the 6511 entry (one conformer of `UsbSerialEnvironment`, in the
          tests; no driver host loads the driver) stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "87")
            .docAttribute("audit-node-source-lines", "23464-23477")

        DocMarkdown(#"""
        Folded at 7069 (PD-079 to PD-083, the change of 7059; read, tests
          not run), §19 and DeviceKit.md 6.4, 10.2, 13.1. DeviceKit.md 13.1
          names what the `Audio` family carries ("endpoints for playback and
          capture with supported formats, sample rates and channel layouts;
          jack and connection detection; volume and mute controls exposed by
          the hardware") and not its shape; `drivers/usb-audio` gives it one
          and its first driver, as `usb-serial` did for `Serial`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "88")
            .docAttribute("audit-node-source-lines", "23478-23484")

        DocMarkdown(#"""
        The family is the target `AudioDevice`
            (`drivers/usb-audio/Sources/AudioDevice/Family.swift:190`
            `AudioEndpoint`, `:198` `AudioFamily`; `Wire.swift:36`
            `AudioRequest`, `:139` `AudioEvent`): one endpoint is one
            direction, its client holds an A.4 ring pair of 64-byte records
            and a sample buffer (PD-079). The buffer
            (`Buffer.swift:77` `AudioBufferDriver`, `:157`
            `AudioBufferClient`) carries the hardware position with its
            monotonic time in a header the driver writes under a sequence
            word (PD-080), which is 13.1 item 2 ("the driver reports the
            hardware position with timestamps on the monotonic clock at least
            once per period").
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "89")
            .docAttribute("audit-node-source-lines", "23485-23496")

        DocMarkdown(#"""
        The class driver is `UsbAudioDriver`
            (`Sources/UsbAudio/Driver.swift:158`) over a `UsbDevice` ring
            session, with `UsbAudioFunction` (`Function.swift:110`) reading
            the AudioControl topology and the streaming settings of revisions
            1 and 2 (PD-083); positions are stamped from the controller's
            frame counter carried to the monotonic clock (PD-081), and
            playback packets follow the rate or the device's feedback
            endpoint (PD-082). `ScaleTests` is its benchmark.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "90")
            .docAttribute("audit-node-source-lines", "23497-23504")

        DocMarkdown(#"""
        **Gaps.** There is no DeviceKit node driver around
            `UsbAudioDriver` (`drivers/usb-audio/README.md`, "Not written":
            "probe, bring-up budget, endpoint registration, power
            transitions"), so unlike `usb-serial` nothing presents it as the
            driver of a node. The device is `UsbAudioSimulation`'s headset on
            the simulated xHCI controller: nothing has run against a device
            or an emulator's. No source outside `drivers/usb-audio` names
            `AudioDevice` or `UsbAudio` (searched in every package and in
            `tessera/build`; `drivers/mac-audio` has types of its own), so no
            driver host loads it and the family has no client: 13.1 item 4's
            audio service does not exist in the tree. Also not written:
            implicit feedback, revision 3, compressed and 8-bit formats,
            selector and mixer controls, DSP offload (13.1 item 3, which is
            optional). The package's tests are not in the host-suite registry
            (section 34).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "91")
            .docAttribute("audit-node-source-lines", "23505-23519")

        DocMarkdown(#"""
        Not a gap of §19: the kernel side of DeviceKit names no family.
            The family's interface is fixed by PD-079 and PD-080 and not by
            DeviceKit.md; 13.1 is unchanged.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "92")
            .docAttribute("audit-node-source-lines", "23520-23522")

        DocMarkdown(#"""
        Folded at 7069 (AH-058, the change of 6879; read, tests not run),
          §19.1 ("The kernel enumerates the firmware-described devices (ACPI
          namespace or device tree)") with §5.2 and §6.6, on the hosted
          machine only. `HostedMachine.firmwareTree(_:)`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/FirmwareTree.swift:285`)
          writes the machine a test built (CPUs, idle tables, clusters and
          operating points, thermal zones, the counter's frequency) and a
          `HostedFirmwareDescription` of its board (`:69`) as a flattened
          device tree, version 17, with the arm64 bindings, or nil for a board
          that cannot be stated exactly. **To verify:** the decision's purpose
          is "so a test reads the same machine from firmware that it then runs
          on", and no reader of the kernel is yet such a test. The ten tests
          of `FirmwareTreeTests.swift` read the bytes back with a reader of
          their own (`ReadTree`, `:9`), and no source outside
          `tarwin-arch-hosted` calls `firmwareTree`: `tarwin-device`'s
          device-tree enumeration, `tarwin-power`'s idle and operating-point
          readers and `tarboot`'s firmware tables have not been given a tree
          it wrote. It changes no status: the hosted machine is a model a host
          test runs, not a target of §5.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "93")
            .docAttribute("audit-node-source-lines", "23523-23541")

        DocMarkdown(#"""
        At 7240 (DV-108, DV-109; tests run), §19.1 and DeviceKit.md 10.3 and
          A.2. Two statements above are out of date.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "94")
            .docAttribute("audit-node-source-lines", "23542-23543")

        DocMarkdown(#"""
        "`TarwinFirmware`'s device-tree inventory refuses the trees QEMU
            generates for the Arm and RISC-V `virt` boards": it now inventories
            them whole. A `reg` is a register range only below buses that
            carry `ranges` up to the root, whatever their `compatible`; a `reg`
            below any other bus (`/cpus`, I2C, a PCI host bridge's children)
            is an address local to that bus and the node has no register
            range; `device_type = "cpu"` nodes are kernel-owned
            (`tarwin-device/Sources/TarwinFirmware/FirmwareMmio.swift`
            `memoryMapped`, `physicalEntries`; `MachineInventory.swift`).
            `FirmwareBoardTreeTests` dumps the trees from QEMU for aarch64
            `virt` (GICv2 and GICv3) and riscv64 `virt` and checks processors,
            the interrupt controller, and each UART, RTC and virtio node's one
            register range and decoded interrupt. `drivers/platform`'s two
            parity tests that skipped on this (`RegistryTests.swift`,
            `testTheArmBoardsTreeBindsToTheKernelsInventory`,
            `testTheRiscVBoardsTreeBindsToTheKernelsInventory`) now run and
            pass.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "95")
            .docAttribute("audit-node-source-lines", "23544-23560")

        DocMarkdown(#"""
        "DeviceKit's match forms compare a whole property": a comparing
            form now matches when the whole value or any one element of a
            list property satisfies it
            (`tarwin-device/Sources/TarwinDeviceKit/Matching.swift`
            `MatchForm.matches`; `DeviceKitMatchingTests`
            `testAListPropertyIsMatchedByAnyOfItsElements`), so a manifest
            entry naming one `compatible` string or one `_CID` is offered a
            node that carries several. `drivers/platform`'s single-value
            match views (PD-012) are no longer needed for that and still
            work.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "96")
            .docAttribute("audit-node-source-lines", "23561-23570")

        DocMarkdown(#"""
        It changes no status. Still open in §19: no system call creates a
            slot, no firmware-call service table, `DmaMemoryPins` has no
            conformer outside tests, legacy VT-d has no `DmaTranslation`
            adapter, page requests are not serviced, AMD-Vi interrupt
            remapping, x64 I/O ports, peer DMA and PASID calls.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "97")
            .docAttribute("audit-node-source-lines", "23571-23575")

        DocMarkdown(#"""
        Read against its sources at 7358; it stands. `memoryMapped`
            (`FirmwareMmio.swift:362`) asks one or two address and size cells
            of the parent and `ranges` of every bus from there to the root, and
            `physicalEntries` (`:425`) returns no range for any other `reg`,
            rejecting only one that is not whole entries (`:434`);
            `MachineInventory.swift:187` marks `isProcessor` nodes
            kernel-owned. `MatchForm.matches` (`Matching.swift:22`) tries the
            whole value, then each element of an array, one level deep;
            `present` returns before either. Run here: `DeviceKitMatchingTests`
            (6 tests) and `FirmwareBoardTreeTests` (8 tests, the aarch64 `virt`
            trees with GICv2 and GICv3 and the riscv64 `virt` tree dumped from
            the installed QEMU), all passed. Not run: `drivers/platform`'s two
            parity tests. DeviceKit.md Appendix A.2 now states the list rule
            itself (DK-D14, see Corrections), so DV-109 records an
            implementation of the text, no longer a choice where it is silent.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "98")
            .docAttribute("audit-node-source-lines", "23576-23590")

        DocMarkdown(#"""
        Folded at 7266 (PD-084, the change of 7118; read, tests not run),
          DeviceKit.md 14.3 (`RealTimeClock`: "Wall-clock persistence for the
          time service") with §17.1 (`UTC`, "set only by the time service")
          and §26.2 (wake sources). `drivers/rtc` gains a fourth clock,
          firmware's own: the ACPI Time and Alarm device (`ACPI000E`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "99")
            .docAttribute("audit-node-source-lines", "23592-23596")

        DocMarkdown(#"""
        `ACPITimeAlarmClock`
            (`drivers/rtc/Sources/RealTimeClockDriver/ACPITimeAlarm.swift:30`)
            conforms to `RealTimeClock` and reaches the device only through
            `ClockFirmware` (`:20`), the evaluation of one control method. A
            device that reports no real time is not a clock; local time with
            a zone is read as UTC; the one wake alarm is programmed into both
            of firmware's timers (`setAlarm` `:191`, `cancelAlarm` `:218`).
            `RealTimeClockDeviceDriver` matches it by `acpi.hid` and
            `acpi.cid` (`Driver.swift:219`, `:221`), builds it at `:272`, and
            takes the wake notification through `firmwareNotified` (`:340`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "100")
            .docAttribute("audit-node-source-lines", "23597-23606")

        DocMarkdown(#"""
        The control methods come from the platform's AML namespace:
            `ACPINamespaceClockFirmware`
            (`drivers/platform/Sources/PlatformClocks/ClockFirmware.swift:13`;
            `notification(in:)` `:55`, `clockFirmware(of:)` `:66`), a new
            target `PlatformClocks` of `drivers/platform`
            (`Package.swift:18`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "101")
            .docAttribute("audit-node-source-lines", "23607-23612")

        DocMarkdown(#"""
        Tests: 17 in `drivers/rtc/tests/RealTimeClockDriverTests/TimeAlarmTests.swift`
            and 2 in `drivers/platform/tests/PlatformDevicesTests/ClockFirmwareTests.swift`,
            under the registry's `drivers.rtc` and `drivers.platform`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "102")
            .docAttribute("audit-node-source-lines", "23613-23615")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside the driver, `PlatformClocks`
            and their tests calls `firmwareNotified` or `clockFirmware(of:)`
            (searched in every package's sources): no driver host carries a
            `Notify` of the namespace to the driver, which is the gap
            recorded for every other driver of `drivers/` (no driver host
            loads one). The alarm is the hardware half of a wake source: §26.2
            names "timers flagged as wake sources", and nothing joins a wake
            timer of `tarwin-time` or `tarwin-power`'s wake alarms to a
            clock's `setAlarm` (section 26, §26.2 entries). The status of the
            section does not change.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "103")
            .docAttribute("audit-node-source-lines", "23616-23625")

        DocMarkdown(#"""
        Folded at 7347 (the change of 7292; read, tests not run),
          DeviceKit.md 13.1 rule 1 ("Audio drivers (integrated codecs and
          DSPs, USB audio class, …) implement the `Audio` family") with 6.4.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "104")
            .docAttribute("audit-node-source-lines", "23627-23629")

        DocMarkdown(#"""
        `UsbAudioNodeDriver`
            (`drivers/usb-audio/Sources/UsbAudio/NodeDriver.swift:260`) is a
            `Driver`: `probe` `:292`, `start` `:297`, `stop` `:444`, `suspend`
            `:460`, `resume` `:476`, `prepareForRemoval` `:497`. It opens a
            `UsbDevice` session on the node of the function's AudioControl
            interface, publishes one child node for each stream and registers
            `Audio` on it (`:414`); the endpoint is `UsbAudioStreamEndpoint`
            (`:223`). `NodeDriverTests.swift` has 10 tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "105")
            .docAttribute("audit-node-source-lines", "23630-23637")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside `drivers/usb-audio` names
            `UsbAudioNodeDriver`: no driver bundle or image carries it, and
            there is no audio service to open the `Audio` family (DeviceKit.md
            13.1 rule 2: "DMA ring buffers mapped into the audio service").
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "106")
            .docAttribute("audit-node-source-lines", "23638-23641")

        DocMarkdown(#"""
        Folded at 7724 (DV-110, DV-111, the change of 7672; read, tests
          not run), §19.4 rule 2 ("`DmaBuffer.create(domain, memory, range,
          direction)` pins a Memory object range and maps it at an I/O
          virtual address the kernel chooses at random within the domain"):
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "107")
            .docAttribute("audit-node-source-lines", "23643-23646")

        DocMarkdown(#"""
        `DeviceDmaHardware` gains `prepare(_:span:)`
            (`tarwin-device/kernel/Sources/TarwinDeviceKernel/DeviceDma.swift:58`,
            default nil `:99`), called by `DmaBuffer.create` in the calling
            thread before the handle-table lock and the device lock, so a pin
            that must bring a page back from the compressed pool, swap or a
            file waits under no device lock (DV-110).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "108")
            .docAttribute("audit-node-source-lines", "23647-23652")

        DocMarkdown(#"""
        The new package `tarwin-device/device-memory` (`TarwinDeviceMemory`)
            has `DmaPagePins` and `MemoryDmaPins<Gate>`
            (`Sources/TarwinDeviceMemory/MemoryDmaPins.swift:43`), the first
            conformer of `DmaMemoryPins` outside tests: it pins through
            `MemoryComposition.pinObject` of `tarwin-mm`, behind a
            `DmaMemoryGate` the composition supplies. A sealed or read-only
            object is refused for device-read mappings too (DV-111). Tests:
            13 in `DmaPagePinTests`, 2 in `DmaPagePinBenchmarkTests`, 4 in
            `kernel/Tests/TarwinDeviceKernelTests/DmaPrepareTests.swift`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "109")
            .docAttribute("audit-node-source-lines", "23653-23661")

        DocMarkdown(#"""
        This supersedes "`DmaMemoryPins` ... has no conformer outside
            tests" in the two entries above. **Standing:** no source outside
            the package's tests constructs a `MemoryDmaPins` or supplies a
            `DmaMemoryGate`, so no kernel pins a page for a device; and the
            package's tests are in no entry of the host-suite registry
            (section 34). It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "110")
            .docAttribute("audit-node-source-lines", "23662-23667")

        DocMarkdown(#"""
        Folded at 7798 (PD-085 to PD-088, the change of 7775; read, tests
          not run), DeviceKit.md section 15 (`Bluetooth`: "HCI transports over
          UART, USB, SDIO, PCIe", client "The Bluetooth service, which runs
          the host stack") with §4.2 (Bluetooth among "Every device driver",
          in user space). DeviceKit.md names the family and gives it no
          interface; `drivers/usb-bluetooth` gives it one and its first
          driver.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "111")
            .docAttribute("audit-node-source-lines", "23669-23675")

        DocMarkdown(#"""
        The family is `BluetoothFamily`
            (`drivers/usb-bluetooth/Sources/BluetoothTransport/Family.swift`):
            an endpoint with a description, counters and a wake, and a stream
            (`Wire.swift`), an Appendix A.4 ring pair of 64-byte records that
            carries HCI packets whole (PD-085). The driver is a transport and
            sends no HCI command of its own.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "112")
            .docAttribute("audit-node-source-lines", "23676-23681")

        DocMarkdown(#"""
        `UsbBluetoothDriver` (`Sources/UsbBluetooth/Driver.swift`) holds
            the client end of a `UsbDevice` ring session: one class request
            on the default endpoint for a command, one bulk transfer for a
            data packet, events and data cut out of their pipes by their HCI
            length fields (PD-087); a packet the controller did not take is
            reported lost on the stream (PD-086). `UsbBluetoothNodeDriver`
            (`NodeDriver.swift`) binds the device's node for a device of
            class E0/01/01 and the first interface's node inside a composite
            device (PD-088), and registers the endpoint. Its benchmark is
            `ScaleTests` (2 tests); the package has 37 tests in five files,
            against `UsbBluetoothSimulation` on the simulated xHCI
            controller.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "113")
            .docAttribute("audit-node-source-lines", "23682-23693")

        DocMarkdown(#"""
        Not in the specification, chosen by PD-085 to PD-088 and recorded
            here: the family's interface and stream wire, the loss report,
            backpressure by keeping receive transfers off the bus, and which
            node a class driver binds (DeviceKit.md 10.2 publishes a node for
            the device and one for each interface and leaves it open). No
            contradiction with Tarwin.md or DeviceKit.md was found.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "114")
            .docAttribute("audit-node-source-lines", "23694-23699")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside the package names
            `BluetoothFamily`, `BluetoothTransportEndpoint` or
            `UsbBluetoothEnvironment`: there is no Bluetooth service, the
            environment conforms only in `NodeDriverTests.swift`, and no
            driver process hosts the node driver. Of the four transports
            DeviceKit.md section 15 lists, USB is the only one written (no
            UART, SDIO or PCIe transport). The package's own list ("Not
            written"): voice over the isochronous interface, remote wakeup,
            and controllers that need a vendor's firmware. Nothing has run
            against a physical controller or an emulator's. The package's
            tests are in no entry of the host-suite registry (section 34).
            It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "115")
            .docAttribute("audit-node-source-lines", "23700-23711")

        DocMarkdown(#"""
        Folded at 8572 (PD-089 to PD-091, the change of 8513; read,
          `UsbVideoTests` run here, 40 passed), DeviceKit.md section 12.5
          with section 6.4 ("USB video class" among the generic class drivers
          Tessera ships) and section 18.4 (`Camera` among the system-service
          families, whose client is "The one system service the family
          names").
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "116")
            .docAttribute("audit-node-source-lines", "23713-23718")

        DocMarkdown(#"""
        DeviceKit.md 12.5 names two families for a camera, `CameraSensor`
            (rule 1) and `ImageSignalProcessor` (rule 2), and gives a camera
            that delivers finished frames, which a USB camera is, no
            interface: section 18.4 names a `Camera` family and section 12.5
            does not define it. `drivers/usb-video` gives it one
            (`Sources/CameraDevice/Family.swift`; PD-089): formats, a stream
            of whole frames in buffers the client gives, and the controls the
            device answers for (PD-091). `UsbVideoDriver` (`Sources/UsbVideo`)
            is a client of a `UsbDevice` ring session; it delivers only whole
            frames, drops and counts a damaged one, and stamps a frame with
            the monotonic time of the completion that carried its first
            payload (PD-090). Its benchmark is `ScaleTests` (2 tests).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "117")
            .docAttribute("audit-node-source-lines", "23719-23730")

        DocMarkdown(#"""
        Not in the specification, chosen by PD-089 to PD-091 and recorded
            here: the family's interface, the frame rule, the stamp, and how
            automatic exposure maps to the class's four modes. Open question
            41 is the family that is listed and not defined; no contradiction
            with Tarwin.md or DeviceKit.md was found. Rule 3 ("drivers cannot
            deliver frames to any other client") is the family policy of
            section 18.4, not something this package decides.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "118")
            .docAttribute("audit-node-source-lines", "23731-23737")

        DocMarkdown(#"""
        **Gaps that stand.** `UsbVideoEnvironment` has no conformer
            outside the package's tests ("over the driver runtime, which
            does not exist yet", the package's README); there is no camera
            service, so rule 3's grants and privacy indicators, and rule 4's
            protected path, have no subject. The package's own list ("Not
            written"): frame-based and stream-based formats (H.264, H.265),
            still image capture, extension units, and a clock recovered from
            the payload headers. Nothing has run against a physical camera or
            an emulator's. The package's tests are in no entry of the
            host-suite registry (section 34). The rows PD-089 to PD-091 of
            `docs/decisions.md` have two cells and no reason (section 38). It
            changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "119")
            .docAttribute("audit-node-source-lines", "23738-23749")

        DocMarkdown(#"""
        Folded at 9032 (AH-064, the change of 8620; DV-115, the change of
          8642; PD-092 and PD-093, the changes of 8752 and 8935; read).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "120")
            .docAttribute("audit-node-source-lines", "23751-23752")

        DocMarkdown(#"""
        AH-064, §19.3 ("`MmioRange.map` maps registers into the driver
            with device memory attributes") and §22.3 (the write-only doorbell page). A hosted device
            model was reachable from kernel address space only.
            `HostedAddressSpace.mapDevice`
            (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/UserDeviceMemory.swift:50`)
            maps whole pages of a register model into a process with read,
            write or both; `userDeviceLoad` (`:169`) and `userDeviceStore`
            (`:191`) are a user instruction's one access, and
            `offersWriteOnlyUserMappings` (`:119`) is the hardware fact §22.3
            makes a grant depend on. Execute, tagged and shadow-stack access
            are refused for a device page and the kernel's user copies find
            it unmapped. **Gap that stands:** no source outside
            `tarwin-arch-hosted` calls `mapDevice` on an address space
            (searched every package), so no hosted `MmioRange.map` or doorbell
            grant ends in it yet.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "121")
            .docAttribute("audit-node-source-lines", "23753-23767")

        DocMarkdown(#"""
        DV-115, §19.2 ("`DeviceSlot.reset(kind)`") and §19.6 step 1
            ("function-level reset where available, otherwise bus or platform
            reset"). The package had the `DeviceResetHardware` protocol and no
            PCI implementation. `PciFunctionReset`
            (`tarwin-device/Sources/TarwinDevice/PciReset.swift:106`) is one
            over a mediated configuration bus (`PciResetBus`, `:23`), and
            `PciResetRoutes.discover` (`:34`) reads which routes a function
            has: FLR through the PCI Express capability, else Advanced
            Features, and a bus reset only when every function below the
            bridge is in the function's isolation group. The reset is polled,
            never slept; the kernel writes the header back and leaves bus
            mastering, MSI and MSI-X off for the next driver instance.
            Its benchmark is
            `PciResetTests.testBenchmarkAResetCostsTheSameHoweverLongItWaits`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "122")
            .docAttribute("audit-node-source-lines", "23768-23781")

        DocMarkdown(#"""
        Not in the specification, chosen by DV-115: a function request
              is never turned into a bus reset by the kernel ("otherwise bus
              or platform reset" is left to whoever chooses the kind), a
              function that does not drain in one second is reset regardless,
              and platform reset is `unsupported` here. The first reads §19.6
              step 1 as a rule for the caller of `reset`, which the sentence
              allows; no text was changed.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "123")
            .docAttribute("audit-node-source-lines", "23782-23788")

        DocMarkdown(#"""
        **Gap that stands.** `PciFunctionReset`, `PciResetRoutes` and
              `PciResetBus` have no user or conformer outside `PciReset.swift`
              and its tests (searched every package and `tessera/build`): no
              composition gives a slot this hardware, so §19.6 step 1 still
              resets no PCI function on any machine.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "124")
            .docAttribute("audit-node-source-lines", "23789-23793")

        DocMarkdown(#"""
        PD-092 and PD-093, §19.2 (the platform driver) with §5.2 (ACPI tables).
            AML fields behind a `Connection` were refused. The interpreter now
            carries a `GeneralPurposeIo` field as pins and a
            `GenericSerialBus` (and SMBus, IPMI) field as the two-way buffer
            through three host calls
            (`drivers/platform/Sources/PlatformDevices/AML.swift:72`, `:74`;
            `acpiConnection`, `ACPI.swift:195`), and `BusRegionHost`
            (`drivers/platform/Sources/PlatformBuses/BusRegionHost.swift:40`)
            serves them from the GPIO and I2C controller drivers, turning a
            bus failure into the status byte firmware reads. `_REG` is run by
            `connectBus` (`:227`). **Gap that stands:** no source outside
            `drivers/platform` names `BusRegionHost` or `connectBus`, so no
            composition attaches a controller to it. Both rows have two cells
            of content and a reason; the form is Appendix B's.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "125")
            .docAttribute("audit-node-source-lines", "23794-23807")

        DocMarkdown(#"""
        It changes no status.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "126")
            .docAttribute("audit-node-source-lines", "23808-23808")

        DocMarkdown(#"""
        Folded at 9418 (PD-095 to PD-097, the change of 9356; read), §19
          (the kernel side is unchanged) and DeviceKit.md section 14.1
          ("`UsbTypeC` | Port controller and Power Delivery: data and power
          roles, contracts, alternate modes (DisplayPort, USB4), accessory
          detection, cable identity"). A new package, `drivers/usb-typec`,
          holds the family (`UsbTypeCFamily`, `UsbTypeCEndpoint`,
          `Sources/UsbTypeC/Family.swift`) and its first driver, `UCSIDriver`
          for the UCSI controller ACPI describes as `PNP0CA0`
          (`Driver.swift`, `Controller.swift`, `UCSI.swift`), with the mailbox
          over the device's `_DSM` on `drivers/platform`'s AML interpreter
          (`Sources/UsbTypeCFirmware/Platform.swift`). The driver never waits:
          it advances on firmware's notification and on a deadline.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "127")
            .docAttribute("audit-node-source-lines", "23809-23820")

        DocMarkdown(#"""
        What the package says of its own evidence (`README.md`,
            "Evidence"): nothing has run against hardware, no UCSI document is
            in the repository, and the wire layout is checked only against the
            package's own simulated policy manager, "so an error shared by both
            would not show".
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "128")
            .docAttribute("audit-node-source-lines", "23821-23825")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside `drivers/usb-typec` imports
            the module (the family's name was already in `tarwin-device`'s
            catalog, `DriverAPICatalog.swift:36`), so nothing holds the
            endpoint the README gives to the power service, and no driver
            process delivers `notified` or `deadlinePassed`. Host evidence
            only (run here, see the header).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "129")
            .docAttribute("audit-node-source-lines", "23826-23831")

        DocMarkdown(#"""
        Folded at 9959 (DV-116; read, not run: QEMU here is 6.2 and the
          script asks for 8.0), §19.6 on a target. The conformance guest has
          the case `device.restart-under-load`
          (`conformance/guest/Sources/GuestCases/DeviceRestart.swift`, run on
          the aarch64 QEMU machine by `conformance/check-device-restart-guest.sh`):
          QEMU's virtio-blk function, modern interface only, below a PCI
          Express root port and behind the SMMUv3; a client keeps
          `PortBlockQueue` at its depth while the instance of the virtio
          block driver library serving it is made to fail ten times in five
          ways (requests published and not taken, in the device, finished
          and not reported, a hung instance, a descriptor outside its
          domain). Each time the kernel-side path of the packages runs:
          `HardwareRegistry.revoke` through `RestartTeardown`,
          `KernelDeviceRestarts` with `DeviceDataPaths` keeping the requests,
          the function reset with `PciFunctionReset` (DV-115), a new lease,
          domain and ring pair, and the kept requests handed over under a new
          epoch. This is the first evidence of §19.6 against a device that is
          really reset and an IOMMU that really withdraws DMA, and the first
          composition of the restart paths with `tarwin-block` outside a host
          test, which the entry of 5363 above did not have (it quotes the package's
          README: "nothing composes it with `tarwin-block` or `tarwin-net`
          yet"). **What it does
          not show**, by its own account
          (`conformance/guest/README.md:464` to `:467`, DV-116): "The driver
          instance is an object of the image, not a process: no address
          space, thread or handle table dies with it, the interrupt is
          polled, and the manager's part of step 2 (launching the
          replacement) is the case's." So step 2's relaunch by a DeviceKit
          manager, the death of a driver process and the network and stream
          halves of the rule are still shown by nothing on a target, the
          case exists for aarch64 only, and the composition is the guest
          image's: `TarwinDeviceKernel` is still not in the linked kernel's
          module list. The status stays Partial.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "130")
            .docAttribute("audit-node-source-lines", "23833-23865")

        DocMarkdown(#"""
        Folded at 10008 (AH-071; read; `PCIExpressIsolationTests` run
          here, 9 passed), §19.2 (the filter refuses configuration writes
          that alter ACS) and §19.4 item 4 ("the platform's ACS and IOMMU
          configuration keep the transfer isolated"), on the hosted machine.
          Hosted PCI functions have extended configuration space
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PCIExpressIsolation.swift`):
          a port states the access control services it implements
          (`HostedPCIAccessControl`, `:23`, all five by default) and holds
          only the bits it implements, cleared by a reset; an endpoint can
          state ATS, page request and PASID capabilities; and
          `HostedPCIFunction.request` (`:201`) routes a function's own memory
          request hop by hop, so that a control left off has the consequence
          it has on hardware: a peer is reached without the request passing
          the root complex and its IOMMU (`directPeerRequestCount`, `:225`).
          This is a machine to test a kernel against, not a rule of the
          kernel. **Gap:** nothing yet uses it for that. No source outside
          `tarwin-arch-hosted` names `HostedPCIAccessControl`,
          `enabledAccessControl` or the request path (searched here), so no
          test runs `tarwin-device`'s enumeration, its isolation groups or
          `PciConfigWriteFilter` over a hosted hierarchy built with and
          without the controls, which AH-071 gives as the reason for the
          change ("building one without it is how a test proves the kernel
          then groups the functions together"). By AH-071's own account
          completion redirect is a held bit with no data path, and egress
          control and direct translated peer-to-peer are not offered. It
          changes no status.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "131")
            .docAttribute("audit-node-source-lines", "23867-23892")

        DocMarkdown(#"""
        Folded at 10047 (AH-072; read; `PlatformPowerTests` run here, 12
          passed), §19.2's `DeviceSlot.setPowerState(state)` row ("D0 to
          D3cold through PCI power management and ACPI or device-tree power
          domains"), on the hosted machine. A hosted board may have one
          `HostedPowerController`
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PlatformPower.swift:63`):
          per domain a request, a state, a reset line, a parent and a rise
          time on the machine's counter. A device behind a domain (`gate`,
          `:186`; `HostedGatedDevice`, `:298`) answers only while the domain
          is up and its line is not held (loads read all ones, stores are
          dropped, both counted), and loses its state on a power cycle or a
          reset. The device tree states it (`tessera,hosted-power-controller`,
          `power-domains`, `resets`) and the ACPI namespace gives each such
          device `_PS0`, `_PS3`, `_PSC` and `_RST`. Like AH-071 this is a
          machine to test a kernel against. **Gap:** no source outside
          `tarwin-arch-hosted` names it (searched here), so nothing runs
          `tarwin-device`'s power sequencing or `tarwin-power`'s suspend
          (§26.3) against a board on which a wrong order shows. AH-072 cites
          section 19.2 as listing "power domains and reset lines among what
          the kernel assigns a driver"; the section's text is the
          `setPowerState` row quoted above and the `DeviceSlot.reset(kind)`
          row ("Function-level, bus or platform reset"), operations of a slot
          and not resources assigned, and it leaves "clocks, resets,
          regulators and pin control that are not firmware-managed" to
          platform drivers in user space: the hosted controller is the
          firmware-managed kind only through its ACPI methods, and through
          the device tree it is hardware a platform driver would own (the
          hosted package owner's to state).
          ACPI tables are refused for a board where two devices share a
          domain; the device tree has no such limit. It changes no status.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "132")
            .docAttribute("audit-node-source-lines", "23894-23923")

        DocMarkdown(#"""
        Folded at 10241 (DV-117 and DV-118, the change of 10211; read;
          `PciHotPlugTests` and `PciHotPlugResourceTests` of `tarwin-device`
          run here, 14 and 10 passed), §19.1 ("its changes (hot-plug, removal,
          surprise removal)") and §19.6 rule 5 ("If the device has gone,
          pending operations complete with `DeviceRemoved`"). The gap above that "No source of `tarwin-device` reads a
          PCIe slot's presence or link state" is closed as a mechanism.
          `PciHotPlugSlot`
          (`tarwin-device/Sources/TarwinDevice/PciHotPlug.swift:124`) is the
          controller of one native hot-plug slot over the reset sequence's
          configuration bus: `service()` (`:352`) answers `arrived`,
          `removalRequested`, `removed` with an orderly or a surprise reason,
          or `failed` (`PciHotPlugEvent`, `:98`), and `start`, `quiesce`,
          `release` and `eject` (`:293` to `:334`) are its owner's entries;
          it is polled and neither sleeps nor allocates.
          `assignHotPluggedBars`
          (`Sources/TarwinFirmware/PciHotPlugResources.swift:153`) gives an
          arrived card's memory BARs addresses from the two windows firmware
          programmed into the port, in whole granules, and reports what it
          could not place. **Gaps that remain**, the first two by search here:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "133")
            .docAttribute("audit-node-source-lines", "23925-23943")

        DocMarkdown(#"""
        no source outside the two files and their tests names
            `PciHotPlugSlot` or `assignHotPluggedBars`, so nothing takes a
            port's hot-plug interrupt, calls `service()` on a timer, or
            stages the registry's inventory (`HardwareRegistry.stage`,
            `KernelDeviceSpace.reconcile`) from an event; no registry change
            is yet caused by a card;
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "134")
            .docAttribute("audit-node-source-lines", "23944-23949")

        DocMarkdown(#"""
        `removed` with the surprise reason reaches no driver's pending
            operations, so §19.6 rule 5 is still decided by nothing outside
            the tests;
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "135")
            .docAttribute("audit-node-source-lines", "23950-23952")

        DocMarkdown(#"""
        by DV-117 and DV-118 themselves: latch sensors and interlocks,
            ACPI and SHPC hot-plug and Thunderbolt are not handled; a bridge
            on the card is reported and nothing below it is configured; I/O
            BARs get nothing; only device 0 below the port is looked at and
            ARI function numbers are not used.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "136")
            .docAttribute("audit-node-source-lines", "23953-23957")

        DocMarkdown(#"""
        Both run against a model of a port in the tests; neither was run
        over the hosted machine's PCI hierarchy or on a target. It changes
        no status.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "137")
            .docAttribute("audit-node-source-lines", "23958-23960")

        DocMarkdown(#"""
        Folded at 10423 (PD-098 to PD-108, the change of 10401; read, not
          run). DeviceKit.md section 15 names the `Printer` family ("IPP over
          USB (generic driver); network printers need no driver", line 579) and
          the firmware-update family without their interfaces; the change
          defines both beside their first drivers (`drivers/usb-printer`,
          targets `PrinterDevice`, `UsbPrinter`; `drivers/usb-dfu`, targets
          `FirmwareUpdateDevice`, `UsbDfu`) and extends the `UsbDevice` ring
          (PD-105, `drivers/usb/Sources/UsbDeviceRing/`). PD-104 matches class
          7 subclass 1 and drives only protocol 4, which is what "IPP over USB
          (generic driver)" asks. Caller by caller: outside the two packages
          only `drivers/usb/Sources/UsbDeviceRing/Session.swift` names them,
          and no composition under `tessera/build` loads either driver. The
          family interfaces are decisions where DeviceKit.md is silent, so
          nothing in the specification was changed.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "138")
            .docAttribute("audit-node-source-lines", "23961-23974")

        DocMarkdown(#"""
        Folded at 11326 (PD-118, the change of 11271; read, tests not run),
          §19.2's last paragraph ("Clocks, resets, regulators and pin control
          ... through DeviceKit's platform services"). The device-tree half of
          the platform inventory now carries those references:
          `PlatformDependency` (`drivers/platform/Sources/PlatformDevices/Node.swift:58`)
          names clock, reset, power-domain, interconnect, GPIO, regulator and
          pin-control dependencies by controller firmware path and the unchanged
          cells; parsing (`DeviceTree.swift:434` to `:533`) sizes each entry by
          the controller's `#...-cells`, stops at an unknown or ambiguous
          phandle rather than trusting later bytes, keeps supplies and pin states,
          and bounds the list. `powerControlName` gives clocks, resets and
          regulators one exact hexadecimal spelling for `PowerControl`
          (`Node.swift:102`); power domains, interconnects, GPIO lines and pin
          states remain evidence because that family has no operation for them.
          Tests cover the full inventory and the duplicate/unresolved-handle
          truncation (`EnumerationTests.swift:220` to `:328`). **Gaps:** ACPI
          dependencies are still empty by design (firmware-managed power
          resources are evaluated rather than named by controller and cells);
          no DeviceKit manager exists to publish or consume the inventory, no
          platform-service driver resolves a dependency, and no driver host
          passes one to a driver. This is enumeration evidence only; the slot
          and platform-service gaps of §19 stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "139")
            .docAttribute("audit-node-source-lines", "23976-23997")

        DocMarkdown(#"""
        Folded at 11387 (DV-120, the change of 11336; read, tests not run),
          §19.2's `DeviceSlot` surface with DeviceKit.md 9.2. The native user-space
          proxy `NativeDeviceSlot`
          (`devicekit/tarwin/Sources/NativeDriverKit/NativeDeviceAccess.swift:42`)
          now performs the two-phase MMIO and interrupt inventories exactly: count
          first, exact capacity second, all published handles adopted atomically,
          and every handle of a malformed successful answer closed before the error
          is thrown. `allocateVectors` has the same all-or-none shape; mapping,
          interrupt completion, configuration access, power, reset and firmware
          calls carry the generated call arguments while leaving rights, epochs,
          aperture bounds, write filtering and service policy in the kernel.
          **Gaps:** this is client glue, not kernel implementation. No driver or
          device manager outside `NativeDriverKitTests` names `NativeDeviceSlot`,
          `NativeMmioRange` or `NativeInterrupt` (the manager imports the package
          but does not use these types), and the kernel-side slot creation,
          platform-service and driver-host gaps of §19 stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "140")
            .docAttribute("audit-node-source-lines", "23999-24014")

        DocMarkdown(#"""
        Folded at 12129 (DV-123, the change of 12049; read, tests not run),
          §9.4's DeviceRoot authority and §19.1's enumeration duty. The kernel
          registry surface now has `DeviceRoot.change`, `DeviceRoot.snapshotNode`
          and `DeviceRoot.changeEvent` beside `createSlot`
          (`tarwin-device/Sources/TarwinDevice/DeviceRootCalls.swift`,
          `HardwareRegistry.swift`, and the provider in
          `tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceContext.swift`).
          The summary answers snapshot/change kind, current revision and count;
          node records are fixed 512-byte version-1 records and event records
          fixed 528-byte records, served only for that exact revision so a
          manager never assembles a tree from mixed revisions. Slot granting
          remains the creation handle transferred through the driver's bootstrap
          channel. The package's benchmark is stated to be flat from 16 to
          4,000 devices. **Gaps:** the DeviceKit manager still does not consume
          this surface in a running system, no kernel image composes the device
          kernel package, and open question 14 remains only about whether the
          private wire should become normative text.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "141")
            .docAttribute("audit-node-source-lines", "24016-24032")

        DocMarkdown(#"""
        Folded at 12584 (AH-077 and the change of 12544; read, the filtered
          tests not run), §19.6's PCI function-reset and MSI/MSI-X programming
          sequencing. The hosted kernel port now adapts its ECAM and memory
          windows to tarwin-device's sequencing protocols:
          `HostedPCIResetBus` is a `PciResetBus`, `HostedPCIMsiConfig` an
          `MsiConfigPlatform`, and `HostedPCIMsiXTable` an
          `MsiXTablePlatform`
          (`tarwin-arch-hosted/kernel-ports/Sources/TarwinArchHostedDevice/PortProgramming.swift:33`,
          `:86`, `:89`, `:152`, `:253`, `:364`). The adapters deliberately do no
          sequencing themselves; reset ordering, retries and verification remain
          tarwin-device's tested state machines. Configuration reads with no
          completer are nil rather than a forged all-ones register, and MSI-X
          accesses reread the BAR base so reset cannot keep a stale host pointer.
          **Gaps:** these are hosted adapters over emulated windows, not a driver
          bound in a booted kernel or on-device evidence; no composition yet
          programs a real function or vector. The central decision row DV-126
          (peer-DMA reservation reference counting) is absent again at 12584
          although `PeerDmaReservations.swift` remains; this is a decision-record
          defect, not evidence that the implementation disappeared.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "142")
            .docAttribute("audit-node-source-lines", "24034-24052")

        DocMarkdown(#"""
        Folded at 12609 (AH-078, the change of 12607; read, the tests not
          run), §19.6's platform power and reset ordering. The hosted board now
          has `HostedPlatformDeviceControl`
          (`tarwin-arch-hosted/kernel-ports/Sources/TarwinArchHostedDevice/PlatformPowerControl.swift`),
          one adapter conforming to both `DevicePowerHardware` and
          `DeviceResetHardware`: power requests become the domain request
          register, reset becomes the pull-once reset register, a power-up
          completion waits for the hosted rise time rather than instant success,
          and D1/D2/D3hot are unsupported instead of silently substituted. This
          lets tarwin-device's own power/reset controllers execute against
          register-shaped hosted hardware rather than a scripted mock. **Gaps:**
          it is still a hosted model, no booted kernel composes it behind a real
          driver, and no target power/reset transition was observed here. The
          device-power composition and driver-lifecycle gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "143")
            .docAttribute("audit-node-source-lines", "24054-24067")

        DocMarkdown(#"""
        Folded at 12750 (DV-127 of 12655, AH-079 of 12679 and the LibTessera
          decode of 12712; read, tests not run), §19.1's enumeration facts and
          §19.6's power/reset ordering. DeviceRoot node word 15 now carries the
          hardware revision (`tarwin-device/Sources/TarwinDevice/DeviceRootCalls.swift:7`,
          `:58`): the low eight bits of the PCI class/revision register for a PCI
          function, zero for a bus with no revision fact; `HardwareDevice` keeps
          it as a first-class byte (`HardwareRegistry.swift:59`). LibTessera
          decodes it into `DeviceRootNode.revision`
          (`libtessera/Sources/LibTesseraNative/DeviceKit.swift:136` to `:145`,
          `:204`). On the hosted machine, `HostedPCIDeviceControl` is one
          noncopyable power-plus-reset hardware handle for a PCI function,
          programming PMCSR power states and the bridge slot/reset controls
          rather than a scripted mock. **Gaps:** the DeviceKit manager still does
          not consume the DeviceRoot surface in a running system, these hosted
          controls are not a booted-kernel or real-device transition, and the
          central rows DV-127 and AH-079 were dropped again by the later change
          of 12716 (section 38). The composition and driver-lifecycle gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "144")
            .docAttribute("audit-node-source-lines", "24069-24085")

        DocMarkdown(#"""
        Folded at 13079 (AH-080's test completion of 13079; read, not run), the
          §19 hot-plug boundary. `HostedPCIHotPlugTests`
          (`tarwin-arch-hosted/kernel-ports/Tests/TarwinArchHostedDeviceTests/HotPlugTests.swift:85`
          to `:171`) now discovers slot facts and drives the real
          `PciHotPlugSlot` state machine over the hosted hierarchy for card
          arrival, attention-button orderly removal, a slot with no command or
          link-change events, and power-fault surprise removal. The servicing loop
          advances the manual machine while calling `slot.service()`, so the
          behavior tested is register-level hosted-machine behavior rather than a
          scripted sequence. **Gaps:** these are host tests over the hosted machine
          model; they do not prove DeviceKit composition, interrupt delivery in the
          linked kernel, or any real PCI Express hot-plug hardware. §19's hardware
          and composition gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "145")
            .docAttribute("audit-node-source-lines", "24087-24099")

        DocMarkdown(#"""
        Folded at 13119 (PD-124, the change of 13106; read, tests not run),
          §19.2's device-slot resources and §17.1's UTC source chain.
          `NativeClockSlot` (`drivers/rtc/Sources/NativeRealTimeClock/NativeClockSlot.swift:90`
          to `:182`) is the native driver-runtime adapter a user-space RTC driver
          instantiates. It accepts exactly one slot MMIO range, maps it at offset
          zero with device-memory attributes for the runtime-supplied page
          granularity, and closes surplus resource handles rather than half-using a
          malformed node (`:133` to `:154`). One wired interrupt is bound with
          `Object.waitAsync` in level mode and completed through the same object
          (`:156` to `:174`), matching §18.2 rule 1's level-signaled interrupt
          object. The x64 port path and ACPI Time-and-Alarm firmware path fail
          closed because the kernel wire contract has no port grant or suitable
          method encoding (`:176` to `:182`). `NativeClockSlotTests`
          (`drivers/rtc/tests/NativeRealTimeClockTests/NativeClockSlotTests.swift:31`
          to `:107`) records the exact object calls for those behaviors. **Gaps:**
          the adapter is a library, not a composed native driver process; no real
          RTC hardware or time-service UTC chain was exercised; CMOS and ACPI
          clocks remain unsupported on this path. Open question 8 already records
          the missing x64 port-resource contract; the ACPI method encoding is a
          further specification/implementation gap, not corrected here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "146")
            .docAttribute("audit-node-source-lines", "24101-24120")

        DocMarkdown(#"""
        Folded at 13139 and 13162 (both read, neither run), host-machine and
          tarwin-device evidence for §19.6's driver/device removal and restart
          machinery. The hosted register model now proves recovery from a slot
          power fault: power stays off while the externally injected fault
          remains, link training and card recovery run only after it clears, and
          the latched power-fault event still requires software acknowledgement
          (`tarwin-arch-hosted/Tests/TarwinArchHostedMachineTests/PCIExpressTests.swift:764`
          to `:805`). The kernel-port test drives the real `PciHotPlugSlot` state
          machine: surprise removal is reported, reinsertion returns the slot to
          `on`, and a power fault reports removal plus `.failed(.power)` while
          leaving the slot unpowered
          (`tarwin-arch-hosted/kernel-ports/Tests/TarwinArchHostedDeviceTests/HotPlugTests.swift:145`
          to `:182`). **Gaps:** these are hosted simulations of the hardware and
          state machine; no physical PCI hot-plug target, DeviceKit composition or
          driver-restart client exercised the path, and §19.6's transparent replay
          remains uncomposed. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "147")
            .docAttribute("audit-node-source-lines", "24122-24137")

        DocMarkdown(#"""
        Folded at 15123 (DV-138, the change of 14638; read, tests not run),
          §19.1's firmware-described device inventory. ACPI `_DSD` device
          properties are decoded into typed integers, strings, buffers, nested
          packages and live-namespace references while preserving key bytes and
          order (`tarwin-device/Sources/TarwinFirmware/AcpiDeviceProperties.swift:1`
          to `:102`); only the Device Properties UUID is interpreted, other
          well-formed UUID data is ignored, and a malformed outer shape,
          duplicate or empty key, unresolvable reference or excessive nesting
          faults the device description rather than letting a driver match
          partial evidence. `AcpiDevice.properties` carries the result
          (`AcpiDevices.swift:41` to `:42`) and `describe` faults the entry when
          `_DSD` cannot be decoded (`:393` to `:399`). The fixture covers scalar,
          buffer, nested-package and self-reference properties and a malformed
          `_DSD` (`tests/TarwinDeviceTests/AcpiDevices.swift:95` to `:130`).
          **Gaps:** no linked kernel composes the ACPI inventory, DeviceKit does
          not yet consume these properties in a running driver match, and the
          section's enumeration/composition gaps stand. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "148")
            .docAttribute("audit-node-source-lines", "24139-24155")

    }
}
