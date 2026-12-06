import DocKit

/// Specification audit for §24, The reference virtual machine monitor. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 27343–28311.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§24 The reference virtual machine monitor — Partial", path: "tarwin/spec-audit/systems/24-the-reference-virtual-machine-monitor")
enum Section24ReferenceVirtualMachineMonitorAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 27343–28311. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "27343-28311")
            .docAttribute("audit-source-sha256", "311139b7bb6e8911d0f7bc5d1f4716b33f60a34e79cee44d2eb71c3d3089ee65")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17340 (the change of 17340; read, not run), §24.2 and §24.3.
          virtio-vsock transmit ownership is now definite. The device validates the
          packet facts it can judge without connection state — source and destination
          CID shape, negotiated stream/seqpacket type, operation range and payload or
          flag shape — while unknown types still produce the mandatory RST reply. A
          backend `.wait` is pre-transfer backpressure: the device retains the
          validated descriptor head plus an immutable packet snapshot copied before
          the first attempt, retries it before younger work, publishes no used entry
          while waiting and treats reset as cancellation. Only `.completed` transfers
          ownership exactly once. This is host device-model mechanism; no machine
          wiring or live guest service uses it yet. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "27345-27355")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15948, 16119, 16144 and 16161; read, not
          run), §24.4. tvmm snapshots now include virtio-iommu control state and
          validate snapshot bus-master state across the PCI function models, so
          restoration cannot silently resume a device whose DMA authority or control
          queue epoch does not match the saved machine. virtio PCI multi-queue
          transport establishment and MSI-X vector binding improve the guest-device
          transport composition, and virtio-gpu stopped state now records the
          host-resource-free boundary. These are model/wire mechanisms; no migration or
          physical passthrough acceptance changed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "27357-27365")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15731; read, not run), §24.2 and
          §24.3. `tvmm/devices` gains transport-independent virtio-vsock and
          virtio-iommu models. The vsock model carries validated stream and
          negotiated seqpacket packets for one immutable guest CID, the
          transport-reset event and atomic socket-switch backpressure on RX, TX
          and event queues (`tvmm/devices/Sources/TVMMDevices/Vsock.swift`).
          The iommu model exposes input and domain ranges, MAP/UNMAP,
          feature-gated MMIO translation and the fixed PROBE property window,
          canonical non-overlapping RESV_MEM endpoint properties, exact
          page-granular machine-aperture grants disjoint from RAM, compatibility-grouped
          endpoints, atomic host nested-translation snapshot exchanges,
          whole-mapping UNMAP semantics and validated host fault reports
          (`tvmm/devices/Sources/TVMMDevices/IOMMU.swift`). These are host
          device-model mechanisms; no machine wiring or live guest service uses
          them yet. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "27367-27381")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15681; read, not run). The tvgpu
          driver gains the serialized whole-device machine service: a
          machine-hosted `tessera.tvgpu` device whose completion-interrupt hook
          is a copyable view over a caller-owned cell, edges coalescing exactly
          as the contract states (`drivers/tvgpu/Sources/TvGpuGuest/MachineDevice.swift`).
          Host tests and the embedded check. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "27384-27389")

        DocMarkdown(#"""
        Folded at 15580 (the change of 15571; read, not run), §24.2. The tvmm
          virtio-block model gains writeback configuration
          (`tvmm/devices/Sources/TVMMDevices/Block.swift`). Host-tested
          device-model composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "27391-27394")

        DocMarkdown(#"""
        Folded at 15557 (the change of 15554; read, not run), §24.2. tvmm's
          device models gain virtio-input
          (`tvmm/devices/Sources/TVMMDevices/Input.swift`). Host-tested
          device-model composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "27396-27399")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15447 and 15516; read, not run),
          §24.2. tvmm's device models gain the virtio-balloon — feature bits
          through free-page hinting and reporting exactly as virtio 1.3
          section 5.5 carries them, unknown statistics tags preserved for the
          backend (`tvmm/devices/Sources/TVMMDevices/Balloon.swift`) — the
          console and pmem models, and the virtio-net multiqueue model over the
          scatter/gather core (`Network.swift`, `ScatterGather.swift`).
          Host-tested device-model composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "27401-27408")

        DocMarkdown(#"""
        Folded at 15432 (the changes of 15369 and 15397; read, not run),
          §24.3. tvmm now models virtio-blk features and request types including
          flush, discard, write-zeroes, secure erase, lifetime and multi-queue
          (`tvmm/devices/Sources/TVMMDevices/Block.swift:1` to `:72`). Its
          virtio-iommu has negotiated bypass authority: unattached bypass starts
          off, bypass domains never carry MAP entries, endpoint attachment must
          match a domain's bypass mode, MAP/UNMAP there is invalid, and moving an
          endpoint drops reservation/MMIO facts (`tvmm/Sources/TVMM/Iommu.swift:197`
          to `:225`, `:287` to `:350`, `:409` to `:430`). Both remain device-model
          mechanism, with no live guest service use or physical-machine evidence.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "27410-27420")

        DocMarkdown(#"""
        Folded at 15365 (the change of 15301, VM-077; read, not run), §24.1
          and §6.4. tvmm's direct-boot measurements are published as a bounded
          TCG crypto-agile event log in the x64 firmware-table extent; the
          serializer records supplied digests without reinterpreting them and
          refuses an empty, oversized or unbounded measurement set
          (`tvmm/Sources/TVMM/EventLog.swift:1` to `:36`). Linux/Tarwin boot code
          and the x64 ACPI placement were updated with host model tests. This is
          useful reference-monitor evidence, not a measured-boot verification on
          physical hardware or a secret-bearing guest. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "27422-27430")

        DocMarkdown(#"""
        Folded at 15319 (the change of 15243; read, not run), §24.3. The
          virtio core now has reusable exact chain data movement:
          `gatherReadableBytes` copies only device-readable descriptor bytes and
          `scatterWritableBytes` writes the exact used payload across writable
          segments or fails before a partial oversize write
          (`tvmm/devices/Sources/TVMMDevices/ScatterGather.swift:1` to `:55`).
          `VirtioEntropyDevice` is the first device model over that core: device
          ID 4, one request queue, no device-specific configuration, only writable
          descriptors, at least one and at most the writable capacity of random
          bytes, exact used length and reset/feature-state behavior
          (`tvmm/devices/Sources/TVMMDevices/Entropy.swift:1` to `:82`). This is
          real device-model composition, but still no MMIO/PCI transport or
          machine wiring exposes it to a guest. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "27433-27445")

        DocMarkdown(#"""
        Folded at 15225 (the change of 15149; read, not run), §24.3.
          `tvmm/devices` adds the transport-independent virtio 1.3 core: exact
          device-status and feature negotiation state, reset semantics
          (`tvmm/devices/Sources/TVMMDevices/DeviceState.swift:47` to `:149`),
          exact-span guest-memory access (`Memory.swift:1` to `:17`, `:75` to
          `:97`), split-ring
          layout validation, descriptor-chain parsing with indirect and in-order
          rules, direction ordering, loop/length refusal, broken-on-violation
          behavior, used publication and event suppression
          (`SplitVirtqueue.swift:53` to `:110`, `:217` to `:345`). This is real
          reusable device-model machinery, but no virtio-blk/net/console device
          model or machine composition uses it yet; the package itself says it is
          backend-independent core only. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "27448-27460")

        DocMarkdown(#"""
        VM-076 (`tvmm` authenticated-envelope host tests run, 6 passed), §24.4
          live migration. TVMA byte-stream framing is now shared by the selective
          assembler and a demultiplexer
          (`tvmm/Sources/TVMM/MigrationTransport.swift`): one confidential byte
          stream can carry interleaved memory and stopped-state envelopes, with each
          complete envelope returned unchanged and tagged by stream while HMAC
          authentication, canonical decoding and per-stream sequence ownership still
          happen only in the memory/state acceptance operations. The behavioral test
          interleaves complete memory and state migrations across arbitrary chunk
          boundaries and installs both through the real receivers; wrong-direction
          and unknown-stream failures are sticky, and the benchmark shows framing
          cost does not grow with migration history. **Gaps:** this is framing, not
          the confidential channel or control protocol itself: no connection,
          key-provisioning handshake, destination machine reconstruction or fencing
          message exists. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "27463-27477")

        DocMarkdown(#"""
        VM-075 (`tvmm` migration-source host tests run, 5 passed), §24.4 live
          migration. `MigrationSourceTransfer`
          (`tvmm/Sources/TVMM/MigrationTransfer.swift`) now composes the memory and
          stopped-state emitters with Checkpoint's ownership machine: initial precopy
          starts while the guest runs and retries from the contiguous accepted-page
          frontier rather than restarting the image, iterative dirty passes are the
          embedder's convergence policy, terminal stop emits the final dirty bitmap
          before exactly one memory-finish frame, then stopped CPU/device records
          resume at the VM-074 object frontier, and capture/prepare/commit/retire/
          abort advance only on their required evidence. Behavioral tests run the
          streams into real memory/state receivers through prepare, commit and
          retire; interruption tests prove initial-memory and stopped-state retries
          occupy the exact next sequence without duplicating an accepted object, and
          a benchmark shows repeated one-page dirty passes do not grow with pass
          history. **Gaps:** this is still source-side composition over callbacks,
          not a host-to-host migration: no machine backend supplies the evidence and
          payload closures, no destination machine installs the opaque records, no
          confidential connection or control protocol carries verification/fencing,
          and TRFS placement is absent. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "27478-27496")

        DocMarkdown(#"""
        Folded at 14475 (VM-074; `tvmm` migration-state host tests run, 7
          passed), §24.4 live migration. The stopped-state stream can now resume
          after transport backpressure or reconnection from the destination's next
          sequence plus its accepted object frontier:
          `emitMigrationStateFramesResuming` emits exactly the unaccepted CPU,
          device and finish suffix without rereading or duplicating an accepted
          owner (`tvmm/Sources/TVMM/MigrationStateWire.swift`). The receiver itself
          now rejects reordered or duplicate objects, so that frontier is exact. The
          behavioral test interrupts emission after two CPUs and one device, accepts
          that prefix in the real receiver, resumes with only the remaining device
          and finish, and
          completes coverage; the scale test covers the 512-CPU/full-device-mask
          boundary. **Gaps:** this is still wire composition, not a host-to-host
          migration: no source machine drives precopy/stop/final-copy through
          Checkpoint, no destination machine installs the opaque records, and no
          confidential connection carries the streams. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "27497-27512")

        DocMarkdown(#"""
        Folded at 13568 (the change of 13441, VM-071; read, not run): tvmm's rv64
          machine now answers VS-mode `ecall` with the SBI 2.0 base, HSM and
          system-reset extensions (`tvmm/Sources/TVMM/RvSbi.swift`). HART_START
          admits only a present stopped hart and an executable guest-memory entry,
          HART_STOP stops only the caller, status lookup is direct, unsupported
          extensions answer NOT_SUPPORTED, and shutdown/cold/warm reset latch the
          machine's terminal transition. This is machine-model evidence only; no
          Tarwin guest is booted through it and the wider rv64 device/state surface
          remains incomplete. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "27513-27521")

        DocMarkdown(#"""
        Folded at 13072 (VM-069 with VM-066, the change of 13040; read, not
          run), §24.4 snapshots of a machine with virtio-pmem. A pmem device
          yields a stopped-state record only while no backing flush is in flight
          (`tvmm/Sources/TVMM/Pmem.swift:203` to `:210`); the snapshot format
          carries the backing memory as `<id>.pmem`, with capture and restore
          closures in `tvmm/Sources/TVMM/Snapshot.swift`, and the KVM-hosted
          machine wires those closures to the real backing file
          (`tvmm/Sources/TVMMLinux/HostMachine.swift:753`, `:981`). `tvmm run`
          documents that `--pmem` memory is part of the snapshot and is restored
          over the backing file (`TVMMHost/RunSpec.swift:165` to `:170`).
          **Gaps:** an active flush makes capture refuse the device; the volume
          is still a Linux host directory rather than TRFS, this is the x64 KVM
          composition only, and no live migration carries the state.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "27523-27535")

        DocMarkdown(#"""
        §24.3: device models under `tvmm/Sources/TVMM/` (`Vsock`, `FileSystem`,
          `Pmem`, `Iommu`, `Audio`, `Rtc`). §24.4: `Checkpoint.swift:43`,
          `MigrationWire.swift:3`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "27536-27538")

        DocMarkdown(#"""
        §24.1: `tvmm/Sources/TVMM/NativeHypervisor.swift` is the vCPU backend over
          §23.3's calls (exit-record decode, register sets 0 to 3, per-vCPU run loop
          into `TvmmMachineRuntime.service`), tested against a model of the kernel's
          side of the contract.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "27539-27542")

        DocMarkdown(#"""
        §24.2 direct boot on x64: `tvmm/Sources/TVMM/X64BootEnvironment.swift`
          composes the §6.6 entry state (descriptor table, exact identity map,
          register set 3); `DirectBootInstall.swift` installs it and
          `NativeHypervisor.swift` programs it before the entry address.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "27543-27546")

        DocMarkdown(#"""
        §24.1 "over the hypervisor API": `tvmm/Sources/TVMM/HypervisorCalls.swift`
          binds every §23.3 call to the system-call gate;
          `tarwin-hv/tests/TarwinHVPortTests` drives it, the native vCPU and the x64
          entry state through `VirtualMachineCalls` and `IntegerRegisterCalls`.
          `tvmm/Sources/TVMM/NativeMachine.swift` owns a running machine: a thread
          per vCPU, secondaries powered on by the guest, one end for every thread
          (VM-037; `tarwin-hv/tests/TarwinHVPortTests/MachineTests.swift`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "27547-27553")

        DocMarkdown(#"""
        On a Linux x86-64 host `tvmm run` boots Linux x86-64 guests through the
          same native stack, with the §23.3 call gate answered by KVM
          (`tvmm/Sources/TVMMLinux/KvmGate.swift`, `LinuxGuest.swift`; ACPI tables
          `tvmm/Sources/TVMM/X64Acpi.swift`, direct boot `LinuxBoot.swift`; VM-038
          to VM-042), with secondary x64 vCPUs started by the guest's INIT and
          startup messages (VM-042). That is the device models and the call
          contract on another kernel's hypervisor, not evidence for Tarwin's own.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "27554-27560")

        DocMarkdown(#"""
        §24.2 "Tessera guests boot directly with the Tarwin boot protocol", on the same
          host backend: `tvmm/Sources/TVMMLinux/TarwinGuest.swift` enters the
          Tarwin x64 kernel placed by tarboot's loader
          (`tvmm/Sources/TVMMTarwin/TarwinKernel.swift`) with the handoff block,
          memory map and ACPI root pointer of `DirectBootInstall.swift` (VM-045).
          Run with the composed kernel of `tessera/build/tarwin-kernel`
          (`tvmm/tests/TVMMTests/TarwinGuest.swift`): the kernel admits the handoff
          and crosses to its virtual base (the `virtual` stage), then halts itself
          at the first check of `bootstrapAtVirtualBase`, at the same return
          address as under QEMU with KVM on the same host with
          `tarwin-image-stage`. The cause is not found; the `memory` stage is
          unobserved on tvmm. tvmm verifies neither the image signature nor the
          boot set on this path.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "27561-27573")

        DocMarkdown(#"""
        §24.3 virtio-net, "NAT by default", narrowed (VM-048): the machine has
          a virtio-net device in slot 31 (`HostMachine.swift`, `networkSlot`)
          whose link is tvmm's own NAT (`TVMM/Nat.swift`, `NatStream.swift`;
          host sockets and their poller in `TVMMLinux/NatLink.swift`), and
          `tvmm run` gives every guest one unless `--net none`
          (`TVMMLinux/Run.swift`). A Linux guest takes its lease, pings its
          router, moves eight megabytes each way over TCP, exchanges datagrams
          and is refused where nothing listens
          (`linuxGuestReachesTheHostThroughTheNat`), and keeps the device across
          a snapshot (`linuxGuestKeepsItsNetworkDeviceAcrossASnapshot`); the
          engine's rules are in `tests/TVMMTests/Nat.swift`. "Multi-queue"
          (VM-049): the device has a control queue, the machine offers a pair
          for each vCPU, and a Linux guest with four processors takes four,
          fetches on all at once with each pair's receive queue carrying its
          processor's answers, and changes its receive mode and station address
          (`linuxGuestUsesAQueuePairForEachProcessor`; the device's rules are in
          `tests/TVMMTests/NetworkControl.swift`). "With offloads", toward the
          guest (VM-057): the machine offers `GUEST_CSUM`, `GUEST_TSO4` and
          `MRG_RXBUF`; the NAT hands a guest that took them TCP packets of up to
          one IPv4 datagram with the checksum left to it, the device spreads a
          packet over the receive chains it needs and divides one the buffers
          cannot hold (`TVMM/NetworkReceive.swift`, `NetworkPCI.swift` `deliver`,
          `PCINotify.swift` `peek`/`complete`; rules in
          `tests/TVMMTests/NetworkReceive.swift` and the three VM-057 tests of
          `tests/TVMMTests/Nat.swift`). **Gaps that stand:** no
          receive-side scaling beyond automatic steering (no `RSS`/hash
          report); no VLAN filter or announce commands; no large UDP or IPv6
          packets toward the guest and no `GUEST_ANNOUNCE`; no IPv6 on the
          NAT; "bridged with the Hypervisor resource" has no attachment
          (`--net tap` is refused on the KVM backend) and `NetPolicy`
          (`Network.swift:3`) is still read by nothing; a Tessera guest has no
          driver to use the device with.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "27574-27605")

        DocMarkdown(#"""
        Read at 2456, §24.2 and §24.3 by element: ballooning and free-page
          reporting `tvmm/Sources/TVMM/Balloon.swift:23`, `:71`; topology
          `CpuTopology.swift`; PCIe bridge and MSI-X `PCIBridge.swift`, `MSIX.swift`;
          virtual TPM `VirtualTPM.swift`; block discard and write-zeroes
          `Block.swift:1`; network queue pairs and segmentation offloads
          `NetworkPCI.swift:85`, a bridged attachment refused without the
          `Hypervisor` resource `Network.swift:17`; precise time `Rtc.swift:1`;
          CPU hot-plug `CpuHotplug.swift:13` and its notification log
          `HotplugQueue.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "27606-27614")

        DocMarkdown(#"""
        **Gaps, read at 2456.** §24.4 "Snapshots of complete machine state to
          TRFS (incremental, using TRFS clones), restore": `Checkpoint.swift:6` is
          the phase machine of a transfer and takes the clone's durability as a
          flag from its caller (`seal`); nothing in `tvmm/Sources` constructs a
          `Checkpoint`, writes machine state to a TRFS file or takes a clone
          (the only source match for TRFS is a comment in `BlockPCI.swift:4`).
          Narrowed at 2648 (VM-044): `tvmm/Sources/TVMM/Snapshot.swift` has the
          snapshot store (`TvmmSnapshotStore.capture` `:212`, `restore` `:385`,
          `remove` `:424`): a memory image, the stopped CPU and device records as
          the migration stream, and a manifest whose rename is the commit; an
          incremental snapshot clones its parent's image through the volume and
          rewrites the dirty runs. The Linux volume is
          `TVMMLinux/SnapshotDirectory.swift:10`, whose `clone` (`:54`) is the
          `FICLONE` request of the host file system. **Gap that stands:** no
          source outside those two files and their tests constructs a
          `TvmmSnapshotStore`, so the `tvmm` executable has no snapshot or
          restore command; the volume is a host directory, not TRFS (no volume
          over `trfs` or over LibTessera's `File.clone` exists), and there is
          none for the macOS host.
          Narrowed again (VM-046): `TVMMLinux/HostMachine.swift` constructs the
          store for the KVM-hosted machine, both ways
          (`HostMachineControl.snapshot`, `HostMachineRestore`), over
          `TvmmNativeMachine.withStoppedCpus` (`TVMM/NativeMachine.swift`), the
          vCPU record of `TvmmNativeCpu.stoppedState` (`NativeHypervisor.swift`,
          x64, HV-028's sets) and the function records of
          `TVMM/StoppedState.swift`; `tvmm run --snapshots <dir> [--restore <id>]`
          (`TVMMLinux/Run.swift`) reaches it. Linux guests under load are
          restored from full and incremental snapshots
          (`tests/TVMMTests/LinuxSnapshot.swift`). **Gaps that stand:** only the
          console, block, network and entropy models give a record, so a machine
          with any other device cannot be snapshotted; aarch64 and rv64 vCPUs give none (no
          register set carries their system state, see the section 23 gaps);
          the volume is a host
          directory, not TRFS; nothing uses the records for live migration yet,
          though the stream they travel in is the migration stream.
          Narrowed again (VM-047): a snapshot now holds each disk the guest can
          write, taken at the same stopped instant, and a restore puts it back
          (`DiskImage.capture`/`revert`, `tvmm/Sources/TVMMLinux/Hosts.swift`;
          `snapshotHoldsTheMachinesDisksAsTheyWereWhenItWasTaken`,
          `diskImageIsCapturedWithItsHolesAndRevertedToWhatWasCaptured`).
          **Gaps that stand:** on a host file system without clones each
          snapshot copies all of each disk's data, not what changed since the
          last; a read-only disk is not captured, so it must be the same file
          at restore.
          §24.4 "per-VM resource limits through its job": no source in `tvmm`
          creates a job or sets a limit. §24.3 virtio-input "multi-touch": the
          device model passes events through (`Input.swift:1`); multi-touch
          contacts are composed only for the Android agent
          (`tvmm/Sources/AndroidWire/Input.swift:206`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "27615-27663")

        DocMarkdown(#"""
        Gaps: on macOS the `tvmm` executable still runs on Apple's Virtualization
          framework (`tvmm/Sources/tvmm-cli/VZRunner.swift:4`); no guest has run through the native
          backend on a booted Tarwin (§24.1): the system-call binding exists and is
          checked against the kernel's call providers, but the executable does not
          yet compose it and the machine owner with a LibTessera gate, guest RAM
          and threads; x64 application processors wait for the guest's INIT and
          startup messages (VM-042), which on Tarwin the kernel's local APIC model
          answers (`tarwin-hv/Sources/TarwinHV/X64ApicRegisters.swift`, HV-024),
          but that path has run only under KVM's APIC, not Tarwin's; §24.2's UEFI firmware with Secure Boot for other guests
          has no source match in `tvmm`; Venus (§24.3) is absent;
          §24.5 Android has hosted tests only.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "27664-27674")

        DocMarkdown(#"""
        Re-read at 3028, clause by clause, caller by caller (no source of
          `tvmm` changed after 2816). Every public type of `tvmm/Sources` was
          searched for by name in the sources (not the tests) of
          `tessera-packages/tarwin` and `tessera/build`. One function builds a
          machine outside the tests: `HostMachine.run`
          (`tvmm/Sources/TVMMLinux/HostMachine.swift:96`), reached from
          `tvmm run` on a Linux x86-64 host only (`tvmm-cli/main.swift:27` to
          `:35`; on macOS the executable is Apple's Virtualization framework,
          `VZRunner.swift`, whose devices are Apple's and not these models; on
          any other host it prints "this build has no hypervisor backend").
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "27675-27684")

        DocMarkdown(#"""
        What that machine holds (`HostMachine.swift:7` to `:17`, `:158` to
            `:180`): RAM as one aperture from zero, a virtio console in slot 1,
            virtio disks from slot 2 (at most 28), the entropy device in slot 30
            (VM-050), the network device in slot 31, the PCIe bridge with its ECAM
            segment and memory window, the in-kernel local APIC and ACPI power
            control. "Nothing else exists" (`:16`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "27685-27690")

        DocMarkdown(#"""
        **Gaps, §24.3.** The device models of every other row are
            constructed by no source outside their own files and the tests:
            `VirtioVsock`,
            `VirtioInput`, `VirtioSound`, `VirtioFS` with its DAX windows,
            `VirtioIOMMU`, `VirtioBalloon`, `VirtioGPU` (`GpuPCI.swift`, with
            `DisplayController`; no `tessera.tvgpu` device and no Venus context
            exist in the package at all), `VirtioPmem` and `VirtioRTC` (the
            "PTP clock" row). The Display row has no caller either:
            `MetalPresentation.swift` is named only by a check tool
            (`metal-present-check`). So of the eleven rows of the table two have
            a device in a machine that runs, and on another kernel's hypervisor.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "27691-27701")

        DocMarkdown(#"""
        **§24.3 virtio-rng, closed for the KVM-hosted machine** (VM-050):
            every machine has a `VirtioRNG` fed by the host's `getrandom`
            (`EntropySource`, `TVMMLinux/Hosts.swift`), and the device gives a
            stopped-state record. A Linux guest takes it as its hardware random
            source and reads it (`linuxGuestDrawsEntropyFromTheMachine`). **Gaps
            that stand:** the source is the hosting kernel's, not Tarwin's
            `Entropy` path; the Tessera guest has no driver for it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "27702-27708")

        DocMarkdown(#"""
        **Gap, §24.3 virtio-blk** ("Multi-queue, discard, write-zeroes;
            images on TRFS with copy-on-write snapshots"): a composed disk has a
            request queue for each guest processor and, when its image is a
            writable regular file, discard and write-zeroes (VM-051;
            `HostMachine.swift` disk composition, `DiskImage.applyBlockRanges` in
            `Hosts.swift`; a Linux guest uses all three in
            `tests/TVMMTests/LinuxBlock.swift`). Standing: the image is a host
            file opened by path (`DiskImage`), not an image on TRFS, and its
            snapshots are tvmm's own (VM-047), not TRFS copy-on-write; requests
            of every queue complete on the machine's one device lane.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "27709-27718")

        DocMarkdown(#"""
        **§24.2 CPUs** ("Up to the host's count; topology and features
            the configuration selects from the host's"): `HostMachine.run` takes
            at most the host's processor count and gives the guest the feature
            groups the configuration selects of those the host has (VM-052,
            HV-030); the selection is the create word, honoured by the KVM gate
            and by `VMXGuestCpu`, and a Linux guest finds exactly the selected
            groups (`tests/TVMMTests/LinuxCpu.swift`). **Standing**: the guest's
            processors are always cores of one socket; a socket or thread layout
            cannot be selected because the kernel answers the CPUID topology
            leaves from the vCPU index and §23.3's create call carries no
            topology. aarch64 and rv64 feature words are not defined.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "27719-27729")

        DocMarkdown(#"""
        **§24.2 Memory, closed for the KVM-hosted machine** ("ballooning
            and free-page reporting", VM-053): every machine has a
            `VirtioBalloon` whose host (`MemoryBalloon`, `TVMMLinux/Hosts.swift`)
            returns inflated pages and reported extents to the host through
            `TvmmHostGate.discard`; `HostMachineControl.setBalloon(bytes:)` and
            `memory` are the control surface, and the device gives a
            stopped-state record. A Linux guest reports freed memory, inflates,
            is snapshotted and restored with the balloon up, deflates and reuses
            the memory (`tests/TVMMTests/LinuxMemory.swift`). **Standing:**
            `tvmm run` has no command that changes the balloon of a running
            machine; the Tessera guest has no balloon driver; guest RAM is still
            one memory object of the hosting kernel, not a Tarwin memory object.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "27730-27741")

        DocMarkdown(#"""
        **§24.3 virtio-vsock, closed for stream sockets on the KVM-hosted
            machine** (VM-054): `TvmmVsockSwitch` (`TVMM/VsockSwitch.swift`) is
            the host side the device model left open, and a machine configured
            with sockets has the device (`HostMachine.swift`, slot 28) joined to
            Unix sockets of one directory (`TVMMLinux/SocketPorts.swift`,
            `tvmm run --sockets`). A Linux guest connects to a host port, is
            refused where nothing listens, serves a host program, and is told
            its connections are gone in a machine restored from a snapshot
            (`tests/TVMMTests/LinuxSockets.swift`). "Seqpacket" (VM-056): the switch
            keeps connections of messages, joined to Unix seqpacket sockets at
            the same ports and to `<dir>/guest-messages`; a Linux guest
            exchanges short and long messages both ways
            (`linuxGuestAndHostExchangeMessagesThroughSockets`). **Standing:**
            the Tessera guest has no socket driver; the §24.5 Android
            agent that would use the channel does not exist.
            Read against its sources at 7531; it stands (slot 28 is
            `HostMachine.socketSlot`, `:213`; the transport reset of a restored
            machine is `:539`). The row VM-054 of `decisions.md` says section
            24.3 lists virtio-vsock with the words "Stream and seqpacket"; the
            specification's row is "virtio-console, virtio-rng, virtio-vsock"
            with an empty note and no file of the roadmap folder has those
            words, so the socket types are the decision's choice, not a
            requirement it quotes. Its tests were not run here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "27742-27764")

        DocMarkdown(#"""
        **§24.2 Memory, RAM past the device window on the KVM-hosted
            machine** (VM-055): a machine with more RAM than fits below
            0xE000_0000 has the rest at 4 GiB (`HostMachine.ramAperture`,
            `TVMMLinux/HostMachine.swift`). `GuestAperture` (`TVMM/Virtqueue.swift`)
            carries the window as a gap that `containsSpan` and
            `machineAperturesOverlap` honour, so no device model takes a buffer
            in or across it; the Linux memory map, the Tarwin boot memory map
            and the device tree's `memory` node name both parts. A Linux guest
            with 5 GiB finds all of it, fills buffers above 4 GiB from its disk,
            and a machine restored from an incremental snapshot still holds them
            (`tests/TVMMTests/LinuxMemory.swift`, `RamGap.swift`). A Tessera guest's direct
            boot places the kernel, boot set and handoff below the window and
            hands the kernel a map with the RAM above it
            (`tests/TVMMTests/TarwinGuest.swift`). **Standing:** no Tessera
            kernel has yet used memory above 4 GiB under tvmm (it stops before
            its `memory` stage); the VMX monitor gate has not been run with a
            machine this large.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "27765-27781")

        DocMarkdown(#"""
        **Gap, §24.2 Firmware.** "a virtual TPM": `VirtualTPM` is named only
            by `VirtualTPMFIFO.swift`, which nothing constructs, and neither
            `X64Acpi.swift` nor `MachineFirmware.swift` describes a TPM to the
            guest; so no guest, Tessera or other, has one. "other guests boot
            UEFI firmware built through KLF, with Secure Boot": `Run.swift:12`
            refuses a run without `--kernel` ("Firmware boot off the first
            volume needs the UEFI firmware build"); Linux is entered by its boot
            protocol (`LinuxBoot.swift`), which is not firmware. For a Tessera
            guest see open question 23: `TarwinGuest.run` enters the kernel with
            a boot set it has not verified and measures nothing.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "27782-27791")

        DocMarkdown(#"""
        **Gap, §24.2, aarch64 and rv64.** `HostMachine.run` creates an x64
            machine (`:127`, `architecture: .x64`). `ArmMachineFirmware`
            (`MachineFirmware.swift`, the device tree of an Arm machine) is
            constructed by nothing, and `ArmPsciMachine` only inside
            `MachineRuntime.swift`, which the one composer reaches for x64. No
            source describes an rv64 machine. So tvmm has no machine for two of
            the three architectures of §5.1.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "27792-27798")

        DocMarkdown(#"""
        **Gaps, §24.4.** "restore" and "Snapshots": as recorded at 2648,
            `TvmmSnapshotStore` and `LinuxSnapshotDirectory` are constructed by
            nothing outside their files and tests, and `RunSpec`
            (`TVMMHost/RunSpec.swift:12` to `:16`) has `run` as its only command.
            "live migration between hosts": the stream, its authentication and
            the receivers (`MigrationWire.swift`, `MigrationStateWire.swift`,
            `MigrationAuthentication.swift`, `MigrationTransport.swift`) are
            functions over bytes; no source opens a connection, sends a running
            machine's memory or reads the dirty log of §23.3 for it (the only
            reader of `MigrationDirtyRunIterator` is the snapshot store), and
            `Checkpoint` is named only by those files and `Snapshot.swift`.
            "device and CPU hot-plug": `CpuHotplugController` is held by
            `TvmmMachineRuntime`, but `MachineHotplugQueue`
            (`HotplugQueue.swift`) is constructed by nothing and no command or
            control channel of the executable asks for a CPU or a device, so
            nothing is ever plugged; there is no device hot-plug source besides
            that queue. "per-VM resource limits through its job": stands as read
            at 2456.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "27799-27816")

        DocMarkdown(#"""
        **Gap, §24.5.** `AgentChannel`, `AndroidBridge`
            (`Android.swift`, `AgentChannel.swift`) and the guest side
            `GuestWindows` (`AndroidAgent/GuestWindows.swift`) are constructed
            by nothing outside the tests. `tvmm/ANDROID.md` states the rest:
            "AOSP integration, compositor and Binder hooks, authenticated
            transport, scoped host services, a bootable Android image and a
            physical run are still required." No `tvmm` configuration is an
            Android guest.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "27817-27824")

        DocMarkdown(#"""
        §24.1 "over the hypervisor API": `VmxMonitorGate`
            (`TVMMLinux/VmxMonitorGate.swift`) answers the §23.3 call gate with
            Tarwin's own `VMXGuestCpu` running as the kernel of a nested
            QEMU/KVM machine (`tarwin-hv/tests/VMXMachine`), calls travelling as
            the train's words through a mailbox. It is constructed only by
            `tests/TVMMTests/VmxMonitorGate.swift`: the nearest evidence that
            tvmm's machine runs over Tarwin's hypervisor code, in a test
            composition and on x64 only. Not run here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "27825-27832")

        DocMarkdown(#"""
        Not rerun in this round: the Tessera guest test
            (`tests/TVMMTests/TarwinGuest.swift`, which needs a composed x64
            kernel in `TVMM_TARWIN_KERNEL`). Its halt at the first check of
            `bootstrapAtVirtualBase` stands as last observed; since 2983 a
            kernel that passes that check and faults later would panic and
            reset instead (§30).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "27833-27838")

        DocMarkdown(#"""
        Cause of that halt, read at 8030 (not rerun: `build-kernel.sh x64`
            produced no image at 8030, see TARWIN-CHANGES "Fix, tarwin-hv kernel
            profile"): the x64 kernel leaves the `virtual` stage only when
            `archInstallTraps` succeeds
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchX64.swift:138`),
            and that needs the §5.1 speculation admission
            (`tarwin-arch-x64/Sources/TarwinArchX64/Speculation.swift:316`),
            which refuses an Intel processor that does not report `RDCL_NO` in
            `ARCH_CAPABILITIES`. The KVM guest sees the host's processor, and
            the host these tests run on (family 6 model 94, no
            `arch_capabilities`, Meltdown mitigated by page-table isolation) is
            such a processor. The kernel is doing what §5.1 says; a Tessera
            guest past `virtual` needs a host processor the kernel admits, not a
            change in tvmm.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "27839-27852")

        DocMarkdown(#"""
        Folded at 6511 (FZ-025, the change of 6381; read, not run), §24.2
          Network ("NAT through the host's stack"). The fuzz target `tvmm-nat`
          (section 34) lists two open findings against `TvmmNat`
          (`conformance/fuzz/README.md:79`, `:80`), both read here in the
          source and still there:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "27853-27857")

        DocMarkdown(#"""
        `frame-longer-than-asked`: `segment(of:maximumBytes:)`
            (`tvmm/Sources/TVMM/NatStream.swift:406`) returns a connection's
            answer and bare acknowledgments whatever the buffer, and a buffer
            of 54 bytes or fewer makes `receiveFrame`'s loop over ready streams
            (`tvmm/Sources/TVMM/Nat.swift:266`–`:278`) take the same stream
            again without end. `VirtioNet` always passes the link's frame
            limit, so no guest reaches it today; any other caller of the
            public interface does.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "27858-27865")

        DocMarkdown(#"""
        `frame-from-guest-address`: `refuse` (`NatStream.swift:131`)
            answers a segment the guest addressed to its own address through
            the router with a reset carrying the guest's address as source.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "27866-27868")

        DocMarkdown(#"""
        Neither changes the status of the section.
        Both are fixed with VM-057 (`natNeverGivesAFrameLongerThanTheReaderAsked`,
        `natAnswersNothingInTheGuestsOwnName` in `tests/TVMMTests/Nat.swift`);
        the fuzz target's known-issue list
        (`conformance/fuzz/tests/TvmmFuzzTests/TvmmNatFuzzTests.swift:7`) and
        the README's rows still name them and are that target's to clear.
        Run with VM-057 on this host: `linuxGuestReachesTheHostThroughTheNat`
        (two processors, eight megabytes each way with the offloads taken) and
        `linuxGuestKeepsItsNetworkDeviceAcrossASnapshot` pass.
        `linuxGuestUsesAQueuePairForEachProcessor` did not finish: the guest
        printed nothing in 100 seconds with every vCPU idle in the host, and
        did the same with the sources of main at 8030 and with three
        processors, so the stall is not VM-057's; its cause is not found, and
        multi-queue with the receive offloads is therefore not shown on a
        Linux guest.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "27869-27883")

        DocMarkdown(#"""
        Folded at 7266 (FZ-026, the change of 7133; read, not run), §24.4
          ("live migration between hosts"). The fuzz target `tvmm-migration`
          (section 34) is the hostile peer of tvmm's migration streams: memory
          frames, stopped-state frames and authenticated envelopes
          (`tvmm/Sources/TVMM/MigrationWire.swift`, `MigrationStateWire.swift`,
          `MigrationAuthentication.swift`, `MigrationTransport.swift`), judged
          by a reader and writer written from VM-024 and by the harness's own
          SHA-256 and HMAC, never by tvmm's encoder. It lists no open finding
          (`conformance/fuzz/README.md`, "Open findings"), which is evidence,
          on a host, that a refused frame moves nothing in the receivers.
          **Gap that stands** (§24.4 entry "Gaps, §24.4" above): the receivers
          and the emitters still have no caller outside their tests and this
          harness; no monitor starts or accepts a migration. The two `tvmm-nat`
          findings of the entry above are still listed (`README.md:79`, `:80`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "27885-27898")

        DocMarkdown(#"""
        Re-read at 7358, clause by clause, caller by caller (last at 3028;
          the newest decision of `tvmm` is still VM-053). The names of the
          entry above were searched again in the sources, not the tests, of
          `tessera-packages/tarwin` and `tessera/build`. Three statements
          above are out of date; the rest stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "27900-27904")

        DocMarkdown(#"""
        **§24.4 "Snapshots" and "restore"**: the sentence of the 3028
            re-read, "`TvmmSnapshotStore` and `LinuxSnapshotDirectory` are
            constructed by nothing outside their files and tests", no longer
            holds, as the VM-046 lines above it say. `tvmm run --snapshots
            <dir>` builds a `LinuxSnapshotDirectory` and a `HostMachineControl`
            (`TVMMLinux/Run.swift:39` to `:48`, `SnapshotService` `:84`), each
            `SIGUSR2` sent to the process takes a snapshot of the running
            machine, incremental where the host file system clones a file and
            full where it does not (`:118` to `:139`), and `--restore <id>`
            starts from one (`HostMachineRestore`;
            `TVMMLinux/HostMachine.swift:410` constructs the store to restore,
            `:565` to capture, `:520` a `Checkpoint`). What stands: `run` is
            the only command (`TVMMHost/RunSpec.swift:13` to `:17`), the
            request is a signal and not a control channel, the volume is a
            host directory and not TRFS, and only the KVM-hosted x64 machine
            with console, block, balloon, entropy and network devices can be
            snapshotted.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "27905-27921")

        DocMarkdown(#"""
        **§24.3 Display**: `MetalPresentation.swift` is no longer named by
            a check tool; `Package.swift` has no `metal-present-check` target
            and only `tests/TVMMTests/MetalPresentationTests.swift` constructs
            a `MetalPresentation`. The row still has no caller.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "27922-27925")

        DocMarkdown(#"""
        **§24.2 Firmware**: the refusal of a run without `--kernel` is now
            at `Run.swift:12` to `:15` and reads "the KVM backend boots a
            kernel image directly: --kernel is required"; the comment beside
            it still says firmware boot "needs the UEFI firmware build". No
            UEFI firmware, Secure Boot or virtual TPM reaches a guest:
            `VirtualTPM` is named only by `VirtualTPM.swift` and
            `VirtualTPMFIFO.swift`, and `VirtualTPMFIFO` by its own file.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "27926-27932")

        DocMarkdown(#"""
        §24.2 "Tessera guests boot directly with the Tarwin boot
            protocol": the executable reaches it, `tvmm run --kernel <tarwin
            kernel> --boot-set <set>` (`RunSpec.swift:84` to `:86`,
            `Run.swift:50` to `:62`, `TarwinGuest.run`). The boot set is
            copied into guest memory whole (`TVMMTarwin/TarwinKernel.swift:112`
            to `:150`); no source of `TVMMLinux/TarwinGuest.swift` or
            `TarwinKernel.swift` verifies a signature or measures anything, so
            open question 23 stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "27933-27940")

        DocMarkdown(#"""
        §24.2 Bus ("One PCIe host bridge with MSI and MSI-X; all devices
            are virtio 1.3 over PCI"), read for the first time by clause: a
            function carries a 64-bit single-message MSI capability and MSI-X
            (`TVMM/PCIFunction.swift:132`, `MSIX.swift`), the machine has "no
            legacy platform devices, no interrupt lines"
            (`HostMachine.swift:14` to `:18`), and a driver that does not
            accept `VERSION_1` is refused (`PCICommon.swift:44`, `:45`), so no
            legacy virtio device exists. Present for the KVM-hosted machine.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "27941-27948")

        DocMarkdown(#"""
        The machine of `HostMachine.run` (`HostMachine.swift:219`) is as
            listed, with the balloon in slot 29 (`:210` to `:212`), at most 27
            disks (`:231`), and x64 only (`:255`, `:266`). The constructors
            outside a model's own file are still `HostMachine.swift` and
            `Hosts.swift` for `VirtioConsole`, `VirtioBlock`, `VirtioBalloon`,
            `VirtioRNG` and `VirtioNet` (with `NatLink.swift`); `VirtioVsock`,
            `VirtioInput`, `VirtioSound`, `VirtioFS`, `VirtioIOMMU`,
            `VirtioGPU`, `VirtioPmem` and `VirtioRTC` have none. So four of the
            eleven rows of §24.3's table name a device in a machine that runs
            (virtio-blk, virtio-net, virtio-balloon, and virtio-console and
            virtio-rng of the row they share with virtio-vsock), all on
            another kernel's hypervisor. `ArmMachineFirmware`, `MachineHotplugQueue`,
            `AgentChannel`, `AndroidBridge`, `GuestWindows` and
            `VmxMonitorGate` are still constructed by no source outside their
            files and the tests; no source of `tvmm` names a job, `tvgpu` or
            Venus. `ANDROID.md:9` still lists what §24.5 lacks.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "27949-27964")

        DocMarkdown(#"""
        Not run here: every test of `tvmm` (they need Linux guest images
            or a composed kernel). The section stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "27965-27966")

        DocMarkdown(#"""
        Folded at 7724 (FZ-027, the change of 7582; read, not run), §24.3
          ("virtio-fs" among the devices the monitor provides): the fuzz
          target `tvmm-fs` (`conformance/fuzz/Sources/TvmmFuzz/FsGuestFuzz.swift`,
          with a host model and a reference of its own) drives `VirtioFS`
          from a hostile guest. It lists two open findings
          (`conformance/fuzz/README.md:82`, `:83`), both one defect of the
          device: it advertises more than its transport accepts.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "27968-27974")

        DocMarkdown(#"""
        **Gap, `advertised-write-size-refused`:** INIT answers
            `max_write` of 1 MiB (`VirtioFS.maximumWrite = DeviceIoLimit.bytes`,
            `tvmm/Sources/TVMM/FileSystem.swift:230`; `DeviceIO.swift:4`), and
            `transfer` refuses a chain whose device-readable part is over
            1 MiB (`FileSystem.swift`, `transfer`). A WRITE of `max_write` bytes is 80
            bytes of headers more, so the request the device said it takes
            returns `.invalid` and breaks the request queue.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "27975-27981")

        DocMarkdown(#"""
        **Gap, `advertised-read-size-refused`:** INIT advertises
            `max_pages` of 256 (`:399`); a READ answered into 256 pages needs
            16 bytes of `fuse_out_header` more than the transport accepts
            (the guard on the device-writable part, `:423`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "27982-27985")

        DocMarkdown(#"""
        A Linux guest writes and reads in units of `max_write` and
            `max_pages` when it can, so a large sequential write or read of a
            shared directory can hit either. The harness's tests subtract
            both names from what they fail on
            (`conformance/fuzz/tests/TvmmFuzzTests/TvmmFsFuzzTests.swift:7`).
            The section stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "27986-27991")

        DocMarkdown(#"""
        At 9111 (VM-058), §24.3 "virtio-fs | Host folders the user granted
          through the picker, with DAX windows", narrowed: the KVM-hosted
          machine has a virtio-fs device for each folder of its configuration
          (`tvmm/Sources/TVMMLinux/HostMachine.swift`, `folders`; `tvmm run
          --share <tag>=<dir>` and `--share-ro`, `TVMMHost/RunSpec.swift`),
          served by tvmm's own folder service
          (`tvmm/Sources/TVMM/FolderService.swift`) over the host directory
          (`TVMMLinux/FolderGrant.swift`). A Linux guest mounts a folder it may
          change and one it may only read, reads three megabytes and 1500
          directory entries, writes, renames, links, truncates and removes, is
          refused every change of the read-only one, and is led nowhere on the
          host by links out of the folder (`linuxGuestMountsHostFolders`,
          `tests/TVMMTests/LinuxFolders.swift`; run here on KVM with the
          6.8 kernel's `virtiofs.ko`). The service's rules are in
          `tests/TVMMTests/FolderService.swift` (with its scale benchmark) and
          the host volume's in `LinuxFolders.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "27993-28008")

        DocMarkdown(#"""
        The two gaps of the entry of 7724 just above are closed in the
            device: INIT advertises 120 pages and as many bytes, and the largest
            WRITE and READ so advertised are taken
            (`virtioFsTakesTheLargestRequestsItAdvertises`,
            `tests/TVMMTests/FileSystem.swift`). The fuzz harness still lists
            both as known findings (`conformance/fuzz/README.md:82`, `:83`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "28009-28014")

        DocMarkdown(#"""
        Found by the guest test: the transport refused an INIT whose
            payload is not 16 bytes, and every Linux driver since FUSE 7.36
            sends 64, so no current Linux guest could have mounted the device.
            It now reads the first sixteen. The fuzz reference still holds the
            old rule (`conformance/fuzz/Sources/TvmmFuzz/FsReference.swift:169`,
            `init-shape`) and will report the device's acceptance as a
            difference until it follows.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "28015-28021")

        DocMarkdown(#"""
        **Gap, DAX windows:** the device model has the window
            (`VirtioFS(daxWindowSize:)`), the machine constructs the device
            without one: nothing maps a file's pages into the guest.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "28022-28024")

        DocMarkdown(#"""
        **Gap, snapshots:** a machine with a folder is not snapshotted (the
            device has no stopped state; `tvmm run` refuses the two together).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "28025-28026")

        DocMarkdown(#"""
        **Gap, "the picker":** the folder comes from `tvmm run`'s argument;
            no picker grant (§31) reaches tvmm. The hosted macOS backend passes
            the same folders to Virtualization.framework
            (`tvmm/Sources/tvmm-cli/VZRunner.swift`; not built here).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "28027-28030")

        DocMarkdown(#"""
        The section stays Partial.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "28031-28031")

        DocMarkdown(#"""
        At 10340 (VM-062), §24.3 "virtio-input | Keyboard, pointer, absolute
          tablet, multi-touch, from MosaicDisplay input routed to the VM's
          surfaces": the entries above that list `VirtioInput` among the
          devices no running machine constructs are closed for the KVM-hosted
          machine. `HostMachine.run` gives a machine whose configuration has
          `input` one virtio-input device per `TvmmInputKind`
          (`tvmm/Sources/TVMM/InputDevices.swift`) in the slots after its
          folders, each with an `InputPort`, and an `InputRouter` that listens
          on the configuration's socket (`tvmm/Sources/TVMMLinux/InputPorts.swift`;
          `tvmm run --input`, `--input-devices`). `InputBackend` has a stopped
          state (`tvmm/Sources/TVMM/Input.swift`), so the devices are in
          snapshots. Run on KVM with a 6.8 Linux guest
          (`tests/TVMMTests/LinuxInput.swift`,
          `linuxGuestTakesItsRoutersInputOnTheMachinesInputDevices`):
          `virtio_input` binds the four devices and evdev reports each as what
          it is (event types, the direct property, coordinate span, ten
          slots); key, button, relative, wheel, absolute and multi-touch
          updates sent by a test router arrive at a guest program on the right
          device in order, including runs longer than the driver's 64 buffers;
          the Caps Lock light the guest sets reaches the router; a second
          router and a router that sends a key to the pointer are disconnected
          and the guest sees nothing; the machine restored from a snapshot
          tells its router the light is on and delivers input to the program
          that was reading before. Unit tests and the benchmark are
          `tests/TVMMTests/InputDevices.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "28033-28057")

        DocMarkdown(#"""
        **Not verified:** MosaicDisplay as the router. No display server
            connects here; the test plays the router. The machine has no
            display device (virtio-gpu has no running-machine constructor), so
            "the VM's surfaces" do not exist yet on this machine and the
            mapping from a surface's coordinates onto 0 to 32767 is the
            router's to do.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "28058-28063")

        DocMarkdown(#"""
        **Not verified:** a Tessera guest. Nothing in the kernel image
            available here drives virtio-input.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "28064-28065")

        DocMarkdown(#"""
        **Limit:** the socket is the Linux-hosted form; on Tarwin
            (`TVMMTarwin`) the same messages would arrive on a channel, and
            nothing there constructs the devices.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "28066-28068")

        DocMarkdown(#"""
        **Limit:** an update the reader thread holds while its device is
            full, and updates still in the socket, are not part of a snapshot.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "28069-28070")

        DocMarkdown(#"""
        **Gap that stands:** `VirtioSound`, `VirtioIOMMU`, `VirtioGPU`,
            `VirtioPmem` and `VirtioRTC` still have no constructor in a machine
            that runs.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "28071-28073")

        DocMarkdown(#"""
        At 10051 (VM-061), §24.2 "Firmware | Tessera guests boot directly
          with the Tarwin boot protocol (section 6.6) and a virtual TPM": the
          "Gap, §24.2 Firmware" entries below that say nothing constructs
          `VirtualTPM` are closed for the TPM itself on the KVM-hosted machine.
          Every machine `HostMachine.run` builds has a TPM 2.0
          (`tvmm/Sources/TVMM/TpmWindow.swift`), reached through the runtime's
          MMIO dispatch (`MachineRuntime.swift`, `serviceMmio`) at
          0xFED4_0000 and named by `TvmmX64Acpi.compose(tpm:)`
          (`X64Acpi.swift`: `TPM2` table, `MSFT0101` device). tvmm measures a
          direct boot before the first vCPU runs (§6.4 rule 1):
          `TvmmTarwinBootMeasurements.of(bootSet:)`
          (`tvmm/Sources/TVMMTarwin/BootMeasurements.swift`) for a Tessera
          guest, the kernel, initial RAM disk and command line for a Linux
          guest (`TVMMLinux/LinuxGuest.swift`). The TPM's stopped state is in
          every snapshot (`VirtualTPM.encodeState`,
          `VirtualTPMFIFO.encodeState`). Run on KVM with a 6.8 Linux guest
          (`tests/TVMMTests/LinuxTpm.swift`,
          `linuxGuestFindsItsBootMeasuredInTheMachinesTpm`): `tpm_tis` binds,
          `/sys/class/tpm/tpm0/pcr-sha256/{8,9}` hold the expected values, the
          guest's own PCR_Extend through `/dev/tpm0` and reads of
          `tpm-rng-0` work, and the machine restored from a snapshot has the
          same PCRs. Unit tests and the benchmark are
          `tests/TVMMTests/TpmWindow.swift`; the runtime and ACPI tests are in
          `MachineRuntime.swift` and `X64Platform.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "28075-28098")

        DocMarkdown(#"""
        **Fixed on the way:** `VirtualTPMFIFO` kept a fully read response
            until the locality was released, so a driver that holds the
            locality over several commands (Linux) had its next command's
            bytes dropped and timed out; the interface-capability register
            read as all ones.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "28099-28103")

        DocMarkdown(#"""
        **Limit:** no TCG event log is published (§6.4 rule 3 asks for one
            for attestation); the model has no endorsement or attestation key,
            so quotes (§6.4 rule 3) cannot be produced by a guest; TPM state
            outlives a machine only in a snapshot.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "28104-28107")

        DocMarkdown(#"""
        **Not verified:** a Tessera guest reading the PCRs. The kernel
            image available here was booted with the TPM present
            (`tarwinGuest*` tests) but nothing in it reads the TPM.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "28108-28110")

        DocMarkdown(#"""
        **Gap that stands:** "other guests boot UEFI firmware built through
            KLF, with Secure Boot": there is no UEFI firmware; Linux guests are
            booted directly. The section stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "28111-28113")

        DocMarkdown(#"""
        At 9552 (VM-060), §24.3 "virtio-fs | Host folders the user granted
          through the picker, with DAX windows": the "Gap, DAX windows" of the
          entry just above is closed on the KVM-hosted machine. Each folder's
          device has a window (256 MiB unless configured,
          `HostMachineFolder.windowBytes`, `tvmm run --share-window-mib`) as
          shared-memory region 0 in a 64-bit prefetchable BAR of its own
          (`tvmm/Sources/TVMM/PCIFunction.swift`), which the bridge forwards
          in a 64-bit window the ACPI tables name
          (`tvmm/Sources/TVMM/PCIBridge.swift`, `X64Acpi.swift`). A host
          memory object is mapped where the guest places the BAR, and
          FUSE_SETUPMAPPING and FUSE_REMOVEMAPPING make tvmm show the files'
          pages in it, range by changed range
          (`tvmm/Sources/TVMMLinux/FolderGrant.swift`, `KvmGate.swift`,
          `DaxWindow.changes` in `tvmm/Sources/TVMM/Dax.swift`).
          Run here on KVM with the 6.8 kernel: a Linux guest mounts a writable
          and a read-only folder with `-o dax`, reads 3 MB files, writes in
          place across a range boundary, appends, reads six further files
          through an 8 MiB window (so ranges are reclaimed and reused), writes
          through `mmap`, truncates, and is refused a write to the read-only
          folder; the host files hold what it wrote
          (`linuxGuestReadsAndWritesFolderFilesThroughDaxWindows`,
          `tests/TVMMTests/LinuxFolders.swift`). Unit tests:
          `tests/TVMMTests/DaxWindows.swift` (the BAR, its placement, the
          changes between extent sets and their benchmark),
          `kvmMemoryObjectShowsFileRanges` (`KvmGate.swift`),
          `x64AcpiBridgeNamesItsSixtyFourBitWindow` (`X64Platform.swift`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "28115-28140")

        DocMarkdown(#"""
        **Limit:** a guest that touches a mapped page beyond the host
            file's end (the file was shortened on the host, or the guest reads
            a mapping past the end outside its own file system's checks) is
            not served: its run ends with a host error. It harms only itself.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "79")
            .docAttribute("audit-node-source-lines", "28141-28144")

        DocMarkdown(#"""
        **Limit:** the VMX monitor gate cannot show files; a machine on it
            has folders without windows. The arm64 device tree
            (`PCIFirmware.swift`) names no 64-bit range; no arm64 machine
            composes folders.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "80")
            .docAttribute("audit-node-source-lines", "28145-28148")

        DocMarkdown(#"""
        **Not verified:** a Tessera guest with a folder is handed the
            64-bit range in `_CRS`; no Tessera guest test mounts a folder.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "81")
            .docAttribute("audit-node-source-lines", "28149-28150")

        DocMarkdown(#"""
        For the fuzz harness: its `tvmm-fs` target constructs the BAR-0
            form, which is unchanged.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "82")
            .docAttribute("audit-node-source-lines", "28151-28152")

        DocMarkdown(#"""
        The snapshot and picker gaps above stand; the section stays Partial.
        """#)
            .docAttribute("audit-continuation-level", "0")
            .docAttribute("audit-node-index", "83")
            .docAttribute("audit-node-source-lines", "28153-28153")

        DocMarkdown(#"""
        At 7912. The entry VM-055 wrote in "§24.2 Memory" above (the change
          of 7857) was read against its sources and stands:
          `HostMachine.ramAperture` is
          `tvmm/Sources/TVMMLinux/HostMachine.swift:217`, and the tests it
          names are `tests/TVMMTests/LinuxMemory.swift` and `RamGap.swift`
          (not run here). The specification gives guest RAM no guest-physical
          layout, so the gap at 0xE000_0000 is the decision's choice. Folded
          (the change of 7840; read, tests not run): `VsockSwitch`
          (`tvmm/Sources/TVMM/VsockSwitch.swift`) no longer loses the bytes a
          guest has not yet read when the host closes its end of a
          virtio-vsock stream (§24.3, the row "virtio-console, virtio-rng,
          virtio-vsock"); it has no decision row and changes no status.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "84")
            .docAttribute("audit-node-source-lines", "28155-28166")

        DocMarkdown(#"""
        Folded at 9032 (FZ-028, the change of 8758; read), §24.3 (virtio
          socket) with §34.1 (fuzzing of what a hostile guest reaches). The
          fuzzing package has a `tvmm-vsock` target
          (`conformance/fuzz/Sources/TvmmFuzz/VsockGuestFuzz.swift`,
          registered in `Sources/FuzzTargets/Targets.swift`) that drives
          `TvmmVsockSwitch` from both sides: a hostile guest and host streams
          the script makes refuse, stall, end and fail, with every byte and
          reset checked as owed or, where the order is one the guest cannot
          observe, as allowed. Read, not run here. The entry the change of
          9013 wrote in this section (VM-057, receive offloads) was found in
          place and read against `tvmm/Sources/TVMM/NetworkReceive.swift:58`
          and `Nat.swift:262`; it stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "85")
            .docAttribute("audit-node-source-lines", "28168-28179")

        DocMarkdown(#"""
        Folded at 9247 (the change of 9111; read, not run). Tests only: the
          Linux guest's test `init` runs its socket section only when the
          kernel command line asks (`tvmm/tests/linux-guest/init:158`), a
          guard whose loss had stalled the queue-pair test, and
          `make-initrd.sh:22` refuses an `init` that does not parse. No rule
          of §24 changes; the guest tests were not run here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "86")
            .docAttribute("audit-node-source-lines", "28180-28185")

        DocMarkdown(#"""
        Read at 9418: the entry above headed "At 9111 (VM-058)" (written by
          the change of 9355) was compared with its sources and stands
          (`FolderService.swift`, `FolderGrant.swift`, `--share` and
          `--share-ro` in `TVMMHost/RunSpec.swift`, `linuxGuestMountsHostFolders`
          and `virtioFsTakesTheLargestRequestsItAdvertises` exist; the machine
          still constructs the device without a DAX window). Its heading gives
          9111, the sequence it was authored on; the change landed as 9355.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "87")
            .docAttribute("audit-node-source-lines", "28186-28192")

        DocMarkdown(#"""
        Folded at 9418 (FZ-029, the change of 9320; read, not run), §24.3
          (the IOMMU a passed-through device sits behind) with §25.2. A fuzz
          target, `tvmm-iommu` (`conformance/fuzz/Sources/TvmmFuzz/IommuGuestFuzz.swift`,
          `IommuHostModel.swift`, `IommuReference.swift`), plays a hostile
          guest of `VirtioIOMMU` and is itself the host IOMMU, which judges
          every installed snapshot against the machine's composition; a
          reference written from Virtio 1.3 section 5.13 says what each
          request is owed.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "88")
            .docAttribute("audit-node-source-lines", "28193-28200")

        DocMarkdown(#"""
        **Finding the target lists as known** (`conformance/fuzz/README.md:87`,
            `dma-before-driver-ok`, with two replay inputs):
            `IommuBackend.drainEvents` (`tvmm/Sources/TVMM/Iommu.swift:758`)
            checks bus mastering and the event queue and not
            `transport.ready()`, so a host fault that arrives before the
            driver wrote DRIVER_OK, or after it set FAILED, is written into
            the driver's buffer, which Virtio 1.3 section 3.1.1 forbids. Read
            here: the function has no such check at 9418, where the request
            path has (`:533`). It is `tvmm`'s owner's to fix.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "89")
            .docAttribute("audit-node-source-lines", "28201-28209")

        DocMarkdown(#"""
        Folded at 9598 (VM-059, the change of 9537; read, three `tvmm`
          tests and the `tvmm` fuzz tests run), §24.3. **The finding of 9418 above is closed:**
          `IommuBackend.drainEvents` now returns before it takes a buffer
          unless `function.common.transport.ready()`
          (`tvmm/Sources/TVMM/Iommu.swift:771`), so a host fault that arrives
          before DRIVER_OK or after FAILED stays in the bounded queue
          (`virtioIommuKeepsAHostFaultUntilTheDriverIsReady`,
          `tvmm/tests/TVMMTests/IommuPCI.swift:828`). The socket switch is
          told what the guest accepted: `VsockHost.guestAccepted(seqpacket:)`
          (`VsockPCI.swift:233`) sets `guestTakesMessages`
          (`VsockSwitch.swift:102`), and a host connection of messages to a
          guest that did not accept the feature is refused (`:401`), which is
          the fuzz finding `unnegotiated-kind-sent`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "90")
            .docAttribute("audit-node-source-lines", "28210-28222")

        DocMarkdown(#"""
        **Finding, the fuzz harness's owner's to fix:** the `tvmm-iommu`
            and `tvmm-vsock` tests still list the two as known, and the
            socket-switch model does not tell the switch what the guest
            accepted, so `TvmmFuzzTests` fails on main at 9598; section 34
            has the entry of this sequence, with what else that run showed
            of the NAT and the file-system device.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "91")
            .docAttribute("audit-node-source-lines", "28223-28228")

        DocMarkdown(#"""
        Folded at 11219 (the change of 11187; read; `TvmmTpmFuzzTests` run
          in this round after VM-061: 3 passed, one known issue; the engine
          recorded the five failures below and neither FIFO failure), §24.2
          and §24.3 with §25.2. The harnesses for the
          file-system, NAT, socket, IOMMU and VMX guests now follow the
          corrections of VM-057 to VM-059 and the tarwin-hv fixes, and the
          fuzzer gains `tvmm-tpm`
          (`conformance/fuzz/Sources/TvmmFuzz/TpmGuestFuzz.swift`, registered
          in `Sources/FuzzTargets/Targets.swift:32`). It plays a hostile guest
          of `VirtualTPM` and of the locality-zero TIS FIFO, with the host's
          entropy service made sound, absent, short or long; a model written
          from the TPM 2.0 Library specification judges each command and the
          whole guest-visible state after it, and a FIFO model judges the
          register sequence. The target's own table of open findings is part of
          the audit finding: at 11219 `conformance/fuzz/README.md:80` to `:86`
          listed seven. The rerun at 11264, after VM-061, records five:
          Startup accepted after Shutdown without a machine reset
          (`startup-without-reset`), PCR reads and random responses larger
          than their TPM types, reads of unwritten indexes, and NV reads
          beyond the advertised buffer size. Those five are defects of the
          virtual TPM a guest can reach, not deviations in the model; nothing
          in §24 makes a nonstandard virtual TPM permissible. They are the
          device owner's to fix. `fifo-command-bytes-lost` and
          `fifo-aborted-bytes-kept` were not recorded by the same run, so
          those two rows of the README are stale where they still call the
          defects open. At 11187 no machine
          composition gap closed. The change of 11244 (VM-060 and VM-061) then
          put a virtual TPM in every KVM-hosted machine and DAX windows in its
          folder devices; the entries it wrote above were read and stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "92")
            .docAttribute("audit-node-source-lines", "28230-28258")

        DocMarkdown(#"""
        At 11422 (VM-064), §24.2's virtual TPM command core closes the
          five device defects the `tvmm-tpm` entry above records. TPM2_Shutdown
          now saves or discards state and nothing more: it is not `_TPM_Init`,
          so a guest's later TPM2_Startup CLEAR or STATE fails with
          `TPM_RC_INITIALIZE` and cannot reset the PCRs to attest a boot that
          did not happen (`tpmShutdownDoesNotLetTheGuestStartAgain`). PCR_Read
          returns the first eight selected PCRs at most and makes
          `pcrSelectionOut` exactly those PCRs (`tpmPcrReadReturnsOnlyTheDigestsItsListCanHold`),
          GetRandom is bounded by the TPM's stated 32-byte maximum digest
          (`tpmRandomIsBoundedByTheTpmDigestSize`), and NV_Read refuses an
          unwritten index and a size beyond the stated 1024-byte NV buffer
          (`tpmNvReadHonoursWrittenStateAndTheStatedBufferLimit`; all in
          `tvmm/tests/TVMMTests/VirtualTPM.swift`). The unit suite filtered to
          `tpm` passes 14/14. `TvmmTpmFuzzTests` run against the fix records
          none of the seven listed failures: its two seed tests pass, and the
          hostile-guest test's one issue is the harness's own expected-failure
          wrapper reporting that the known issues were not recorded. The
          conformance harness's known-issue list is its owner's to narrow; the
          FIFO rows already stale at 11264 remain unrelated to this change. The
          section stays Partial for the machine composition gaps above.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "93")
            .docAttribute("audit-node-source-lines", "28260-28279")

        DocMarkdown(#"""
        Folded at 12129 (VM-067, the change of 12031; read, tests not run),
          §24.4 snapshots with §24.3's virtio-sound row. tvmm's sound device
          now has a stopped-state record only while every PCM stream is still
          in its initial idle state; the record is the four virtqueue positions
          and bus-master state (`tvmm/Sources/TVMM/SoundPCI.swift:406` to
          `:419`). Once a stream-control transition has committed, snapshotting
          is refused because the host audio service owns state for which no
          snapshot protocol exists. Restore likewise accepts only an idle-stream
          record and repins queue positions before reapplying bus mastering
          (`:421` to `:437`). **Gap, unchanged in substance:** §24.4 says
          snapshots of complete machine state, so a configured or running sound
          device remains unsnapshottable; the conservative refusal is recorded,
          not conformance for audio workloads.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "94")
            .docAttribute("audit-node-source-lines", "28281-28293")

        DocMarkdown(#"""
        Folded at 13177 (VM-070, the change of 13177; read, tests not run),
          §24.4's snapshot/restore of complete machine state for the virtio RTC
          device. `VirtioRTC.stoppedState`
          (`tvmm/Sources/TVMM/Rtc.swift:541` to `:556`) now records, after the
          counted queue positions, each alarm-capable clock's alarm time,
          enablement and pending expiration. `restoreStoppedState` (`:558` to
          `:635`) validates the whole record before touching queues or host time,
          rejects alarm state on clocks that do not offer alarms, recreates host
          alarm ownership only for recorded enabled alarms, turns an
          already-expired host answer into pending guest-visible expiration, and
          fails restore and resets the device if the host cannot represent a
          required alarm.
          This is exact device-state migration rather than a divergent second copy.
          **Gaps:** it covers one device model inside tvmm's stopped-state
          mechanism; no complete-machine snapshot, restore, live migration or
          cross-host conformance case was run here, and the rest of §24.4 remains
          mechanism-level. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "95")
            .docAttribute("audit-node-source-lines", "28295-28311")

    }
}
