# Tarwin device mechanisms (26.11.1)

Use `swift test` for the portable package tests. They exercise ECAM traversal, range arithmetic, IOVA selection, retire ordering, interrupt backpressure configuration/Driver API filtering, resolved object rights and DMA quarantine. These are not tests of a booted kernel.

Integration contract:

- Run ECAM discovery from a firmware-validated segment. A faulting/absent read returns all ones. Reconcile identities and parent indices under the registry lock; a PCI function alone is not an IOMMU isolation group.
- Create slots only through DeviceRoot and only after the complete group is attached to a fresh isolated hardware domain. Refuse uncovered devices (TARWIN-D0001). Take the domain lock and supply kernel randomness and the full occupied/retiring set to the IOVA selector. A rejected sample can be retried; never fall back to identity DMA.
- Persist the retirement phase under that lock. The invalidation functions must wait for hardware completion, including all device ATCs. Do not recycle the interval or pages on timeout.
- Slot operations resolve their handle, rights and epoch before entry. Invoke the interrupt methods under the binding lock. Revocation must complete before a replacement receives an interrupt or MMIO grant.
- Configuration access policy comes from trusted enumeration, never a driver bitmap. Unknown/side-effect registers are not raw-writable. The version predicate covers released Driver API months only, starting 26.11.

A legacy Intel VT-d backend is described below; architecture interrupt entry, MMU and capability-table bindings are not supplied here. Neither DMA isolation on physical hardware nor restart timing has been measured.

## AArch64 cold PCI abort diagnostic (not a W1 entry gate)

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

### Firmware virtio drain and SMMUv3 stream denial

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

## Swift profiles

Build the library as Embedded Swift; host tests run as regular Swift. IRQ delivery, revocation, range selection, DMA mapping/retirement with a caller-owned registry slab, and filtered config access can be checked separately without allocation:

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

## Peer-to-peer DMA

`SlotDomain.createPeer` implements the kernel half of Tarwin.md §19.4(4). DeviceKit must mint one consent only after both live slot owners agree to the exact source group/epoch, target group/epoch, physical device-memory aperture and access. The domain operation then authenticates that consent and requires the platform's ACS/IOMMU verdict for the exact path; the groups must be distinct, the target lease must be the live owner of the domain, and a stale epoch never reaches the IOMMU. The IOVA is selected by the same unbiased random allocator as ordinary DMA and remains occupied after a failed installation.

Peer entries carry their source group and epoch in the domain. Before a source slot's aperture can be reset or reassigned, the registry composition must sweep every target domain with `retirePeerSource`; target-domain teardown instead uses the existing `revokeAll`. Both paths use the mandatory synchronous sequence — detach, IOTLB invalidation, device ATC invalidation, write drain, consent-reservation release — and a timeout leaves the IOVA and aperture reservation quarantined for retry. There is no deferred invalidation or fallback to a direct peer address. Physical ACS behavior and cross-device timing remain hardware integration evidence.

## Slot power and reset control

Firmware inventory must report D0 in every slot's power capability mask; a device without an operational state is not assignable. `DevicePowerController` serializes `DeviceSlot.setPowerState`: D0 is state 0 and D3cold state 4. Moving toward D0 configures the ACPI/device-tree power domain before the bus power write; moving deeper writes the bus state before changing the domain. Each platform primitive is idempotent, an uncertain answer retries the same step, and a definite readback mismatch becomes the current hardware state rather than being hidden. The generated call takes the slot handle and state, requires Manage and the live owner epoch, and returns ShouldWait while completion is uncertain.

`DeviceResetController` serializes `DeviceSlot.reset` in the same ownership boundary. Its wire kinds are function = 1, bus = 2 and platform = 3; the kernel never substitutes a broader or narrower kind. A start whose completion is uncertain remains pending and is polled idempotently, so a second kind cannot overlap it. Kernel restart teardown still performs the interrupt, MMIO and DMA fencing of §19.6 before invoking the platform reset primitive; the driver-initiated reset call only serializes the exact request and its completion evidence. Physical power and reset timing remain hardware integration evidence.

## Transparent driver restart sequencing

`DeviceRestartCoordinator` is the kernel-side ordering machine for Tarwin.md §19.6. The block and network implementations retain the requests; the coordinator proves that outstanding work is preserved, interrupts are quiesced, MMIO is revoked, DMA is retired and the device is reset before a replacement slot is admitted. Every platform step is idempotent and an uncertain result leaves the group fenced at that step for retry. A replacement must present the same IOMMU group and a strictly newer slot epoch. Replay restores ordered block work before network queues resume; only then do user-space streams receive one `OVERRUN` gap. Storage, network, display, audio and input downtimes are measured against their §19.6/DeviceKit budgets without converting a late restart into an application error. Termination and watchdog restarts produce one typed TARWIN-D0002 event; a restart caused by DMA outside the domain produces TARWIN-D0003 with the fenced group and epoch. Surprise removal instead completes every pending operation with `DeviceRemoved` and permanently rejects replacement for that coordinator. The data-path replay itself is supplied by `tarwin-block` and `tarwin-net`; physical reset timing remains hardware integration evidence.

