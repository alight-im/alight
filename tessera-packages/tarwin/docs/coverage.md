# Tarwin 26.11.1 coverage

**Release: blocked.** Host-side Swift tests exercise the mechanisms below. They do not execute a Tarwin kernel. No §34 suite result or performance gate has been accepted on any reference ISA.

| Requirement | Available evidence | Required before marking implemented |
| --- | --- | --- |
| §§1–4 scope, goals and trust boundaries | Layered packages and [implementation decisions](decisions.md). Non-kernel VMM, device models, compiler analysis and exporter. | Audit the linked kernel and signed services; run all three ISAs. No weaker fallback or Linux compatibility layer. |
| §§5–8,13–14,17–18,29–30 / platform | [Platform ledger](../kcore/PLATFORM.md), portable package tests. | Embedded Swift kernel-profile build/link with strict concurrency checking, authenticated firmware handoff, MMU/interrupts, CPU entry, QEMU and physical bring-up. |
| §§7,9–12,15–16,25,31 / execution | Generated syscall index; object, loader, IPC, security, sync and scheduler package tests; centralized conformance pins for object kind/right/signal numbering, handle layout/derivation, ring wire format/cursors, channel transfer boundaries and scheduler EEVDF/deadline/lazy-vector policy. | Match native calls and providers to object lifetime, native entry, paging, execution, jobs and service startup. |
| §§19–22 / devices and storage | [Device integration boundary](../tarwin-device/README.md), driver and block/GPU/pager tests, [TRFS 1 disk format](../trfs/TRFS.md), guest fixture reads. | Physical IOMMU, IRQ, revocation, reboot/recovery and all DeviceKit tests. |
| §23 hypervisor | configuration shape and VM admission, dirty bitmap collection and bounded dirty-ring write-fault publication and consumption, vCPU run/cancel, APIC/IMSIC state, fixed nonallocating vGICv3 distributor/redistributor and ITS translation state, x64 edge-message decode, scalar/string port-I/O exit qualification, flat/cluster/physical destination routing and posted-interrupt delivery, exact explicit-time Arm virtual-timer/CNTVOFF, x64 local-APIC countdown/TSC-deadline and RISC-V htimedelta/vstimecmp state, clock/comparator, pin and assignment lifetimes. [QEMU execution](../tarwin-hv/tests/StageTwoHarness/README.md): VHE/EL1h, SVM long mode and HS/VS with actual nonidentity stage-2/NPT/G-stage RAM mappings, hypercalls and protection faults. Arm scalar, RV64 regular/compressed and x64 scalar MOV-family MMIO exits and guest load completion, including x64 exact prefix/ModRM/moffs/immediate decode and byte-lane writeback. Arm/RV trapped WFI and delegated register reads. Hypercall exits identify exact HVC immediate/syndrome shape, VMX VMCALL, SVM VMMCALL and VS-mode SBI ECALL without inventing a register ABI. GICv3 virtual IRQ acknowledgement/EOI and forwarded virtual timer PPI on Arm; VS IMSIC and hardware-emulated `vstimecmp` interrupts on RV64. Bochs VMX/EPT VMCALL and three protection faults. Separately linked debug kernels on the three QEMU ISAs run the Tarwin allocator and boot scheduler and render guest console text. | Tarwin boot-set integration with private VM pins, complete context save/restore, all-CPU shootdown/VMID reuse, GICv3/ITS production routing, timer routing, physical VMX/EPT execution, complete x64 multi-effect/vector instruction MMIO handling, services, optional modes/attestation and full typed syscall dispatch. No signed W1/init or full Tessera/Linux/Android/Windows guest boot, or physical timing result. |
| §24 reference VMM | Single-bus PCI ECAM enumeration, guest BAR sizing and decode, virtio PCI capabilities, common-config and notify registers, split-ring execution from pinned guest pages, MSI-X masking and pending delivery, storage and network data paths, virtio-vsock PCI stream/seqpacket packet transport with exact wire validation, transport-reset event delivery, atomic switch backpressure and endpoint credit tracking, fixed-profile virtio-sound PCI control/PCM queues with atomic host-audio backpressure, balloon and persistent-memory helpers, sequence-atomic virtio-input PCI configuration and both event/status queues, quota-bound virtio-rng, asynchronous durable-flush virtio-pmem, atomic-backpressure virtio-balloon with feature-gated free-page reporting and multi-queue virtio-blk PCI devices with validated discard/write-zeroes batches and atomic image backpressure, fixed-pair virtio-net PCI devices with checksum/TSO descriptions and atomic link backpressure, virtio-fs FUSE 7.34 transport negotiation in either session byte order with independent one-way hiprio consumption and atomic folder-service backpressure, shared-memory region zero DAX publication, negotiated mapping alignment, atomic setup/remove-mapping extent ownership with indexed pinned-file access, IOMMU range and DAX updates, virtio-iommu PCI ATTACH/DETACH/MAP/UNMAP state with atomic host nested-translation snapshots and validated fault-event publication, 2D image/scanout control, a modern virtio-gpu PCI control/cursor transport with exact 64×64 cursor resources, atomic display-info events and constant-work resource lookup, hosted Metal clear/blit with grant-scoped textures and ordered completion, checkpoint ordering, validated direct-Tarwin TBIB/memory-map composition and architecture entry arguments, deterministic flattened-device-tree encoding, and explicit-extent PCIe/GIC firmware node composition, epoch-bound CPU hot-plug state, bounded rectangular CPU topology selection with host-intersected feature masks and exact per-architecture CPU identifiers, bounded firmware hot-plug event publication, and quarantined PCI hot-removal, app-grant routing. | Bootable tvmm executable with all device/service bindings; virtio-iommu PROBE, bypass/MMIO memory-type support and real nested host-IOMMU endpoint integration; guest firmware bus description, translated DMA for the Tarwin guest driver and platform IRQ routing, UEFI/vTPM, full Metal guest rendering and Venus translation, firmware/time, TRFS clone and migration transport, complete firmware bus assembly, installation and transport, and job charging. |
| §24.5 Android | Guest-agent window lifecycle and host channel with app-bound service grants, replay rejection, scoped input and disconnect cleanup. Hosted tests only. | AOSP image with trusted guest agent; MosaicDisplay, clipboard, notifications, audio, camera and scoped picker services in a running sandboxed VM. No guest permission substitutes for a host grant. |
| §26 / power and thermal | [tarwin-power](../tarwin-power/README.md): host tests cover dependency-order suspend/power-off/restart transitions and reverse rollback, first-wake publication, recovery draining, 10,000 software transactions, attributed finite WakeLocks with copied audit reasons, terminal expired/revoked object state, indexed expiry/device-scope lookup, fixed direct-index wake sources and network patterns, process-surviving Power.scheduleWake alarms and coalescing periodic connected-standby maintenance wakeups, provenanced firmware/sensor thermal zones with per-zone freshness and handheld skin participation, thermal escalation into scheduler throttling, PowerInfo publication and process energy accounting including direct-IPC donation. Scale benchmarks cover fixed-slot hot paths and live-object/indexed iteration for capacity-independent cost. Three-ISA Embedded object checks cover the package and the no-allocation wake/energy paths. | The §34 power suite on every reference device: 10,000 physical suspend/resume cycles, measured suspend/connected-standby drain, real wake interrupt/timer/network sources, firmware and sensor thermal zones, frequency actuators, skin temperature, battery-energy reporting and the idle/video comparisons of §34.2. |
| §27 probes | Hook-effect checks, fixed map bounds, exact signed-manifest hook/map matching with aggregate quota accounting, fail-closed metered verdict dispatch, a bounded fixed-record ring producer, bounded hash work, structured worst-case analysis including forbidden Embedded Swift profile escapes and proven direct array access, canonical `.tarwin.probe` manifest emission/parsing with exact target/train/hardening facts, attach-time facts reread from immutable signed bytes, canonical ELF emission/parsing, detached hybrid device-key signing with positive verification evidence, canonical postorder verification-artifact decoding integrated into an atomic compile-sign artifact pipeline, and attach/drain ordering. | Compiler decode/range proofs on actual Embedded Swift verification artifacts, hardening, secure-element private-key operations and immutable loader composition, plus native hook execution on each ISA. |
| §28 diagnostics | CPU-bound kernel trace-ring publication with Monotonic ordering and no overwrite of unconsumed records, category-filtered kernel log records, fixed no-syscall user trace records with zero-work disabled categories, bounded all-CPU panic capture with optional firmware mirroring, bounded commit-last user crash reports, counter ownership plus bounded frame-pointer/shadow-stack sampling records with explicit statistical-extension backends, source-bound Perfetto ring draining with monotonic timestamps/backpressure plus user category/name/flow/argument export; bounded commit-last panic TLV; standalone debug-stop/RSP inspection, memory/register control and commit-last polled kernel dumps. | Live Monotonic/PMU/trace hooks and logger; panic capture on every CPU, firmware error store, warm reset and polled dump; hardware halt/transport with LLDB, release image exclusion. |
| §32 limits | Individual domain tests and explicit limits on VM/vCPU/probe objects; cross-package conformance pins for handle, channel-message, ring-entry, port-packet, timer, VM/vCPU and probe instruction/map boundaries. | Exercise every published limit, one past, policy override where specified, cleanup and concurrent use on each reference. |
| §33 versioning | [Train changes](../TARWIN-CHANGES.md), generated names and boot revision. | Train-matched native calls, Driver API twelve-month compatibility, authenticated TBIB history and hypervisor domain compatibility. |
| §34 suites and budgets | [Runnable collection and evidence checker](../conformance/README.md); binds a run to the full inventory, exact machine-readable test definitions, and SHA-256 of every planned result and capture; blocks missing records, architectures and failed budgets. `--qemu-suites` binds the complete functional catalog for aarch64, x64 and rv64 emulator inventories without hardware or performance claims. | Trusted lab adapter and QEMU-suite executor, approved physical reference inventory, immutable captures, separate sealed QEMU W0/W1 archives, W10 hardware form factors, all suites and ten trials on the same hardware with latest stable mainline Linux. |
| §35 diagnostics | A single exact semantic catalogue of every code with its area/number spelling, log category and mandated response, plus owner package tests. | Capture each normative diagnostic **and** specified refusal, termination, restart or panic; a printed label alone is not evidence. |
| §36 packaging / milestones | Source package layout and provider boundaries; no host build is a milestone exit. | W0 boot; W1–7 services; W8 guest boots; W9 three-ISA parity; W10 physical hardware; W11 Android windows; W12 performance. All exits unverified here. |
| §38 App. B | TW-001–023 in [Tarwin 1.0](../../tessera/roadmap/Tarwin.md); train-specific choices in [decisions](decisions.md). | Check implementation and measurements against each decision, without weakening isolation. |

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
native Metal/MosaicDisplay integration and same-hardware Linux budgets remain open.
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
uses a mock VM, not native page tables or GPU hardware.

