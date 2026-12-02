# Tarwin changes

## 26.11.1

Initial development train; not certified. See [coverage](docs/coverage.md).

**Additions:** Platform handoff, memory, object, scheduling, IPC, loader, device and virtualization packages; user-space VMM device logic; bounded probe analysis; trace export and panic records; physical-reference acceptance controller.

**Removals:** The superseded Kira sources and package manifests for virtualization, probes, diagnostics and acceptance. No prior shipping ABI removed.

**Semantic changes:** None relative to a prior shipping Tarwin train.

**Development updates:** The VMM exposes guest PCI configuration, BARs, interrupt delivery and single-port virtio-console queues. CPU hot-plug has an epoch-bound ownership state machine; CPU topology selection is a bounded rectangular host-admitted geometry whose feature mask is the exact selected subset of the host-wide common intersection and whose architecture CPU identifiers are derived without copying host topology authority; firmware notifications use a bounded lossless event ring whose backpressure prevents topology changes from being dropped. PCI hot-plug publishes atomically with visibility, hot-removal hides the slot immediately, and incomplete backend cleanup is quarantined without duplicate withdrawal events. The virtio-input PCI model serializes its evdev configuration union and atomically batches complete input/status event sequences without dropping descriptor heads across host backpressure. The virtio-rng PCI model never synthesizes entropy and retains posted buffers across host starvation. The virtio-pmem PCI model publishes an exclusive page-aligned backing range and completes asynchronous flush requests only after exact durable-completion ownership. The virtio-balloon PCI model performs duplicate-checked inflate/deflate ownership batches and feature-gated disjoint free-page reporting with atomic host backpressure. The virtio-blk PCI model exposes feature-gated multi-queue flush, discard and write-zeroes operation with bounded scatter-gather, buffered reads and atomic image backpressure. The virtio-net PCI model exposes fixed multi-pair operation with checksum completion, host TCP-segmentation descriptions and atomic link backpressure in both directions. The virtio-sound PCI model exposes fixed message-transport PCM streams with exact information queries, host-transitioned lifecycle control, whole-frame TX/RX ownership and atomic audio-service backpressure. The virtio-fs PCI transport exposes a read-only tag/multi-queue configuration, negotiated FUSE 7.34 session byte order, independent hiprio one-way messages and atomic folder-service backpressure. With an explicit DAX composition it publishes shared-memory region zero through a 24-byte virtio PCI capability, negotiates FUSE_MAP_ALIGNMENT, executes setup/remove mapping operations as atomic pinned-extent exchanges and bounds indexed file access to live grant-owned extents; reset, reinitialization and DESTROY drop every mapping. The virtio-vsock PCI transport carries validated stream and negotiated seqpacket packets for one immutable guest CID, delivers the transport-reset event and uses atomic socket-switch backpressure on RX, TX and event queues. The virtio-iommu PCI model exposes input/domain ranges, MAP/UNMAP and a fixed 512-byte PROBE property window, publishes canonical non-overlapping RESV_MEM endpoint properties, groups only exactly compatible endpoints in one translation domain, rejects MAPs overlapping those reserved ranges, executes ATTACH, DETACH, MAP and UNMAP as atomic host nested-translation snapshot exchanges, moves endpoints without duplication, preserves whole-mapping UNMAP semantics, and publishes validated 24-byte host fault reports through a bounded event queue without fabricating events. The virtio-gpu PCI model exposes the non-VGA 2D control and cursor queues with exact 64×64 cursor resources, atomic display-info events and constant-work image lookup as resources accumulate. The hypervisor models exact explicit-time Arm CNTV/CNTVOFF, x64 local-APIC countdown/TSC-deadline and RISC-V htimedelta/vstimecmp timers with atomic delivery failure. x64 port-I/O exits expose exact scalar data or string memory/count metadata from validated VMX qualification without kernel-side iteration. Panic records budget backtraces across physical CPUs. Power management now composes dependency-ordered suspend/wake and power-off/restart transitions with finite attributed wake locks whose copied audit reasons and terminal object states survive expiry or revocation until final close under ordinary transferable-handle object lifetime, provenanced thermal zones and scheduler caps, shared-page power state and per-process energy accounting. The acceptance runner now binds exact machine-readable section 32/34 definitions and capture hashes to the original inventory and collection, and exposes a distinct three-architecture QEMU functional-suite evidence mode; host tests and freestanding object checks do not supply target results.

**Direct boot:** tvmm composes a validated Tarwin handoff for direct guests: disjoint typed guest-physical extents become the Appendix A.1 memory map, the shared TarwinBoot byte encoder emits the exact TBIB image, coverage validation mirrors the kernel reader, and architecture entry argument registers are selected explicitly. Its firmware builder now emits deterministic DTSpec flattened trees plus explicit-extent PCIe host-bridge, GICv3 and ITS nodes, including bus-zero ECAM, a truthful 32-bit MMIO window, the full INTx swizzle and identity bus-zero MSI requester mapping. Kernel extraction/authentication, complete machine assembly/installation and vCPU entry integration remain composition work.

**Encoding changes:** Initial TBIB rev. 1, private train-specific syscall index and panic-record rev. 1. The [TRFS disk format](trfs/TRFS.md) is owned by TRFS.

