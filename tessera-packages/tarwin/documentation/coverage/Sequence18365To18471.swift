import DocKit

/// Landed Tarwin evidence supplement for 18365–18471.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 1727-1812.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 18365–18471", path: "tarwin/coverage/sequences-18365-18471")
enum CoverageSequence18365To18471 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 18365–18471").docHeading(1).tocID("landed-evidence-supplement-sequences-18365-18471").docAttribute("tarwin.coverage.sequence", "18365-18471").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "1727")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after the previous supplement without changing the release-blocked status. Documentation-only folds in the same sequence range are not listed as implementation evidence.
        """#).docAttribute("tarwin.coverage.sequence", "18365-18471").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "1729-1732")

        DocMarkdown(#"""
        Boot, architecture and platform-gate evidence: the x64 lazy AMX state probe (`tarwin-arch-x64/tests/AMXLazyStateProbe`) boots real machine code and proves lazy AMX tile state preservation across context switches, and the aarch64 hardware access-flag probe (`tarwin-arch-aarch64/tests/HardwareAccessProbe`) proves the walker's hardware access-flag update on target; both are now wired into the root platform gate along with the remaining boot probes and the memory packages' embedded kernel-profile gates, and the gate records skipped gates in its summary instead of letting them pass silently. The rv64 user-fault probe now round-trips user control-flow exceptions and closes the resume side of the contract: a faulting user thread's control-flow state is delivered, repaired and resumed through the production exception path. The loader execution probe runs its dependency-closure execution on aarch64 as well as x64 and rv64, and the conformance host-suite registry wires its own harness self-validation and every on-target probe as suites, so a probe that stops being wired becomes missing evidence rather than a silent gap. tarboot's raw-SoC kernel boot preparation accepts piecewise pinned ownership instead of requiring one contiguous allocation, and TarwinBoot binds the aarch64 and rv64 secondary-startup drives to exactly their admitted artifacts, refusing cross-transport substitution before any doorbell. These remain emulator and host gates, not physical acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18365-18471").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "1734-1755")

        DocMarkdown(#"""
        Memory evidence: stranded swap revocation epochs are cancelled exactly — a victim pass whose backing epoch can no longer complete closes that epoch instead of leaving production uncounted — and compressed and swap restoration are joined to faults through one restore-handoff composition in the virtual-memory reclamation path. tarwin-mm's reclaim and virt packages gain their own embedded kernel-profile audit scripts, wired into the platform gate, and the hosted memory manager indexes guest memory ranges in a fixed structure (`HostedRangeIndex`) so hosted address-space operations stay proportional to live ranges rather than scanning.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18365-18471").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "1756-1764")

        DocMarkdown(#"""
        IPC, loader and user-ABI evidence: the kernel IPC ring enforces the one `Channel.call` operand rule — a call carries its operand-selected form and no second operand shape is admitted — with async-call tests pinning the refusal. LibTessera's target probe now covers ring timer completion and startup entitlement memory: timer completion arrives through the ring contract on the user side and the startup entitlement memory a process is launched with is probed for its exact layout. The loader's closure resolution rejects unordered closure batches before any placement, so a malformed dependency order never reaches process image memory.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18365-18471").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "1765-1773")

        DocMarkdown(#"""
        Security, update and lifecycle evidence: train publication is crash durable — `TarwinTrainPublish` writes the objects a device asks for in an order where a power cut leaves either the old or the new state, never a torn publication. User key enrollment and sealed storage each close their write boundary: enrollment transcript construction and sealed-storage writes prove exact length, output and disjointness before the first byte is committed, with memory-disjointness evidence in the keyring. The Secure Boot varstore tooling under `tarboot/uefi/qemu` is self-contained. Lifecycle footprint identity is protected in the lifecycle machine and registry, so queued footprint work cannot be redirected to a later process reusing a recycled slot. The hosted scheduler composes homogeneous hosted machines through the hosted kernel platform.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18365-18471").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "1774-1785")

        DocMarkdown(#"""
        Device, input, storage and network evidence: PCI message-signaled interrupt allocation is owned exactly — vector ordinals are allocated, owned and corrected for ordinal ownership so two functions cannot share a vector — and QoS-stamped replay is covered across a driver restart in the block kernel ports. The usb-storage package gains a mass-storage class driver implemented as a DeviceKit node driver with its own tests. ALPS SS4 touchpads are supported by the PS/2 controller and decoder. Hosted TRFS removable servers eject cleanly instead of remaining silent rings. The hosted machine advances clocked devices with machine time, so NVMe and other device timing follows the machine clock rather than host wall time. The multipath pipe subflow registry is converted to fixed memory (`MpSubflowStates`) with an integrity table pinning the wire contract, so subflow state no longer allocates per connection in the kernel profile. mac-power publication and mac-display scanout paths carry constant-at-scale benchmarks, proving their cost does not grow with machine size.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18365-18471").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "1786-1800")

        DocMarkdown(#"""
        Virtual-machine and packaging evidence: nested virtualization control admission is validated exactly, nested intercept mask bits are validated bit by bit, and the x64 nested walker faults software-managed access state through the production path. tvmm snapshots machines whose folder devices are idle, composing the exactness condition into the host run specification and the Linux host machine. Packaging's recovery-media tests now cover the macOS UDIF release disk image transport and drain the host-tool pipe during the attach test so a verbose tool cannot deadlock the validation. The tarwin-power profile-checking scripts route their compiler invocations through the compile queue, keeping the power package's embedded audits correct on shared build machines.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18365-18471").docAttribute("tarwin.coverage.item", "evidence-bullet-6").docAttribute("tarwin.coverage.source-lines", "1801-1811")
    }
}