| Hosted QEMU (arm64, x64, rv64) | Demonstrated | Still unverified |
| --- | --- | --- |
| [virtio-net](../drivers/virtio/README.md) | Stable MAC, carrier, MTU; isolated two-NIC UDP, including [IPv6 with padding-only Hop-by-Hop and Destination Options](../tarwin-net/README.md); ARP/ND, SLAAC, active/passive TCP against libslirp. | Other IPv6 extension options, multi-queue/RSS, offloads, native guest bindings, full TCP conformance and physical line rate. |
| [virtio-gpu](../drivers/virtio/README.md) | Fenced 2D resource and backing lifecycle; every pixel of the captured QEMU scanout matches. | 3D/Venus and live Metal/MosaicDisplay, native guest services, physical fences, presentation deadlines and bandwidth. |

### How to repeat host tests

The [Mac presentation check](../conformance/metal-integration) runs the actual guest-driver
encoder, TVMM grant and sequence checks, and MosaicMetal render/blit executor on a Metal
command queue. All 3,072 BGRA8 pixels matched for each offscreen frame on the Apple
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

The three-ISA emulator matrix is `swift run --package-path conformance tarwin-qemu-matrix /path/to/tarwin /new/output-dir`; it executes the freestanding QEMU diagnostics sequentially and writes machine-readable development rows, never acceptance evidence. From this directory's parent, run only the filtered tests for the change being evaluated (for example `swift test --package-path conformance --filter AcceptanceTests`); full package runs belong to CI. Relevant packages include `tarwin-hv`, `tvmm`, `tarwin-probe`, `tarwin-probe/compiler`, `tarwin-trace`, `tarwin-trace/export`, `tarwin-trace/debug-image` and `conformance`. On the Mac, SwiftPM uses the shared generated TarwinSyscall library. With a Swift toolchain that includes Embedded standard libraries, run `SWIFTC=/path/to/swiftc sh conformance/check-embedded.sh`. This compiles the timekeeping, scheduler, hypervisor, probe, trace and separate debug-image components to freestanding objects for all three ISAs with heap allocation disabled. It does not link, boot or certify the kernel, or replace the Embedded Swift kernel profile. In the debug package, only checksummed stop-query, captured-register and detach replies are tested; no live connection or arbitrary memory access is implied.