**Storage diagnostic:** Three QEMU debug guests read the pinned TRFS fixture through a
read-only virtual disk. They verify every byte of the intact file page and refuse the
same page with one corrupted byte. This does not establish controller I/O or signed boot.

**Presentation:** Metal replaces the earlier Ember graphics target. TVMM validates the guest
driver's TMS1 clear/blit and TMC1 completion contract on a prebound client channel; it does
not add these commands to virtio-gpu. Hosted offscreen execution is separate from display
acceptance. Three QEMU debug kernels also exercise this exchange over a diagnostic monitor
relay using the Embedded guest driver. Separate receipts follow GPU rendering and the
compositor's completed offscreen copy; pixels are checked in both textures, not at scanout.
New acceptance receipts bind W0/W1 QEMU runs separately from physical devices. v3 receipts also bind the exact machine-readable section 32/34 test definitions supplied to the lab adapter.

**Probes and tracing:** Probe images are one canonical ELF64 container with an exact signed
`.tarwin.probe` manifest, signed as a detached hybrid Ed25519/ML-DSA-65 device-role
signature over the complete immutable bytes, and the compile pipeline re-analyzes canonical
postorder verification artifacts before emitting any byte. Manifest hardening words are
validated against the target's mandatory and optional section 25.2 outcomes, with exact
feature-derived words available to the compile-service composition. Bounded fixed-size probe
ring writes and source-bound Perfetto ring draining are tested in isolation. Live signed probe
attachment, secure-element private-key operations, PMU delivery and measured hook overhead
remain unverified.

**Hypervisor interrupts:** Fixed nonallocating vGICv3 distributor/redistributor and ITS translation state now covers exact-affinity and deterministic 1-of-N SPI routing, per-CPU SGI/PPI state, LPI translation/acknowledgement/EOI and atomic ITS table transitions. x64 edge-triggered fixed and lowest-priority messages are decoded with reserved-field validation; APICv/AVIC posted-interrupt descriptors use the architectural vector map and outstanding-notification bit. Physical, broadcast, flat-logical and cluster-logical xAPIC destinations now select endpoints by architectural membership, including logical 0xff as the all-cluster broadcast; lowest-priority selection is verified under the controller lock, and hardware posting failure does not fall back through an uncertain ownership boundary. GICv3/ITS production routing remains composition work.

**Hypervisor diagnostics:** The [three-ISA execution check](tarwin-hv/tests/StageTwoHarness/README.md) enters test guests under QEMU TCG and verifies second-level RAM permissions and revocation. Bochs separately executes the Intel VMX/EPT path. Debug-profile guest kernels exercise the allocator, scheduler and console on all three QEMU targets. The harness discovers its Swift toolchain portably, enables the compiler features used by KCore, supplies the freestanding 128-bit division runtime required by those diagnostic guests, and handles both QEMU spellings of the RISC-V hypervisor CPU property. Neither signed W1 nor physical acceptance is established.

**Hypervisor exits:** x64 MMIO decode now covers the scalar MOV family directly from bounded, exact-length faulting instruction bytes: ModRM/SIB/displacement and moffs consumption, immediate stores, MOVZX/MOVSX/MOVSXD widths, architectural byte lanes and unaligned scalar addresses. LOCK and read-modify-write instructions fail closed rather than becoming falsely independent device effects; complete x64 multi-effect and vector instruction handling remains required before conformance. Hypercall exits now identify the exact architectural trigger: AArch64/AArch32 HVC with its immediate and validated syndrome shape, VMX VMCALL, SVM VMMCALL and VS-mode SBI ECALL. Hypercall arguments remain in the stopped vCPU's architectural register bank rather than a fabricated cross-architecture ABI.

**Producer notes:** Use train-matched LibTessera and generated call names. Use non-allocating Embedded Swift on pre-heap and interrupt paths, Embedded Swift for other kernel code, and regular Swift for hosted tools. Kernel artifacts are Embedded Swift under strict concurrency checking; pre-heap and interrupt paths use the non-allocating subset. Keep debug-only code and host tools out of release images.

**Dirty tracking:** Arm and RV64 debug monitors collect two consecutive write epochs on a
private guest RAM page without dropping the backing pin. A bounded allocation-free dirty ring
prevents overwrite or partial publication; write faults publish before unprotecting, and a full ring leaves writes trapped until consumers drain it. DMA tracking, multi-CPU shootdown
and production snapshot restore are not established.

**System calls:** See [generated index](tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift) and [numbering contract](tarwin-syscall/decisions.md). VM/vCPU, probe and performance operations have names; they are not all linked into a running kernel.

**Driver API:** DeviceKit's twelve-month compatibility window is unchanged; hardware compatibility and recovery testing are pending.

**Boot protocol:** Revision 1 handoff uses Appendix A.1 TBIB; producer train requires the 52-train acceptance check. Firmware handoff and cross-train soft reboot are not verified.

**Security:** No passthrough without isolated MMIO, nested DMA translation and guest interrupt routing. Unavailable protected-guest modes must be refused. Probe publication requires scoped authority and authenticated immutable code. No security claim for an unbooted configuration.
