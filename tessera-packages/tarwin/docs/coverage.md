# Tarwin 26.11.1 coverage

**Release: blocked.** Host-side Swift tests exercise the mechanisms below, and on macOS they include hosted user-mode boots of the Tarwind kernel. Those hosted boots are development evidence only: they are not native hardware or QEMU acceptance. No §34 suite result or performance gate has been accepted on any reference ISA.

| Requirement | Available evidence | Required before marking implemented |
| --- | --- | --- |
| §§1–4 scope, goals and trust boundaries | Layered packages and [implementation decisions](decisions.md). Non-kernel VMM, device models, compiler analysis and exporter. | Audit the linked kernel and signed services; run all three ISAs. No weaker fallback or Linux compatibility layer. |
| §§5–8,13–14,17–18,29–30 / platform | [Platform ledger](../kcore/PLATFORM.md), portable package tests, hosted anonymous memory objects that round positive partial-page requests to whole zeroed host pages, and a hosted Mach message transport that carries ordered port and non-destructive out-of-line memory descriptors with exact received-range ownership and deallocation on macOS while remaining fail-closed where Mach memory does not exist. Hosted child-process launch is exact on macOS: no inherited file descriptors, an empty environment, clean signal state, a mandatory borrowed bootstrap send right, suspended-by-default launch so the exit edge can be registered before resumption, exact nonblocking reap ownership and owner-destruction kill/reap (TA-028). Exact compression-candidate availability is maintained incrementally in fixed age-bucket cardinalities and composed over real memory in the reclamation ladder; the compression backing-transfer composition joins tarwin-mm with the virtual-memory reverse index in bounded revocation quanta, with post-mutation completion or cancellation closing the exact backing epoch before production is counted; equipped macOS hosts also wire the measured-boot cold-remount qtest into `platform-tests.sh`. aarch64 processor publication binds validated device-tree/ACPI PSCI evidence to exactly one CPU_ON doorbell, rv64 processor publication has the exact SBI HSM hart-start transaction with total pre-call validation, one release-fenced ECALL and terminal firmware-refusal evidence, is gated by one-shot probed HSM presence evidence and rejects malformed reserved SBI version bits; the tarboot machine tree is byte-compared with QEMU's own virt statement except the generated seeds and the SMBIOS-decided memory size. The pressure thread composes owner-aware LZ4-to-zstd recompression in bounded 32-owner quanta and continues a full quantum without waiting for another aging epoch. x64 has live IOAPIC wired-route programming with a QEMU COM1 interrupt probe, aarch64 written-instruction cache synchronization has a QEMU line-crossing republication probe, and machine clock refreshes have a package-boundary target-CPU service that acknowledges only after lane and comparator repair. Measured-boot admission binds the handed log to the live machine by walking it exactly once for the PCR 8 boot-set and PCR 9 boot-configuration measurements, replaying both registers from zero over the complete log and requiring equality with the live register reads, and kernel-runtime measurements on a DICE machine commit as one domain-separated secure-element derivation before the matching TCG event is appended, with an uncertain derivation stopping the log and a post-derivation proof failure terminal. Control transfer independently refuses evidenceless handoffs with no nonzero boot entropy or no nonempty measured-boot log, and multiprocessor publication is bound to the exact controller evidence the composition's own startup drive consumed (BO-147). x64 AVX10.2 admission requires the complete extended AVX-512 instruction and wide-vector XSAVE closure. | Embedded Swift kernel-profile build/link with strict concurrency checking, authenticated firmware handoff, MMU/interrupts, CPU entry, QEMU and physical bring-up. |
| §§7,9–12,15–16,25,31 / execution | Generated syscall index; object, loader, IPC, security, sync and scheduler package tests; centralized conformance pins for object kind/right/signal numbering, handle layout/derivation, ring wire format/cursors, channel transfer boundaries and scheduler EEVDF/deadline/lazy-vector policy, including the hosted machine boundary carrying lazy vector masks through first use, kernel floating-point brackets and thread switches; the production object-ring backend composes kernel observer/timer spaces with injected channel, asynchronous-call and port-notification owners while using the notification owner's one machine context for timer work and port wakeups; end-to-end native-image authentication composing canonical build-identity recomputation, hybrid signatures, validated certificate chains, revocation and signer-policy admission, including signed boot-set verification that authenticates the embedded proof of the kernel, init, DeviceKit manager, LibTessera and every policy-named driver; linkage validation binds TLS symbols to their PT_TLS template and dispatch candidates/fields to valid tagged local entries and the featureless fallback file word; the x64/rv64 loader execution probe signs a ProbeLib framework, refuses its absence as TIR-RT-0200, resolves the executable import through the framework's real export index, orders framework-before-executable initializers for the process main thread and unloads images newest first; interrupt-safe translation-shootdown capture and completion mask only scratch-gate sections while architecture invalidation, IPI delivery and residency predicates stay outside the mask; security conformance pins for the W^X/executable-producer boundary, protection-change rules, gated-writer failure ordering, CPU admission, all-or-nothing boot hardening, the train-versioned speculation table, key lifecycle isolation and device-grant security; hypervisor conformance pins for admission, vCPU ownership/cancellation, clock scaling, dirty logging, extent lifetime and assignment teardown; power conformance pins for thermal thresholds/fail-closed policy, wake locks, wake patterns and attributed wake sources; boot conformance pins for the Appendix A boot-information wire format, approved train window and memory-map validation. Successful `Thread.exit` is terminal dispatch and coverage-guided syscall fuzz seeds and validates both terminal exits as well as refusal paths that must return; process registration fixed storage is charged at lifecycle admission, and the exact per-image thread-slot/handle-cell backing arrays are charged atomically with process attachment, then carried through lifecycle accounting until detach; installed-image code faults translate process addresses against the exact executable extent with bounded retryable verification and machine-state writeback, while an unqueued memory release keeps its retired process generation owned, joins a generationed FIFO retry chain drained in bounded worker passes without starving queued work or reattributing recycled generations, and remains retryable until teardown completion (TA-012, TA-013); the machine-generation page has a canonical bounded atomic writer/reader whose hosted service invalidates before restore or witness loss, republishes only after a fresh checked sample and maps read-only at the canonical address; and LibTessera encodes and validates the empty System attach request/reply. x64 first-entry machine state seeds the architectural reset MXCSR under standard-form XRSTOR. The hosted machine boundary composes exact ThreadCpu/ProcessCpu accounting at execution boundaries, charging the scheduler subject rather than the donating executing thread. The hosted macOS layer has exact simple and complex-port Mach message transport (send and send-once ownership, port-set reception, combined request/reply, exact Mach four-byte total-size validation, owned received port descriptors with exact-once adoption or release, memory-entry adoption through protocol-supplied metadata, unsupported descriptor flavors rejected and audit-trailer sender identity; Linux fails closed); the hosted gate client retires a receive port after a receive-phase failure so a late kernel answer cannot be mistaken for the next call's reply, but does not yet compose the complete hosted system-call gate. Fault settlement distinguishes publications that really reached the tables from stale publications, the reverse translation index commits relations only for real translations, the virt-joined measured pressure pass composes purge/eviction/compression/swap in revocation-first order, service error replies are validated against the exact structured-error wire contract, MPTCP pending transmissions and per-subflow facts use fixed owner memory (NET-126/127), and mutex adaptive spinning can consume paravirtual owner-preemption evidence (SY-050). | Match native calls and providers to object lifetime, native entry, paging, execution, jobs and service startup. |
| §§19–22 / devices and storage | [Device integration boundary](../tarwin-device/README.md), driver and block/GPU/pager tests, kernel slot objects over the native call context (`tarwin-device/kernel`: slot creation by `DeviceRoot`, configuration, power and reset calls, register range listing and mapping, ordered revocation on close and driver death; transparent driver restart over those slots: requests kept before the group is fenced, replay on the replacement lease, `DeviceRemoved` on departure, D0002/D0003 and budget reports, with simulated data paths on the host and, on the aarch64 QEMU machine, a virtio-blk function restarted ten times under load through registry revocation, SMMUv3 domain retirement, a PCI function-level reset (`PciFunctionReset`) and replay to a fresh virtio driver instance: `device.restart-under-load`, `conformance/check-device-restart-guest.sh`; and a virtio-blk card hot-plugged into a root port's slot, removed on request, torn out under load and ejected, through the slot controller, hot-plug BAR assignment and registry reconciliation: `device.hotplug-removal`, `conformance/check-device-hotplug-guest.sh`), machine inventory composition (firmware devices, ECAM walk, BAR/power/ACS evidence, IOMMU groups, pin routing and position evidence staged into the registry, over simulated configuration space), inherited device-tree interrupt-parent metadata plus fail-closed ARM GIC/RISC-V PLIC/APLIC wired-interrupt decoding, indexed whole-table AMD IVRS coverage composed into machine inventory with per-requester exact ambiguity and non-endpoint evidence (DV-153), x64 VT-d interrupt-remapping cold start with exact extended-capability admission and readback ordering over caller-pinned table memory, VT-d scalable-mode, SMMUv3 stage 1 and RISC-V IOMMU first-stage domains, stream binding, synchronous command-queue invalidation and event decoding checked against an independent architectural walk, exact MSI/MSI-X capability geometry, vector-index allocation, MSI config and masked MSI-X table sequencing plus verified first activation, PCIe SVA ATS/PRI/PASID admission and ordering decisions, DeviceKit manager decision-core tests including canonical stable-ID derivation and indexed registry behavior at scale, recording capture plus ordered replay-backed MMIO/configuration simulation, deterministic two-sided fuzz campaign machinery with a concrete virtio-input device-response oracle, zero-copy virtio-net scatter/gather transmit translation with exact vector-pin validation, GPU user-queue composition, entitlement-aware context/resource admission, explicit-rights cross-process export/import aliases sharing one allocation charge, exact device-local allocation binding/CPU aperture lifetime, address-space translation validation, sparse-binding validation and invalidation ordering, ordered GPU timeline completion evidence with bounded uncertain-out-of-order retention and reset draining, and paravirtual software-lane fault/counter diagnostics, [TRFS 1 disk format](../trfs/TRFS.md), file memory objects over mounted volumes (versions shared by mappings of an unchanged file, writeback into the live file, flush before File calls; `trfs/kernel` `FileMemoryTests`), Node/File/Watch calls routed to a file-system server's volume over its ring pair (`trfs/kernel` `ServerVolumeCallTests`, in-memory server), transparent driver restart over the real block and network queues (`tarwin-device/restart-paths` `RestartPathTests`: kept requests replayed in order under a new epoch, interfaces resumed once, removal and give-up completing everything as removed), DMA pins over the memory manager (`tarwin-device/device-memory` `DmaPagePinTests`: the frames a device is given are the object's pages, pinned until the release was drained; `tarwin-device/kernel` `DmaPrepareTests`: pinned ahead of the call's locks, no pin kept by a refused call), guest fixture reads, a writable FAT12/16/32 removable-media server with long names checked against dosfstools and mtools and by a power cut at every device write (`trfs` `WritableFatTests`, ST-069), the Storage suite's power-cut, encryption-path and I/O QoS cases on the booted kernel image over a modelled block device (`conformance/check-storage-suite-guest.sh`, ST-072; aarch64, x64 and rv64 QEMU, rv64 CPU AES only where QEMU models Zkne/Zknd), fixed-capacity block-QoS process-ceiling projection whose terminating lifecycle bit immediately unauthenticates new mediated client work, remains one-way until exact teardown removal and never invents a default ceiling, the PCI Express hot-plug slot controller against a simulated slot (`tarwin-device` `PciHotPlugTests`: arrival only once powered, linked and answering, button removal with its abort interval, surprise removal reported before any write, DV-117) and register apertures for an arrived card from its port's windows (`PciHotPlugResourceTests`: each BAR in a window its kind may use, on pages of its own, read back by enumeration, DV-118). Hosted sparse images now carry durable double-copy zoned media state with durable replay identity through the real block wire/scheduler loopback, the TRFS namespace/volume core and TRFSJournal compile with strict memory safety at their explicit unsafe storage boundaries, with the namespace/volume core also passing the wired kernel-profile invariant and object audit on all three Embedded targets, KMetal records validated frozen mipmap-generation and explicit video decode/encode commands with drain-gated object and session lifetime, and macOS mouse cancellation releases pressed scanout buttons as one zero-delta pointer transition. DeviceKit has the low-speed bus admission decision core (exclusive epoch-checked GPIO lines and fail-closed I2C/I3C/SPI/UART/SDIO transfer validation, including reserved-address exclusion and trusted-shape bounded SDIO transfers), the platform registry scopes an I2C consumer to exactly the controller node, address and speed firmware assigned, usb-bluetooth carries SCO/eSCO voice as whole synchronous HCI packets over selected isochronous settings with loss and suspend gaps explicit, usb-serial handles channelled FT2232C/H and FT4232H multi-port FTDI bridges as one device with per-port child serial endpoints, usb-audio serves signed and unsigned 8-bit Type I PCM beside wider PCM and float settings, and macOS audio publishes sample-accurate position/host-time pairs converted from hardware batch timestamps. PCIe AER enumeration and reporting mediate version-one capability ownership with fail-closed reserved-bit and RW1C acknowledgement evidence, usb-audio walks mixer controls on stream paths, and `PolledUSBStorage` provides a fixed-memory polled xHCI Bulk-Only panic/dump writer for directly attached root-port disks after the runtime system is dead. Hosted zoned-block restart loopbacks prove a replayed sequential write does not advance a durable write pointer twice and a replayed zone action is byte-exact; virtio-vsock transmit ownership is definite under backpressure; virtio-net multi-queue service composition maps ring-pair queue/direction records onto established lanes, applies activation and acknowledged RSS transmit ceilings exactly, refuses RSS steering onto queues outside the chosen established set, serializes control commands and resets every lane under a newer epoch; the PS/2 keyboard decoder reports scan-code-set-2 extended multimedia, browser and application keys as independent HID Consumer controls and sleep/wake as System controls while retaining Keyboard/Keypad power and volume (DV-167); the PS/2 driver serves Synaptics absolute touchpads and hardware-version-4 Elantech touchpads as native HID precision touchpads: Synaptics supply firmware coordinates, pressure/palm width, multitouch and buttons; Elantech supply magic-knock and firmware-signature detection, range, resolution and sensor-trace queries, absolute-mode register programming, five-contact head/weighted-motion/status packet decoding and embedded-trackpoint exclusion; both resynchronize broken packets and release held contacts across sleep or reset; TCP listener backlog tables and promotion memory are composition-supplied through NET-114; the hosted macOS scanout boundary carries XPC/IOSurface frames, presentations, modes, removal, timing and driver generation-seed recovery across processes over an already authenticated connection; and the hosted XPC device channel carries whole typed dictionaries with nested shared-memory objects in connection order, so a receiver attaching one synchronously applies an audio-link publication before it handles later command frames. | Physical IOMMU, IRQ routing, live controller/table programming, revocation, reboot/recovery, DeviceKit shell/service integration, continuous watchdog-protected fuzz deployment for every driver/family and complete DeviceKit conformance tests. |
| §23 hypervisor | configuration shape and VM admission, x64 create-word feature groups masking guest CPUID and extended state (`X64GuestFeatures`, HV-030), idle-vCPU run admission (a guest stopped at wait-for-interrupt is re-entered only when its in-kernel controller has an interrupt, the creator sleeping in `run` meanwhile, HV-023), typed §23.3 machine-call dispatch with exact word decoding, handle kinds/rights, user-output pinning, dirty bitmap chunks and fixed exit records, dirty bitmap collection and bounded dirty-ring write-fault publication and consumption, vCPU run/cancel, x64 complete-context register sets for a stopped vCPU (extended processor state, in-kernel APIC with timer, XSAVE image; validated, refused while an exit is owed its completion; host tests only, HV-028), register sets for program state (validated program counter and flags) and exit completion (kernel-applied load value and instruction step), validated x64 system-state register set (control registers, EFER, descriptor tables, segments), APIC/IMSIC state, fixed nonallocating vGICv3 distributor/redistributor and ITS translation state, x64 edge-message decode, scalar/string port-I/O exit qualification, flat/cluster/physical destination routing and posted-interrupt delivery, exact explicit-time Arm virtual-timer/CNTVOFF with an atomic per-vCPU level-triggered vGIC PPI binding, x64 local-APIC countdown/TSC-deadline and RISC-V htimedelta/vstimecmp state, clock/comparator, pin and assignment lifetimes. [QEMU execution](../tarwin-hv/tests/StageTwoHarness/README.md): VHE/EL1h, SVM long mode and HS/VS with actual nonidentity stage-2/NPT/G-stage RAM mappings, hypercalls and protection faults. Arm scalar, RV64 regular/compressed and x64 scalar MOV-family MMIO exits and guest load completion, including x64 exact prefix/ModRM/moffs/immediate decode and byte-lane writeback. Arm/RV trapped WFI and delegated register reads. Hypercall exits identify exact HVC immediate/syndrome shape, VMX VMCALL, SVM VMMCALL and VS-mode SBI ECALL without inventing a register ABI. SVM host mode: VMCB admission and control area, ASID generations, exit classification (host events, kernel MSRs, port I/O, decode-assisted nested faults, AVIC exits) and x64 TSC offset/scaling in both hardware encodings. Paravirtual clock, steal-time accounting in the x64, Arm PV-time and SBI STA record formats, kick/yield hints and hypervisor detection, host and guest side, with kernel-handled call decode. GICv4.1 direct injection: capability gate, vPE identifiers, virtual ITS command encodings, vPE residency/doorbell and the direct-or-software route decision (host tests; QEMU 6.2 has no GICv4). GICv3 virtual IRQ acknowledgement/EOI and forwarded virtual timer PPI on Arm; VS IMSIC and hardware-emulated `vstimecmp` interrupts on RV64. Bochs VMX/EPT VMCALL and three protection faults. Separately linked debug kernels on the three QEMU ISAs run the Tarwin allocator and boot scheduler and render guest console text. Guest-visible x64 local APIC register model in xAPIC and x2APIC modes with priority, error status, timer vector entry and command-register IPIs including INIT/startup secondary-CPU bring-up and constant-cost directed delivery (`X64ApicRegisters.swift`, HV-024; hosted tests, not yet composed behind the machine calls or a hardware exit path). The Intel vCPU run path `VMXGuestCpu` (HV-025) composes exit handling, the guest CPUID policy, the in-kernel local APIC and its timer, and event injection; host tests replay VM exits through it (`VMXGuestCpuTests.swift`), and the [VMX machine monitor](../tarwin-hv/tests/VMXMachine/README.md) (HV-026) runs it with EPT on KVM's nested VMX, where Linux boots on it with one and four processors. `TarwinHV` and `TarwinHVCalls` compile as whole allocation-free modules in the kernel profile for aarch64, x64 and rv64 (`tarwin-hv/check-profile.sh`, HV-027), so the kernel image links them. TVISA hosted parity now compares complete memory and exit state across page-boundary, permission, width, alignment and port-I/O edges. Nested execution reserves the enterGuest quantum before inner instructions so outer instruction budgets cannot overrun. | Execution of `VMXGuestCpu` on a physical Intel machine and under the kernel's own VM objects, the AMD equivalent of that composition, the APICv/AVIC virtual-APIC page, Tarwin boot-set integration with private VM pins, complete context save/restore, all-CPU shootdown/VMID reuse, GICv3/ITS production routing, physical VMX/EPT execution, complete x64 multi-effect/vector instruction MMIO handling, services, optional modes/attestation and production VM-object composition behind the typed calls. No signed W1/init or full Tessera/Linux/Android/Windows guest boot, or physical timing result. |
| §24 reference VMM | virtio-pmem on the KVM-hosted machine (`tvmm run --pmem <path>=<mib>`: the exact-sized backing file is locked to one machine, shared into a memory object and directly mapped read-write at 1 TiB; a guest flush asynchronously synchronizes the mapping and file before its one completion, and snapshots carry and restore the memory file, VM-068/VM-069); CPU hot-plug on the KVM-hosted machine (a machine made for `--max-vcpus` processors gains one on each `HostMachineControl.addCpu()` or SIGUSR1; tvmm emulates an I/O APIC and the registers of an ACPI generic event device, a Linux guest registers each added processor, brings it online and runs on it, and a snapshot taken between two additions restores with the processors it had and takes the rest, VM-063); virtio-input on the KVM-hosted machine (a keyboard, a pointer, an absolute tablet and a multi-touch surface fed by the machine's input router through `tvmm run --input <socket>`; a Linux guest's `virtio_input` binds all four and its programs read the router's updates in order, the guest's keyboard light reaches the router, and the devices are in snapshots, VM-062); a virtual TPM 2.0 in every KVM-hosted machine (TIS window at 0xFED4_0000 named by a `TPM2` table and an `MSFT0101` device; tvmm measures a direct boot into PCRs 8 and 9 as tarboot does and publishes the crypto-agile TCG event log through the TPM2 table and Tarwin TBIB (VM-077); a Linux guest's `tpm_tis` finds it, reads the measurements, extends a PCR and draws random bytes; its state is in snapshots, VM-061; the command core follows the TPM 2.0 initialization and type boundaries — Shutdown is not a guest-made reset, PCR reads return at most eight digests with the selection they answer, random output is bounded by the SHA-256 digest size, and NV reads honour written state and the stated buffer limit, VM-064); virtio-fs DAX windows on the KVM-hosted machine (each folder's device has a window in a 64-bit BAR of its own, behind it a host memory object in which tvmm shows the files' pages as the guest sets mappings up and removes them; a Linux guest mounts a writable and a read-only folder with `-o dax` and reads, writes in place, grows, maps and truncates files through an 8 MiB window it has to reclaim, VM-060); virtio-fs host folders on the KVM-hosted machine (`tvmm run --share tag=dir`: a FUSE 7.34 folder service in tvmm, confined to the folder without following its links, read-only grants, bounded node and handle tables; a Linux guest mounts two folders and reads, writes, renames, links and removes beneath them, VM-058; no snapshot of such a machine yet); virtio-vsock seqpacket on the KVM-hosted machine (connections of messages joined to Unix seqpacket sockets, whole messages both ways under credit; a Linux guest exchanges messages with host ports and serves a host program, VM-056); guest RAM past the x64 device window on the KVM-hosted machine (continues at 4 GiB, up to 1 TiB; one memory object, gap-aware admission in every device model, snapshots unchanged; a Linux guest with 5 GiB uses it and is restored with it, VM-055); virtio-vsock in the KVM-hosted machine behind a socket switch (guest and host stream connections joined to Unix sockets of a granted directory, credit and backpressure per connection, stopped-state record, transport reset after a restore; a Linux guest connects, serves and is snapshotted with it in `tests/TVMMTests/LinuxSockets.swift`; VM-054), virtio-balloon with free-page reporting in every KVM-hosted machine, returning guest memory to the host, with a size control and a stopped-state record (VM-053), vCPU count bound to the host's and processor feature selection from the host's on the KVM-hosted machine, recorded in snapshots (VM-052), Native vCPU backend over the §23.3 calls (exit-record decode, integer/program-state/completion register sets, per-vCPU run loop into the machine runtime; system-call binding of every §23.3 call in `HypervisorCalls.swift`, checked against the kernel's own call providers in `tarwin-hv/tests/TarwinHVPortTests`; machine owner with one thread per vCPU, guest power-on of secondaries and machine-wide stop (`NativeMachine.swift`, VM-037), run threaded against the same providers; not yet run on a booted Tarwin), Single-bus PCI ECAM enumeration, guest BAR sizing and decode, virtio PCI capabilities, common-config and notify registers, split-ring execution from pinned guest pages, MSI-X masking and pending delivery, storage and network data paths, virtio-vsock PCI stream/seqpacket packet transport with exact wire validation, transport-reset event delivery, atomic switch backpressure and endpoint credit tracking, fixed-profile virtio-sound PCI control/PCM queues with atomic host-audio backpressure, balloon and persistent-memory helpers, sequence-atomic virtio-input PCI configuration and both event/status queues, a request queue for each guest processor, discard and write-zeroes on the disks of the KVM-hosted machine (hole punching and zeroing of the image file, used by a Linux guest; VM-051), quota-bound virtio-rng (in every KVM-hosted machine, fed by the host's entropy, with a stopped-state record; VM-050), asynchronous durable-flush virtio-pmem, atomic-backpressure virtio-balloon with feature-gated free-page reporting and multi-queue virtio-blk PCI devices with validated discard/write-zeroes batches and atomic image backpressure, virtio-net receive offloads (VM-057 and VM-079: checksum left to the guest, TCP/IPv4 or TCP/IPv6 packets larger than a segment delivered whole only for the negotiated family, ECN-marked large packets delivered whole only with the ECN offload and otherwise segmented with their marks preserved, mergeable receive buffers, division in the device for a guest or buffers that cannot take a large packet; `NetworkReceive` and NAT tests); multi-queue virtio-net PCI devices with a control queue (pairs in use, receive modes and address tables, station address; VM-049), flow steering to the pair a flow was sent on, checksum/TSO descriptions and atomic link backpressure, a user-mode NAT behind the KVM-hosted machine's virtio-net device (DHCP, ARP, TCP, UDP and echo carried on host sockets; VM-048; a Linux guest leases, fetches, sends and is snapshotted with it in `tests/TVMMTests/LinuxNetwork.swift`), virtio-fs FUSE 7.34 transport negotiation in either session byte order with independent one-way hiprio consumption and atomic folder-service backpressure, shared-memory region zero DAX publication, negotiated mapping alignment, atomic setup/remove-mapping extent ownership with indexed pinned-file access, IOMMU range and DAX updates, virtio-iommu PCI PROBE/ATTACH/DETACH/MAP/UNMAP state with virtio 1.3 BYPASS_CONFIG negotiation, explicit bypass domains and a writable bypass configuration byte, canonical bounded RESV_MEM endpoint properties and page-granular MMIO aperture grants, exact compatible-endpoint grouping, feature-gated MMIO translations wholly inside authorized apertures, reserved-range MAP refusal, atomic host nested-translation snapshots and validated fault-event publication, a bounded virtio RTC precise-time PCI device with exact UTC/monotonic clock discovery and reads, standardized Arm/x86 cross-timestamping, malformed-request and truncation handling, atomic optional alarm replacement and exactly-once retained alarmq notification, host-generated UTC and monotonic alarm expirations on the KVM-hosted machine through replacement-safe generation validation and clock-specific `ppoll` waiting (VM-072), 2D image/scanout control, a modern virtio-gpu PCI control/cursor transport with exact 64×64 cursor resources, atomic display-info events, constant-work resource lookup and exact display-service backpressure (a wait commits nothing and retains the chain head with its immutable command snapshot ahead of younger chains; reset is the retention's cancellation point), hosted Ember-profile clear/blit through the Metal backend with grant-scoped textures and ordered completion, checkpoint ordering, canonical bounded revision-1 migration memory frames with strict epoch/sequence replay rejection, complete clean-page image emission, validated dirty-bitmap expansion, exact page-range writes and complete-coverage terminal admission, a separate canonical stopped-state migration stream with bounded opaque vCPU/device records, exact owner coverage, object-frontier retransmission of the unaccepted suffix after backpressure or reconnection (VM-074) and complete-coverage termination, plus a source-side transfer state machine that drives initial precopy from an exact accepted-page frontier, iterative dirty passes, final stop-and-copy, single memory termination and checkpointed CPU/device capture through prepare/commit/retire/abort (VM-075), revision-1 HMAC-SHA256 authenticated memory/state envelopes binding stream, direction, epoch, sequence and complete canonical frame bytes with constant-time tag validation and bounded predecode allocation, authenticated full-image/dirty-memory and stopped-state emission/acceptance composition preserving receiver retransmission positions across definite application backpressure, bounded fail-closed reassembly of those envelopes across arbitrary byte-stream chunks with constant work independent of migration history (VM-073), including demultiplexing of interleaved memory and stopped-state envelopes from one confidential byte stream without weakening per-stream authentication or ordering (VM-076), validated direct-Tarwin TBIB/memory-map composition and architecture entry arguments, DT-based cold-machine installation of already authenticated kernel/DTB/boot-set bytes with prevalidated disjoint zeroed extents, exact TBIB/map writes, memory-failure refusal, architecture-matched boot-vCPU entry preparation and constant-overhead installation at changing RAM placement, the x64 §6.6 entry environment (descriptor table and exact four-level identity map of the loaded extents composed into a reserved guest extent, large pages only inside an extent, long-mode register set 3 programmed before the entry address and readable for snapshots), §24.4 snapshots to a TRFS directory and restore from it (`Snapshot.swift`, VM-044: flat guest memory image with zero pages as holes, canonical stopped-state stream, manifest renamed into place as the single commit after both files are durable, increments as a volume clone of the parent image plus only the dirty runs so any snapshot of a chain deletes alone, capture driving `Checkpoint` from stopped to captured, restore verifying manifest and state stream before touching the machine, interruption at every volume operation leaving no snapshot, cost fixed across guest memory size and chain length; `LinuxSnapshotDirectory` binds the volume to a Linux host directory with reflink clones; the KVM-hosted machine takes them from a running guest and starts from them (VM-046: the machine held stopped with every vCPU settled, x64 vCPU records from the HV-028 register sets, validated virtio function records for the console and block models, increments from the hypervisor's dirty log joined with the VMM's own writes, `tvmm run --snapshots <dir>` on SIGUSR2 and `--restore <id>`; Linux guests of one and four processors under load restored from full and incremental snapshots when `TVMM_LINUX_KERNEL` and `TVMM_LINUX_INITRD` are set); each writable disk is captured with the snapshot and put back by a restore (VM-047: a clone where the host file system has one, otherwise a copy of the image's data runs); the volume is not yet bound to TRFS on a booted Tarwin, and the other device models and the aarch64 and rv64 vCPUs produce no stopped-state record), a bounded SHA-256 measured-boot vTPM command core with preprovisioned NV authorization and a locality-zero TIS FIFO transport, deterministic flattened-device-tree encoding, explicit-extent PCIe/GIC firmware node composition, coherent aarch64 machine firmware trees combining memory, every rectangular-topology CPU, vGIC/ITS, PSCI, architected timers and the PCI interrupt/MSI routing into one validated flattened device tree, a bounded aarch64 PSCI 1.1 HVC CPU power-control plane with exact feature advertisement, canonical affinity validation, atomic SMP/system-transition ownership and hot-plug presence, the rv64 SBI 2.0 base/HSM/system-reset control plane with exact a0/a1 return pairs, boot-time secondary-stopped hart state, bounded direct hart lookup, executable-entry admission, backend-atomic start/stop transitions and terminal shutdown/reset latching (VM-071), epoch-bound CPU hot-plug state, bounded rectangular CPU topology selection with host-intersected feature masks and exact per-architecture CPU identifiers, bounded firmware hot-plug event publication, and quarantined PCI hot-removal, app-grant routing, and the serialized machine-runtime exit-dispatch boundary: coherent RAM/ECAM/PCI aperture admission, exact-once ECAM/BAR MMIO completion through the stopped vCPU backend, ordinary PCI/x86 scalar hole behavior without confusing holes with device failure or overlapping decode, aarch64 HVC-to-PSCI CPU power/reset ownership with atomic erroneous-resume preparation, unsupported-service fail-closed behavior, hot-added CPU installation ordering and constant-cost dispatch at the 512-vCPU limit. x64 ACPI machine description with ACPI power-control ports ending the machine (VM-038) and Linux x86-64 direct boot composition (VM-039). On a Linux x86-64 host, `tvmm run --kernel` boots a guest on KVM through the native call binding, machine owner, runtime and virtio-PCI console and block models (`TVMMLinux`, VM-040, VM-041): the gate is tested against the HV-015 contract with real guest code (`tests/TVMMTests/KvmGate.swift`), and a Linux 6.8 guest boots to user space, reads and writes its disk, exchanges console traffic and powers off (`linuxGuestBootsToUserSpaceUsesItsDevicesAndPowersOff`, run when `TVMM_LINUX_KERNEL` and `TVMM_LINUX_INITRD` name a kernel and the `tests/linux-guest` initramfs). The same machine boots the same guest on Tarwin's own Intel run path through `VmxMonitorGate` (VM-043, `linuxGuestBootsOnTheVmxRunPath`, run when `TVMM_VMX_MONITOR` names the built VMX machine monitor). x64 SMP: secondary vCPUs wait in the kernel for the guest's INIT/startup (VM-042); a Linux guest brings four processors online on the KVM backend. Tessera guest: `tvmm run --kernel <image> --boot-set <archive>` places the Tarwin x64 kernel with tarboot's loader and enters it in the §6.6 state with tvmm's handoff block, memory map and ACPI tables (VM-045; `tarwinKernelBootsOnTvmmToItsVirtualBase`, run when `TVMM_TARWIN_KERNEL` and `TVMM_TARWIN_KERNEL_SYMBOLS` name a composed kernel). With the composed kernel image it was run with, the kernel admits the handoff, turns on its own tables, crosses to its virtual base and then halts itself at the first check of `bootstrapAtVirtualBase`, at the same return address as under QEMU with KVM and `tarwin-image-stage` on the same host; the cause is not found and the `memory` stage has not been observed on tvmm. virtio-block backends expose explicit atomic wait/completion answers; the device retains validated request and data snapshots behind pre-operation backpressure, preserves per-queue order, cancels retained operations at reset and breaks malformed outer-framing queues deterministically. virtio-net transmit and virtio-balloon memory transfers use the same definite pre-transfer ownership rule: validated packet, page or report state is retained inside the device behind `.wait`, no younger queue item passes it, reset is the cancellation point and malformed queues break deterministically. The KVM-hosted machine can attach virtio-net to a Linux TAP interface, and large TCP/IPv4 or TCP/IPv6 transmits are segmented into ordinary Ethernet frames with corrected per-version headers and checksums when the link cannot carry them whole. | Bootable tvmm executable on Tarwin with all device/service bindings; on the KVM host backend: UEFI boot, and aarch64 hosts; a Tessera guest past the kernel's `memory` stage (verified image and boot set, the kernel's device discovery over tvmm's ACPI), Android and Windows guest boots; real nested host-IOMMU endpoint integration; guest firmware bus description, translated DMA for the Tarwin guest driver and platform IRQ routing, UEFI integration and the broader TPM command/profile surface, full Ember guest rendering and Venus translation, firmware/time, TRFS clone placement, migration control-plane key provisioning, confidential network transport plus remaining backend CPU/device payload serialization and installation, complete firmware bus assembly, installation and transport, and job charging. |
| §24.5 Android | Guest-agent window lifecycle and host channel with app-bound service grants, canonical complete-evdev input updates for keyboard, pointer, absolute tablet and type-B multitouch, strict input ordering/exactly-once delivery across definite send or injection backpressure, replay rejection, scoped input and disconnect cleanup. Hosted tests only. | AOSP image with trusted guest agent; MosaicDisplay, clipboard, notifications, audio, camera and scoped picker services in a running sandboxed VM. No guest permission substitutes for a host grant. |
| §26 / power and thermal | [tarwin-power](../tarwin-power/README.md): host tests cover dependency-order suspend/power-off/restart transitions and reverse rollback, first-wake publication, recovery draining, 10,000 software transactions, attributed finite WakeLocks with copied audit reasons, terminal expired/revoked object state, indexed expiry/device-scope lookup, fixed direct-index wake sources and network patterns, per-device kernel matching of received packets against armed patterns (`PacketWakeWatch`, behind the network worker's ingress filter site for the length of a sleep through `tarwin-power/net-wake`, tested with datagrams delivered to a real `NetWorker`; PW-142's fixed caller-pinned `PacketWakeBindingSet` dispatches several devices through hash chains and is scale-tested at 4,096 devices, and PW-143's whole-registry arm/disarm operations route table-owned network patterns through device bindings and other wake sources through board operations with the same routing on rollback and resume, and PW-144's intrusive armed list keeps resume disarm and serialized recovery proportional to armed platform work rather than unarmed live registrations, while no network driver registers `wakeOnPattern` and no production kernel composition consumes the table from its sleep path), process-surviving Power.scheduleWake alarms and coalescing periodic connected-standby maintenance wakeups, provenanced firmware/sensor thermal zones with per-zone freshness and handheld skin participation, thermal escalation into scheduler throttling, PowerInfo publication and process energy accounting including direct-IPC donation. The §26.1 state machine with connected-standby maintenance phases, residency and power trace events, thresholds derived from firmware trip points, and the Power-suite cycle runner (10,000 cycles against a host platform with a parked boot CPU and a wake-alarm thread, with the `power.10000-cycles` counter record) are covered too. On the aarch64, x64 and rv64 QEMU machines `conformance/check-power-guest.sh` runs the same 10,000 cycles in the conformance guest with the other processors parked in their idle state and the boot processor idle until the machine's wake timer interrupt, then `power.connected-standby` (200 connected-standby cycles, each wake a maintenance interval inside one standby state, one exit to Running), `power.wake` (flagged-timer and device-interrupt wakes through each machine's interrupt controller, disabled and dropped registrations, WakeLocks, network-pattern matching and refusal to arm) and `power.thermal` (zones to the frequency ceiling and per-class scheduler service under each thermal state, fail-closed on missing or stale samples). Scale benchmarks cover fixed-slot hot paths and live-object/indexed iteration for capacity-independent cost. The `Power` resource's policy (§9.4, §10.5 rule 2) is tested against the real `ResourceDirectory`, `RingPollDirectory`, `SystemSleep` and `SystemShutdown`: authority only from the registered resource, system-service-only polling allowances that tarwin-ipc's grant path honours, no polling during a sleep or shutdown, exclusive transitions, wake-source selection and the frequency ceiling, with the polling operations measured on 16 and 4,096 CPUs. The wake-source service calls of §26.2 and DeviceKit.md section 16.4 are exercised through the same handle tables and resource directory: attributed registration, paged oldest-first listing, stale-cursor refusal, exact fixed-size network-pattern import and export, independent owner enable and service selection, fail-closed machine admission and process teardown, with every call measured at 24 and 4,096 registry slots. The device side of §26.3 (`TarwinPowerDevices`) is tested against the real `HardwareRegistry`, `SystemShutdown` and `WakeSourceRegistry`: the plane built from the registry and supplied dependencies, every device asked after its dependents and resumed before them, refusal rollback, unanswered and withdrawn requests, lost devices, the whole-phase suspend bound, measured phase times and wake sources only for wake-capable devices, with a request measured on 64 and 4,096 devices. CPU idle states (§26.1, §12.7) are one validated per-CPU table from devicetree `idle-states`, ACPI `_LPI` or `_CST`, tested with the scheduler's own idle governor selecting from it, the deepest state a suspended CPU can be brought back from, and per-CPU, per-state residency, with the idle path measured on 16 and 4,096 CPUs. A CPU enters a state through one path (`enterIdle`) that counts the stay, withdraws a state firmware or the processor rejects and always leaves the CPU waiting, tested against a model port and measured on 16 and 4,096 CPUs; the architecture ports (`tarwin-power/power-ports`: WFI and PSCI `CPU_SUSPEND`, WFI and SBI `hart_suspend`, HLT and processor-control port reads, MWAIT) are compiled for their targets and their admission and outcome decisions tested hosted; their QEMU probes enter HLT and port reads, WFI and SBI `hart_suspend`, and WFI and PSCI `CPU_SUSPEND` through the production ports, with the rv64 and aarch64 firmware stand-ins really discarding non-retentive state, while the MWAIT entry and an actual processor-control-port stop remain unrun here. Devicetree `idle-states` and `thermal-zones` are decoded without allocation (`TarwinPowerFirmware`) and tested on encoded trees against the idle-state set, the scheduler's governor and the thermal zones, with malformed and truncated trees refused and the read measured on 16 and 4,096 CPUs. ACPI `_LPI` (flattened with its processor containers), `_CST` and thermal zones are decoded over tarwin-device's AML interpreter (`TarwinPowerACPI`) and tested on `iasl`-compiled definition blocks for the three ISAs against the same consumers, with malformed objects refused and the read measured on 256 and 4,096 processors. The suspend path runs over the hosted machine (`TarwinPowerHosted`): the cycle runner on four virtual CPUs that really park, wake by alarm, by wake-capable line and by a non-interrupt producer, a refused park rolled back, and the cycle cost measured on 2 and 8 CPUs. The power and thermal paths log under the §28.1 `power` and `thermal` categories (`tarwin-power/log`, PW-069…PW-071): tested by reading the entries back through the logger service's ring view, with events from the real state machine and zone registry, a disabled entry evaluating neither clock nor text, the thermal poll logging changes only, and an entry measured on 64- and 65,536-record logs. Three-ISA Embedded object checks cover the package, the policy, the device plane and the no-allocation wake/energy paths. | The §34 power suite on every reference device: 10,000 physical suspend/resume cycles, measured suspend/connected-standby drain, real wake interrupt/timer/network sources, firmware idle-state tables decoded by the platform enumeration and entered through each architecture port (PSCI, SBI, MWAIT) on a machine, x64 idle without MONITOR/MWAIT and `_CST` I/O-port states, firmware and sensor thermal zones, frequency actuators, skin temperature, battery-energy reporting and the idle/video comparisons of §34.2. The frequency step of the thermal order has target hardware in the package: `ClusterFrequencyActuator` over the x64 performance registers, rv64 SBI CPPC and memory-mapped registers (host tests and Embedded compiles only; no kernel composition builds it and no register has been written on a machine). The power service's view of who holds which wake lock and its revocation are system calls of the train-private bank `0x10900` (`Power.wakeLocks`, `Power.revokeWakeLock`, PW-110; host tests through the real handle tables and resource directory, Embedded compile); the thermal calls `Power.registerThermalZone`, `Power.recordThermalSample`, `Power.removeThermalZone` and `Power.thermalState` (bank `0x10910`, PW-111) carry a sensor driver's zones and samples to `KernelThermalSpace` and the state in force back, with host tests and a benchmark level from 16 to 4,096 zones, and no kernel composition runs its poll yet. The polling calls `Power.allowPolling` and `Power.withdrawPolling` (bank `0x10920`, PW-112) carry the service's dedicated-polling grants for system services into `KernelPowerPolicySpace` (the pinned `PowerResourcePolicy` whose `withPolicy` the composition's transition machinery and the grant path's consult share), effectuated into the polling directory under the policy lock, with host tests through the real handle tables and a benchmark level from 16 to 4,096 CPUs. The frequency-ceiling call `Power.setFrequencyCeiling` (bank `0x10930`, PW-113) carries the service's CPU power policy through the composition's serialized cluster governors, with rounding to the greatest certified control point not above the ceiling, fail-closed actuator refusal and recovery, host tests through the real handle tables and real governors, and a benchmark level from 16 to 4,096 clusters. The wake-source calls of bank `0x10940` (PW-114) are the service's registration view, declaration import, owner enable, wake selection and pattern export over `KernelWakeSourceSpace`, with host tests through the real handle tables and resource directory and a benchmark level from 24 to 4,096 registry slots, and no kernel composition's sleep path arms the registry yet. The energy call `Power.energyAccounts` (bank `0x10950`, PW-115) is the service's battery-usage read of the kernel's process-energy accounts over `KernelEnergySpace`: a paged oldest-first export settled to one Boot-clock instant a page, attribution fixed to the koid the account was opened with, flagged accounting gaps rather than dropped rows and a stale-cursor restart, with host tests through the real handle tables, resource directory and ledger and a benchmark level from 16 to 4,096 open accounts; nothing composes the space into a kernel yet, so no account is opened for a real process. The shutdown call `Power.shutdown` (bank `0x10960`, PW-116) is the service's power-off and restart through the composition's pinned `SystemShutdown` controller and device plane, with the policy's exclusion decided under the power-policy lock, dependents quiesced before providers, refusals rolled back in reverse order and a degraded answer for an unfinishable rollback, host-tested through the real handle tables and resource directory. The sleep call `Power.sleep` (bank `0x10970`, PW-117) is the service's suspend-to-idle and connected standby through the composition's pinned `SystemSleep` controller, serialized timer evidence and concrete board operations: the policy exclusion and power-state admission are serialized, connected standby proves the live periodic maintenance registration, wake causes cross the wire, refusal rollback and degraded recovery are exact, and the fixed-plane call is measured level from 16 to 4,096 table slots. Host tests exercise the real handle tables, resource directory, wake gate and dependency plane. No kernel composition yet wires the machine requirements to its real timer queues, wake-source registry or platform deep-idle primitive, so §34's physical suspend/resume suite remains open. |
| §27 probes | A verifier front end (`tarwin-probe/compiler/Sources/ProbeFrontend`, PR-035 to PR-038) that reads the module the Swift compiler prints for a probe built with the probe kit and lowers what the entry reaches to the verifier's term graph: reducible control flow, counted-loop bounds, value ranges, stack/constant/context memory proofs, helper-call and verdict checks, refusals named by function and line, checked on compiler output for all three architectures and against the back end's emitted instruction count. Hook-effect checks, fixed map bounds, exact signed-manifest hook/map matching with aggregate quota accounting, fail-closed metered verdict dispatch, a bounded fixed-record ring producer, bounded hash work, structured worst-case analysis including forbidden Embedded Swift profile escapes and proven direct array access, canonical `.tarwin.probe` manifest emission/parsing with exact target/train facts and hardening words validated against the §25.2 target outcomes and feature-derived optional-hardware rules, attach-time facts reread from immutable signed bytes, canonical ELF emission/parsing, detached hybrid device-key signing with positive verification evidence, canonical postorder verification-artifact decoding integrated into an atomic compile-sign artifact pipeline, including a SHA-256 compile-input binding that ties the canonical analysis evidence, exact native code bytes and compile facts together before any emission or private-key operation, architecture-specific ENDBR64/BTI-or-PAC/LPAD landing-pad validation at the verified native entry before image emission and again while the kernel parses the signed canonical ELF, exact registered Probe-resource object authentication before image access, allocation-free Embedded Swift compilation of the probe core for all three freestanding targets, attach/drain ordering, and kernel hook points with typed per-family contexts, a one-compare unarmed path, per-image cost enforcement, fail-closed filter sites and a publish/drain protocol proven under concurrent hits; one kernel observation type (`tarwin-trace/observe`) that registers the kernel-wide scheduler, system-call, block, file and audit points and forwards the scheduler, block and file-system packages' events to them. A probe linker (`tarwin-probe/compiler/Sources/ProbeLink`, PR-040) that turns the compiler's object into the relocation-free image text for AArch64, x64 and RV64, the helper vector (PR-039), the kernel helpers over pinned maps with their entry symbols (`Helpers.swift`, `TarwinProbeEntries`, PR-041) and the trap lookup (PR-042); on an x64 host a compiled probe is linked, mapped and run against real maps. Packet and endpoint filters composed with the network worker (`tarwin-trace/observe/Sources/TarwinObserveNet`, OB-043): an armed probe decides ingress, egress and endpoint delivery from the packet it reads (PR-043). A probe code model the compiler is told and the verifier checks (no red zone, no floating-point or vector registers, PR-044), the entry trampoline with trap recovery for AArch64, x64 and RV64 (`TarwinProbeEntryAsm`, `probeTrapResume`, PR-045) and `tarwin-probe-build`, which compiles, verifies and links one probe; `tarwin-probe/tests/NativeHitProbe/run.sh` runs the compiled fixture probes on QEMU for all three ISAs against real maps and turns the machine's own traps inside an image into failed hits, nested hits included. The conformance guest enters probes compiled for the machine through `ProbeDispatcher` and the hook points on all three ISAs: maps and rings against a model and under every processor at once, helper isolation, and each hook family of §27.3 with its own verified probe (`conformance/guest/Sources/GuestCases/ProbesNative.swift`, PR-047). `Probe.attach` over the native call context with Probe kernel objects (`tarwin-probe/probe-kernel`, PR-048 to PR-050): the signed image and its detached signature copied once and checked before use, maps built over pinned `Memory` objects in the manifest's shapes, detach on the object's destruction that waits for hits inside; behavior tests, a scale benchmark and an Embedded Swift gate for the three ISAs (not yet composed into the kernel image); probe text compiled with the kernel image's own forward-edge hardening flags (BTI/endbr64/Zicfilp landing pads, jump tables suppressed, a trap after a nonreturning call) with the linker proving every reached function begins with the architecture's landing pad from the machine code itself (PR-056). | The probe provider composed into the kernel image's call table with its `ProbeCallMachine` hooks (the trust store's device-key check, text sealing, memory-object pinning, `destroy`, `settle` and `reclaim` from the tick). A booted kernel image that constructs the observer and attaches armed filters; hook-site calls from the object and security paths. Architecture ports that map the helper vector, report the current helper frame and call `probeTrapResume` from their trap handlers (PR-045), the trampoline's shadow-stack paths run on aarch64 and x64 machines with GCS or CET on (the rv64 Zicfiss path now runs in S-mode on QEMU with the shadow pointer proven balanced across nine hundred trapped hits), backward-edge hardening evidence in the machine code and the stack protector, secure-element private-key operations and immutable loader composition. |
| §28 diagnostics | CPU-bound kernel trace-ring publication with Monotonic ordering and no overwrite of unconsumed records, self-describing page-aligned per-CPU ring regions shared with the trace service (untrusted tail, counted losses, single writer per ring) drained end to end to Perfetto packets, one emit function per §28.2 kernel event with scheduler, block and power events adapted from their packages, ordered exact enable/disable/sample kernel log lists with a one-comparison disabled hot path, one any-CPU kernel log writer over a self-describing ring region shared with the logger service (untrusted tail, counted losses, bounded writer wait), fixed no-syscall user trace records with zero-work disabled categories and canonical TUTR per-thread ring production and service consumption through composed thread/service boundaries (OB-099, OB-100), with LibTessera initializing the page-aligned canonical region and counting unrecorded events in the shared header the service reads, bounded all-CPU panic capture mirrored to the firmware error store where one exists (a bounded ACPI ERST instruction interpreter, the record framed as a CPER section, collected and cleared at the next boot; tested against a simulated store, not yet against firmware), panic log and trace tails read from the live rings (newest records of every CPU kept when cut), rings that keep their newest records while no service reads them (OB-073), panic-evidence validation requires the newest complete log-tail record to be the untruncated 56-byte panic-cause record and decodes that payload against the fixed cause diagnostic before recovery exports the bytes, tarboot remembers panic-record regions in UEFI variables with exactly non-volatile plus boot-services access and refuses runtime-reachable or volatile forms, the kernel log ring and trace rings composed into the bootable kernel image with stage log lines and context-switch, timer-interrupt and wake-up trace events on the scheduler's Monotonic clock (the wake emitted where the run queue accepts one, OB-087), a kernel fault on the aarch64 and rv64 QEMU machines leaving a panic record whose log tail ends in the panic's diagnostic and whose trace tail holds the run's context switches and interrupts, read back by the next boot (`boot-check.sh … observe`, OB-074), bounded commit-last user crash reports, counter ownership with split owned/system creation authority using the exact registered Debug resource, plus bounded frame-pointer/shadow-stack sampling records with explicit statistical-extension backends, source-bound Perfetto ring draining with monotonic timestamps/backpressure plus user category/name/flow/argument export; bounded commit-last panic TLV; standalone debug-stop/RSP inspection, memory/register control, and full kernel memory dumps written to a dump partition by polled NVMe, UFS (single-doorbell host controller interface, link raised to high speed, OB-067) and virtio-blk (MMIO and PCI) writers through a reserved work area (commit-last block format, read back and verified; run against models of the three devices, with every request failed in turn and power cut at every request, and on the aarch64, x64 and rv64 QEMU machines against QEMU's NVMe, virtio-blk and UFS devices, the disk images read back and compared on the host: `trace.debug-dump`, `conformance/check-dump-guest.sh`, OB-068); the debugger stub with processors as threads, an allocation-free all-processor stop that refuses a partial stop, and a polled 16550 serial transport (OB-069 to OB-071), run on the aarch64, x64 and rv64 QEMU machines with LLDB attached over a PCI serial port: every other processor interrupted and held with its registers while LLDB is connected, read and written by LLDB, resumed on detach, and stopped again by a breakpoint a processor ran into, by one step of one processor and by LLDB's interrupt byte (OB-083 to OB-086) (`trace.stop-all`, `conformance/check-stop-guest.sh`, OB-072); PerformanceSession kernel objects and the `PerformanceSession.create`, `start`, `read` and `stop` calls over the native call context (`tarwin-trace/counters/session-kernel`, OB-075 to OB-077: a thread or process handle for its owner, the registered `Debug` resource for the system, destruction that stops the session whoever closes the last handle, constant cost among 16,384 sessions; tested on a host machine with model counters, held to the kernel profile on the three targets, not yet composed into the kernel image); the debugger stub's software breakpoints, one-processor step and interrupt byte (`tarwin-trace/debug-image`, OB-078 to OB-082: a breakpoint table of constant cost at 65,536 breakpoints, memory shown without break instructions, x64 and aarch64 flag steps, rv64 successor decoding checked against instructions encoded from the manual, a step that leaves every other processor held; host tests with threads standing for processors, held to the kernel profile on the three targets, not yet run on a target). | The performance-session provider composed into the kernel image's call table with its machine hooks (`withCpuCounters`, `reapCountersElsewhere`, the `destroy` route, `settle` and `reclaim` from the tick), live PMU hooks, the remaining section 28.2 trace hooks (the image emits context switches, timer interrupts and wake-ups, the only events its paths reach so far), creation, mapping and thread association of user trace-ring Memory objects and their enable-bitmap pages; a logger and trace service reading the image's rings; panic capture on every CPU, firmware error store and warm reset; the polled dump writers composed into a kernel image (work area, register access and dump partition from boot; the conformance guest composes them itself and dumps memory it filled, not a kernel's), a UFS link raised to high speed on a controller that implements the power mode change (QEMU's does not), UFS controllers that need vendor link set-up; the debugger stub composed into a kernel image (the conformance guest composes it itself over processors that are counting, not over a scheduler), its network transport, a step of the stub's first processor (the guest's first processor polls the line and is not stepped), a non-maskable stop on aarch64 and rv64 (the guest's stop interrupt there is maskable), release image exclusion. |
| §32 limits | Individual domain tests and explicit limits on VM/vCPU/probe objects; cross-package conformance pins for handle, channel-message, default channel-queue, ring-entry, port-packet, timer, VM/vCPU and probe instruction/map boundaries, plus strict collection-bound machine evidence for every archived §32 boundary/one-beyond/cleanup/override obligation and the required concurrent-use, no-overcommit and concurrent-cleanup health fields; the [conformance guest](../conformance/guest/README.md) measures 18 of the 21 limits on aarch64, x64 and rv64 QEMU machines with four processors and its captures pass the adapter parser and the limit checker (`conformance/check-limits-guest.sh`). The same guest runs eight Objects and IPC cases on those machines (`objects.types-rights-signals` with the strict coverage prefix, `objects.handle-lifetime`, `ipc.channel`, `ipc.port`, `ipc.ring`, and `ipc.call`, `ipc.cancel` and `ipc.peer-death` on the kernel's one-processor run queue) against the kernel packages directly, not through a system-call boundary (`conformance/check-objects-ipc-guest.sh`), and eight Scheduling cases (`sched.fairness`, `sched.precedence-starvation`, `sched.deadline-admission-budget`, `sched.inheritance-donation`, `sched.work-interval`, `sched.heterogeneous-placement`, `sched.kernel-floating-point`, `sched.lazy-extended-vector`) that drive a processor's run queue on a simulated clock (`conformance/check-scheduling-guest.sh`), and the three Allocator cases (`allocator.type-isolation`, `allocator.zero-tag-quarantine`, `allocator.failure`) over the kernel's small-object arena (`conformance/check-allocator-guest.sh`), and the seven Memory cases (`memory.cow`, `memory.file`, `memory.compression-swap`, `memory.purge-jetsam`, `memory.large-pages`, `memory.tags`, `memory.sva`) over the memory-object space, compressor, swap ledger, pressure policy and shared-virtual-addressing table (`conformance/check-memory-guest.sh`), and thirteen Probes cases (`conformance/check-probes-guest.sh`): `probes.verifier-positive`, `probes.verifier-negative` and `probes.hooks` over the cost algebra, attach admission and hook points, and `probes.maps-and-rings`, `probes.helper-isolation` and the eight `probes.hook.*` keys by entering probes the probe compiler verified and linked for the machine through the kernel's dispatcher, helper entries and real maps (PR-047), and the two System calls cases (`syscall.valid-index`, `syscall.invalid-index`) through the kernel's dispatcher, providers and call context, where 14 of the 176 calls are composed and pass and the rest are reported `not-composed` (`conformance/check-syscalls-guest.sh`, scored against `conformance/syscall-boundary.tsv`). | Guest composition of the remaining 162 system calls; kernel mechanisms and guest cases for the NUMA-node, default-threads and mappings limits; every published limit, one past, policy override where specified, cleanup and concurrent use on each physical reference. |
| §29 updates and soft reboot | [tarwin-update](../tarwin-update/README.md): host tests cover signed-manifest, boot-set and delta verification before any change, rollback and Driver API refusals, delta application to the inactive slot's TRFS volume (real TRFS: the published snapshot mounts through the measured system mount with the signed root, a power cut at every write leaves the old or the new snapshot and a retry succeeds, anchor selection agrees with TRFS on damaged anchors), slot arming, the update service's resumable download (authenticated manifest first, signed sizes and digests bound every transfer, an interrupted transfer resumes without refetching, damaged artifacts refetched alone) and install-then-activate, the live-activation snapshot table (services and new processes on the new snapshot, running apps on the old one until release, retirement) and the soft-reboot sequence up to the trampoline with its Appendix A.1 block, PCR 12 ordering and slot-try consumption, and the reserved-memory layout, next-kernel memory map and x64 identity root (in parity with TarwinBoot's handoff reader and entry validator). On the hosted machine `TarwinUpdateHosted` composes the sequence with the architecture port's interrupt mask, CPU parking and jump, and a second machine on the same reset domain accepts the entry only when the block, the boot set, the kernel image and PCR 12 agree (UP-034). The hosted `boot.soft-reboot` conformance suite drives the production sequence end to end over hosted virtual CPUs: canonical boot-set and linked-kernel admission, PCR 12 measurement through the hosted TPM, termination, device and process quiesce, exact slot-try consumption, secondary-processor holding, handoff acceptance and services-budget accounting without firmware reset. `tests/SoftRebootProbe/run.sh` performs a soft reboot on QEMU for aarch64, x64 and rv64 through the reserved trampoline: the old kernel authenticates a signed manifest and the §6.3 boot-set archive in reserved memory with `PlatformTrainAuthority` (the verification `tarboot` performs, as kernel code), refuses a damaged copy, an unenrolled signer and a rolled-back set, and the new kernel checks its §6.6 entry state, block, PCR 12 log and parked second processor. PCR 11 and PCR 12 are extended through TarwinBoot's measured-root operation against a model TPM and replayed from the event log; live activation mounts through TRFS's measured system mount. The boot-set store on the EFI system partition (the paths `tarboot` opens) is tested on model media with a power cut at every write and flush; slot and DeviceKit stores are host models. The hosted `boot.rollback` conformance case drives production anti-rollback admission and confirmed-slot floor advancement through the secure-element mailbox over a hosted non-volatile counter: unconfirmed, unauthenticated or malformed slot state never moves it, an older image is refused and falls back after spending its tries, and the monotonic floor persists across a warm reset without decreasing. Train-release metadata emission requires complete manifest, signature and image object pairs for both slots in every edition, cross-checks each slot against its own archived boot-set pair and refuses missing, divergent or disagreeing slot-B objects. Boot-set composition and verification report the whole-archive BLAKE3-256 artifact identity carried by the detached TSG1 transcript. A train published by the release tool (`publishTrain`, UP-052) is downloaded over the HTTP source and installed by a device holding the previous image (the delta) and by one holding another image (the whole image), from either slot. Hosted publication directories and file-backed FAT volumes each admit one publisher/writer at a time under nonblocking exclusive tenancy (UP-077/UP-078). | Link against a hardware TPM and DeviceKit; run the §34.1 soft-reboot and update-without-reboot suites with real services and the three-second services budget on each ISA (the QEMU probe uses a model TPM, flat kernel images and ends at handoff acceptance). |
| §33 versioning | [Train changes](../TARWIN-CHANGES.md), generated names and boot revision. [tarwin-update](../tarwin-update/README.md) host tests cover the 52-train boot-block window (in parity with TarwinBoot's acceptance), the twelve-version Driver API window, train-and-table LibTessera admission, hypervisor-domain availability and a §33.6 check of the real change log, which `tarwin-changes-check` runs for a named train. | Train-matched native calls, Driver API twelve-month compatibility, authenticated TBIB history and hypervisor domain compatibility. |
| §34 suites and budgets | [Runnable collection and evidence checker](../conformance/README.md); binds a run to the full inventory, exact machine-readable test definitions (including every object type/right/signal and train-matched syscall valid/invalid obligation, machine-checked per-population object/syscall coverage rows, architecture-exact relocation-kind coverage rows, exact diagnostic-response health rows, the collection-bound continuous coverage-guided syscall/ring fuzzing contracts and strict health-prefix validation), machine-checked 10,000-cycle power evidence, strict hard-bound preemption trace evidence, exact unit-bound comparative and scalar-target performance rows, and SHA-256 of every planned result and capture; blocks missing records, architectures and failed budgets. `--qemu-suites` binds the complete functional catalog for aarch64, x64 and rv64 emulator inventories, with declared optional virtualization facilities, but without physical-machine or performance claims. `tarwin-host-suites` wires the subsystem tests that exist in this tree by owning package and filtered test target, rejects zero-test and skipped-test evidence, and records host-only development evidence. `tarwin-arch-hosted/conformance` executes registered section 34.1 cases on freshly booted hosted machines through production kernel packages, with a bounded 56-case core population and a separate 37-case extended population spanning devices, power, probes, deep limits and trace behavior; its captures use the acceptance outcome vocabulary under the unmistakable `tarwin-hosted` system identity and remain hosted development evidence. `platform-tests.sh` also runs the host unit suites of 28 driver packages (including virtio and tvgpu, with tvgpu's MosaicMetal cases conditional on Metal), 66 kernel primitive, platform and file-system packages, and 18 further nested kernel, KMetal driver-contract, TRFS-reference, reference-VMM and device-model packages; drivers/rtc, drivers/usb and the nested kmetal-driver address/fence packages remain outside that gate while their test graphs conflict with the train's macOS 26 floor. The same platform gate runs the TRFS namespace and volume core kernel-profile audit beside the other embedded kernel-profile gates for all three targets. The section 6 macOS host path builds the evaluator at Swift tools 6.2, uses portable awk plus complete LLVM inspection tools for all three entry-assembly architectures, and carries the compile-queue helper at its production relative place in fixture trees. The x64 context probes execute real IBPB/return-stack-fill process switches where enumerated, including the AVX-512 XSAVE form, with absent IBPB explicit non-evidence; the rv64 syscall-entry probe covers the full four-register result contract under QEMU with Zicfilp/Zicfiss; the aarch64 wired-interrupt probe boots software-injected edge wires and the PL031 level wire through production GIC distributor operations and exception entry; the x64 wired-interrupt probe exercises COM1 IRQ4 through live IOAPIC route programming, production interrupt entry and mask/unmask evidence; the x64 remapped-interrupt probe boots the same production entry path with VT-d interrupt remapping enabled, publishing a remappable IOAPIC route whose COM1 edge reaches the IRTE vector and x2APIC destination with mask-edge evidence on QEMU q35, and the aarch64 instruction-cache probe republishes line-crossing written instructions through exact cache maintenance; the NVMe QEMU fixture composes a second I/O queue pair and proves per-lane completion routing and device-wide flush ordering through both per-hardware-queue ring pairs; coverage-guided syscall dispatch fuzz seeds both terminal exits and rejects stops for nonterminal or refused calls; TVISA hosted parity covers memory-edge and port-I/O behavior. The x64 architectural counter probe and aarch64 retired-instruction meter are wired into the root gate, with whole-probe `NOT RUN` output accounted as missing harness evidence rather than a pass. | Trusted lab adapter, QEMU-suite conformance images composed from the current kernel subsystems, target-specific confidential-machine QEMU composition, deployed always-on coverage-guided fuzzers for both required surfaces on every ISA, approved physical reference inventory, immutable captures, separate sealed QEMU W0/W1 archives, W10 hardware form factors, all suites and ten trials on the same hardware with latest stable mainline Linux. |
| §35 diagnostics | A single exact semantic catalogue of every code with its area/number spelling, log category and mandated response, run-time reports carrying a subject and detail through the kernel log ring under the diagnostic's category and a response-derived level (with the mandatory cause for driver restart), adapters that log the device, bad-call-origin, panic, code-signature, writable-executable-mapping, missing-entitlement, footprint-limit and hypervisor-feature diagnostics their packages raise, owner package tests, and conformance definitions/health rows requiring each exact code's mandated response; the kernel-fault panic diagnostic captured on the aarch64 and rv64 QEMU machines: the kernel image logs it with the faulting PC and address, panics and resets, and the next boot finds it as the newest entry of the panic record's log tail (OB-074). | Capture each normative diagnostic **and** specified refusal, termination, restart or panic on the target; a printed label alone is not evidence. |
| §36 packaging / milestones | Reproducible TPK1 train package archives with end-to-end install-trust validation, canonical TRM1 metadata bound to both slots and all editions, carried FAT media and authenticated recovery-media staging/checking, deterministic raw FAT recovery volume images and protective-MBR/GPT one-ESP physical recovery disk images with exact byte validation, complete self-contained release layouts whose TRL1 format-version-2 inventory binds six artifacts including `recovery-disk.img` and whose validation byte-checks and reproduces both recovery image forms, canonical macOS ZIP64 transport archives and read-only uncompressed UDIF release disk images whose deterministic MBR-partitioned FAT payload carries exactly the six release artifacts followed by `release.trl`, with noncanonical transport, partition, filesystem and root-namespace bytes rejected before the extracted layout receives the same installation validation as `releasecheck`, served-mirror validation through the device's HTTP range transport, and canonical train-archive reconstruction from a served mirror under installation trust with exact metadata-bound size and SHA-256 evidence (`mirrorfetch`), and release bundles whose canonical TRB1 inventory binds the layout inventory and both macOS transport artifacts by size and SHA-256 as one family; packaging rules are portable library code, and the `tarwin-image-verify` command implementation is exercised directly against signed release fixtures for both single-image and boot-set authentication. The release command-line pipeline itself links and signs every boot-image role, composes the archive, attaches its detached proof and verifies archive authentication plus the embedded authentication of the kernel, init, DeviceKit manager, LibTessera and every policy-named driver through the tool processes, with only the kernel required to share the archive signer class; repeated archive composition and envelope attachment are byte-identical and refusals go to standard error with nonzero exit. No host build is a milestone exit. | W0 boot; W1–7 services; W8 guest boots; W9 three-ISA parity; W10 physical hardware; W11 Android windows; W12 performance. All exits unverified here. |
| §38 App. B | TW-001–023 in [Tarwin 1.0](../../tessera/roadmap/Tarwin.md); train-specific choices in [decisions](decisions.md). | Check implementation and measurements against each decision, without weakening isolation. |

### Landed evidence supplement: sequences 19105–19160

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed through sequence 19160
without changing the release-blocked status. Kios, Tessera user-interface,
Apple-framework compatibility, mirror infrastructure and other non-Tarwin
work in the same range is not listed. Documentation-only corrections are
folded only where they affect how evidence is read.

- Boot-chain and loader evidence: BO-150 now proves the randomly placed
  kernel heap allocator range disjoint from the measured kernel image's
  virtual extent before heap establishment is consumed, with adjacent ranges
  still valid and every refusal pre-machine. SE-103 adds the loader-kept
  BLAKE3 chaining-value table: filling hashes an image once into the complete
  inorder tree, while production proof extraction copies the canonical
  logarithmic sibling path without rereading or recompressing image bytes.
  rv64 first-user-thread admission now accepts the transparent 2 MiB/1 GiB
  leaf forms the memory composition may publish when proving the entry,
  stack, TCB and guard translations. These are host composition and package
  proofs, not a new firmware boot or signed userland launch.
- Boot artifact evidence: file-backed boot-set archive packing now installs
  through a same-directory temporary archive, validates the canonical bytes
  after synchronization and then performs one POSIX atomic rename followed
  by synchronization of the containing directory. A pack failure leaves no
  partial destination; `undurableArchive` is the distinct outcome in which
  replacement succeeded but durability of the new name is unproven. This is
  release/compose tooling evidence, not target boot acceptance.
- Memory evidence: demand-zero fill, copy-on-write/private-file copies,
  pager reads and pager write upgrades now execute through the virt fault
  director's backing-completion contract (MM-246), revalidating backing
  identity and class after admission, distinguishing free-frame exhaustion
  from corruption and publishing only the replacement frame or lease the
  memory owner actually produced. Compressed-pool victim-shard evacuation is
  now scheduled in the pressure maintenance pass after recompression
  (RC-027), with pool-wide victim selection at fixed directory/geometry cost
  and continuation only after a clean full-budget quantum. A test correction
  tightened exhaustion evidence so continuation is not claimed when victim
  work was already proved absent or blocked. These are host memory-composition
  proofs, not booted-kernel pressure evidence.
- Architecture and platform evidence: the aarch64 hardware dirty-state probe
  runs the production translation machinery on QEMU `-cpu max`: TCR_EL2 HA
  and HD are programmed, reads leave a clean dirty-tracked leaf clean, the
  first write completes while the walker publishes the exact dirty DBM
  encoding, and software can consume, invalidate, re-arm and observe a later
  write. The probe is wired into the root gate. It is QEMU page-table-walker
  evidence, not physical FEAT_HAFDBS acceptance.
- Nested-virtualization and reference-VMM evidence: rv64 nested stage-one
  translation now gates Svnapot, Svpbmt and Svrsw60t59b behind explicit
  control evidence (HV-037). Reserved encodings remain faults without their
  feature; with evidence the walker implements the architectural 64 KiB
  NAPOT shape, treats PBMT as metadata rather than physical-address or
  permission bits and ignores bits 60...59 as supervisor software state.
  Separately, KVM vCPU handle close is exact ownership (VM-080): close is
  refused while `KVM_RUN` owns the vCPU and, once successful, stale or racing
  handles cannot enter it. These are model/host-backend ownership proofs,
  not hardware nested-virtualization acceptance.
- Hosted conformance evidence: the hosted runner now has a separate
  thirty-seven-case extended population covering device DMA/interrupts,
  restart-under-load, hot-plug removal, power, probe verifier/hook behavior,
  deep exact limits and implemented trace cases. Its strict execution and
  envelope validation share the core script's common harness, and the root
  macOS gate invokes both core and extended drivers. `trace.debug-dump` also
  has a hosted production-polled-NVMe composition over the machine's NVMe
  controller and IOMMU, byte-checking the committed dump and proving DMA
  confinement to the work area; it is registered in the hosted driver but is
  deliberately not one of the thirty-seven recurring extended-gate cases.
  All of this remains `tarwin-hosted` development evidence, never native or
  reference-ISA acceptance.
- Device, storage and network evidence: USB mass storage now exposes write
  zero only when the unit positively reports WRITE SAME support. The command
  sends exactly one zero pattern block however long the range is, honors the
  reported block ceiling, chooses WRITE SAME (10) or (16) by capability and
  never replays an ambiguous command; the A.4 block service advertises and
  executes it without payload vectors. tarwin-net completes the MpPipe
  fixed-memory conversion at the session object itself (NET-129): keys,
  role, checksum decision, nonce draws, withdrawal history and live records
  freeze into fixed owner words at pipe creation, so wire-driven session
  state cannot grow behind the memory contract. These are simulation/package
  proofs, not physical USB-device or remote MPTCP-peer interoperability
  results.
- Packaging evidence: TRB1 release-family inventories now bind a macOS
  release bundle's layout inventory and both transport artifacts (UP-080).
  The fixed record names train, security version and target system root plus
  the size and SHA-256 of `release/release.trl`, `release.zip` and
  `release.dmg` in contract order, with a trailing digest of the record;
  bundle validation rejects substituted, mixed-family, foreign or wrongly
  sized/digested members before accepting the family. TRB1 is transport
  inventory evidence only; installation trust still comes solely from the
  signed train and recovery boot set inside `release/`.
- Lifecycle evidence: footprint-violation enforcement now rereads the
  current footprint and lifecycle publication order under one live-generation
  epoch, then validates that order again after job accounting. A retry passed
  by a newer memory or external publication is superseded rather than treated
  as resolution or jetsam refusal, and enforcement is requeued for the newest
  level state. This closes a wrong-process/wrong-level accounting race in
  lifecycle host tests; it is not target memory-pressure acceptance.
- Harness evidence: CI object-cache reuse is now keyed by fingerprints of
  the normative build/test/release-product commands, so cache widening can
  share package generations but not objects compiled under different
  validation flags or commands. `KernelServiceTables` and
  `KernelServiceLocal` ownership annotations keep the IPC kernel's
  allocation-free compile/profile evidence accurate. These are evidence
  hygiene and compile-profile facts, not additional machine behavior.

### Landed evidence supplement: sequences 19053–19104

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after sequence 19052
without changing the release-blocked status. Documentation-only folds,
Tessera user-interface work, Apple-framework compatibility work under
`kios/` and non-Tarwin framework or infrastructure work in the same
sequence range are not listed as implementation evidence. Test-only
corrections are folded only where they change what the evidence proves.

- Boot-chain evidence: the early-boot composition now admits the kernel
  image's exact measured physical extent even though TBIB revision 1 carries
  only its base (BO-149). Admission rewalks the same pinned memory-map bytes,
  requires complete piecewise reserved-memory coverage, refuses usable-memory
  or other-owner overlap and is one-shot. The aarch64 and rv64 direct startup
  drives require their physical entry inside that half-open extent before any
  CPU_ON or `hart_start` doorbell; x64 still enters through the separately
  admitted copied trampoline page. This closes direct-entry substitution
  evidence in host composition tests; it is not a new firmware boot result.
- Loader and code-signing evidence: `tarwin-security` now has allocation-free
  BLAKE3-256 stream, chunk-proof and page-proof verification (SE-102). The
  tree proof is canonical, logarithmic in the image and exact about final
  chunk geometry; `blake3VerifyPage` is the page-in composition the loader's
  `CodeImagePager` calls. Process-image installation also proves the pinned
  provider resources, loader inputs and operation outputs disjoint before an
  image is adopted, so rollback cannot leave aliased or half-owned image
  memory, and the provider keeps the page-index chaining values available for
  later verification. The initial user-thread admission gate now requires
  complete process-main-thread initializers, the process system-call range,
  the fixed-type architecture entry in the same authenticated immutable ELF,
  and an independent final protection plan whose exact reservation page makes
  the entry present, readable and executable. These are host-validated loader
  and security facts; they do not yet constitute a complete signed userland
  launch on a booted kernel.
- Architecture and platform evidence: x64 optional-machine evidence is now
  machine-wide rather than a single-CPU claim. CPUID/XSAVE evidence is
  intersected across CPUs, the common AVX10 version is the lower version and
  instruction, vector-length, control and security features survive only on
  every CPU; the live processor-admission probe exercises that publication
  through fixed CPUID rows rather than accidental register layout. On aarch64
  QEMU the generic-watchdog probe runs the production SBSA watchdog driver
  against the emulated `sbsa-gwdt`: exact identification and initial state,
  revision-one timeout programming, enable readback, one refresh for one new
  dispatch, first-stage timeout evidence and refusal to service after the
  warning are observed on the device model. These remain QEMU/host probes,
  not physical CPU or watchdog acceptance.
- Kernel primitive and compile-profile evidence: kcore's raw and ticket spin
  locks are exercised under real host-thread contention, the ticket lock's
  FIFO admission order is proven, and sequence-lock readers never validate a
  torn coupled publication. The sleeping reader-writer lock's exclusive-owner
  handoff now requires the prior owner token to be retired while the active
  writer bit still excludes successors; acquisition publishes the token with
  an expected-zero compare-exchange and misuse panics rather than hiding the
  ordering bug. `TarwinIPCKernel` sources now state the unsafe invariants and
  any-context annotations needed for the package's allocation-free Embedded
  Swift compile and section 8.1 profile gate on the three kernel targets.
  These are concurrency-unit and compile/profile proofs, not linked-kernel or
  scheduler acceptance evidence.
- Device, input and storage evidence: the ACPI embedded-controller package
  now owns validated ECDT boot resources. `ECBootController` uses the exact
  command/data registers exclusively for the bounded early byte protocol,
  polls events before an event line exists and `finish()` ends that ownership
  before the namespace driver starts so a stale attachment cannot interleave
  commands. DeviceKit's hot-plug boundary now closes a whole batch (DV-166):
  an unfinished removal makes registry publication inert, the final driver
  answer retires supervision, applies the DeviceRoot mirror plan, installs
  stable-identity override policy before first match and only then emits
  parent-first probes; malformed addition policy fails closed without
  trapping already-removed hardware. The usb-serial driver covers Prolific's
  two- and four-port PL2533/PL2543/PL2565 bridges with per-port interface
  requests, vendor UART reset at open and direct rates to 24 Mbit/s, against
  the bridge simulation rather than hardware. PS/2 mixed typing/Consumer-key
  holds are now behaviorally pinned without changing the DV-167 report
  contract already documented. TRFS block composition admits exact device
  geometry before creating a partition view: the logical block must divide
  the 4 KiB TRFS sector, zoned media is refused because anchors and reserved
  extents are rewritten in place, capacity arithmetic is confined to the
  partition and a trailing fractional sector is not volume bytes. All remain
  host/simulation or composition evidence unless a QEMU row is named.
- GPU user-mode queue evidence: `KMetalUserRing` implements one endpoint of
  the section 22.8 rules 3–7 transport; a user-mode queue pairs two such
  serialized single-producer/single-consumer fixed rings in charged shared
  memory. Geometry is trusted negotiated state rather
  than parsed from writable ring memory; positions never wrap, complete slots
  are copied before release publication, peer positions are acquired and
  copied into private memory before validation, a full valid ring is definite
  backpressure, and regression, external rewrite or impossible positions
  latch transport corruption for lane-owner quarantine/drain. The ring itself
  allocates nothing, makes no kernel call and does not ring a doorbell or
  raise an interrupt. This is host-tested transport behavior, not a hardware
  family queue or native GPU acceptance result.
- Power, energy and macOS integration evidence: frequency control now has a
  write-observing boundary (PW-161). Accepted control-point frequencies are
  joined to energy accounting per CPU; in a shared-write cluster the writer
  observes the register write and other members observe the newest accepted
  shared frequency on their own apply passes, while a mismatched CPU fails
  accounting rather than charging the wrong run. The hosted scheduler
  composition can install `EnergyAccountingMachine` only with both the
  per-CPU run book and validated machine-wide energy model, forwarding plain
  scheduler behavior unchanged when no complete adapter exists. On macOS the
  central power host owns proactive IOKit assertions: hosted-machine
  continuity may prevent automatic user-idle system sleep and active scanout
  may prevent user-idle display dimming, without blocking lid close,
  explicit user sleep, low-battery sleep or thermal sleep. These are energy
  accounting and host power-policy integration facts, not physical power
  endurance or native frequency hardware evidence.
- Network evidence: the multipath pipe finishes its fixed-owner-memory
  conversion for wire-order control and address-echo queues (NET-128).
  Control events are typed fixed memory, ADD_ADDR echoes are bounded and
  deduplicated, echo publication drops an obligation only after a subflow
  accepts it, and input admission reserves control/echo capacity before
  destructively consuming peer control evidence. A full pipe is therefore
  composition backpressure rather than silent loss, reordering or growth;
  fast-close and infinite fallback end address operation and clear stale
  echoes. The evidence is package behavior plus allocation-free compilation,
  not production kernel composition or a remote-peer interoperability result.
- Debugger diagnostic evidence: mutation through the remote debug stub is
  gated by OB-125 memory-map evidence (OB-131). With a valid map, byte writes
  and breakpoint insertion outside wholly covering `ram` are refused before
  the first mutation; breakpoint clearing remains ungated so planted bytes
  can always be restored, holes, ROM/flash, straddles and wraps refuse, and
  contiguous RAM coverage is exact. Without a valid map the machine's own
  accessors remain authoritative. This improves fail-closed diagnostic
  behavior but is still host/protocol evidence rather than a live
  cross-machine debug acceptance gate.
- Hosted user-mode evidence: the recurring hosted kernel conformance driver
  expanded from the previously documented twenty-seven cases to fifty-six
  fresh hosted kernel compositions at sequence 19081. The population now
  covers object enforcement, the IPC channel/port/ring/call/cancellation and
  peer-death cases, syscall dispatch origin and user-copy fault isolation,
  implemented scheduling and time behavior, memory, allocator, loader and
  security behavior populations, the boot/update behavior set and exact CPU
  limits, with a strict index and one capture per key. Separately,
  `HostProcess` can install a borrowed task-exception send right during
  `posix_spawn` itself, in the `EXCEPTION_DEFAULT` plus
  `MACH_EXCEPTION_CODES`/`ARM_THREAD_STATE64` form served by
  `HostExceptionPort`, so user code cannot fault before the handler exists;
  the launch benchmark includes this form beside unrelated live processes.
  Both remain `tarwin-hosted` development evidence, not native acceptance or
  a complete verified guest application launch path.
- Release packaging and CI evidence: macOS transport materialization now
  closes the return path from `release.zip` or `release.dmg` to an installed
  release layout. The materialization commands decode into a private sibling,
  enforce the same canonical transport checks as the read-only validators,
  authenticate the exact tree under installation trust, synchronize it and
  rename it only after success; malformed or unauthentic input leaves no
  operator-visible output. Linux release validation now requires a dynamic
  ELF to carry exactly the platform's standard program interpreter
  (`/lib64/ld-linux-x86-64.so.2` or `/lib/ld-linux-aarch64.so.1`), refuses
  toolchain, foreign, duplicate, malformed or unreported interpreter evidence
  and rejects a binary with dynamic dependencies but no interpreter. Hosted
  boot-set verification and staging also stream member digests and the
  whole-archive identity digest through bounded bulk extents when the source
  exposes them, feeding tarboot's incremental BLAKE3 proof instead of making
  one source call per byte; a non-bulk source keeps the exact byte-at-a-time
  path, while a short or failed bulk read is refusal evidence rather than a
  substitute digest. These are artifact-validation facts, not proof that a
  release booted.
- Harness evidence: the root integration gate now fails closed when a Swift
  test command exits green but produces no non-skipped test-case execution
  evidence in XCTest or xUnit accounting. A successful build or an entirely
  skipped suite can no longer count as a passed host gate; missing execution
  accounting is harness breakage of that gate. This strengthens evidence
  hygiene without adding a runtime verdict.

### Landed evidence supplement: sequences 19035–19052

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after sequence 19034
without changing the release-blocked status. Documentation-only folds,
Tessera user-interface work, Apple-framework compatibility work under
`kios/` and non-Tarwin framework or infrastructure work in the same
sequence range are not listed as implementation evidence. Test-only
corrections are folded only where they change what the evidence proves.

- Boot-image evidence: TIRA archive validation now requires member payload
  extents to be independent members in the same bytewise order as the sorted
  directory. Holes remain inert padding, but a shared byte, an overlapping
  extent or a later directory entry whose payload moves backwards is not a
  valid archive even when every directory field is otherwise consistent.
  This is a host-validated fail-closed artifact rule for boot-set assembly
  and consumption; it does not add a new boot result.
- Nested-hypervisor evidence: the rv64 nested stage-one translation
  description carries explicit Zicfiss shadow-stack exposure in control bit
  18, with higher bits still reserved. Without that evidence the
  write-without-read leaf encoding remains reserved. With it, the 4 KiB
  leaf `R=0/W=1/X=0` encoding is shadow-stack memory rather than ordinary
  write permission: ordinary reads are legal, ordinary writes and
  instruction fetches fault, and TVISA still has no shadow-stack store form.
  The walker evidence covers exact permission, reserved-encoding and
  accessed/dirty behavior in the nested translation model, not a hardware
  rv64 shadow-stack execution.
- Hosted conformance evidence: the recurring hosted kernel conformance gate
  expanded from nine to twenty-seven fresh hosted kernel compositions. Its
  population now spans object type/right/signal enforcement and handle
  lifetime, the IPC channel, port, ring, call, cancellation and peer-death
  cases, syscall dispatch-origin and user-copy fault isolation, scheduling
  precedence, fairness and inheritance donation, clock-page and timer-deadline
  behavior, memory copy-on-write, file mappings and tags, loader image and
  page integrity, security CPU admission, the A/B fallback, rollback,
  recovery, soft-reboot and live-update behavior set, and exact CPU limits.
  The host-suite registry requires the strict index plus one capture per key.
  This is broader `tarwin-hosted` development evidence, still not native or
  reference-ISA acceptance.
- Input-device evidence: the PS/2 keyboard decoder now reports scan-code-set-2
  extended multimedia, browser and application keys as fifteen independent
  HID Consumer controls, and sleep and wake as HID System controls, while
  retaining the existing Keyboard/Keypad power, mute and volume usages.
  Several extended controls can be held with typing or with one another
  because each has its own report bit. The evidence is behavioral report
  decoding against the HID descriptor in host tests; it is not physical
  keyboard or operating-system input-stack evidence.
- Hosted user-mode process evidence: `HostProcess` is now the exact child
  launch beneath hosted tasks. It uses `posix_spawn` with no inherited file
  descriptors, an empty environment and a clean signal mask and dispositions,
  starts suspended by default, requires a borrowed bootstrap send right so a
  child cannot silently enter the parent's bootstrap namespace, lets the
  owner register the process-exit edge before resumption, reaps without
  blocking, caches the exact exit or terminating-signal status once, refuses
  externally reaped process numbers and kills plus reaps an unreaped child
  when its owner is destroyed. A benchmark compares launch cost beside zero
  and sixteen unrelated live processes. The same change makes Mach receives
  reserve the format-zero security trailer even when no audit trailer is
  requested, so an empty message fits exactly rather than failing as too
  large. These are hosted macOS process-supervision facts, not proof of the
  complete guest application launch path.
- Reference-VMM network evidence: virtio-net now implements the TCP/IPv6 and
  ECN offload families exactly in both directions. `GUEST_TSO6`, `GUEST_ECN`
  and `HOST_ECN` are separate features; receive TSO depends on receive
  checksum, receive ECN depends on at least one receive TSO family, host ECN
  depends on at least one host TSO family, and feature negotiation refuses a
  request missing any dependency before `FEATURES_OK` is accepted. A large
  TCP packet is given to the guest whole only for its negotiated IP family;
  an ECN-marked large packet is whole only with the receive ECN feature and
  is otherwise divided into ordinary segments whose IP headers preserve the
  marks. The virtio header carries the ECN bit beside the TCP/IPv4 or
  TCP/IPv6 GSO type, and host-side ECN segmentation descriptions are accepted
  only when negotiated. The KVM TAP composition uses the host ECN form
  because its TAP path segments marked large sends byte-exactly; the
  user-mode NAT still does not carry IPv6 or prove ECN propagation. This is
  device-model host-test evidence, not a new Linux-guest or physical-network
  acceptance result.
- Harness and CI evidence: continuous-integration object-cache namespaces now
  carry a fingerprint of the workflow's normative compile and test steps as a
  distinct `workflowCacheKey` in primary, restore-probe, fallback and save
  keys for both package and release-product matrices. Package-generation
  fallbacks may still widen across package generations, but they cannot widen
  across objects compiled under different validation semantics; unrelated
  workflow or artifact-plumbing edits no longer needlessly cold-build every
  package. This strengthens evidence hygiene without itself adding a boot,
  conformance or performance verdict.

### Landed evidence supplement: sequences 19022–19034

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after sequence 19021
without changing the release-blocked status. Documentation-only folds,
Tessera user-interface work, Apple-framework compatibility work under
`kios/` and non-Tarwin framework or infrastructure work in the same
sequence range are not listed as implementation evidence. Test-only
corrections are folded only where they change what the evidence proves.

- Boot, architecture, image and loader evidence: link-closure resolution
  and installation now prove ownership of the module table's pinned record
  backing as part of the closure memory contract. The caller supplies the
  exact backing buffer with which `ImageModuleTable` was initialized because
  the table keeps that storage private; resolution and withdrawal prove it
  disjoint from the closure images, dependency order, import-start input,
  flat import words, handles, order marks, immutable image file/section/name
  bytes and install evidence before the first write or placement. Overlap
  is malformed input rather than a partial resolution, rollback or module
  write, and the loader-memory embedded probe carries the same ownership
  boundary. rv64 live-translation probe evidence now measures ASID width at
  the exact Bare-satp boot state before translation is first enabled,
  records width-plus-one in direct-mapped RAM, restores zero and fences the
  trial, then requires the same width after translation is live. Zero can
  only mean the boot measurement never ran, so boot admission and later
  scheduler setup cannot silently disagree about ASID discovery. These are
  host, embedded-compile and QEMU probe facts, not physical-hardware
  acceptance.
- Memory evidence: measured reclamation and virt-joined background
  LZ4-to-zstd recompression now compose as one serialized pressure-thread
  maintenance turn. When the pass clock opens an epoch, the resident and
  compressed aging join runs exactly once inside the measured reclamation
  pass before availability is snapshotted, and victim-ordered recompression
  consumes that same aging report after reclamation rather than halving
  ages a second time. A clean full conversion quantum still continues on a
  later turn, but continuation caused by spent conversion budget performs
  victim work without inventing another aging epoch; the recompression
  scheduler and clock mutation remain owned by the maintenance state. The
  independent recompression entry point remains intact, every quantum is
  bounded, scratch is reused only after the measured pass has returned, and
  no step sleeps, allocates or re-enters the memory owner.
- Hosted macOS power evidence: `MacPowerHost.assertions` centralizes the
  process's proactive IOKit power assertions for the hosted machine. While
  policy requires continuity, `.userIdleSystemSleep` prevents automatic
  user-idle system sleep and `.userIdleDisplaySleep` prevents user-idle
  display dimming while scanout is active; neither assertion prevents lid
  close, explicit user sleep, low-battery sleep or thermal sleep. State
  changes are idempotent rather than churning assertions, acquisition is
  all-or-nothing, release failure keeps the exact assertion identifier
  tracked for a later retry, `stop()` releases every owned assertion, and
  transition cost is scale-tested without retained history. This is hosted
  power-policy integration evidence, not physical battery or thermal
  endurance evidence.
- Harness and CI evidence: continuous-integration object-cache keys now
  include the workflow object's own fingerprint because the workflow defines
  the compile and test invocations. Objects built under earlier validation
  flags therefore cannot be restored as exact same-input evidence after a
  workflow-flag change, and the workflow-shape check refuses matrix cache
  keys that omit this input. Unrelated workflow edits deliberately cost one
  cache generation, which is the safe direction for an input this broad.
  This strengthens CI evidence hygiene but does not itself add a boot,
  conformance or performance verdict.

### Landed evidence supplement: sequences 18996–19021

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after sequence 18995
without changing the release-blocked status. Documentation-only folds,
Tessera user-interface work, Apple-framework compatibility work under
`kios/` and non-Tarwin framework or infrastructure work in the same
sequence range are not listed as implementation evidence. Test-only
corrections are folded only where they change what the evidence proves.

- Boot, architecture, image and loader evidence: the loader now gates user
  process entry on completed loading. `UserProcessEntry` admission hands the
  kernel the initial user thread's exact program counter, bootstrap-channel
  argument, the startup ABI's fixed `_tarwin_process_start` type tag of
  section 11.2 and LibTessera's registered system-call interval only after
  the whole closure checks pass: the entry names the process's loaded
  executable rather than a framework, every emitted process-main-thread
  initializer has been consumed through the caller's initializer contract,
  the section 10.1 system-call range is registered, and the executable entry
  is the valid aligned tagged local landing pad of the authenticated image
  bytes landing in a present readable executable page of the final protection
  plan. Each refusal is its own exact case, and the loader-core embedded gate
  and its process-image probe carry the composition. This is host-side
  admission evidence, not a booted user process.
- Hypervisor and virtualization evidence: the x64 MMIO access decoder now
  covers the exact scalar and vector MOV family, decoding XMM/YMM vector
  moves from the stopped vCPU's instruction bytes with their real widths,
  the VEX encoding's lane-zeroing-to-vector-length semantics distinguished
  from XMM-lane-only zeroing, and vector registers reported in a dedicated
  register numbering so a vector access never carries general-purpose
  register state. Section 23.7 guest-side paravirtual directed hints are
  implemented for all three architectures: exactly one validated TS-196
  detection result is turned into the architecture register operands of the
  host contract (x64 `rax`/`rcx`/`rbx`, aarch64 SMCCC `x0`/`x1`, rv64 SBI
  `a7`/`a6`/`a0`), no facility is probed speculatively, unavailable and
  invalid-CPU evidence stay deliberately distinct so scheduler ownership
  evidence naming a CPU outside the machine never silently becomes a spin
  hint, and a nonzero completion is preserved as refusal evidence with no
  retry by this layer. Performance tests measure the hint composition's
  bounded cost. These are host-composition facts with no physical-vCPU
  claim.
- Memory and translation evidence: aarch64 stage-one translation now
  implements direct dirty-state tracking. The composition owns the TCR_EL2
  hardware-dirty-update bit beside the access-flag bit, the DBM/AP[2] leaf
  encodings are exact (DBM is never a stand-alone dirty bit; clearing it is
  how software makes a read-only leaf the dirty writable encoding), the
  software half of a dirty-state write fault performs exactly the transition
  the walker performs when hardware update is active — every other access,
  cause or leaf state is zero evidence — and the first-publication encoding
  of a writable ordinary-memory leaf is fixed. Permission-indirection
  composition keeps dirty tracking exact under the guarded layout.
- Device and driver evidence: DeviceKit matches hot-plugged hardware
  additions. After the DeviceRoot mirror commits the hardware records, the
  addition boundary turns exactly the live additions into lifecycle
  supervision and their first probe actions, emitting one exact disposition
  row per planned addition in the reconciliation plan's parent-first order:
  probe started with its post-override candidate count, correctly unmatched
  nodes staying Discovered under the supervisor's one section 6.3 Notice,
  idempotent re-discovery inert, uncommitted additions never matched, and
  registry insertion-state corruption or a refused insertion-to-Matching
  edge fail-closed rather than guessed or divergently supervised.
- Packaging and release evidence: canonical train-package reconstruction
  from a served mirror (`mirrorfetch`) now cross-checks the exact edition
  inventory against the authenticated staging tree itself. Size and digest
  of every image edition — including the whole-image edition decoded from
  the authenticated slot-A manifests, with delta base roots in byte order —
  must be exactly what the authenticated objects carry, so metadata that
  misdescribes how a device selects or verifies an edition fails as
  metadata mismatch even when the whole-archive digest check would still
  bind; an unwritable output parent is its own refusal. The release CI
  validation filters resolve lexically, keeping the release workflow's gate
  selection exact. These are host-side packaging facts.
- Harness evidence: the root integration gate (`platform-tests.sh`) writes
  a machine-readable verdict report when `TARWIN_VERDICT_REPORT` names a
  file: tab-separated text (never JSON) recording the run verdict, exact
  executed/skipped/deselected/failed counts and one row per verdict record,
  so CI no longer parses interleaved human diagnostics. A run whose verdict
  accounting cannot be written records only `run harness-error` and fails
  closed rather than letting automation read a missing or truncated report
  as green; gate deselection remains visible in the accounting so a scoped
  run never reads as a full one. The block QoS lifecycle consumer — the
  narrow leaf joining lifecycle policy publication to the block
  process-ceiling projection — is now compiled in the kernel embedded gate,
  so the lifecycle/QoS integration edge is held to the freestanding
  allocation-free compile evidence of its dependencies rather than only the
  host build. The hosted task host validates guest execution addresses
  before touching a Mach thread (TA-027): a created thread's entry PC,
  initial stack pointer and TLS/TCB must name bytes in the task window
  below the gate page, and `setThreadState` applies the same confinement to
  replacement state, so the host-specific executor can never point a real
  Mach thread outside the hosted task's address envelope even though
  authoritative mapping policy remains the kernel's. A measured-boot test
  correction makes missing handoff publication exact failure evidence: the
  exclusivity check now records the missing publication after the inout
  event access has ended rather than never reporting it from inside the
  closure, so a silent handoff can no longer pass as exclusive.

### Landed evidence supplement: sequences 18947–18995

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after sequence 18946
without changing the release-blocked status. Documentation-only folds,
Tessera user-interface work and non-Tarwin framework work in the same
sequence range are not listed as implementation evidence. Test-only
corrections are folded only where they change what the evidence proves.

- Boot, architecture, image and loader evidence: rv64 hart entry now treats
  user pointer masking as firmware-inherited machine state that Tarwin never
  exposes. The entry assembly clears `senvcfg.PMM` to the architecturally
  always legal disabled value and proves the WARL field accepted zero before
  user execution can be published; the user-mode-entry probe starts from
  firmware with masking enabled and executes first entry, syscall return,
  trap-frame/tp/SSP transitions and integer, floating-point and vector state
  preservation with that disablement in force. x64 vector publication is
  closed as machine evidence rather than a target-name guess: AVX10 shares
  the AVX-512 ZMM/opmask switch image, `x64.avx10_2` requires version-2
  evidence together with the x64.v4 closure, the extended AVX-512 subsets
  and the complete wide-vector XSAVE state, and machine-wide intersection
  drops the publication when any independent row is partial or malformed.
  Boot-set member digest verification keeps tarboot's exact BLAKE3 semantics
  but uses bounded bulk extents when the hosted archive source supports them:
  up to 1 MiB is copied and appended to the same incremental digest stream at
  a time, a short or failed bulk read is mismatch evidence, and byte-at-a-time
  sources keep the original exact fallback. Whole-closure linkage validation
  now has scale evidence over dependency-chain closures: every validation
  still produces the exact dependency-first plan, while measured normalized
  cost remains bounded as closure size grows because write scratch is bounded
  by the largest single image rather than their sum. These are host and QEMU probe facts,
  not firmware or physical-hardware acceptance.
- Memory, task, scheduler and platform primitive evidence: retired process
  generations carry an exact pending-memory-teardown count (TA-026), so the
  lifecycle worker cannot report idle while a dead generation still owns
  address-space memory merely because the release was accepted into the
  memory manager's later settle path; completion before retirement is
  balanced and cannot recycle the record early. Background recompression
  maintenance now distinguishes counted aging epochs from continuation owed
  by a full conversion quantum. Aging still precedes victim selection, but a
  clean quantum that spent its whole 32-owner budget continues on the next
  serialized pressure-thread turn without waiting for another aging epoch;
  failure, blockage, missing pool storage or proven victim exhaustion stops
  immediate repetition, and there is never an unbounded maintenance loop.
  Hosted switch measurement is nested so the section 12.11 target meter's
  switch endpoint is completion of the incoming thread accounting open rather
  than register restoration alone, charging that accounting half of the
  switch to the measured cost. KCore now exposes exact little- and
  big-endian fixed-width byte access beside its bit, atomic and collection
  primitives, with behavioral tests for the exact byte order. Lifecycle QoS
  fanout publication has scale evidence at 4,096 live process projections
  through 160,000 apply/remove iterations measured in 20,000-operation
  batches: one publication remains a function of the policy and fixed bucket
  links rather than scanning projection population or publication history. None of this changes the memory,
  lifecycle or scheduler acceptance boundaries.
- Power evidence: frequency actuation now exposes the exact hardware-write
  boundary energy accounting needs (PW-161). Write-observing forms of
  `ClusterFrequencyActuator.requestFrequency` and `applyPending` invoke a
  non-escaping observer once for each accepted hardware write after the
  actuator records it; request publication without a write, an
  already-current register and a refusal report nothing.
  `KernelFrequencyComposition` threads that boundary through policy ceilings,
  thermal programming and pending application, with
  `EnergyAccountingMachine.frequencyChanged` as the intended bounded hook.
  This closes the old-rate interval at the machine transition rather than at
  request publication, but no physical frequency or energy endurance result
  is implied.
- Diagnostics evidence: exact debugger stop causes are processor-owned
  (OB-130). A breakpoint or watchpoint cause is reported with its address
  only for the processor the architecture names as raising it; processors
  merely frozen by stop-all answer as generic debug halts, an unowned exact
  cause on a multiprocessor target is suppressed rather than copied onto a
  thread, and the machine-wide halt answer carries no invented owner. This
  keeps asynchronous notification and later `qThreadStopInfo` evidence the
  same without manufacturing a trap on every CPU.
- Hosted user-mode and conformance evidence: the hosted conformance
  inventory now includes the section 32 virtual-machine population and
  per-machine vCPU limits through tarwin-hv's production admission paths.
  The cases admit exact boundary populations, refuse the sixty-fifth virtual
  machine or 513th vCPU as population evidence rather than authority or
  feature failure, prove cleanup and readmission, and exercise simultaneous
  owners on separate hosted processors. They remain `tarwin-hosted`
  development evidence, never reference-ISA acceptance. The root integration
  gate now executes the hosted kernel conformance driver as well as the
  conformance package tests: it builds the real runner through the compile
  queue, boots one fresh hosted machine per cross-suite smoke case across
  objects/IPC, syscall dispatch, scheduling, memory, loader integrity,
  security admission, boot fallback and exact limits, and validates the
  driver-owned evidence envelope of every boot.
- Device, input and reference-VMM evidence: macOS HID now has a separate
  indirect multitouch trackpad device rather than confusing contacts with
  pointer emulation. Ten fixed slots preserve contact identity, phase,
  confidence and resting-contact semantics in normalized surface
  coordinates; macOS's upward indirect Y axis is inverted into Tarwin's
  top-down digitizer direction, an end or cancellation first emits one
  tip-up snapshot in the contact's old slot, excess simultaneous contacts are
  ignored, focus loss clears every slot and emits one empty snapshot, and
  pressure or contact size are not invented because public AppKit does not
  supply them. Offline
  evidence exercises translator snapshots and scanout responder forwarding
  separately; public AppKit has no indirect-touch posting or `NSTouch`
  initializer, so only real trackpad hardware can produce the object-level
  end-to-end stream. USB4 tunnel establishment now includes DisplayPort:
  the downstream video path uses HopID 9 and the downstream/upstream AUX
  paths HopID 8, intermediate HopIDs remain distinct from other tunnels on
  a lane, video is programmed without flow control at priority 1 and AUX
  with flow control at priority 2, establishment performs the OUT adapter's
  bounded connection-manager handshake, exchanges local capabilities into
  remote-capability registers and enables video and AUX at both ends.
  Explicit DP IN/OUT pairing is available so several display sources are
  not confused; removal clears the IN-end hot-plug state, disables both
  ends, drops the three paths and returns their HopIDs, and failure leaves
  nothing programmed in force. This is simulation-backed control-channel
  evidence; DisplayPort bandwidth-allocation mode, display-policy pairing
  and activation remain absent. The virtio-net TAP segmentation tests are
  now sized to the link MTU, keeping the already documented TCP/IPv4 and
  TCP/IPv6 large-send evidence about real link behavior rather than an
  accidental fixture size.
- Embedded-compile and harness evidence: the memory-kernel embedded gate now
  compiles `TarwinMMVirt` in dependency order before `TarwinMMReclaim` and
  the profile-held `TarwinMemoryKernel` for all three targets, and the IPC
  kernel gate compiles `TarwinIPCKernel` and the kernel modules it joins as
  allocation-free Embedded Swift while additionally holding `TarwinIPCKernel`
  itself to the section 8.1 kernel profile. These are compile/profile facts,
  not a linked kernel or boot. The root gate's embedded-script provisioner
  now materializes a complete tool bin from the harness-resolved Embedded
  toolchain and exports `EMBEDDED_SWIFTC` to probes in both queued and
  unqueued modes, so a host whose default compiler is embedded-capable no
  longer loses probe evidence merely because the operator did not set the
  variable. The aarch64/x64/rv64 deadline, clock and virtualization-header
  probes therefore stand under their own equipment verdicts rather than
  inside the W1 composition's stricter operator-named-toolchain conditional;
  W1 still genuinely requires that operator-named swift.org toolchain. These
  are harness wiring corrections, not new machine contracts.

### Landed evidence supplement: sequences 18863–18946

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds, generic Cairn/swiftq/GitHub infrastructure, Tessera user-interface
work and non-Tarwin framework work in the same sequence range are not listed
as implementation evidence. Release automation is included only where it
changes Tarwin release-validation evidence.

- Boot, architecture and image-trust evidence: tarboot's control-transfer
  gate now refuses a measured handoff whose boot-information block has no
  nonzero boot-entropy seed or no nonempty measured-boot event-log extent,
  however the proof token was produced; the x64 and rv64 transfer tests prove
  refusal before the transfer boundary even when the cross-train structural
  reader accepts the block. W1 firmware-measurement verification has scale
  evidence over a log with 8,192 filler events: admission remains a constant
  number of linear passes rather than a rescan per event or digest. x64
  AVX10.2 admission decodes the extended AVX-512 subset evidence and exact
  wide-vector XSAVE closure, preserves every subset through machine-wide
  intersection and refuses partial or malformed rows. Loader dependency
  extraction now uses generation-tagged dependency marks: repeated imports are
  suppressed exactly within one dependent and never across dependents, while
  measured planning cost stays linear in the closure plus the canonical edge
  sort rather than clearing closure-sized bitsets per dependent. Canonical
  revocation members now have a write-nothing production boundary that
  validates whole canonical identifier and serial inputs, strict ordering, output length and
  disjointness before writing bytes that the installation-time reader accepts
  (SE-101). These are host/package evidence, not firmware or hardware boot
  acceptance.
- Processor-publication evidence: BO-147 closes the remaining substitution
  hole after BO-145. The composition records the immutable inventory extent,
  mutable startup-state extent and internal proof of the exact controller its
  one secondary-startup drive consumed; publication of a multiprocessor
  population requires the presented controller to be that same evidence. A
  replacement controller over equal firmware identities, different backing
  memory or reconstructed memory is pre-write
  `secondaryStartupControllerEvidenceMismatch` evidence rather than authority
  to publish. A post-drive value copy sharing the backing evidence remains
  valid, and boot-processor-only publication still needs no drive.
- Memory, execution, IPC and network mechanism evidence: fault settlement
  now reports whether the publication really reached the translation tables,
  and the reverse translation index cancels rather than commits consumer
  relations for stale publications that correctly fault again, including
  repeated retries through a one-record index without reservation leakage.
  `PageFaultPublication` has the public construction its cross-module
  composition requires. The virt-joined measured pressure pass composes the
  reclamation skeleton with the real purge, clean-file eviction, compression
  and swap mechanisms in revocation-first order: aging precedes availability,
  availability uses exact incremental cardinalities where they exist and
  bounded volatile-object means evidence where no honest page cardinality
  exists, and every rung dispatch shares only pass-local revocation cursor
  state. Tessera service error replies are copied into completions only when
  the structured error satisfies the exact wire contract, including implied
  flags and the detail shape of its code. MPTCP per-subflow reset, MP_FAIL,
  removal-probe and address-id facts join the already fixed pending
  first-transmission table as fixed owner memory rather than lazily grown
  dictionaries (NET-127). `KernelMutex` adaptive spinning can consume exact
  paravirtual owner-preemption evidence and issue at most one directed yield before
  rechecking the owner word or entering the ordinary FIFO sleeping queue
  (SY-050). KCore bit scans, endian reads, fixed-ring empty behavior and
  `kernelMix64` now have behavioral parity pins. None of this is native
  acceptance evidence.
- Hosted user-mode evidence: the hosted event queue has manual user
  completion edges on macOS (`EVFILT_USER`) and Linux (`eventfd`); signalling
  wakes a waiter without a message, pending signals coalesce, delivery resets
  the edge, cancellation and non-user tokens are refused, and registration,
  signal, delivery and cancellation are benchmarked beside unrelated
  registrations. The delivery identity correction keeps the macOS edge on
  `EVFILT_USER` rather than another descriptor flavor. Hosted scheduler
  composition now pins bounded CPU-evacuation scan storage at boot, so a
  hotplug evacuation pass has a composition-selected width independent of
  machine or queue population. These remain hosted development facts.
- Hosted conformance evidence: `integration.hosted-kernel-conformance` is
  now an end-to-end host-suite row. It builds the real
  `tarwin-hosted-conformance` executable through the compile queue, boots
  nine fresh hosted kernel compositions across objects/IPC, syscall dispatch,
  scheduling, memory, loader integrity, security admission, boot fallback and
  exact limits, then validates and publishes the strict index plus one
  capture per key. The loader judge initialization fix makes the hosted
  loader cases pin the first cryptographically verified root correctly. The
  supplemental `hosted.syscall.*` row remains outside acceptance
  traceability, and every row is hosted development evidence rather than
  three-ISA acceptance.
- Device, storage and power evidence: ACPI `_PSS`/`_PSD` evidence now forms
  `ClusterFrequencyActuator` tables with exact domain, shared-state-slice,
  coordination and no-cluster rules, validated before output writes and
  measured from 64 to 4,096 CPUs (PW-160). PCIe Advanced Error Reporting
  enumeration recognizes the version-one capability in the trusted extended
  capability scan, rejects duplicates, malformed blocks and reserved bits,
  protects the owned registers from raw driver writes and publishes exact
  per-function facts; the reporter rereads the fixed registers under
  serialized configuration access, rejects non-completion or reserved-bit
  evidence, acknowledges only the validated captured status bits RW1C-exact,
  verifies readback and leaves newer bits for a later sample. Hardware
  root-error interrupt delivery, ECRC/header-log policy and recovery callbacks
  remain composition obligations. USB audio now walks mixer controls on the
  stream path as well as feature units, with the simulated headset answering
  matrix-control addresses exactly; revision 3, compressed formats and DSP
  offload remain absent. `PolledUSBStorage` is a dependency-free panic/dump
  writer, not a second runtime storage stack: after the running system is
  dead it resets an xHCI controller, claims firmware ownership, enumerates
  only a directly attached Bulk-Only mass-storage device on a root port and
  writes whole blocks with WRITE(10)/WRITE(16) plus SYNCHRONIZE CACHE in a
  fixed caller-supplied work area, with bounded waits and fail-closed unknown
  writes; high-speed and SuperSpeed simulation includes warm-reset recovery
  of an untrained link and ring wraparound. The virtio-input driver validates
  both queue directions against QEMU's independent virtio-keyboard model,
  including a QMP-injected KEY_A press/release and a whole LED record; status
  completion lengths are consumed-byte counts and are discarded rather than
  interpreted as input. These are simulation, package and QEMU evidence, not
  physical-device acceptance.
- Reference-VMM network evidence: the KVM-hosted machine can attach its
  virtio-net device to a Linux TAP interface selected by `--net tap` and
  `--tap <ifname>`; bridge membership, addressing, routing and firewall policy stay
  outside tvmm with the host administrator. Large TCP/IPv4 and TCP/IPv6
  transmits that cannot truthfully cross an Ethernet link whole are segmented
  with corrected per-version headers and checksums; fragmented, encrypted or
  indeterminate shapes are not segmented. This is host-backend behavior, not
  a Tarwin-native network acceptance gate.
- Update, packaging and release-validation evidence: hosted train
  publication directories admit one publisher at a time through a
  nonblocking exclusive directory lock (UP-077), and mutable file-backed FAT
  publication volumes or devices admit one writer at a time through the same
  whole-medium exclusion before mounting writable (UP-078). `mirrorfetch`
  reconstructs the canonical train package archive from the object payload
  tree a mirror serves: metadata is fetched from the release prefix, every
  object of both slots and every edition is fetched through the device's
  HTTP range transport, the assembled publication authenticates under
  installation trust before output, and the reproduced archive must exactly
  match the metadata's bound size and SHA-256. Output is atomic and a failed
  reconstruction leaves none. Repository release automation also has a
  push/pull-request smoke that uses the real planner to plan every currently
  source-containable registered Linux release when manifests, mirror
  boundaries, validation sources or vetted plugin inputs change; MeshScale's
  remote-dependency registration is an explicit deferral, not a silent pass.
  This is planner and artifact-reproduction evidence, not boot acceptance.
- Harness accounting evidence: x64 conformance compile gates now route real
  Swift, assembler and linker work through the machine-wide compile queue
  while resolving standard tools away from harness queue shims so admission
  does not nest. The x64 architectural counter probe and aarch64
  retired-instruction meter are wired into `platform-tests.sh`; common probe
  accounting records a whole-probe `<probe>: NOT RUN` boundary as missing
  harness evidence while preserving partial optional-feature `NOT RUN` lines
  after positive evidence. These are wiring and missing-evidence corrections,
  not new machine contracts.

### Landed evidence supplement: sequences 18820–18862

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. The prior supplement
already folded Tarwin-as-guest hypervisor detection (TS-196) even though its
changeset landed inside this sequence range, so that evidence is not repeated.
Documentation-only folds, public-mirror work, generic Cairn/swiftq/GitHub
infrastructure and non-Tarwin framework work in the same sequence range are
not listed as implementation evidence.

- Architecture and power evidence: rv64 idle waiting now has validated
  wake-word objects above the Zawrs store-wait primitives. An
  `Rv64IdleWakeWord` is the first doubleword of a naturally aligned,
  exclusively owned 64-byte reservation block in canonical kernel memory;
  the remaining bytes stay unused so an unrelated write cannot end a wait
  early, the word is a wrapping generation counter, signaling is an ordered
  atomic advance rather than an ordinary store, and the wait primitive
  refuses invalid blocks or entry with supervisor interrupts unmasked. The
  zeroing initializer publishes a new block while the adopting initializer
  proves the same layout without resetting a generation other harts may be
  waiting on. The rv64 inter-processor interrupt probe now includes a hart
  waiting in this protocol and waking when the word is signaled. This is
  architecture-package and QEMU probe evidence, not physical-power or
  hardware acceptance.
- Hosted platform evidence: the macOS hosted platform implements XNU work
  intervals over real host workloop primitives with exact start/update/
  finish ordering, malformed-interval and cancellation refusal, permanent
  cancellation and destruction cancellation; Linux construction fails closed
  rather than pretending a thread attribute is a work interval. Host
  benchmarks print start, update and finish progress reporting beside
  unrelated live workgroups as evidence that the path does not scan the
  process's other registrations. This is macOS user-mode scheduler-hint
  evidence, not native scheduler acceptance.
- Storage evidence: server-mounted volumes now carry the composing system's
  maximum file size exactly as kernel-native TRFS mounts do. Concatenated
  positional scatter writes preflight the whole range, appends preflight the
  serialized end of the file, and resize, allocation and clone operations are
  refused across that ceiling before a wire request can publish a prefix.
  `KernelFileContext` also implements the Appendix A.3 argument-tail copy
  both namespace and file-I/O contexts require through the call machine's
  fault-recoverable unprivileged-user accessor, rather than depending on a
  provider default that is fail-closed for every tail. These are host and
  package-composition facts, not target filesystem acceptance.
- Loader scale evidence: closure resolution is now measured over exact
  dependency-chain resolve/withdraw cycles at 16 and 64 frameworks. Every
  cycle must resolve exactly and withdraw every module; the measured
  per-image cost at the larger closure remains bounded against the smaller
  closure, giving host scale evidence that section 7.2 step 3 does not
  rescan the closure per image or per import. This is a package benchmark,
  not the section 34 performance gate.
- macOS hosted input evidence: the Mac HID scale benchmarks now prove the
  input-ring push/pop round trip, overflow drops, pointer, keyboard, tablet,
  gesture and consumer-control translation, and malformed-frame rejection
  keep constant cost after hundreds of thousands of operations. The evidence
  covers scans, allocation and compaction appearing with input history; it
  remains hosted driver evidence rather than physical-input acceptance.
- USB audio evidence: stream routing now walks selector units instead of
  stopping the terminal path. A stream names the pin its terminal enters on,
  revision-2 clock selectors name the pin reaching the stream clock, and
  bring-up switches every selector on the path before publishing endpoints;
  a device that refuses selection still comes up because no later host
  action would make that path audible. The revision-1/revision-2 simulated
  headset exercises selected playback and capture paths and selection
  stalls. This is device-simulation evidence, not physical USB-audio
  acceptance.
- Boot-set authentication evidence: `tarwin-image-verify --boot-set
  --signature` no longer lets a valid whole-archive signature vouch by
  itself for every native member. After tarboot's detached TSG1 archive
  authentication, the tool authenticates the kernel through tarboot's
  production kernel-image boundary and authenticates init, the DeviceKit
  manager, LibTessera and every policy-named driver through the loader's
  production native-image boundary, reporting each member's enrolled signer
  class. A signed production boot-set artifact therefore cannot carry an
  unsigned, revoked, unenrolled or malformed non-kernel image merely because
  the archive signature covers its bytes; only the kernel is required to
  share the boot-set signer class (BO-052), and the canonical configuration
  is admitted under the archive signer class. Without `--signature` the
  result remains internal artifact evidence rather than boot authority. This
  is host artifact-verification evidence, not a firmware boot.
- Hosted loader conformance evidence: the section 34.1 Loader and code
  signing keys `loader.relocations`, `loader.image-integrity`,
  `loader.page-integrity`, `loader.expiry-revocation`,
  `loader.train-target` and `loader.trust-state` now execute on freshly
  booted hosted Tarwin machines over the production TarwinLoader admission,
  page-in verification, relocation and trust-state machinery. The cases use
  the loader interoperability boot set's signed aarch64 initial-process
  fixture, pin trust from its cryptographically verified chain, and use the
  hosted machine's pointer-signing mechanism where section 7.3 requires
  storage-form signing. `SuiteExecutionTests` executes all six keys, so the
  macOS hosted-conformance package gate includes them; their captures remain
  hosted user-mode evidence and never native aarch64/x64/rv64 acceptance.
- Hosted I/O evidence: the hosted preflight's media-exclusion proof is now
  image-scoped. While the first kernel holds its data image, a concurrent
  boot of the same image must fail with the media-lock error and a
  concurrent boot of an independent data image must succeed. The pair of
  outcomes excludes the weaker interpretation that the hosted composition
  merely permits one kernel per process. This remains macOS development
  evidence, not guest application I/O or native storage acceptance.
- Lifecycle identity evidence: TA-025 retires a lifecycle record whose
  32-bit generation is exhausted rather than recycling the slot. Once
  generation `.max` is recycled the slot never reenters the free chain, so
  no later process can make a stale generationed token valid again; the
  capacity cost is exact and local to that slot. This closes the
  wrong-process death-attribution and accounting class that generation wrap
  would reintroduce, and is host package evidence rather than a booted
  lifecycle conformance capture.
- Harness evidence repairs in the range are not new behavior: startup-channel
  tests now verify moved startup handles arrive as the same object, boot-set
  overlap tests pin per-fixture copies rather than sharing mutable fixture
  bytes, the panic-recovery build repair restores the existing evidence
  build, and TarwinObject kernel compile gates route compiler invocations
  through the machine-wide queue. These strengthen or preserve the evidence
  already recorded without moving any release boundary.

### Landed evidence supplement: sequences 18789–18819

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds, public-mirror work, Cairn infrastructure work and non-Tarwin framework
work in the same sequence range are not listed as implementation evidence.

- Boot and measured-boot evidence: the admitted measured-boot pinning is now
  bound against every boot write transition (BO-146, copied centrally). The
  composition records both pinned extents — the event log and the boot-set
  bytes — at the one successful verification, and all four write-validation
  sites (publication, inventory parse, inventory establishment and
  startup-state scratch) refuse overlap as exact pre-write
  `OverlapsEventLog`/`OverlapsBootSet` evidence, so a later boot-chain write
  can no longer destroy the measurement authority the machine was verified
  over. tarboot kernel handoffs now require entropy and measured-log
  evidence: the post-exit Appendix A.1 handoff for an installed measured
  kernel is published only as a proof-carrying preparation
  (`PreparedMeasuredKernelHandoff` in tarboot) whose writer serialized and
  validated the exact TBIB and memory map it returns, with
  secondary-processor hold evidence required for publication and the
  architecture entry path still owing cache maintenance, final register
  state and the control transfer. These are boot-composition facts, not
  linked-kernel boot evidence.
- Boot-chain IPC evidence: kernel-started services' startup writes are now
  object-identified (`BootStartupObjects` in tarwin-ipc/services). The boot
  object's capability directory is the explicit boundary between the two
  representations the boot chain speaks: `BootWiring` and `BootServiceTable`
  name kernel object identifiers because registration, discovery and death
  attribution are about object identity, while a channel write moves salted
  handle names out of a source handle table. The composition registers the
  object pointer and narrowed rights for each KOID its wiring may pass, the
  transport mints a fresh staging-table capability per entry while reserving
  the write, and the channel consumes those staging names exactly once, so
  an endpoint's exactly-once consumption releases the kernel's reference
  without a hidden directory reference keeping the end alive. Lookup and
  registration each walk one hash chain whose cost does not grow with
  unrelated registrations. These are package-composition facts, not
  native-boot evidence.
- Machine-boundary and architecture evidence: the x64 ACPI system-reset
  probe is wired into the root gate and integrated into `platform-tests.sh`,
  completing the terminal-power matrix beside the aarch64 PSCI and rv64 SBI
  probes: checksum-valid RSDP, root-table and FADT discovery, wrong-space
  refusal, scalar-image inspection and the validated terminal system-I/O
  port write all execute on QEMU's q35 machine, with the pass marker
  immediately before the write plus QEMU's clean `-no-reboot` exit as the
  positive machine evidence and absent firmware reset-register evidence as
  the probe's own bounded NOT RUN boundary. The x64 probe harnesses'
  toolchain invocations now go through the compile queue, a harness
  discipline change rather than new machine evidence. These are QEMU
  machine-boundary facts, not physical-processor acceptance.
- Diagnostics and recovery evidence: panic and kernel-dump evidence is now
  streamed and validated exactly before collection, export and rendering
  (PN-068 through PN-074, copied centrally). `readPanicEvidence` is the
  panic record's one no-allocation streaming reader: it validates the
  committed record and every complete log and trace tail before invoking a
  consumer, emits exactly one typed CPU value per CPU in CPU order, proves
  each trace item's CPU position from its tail's end and decodes the
  terminal log-tail record's canonical `PanicCause`, requiring its panic
  code to map to the same §35 diagnostic as the record's fixed cause
  section. Exact validation lives in tarwin-trace beside the formats; the
  recovery boot-diagnostic source accepts a previous kernel's panic record
  or kernel dump only when that proof validates it whole — corrupt, torn or
  unreadable dumps are absent evidence — while exporting exactly the
  committed bytes, and `tarwin-panic-inspect` renders one canonical
  line-oriented report in reader order with no partial diagnosis on invalid
  evidence. The hosted panic composition uses the hosted platform's real
  persistent error store rather than a second test firmware model. These
  are host-side and hosted-composition facts, not target-captured §35
  diagnostic evidence beyond what the table records.
- Memory evidence: the kernel memory space exposes serialized fault lookups
  (`faultLookup` in tarwin-mm/memory-kernel): one snapshot joins mapping,
  protection, backing and epoch evidence describing the same instant, which
  is the input the virtual-memory coordinator plans from, with package tests
  over demand-zero and backed mappings. This is a package-composition fact,
  not native memory-management acceptance.
- Execution and hosted-composition evidence: the hosted kernel CPU entry
  state is isolated into its own composition (`KernelEntry` in
  tarwin-sched/hosted): per sections 6.7 and 8.4 a CPU has entropy, pointer
  keys and the execution controls of section 5 before it runs kernel code,
  its per-CPU base names one fixed cache-line-aligned block whose first
  variable is the logical processor number, and the entry record is evidence
  boot can compare with the machine's own state rather than a substitute for
  the CPU's rendezvous write. This is macOS user-mode development evidence,
  not native scheduler acceptance.
- Time evidence: Tarwin-as-guest paravirtual timekeeping lands in
  tarwin-time (TS-193 through TS-196, copied centrally). Guest-side
  hypervisor detection (`ParavirtualHypervisor` with the guest ABI numbers
  in `ParavirtualGuestABI`) is bounded, allocation-free and probed once at
  boot: x64 requires CPUID leaf 1's hypervisor bit, recognizes Tarwin's
  signature at the architecture base and scans the bounded KVM-compatible
  interface range for a signature whose maximum leaf covers the feature
  leaf; aarch64 requires SMCCC 1.1 and proves PV_TIME through architecture
  discovery plus the PV_TIME query, with kick/yield only when the Tarwin
  vendor UID matches; rv64 interprets exactly the probed SBI STA and Tarwin
  extensions once VS-mode already proves virtualization, with absence of
  evidence selecting architectural or spin fallbacks rather than probing
  records or calls anyway. Section 23.7's guest-side paravirtual clock is
  read as a consistent copy of the x64 pvclock record — an even nonzero
  version surviving both payload barriers, a nonzero multiplier and an
  in-range shift, anything else being no-evidence to retry rather than a
  manufactured sample — with the pure conversion using the format's exact
  modular fixed-point arithmetic including wrapping deltas at the anchor;
  steal-time records of all three architectures (the x64 64-byte record,
  Arm DEN0057A paravirtualized time and the SBI steal-time accounting
  record) are read with each format's exact sequence discipline, and
  `StealTimeAccrual` charges only the publication delta bounded by each
  interval with the unconsumed remainder of a coarse publication carried
  into later intervals exactly, so stolen time is charged to no thread and
  `ran` plus `stolen` always sums to the elapsed interval. These are
  package-level facts with host tests, not guest-boot evidence on a
  hypervisor machine.

### Landed evidence supplement: sequences 18716–18788

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds, public-mirror work, Cairn infrastructure work and non-Tarwin framework
work in the same sequence range are not listed as implementation evidence.

- Security and update evidence: attestation-statement issuance now proves
  transcript and quote storage disjoint before writing the first transcript
  byte (SE-099, copied centrally), so an overlap refusal no longer emits
  most of a transcript and failure behavior no longer depends on storage
  layout. DICE attestation issuance is write-nothing on every failure
  rather than only on overlap (SE-100, copied centrally): the one fallible
  signature step is ordered into the signature's canonical trailing
  position before any infallible key, count, header or certificate copy,
  and key derivation refuses a wrong-length CDI before any output byte
  exists, so a malformed argument, overlapping input or unusable CDI leaves
  every output byte unchanged. Train-publication withdrawal classifies a
  train edition name without following symbolic links (UP-076, copied
  centrally): only a genuine directory is recursively withdrawn, a file or
  symbolic link at an edition name is foreign damage that refuses the
  publication, and a later begin can never write signed train objects
  through a link into foreign namespace.
- Boot, loader and memory evidence: tarboot firmware-table backing no
  longer treats attributeless conventional memory or memory-mapped I/O as
  firmware-table evidence (BO-083): conventional memory is the unallocated
  pool however it is attributed, and MMIO is not memory at all, so bytes
  found in either are never firmware's own table evidence, matching the
  log-view type allowlist. The process image installer's exact
  memory-ownership proof is finished across the closure-load path, so the
  mutation-disable and refusal boundaries recorded in the previous
  supplement cover the remaining image-placement form. The kernel memory
  space composes reverse translation indexing
  (`VirtTranslationReverseIndex` in tarwin-mm/memory-kernel) beside the
  shared virtual-memory reverse index machinery, with package tests over
  the composed space. These are composition facts, not linked-kernel boot
  evidence.
- Machine-boundary and architecture evidence: the x64 system-reset probe
  image is now proved scalar, extending the probe's retained vector/x87
  scan evidence while remaining package-level evidence rather than a
  root-gate verdict. rv64 gains Zawrs store-wait primitives
  (`TarwinArchRv64/StoreWait.swift`) checked by package tests and exercised
  in the architecture's inter-processor-interrupt probe and entry-assembly
  audit. These are QEMU machine-boundary facts, not physical-processor
  acceptance.
- Execution and hosted-composition evidence: the hosted kernel composition
  now composes exact CPU entry state (`KernelEntry` in tarwin-sched/hosted)
  into secondary boot rather than leaving entry state implicit. The hosted
  macOS platform implements XNU work intervals over the host's workloop
  primitives, with host benchmarks beside the hosted tests; this is macOS
  user-mode development evidence, not native scheduler acceptance. The
  LibTessera target probe's memory-mapping coverage corrections keep the
  W^X, split-unmap, floor-hint, query and accounting evidence aligned with
  the implementation they exercise. These are hosted user-mode facts, not
  native boot evidence.
- Job, lifecycle and synchronization evidence: a lifecycle worker round
  reports remaining work as the exact end-of-round state of every drain
  chain, reread through constant-time chain-head predicates after memory
  settle, rather than the moment each drain finished (TA-024, copied
  centrally); a footprint violation whose termination publication is linked
  only after that round's termination drain therefore keeps the worker from
  reporting idle, so the dead process's scheduler and I/O projection
  removal runs before recycling. This is host composition evidence.
- Hypervisor evidence: nested TVISA speculation residue is attributed to
  inner principals. The nested engine derives each inner run's principal
  from the outer identity and the inner address space (translation mode,
  stage-one configuration and root), keyed so one inner guest keeps one
  principal across entries while distinct address spaces are distinct
  principals; residue an inner vCPU leaves in the CPU's buffers and
  predictor is therefore visible to its hypervisor rather than invisible
  under the outer guest's identity.
- Device, power and input evidence: DeviceKit hot-unplug removal ownership
  is committed in the manager runtime, removal and supervisor planes, with
  typed removal-commitment tests. Devicetree frequency formation
  (`deviceTreeFrequencyClusters`, PW-159 copied centrally) forms the fixed
  tables `ClusterFrequencyActuator` takes: CPUs naming an `opp-shared`
  table join one conservatively coordinated `.everyCPU` cluster, a table
  without `opp-shared` gives each CPU its own cluster over the same copied
  control-point slice, control points are compacted once per used table
  rather than once per CPU, and a level-less table is left undriven rather
  than given an invented control; formation is two linear passes over
  caller-pinned scratch, validated whole before any output write, measured
  proportional from 64 to 4,096 CPUs. The macOS HID capture driver drives
  physical keyboard LEDs, with a compile repair of that evidence landing in
  the same range. These are host and firmware-description facts, not
  physical-device acceptance.
- Network evidence: the multipath pipe's pending first-transmission
  assignments are converted to fixed creation memory (`MpPending` in
  tarwin-net) beside the send-schedule and receive-plane fixed memory
  already recorded, with the scheduler, data and hosted-pipe planes and
  the kernel-profile audit updated together.
- Image and packaging evidence: boot-image staging compares the staged
  kernel member through bounded bulk extents rather than byte-at-a-time
  reads, keeping the comparison exact over the member extent. Release CI's
  macOS release bundles are validated atomically as one release family:
  `releasebundle` stages the authenticated layout and produces both
  transports from it below a private sibling, synchronized and renamed only
  when all three outputs are complete, and `releasebundlecheck` validates
  the layout exactly as `releasecheck` and then both transports end to end,
  requiring each transport's authenticated release report to equal the
  layout's report exactly, so a valid transport from a different release
  fails closed beside the wrong layout. Neither transport revalidates the
  just-staged layout from scratch during production; their object copies
  still recompute and enforce the authenticated inventory digests. These
  are packaging-composition facts, not release acceptance.
- Validation and harness evidence: the platform integration gate fails
  closed when its own gate accounting breaks rather than treating an
  accounting loss as evidence; the duplicated hosted conformance loop is
  dropped from the Darwin gate so each hosted row is recorded once. CI now
  rejects validation-skipping trigger filters and prevents conditional
  validation skips, so a workflow change cannot silently narrow the
  validation surface. These are harness facts; they move no requirement
  row.

### Landed evidence supplement: sequences 18649–18715

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds, public-mirror work, Cairn infrastructure work and non-Tarwin framework
work in the same sequence range are not listed as implementation evidence.

- Boot, processor, loader and memory evidence: processor publication of a
  multi-processor population now requires the composition's own secondary
  startup drive (BO-145, copied centrally). Scratch that merely reads
  kernel-entered is no longer accepted when the composition never consumed
  its one drive attempt, so raw drives and substitute issue closures cannot
  bypass mechanism, trampoline or entry-point proofs. The process image
  installer now proves exact memory ownership before mutation: overlapping
  pinned slots, TLS layout or page-frame memory disables mutation until the
  exact extents are restored, image resources aliasing the installer frame
  are refused before a slot or hold is consumed, and closure-batch input
  overlapping rollback scratch is malformed before placement. The embedded
  loader probe now specializes the process code-fault composition as well,
  so that path is compile-proved allocation-free. These are composition and
  freestanding-compile facts, not linked-kernel boot evidence.
- Machine-boundary evidence: the x64 system-reset probe now compiles only
  its measured production dependency closure, discovers checksum-valid ACPI
  firmware tables, feeds the exact FADT reset register to the production
  system-I/O primitive, proves wrong-space refusal before the terminal write
  and scans the booted image for retained vector or x87 register use before
  executing the validated q35 reset write in QEMU. The probe remains package
  evidence rather than a root-gate verdict. aarch64's instruction-meter probe
  executes discovery below the watchdog reservation, exact kernel-only event
  programming, kernel counting, user-mode exclusion and the stopped-counter
  guarantee; precise icount is required because QEMU's adaptive mode does not
  implement the architected instruction-retirement event. These are QEMU
  machine-boundary facts, not physical-processor acceptance.
- Execution, synchronization and job-policy evidence: address-queue bucket
  gates now share the wrapping-ticket FIFO mechanism of the kernel spinlock
  (SY-049, copied centrally), removing starvation of an earlier bucket waiter
  by a continuous stream of wake, timeout, cancellation or requeue operations
  while preserving requeue nesting and lock-order discipline. Realtime-cap
  tightening remains monotonic in a job's own stored cap even when an ancestor
  tightening currently masks it (JT-011, copied centrally); only a first cap
  compares with the ancestry-effective ceiling, and reset to inheritance is
  still refused. The LibTessera target probe now covers W^X refusals, partial
  unmaps that split mappings, floor-hint placement of mappings and
  reservations in the ordinary region, query records for fixed mappings and
  reservations, and commit/decommit accounting. TVISA parity now also proves
  that a masked pending interrupt makes wait-for-interrupt complete as a
  no-op while remaining pending, rather than stopping the vCPU.
- Hypervisor evidence: KVM repeated string port I/O is exposed to the tvmm
  device lane as scalar port transactions. KVM still owns the architectural
  memory and register iteration, but each element is serviced in turn and the
  guest is re-entered only after the last completion; malformed packed
  buffers are bad-state evidence. Redirecting a CPU by writing program state
  now abandons any pending scalar string-I/O completion as well as ordinary
  pending loads, so a stale completion cannot be applied to the redirected
  instruction stream.
- Device, storage and power evidence: the macOS power host now observes the
  root power domain's vetoable idle-sleep question, non-abortable will-sleep,
  early power-on, completed power-on and idle-sleep cancellation, publishes
  exact service frames and acknowledges power messages without scanning
  notification history. DeviceKit removal diagnostics gain DV-164 (copied
  centrally): exact outstanding-request counts indexed by live node produce
  exactly one typed DK-0050 removal record with exact node attribution, while
  unknown or post-removal reports are inert and diagnostic payloads carry
  their normative codes in the type. TRFS lookup-walk tests now cover input
  grant refusal before publication and output refusal mid-walk withdrawing
  the already granted input stage. `pinctrl-single` decodes GPIO-range tuples
  in firmware order and refuses malformed ranges rather than guessing. USB
  CCID now drives character-exchange readers itself: T=0 procedure bytes,
  T=1 framing, protocol negotiation, waiting-time extension, resend and
  suspend/resume behavior are implemented host-side over readers that know
  no protocol, with out-of-turn cards refused rather than guessed.
- Network evidence: the multipath pipe receive plane joins the send plane in
  fixed creation memory (NET-125, copied centrally). One creation-sized
  out-of-order byte ring and 32 run words hold reassembly state, adoption
  narrows the position-indexed window inside that memory before input,
  ordered and held bytes are both charged against the session ReceiveBuffer,
  and mappings outside the adopted window drop whole for retransmission
  rather than silently widening fixed memory.
- Diagnostics evidence: `tarwin-dump-inspect` now inspects committed kernel
  memory dumps on a host (OB-128, copied centrally). It validates the copied
  image whole with the canonical writer-side readers before rendering the
  architecture, boot context and exact physical extents, and copies or hex
  renders memory only inside one extent; a corrupted header, table or payload
  byte yields no partial diagnosis. The panic inspector hex renderer compile
  repair restores that existing evidence without changing its contract.
- Hosted user-mode evidence: the hosted I/O preflight now requires a second
  concurrent boot of the same data image to be refused while the first kernel
  holds it, before continuing through warm remount persistence and damaged
  anchor refusal. This is macOS media-exclusion development evidence, not
  native storage acceptance.
- Validation and release evidence: syscall and IPC embedded compile gates
  route their compiler work through `swiftq`; rv64 compile-queue shims are
  machine-checked for direct admissions, selected-tool reuse, no nested queue
  admission and no silent unqueued fallback. The root integration gate now
  wires the lifecycle embedded compile gate and the rv64 compile-queue
  boundary explicitly. CI action-pin enforcement was repaired, mirror CI
  checkouts use immutable commits, and object-cache probes/restores are
  explicitly non-normative: cache corruption or service failure cannot
  red-mark a sound revision, while a cold rebuild remains the evidence.
  Boot-set verification now uses bounded bulk file reads when copying
  authenticated native-image member extents into contiguous ELF-verification
  storage; the copy remains only the member extent and truncation refuses the
  artifact rather than producing evidence over substitute bytes.

### Landed evidence supplement: sequences 18573–18648

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds, public-mirror and Cairn infrastructure work, and non-Tarwin framework
work in the same sequence range are not listed as implementation evidence.

- Boot, processor and memory evidence: device page requests that need an
  ordinary frame now wait through the same reclamation ladder as processor
  faults rather than failing immediately. The device context publishes
  nothing while the servicing thread waits outside the memory lock, retries
  as a fresh fault against current backing after reclamation and answers the
  ordinary exception when reclamation is exhausted or interrupted. Hosted
  secondary CPU composition now uses firmware-shaped asynchronous starts:
  the kernel entry is declared before any start, each secondary start is
  accepted independently, firmware's acceptance is never arrival evidence,
  and boot reads exact arrival order and missing CPUs from the rendezvous the
  arriving processors write. In tarwin-boot the device-mapping planner now
  reserves the unconditional guard page beneath the lowest device mapping
  (BO-144, copied centrally), so a device mapping cannot sit adjacent to the
  heap end and turn a heap or device overrun into register or heap corruption.
  These are host composition and hosted-machine facts, not native secondary
  CPU or MMU acceptance.
- Loader, hypervisor and task evidence: closure-load finish refusal now has
  explicit whole-closure rollback evidence. After every image has bound and
  sealed, a refused finish withdraws installed placements newest first,
  unwinds bindings, closes every image exactly once, publishes no late-TLS
  surplus and leaves the process able to accept the same closure when room
  exists. The loader execution probe's late-TLS case now uses the signed
  ProbeLib framework's own distinct PT_TLS template inside the dependency
  closure rather than reusing the executable's template shape. TVISA hosted
  and nested interrupt delivery are compared for multiple pending interrupts
  in architectural order, wait-for-interrupt with a pending interrupt,
  non-nesting inside a handler, absent maintenance while list registers
  remain, masked pending interrupts and undefined nested entry without
  nested virtualization. The lifecycle target now has an embedded-profile
  compile gate for aarch64, x64 and rv64 (TA-023, copied centrally); this is
  freestanding compile evidence, not linked-kernel boot evidence.
- Device, storage and power evidence: USB boot storage now scans multi-LUN
  UAS targets through REPORT LUNS, preserves sparse unit inventory and gives
  each served unit a logical-unit channel over the same serialized boot
  transport, while Bulk-Only keeps GET MAX LUN discovery and concurrent
  multi-command queueing remains outside the boot transport. TRFS server
  staging now withdraws an already granted input stage if the matching output
  grant is refused before publication, so no unowned stage remains with the
  server. DeviceKit removal batches gain DV-163 (copied centrally):
  independent subtrees start together in deterministic plan order, one batch
  generation space makes cross-subtree answers unambiguous, overlapping
  ownership is rejected, completion and retry are indexed rather than
  rescanned, driver-visible failures do not veto mandatory removal order, and
  `.finished` is the barrier before registry mutation. Hosted block loopbacks
  construct schedulers from the serving driver's canonical registration, so
  read-only and geometry truth is enforced at admission before the wire.
  Devicetree operating points preserve `opp-level` and convert exact firmware
  performance levels plus `clock-latency-ns` into actuator control points
  without inventing control values (PW-158, copied centrally). SCMI now
  implements the performance protocol through version 4.0, including indexed
  level/position translation, exact limits and pre-platform refusal of levels
  absent from a domain table; fast channels, statistics and notifications
  remain outside.
- Network evidence: the multipath pipe send scheduler no longer uses growing
  scheduler memory (NET-124, copied centrally). Its send byte ring, 1024
  issued-mapping chunks, coupled state for 32 subflows and bounded
  early-backup index are fixed at pipe creation; excessive session SendBuffer
  growth is refused when set, a full chunk list is scheduling backpressure,
  first-transmission assignments hold stable ring views, and TFO adoption
  failure rewinds its never-observed tail.
- Hosted user-mode and syscall transport evidence: the hosted conformance
  registry now has machine-limit rows for 4,096 processors, the 2^52-byte
  physical-memory ceiling, 1,048,576 processes, the 8,192-thread default and
  65,536-thread creator-selected process maximum, with exact boundary
  admission, one-beyond refusal, cleanup and concurrent hosted-processor use.
  The hosted I/O preflight now proves that a data image whose two anchors are
  damaged is refused without being reformatted: the damaged bytes remain
  untouched after the refused boot. Hosted event-queue benchmarks measure
  timer and Mach-port registration/cancellation, readiness dispatch and a
  gate-shaped round trip at small and large populations, and the hosted gate
  transport now exposes split-phase `send`/`receive` with the same request,
  reply validation and timeout ownership as the combined call. Split-phase
  and kernel-gate benchmarks measure port-set and outstanding-authorization
  populations for scan regressions; these are hosted scale evidence, not the
  release performance gate.
- Diagnostics and security evidence: `tarwin-panic-inspect` renders exact
  validated panic evidence as one canonical line-oriented report in reader
  order: fixed cause and length, per-CPU registers and backtrace PCs, then
  kernel-log and non-placeholder trace payloads as hexadecimal evidence.
  Invalid evidence yields no partial diagnosis. aarch64 translation
  configuration now enables FEAT_S1POE when machine-wide evidence supports
  both it and TCR2, programs the kernel overlay register before translation
  with ordinary index zero unrestricted and protected indices closed, and
  keeps root-switch witnesses exact. Kernel-keyring operations isolate every
  caller byte interval from pinned keyring backing before copying, erasing,
  cryptographic or scratch-writing boundaries (SE-098, copied centrally);
  overlap is write-nothing refusal, and an overlapping installation source is
  not erased.
- Validation harness evidence: root-gate selection is normalized once and
  applied before expensive equipment probes, including composite gate groups
  and embedded-toolchain discovery, so scoped host-only runs do not pay for
  deselected machine probes. A `TARWIN_GATE_SELECT` reaching no gate is now a
  nonzero vacuous-selection verdict rather than a green empty run. tarboot
  and rv64 probe compile/link invocations go through the machine-wide queue
  and refuse missing queue evidence rather than falling back to unqueued
  compilers. CI detection no longer pays a Swift-container pull for a job
  that only runs scripts and git queries; compile matrices retain the pinned
  container. Release automation validates that the active Linux toolchain is
  Swift 6.4.2 targeting Linux, checkpoint scanning uses artifact-list ordering
  as a hint while still verifying the owning run as evidence, and CI/release
  GitHub action references are pinned to immutable full-length commits with
  the pin itself machine-checked. These are validation supply-chain and cost
  controls, not machine behavior evidence.
- Release and packaging evidence: `tarwin-image-stage` command execution is
  now validated end to end against a verified boot-set file: the sparse memory
  image's decoded boot block, copied archive bytes, zero padding, replayable
  measurement log, exact kernel extent, file size and RAM bound must agree.
  Packaging outputs are now durability ordered: files and staged trees are
  written below private temporary siblings, synchronized completely children
  before parents, renamed only after their bytes and namespace entries reach
  the platform barrier, and followed by synchronization up the output
  directory chain, with macOS's full power-cut barrier where available. A
  barrier failure fails the operation; release automation never receives
  success for output whose bytes or names were not ordered.

### Landed evidence supplement: sequences 18540–18572

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds, public-mirror and release preparation work, and non-Tarwin framework
work in the same sequence range are not listed as implementation evidence.

- Boot and measurement evidence: the developer-mode measurement is now
  adjacency evidence (BO-143, copied centrally). `verifyMeasuredBootLog`,
  `eventLogDeveloperMode` and `replayColdFirmwarePCRs` refuse a correctly
  formed PCR 9 developer-mode statement when any event intervenes between it
  and the boot-configuration measurement; the required position still
  verifies exactly as before and the refusal evidence is unchanged. The
  staged-measurement SHA-256 implementation also had one incorrect round
  constant corrected, so the event-log digests it records are the real
  SHA-256 contract rather than a near-miss. `BootResources.create` now makes
  its fixed ten-object population explicit to the memory-safety compiler
  boundary and treats an impossible out-of-population index as a programming
  error; this hardens the BR-001 edge without widening it.
- Memory restoration evidence: compressed and swapped source backing now
  remains owned for the whole fault-restoration data path. Decompression and
  swap-in open their own restoration transfers when the fault begins, so
  swap-out, recompression, slot reuse or a conflicting storage handoff cannot
  consume the old backing while restoration I/O is in flight, and a
  concurrent restoration reader retries rather than sharing a transfer whose
  first completion could retire its input. Cancellation or failure reopens
  the source for a fresh fault and closes an empty transfer record rather
  than exhausting fixed coordination storage. These are host composition and
  real restoration-path tests, not native MMU or device acceptance.
- Device and storage evidence: DeviceKit removal execution (DV-162, copied
  centrally) now serializes one hardware subtree's asynchronous prepare/stop
  driver calls with execution-owned nonzero generations. Starting is
  idempotent while a call is outstanding, only exact current generations
  complete work, a transport retry makes late earlier answers stale, foreign
  answers are inert and driver-visible failures are recorded with bounded
  detail while the mandatory removal order proceeds. Block devices gain a
  strict control-plane registration record carrying validated limits, queue
  count and per-queue depth in a record kind outside the data-ring operation
  range; scheduler constructors reuse exactly that registered geometry and
  refuse a caller slab too narrow for its queue count. Adreno closed-buffer
  DMA retirement is indexed as its own work list instead of scanning
  unrelated
  live buffers for every timeline completion, with the scale benchmark
  isolated to repeated completed-timeline polls; this is host fake-device
  scale evidence, not Adreno hardware evidence. Removable GPT scanning now
  authenticates and uses the exactly placed backup header and entry array
  when the primary copy is damaged, while a valid primary remains
  authoritative and a tampered backup never falls through to whole-media
  bytes.
- User-mode memory-call evidence: the LibTessera target probe now crosses
  the trap boundary for section 13 address-space operations. It proves fixed
  and kernel-drawn placement inside the ordinary region, exact query records
  and holes, protection changes and writable-executable refusal, occupied
  fixed mappings, split partial unmaps, private-mapping clone ownership and
  teardown accounting, reservation query/release, and exact commit/decommit
  counts. The probe machine publishes no translations for those mappings, so
  this is bookkeeping and system-call-boundary evidence, not evidence that
  dereferenced translations execute correctly.
- Architecture and diagnostics evidence: the x64 ACPI system-reset probe is
  bare-metal QEMU evidence when run directly. It enters through PVH,
  establishes long mode, discovers and checksums firmware RSDP/root/FADT
  state in identity-mapped memory, proves the system-I/O primitive refuses a
  system-memory register before touching the machine, prints its positive
  marker immediately before the terminal write and treats QEMU's clean
  `-no-reboot` exit after that marker as reset acceptance. It is not
  currently wired into the root gate or host-suite registry, so those runs
  cannot cite it. The x64 performance-counter probe is now wired into the
  host-suite registry as `probe.trace.x64-counters`; it remains absent from
  `platform-tests.sh`, so root-gate evidence still covers only the aarch64
  and rv64 counter probes directly.
- Update and packaging evidence: train withdrawal is now durable before
  replacement (UP-075, copied centrally). Hosted publication synchronizes
  removed stale manifests and edition directories through the publication
  directory and its ancestors before reporting withdrawal success, uses
  macOS's `F_FULLFSYNC` power-cut barrier with the documented fallback
  shape, refuses a directory at a manifest name as foreign damage instead of
  recursively deleting it and cannot write replacement boot sets on the
  strength of an uncertain removal. TPK1 train packages now have canonical
  format version 2: each distinct object size/SHA-256 identity is stored
  once, byte-identical A/B slot images alias that extent in the archive and
  extraction still writes every record independently. Canonical version-1
  archives remain readable and reproducible for historical releases, staging
  preserves the input format and validation verifies only distinct stored
  extents in version 2 while rejecting noncanonical aliases. Repository
  release validation also runs its filters in release configuration so
  debug-only behavior cannot stand in for optimized release artifacts.
- IPC scale evidence: the channel `write`/`read` system-call path now has a
  host benchmark over real syscall providers and fixed channel storage. A
  64-byte round trip is measured with the handle table holding 16 against
  4,096 unrelated handles and with 1 against 1,000 already queued messages,
  rejecting growth by a factor of four or more; the queue-population helper
  uses the owner handle table itself rather than an accidental copy. These
  are fixed-storage/no-scan scale guards, not the release performance gate.

### Landed evidence supplement: sequences 18510–18539

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds, public-mirror audits and non-Tarwin framework work in the same
sequence range are not listed as implementation evidence.

- Boot and processor-startup evidence: `BootResources.create` (BR-001,
  copied centrally) now creates the ten privileged Resource objects in one
  fixed-population atomic edge. The objects are constructed in kind-number
  order, registered by exact never-reused identity, sealed only after all ten
  exist and rolled back in reverse order on refusal without touching
  pre-existing registrations. In tarwin-boot (BO-142, copied centrally), the
  aarch64 PSCI and rv64 SBI transport-specific startup drives now bind the
  secondary kernel entry point against the admitted usable-memory inventory
  before any monitor call or ECALL. An entry inside any usable region is
  exact pre-machine evidence because allocator-owned memory cannot be kernel
  image memory; the exact half-open end of a region is not a manufactured
  refusal, while positive kernel-image containment remains caller evidence
  because the handoff does not carry the kernel extent. Raw-SoC handoff
  ownership also closes its outward-rounding overflow edge: rounding an
  unaligned handoff object outward to whole pages can no longer wrap and
  claim the physical address space, so an unrepresentable rounded end is
  invalid memory-layout evidence before authentication or measurement. The
  conformance build repair for the tarboot SoC placement `pageSize` parameter
  is harness integrity only, not new machine behavior.
- Interrupt and USB storage evidence: the rv64 wired-interrupt probe now
  executes device MSIs on QEMU's real AIA machine model rather than only
  checking serialization on the host. A contiguous four-vector run writes
  the exact IMSIC address/data pairs into the supervisor interrupt file and
  proves architectural identity-order claiming beside genmsi synchronization,
  priority, threshold, enable masking and the real-time-clock wire. This is
  emulator machine-code evidence, not physical interrupt-controller
  acceptance. USB mass storage now scans and serves multi-LUN devices:
  Bulk-Only units are probed up to the exact GET MAX LUN answer, UAS units
  are discovered through REPORT LUNS and addressed over logical-unit channels
  sharing one open session, and each direct-access or optical unit becomes a
  `USBDisk` while the serialized SCSI contract keeps only one command on the
  wire across the interface. UAS status, command and data lanes use
  transport-owned tags so a late completion after cancellation cannot alias
  a later command; SuperSpeed uses streams and posted tagged data, USB 2
  speeds honour READ_READY and WRITE_READY, and recovery cancels the pipes,
  waits for region-writing completions, clears halts and performs a
  logical-unit reset. This remains host, ring-host, xHCI-model and QEMU
  development evidence, not a native DeviceKit launch or physical USB test.
- Removable-media evidence: GPT scanning now validates exact removable
  geometry before any partition range is published. The protective MBR entry
  must cover exactly the medium's protective extent, the backup header must
  be the final sector, entry count and power-of-two entry width must stay in
  the admitted bounds, the entry-array footprint must reserve at least the
  format's minimum 16 KiB, and the primary and backup arrays must be confined
  outside usable space. A malformed GPT never falls through to whole-media
  bytes. This strengthens host media validation; it is not physical removable
  media or power-loss evidence.
- Probe conformance evidence: the hosted conformance registry now has
  development rows for production probe verifier and hook behavior.
  `probes.verifier-positive` covers conservative sequence, branch and
  bounded-loop cost composition exactly at the instruction bound, attachment
  of an at-bound probe, image and map pins before hook publication, exact map
  quota filling and release only after drain. `probes.verifier-negative`
  covers one-past-bound, overflowing or refused cost composition and the
  resource, hook, image, token, map, CPU, quota, verification, publication
  and live-attach refusals with every pin returned. `probes.hooks` covers
  observing and filter hook effects, verdict families, redirect resolution,
  exact-cost completion, over-cost and backwards-meter refusal,
  claim/arm/hit/drain ownership, rejected-hit counting, wrong-family context
  refusal and drain-held ownership. These rows execute production probe
  machinery on hosted virtual CPUs; the compiler's source verifier and
  signed native-image loading remain separate evidence and the rows are not
  acceptance-catalog completion.
- Hypervisor migration evidence: TVMM now composes authenticated migration
  endpoints over the existing migration sessions, TVMA authentication and
  byte-stream framers. A source endpoint emits complete authenticated memory,
  stopped-state and control envelopes while pairing each ownership-moving
  commit or abort mutation with the exact control record that carries it;
  destination input is demultiplexed only after authentication. Control
  chunks are streaming rather than chunk-atomic: complete earlier envelopes
  are exact migration facts when a later envelope fails, incomplete bytes
  have no effect, reconnecting input preserves migration positions for
  retransmission evidence, and a clean end refuses a truncated envelope.
  Transport establishment, sockets, peer identity and key provisioning
  remain host-control-plane responsibilities outside the endpoint.
- Hosted timing evidence: macOS hosted event timers can no longer fire
  before their absolute nanosecond deadline. Conversion chooses the first
  host tick that does not start before the deadline regardless of the
  timebase fraction; repeating timers stay anchored to the first deadline,
  are rearmed with absolute Mach deadlines on delivery and count missed
  intervals without drift. This corrects hosted user-mode timing evidence;
  it is not native timer hardware acceptance.
- Validation infrastructure evidence: `platform-tests.sh` now supports
  `TARWIN_GATE_SELECT`, a comma-separated case-insensitive substring selector
  matched against recorded gate names. Deselected gates are recorded
  separately from executed, failed and equipment-skipped gates so a scoped
  green run cannot read as a full one. Repository CI also publishes
  full-validation checkpoint evidence from default-branch dispatches and
  carries vetted build-plugin input paths through the reproducible-release
  input closure. These changes improve evidence selection and reproducibility
  accounting; they are not machine behavior evidence.

### Landed evidence supplement: sequences 18487–18509

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds in the same sequence range are not listed as implementation evidence.

- Architecture and diagnostics evidence: rv64 IMSIC device MSI routing now
  serializes the exact architectural message for every vector. One contiguous
  identity run stays inside the interrupt file's implemented identity range,
  never uses the kernel IPI identities, requires power-of-two count alignment
  for multi-message PCI MSI while allowing the single-vector MSI-X form, and
  emits the target interrupt-file address plus the vector's exact identity as
  message data; retargeting reconstructs the same validated run at another
  file index. The x64 counter probe (OB-127, copied centrally) is real
  bare-metal evidence when run: it enters one QEMU q35 processor through PVH,
  drives the production `X64PmuProcessor` MSR/CPUID path and proves system
  and thread cycle/instruction counting, privilege filtering, thread-session
  stopping, one sample per counter period and a stopped counter staying
  still, with traps distinguished from wrong counts. When this supplement was
  written, that probe was package-level evidence only and was wired into
  neither `platform-tests.sh` nor the host-suite registry; sequence 18564
  later added the registry wiring recorded in the supplement above. The aarch64
  process counter grant also uses the scalar constant directly rather than an
  OptionSet array literal, preserving the allocation-free shape required by
  the kernel profile without changing the grant bits.
- Hosted storage evidence: hosted image creation now treats directory-entry
  durability as part of creation. After synchronizing the image and any
  journal or zone sidecar, creation synchronizes the parent directory —
  including `.` for a relative image path — and, when that cannot be
  committed, fails closed and removes the new image and sidecars rather than
  reporting a disk whose names a power loss could drop.
- Execution evidence: sleeping-lock cancellation now publishes inheritance
  evidence inside the same state gate as waiter removal (SY-048, copied
  centrally). Mutex cancellation reports the sole owner's exact
  post-cancellation base and inherited state; reader-writer cancellation
  activates readers admitted by a cancelled writer, publishes every active
  owner's exact final state and only then emits wake evidence, with `RwWake`
  carrying the newly activated owner's inherited context and precedence.
  Batched readers do not donate to one another, while readers still queued
  because owner-slot capacity is full do. Loader page-in memory ownership now
  proves the page frame, witness scratch and immutable chaining values
  disjoint from the mutable instance bookkeeping and attachment table before
  the first witness or storage byte is produced, so population cannot rewrite
  the populated-page count or attachment links it is simultaneously
  advancing.
- IPC scale evidence: large-message benchmarks now measure 16 KiB
  copy-on-write write/read round trips through production channel-queue code
  and reject growth by a factor of four or more when outstanding captures
  rise from 16 to 512 or queue capacity rises from 4 to 1,024 slots. The
  precapture prepare/consume/release/finish cycle is likewise measured with
  16 against 512 outstanding captures. These are host scale guards for the
  fixed-storage/no-scan contract, not the release performance gate.
- Hosted scheduling and power evidence: hosted realtime workers preserve
  Tarwin's three independent nanosecond values through XNU's time-constraint
  policy. Computation, constraint and period no longer collapse constraint
  to period; `currentTimeConstraint()` reads the policy XNU holds, converted
  back to nanoseconds, and leaving realtime resets the thread to standard
  scheduling, while invalid budgets and host refusals throw. Linux keeps the
  same validated shape and fails realtime scheduling and lookup closed as
  unsupported. `KernelFrequencyComposition` (PW-157, copied centrally) is
  the shared machine-facing frequency half of `Power.setFrequencyCeiling`
  and thermal propagation: certified control points are binary-searched,
  service and thermal ceilings round down before policy and actuator use,
  unsatisfiable maxima refuse before any write, enforcement evidence is
  positive only when the exact rounded request has converged without a
  current refusal, and scheduler enforcement remains behind the composition's
  governor-serialization boundary. The operation is measured level from 16
  to 4,096 machine CPUs when only the same small cluster is driven; no x64
  or rv64 platform kernel composition pins this composition yet.
- Packaging evidence: publication and mirror trees are enumerated component
  by component in the portable archive namespace rather than through a host
  path spelling. Nested directories always receive `/` separators on every
  host; a literal backslash in a POSIX filename remains bytes in that one
  component instead of becoming a false directory boundary; links and
  special objects remain non-regular refusals;
  and archive-order comparisons stay sorted by UTF-8 bytes rather than host
  enumeration order.
- Harness integrity evidence: the virtual-memory restoration fixture now
  owns its composition, object records, memory and handle state for the whole
  restoration operation and treats fixture-object creation as optional
  evidence rather than inventing an invalid handle. These are corrections to
  test fidelity, not new production memory behavior. Repository CI also
  degrades a checkpoint-evidence scan outage for a push to the event-local
  range the push already carries rather than amplifying one API outage into
  full matrices across the uncancelled fleet; scheduled and manual batches
  retain the wider fallback. This is validation-infrastructure resilience,
  not machine behavior evidence.

### Landed evidence supplement: sequences 18472–18486

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds in the same sequence range are not listed as implementation evidence.

- Update evidence: train publication now treats the previous train's
  kernel and system-call-table facts as release-signing authority rather
  than unsigned release input (UP-074, copied centrally). `TrainRelease`
  carries the previous train's manifest together with the detached
  signature it was published with, and `publishTrain` authenticates that
  pair exactly as a device does, within the same `trainSignatureCapacity`
  bound, before decoding or using any fact of it; a missing, oversized,
  malformed, substituted or differently signed pair refuses as
  `previousTrain` before any output object is withdrawn or written, so a
  corrupted or substituted release input cannot mark a kernel-changing
  train as unchanged and send devices down the unsafe live-update path.
- Device evidence: PCI message-signaled interrupt vector retirement
  orders its failures exactly — every ordinal in a retired batch is proven
  known before batch-exactness and MSI vector-identity consistency are
  judged, so an unknown ordinal is reported as unknown rather than being
  misreported as inconsistent vector ownership, and the consistency
  refusal still precedes any state change.
- Harness evidence: the platform gate's suite coverage audit is exact
  rather than textual. Package-list loops count as suite wiring only while
  their bodies still invoke `swift test`; the audit extracts exactly those
  loop entries, so an embedded compile gate, a skip diagnostic or prose
  mentioning a package never counts as executed evidence, and deleting the
  invocation makes every entry in the loop unwired again. The hosted
  conformance registry gains four exact limit rows proven through
  production admission rather than inspection: the 2^46-byte memory-object
  size ceiling through tarwin-mm's object-space capacity admission at both
  architecture page sizes, the 1,048,576-mapping per-process maximum
  through the production user address space with complete drain admitting
  a later generation, the 1,000,000-instruction worst-case probe maximum
  through tarwin-probe's cost algebra with one instruction beyond
  poisoning the algebra before anything publishes, and the
  16,777,216-entry probe map maximum through integer-exact byte-quota
  division — each with exact boundary acceptance, whole refusal one
  element beyond and simultaneous actors on separate hosted processors.
- Scheduler evidence: hotplug evacuation scans make progress exactly.
  Each scan continues where the last one stopped, and the resident scan
  rotates past the window it copied, so an unmigratable resident at the
  front of narrow storage cannot hide migratable residents behind it
  forever; the scan reads at most the storage capacity in resident slots
  of the one queue, however long evacuation takes.

### Landed evidence supplement: sequences 18365–18471

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds in the same sequence range are not listed as implementation evidence.

- Boot, architecture and platform-gate evidence: the x64 lazy AMX state
  probe (`tarwin-arch-x64/tests/AMXLazyStateProbe`) boots real machine code
  and proves lazy AMX tile state preservation across context switches, and
  the aarch64 hardware access-flag probe
  (`tarwin-arch-aarch64/tests/HardwareAccessProbe`) proves the walker's
  hardware access-flag update on target; both are now wired into the root
  platform gate along with the remaining boot probes and the memory
  packages' embedded kernel-profile gates, and the gate records skipped
  gates in its summary instead of letting them pass silently. The rv64
  user-fault probe now round-trips user control-flow exceptions and closes
  the resume side of the contract: a faulting user thread's control-flow
  state is delivered, repaired and resumed through the production exception
  path. The loader execution probe runs its dependency-closure execution on
  aarch64 as well as x64 and rv64, and the conformance host-suite registry
  wires its own harness self-validation and every on-target probe as
  suites, so a probe that stops being wired becomes missing evidence rather
  than a silent gap. tarboot's raw-SoC kernel boot preparation accepts
  piecewise pinned ownership instead of requiring one contiguous
  allocation, and TarwinBoot binds the aarch64 and rv64 secondary-startup
  drives to exactly their admitted artifacts, refusing cross-transport
  substitution before any doorbell. These remain emulator and host gates,
  not physical acceptance.
- Memory evidence: stranded swap revocation epochs are cancelled exactly —
  a victim pass whose backing epoch can no longer complete closes that
  epoch instead of leaving production uncounted — and compressed and swap
  restoration are joined to faults through one restore-handoff composition
  in the virtual-memory reclamation path. tarwin-mm's reclaim and virt
  packages gain their own embedded kernel-profile audit scripts, wired into
  the platform gate, and the hosted memory manager indexes guest memory
  ranges in a fixed structure (`HostedRangeIndex`) so hosted address-space
  operations stay proportional to live ranges rather than scanning.
- IPC, loader and user-ABI evidence: the kernel IPC ring enforces the one
  `Channel.call` operand rule — a call carries its operand-selected form
  and no second operand shape is admitted — with async-call tests pinning
  the refusal. LibTessera's target probe now covers ring timer completion
  and startup entitlement memory: timer completion arrives through the ring
  contract on the user side and the startup entitlement memory a process is
  launched with is probed for its exact layout. The loader's closure
  resolution rejects unordered closure batches before any placement, so a
  malformed dependency order never reaches process image memory.
- Security, update and lifecycle evidence: train publication is crash
  durable — `TarwinTrainPublish` writes the objects a device asks for in an
  order where a power cut leaves either the old or the new state, never a
  torn publication. User key enrollment and sealed storage each close their
  write boundary: enrollment transcript construction and sealed-storage
  writes prove exact length, output and disjointness before the first byte
  is committed, with memory-disjointness evidence in the keyring. The
  Secure Boot varstore tooling under `tarboot/uefi/qemu` is self-contained.
  Lifecycle footprint identity is protected in the lifecycle machine and
  registry, so queued footprint work cannot be redirected to a later
  process reusing a recycled slot. The hosted scheduler composes
  homogeneous hosted machines through the hosted kernel platform.
- Device, input, storage and network evidence: PCI message-signaled
  interrupt allocation is owned exactly — vector ordinals are allocated,
  owned and corrected for ordinal ownership so two functions cannot share a
  vector — and QoS-stamped replay is covered across a driver restart in the
  block kernel ports. The usb-storage package gains a mass-storage class
  driver implemented as a DeviceKit node driver with its own tests. ALPS
  SS4 touchpads are supported by the PS/2 controller and decoder. Hosted
  TRFS removable servers eject cleanly instead of remaining silent rings.
  The hosted machine advances clocked devices with machine time, so NVMe
  and other device timing follows the machine clock rather than host wall
  time. The multipath pipe subflow registry is converted to fixed memory
  (`MpSubflowStates`) with an integrity table pinning the wire contract, so
  subflow state no longer allocates per connection in the kernel profile.
  mac-power publication and mac-display scanout paths carry constant-at-scale
  benchmarks, proving their cost does not grow with machine size.
- Virtual-machine and packaging evidence: nested virtualization control
  admission is validated exactly, nested intercept mask bits are validated
  bit by bit, and the x64 nested walker faults software-managed access
  state through the production path. tvmm snapshots machines whose folder
  devices are idle, composing the exactness condition into the host run
  specification and the Linux host machine. Packaging's recovery-media
  tests now cover the macOS UDIF release disk image transport and drain the
  host-tool pipe during the attach test so a verbose tool cannot deadlock
  the validation. The tarwin-power profile-checking scripts route their
  compiler invocations through the compile queue, keeping the power
  package's embedded audits correct on shared build machines.

### Landed evidence supplement: sequences 18293–18364

The table above remains the milestone summary; this supplement records the
Tarwin implementation and harness evidence landed after the previous
supplement without changing the release-blocked status. Documentation-only
folds in the same sequence range are not listed as implementation evidence.

- Boot, processor and platform evidence: the x64 APX context probe uses a
  64 KiB XSAVE image because the APX component can follow a large AMX tile
  component, and the root gate now wires that probe: R16...R31 state survives
  complete extended switches through architectural standard-format XSAVE
  images, a first-entered thread sees zeroed architectural state and the
  process-boundary form runs where IBPB is enumerated, with absence of APX or
  XSAVE component 19 explicit non-evidence. aarch64 translation composition
  decodes monotonic FEAT_HAFDBS evidence and enables only hardware
  access-flag update when the machine intersection proves it; dirty-state
  update remains deliberately clear because no dirty-state contract is
  admitted, while software access evidence remains the exact fallback. Core
  topology duplicate-heart validation reuses output storage as a bounded
  open-addressed index, keeping boot composition proportional to processor
  count at the §32 ceiling. x64 secondary startup now admits one trampoline
  page as composition evidence (BO-139) and the transport-specific startup
  drives consume exactly the admitted trampoline and wakeup-mailbox artifacts
  (BO-140), with cross-transport substitution refused before any doorbell.
  The UEFI composed-kernel boot is no longer aarch64-only: the monitor stage
  reader recognises x64 program counters, `TARBOOT_ARCH` selects aarch64,
  x64 or rv64, x64 requires host-processor evidence through KVM where the
  host offers it and rv64 requires Secure-Boot-enforcing firmware. These are
  still emulator/boot-chain development gates, not physical acceptance.
- Memory, scheduler and lifecycle evidence: volatile purge production now
  carries certified atomic overshoot. A purge batch never starts another
  object after crossing its page assignment, the indivisible object that
  crossed it counts as genuine production toward the pass goal and production
  beyond that certified unit remains clamped as mechanism-defect evidence;
  mechanisms without indivisible multi-page units retain the older
  ask-clamped arithmetic. User page-table removal prunes empty radix subtrees
  by a depth-first fixed-array descent, cutting wholly covered subtrees at
  their top and releasing boundary tables after their children, so sparse
  removal cost follows existing tables rather than the length of the empty
  hole. Deferred lifecycle standing and footprint work runs inside one
  object-space read epoch with exact live-generation validation (TA-021), so
  a recycled fixed task-space slot cannot redirect queued work to a later
  process. LibTessera target-probe dispatch was reshaped to avoid a coroutine
  access allocation and unbalanced mutating-access chain; this restores
  allocation-free embedded compilation evidence without changing call
  ownership semantics.
- IPC, loader and image evidence: blocking `Channel.call` is scored as its
  own operand-selected restart primitive (EX-219). A zero port word selects
  the blocking form; reply or peer close is the operation result, deadline
  expiry is Timeout, cancellation is Cancelled where no reply raced it,
  reasonless wake re-collects and an already claimed completion remains
  exactly once. Loader memory ownership now covers pinned state as well as
  byte buffers: image-instance cache backing, instance and process state,
  attachment tables, immutable file bytes, final protection plans, staging
  and page frames are pairwise disjoint for load, unload and rollback before
  mutation. Hosted image admission validates `.tirinit` as canonical
  `(priority, function index)` records naming valid tagged local function
  entries; completed loads expose final initializer addresses only after
  relocation, RELRO sealing and trap-site rewriting, with group invocation
  ordered by the resolver's dependency-first input order and execution left
  to the correct process or loading thread through the checked indirect
  call.
- Device, input, storage and virtual-machine evidence: machine inventory now
  carries validated MSI/MSI-X geometry from the enumeration transaction,
  including exact empty evidence for a valid function with neither capability
  and exact rejection evidence for malformed or duplicated capability data,
  so vector allocation does not rescan mutable configuration space. Hosted
  PCI Express slot control treats even an unchanged register value as a
  hot-plug command and actuates requested slot power when the command's time
  completes rather than when the control bits are written. The ALPS PS/2
  decoder handles interleaved stick packets and DualPoint button merging:
  bare pass-through movement is never touch, DualPoint versions 1, 2 and 6
  merge stick and pad button state, version 6's nonexistent middle bit is
  noise, and ambiguous six-byte interleavings are held until the following
  byte proves the framing. tvmm virtio-fs stopped-state snapshots are exact
  only while no FUSE session-owned state exists; queue state round-trips into
  a same-shape device before INIT or after DESTROY/reset, while initialized
  sessions, retained pre-effect frames, live DAX translations, wrong shapes
  and trailing bytes refuse capture or restore. The UFS qtest provisioning
  mode requires bounded UNMAP and WRITE SAME support, transports NDOB zeroing
  and a private-list UNMAP through the production completion path, compares
  exact command-page bytes and QEMU SCSI traces and checks adjacent backing
  bytes; QEMU 11.1 decodes WRITE SAME but its NDOB transfer length is zero,
  so its scsi-hd model completes the command without writing media and
  backend zeroing is explicitly not claimed there.
- Power, energy and diagnostics evidence: kernel energy attribution state is
  failable composition evidence (PW-155), requiring the pinned koid table to
  have exactly the ledger's account capacity before any process account can
  index it. rv64 performance counters now have bare-metal firmware evidence
  (OB-126): a QEMU virt hart enters supervisor mode, the production
  `RvPmuSupervisor` uses the firmware performance-monitoring extension, and
  the probe proves system and thread cycle/instruction counting, privilege
  filtering, thread-session stopping, one sample per counter period and a
  stopped counter staying still. Traps are distinguished from wrong counts.
  This is emulator firmware evidence, not physical performance acceptance.
- Packaging, update and staged-image evidence: `TARWIN-CHANGES.md` validation
  refuses control bytes other than tab and line-ending carriage return, and
  the delete byte, as `nonTextBytes` at their line (UP-072); tabs, CRLF
  endings and non-ASCII text remain text. `tarwin-image-stage` verifies a
  boot-set archive through a bounded file window and copies it into the
  sparse memory image in bounded chunks, recomputing BLAKE3 over the copied
  stream to close the post-verification mutation window while incremental
  SHA-256 produces the exact PCR 8 archive and PCR 9 configuration
  measurements; neither the archive nor the output image needs an
  archive-sized resident staging array. The macOS release disk-image work of
  18334 is already folded in §36 below: it is canonical transport evidence
  only, not a seventh inventoried release artifact or installation trust.
- Conformance and integration-harness evidence: hosted limits conformance
  now proves the 1,048,576-handle creator-selected per-process maximum through
  production job-width resolution, backing admission and handle-table
  installation, including whole refusal one beyond the boundary, exact exit
  drainage and concurrent owners. The root platform gate wires previously
  unwired user-mode evidence for aarch64 counter grants, rv64 cache-block
  maintenance and timer/counter state, x64 APX context and user control-flow
  state, plus the aarch64 UEFI transfer probe beside x64 and rv64. It also
  runs additional block QoS and hosted synchronization suites. Boundary-report
  tests now assert the exact composition and W0 report paths. The rv64
  package-local conformance aggregate remains a developer entry point rather
  than a duplicate root gate, and rtc/usb/KMetal address/fence hosted driver
  suites whose NativeDriverKit dependency graph cannot compile on macOS are
  explicit missing evidence rather than Tarwin failures. Harness wiring does
  not itself mean every probe ran on every host; missing equipment remains
  `not run` evidence.

### Landed evidence supplement: sequences 18265–18292

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous supplement without
changing the release-blocked status.

- Boot, architecture and validation evidence: the aarch64 UEFI transfer
  probe runs tarboot's production per-CPU survey, PSCI secondary start and
  hold, boot-services exit, translation withdrawal, entry-state validation
  and kernel transfer machine code on QEMU/EDK II, proving entry at EL2 with
  x0 naming the boot-information block, EL2 translation off, interrupts
  masked and every other CPU off; the probe can require full section 5.1
  admission on a capable model or explicitly separate transfer evidence from
  admission on a lower model. rv64 clean, flush and deterministic
  clean-then-invalidate cache-maintenance spans execute through the real
  Zicbom encodings on QEMU/OpenSBI, and the rv64 conformance driver reports
  environmental non-execution as missing evidence unless `--require-run`
  makes it a failure. x64 APX context execution proves eager and, where IBPB
  is enumerated, process-boundary R16...R31 preservation, while bounded
  absence prints non-evidence rather than a pass. Bootless composition and
  signed-W0 boundary checks now write machine-readable verdict rows preserved
  as host-suite evidence, and the root platform gate records every executed
  gate independently instead of letting the first failure suppress the rest.
  These are still emulator/host gates, not physical acceptance.
- Time, power and security evidence: cross-CPU deep-timer mutations produce
  their owner-kick evidence inside the same lane serialization as the
  mutation, with hosted machine proof that a foreign arm repairs the owner
  comparator and fires exactly. `KernelPowerDeadlineRouter` joins the
  power-service and thermal-poll sources to one deep lane, routes the due
  center root to exactly the owning drain and leaves the finish pass as the
  only post-drain comparator write. Platform-key enrollment transcript
  construction is a fallible prewrite boundary with exact length, output,
  overflow and input/output disjointness proofs before its first byte.
- Device, input, storage and I/O evidence: machine inventory carries
  validated PCI power facts, including exact D0-only evidence for a valid
  function without the capability and fail-closed absence for malformed
  evidence. Hosted PCI Express evidence covers slot-command completion
  timing, write-one-to-clear events, no-op writes, unsupported completion
  reporting and attention-button latching/interrupt edges. macOS tablet
  input exposes tip, in-range, both barrel switches, inverted and eraser in
  the digitizer descriptor and preserves eraser inversion across the points
  of one proximity stream. Terminal hosted removable servers are withdrawn
  exactly once instead of remaining silent rings. Production block kernel
  ports compose with QoS stamping, a real IPC ring and the port-backed queue,
  proving the authenticated ceiling reaches the driver wire and completion
  returns through the retained port.
- Network and virtual-machine evidence: multipath reassembly output occupies
  owner-fixed ring memory, with atomic mapping admission, exact adoption
  refusal when memory cannot honor a larger budget and cursor reads rather
  than quadratic array removal. tvmm migration sessions compose transfer and
  authenticated control-plane ownership in lockstep, so prepared, commit,
  abort, abandon and retirement facts cannot diverge between the two halves.
  Nested virtualization exit qualification preserves exact memory-fault
  shape and kind, hypercall immediates and exception kinds for the outer
  hypervisor. These remain composition and hosted/emulator evidence, not
  confidential-machine or hardware GPU acceptance.

### Landed evidence supplement: sequences 18102–18264

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous supplement without
changing the release-blocked status.

- Platform, boot and security evidence: SMP machine-composition heart
  duplicate checks are indexed at processor scale. Early-boot composition
  validates mutable CPU-startup state against immutable handoff and admitted
  inventory memory before any doorbell or publication write, and overlap
  evidence outranks downstream identity evidence. Protection-key activation
  composes per-CPU x64, aarch64 and hosted proofs into exact machine-wide
  admission; CPU mitigation seed composition is fixed-storage and
  allocation-free. rv64 has exact Sstc comparator readback, host-proven
  kernel control transfer and QEMU/OpenSBI instruction-cache publication;
  aarch64 counter grants distinguish counter reads from timer-register
  frames and prove complete writes by readback. x64 user protection keys now
  carry exact CPUID/XSAVE evidence, keyed user leaves, PKRU context state
  and QEMU execution evidence, while aarch64 data-cache maintenance executes
  exact-range clean, flush and whole-line invalidate operations on QEMU.
  DICE issuance refuses overlapping input and output before writing, so a
  certificate or evidence output cannot destroy its CDI or alter the input
  chain it copies. Firmware boot-probe compilation now uses the machine-wide
  compile queue. These remain emulator and hosted-machine development gates,
  not physical acceptance.
- Memory, scheduler, time and lifecycle evidence: compressed-pool evacuation
  victim selection is indexed or bounded by fixed shard geometry rather than
  compressed population, target selection uses exact occupied-shard buckets,
  indexed and compatibility paths share one eligibility rule, and empty
  shards are never targets. Aging cadence adapts across pressure transitions
  by counting elapsed passes, accelerating immediately under critical
  pressure without restarting or doubling aging when pressure relaxes.
  Power-service and thermal deadlines are Boot-clock sources of the deep
  per-CPU timer lanes, with exact serialized comparator programming and
  fail-closed ownership evidence. The 65,536-timer process maximum has
  hosted boundary, cleanup, generation-reuse and concurrent-owner evidence.
  Hotplug evacuation is benchmarked at the section 32 processor ceiling.
  The hosted kernel scheduler has one validated boot composition that pins
  its storage, derives one processor description per hosted CPU, converts
  machine time before initialization, rejects machine-shape mismatch and
  starts secondary CPUs in the scheduler idle context. Lifecycle jetsam and
  job-kill termination lookup now run inside one object read epoch, so a
  recycled process slot cannot redirect termination to a later occupant;
  deferred standing and footprint-violation work uses the same exact-live
  barrier for its constant task-space access.
- IPC, LibTessera and hosted user-mode evidence: failed early-service
  bootstrap closes channel-pair and endpoint ownership exactly. The hosted
  Mach surface covers send-possible notifications and receive queue limits;
  removable file servers run on synchronous dedicated workers, compose in
  process with fresh stable rings and stop old workers before ring memory is
  released or new media are scanned. The hosted system-call gate composes
  verified rewrite, enrollment, audited endpoint registration and task
  transfer, pumps ready continuations at kernel ticks, and refuses foreign,
  dead or duplicate endpoint registration on a real booted hosted kernel.
  Ring channel operations are proven in the target probe and that validation
  now compiles embedded-safely under `-no-allocations`. Link-closure rollback
  has repeated-cycle exactness evidence. The 65,536-handle per-process
  default has exact hosted boundary, whole-refusal, exit-drain and
  concurrent-owner evidence. None of this is yet a complete signed guest
  application userland.
- Device, input, storage and I/O evidence: ALPS protocol versions 5 and 7
  join the PS/2 precision-touchpad driver, with version 7's four contact
  slots tracked exactly by balanced position matching. PCI hot-plug slot
  facts and reset routes are carried in machine inventory from enumeration
  rather than rescanned after device state changes. SCMI pin control
  resolves firmware states, indexes string-named device-tree resources once
  at startup, refuses unsupported electrical evidence rather than partially
  applying it, and requests pin ownership pin by pin across group
  boundaries. macOS media keys forward as a fifteen-control Consumer-page
  HID device with exact press state, descriptor and focus-loss release
  behaviour. Block QoS policy and termination publication join the
  task-lifecycle worker edge with exact fixed-capacity overflow state.
- Hypervisor, graphics and reference-machine evidence: nested virtual-machine
  composition covers hardware redirection, outer-first interception, exact
  budget boundaries and correct control-page fault publication, with entry
  validation driven through the real machine run result. Migration gains
  its exact authenticated control-plane stream and exactly-once reconnect
  semantics. Hosted translation shootdowns have machine bindings and their
  malformed-input, offline-target, mismatched-machine and abandonment/repair
  failure edges are proven. Hosted scanout backing ownership is bound to
  output generations and real Metal textures, external-copy ownership drains
  exactly, stale scanout is invalidated before drawable presentation, and
  TVISA operand-byte decoding follows the exact 16-byte encoding contract.
  MPTCP receive memory is bounded by the session receive buffer without
  losing forward progress under reassembly pressure. These are host/emulator
  composition facts, not hardware GPU or confidential-machine acceptance.
- Loader, packaging, update and conformance evidence: the platform gate
  audits harness coverage of tree entry points, scans adjacent integration
  roots and runs hosted driver and kernel conformance suites over production
  code. End-to-end boot validation compilation uses the shared compile
  queue; hosted validation preserves declared evidence, separates
  `not-verified` from failure, terminates whole timed-out process groups and
  records machine-readable verdicts. Hosted conformance isolates each case's
  strict report in a dedicated capture file. Independent mirror trains
  validate in parallel without changing canonical output or first-failure
  identity; boot-set composition streams large members, train publication is
  bounded to the signed 52-train window, refused artifacts are revalidated
  through the manifest before refetching, and release-layout production,
  reproduction checking and inventory hashing parallelize only independent
  lanes. The per-train image cache has direct identity, eviction,
  saturation, stale-release and scale evidence; this strengthens section 7.2
  mechanism evidence but does not prove a signed kernel boot to user space.

### Landed evidence supplement: sequences 18032–18101

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous supplement without
changing the release-blocked status.

- Boot, loader and release evidence: early boot composition now proves the
  processor-publication output and the usable-memory inventory scratch
  disjoint from the immutable boot-information block, the memory-map bytes
  and the admitted inventory artifacts before any write, so CPU publication
  cannot destroy the handoff authority it describes; overlap is exact
  pre-write refusal evidence with byte arithmetic that refuses unrepresentable
  extents. Boot-set verification streams archives: `tarwin-image` reads TIRA
  members through bounded file windows with incremental BLAKE3 hashing
  rather than archive-sized resident copies, and packing writes TIRA
  boot-set archives directly from member files in bounded memory, validating
  the canonical archive before atomic replacement, with `tarboot-set` wired
  to the streamed path. The W0 loader binds verified firmware-measurement
  evidence to the exact protected log prefix, derives the PCR 10 transaction
  from the authenticated init digest, measures the pinned W1 init image and
  publishes exactly one `tessera.init` event, refusing mismatched evidence
  before any TPM command or log mutation. Linkage validation binds the TLD1
  GPU scalar count to the signed non-loaded `.tirgpu` container — absence
  means zero, an empty container is exactly its 16-byte TGPU header, and the
  metadata section is proven non-loaded and disjoint before the count is
  trusted — and the `.tirgpu` version bytes must match the train-note
  encoding version bytes the producer emits. Linux release validation now
  refuses runtime library search paths in release binaries, and checkpoint
  validation in CI is decided by artifact presence rather than run
  conclusion.

- Memory evidence: the compressed pool's evacuation victim heap metadata,
  keyed on exact free bytes, is proven stable across occupant movement:
  regression coverage in the compressed-segment tests now proves the bucket
  index across the moves an evacuation pass performs, alongside the tightened
  evacuation-target selection coverage.

- Scheduler evidence: kernel clusters are indexed by compact identifiers.
  Because the coordinator already requires compact cluster identifiers, a
  cluster's record stands at its identifier and no composition pass scans
  the machine for membership; the per-processor membership walk that built
  cluster lists by comparison is retired.

- Time evidence: hosted machine validation now proves deep-timer sleep
  comparator repair and timer coalescing with tickless silence. Sleep
  completion requires exact per-CPU disarm acknowledgments before secondary
  parking, memory self-refresh and the suspending CPU's deepest idle; resume
  completion requires each target CPU to republish in the new epoch and
  reprogram its own comparator before acknowledgment, with Monotonic standing
  still and Boot advancing exactly by the slept interval. Timer delivery is
  validated as exact §17.2 coalescing and tickless behavior on the machine:
  timers whose interactive-slack windows intersect are programmed as one
  comparator compare at the earliest closing window rather than at any
  deadline, no interrupt fires while the counter crosses the deadlines inside
  their slack, exactly one interrupt delivers every covered timer in a single
  drain batch at one wake-up instant, and after the batch the comparator
  stays disarmed however far the counter runs.

- Objects and IPC evidence: the hosted conformance harness gained an IPC
  depth-limits suite that drives the archived §32 depth boundaries on the
  hosted machine, including concurrent exercise of the shared depth limits
  across independent callers.
  The libtessera target probe now arms signal waits through the kernel
  observer ring backend, settles observer reports on call return and proves
  delayed and immediate signal completions through the submission and
  completion rings.

- Hypervisor evidence: the hardware outer nested coordinator is driven
  through real AArch64 16 KiB stage-two radix mappings, including the
  architecture-required split between executable inner code and writable
  control-page memory, and the nested composition is proven over real radix
  tables rather than model mappings.

- Architecture evidence: aarch64 user branch-target enforcement publishes
  exact BT0 state for user branch-target identification, with the EL0 fault
  probe proving guarded user text, exact branch-target fault frames, BTYPE
  capture, compatible landing pads and resumed user execution. The aarch64
  user guarded-control-stack probe executes real GCS state round trips
  across the exception boundary on QEMU's virt machine at EL2, and is wired
  into `platform-tests.sh` as an assembly-only probe beside the user-copy
  probe. rv64 models scounteren counter grants and the supervisor timer
  exactly, with entry-assembly checks, and the rv64 speculation-entry
  probe's cost decomposition was corrected.

- Device, driver and storage evidence: PCIe shared-virtual-addressing
  register programming is implemented in tarwin-device with validation.
  The USB driver package gained the xHCI debug capability polled byte-pump
  engine with register and memory surfaces plus simulation coverage. SCMI
  pin states are indexed by firmware handle with scale tests. The PS/2
  input driver supports ALPS protocol v4 touchpads. Removable-media hotplug
  launches are supervised in the hosted TRFS composition. Host integration
  coverage of the block QoS standing kick consumer proves real processes in
  a real kernel task space reread live standing from the production job
  tree and publish exactly that ceiling, with fixed projection storage
  failing closed rather than evicting a live generation. The read-only
  virtual disk stage-two harness is submitted through the machine-wide
  compile queue like the other direct stage-two guest wrappers, with
  host-suite regression coverage so direct invocations cannot bypass the
  queue again.

- Power and thermal evidence: the power kernel space gained a serialized
  observation hook after thermal state, enforcement, PowerInfo and pressure
  publication are complete, so applied thermal evaluations are observed
  exactly, with kernel-log composition documentation and focused host
  evidence.

- Hosted machine evidence: concurrent hosted CPU joins now wait correctly —
  the joined bit previously meant both join-started and join-complete, so a
  concurrent caller could return before the hosted CPU body finished; the
  in-flight native join is tracked separately and concurrent waiters wake
  only after `pthread_join` completes, with regression coverage through the
  public `HostedCPUThread` join path. `platform-tests.sh` now detects
  whether the NativeDriverKit and LibTesseraTarwin manifests carry the
  macOS 26 deployment floor of the Tarwin packages they compile against and
  gates their dependent host suites on that evidence rather than hard-coding
  the exclusion, so the suites enter automatically once the dependency floor
  is fixed.

### Landed evidence supplement: sequences 18015–18031

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Boot and release evidence: detached boot-set signature preparation now
  accepts any `ByteSource`, streaming the complete archive through the same
  BLAKE3 composition the consumer uses while constructing the domain-
  separated transcript. `tarwin-image-bootsign` reads the immutable archive
  through one bounded 64 KiB file window rather than one archive-sized
  resident copy, and a short or failing read refuses the transcript instead
  of signing bytes the file did not contain. Byte-source preparation is
  byte-identical to in-memory preparation across a BLAKE3 chunk boundary.

- Objects and IPC evidence: event endpoint publication rollback is total
  even when a composition error defeats capacity preflight
  (EV-001). A failed move-installation drops the unpublished grant, closes
  any first endpoint name before it can escape the locked publication edge,
  restores both endpoints' pre-publication signal words and returns
  `.limit`; event resolution likewise drops its temporary pin without a
  kernel trap. The platform embedded gate now compiles the large-message
  copy-on-write IPC composition beside the memory and syscall provider
  modules, allocation-free for aarch64, x86-64 and RISC-V kernel targets.

- GPU and compositor evidence: `MosaicMetalOutput` binds the portable
  output-generation ownership contract to real Metal textures and
  `MosaicComposition` copies. Registration validates exact mode extent and
  rejects backing-identity or texture-object aliasing; acquisition carries a
  never-reset per-slot nonce that makes copied proofs stale; completion is
  the bound composition's exact GPU completion receipts; a copy failure
  leaves backing acquired until positive drain evidence; and latch is
  atomic generation-owned replacement whose retired scanout hit map dies in
  the same operation. After generation retirement an old acquired backing
  can finish its one drain transition but cannot latch or acquire again.
  Hosted tests drive complete frames through real Metal composition and
  compare scanout pixels and hit geometry across replacement, retirement and
  drain refusal.

- Networking evidence: NET-121 converts the Ethernet link mechanism to
  `EthernetLinkCore`, allocation-free over owner-supplied word and byte
  memory fixed before the link exists. The keyed pending-next-hop index,
  per-hop packet queues, destination-unreachable reports, input tag scratch
  and output framing scratch are fixed mechanism state; each held packet
  occupies one owner-configured packet slot, so admission remains packet-
  count backpressure rather than lazy allocation. Neighbor runtimes stay
  composition-owned behind the serialized `EthernetLinkRuntimes` access
  surface, and the hosted facade keeps array copies outside the kernel
  profile. The kernel-profile checker now includes `EthernetLink` for all
  three embedded targets.

- Memory evidence: compressed-shard evacuation can carry exact free-byte
  target buckets. Target selection scans only the fixed architecture-sized
  free-byte bitset and one bucket head rather than shard geometry, while the
  victim shard is suppressed so it cannot become its own best target. One
  bounded pass attempts at most 32 distinct occupants, moves immutable bytes
  without changing compressed-page identity or owner slots, and reports
  exact attempted, moved, failed and byte counts plus victim/target
  exhaustion. The memory kernel supplies the target heads and uses this
  production `evacuateShard` operation for its bounded maintenance quanta.

- Storage and power evidence: hosted zoned-block validation now proves that
  writes sharing one device-wide zone write pointer remain ordered across
  independent hardware queues even when the later write is more urgent and
  its queue is empty; only completion of the earlier write publishes the
  later one. The scheduler model also compares zoned media against the
  issuance rule through partial zones, zone-management operations, flush
  barriers, cancellation and restart replay. In power logging,
  `DeviceSleepLogClock` is explicitly noncopyable so the serialized
  noncopyable composition link can expose the Monotonic clock used by
  PW-151's unanswered-device record.

### Landed evidence supplement: sequences 17986–18014

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Boot and platform evidence: aarch64 PSCI mechanism admission binds its
  complete firmware evidence to the immutable handoff memory ownership map
  before the mechanism artifact exists (BO-135): on the device-tree path the
  complete tree extent is bound with the inventory binding's exact evidence,
  and on the fixed-ACPI-table path the binder rewalks every descriptor over
  the RSDP, XSDT and fixed table, so allocator overlap or missing
  non-allocator backing of the FADT is exact per-table evidence rather than
  a coverage question. The root platform gate wires the x64 supervisor
  protection-key probe in beside the user-copy and control-flow probes: one
  keyed supervisor leaf, IA32_PKRS write/access-disable enforcement and the
  gated writer's exact key-opening preservation execute through the real
  exception-entry and frame-return objects, with a processor model without
  PKS reporting the probe's own bounded absence marker rather than failing.
  The probe's refused-write verification is corrected so the key returns to
  write-disable before proving both refused writes stored nothing, because
  access-disable closes the verification read itself.

- Memory, IPC and user-mode execution: swap backing handoff composition
  joins tarwin-mm's owner-aware compressed-to-swap conversion with the virt
  director's swap-out backing-transfer machine, so no fault may newly
  publish a translation of the compressed block once conversion begins,
  every published consumer is proven gone in fixed bounded revocation
  quanta, and completion or cancellation finishes exactly the transfer
  whose mutation was attempted. The blocking large call's start is never
  wrapped in the memory manager's sleeping serialization because it may
  direct-switch; reply collection and call cleanup remain serialized memory
  work and the caller's park is never serialized. The LibTessera target
  probe exercises ring-backed ports whose rings live in the process's own
  pinned memory-object frames, so the process reads its completions without
  a kernel entry. The hosted conformance registry gains exact IPC limit
  cases for the power-of-two ring-entry range, the 65,536-byte channel
  message maximum and the 64-handle message maximum, each with exact
  boundary acceptance and refusal plus simultaneous boundary writers on
  separate hosted processors.

- Power and diagnostics: an unanswered device-power request is observable
  in the kernel log at the exact supervision boundary (PW-151):
  `DeviceSleepLogLink` writes the §28.1 `deviceUnanswered` entry from the
  exact request before forwarding the same invocation to the DeviceKit
  supervisor link, samples the Monotonic clock only after the log-list fast
  path says the entry is recorded, and never lets a full or busy log delay
  supervision.

### Landed evidence supplement: sequences 17966–17985

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Boot, machines and conformance gates: the SoC boot chain now boots with a
  platform-shaped memory inventory: the QEMU SoC chain describes RAM as more
  than 64 contiguous banks rather than one large reg entry, and the
  raw-payload memory-map scratch is sized from the discovered inventory
  instead of a fixed small machine shape, so every boot exercises the
  inventory shape real platforms produce. The root platform gate wires the
  kernel-profile preflight checker suite in beside the firmware and stage-0
  suites: the checker accepts exactly kernel/tessera modules with nounwind
  native bodies, non-empty instructions and the feature-free base bodies of
  assembly variant sets, refusing wrong profiles, platforms, module names
  and degenerate bodies. The x64 supervisor protection-key probe executes
  real keyed supervisor leaves, IA32_PKRS writes and the production x64
  exception-entry and frame-return objects in QEMU, measuring write-disable
  and access-disable enforcement plus the exact gated-writer key-opening
  shape. The Metal guest-relay conformance script now requires positive
  evidence rather than exit status alone: the pixel-exact pass line of both
  operations and the guest-relay device line must be present in the captured
  transcript, and no line may report the run NOT VERIFIED, so a boot that
  exits zero without relaying both passes fails exactly as a refused run
  does. The mirror-discovery packaging fixtures are built from real linked
  kernel images, because metadata derivation reads the kernel architecture
  from the kernel members and the discovery chain cannot be exercised with
  placeholder bytes.

- Execution, security and control-flow integrity: aarch64 user-process key
  material becomes process state only as one nonzero ten-word bank
  (SE-092): generation writes the five pairs into the caller-pinned bank
  and proves at least one word nonzero before the child may be claimed, and
  the canonical `ArmProcessKeys.bindUserFrame` repeats the owning-process,
  pinned-root, runnable-thread, dispatch-gate and live-generation proofs
  before writing only the pinned bank's kernel address into the frame,
  never key material. The hosted Mach message transport now sends complex
  send-once replies: port and out-of-line-memory descriptors travel in the
  same order the receiver adopts them, local validation of an answer never
  spends the right before Mach is invoked, and a failed answer,
  cancellation or destruction still releases the right exactly once even
  under concurrent attempts. Debug-image memory-map validation accepts a
  region ending exactly at the top of the address space without overflowing
  its end arithmetic, while one byte further remains no memory map.

- Storage, packaging, drivers and release tooling: TarwinArchive now serves
  the PAX extended-header and GNU long-name extensions rather than refusing
  the archives default writer formats produce: a per-file `x` entry's
  records are validated exactly and its `path`, `linkpath` and `size`
  override the header's name, link target and length for the one entry that
  follows, a GNU.sparse keyword rejects the mount because it changes how
  the file's bytes are laid out, a global `g` entry is consumed and
  ignored, GNU `L`/`K` entries supply long names and link targets, and the
  size field accepts positive base-256 binary big-endian when its first
  byte's high bit is set. The tvgpu hosted Metal machine proves exact
  power-loss failure ownership both for a ringed command the pump never
  consumed — one failure receipt with the command's exact identity, one
  interrupt edge, untouched target bytes, a faulting doorbell and
  wire-visible quarantine — and for a rendered-but-unreleased frame, where
  the exact failure follows the published rendered receipt in FIFO order
  while the command ringed behind the terminal frame never executes or
  produces a receipt. Release automation refuses releases of commits
  outside the mainline: `check_release_commit.sh` answers reachability
  through GitHub's compare endpoint, accepting identical or ahead and
  refusing behind or diverged, retrying once and failing closed when the
  API cannot answer, wired into both the plan job before the build matrix
  and the publication re-check beside the tag. These remain host, emulator,
  compile-gate and release-tooling development evidence, not release
  acceptance evidence.

### Landed evidence supplement: sequences 17943–17965

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Boot, devices and conformance gates: the SCMI driver now implements pin
  control beside base, clock, voltage, reset and power in the versions of
  SCMI 1.0 to 3.2, with pin states selected, replaced and released and pins
  configured through small bounded command sequences rather than scans of
  every resource, and pin-group membership inverted once for per-pin
  answers. The PS/2 input driver supports ALPS protocol version 3 Pinnacle
  and Rushmore touchpads: generation detection from the command-mode
  firmware response, trackstick probing and DualPoint configuration,
  absolute-mode register programming at the zero base and c2c0, two-contact
  precision touchpad reports with the sticky opposite corner, firmware
  finger count and zero-pressure fluke filter, and the register
  conversation reapplied on resume. PCIe shared virtual addressing evidence
  represents a zero PRI outstanding-page-request capacity exactly, refusing
  only contradictory allocation state rather than the zero maximum itself.
  The root platform gate now wires the boot-composition host suites in: the
  kernel composition's firmware package walks the static ACPI tables of
  x64's processor enumeration and reset exactly as the linked kernel
  compiles them, and the stage-0 packager's suite proves the W0 image and
  boot-set production, as portable host integration of the boot chain.
- Execution, memory and control-flow integrity: aarch64 user process PAC
  keys are separated from memory topology, with the final user-return gate
  binding the process PAC bank before publication of the frame; the aarch64
  control-flow-integrity installation is exported as the global entry
  symbol `tarwin_aarch64_install_cfi`. rv64 initial thread state binds the
  validated shadow-stack proof — physical root, thread stack byte count and
  shadow pointer exactly at the extent's upper bound — instead of a bare
  user SSP. Linkage validation requires every TLS relocation slot to lie in
  the file-backed part of the image's PT_GNU_RELRO header at the same image
  displacement, since a load-time TLS slot is read-only after relocation
  sealing. The SMP scheduling probe proves hot-plug sleep timer evacuation:
  evacuating a processor moves every sleeping resident to the surviving
  processor with its armed sleep timer, so the original deadline arrives
  neither early nor from the evacuated queue. The hosted machine's per-CPU
  deadline comparator is bound to the deep timer lane's architectural
  hardware (TS-188): arming replaces the previous program exactly, disarming
  withdraws an already pending timer interrupt, and hosted validation
  delivers a boot timer exactly when the counter crosses the closing window
  with a two-CPU UTC step machine-complete only after the remote lane
  reprograms its own comparator.
- Storage, packaging and virtualization: on zoned media every write, FUA
  write, write-zeroes or atomic write waits for earlier ones in the same
  zone however disjoint their blocks are, because they share the zone's one
  write pointer, while writes in different zones remain independent. The
  image verifier reports a complete segment census over every ELF program
  header — load classes, PT_TLS, PT_GNU_RELRO, PT_NOTE and all other header
  types — as reporting over bytes already admitted, never a second
  admission rule. The tarwin-ipc large-transfer copy-on-write composition
  is now gated as freestanding Embedded Swift for all three targets beside
  the core package. tarwin-hv proves aarch64 nested stage-one walks end to
  end over real radix tables, with a user read-only dirty-bit-managed leaf
  clearing AP[2] atomically before a write proceeds. tvmm's virtio-sound
  device retains the exact bytes of each waiting head command and
  re-presents them on retry rather than regathering memory the
  still-uncompleted driver could have overwritten. The Metal host
  completion check validates the exact TMC1 epoch, serial, surface and
  phase rather than merely a matching phase byte. These remain host,
  emulator, compile-gate and release-tooling development evidence, not
  release acceptance evidence.

### Landed evidence supplement: sequences 17900–17942

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Boot, devices and conformance gates: W1 stage-1 verification now walks the
  protected firmware-measurement log exactly once, requiring the ordered
  PCR 8 archive and PCR 9 configuration extend events to carry exactly the
  reserialized digests, applying the developer-mode statement rule and
  comparing complete PCR 8/9 replays against live register reads before the
  pre-init PCR 10 replay is returned; `initSHA256` covers the entire signed
  init ELF rather than its archive directory entry, build ID or rounded
  code range. tarboot's SoC payload sizes its memory inventory exactly by
  counting the immutable device tree before reserving bank and reservation
  storage instead of shaping the payload to a fixed small machine limit.
  PCIe shared virtual addressing admission decodes real ATS, PRI and PASID
  capability evidence with ACS translation blocking, exact PASID-width and
  PRI-allocation selection and malformed-evidence refusal, implementing the
  remaining feature row of DV-062. Mirror-discovery validation materializes
  each HTTP/1.1 request as one immutable byte array rather than borrowing a
  string encoding that could mutate underneath the in-flight transfer. The
  platform gate now boots the x64 processor-admission probe beside the other
  embedded probes, the x64 user control-flow probe executes real CET state
  across the syscall-entry and IRET user-return objects in QEMU with
  incapable emulators reported as explicit non-evidence, and the tarwin-power
  nested packages normalized their test layout to lowercase `tests`
  directories with no behavior change.
- Memory, hypervisor and virtualization: compressed-pool evacuation victims
  are indexed in caller-pinned victim-heap metadata keyed on exact free
  bytes, so the kernel memory-pressure composition answers victim selection
  from the heap root rather than scanning shard occupancy. Background
  LZ4-to-zstd recompression now joins the backing-transfer epoch composition:
  completing the transfer closes the old reverse-index ledger epoch for
  every later admission, and a still-live clone-shared source reopens
  honestly on its next fault. tvmm retains the exact guest input bytes of
  each waiting balloon command, so a memory-service retry never reinterprets
  bytes the still-uncompleted driver could have overwritten, with reset as
  the cancellation point that drops the retained snapshots. Nested
  stage-one translation is proven end to end through the machine's real EPT
  and sv48x4 stage-two radix tables with non-identity translations at both
  levels, hardware access-state updates pinned in machine memory at the
  translated table locations, and reflected permission faults naming the
  faulting virtual address while writing nothing.
- Execution, security and diagnostics: x64 supervisor shadow-stack
  activation is a canonical proof composition with exact preactivation and
  postactivation control-word and SSP evidence and deliberately no returning
  install wrapper, because activation rewrites only its direct caller's
  return edge (SE-091). The hosted task gate and TLS veneers preserve x17
  across the native bridge so a gate or TLS access cannot corrupt live user
  state (TA-018). Hosted exception-service release restores captured prior
  exception ports exactly once, then drains already-accepted requests through
  an independent control port rather than abandoning them. KMetal implements
  sparse resource binding under section 22.7 rules 4 and 5 with exact region,
  backing, context and epoch validation. The remote debug stub answers
  `qXfer:memory-map:read` with a canonical XML document derived from typed
  composition region facts, treating an overlapping, wrapping or unordered
  region list as no memory map at all (OB-125). These remain host, emulator,
  compile-gate and release-tooling development evidence, not release
  acceptance evidence.

### Landed evidence supplement: sequences 17880–17899

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Distribution, boot and validation: served-mirror checking now closes the
  discovery half of release distribution. After authenticating the package
  under installation trust, `mirrordiscoverycheck` derives the canonical
  TRM1 metadata, fetches `train.trm` and the mirror root's `catalog.trc` as
  bounded whole documents over the same plain HTTP/1.1 transport, requires
  the metadata bytes to reproduce the authenticated train exactly and
  requires the canonical catalog entry's train facts and metadata binding
  to match. x64 multiprocessor-wakeup discovery now carries the complete
  checksum-covered ACPI root chain into early-boot ownership validation
  before either a present mailbox or an absent-mechanism answer becomes
  firmware evidence (BO-134). Host-suite path validation normalizes `.` and
  `..` lexically while checking every real component with exact case, and
  the platform gate now compiles the architecture entropy adapters for all
  three freestanding targets. An intermediate expansion of the driver test
  loop was corrected in the same fold because `drivers/rtc`, `drivers/usb`
  and the nested KMetal address/fence test graphs still conflict with the
  train's macOS 26 floor; no additional driver-suite evidence is claimed.
- Execution, memory and networking: process creation's exact single-handle
  kernel move now propagates transfer withdrawal through
  `RevokingHandleTable.takeForKernel` only after exact object and rights
  revalidation (RV-005). Loader page-in entry points prove the writable
  frame and witness scratch disjoint from the immutable image file as well
  as from one another and the page-index storage before the first storage
  read, with fault-entry refusal reported as unavailability rather than a
  signature failure. UDP endpoint mailboxes are fixed-memory `UdpMailboxCore`
  mechanisms: receive, direct-fill, egress, multicast and cork state occupy
  owner memory fixed before binding, direct fills carry tokens rather than
  closures, buffer budgets move only inside their memory and the hosted
  object/array facade remains outside the kernel profile (NET-120). Static
  image conversion consumes zero-addend DISPATCH64 source fixups in
  non-kernel images by proving each field's immutable featureless fallback
  word in `.data.rel.ro`, canonicalising the generated TLD1 v2 field table
  without rewriting the field and refusing competing authorities, malformed
  placement or kernel-role use. The three SMP scheduling probes now compose
  scheduler wakes through per-CPU deep deadline centers and token-3 scheduler
  registrations instead of folding every wake directly onto the architectural
  comparator.
- Power, diagnostics and object lifetime: terminal wake-lock expiry and
  revocation are observed through a machine hook at the serialized power-state
  transition before PEER_CLOSED publication, and the kernel log turns the same
  attributed terminal state into the §28.1 wake-lock entry without logging
  ordinary release or active locks (PW-150). The kernel block-port tests now
  model close, retention, final release and deinitialization exactly, proving
  that a closed port refuses new work while an I/O reservation's retention
  keeps destruction ordered until the last release. These remain host,
  emulator, compile-gate and release-tooling development evidence, not
  release acceptance evidence.

### Landed evidence supplement: sequences 17865–17879

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Memory and boot: volatile purge now cancels every backing transfer
  prepared for an object whose discard cannot run in the opportunistic
  quantum, including earlier pages of that object, so live users are not
  stranded behind pre-effect pressure work while completed revocations
  remain real progress. UEFI panic-record handoff validation now rejects a
  remembered variable below the first MiB because tarboot's fresh placement
  never uses that range; the exact non-volatile boot-services variable form
  and page-aligned extent validation are unchanged.
- Architecture and virtualization: x64 processor admission has a live QEMU
  probe in which production CPUID/MSR capture, feature decoding, processor
  identity and machine-wide accumulation are checked against independent
  harness models, with exact fail-closed behavior for truncated or tampered
  evidence and both correct complete and incomplete machine verdicts
  reported. rv64 wired MSI now models exact APLIC edge/level pending and
  resampling behavior, masked retargeting and genmsi ordering; the QEMU
  probe proves genmsi synchronization and a real-time-clock level asserted
  before unmask. Nested virtualization gains a hardware outer-CPU
  coordinator in which reflected inner exits complete the outer nested-entry
  instruction before re-entry, outer interception wins, counter scaling
  composes and outer, nested-entry and inner instruction work share one
  exact budget.
- Devices and presentation: USB CCID keypad readers can perform secure PIN
  verification and modification, serializing the CCID PIN structure and
  keeping entered digits inside the reader while preserving exact timeout
  and cancellation evidence. KMetal presentation enforces negotiated output
  protection at admission and again immediately before publication of a
  waiting frame; a downgrade never submits the protected source, fails only
  that frame and cannot be widened through exported presentation. virtio-fs
  pre-effect host backpressure retains the exact gathered FUSE frame bytes
  per queue and retries those bytes rather than rereading driver memory the
  uncompleted guest may mutate; reset remains the cancellation point. These
  remain host, emulator and driver-contract development gates, not release
  acceptance evidence.

### Landed evidence supplement: sequences 17837–17864

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Loading, execution and memory: static image conversion now carries native
  binding loader records exactly. `.rela.dyn` remains the only source of the
  output RELR table; validated input `.tirload` authenticated, import,
  runtime-entry, dispatch, TLS, GPU, feature and TLD1 v2 dispatch-field
  tables are re-emitted byte-exactly, while allocated `.tirimport` and
  `.tirfeat` content keeps its exact RELRO placement and foreign relocation
  writes never leave the producer. Exact syscall dispatch is now the
  allocation-free kernel module `TarwinSyscallExact`, with the edge module
  reduced to the hosted conformance oracle and the same dispatch code held
  by the three-architecture kernel-profile gate (EX-218). W1 user code
  demand paging can serve one raw fault through the plan's reservations:
  refusals write nothing, verification failure forfeits the process with
  CodeSignatureInvalid, and a prepared frame carries exactly file bytes plus
  trailing zeroes without installing a PTE. Compression byte-buffer witness
  operations are declared any-context for the kernel profile without a wire
  or memory-format change.
- Security, devices and virtualization: architecture entropy adapters now
  present FEAT_RNG/TRNG, RDSEED and Zkr through the canonical bounded health
  collector, with rv64 partial-sample preservation and terminal DEAD or
  malformed evidence (SE-090). Shared-virtual-address binding authenticates
  a presented consent proof against the exact live lease and manager-owned
  consent before any IOMMU attach, retains the proof in the PASID record and
  exposes indexed consent lookup for exact revocation and retirement. Block
  DMA vector disjointness now handles vectors reaching the final byte of the
  u64 IOVA space without wraparound hiding overlap. Hosted TRFS rename
  reports unsupported atomic no-replace/exchange modes exactly rather than
  as I/O damage. tvmm retains the exact bytes of a transmit packet refused
  by vsock host backpressure even when the guest rewrites its still-owned
  descriptor memory, and the hosted MosaicMetal whole-device service composes
  lane lifecycle, terminal pre-surface evidence, reset/power-loss ownership,
  serialized service and exact registered-memory blits through a real Metal
  queue.
- Validation and release: hosted conformance evidence is created before the
  first case, each completed capture is written immediately, unsafe machine
  tokens and case-insensitive duplicate capture names are refused, and the
  index finishes the run. Platform and host-suite wiring now uses the
  tree's lowercase power-probe paths, preflights literal harness script
  references and checks exact-case file existence so case-insensitive macOS
  volumes cannot hide wiring broken on case-sensitive systems. Release
  automation binds every planned artifact to the SHA-256 digest its builder
  staged before the artifact-service round trip. These remain development,
  host/emulator and release-automation gates, not release acceptance
  evidence.

### Landed evidence supplement: sequences 17816–17836

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Boot, platform and architecture: ACPI processor inventory admission now
  binds the complete checksum-covered RSDP/XSDT/MADT root chain to immutable
  handoff memory ownership before the inventory artifact exists, with the
  one-pass location evidence carried rather than re-read and allocator
  overlap terminal per table (BO-133). The rv64 QEMU boot machine can
  compose the platform RISC-V IOMMU on explicit request where firmware
  programs it, requiring QEMU 11 for a RIMT covering every requester ID.
  aarch64 publishes live user permission-overlay state to each CPU's
  exception entry under machine-wide FEAT_S1POE evidence, separating the
  running thread's POR_EL0 value from the translation mechanism. The rv64
  cache-block zero probe proves the production Zicboz span loop exactly on
  QEMU, and the rv64 system-reset probe proves SRST discovery and the
  terminal ECALL sequence at the machine boundary; both are wired into the
  platform gate.
- Execution, memory and power: process-load memory ownership is proved
  before any object or mapping is made, so staging or the page frame can
  never rewrite the immutable file or protection plan the load and its
  rollback still read. Job realtime ceiling validation refuses resetting a
  stated cap to inheritance as a loosening and validates explicit caps
  against the current effective ceiling, completing the JT-010 semantics.
  Sleep entry is a machine comparator-disarm rendezvous over an irreversible
  clock publication (TS-187): exactly one suspended clock is published, the
  initiating lane's comparator is disarmed before remote delivery is
  accepted, a superseded ticket is explicit uncertainty rather than
  permission to rearm, and delivery retry arranges exactly the incomplete
  captured targets. Work-interval frequency composition is proven end to
  end: an active interval's completion history reaches the cluster
  frequency pass as an independent demand floor in the hosted world and the
  SMP scheduling probe.
- Devices and validation: ACPI GPIO line direction configuration commits
  the grant's direction in the same critical section as the controller
  operation, so no concurrent read observes configured hardware while the
  endpoint believes the line unconfigured. The hosted user-mode ABI lane
  joins the conformance host-suite registry: LibTessera's native call
  transport, port-ring waiting, seeded random fast path and hosted image
  trap rewrite run as machine-checked host evidence beside the block
  kernel-ports and kernel QoS suites, without claiming verified guest
  application execution. These remain development and host/emulator gates,
  not release acceptance evidence.

### Landed evidence supplement: sequences 17697–17815

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Boot, memory and loading: UEFI runtime-service tables and entry points,
  complete device trees and the UEFI panic-record extent are now bound to
  immutable memory ownership before use. Raw-SoC kernel placement draws
  virtual and physical positions from fresh entropy while excluding every
  static reservation and already pinned extent; adjacent memory nodes remain
  one contiguous backing extent without releasing unaligned interior memory.
  Loader attachment generations continue to reject stale image mappings,
  W1 executable demand paging captures the two authenticated RX segments
  through recomputed BLAKE3 witnesses, batch closure installation publishes
  the late-TLS surplus before answering and rolls the whole batch back when
  that finish cannot be published, and late-TLS initialization rollback is
  covered directly. Device page requests carry never-reused page-table
  binding epochs, zero is unauthenticated, and requests queued across unbind
  cannot be serviced by a replacement binding.
- Execution, scheduling and security: job policy carries an inherited
  realtime reservation cap (JT-010) through lifecycle's scheduler/I/O
  projection (TA-017). `Object.waitAsync` and timer arming report fixed
  observer/completion storage exhaustion as `OutOfMemory` rather than
  handle exhaustion (EX-216/EX-217). Hardware entropy collection is
  canonicalized with bounded waiting, continuous health failure, complete
  secure-element samples and volatile erasure of incomplete output (SE-089).
  Sleep resume is a machine clock-refresh generation that discards stale
  comparator-program beliefs before reprogramming each target (TS-186).
  aarch64 exposes user guarded-control-stack state through the production
  trap and first-entry boundary only after machine-wide FEAT_GCS evidence,
  rv64 gains validated whole-block Zicboz zeroing, and Mach-hosted messaging
  adds guarded receive-right transfer and exact audit identity evidence.
- Devices, storage and networking: exact IOMMU attachment plans and
  device-tree inventory ownership are composed fail-closed; block QoS is
  wired to kernel scheduler standing state; removable batch launch starts
  every valid partition in disk order after validating it before ring
  allocation; legacy UFS transfer slots complete independently; USB serial
  supports the FT8U232AM; ACPI GPIO lines are enumerated and scoped exactly;
  writable FAT allocation modes are implemented with power-cut and semantic
  coverage; raw endpoint mailboxes move into fixed owner memory; and the
  hosted transmit bridge owns its TxBridge storage.
- Graphics, virtualization and input: hosted MosaicMetal execution is bound
  to trapped doorbells, completion interrupts and registered memory backing;
  retired devices are quarantined, frozen queue priority is carried, and
  mediated-queue authority is rechecked at publication. Nested virtualization
  preserves cancellation precedence and batches control-page translation so
  entry/writeback cost does not grow with history. tvmm retains waiting
  virtio-blk, virtio-net and console output exactly across backpressure and
  corrects TX queue notification. ALPS v1, v2 and v6 touchpads are decoded.
- Validation, release and diagnostics: no-acknowledge remote debugging is
  negotiated only on reliable transports (OB-123), stop replies carry exact
  expedited frame/stack/program-counter registers where the composition can
  prove them (OB-124), and their evidence is exercised. The user-trap probe
  validates exact syscall instructions and compiles embedded trap sources.
  Power-boundary, aarch64 performance, rv64 CPPC and system-transition
  probes are wired into the platform gate; compile-only integration gates
  go through swiftq; kernel-ports and power-ports test layouts use the
  tree's lowercase spelling. Complete mirror release trees can be staged
  with canonical catalogs. These remain development and host/emulator gates,
  not release acceptance evidence.

### Landed evidence supplement: sequences 17645–17696

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Execution, memory and security: lifecycle admission now charges the fixed
  scheduler/I/O policy-projection capacity it reserves for every process
  (TA-016). Incomplete compression backing transfers are cancelled before a
  bounded revocation quantum returns. Loader image-instance mappings remain
  bound to their attachment generation after reuse, native-image conversion
  carries the non-loaded GPU, RIDL, dependency, bridge and runtime metadata
  byte-exactly as signed evidence, and verified W1 user images are staged
  into disjoint private reservations only after total pre-write validation,
  with the one eager import written exactly once in the architecture's raw
  or signed form. rv64 vector state copies honor `vstart`, aarch64 preserves
  user POR_EL0 when FEAT_S1POE state is live, timer creation distinguishes
  fixed-pool exhaustion from the per-process quota (EX-215), published
  translation shootdowns are abandonable and repairable without stale target
  work satisfying the repair (SY-046), and hosted boot entropy is consumed
  exactly once even when random-service construction is refused (SE-088).
- Boot, release and validation: tarboot admission retains its allocation-
  free shape. Hosted recovery conformance exercises production slot
  reinstallation and repair over real TRFS media, power cuts and the hosted
  TPM protected-slot object. The production user-mode `TarwindKernelTests`
  target is both registered in the host-suite catalogue and run by the root
  macOS platform gate beside the conformance-composition checks. Train
  release discovery gains canonical TRC1 catalogs whose entries are derived
  from exact TRM1 bytes, canonicalized across trains and architectures,
  atomically emitted and reproducible through `catalogcheck`; those catalogs
  are discovery evidence, not installation trust.
- Devices, virtualization, graphics and networking: KMetal command buffers
  record exact stage-barrier ordering evidence, Mosaic surface rebinding is
  admitted only after the lane's frame, copy and retained-completion state
  drains, and the platform gate wires the block kernel-ports compile gate.
  The hardware-validated Linux guest integration boots a real Linux kernel
  through host KVM and, where nested VMX exists, through Tarwin's Intel run
  path. VMX TSC scaling covers multiplier programming, reads, writes,
  deadlines, migration and capability refusal. Split-virtqueue completion,
  virtio-input scatter and virtio-rtc request/alarm publication now retain
  ownership exactly across interrupted memory operations. Removable servers
  can serve one re-authenticated partition range, Cypress touchpad decoding
  corrections landed before reliance, x64 VT-d can encode remappable MSI
  messages, tarwin-net fixes accept-queue capacity and linear loopback
  draining (NET-117), and the SMP probe exercises governed idle-state
  selection.
- Diagnostics: the remote debug stub implements the binary memory-read
  packet with the same whole-snapshot failure ordering as hexadecimal reads
  (OB-122). These remain development and host/emulator gates, not release
  acceptance evidence.

### Landed evidence supplement: sequences 17593–17644

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Platform, boot and time: the rv64 system-reset probe proves the production
  SRST presence primitive and terminal system-reset ECALL sequence at the
  firmware boundary under QEMU/OpenSBI, and the x64 MONITOR/MWAIT power idle
  port itself runs on QEMU through `X64IdlePort` — admission and rejection,
  early wake-word stores, real timer wakes in taken and held-pending
  interrupt delivery, register preservation, withdrawal and residency
  accounting (PW-147). Published clock-refresh generations are explicitly
  abandonable: withdrawal of exactly the active ticket from every captured
  mailbox under the generation reservation, completion preserved when every
  target already acknowledged, and repair admission only after withdrawal
  (TS-185). Hosted memory range validation refuses wrapping addresses and
  non-page-multiple sizes before any host memory operation.
- Execution, memory and security: lifecycle footprint mutation exists only
  as term-wise publication edges with the raw total-footprint setter removed
  (TA-015). The compressed pool evacuates victim shards during aging through
  a continuation that finishes the same evacuation across bounded passes.
  Timer objects are accounted per creating process against the §32 live
  timer-object quota with exact generation-safe release. Every unsafe
  construct in the reclamation and virtual-memory handoff packages is marked
  exactly once under strict memory safety with no behavior change. The
  kernel image linker carries native dynamic exports in linked images, and
  closure-batch rollback clears installed-image output evidence before
  placement and again when rollback starts.
- Devices, storage and networking: x64 VT-d translation retires device
  mappings exactly one leaf at a time with the retired leaf bound to the
  pin owner's page-selective invalidation. PS/2 supports Cypress precision
  touchpads with exact identity, metrics, absolute-mode and packet decoding.
  USB mass storage serves optical units read-only at their medium's
  geometry. TRFS mounts partitioned removable media through the canonical
  confined byte-range window and the hosted MBR/authenticated-GPT probe.
  tarwin-net keeps lent connection-slab memory lent until the connection
  over it ends. LibTessera's DeviceKit validates DeviceRoot records strictly
  against their exact widths and enumerations.
- Hypervisor, reference VMM and graphics: virtio-fs and virtio-console
  retain a validated chain head plus an immutable snapshot inside the device
  across backpressure, retry before younger work and transfer ownership
  exactly once at completion with reset as cancellation. MosaicMetal
  executes commands through the ring transport, and the hosted Metal
  composition and presentation validations are wired into the platform gate.
- Composition, diagnostics and suites: `TarwinBlockKernel` is the production
  IoPorts adapter over the kernel's real completion-port objects. UEFI
  runtime services are invoked under exact nonblocking reentry serialization
  through the one noncopyable caller the composition vends. The remote debug
  stub reports exact stop causes through both transports. The SMP scheduling
  probe runs governed frequency passes over synthetic operating points, and
  the platform gate wires the MWAIT idle probe, the Linux IPC round-trip
  comparator, the hosted Metal checks and the kernel net-wake checks.
  Release automation gains authenticated local mirror staging with hardened
  byte comparison. These remain development and host/emulator gates, not
  release acceptance evidence.

### Landed evidence supplement: sequences 17543–17592

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Platform, boot and execution: boot-set image links now carry exact TLS
  templates for non-kernel images while kernel images still refuse TLS, the
  hosted loader resolves DISPATCH64 fields to the same addresses as their
  dispatch slots with per-field pointer signing, and rv64 has bare-metal
  boot-entry and SBI system-reset probes. Scheduler reclassification remains
  processor-local, recursion-bound analysis distinguishes direct self-edges
  from indirect cycles, and channel-call providers join the
  three-architecture kernel-profile gate. Kernel randomness consumes the
  exact-once boot seed through an erasing terminal handout.
- Devices, storage, power and time: clock refresh republishes external UTC
  projections inside the same snapshot before comparator repair. The
  production kernel packet-wake dispatcher lends the pinned wake-source
  registry and rollback scratch through one serialized operation. Device-tree
  direct IOMMU evidence composes exact translation ownership and alias
  groups; x64 VT-d invalidates remapped interrupt entries according to
  capability evidence and proves retargeted delivery on QEMU. USB serial
  covers FTDI HP/HA channelled bridges, PS/2 covers legacy Elantech
  touchpads, and TRFS external references are exercised explicitly by the
  platform gate.
- Hypervisor, reference VMM and graphics: the SVM run path completes AVIC
  incomplete-IPI trap exits through the xAPIC/x2APIC command-register model.
  Virtio-pmem retains a pending flush descriptor chain exactly ahead of
  younger work, and the virtio QTest fixture can bridge frames through an
  fd-backed network attachment. MosaicMetal revalidates trusted execution
  deadlines at buffer/encoder creation and immediately before commit, with
  expiry during encoding a definite non-submission that leaves lane state
  and pixels unchanged.
- Updates, packaging and hosted evidence: update download backing files are
  opened, exclusively locked, grown without truncating resumable bytes,
  synchronized and unlocked deterministically. The hosted live-update case
  exercises production path selection, PCR 11 measurement, snapshot
  migration and refusal disposition. macOS train releases gain validated
  canonical ZIP64 transport archives, the signed boot-set fixture is
  regenerated through the production pipeline, and the hosted warm-remount
  runner proves ordered boot/measurement evidence plus data-file survival.
  Mach port lifecycle notifications are primitive owned messages in the
  hosted transport. These remain development and host/emulator gates, not
  release acceptance evidence.

### Landed evidence supplement: sequences 17489–17542

The table above remains the milestone summary; this supplement records the
Tarwin implementation evidence landed after the previous audit fold without
changing the release-blocked status.

- Platform and boot: heap establishment now requires both the exact-once
  boot-seed handout and admitted measured-boot evidence. The aarch64
  syscall-entry probe executes EL0 code through the production vector entry
  and proves exact frame restoration plus the four full-width x0–x3 result
  contract; x64 VT-d queued invalidation is encoded and exercised by a live
  COM1 retargeting probe; aarch64 processor evidence decodes FEAT_S1POE;
  and the rv64 processor-admission probe reduces real OpenSBI/QEMU device
  tree, SBI and `vlenb` evidence through the production decoder.
- Execution, memory and security: LibTessera canonically produces the
  defined System events and rejects event byte strings that cannot be one
  whole aligned wire-format message. Work-interval boosts are applied to
  resident processor state without switching a remote processor. Memory
  reclamation separates compression-cold from coldest recompression/swap
  eligibility, and volatile purge is joined to backing-transfer epochs.
  The complete loader core compiles allocation-free on all three kernel
  targets; late TLS proves thread-list, ordering and copy scratch disjoint
  before writing. Lifecycle standing and footprint work drains fairly in
  FIFO order. `KernelSecurityBoot` composes boot-state,
  randomization, hardening, speculation and keyring admission as one
  all-or-nothing transition.
- Devices, storage and GPU: PS/2 resume resets Elantech before
  redetection. TRFS adapts fixed-sector media to byte-range volumes and
  mounts removable FAT/exFAT servers over hosted block images. USB4
  power-down sleep tears down tunnels and rebuilds the fabric at resume.
  Machine inventory publishes exact IOMMU translation programming
  identities and kernel-owned translation-unit windows. KMetal queue
  timeline waits and signals are ordered around deferred serial-frame
  publication with fixed bounded operation storage.
- Hypervisor and reference VMM: `SVMGuestCpu` implements the AMD VMRUN
  loop over the real VMCB page, including event injection and redelivery,
  interrupt windows, CPUID/APIC/MSR answers, control-register policy,
  MMIO and port-I/O exits, hypercalls, halt semantics, entry-failure
  quarantine and extended-register snapshots. Virtio entropy retains a
  waiting descriptor chain inside the device without publishing partial
  ownership, retries it before younger work and cancels it only at reset.
- Diagnostics and suites: the remote debug stub implements the bounded
  all-stop `vCont` subset (`c` and single-processor `s`) instead of an
  approximated independent-CPU model. The platform gate uses the canonical
  case-sensitive power-probe `Tests` paths and no longer carries a dangling
  block-QoS embedded-check path; the rv64 processor-admission probe is
  wired into the same gate. These are development gates, not acceptance
  evidence.

### I/O evidence and open gates

The [device package](../tarwin-device/README.md)
documents the cold Arm firmware-style queue reset and SMMUv3 all-abort stream
table. Both QEMU PCI requesters are denied their former queue pages with
either low MMIO or the pinned 512 GiB high MMIO window.

In the separate [Arm EFI guest fixture](../tarboot/tests/FirmwareProbe/README.md),
the platform owner observed `streamsDenied` after EDK2 ExitBootServices and
before copying the detached signature bytes on **both** layouts. With high
MMIO enabled, the guest checked all eight pages of the two BAR4s with
`AT S1E2W` for writable, identity-mapped Device memory before touching either
endpoint. This checks the CPU mappings; the hosted QEMU traces above test
DMA denial. Low-only remains the default. This gate-only run stops before
kernel installation. In a [separate fixed, single-CPU, non-restorable Arm debug
run](https://cairn.sunday-cloud.com/tessera/changesets/4096), the signed kernel
entered at EL2, reverified the boot set and extended PCR 10. Neither run
demonstrates signed init or EL0 entry, a guest-profile boot, a production signer
or DMA exclusion across restore. The platform's separate read-only
VMGENID aperture test exercises generation rotation, not restored DMA exclusion.
No hotplug, passthrough or physical
DMA/ATC evidence. DeviceRoot manager acquisition, native syscall/VM pins,
IRQ delivery, suspend/wake, hardware storage recovery, production TCP/IP,
native KMetal/MosaicDisplay integration and same-hardware Linux budgets remain open.
The [TRFS fixture](../trfs/TRFS.md) is also exercised by the [three-guest
storage check](../conformance/check-storage-guest.sh). Each guest authenticates and
checks the intact 4096-byte file page and rejects a changed payload. Its backing
is a read-only plaintext monitor disk, not a signed boot set, physical controller or
recovery test. The [sector encryption check](https://cairn.sunday-cloud.com/tessera/changesets/4160)
is separate; the guest run did not mount an encrypted volume.

On the [hosted q35 NVMe model](../drivers/nvme/README.md), a translated Write Zeroes
cleared three interior blocks. A separate DSM discard covered eight blocks at LBA 64;
every byte outside that range was unchanged. Discard does not establish zeroing or
flash reclamation. The [GPU doorbell grant](../tarwin-gpu/README.md) retains the
process until CPU unmap and translation invalidation are acknowledged. That result
uses a mock VM, not native page tables or GPU hardware. Whether a doorbell page may
be granted at all is decided from what the client's translation and the page's
backing enforce: ordinary device memory is refused for a native process, and the
paravirtual GPU's trapped page is granted. Those are host-test results against the
device-model type. On the aarch64 QEMU machine the conformance guest is the hosting
machine itself (below); tvmm does not trap the page for a guest yet.

`sh conformance/check-gpu-guest.sh` boots the conformance guest on the aarch64, x64
and rv64 QEMU machines and runs the §22 GPU cases there (memory charging, the
device-local aperture, fences, address spaces, the user-mode queue pair, presentation
deadlines) and the KMetal driver contract presenting through the paravirtual GPU, with waiters, the queue's
device end and the paravirtual GPU's device model on processors of their own. This is emulator
evidence with no address space and no GPU hardware. The same script then runs
`gpu.doorbell-revocation` on all three machines: the image (at EL2, in HS-mode on a
hart whose hypervisor extension the plan turns on, or as the host of an SVM guest on
an emulated processor with nested paging) runs a kernel (EL1, VS-mode, CPL 0) and a
client (EL0, VU-mode, CPL 3) under a second-stage translation that leaves the
doorbell page unbacked and gives each access to the paravirtual GPU's doorbell
model. The client's stores complete as one coalesced edge, its load and its fetch
come back to the kernel as faults, and after the slot's grant record revokes the
mapping a store faults in the client's own translation and reaches no device
(decisions GP-046, GP-057, GP-058). The x64 run is QEMU's emulation of SVM, not a
hardware one, and there is no Intel VMX case.

| Hosted QEMU (arm64, x64, rv64) | Demonstrated | Still unverified |
| --- | --- | --- |
| [virtio-net](../drivers/virtio/README.md) | Stable MAC, carrier, MTU; isolated two-NIC UDP, including [IPv6 with padding-only Hop-by-Hop and Destination Options](../tarwin-net/README.md); ARP/ND, SLAAC, active/passive TCP against libslirp. | Other IPv6 extension options, multi-queue/RSS, offloads, native guest bindings, full TCP conformance and physical line rate. |
| [virtio-gpu](../drivers/virtio/README.md) | Fenced 2D resource and backing lifecycle; every pixel of the captured QEMU scanout matches. | 3D/Venus and live Metal/MosaicDisplay, native guest services, physical fences, presentation deadlines and bandwidth. |
| [virtio-input](../drivers/virtio/README.md) | Serialized ids/name/serial/absolute configuration decode, whole-record event/status queue validation, completion clamping, drain-before-release retirement, multi-buffer out-of-order completion ownership, fail-closed consumption of malformed used entries even with no live buffer, and deterministic device-response fuzzing of completion timing/content and pin ownership. | QTest device-model execution, force-feedback upload, input subsystem and MosaicDisplay integration, physical interrupt, continuous watchdog-protected fuzz deployment and booted-guest evidence. |

### How to repeat host tests

The [Mac presentation check](../conformance/metal-integration) runs the actual guest-driver
encoder, TVMM grant and sequence checks, and the MosaicMetal hosted-backend render/blit executor on a Metal
command queue. The bounded hosted pass also covers failure recovery and adversarial input:
stale completions, out-of-order release, indeterminate or never-submitted commands, expired
deadlines, GPU failure and drain timeout preserve exact lease ownership; malformed TMS1 wire
input, wrong epoch, surface, source or dimensions, and source-target aliasing are rejected
before pinning. All 3,072 BGRA8 pixels matched for each offscreen frame on the Apple
paravirtual GPU, both in the original surface and in the separate compositor output. TMC1
phase 1 follows rendering; phase 2 comes from the completed offscreen copy in the I/O v5
Mosaic compositor. No display latch is inferred. In a second run, allocation-disabled debug kernels
on Arm, x64 and RV64 emitted the commands and consumed both host receipts over a fixed-buffer
monitor relay. The guest's driver checked that the frame became reusable only after release.
These are real guest instructions and offscreen GPU work, not a signed W1 boot, native display
service, physical scanout or W4/W11 acceptance.

Arm and RV64 protection diagnostics also collect two successive CPU write epochs: a store
faults on a write-protected RAM page, the monitor marks it dirty and retries at the original
PC. Re-arming breaks the leaf mapping, waits for invalidation, installs the new access and
waits again without dropping its original pin. Multi-CPU and device DMA tracking remain open.

The three-ISA emulator matrix is `swiftq run swift run --package-path conformance tarwin-qemu-matrix <tarwin-tree> <new-output-directory>`; it executes the freestanding QEMU diagnostics sequentially and writes machine-readable development rows, never acceptance evidence. From this directory's parent, run only the filtered tests for the change being evaluated (for example `swiftq run swift test --package-path conformance --filter AcceptanceTests`); full package runs belong to CI. Relevant packages include `tarwin-hv`, `tvmm`, `tarwin-probe`, `tarwin-probe/compiler`, `tarwin-trace`, `tarwin-trace/export`, `tarwin-trace/debug-image` and `conformance`. On the Mac, SwiftPM uses the shared generated TarwinSyscall library. With a Swift toolchain that includes Embedded standard libraries, run `SWIFTC=<swiftc> sh conformance/check-embedded.sh`; the script queues each compiler job through `swiftq`. This compiles the kernel module set in dependency order — syscall ABI, KCore, the target's architecture module, time, scheduler, objects, synchronization, memory management, boot/bootstrap, security/loader, task core, IPC, hypervisor, probe, trace/debug-image, device, block, network, GPU, power and TRFS — to freestanding objects for all three ISAs with heap allocation disabled. It does not link, boot or certify the kernel, or replace the Embedded Swift kernel profile. At validation on sequence 1653 this gate was **red** on every ISA. At the current validation TarwinMM compiles with allocation disabled for aarch64, x64 and rv64 in dependency order; it no longer blocks the debug-guest kernel diagnostics on that account. TarwinSecurity and TarwinLoader compile as complete allocation-free modules for aarch64, x64 and rv64 in their package gates. TarwinArchAarch64 now compiles as a complete allocation-free aarch64 module in the gate's exact dependency sequence. TarwinDevice now compiles as a complete allocation-free module for aarch64, x64 and rv64 with the gate's flags and dependency order, and its package gate (`tarwin-device/check-profile.sh`) holds the whole module to that (DV-091); firmware interpretation moved to `TarwinFirmware`, which allocates and is not in the gate (DV-092). The overall gate remains red on network conversion coverage, but no longer on `TcpConnection`'s admission. NET-113 closed that conversion: current `-no-allocations` diagnostics named real capture-box heap traffic in nested functions in `RssKey.hash` and `TcpConnection.nextDeadline`; both are capture-free, `TcpConnection` is in the compiled list, the shaped-list machinery is retired and the whole converted set compiles allocation-free for all three targets. NET-114 then put `TcpListener` in the same allocation-free compiled set by making promoted-connection memory a composition-supplied factory and moving hosted slab allocation outside the profile. The unconverted pump/worker owner graph, MPTCP pipe, Ethernet link and endpoint mailboxes still keep the complete network module out of the kernel profile. TRFS and TRFSBlock compile as complete allocation-free modules for the three targets in the gate's own dependency order, and `trfs/kernel/check-embedded.sh` holds TRFS and TRFSKernel to the same on all three ISAs. Modules depending on the unconverted network surfaces remain unverifiable where the gate cannot reach them.

On Linux (Ubuntu 22.04, Swift 6.4.3, QEMU 6.2) the matrix passes the aarch64 stage-two and interrupt-timer rows and the x64 stage-two row with real emulator executions. Two environment-and-integration gaps remain visible there, neither inside the harness: the rv64 rows need the ratified hypervisor extension (`-cpu rv64,h=true`), which QEMU 6.2 exposes only as the experimental `x-h`; and the `kernel`-profile diagnostics do not compile because the debug-guest build omits the `RawLayout` and `-enable-builtin-module` feature gates the kernel packages require in their own manifests, independent of the remaining module compile failures above.

In the debug package, only checksummed stop-query, captured-register and detach replies are tested; no live connection or arbitrary memory access is implied.

### Required composition inputs

The single-port virtio-console PCI model services both split queues. Its Mac tests submit RX and TX through the guest BAR, fill and release host-side buffers, and retry without a second guest kick. The on-target `tvmm.console` case requires actual bidirectional traffic between a booted guest and its grant-scoped host console under backpressure.

Panic capture uses the physical CPU limit (4,096), not the guest vCPU limit. It preserves complete register banks and at least the top frame of each available stack before sharing the remaining space among deeper frames. If the mandatory data cannot fit in 1 MiB it leaves the last committed record intact. This was tested with frozen snapshots, not a physical warm reset.