### Required composition inputs

The single-port virtio-console PCI model services both split queues. Its Mac tests submit RX and TX through the guest BAR, fill and release host-side buffers, and retry without a second guest kick. The on-target `tvmm.console` case requires actual bidirectional traffic between a booted guest and its grant-scoped host console under backpressure.

Panic capture uses the physical CPU limit (4,096), not the guest vCPU limit. It preserves complete register banks and at least the top frame of each available stack before sharing the remaining space among deeper frames. If the mandatory data cannot fit in 1 MiB it leaves the last committed record intact. This was tested with frozen snapshots, not a physical warm reset.

1. **Platform:** Freestanding kernel-profile compiler/linker, all-three-ISA privileged entry/exit with safe host-state restore, gated translation writers and acknowledged shootdowns, all-CPU rendezvous, per-CPU Monotonic/PMU providers. Ordinary hosted Swift code cannot install a guest translation or enter a vCPU.
2. **Execution:** The generated numbers exist. Resolve typed handles and rights, copy arguments into private storage, pin objects across operations, and install domain providers at composition. Do not route register values directly to a host callback or add private call numbers.
3. **Devices and storage:** A complete DeviceSlot group with nested IOMMU and interrupt remapping. Pin through invalidation; never emulate isolation by naming an address range. Need durable TRFS clones and authenticated migration ownership records.
4. **VMM services:** Grant-scoped host network/audio/files/display, TIR/TVISA verifier/translator, full Metal rendering, Vulkan/Venus translation and MosaicDisplay protocols, trusted guest firmware and guest images.
5. **Lab:** Approved serials and build IDs, aarch64/x64/rv64 physical machines, all workload corpora, same-machine mainline Linux comparison. None is replaced by a host fixture.
