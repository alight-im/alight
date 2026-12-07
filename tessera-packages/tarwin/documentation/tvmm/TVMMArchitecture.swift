import DocKit

/// Conceptual architecture of the reference virtual machine monitor: what
/// composes a machine, which boundaries are architectural and which evidence
/// each host backend can carry.
@DocPage(title: "TVMM architecture", path: "tarwin/tvmm/architecture")
enum TVMMArchitecture {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        TVMM is Tarwin's reference virtual machine monitor. It is deliberately a composition of narrow pieces rather than one emulator core: the hypervisor call boundary supplies vCPU execution and interception evidence, the machine runtime owns architectural exit dispatch, the PCI bridge owns enumeration and MMIO completion, device models own virtio-visible state, and the host embedder supplies memory, threads, files, clocks, entropy, input and network attachment. This separation is the security boundary as well as the implementation shape: guest input is decoded once, validated at the layer that understands it and never reinterpreted opportunistically after backpressure.
        """#)

        DocText("Machine composition").docHeading(1).tocID("machine-composition")

        DocText(#"""
        The KVM-hosted x64 machine has guest RAM, a precise-time virtio clock in PCI slot 0, a virtio console in slot 1, virtio disks from slot 2, virtio-fs devices after the disks, virtio-input devices after those, optional virtio-sound and virtio-gpu functions after the input devices, virtio-pmem at slot 27 when present, virtio-vsock at slot 28 when present, virtio-balloon at slot 29, virtio-rng at slot 30 and virtio-net at slot 31 when present. The fixed slots are part of machine shape, not incidental numbering: snapshots, ACPI/device firmware description and guest discovery have to agree about them. Dynamic slots are assigned deterministically from configuration order so a restored shape cannot accidentally name a different device.
        """#)

        DocText(#"""
        The machine runtime is the only exit-dispatch boundary. It admits coherent RAM, ECAM and PCI memory apertures, completes exact-once ECAM and BAR accesses through the stopped vCPU backend, treats ordinary holes as holes rather than device failure, dispatches x64 ACPI power-control ports, routes aarch64 HVCs into the bounded PSCI power plane and rv64 ECALLs into the SBI control plane, and refuses unsupported services closed. CPU hot-plug is published through the architecture's firmware control plane — the x64 event device, aarch64 PSCI presence or rv64 SBI HSM presence — only after the vCPU object and runtime installation are both atomic with machine execution.
        """#)

        DocText("Hypervisor backends").docHeading(1).tocID("hypervisor-backends")

        DocText(#"""
        TVMM speaks the section 23 typed machine-call contract. On Linux x86-64 the KVM gate implements that contract over KVM objects; on Tarwin the native backend binds the kernel's own machine calls. The VMX machine monitor additionally runs the same machine on Tarwin's Intel run path under nested VMX. These backends prove different evidence. KVM proves real Linux guest interoperation on the host. The native binding proves call-shape and ownership parity with the kernel's providers. The VMX monitor proves TVMM's exit composition against Tarwin's own Intel vCPU implementation. None of them alone proves physical Intel execution, aarch64 execution or every device payload's migration installation.
        """#)

        DocText(#"""
        vCPU close is exact execution ownership. A handle cannot be closed while execution owns it, and once close succeeds a stale or racing handle cannot re-enter the kernel. Machine teardown is therefore not a race hidden by Swift object lifetime: vCPUs are removed from the machine's live table and the machine cannot close while one remains.
        """#)

        DocText("Devices").docHeading(1).tocID("devices")

        DocText(#"""
        Virtio devices are split-ring PCI functions in the reference machine. Their common transport owns feature negotiation, configuration generation, queue enablement, MSI-X state and reset. Device models own only device-visible state. Once a descriptor chain has been validated, the device retains an immutable operation snapshot behind host or memory backpressure; retrying never reinterprets bytes the guest may have changed. Queue order is per queue, malformed framing breaks deterministically and reset is the cancellation point of retained work. This rule appears in block I/O, network transmit, console output, input status, persistent-memory flush requests, sound, file-system requests, GPU commands, vsock packets and balloon memory transfer because it is the difference between backpressure and silent loss.
        """#)

        DocText(#"""
        The backend-independent `TVMMDevices` package keeps the same device state machines Foundation-free so they can run in simulations, conformance tests and future system-program composition. The hosted `TVMM` module contains the PCI composition and host integrations. Where both representations exist, behavior is pinned by tests against the same virtio wire contract rather than by sharing host-specific code.
        """#)

        DocText(#"""
        The virtio-net control plane is part of machine state rather than a pile of host preferences. Receive modes and address tables are exact control commands; automatic steering preserves flow ordering by queue; VLAN filtering starts empty when negotiated, admits only the twelve-bit identifiers the driver adds and never filters untagged traffic. Configurable receive-side scaling follows the same ownership rule: the device publishes its key, table and hash capabilities, validates the canonical RSS command exactly, hashes untunneled IPv4/IPv6 TCP and UDP tuples with the virtio Toeplitz rule, treats the last accepted multiqueue command as the steering mode and drops a packet whose selected RSS queue is reset rather than silently reordering it onto queue zero. HASH_REPORT extends the negotiated virtio header in both directions and reports exactly the classifier's value and type on receive, or REPORT_NONE when no enabled type applies. When RSS is negotiated its parameter command is the sole hash parameter surface; without RSS the canonical HASH_CONFIG command supplies the key and enabled types. Both forms are stopped-state machine state rather than host inference. A migration or link-move announcement is a real device status bit: the monitor raises it through a configuration-change notification, the device clears it only when the driver's virtio acknowledgement command completes, and stopped-state capture carries it with the rest of the driver-visible control state. Losing that bit would silently skip the gratuitous announcements a migrated guest owes its network peers.
        """#)

        DocText(#"""
        Network large-send offload is packet-evidence work, not trusted metadata. TCP segmentation propagates a stream position and end-of-stream flags; UDP segmentation is the different UDP_L4 contract: one prototype datagram is expanded into complete independent UDP datagrams with their own IPv4 total length or IPv6 payload length, UDP length, transport checksum and, for IPv4, moving identification and header checksum. No UDP output is an IP fragment and the TCP-only ECN modifier is invalid on UDP_L4. Transmit validation is exact, while host links own the plain Ethernet consequences through the same segmentation routine: TAP writes the independent frames and the NAT expands them before host UDP sockets because a socket cannot carry one superframe as several datagrams. Toward the guest, GUEST_USO4 and GUEST_USO6 remain family-specific even though the virtio header has only one UDP_L4 type; the device parses the completed frame and publishes it whole only when the parsed family and UDP transport match the negotiated bits. A large UDP packet without that authority is divided before delivery, preserving wire behavior without requiring the host link to know what the driver negotiated.
        """#)

        DocText("Boot and firmware").docHeading(1).tocID("boot-firmware")

        DocText(#"""
        Direct boot is explicit machine construction, not an accidental loader side effect. Linux composition places kernel, initrd and command-line evidence and publishes x64 ACPI tables. Tessera composition installs already authenticated kernel, device-tree and boot-set bytes into disjoint zeroed extents, constructs the architecture entry environment and binds the Tarwin boot-information block, memory map and measurements. x64 entry receives the descriptor table, identity map and register state required by the boot contract before the entry address is programmed.
        """#)

        DocText(#"""
        x64 firmware description is deliberately minimal: ACPI tables and power-control ports for the virtual platform, plus the TPM2 table and event-log location. There is no legacy platform-device emulation merely because a real PC has it. UEFI boot remains an open implementation boundary; direct-boot evidence must not be read as firmware-boot evidence.
        """#)

        DocText(#"""
        rv64 firmware description is an AIA machine rather than a legacy PLIC board. The composer publishes every rectangular-topology hart with exact ISA extension, paging-mode and local-interrupt-controller evidence; architectural timebase frequency; a supervisor IMSIC whose routes are the per-hart supervisor external cause; and a supervisor APLIC wired domain whose msi-parent is that IMSIC. PCI legacy interrupts use the APLIC two-cell source/trigger form while PCI MSI/MSI-X uses the IMSIC identity requester map. The same composer validates the ISA words, timebase, interrupt capacities and disjoint RAM/ECAM/PCI/APLIC/IMSIC apertures before publication, so firmware cannot claim an interrupt machine the hypervisor did not compose. TarwinBoot's independent processor and interrupt-evidence readers are the parity boundary. Tessera rv64 direct boot uses that same firmware object's RAM and MMIO inventory for placement: handoff, boot set and measured-boot log at the bottom of the first RAM extent, a randomized tarboot-relocated kernel above them and the flattened tree at its top, with the IMSIC/APLIC/PCI windows typed in the handoff memory map. Linux rv64 direct boot uses the same object as its sole machine authority too: the version-0.2-or-later little-endian `Image` is loaded exactly at RAM base plus its header's image-load offset, and composition is refused unless that address is the architecture's 2 MiB PMD boundary. The initrd and device tree occupy disjoint memory above the effective kernel image, the tree replaces prior bootargs rather than duplicating them and carries exact initrd start/end cells, and ordered booting enters only hart zero with a0 zero and a1 naming the tree. An rv64 host vCPU backend and end-to-end guest boot remain separate evidence.
        """#)

        DocText(#"""
        aarch64 firmware description follows the same rule for the machine's GICv3, ITS, PSCI and architected timer composition. `ArmMachineFirmware` exposes the exact RAM aperture and MMIO reservation inventory it proved coherent, rather than forcing direct boot to repeat those facts in a second configuration language. Tessera aarch64 direct boot composes from that object: the TBIB handoff and boot set sit at the base of the first RAM extent, the measured-boot TCG log follows them, the tarboot-relocated kernel occupies a randomized 16 KiB-aligned position above them and the flattened device tree closes the top of that extent. Linux aarch64 direct boot uses the same firmware object as its sole machine authority: the arm64 `Image` occupies its header's text offset above a 2 MiB aligned RAM base, the initrd and no-more-than-2 MiB device tree occupy disjoint memory above it, the tree carries the kernel command line and exact initrd start/end cells, the initrd and kernel share a protocol-conformant 1 GiB-aligned physical window, and entry passes the tree address in x0. ECAM, PCI memory, GIC distributor, per-CPU redistributor and ITS windows are typed reservations in the Tarwin memory map. Placement is therefore a consequence of the firmware the guest reads, not a parallel description that can drift from it. An aarch64 host vCPU backend and end-to-end guest boot remain separate evidence.
        """#)

        DocText("Evidence boundaries").docHeading(1).tocID("evidence-boundaries")

        DocText(#"""
        Portable tests prove wire validation, state ownership and composition decisions. Linux guest tests additionally prove real guest-driver interoperation when the required kernel and initramfs are supplied. Snapshot tests prove capture and restore only for the devices whose stopped-state records are complete. A passing host test never proves a Tarwin boot past the kernel boundary, a physical hardware result, UEFI integration, Android or Windows guest acceptance, confidential migration transport or complete DMA/IOMMU integration. Those boundaries belong in the coverage ledger and in the tests that close them; this page is the conceptual map, not the evidence ledger.
        """#)
    }
}