## Driver rings

A fresh pinned, cache-coherent Memory mapping contains the A.4 ring pair. Initialize it before sharing, then open exactly one lane per direction and role. The mapping is initialized as atomic words and attaches TarwinIPC RingEndpoint directly: that shared implementation owns geometry validation, private cursors, record snapshots and the idle handshake. Use a latched Event so a notification just before sleeping is retained. Any impossible peer cursor poisons the lane. Reattach only to a **new**, quiesced epoch, never reset a live ring. Device-specific records, object grants and process mappings remain the subsystem's responsibility.

## Port-bound interrupts

Arm a masked vector through `PortInterrupt` using the validated slot epoch, interrupt KOID and driver binding. A full/closed port refuses arming without unmasking. Each arm reserves one Device packet; IRQ entry acknowledges/masks before finishing it, and rearm requires a fresh credit. A cancelled or closed port never re-enables the line. Teardown must mask and drain; a failed drain keeps its reservation alive.

The kernel's `IoPorts` implementation must retain the actual port object, serialize access under its lock and wake the number of waiters returned by `TarwinIPC.CompletionPort`. Enqueue cancellation work under the port lock and execute it outside that lock, never recursively acquire the device lock. Release a retained port after recording its last buffer access and notifying waiters.

`InterruptCompleteCall` consumes the generated single-register Interrupt.complete selector. The calling process must hold Signal on the retained Interrupt and still own its IOMMU group at the original epoch. A delivered interrupt can rearm only its bound port, key and vector. If the notification port has no credit, the call returns ShouldWait without unmasking. Duplicate completion and rearm during drain are refused. The native registry owns the underlying port binding through revoke and supplies locking, trap entry and controller operations.

`DeviceSlot.interrupts` publishes retained wired-interrupt objects through the same explicit total/short-output user array encoding as MMIO ranges. The object inventory is registry-owned and its count is re-checked against trusted live enumeration for every call. `DeviceSlot.allocateVectors` is atomic for publication: composition allocates 1...2,048 MSI/MSI-X vectors for the exact live group/epoch, routes them toward the driver process's CPUs and completes interrupt-remapping installation before returning. The kernel validates the exact lease, object kinds, count and vector/object uniqueness, preflights handle-table capacity, and releases the whole allocation if validation, handle installation or the user copy fails. Interrupt handles carry only Manage and Signal. Physical controller routing, MSI-X table programming and hardware latency remain integration evidence.

`DeviceSlot.firmwareCall` mediates firmware services (ACPI methods, SCMI messages) only as trusted enumeration's per-device table entries: the driver names a service by index, arguments are scalar words with exact declared arity in each direction, and memory-carrying firmware contracts are not mediatable because the scalar wire cannot translate addresses into the device's IOMMU domain (DV-016). The kernel validates the live owner epoch, copies inputs with fault-recoverable unprivileged accesses, invokes the platform primitive once and never retries; an uncertain answer is a definite distinct error. Outputs are written only on definite completion, and a wrong-count platform answer is a fault that writes nothing. Power and reset methods the kernel serializes must not appear in a mediated table, the ACPI namespace interpreter and SCMI channel binding are composition inputs, and actual firmware round-trip timing remains integration evidence.

## Shared virtual addressing

`SvaDomain` is the serialized PASID-binding owner of Tarwin.md §19.4(5) and §13.12. One process holds at most one binding per domain; PASID zero is never allocated, and the kernel chooses the PASID, never the driver. Retirement follows the same rule as DMA unmapping — stop page requests, detach, IOTLB invalidation, device ATC invalidation, write drain, page-table pin release — idempotent at every step, quarantining the PASID and pin on uncertain completion rather than ever deferring invalidation (DV-017). `SvaPageRequest` validation fails malformed requests and requests of non-live PASIDs back to the device; a live request is serviced by composition as the bound process's own CPU-style fault with its own permissions. The process-consent wire (which handle proves the client asked the driver for SVA), PRI/PRI-response hardware programming, ATS invalidation integration with tarwin-mm's shootdown evidence and physical timing remain integration obligations.

## Firmware platform and MMIO discovery

`firmwarePlatformNodes` walks TarwinBoot's FDT cursor over a pinned immutable boot tree and returns the enabled non-root nodes that carry a compatible string list, parent before child. Node and parent identities are boot-local offsets in that tree, not stable device IDs. Every `reg` entry is translated into root physical space through bounded simple-bus ranges; child and parent address cells are per-node with the DTSpec defaults, an absent bus mapping is never identity, and an explicitly empty ranges property is the device-tree identity translation. The snapshot carries raw interrupt, clock, reset, power-domain, interconnect, wake, DMA-coherence and IOMMU mapping cells as immutable FDT byte spans. Resolving those phandle-and-cell formats, forming IOMMU groups and granting interrupts remains with the trusted subsystem owners. Malformed power or DMA properties, overlapping translated MMIO apertures and ambiguous translations reject the whole inventory (DV-018). This is not an ACPI namespace interpreter.

`firmwareVirtioMmio` is the virtio-specific projection of that inventory. It stages only enabled `virtio,mmio` nodes with exactly one translated register window, rejects malformed or overlapping windows before probing, and keeps per-node interrupt fields as offsets in the tree, not grants. The interrupt-controller and IOMMU owners must resolve the actual route and isolation group before slot assignment.

## Intel VT-d: legacy second-level translation

The kernel-only backend binds an isolated PCI requester to a nonzero domain with 39-bit IOVAs and 4 KiB leaves. Table memory must be exclusively owned, pinned and walker-visible; never hand those frames to a driver. Installation requires stopped requesters, ATS disabled, a supported unit and a fresh root. Bind all requester aliases under the unit lock, flush their contexts and IOTLB, verify translation is active, and only then enable DMA. There is no pass-through fallback.

Leaf permissions follow the pin's DMA direction. Clearing a leaf's permissions leaves its IOVA occupied until synchronous global IOTLB invalidation (including drain reads/writes) acknowledges. A failed invalidate quarantines it for retry. Context teardown similarly prevents requester reassignment until both caches acknowledge. The caller retains all frames, tables, domain IDs and group ownership until teardown succeeds. This profile has no device ATCs, queued invalidation, PASIDs, interrupt remapping, reserved-region/ACPI discovery, or device assignment to guests. It does not admit an ATS-capable attachment unless ATS remains disabled at the requester.

See the optional virtio QTest for a device-model readback with a fresh IOVA and a same-IOVA remap. Real platform route/group discovery, cache management, pinning, physical DMA and restart-time budgets remain unverified.

## Physical device registry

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

The kernel accepts a complete parent-first firmware/PCI inventory, not driver-reported MMIO, group membership or identity. The platform supplies the salted stable ID; the registry separately issues boot-local IDs that never repeat. Missing group coverage permits enumeration but never slot assignment. DeviceRoot holders may snapshot or read the latest delta; a lapped reader must take a full snapshot. This is the privileged inventory, not the public DeviceKit matching service.

Freeze admission on any topology change before resampling, under the same hardware hotplug lock that stops bus mastering. The registry invalidates each changed node, its provider descendants and every inseparable group peer. It publishes removals leaf first and additions parent first. Before replacements can acquire slots it masks interrupts, revokes CPU mappings and drains DMA for all affected groups, resetting surviving groups. Failed drain keeps grants frozen. A notification during a retry requires another snapshot before thaw. A replacement at the same physical address receives a new boot ID even when the original group number or slot epoch would otherwise match.

The q35 QTest now discovers its disk and NIC requester IDs through PCI header enumeration and a read-only registry snapshot rather than assuming device addresses. The synthetic inventory does not infer IOMMU groups from PCI addresses. Real platforms must verify ACS/alias topology and supply stable-ID generation, DeviceRoot resource lookup, hotplug notifications and synchronous group teardown. Physical hot-plug is not verified.

The legacy VT-d backend accepts a checksum-valid ACPI DMAR revision 1 describing one DRHD register page for the selected segment. A direct endpoint scope must match the requester unless the segment is explicitly covered by INCLUDE_PCI_ALL. IOAPIC and HPET scopes cannot grant DMA access. The platform must independently confirm that the page is reserved as register memory. Ambiguous coverage, multiple units, bridge paths, reserved-memory requests (RMRR) and unsupported flags or structures are rejected; there is no identity fallback. This is not full ACPI namespace enumeration or hardware group discovery.

### Cold Arm fence across kernel entry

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

## DeviceKit manager core

`TarwinDeviceKit` is the manager's testable decision core. The registry publishes the bus-independent states of DeviceKit.md §16.1 (`On`, `Idle`, `Standby`, `Off`); PCI D-state numbering remains confined to the kernel `DeviceSlot` power call. Its power-plane ordering is deterministic and dependency-correct: dependents suspend before suppliers and suppliers resume before dependents. Runtime suspension decisions are pure functions of the family-supplied idle delay, the first continuously idle instant and the strictest client power assertion. The shell still owns family idle detection, assertion lifetimes, driver suspend/resume calls, wake arming and the §16.3 300 ms hardware measurement.

Its update coordinator implements DeviceKit.md §8.8 as pure decision logic. The shell reports installations, every zero/nonzero transition of a node's outstanding-request count, idle timers and replacement completion; the coordinator requires one continuous 100 ms idle interval, starts the ordinary restart path with `StopReason.update`, and zeroes restart state exactly when the version changes. Multiple updates before replacement collapse to the newest installed offer, and time spent inside one replacement never counts as idle time for a newer offer (DV-014). Installation transactionality, process replacement, the kernel restart operation and boot-storage rollback remain shell/integration obligations.
