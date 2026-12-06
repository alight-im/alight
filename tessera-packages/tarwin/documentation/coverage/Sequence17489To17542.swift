import DocKit

/// Landed Tarwin evidence supplement for 17489–17542.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2938-2986.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17489–17542", path: "tarwin/coverage/sequences-17489-17542")
enum CoverageSequence17489To17542 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17489–17542").docHeading(1).tocID("landed-evidence-supplement-sequences-17489-17542").docAttribute("tarwin.coverage.sequence", "17489-17542").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2938")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17489-17542").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2940-2942")

        DocMarkdown(#"""
        Platform and boot: heap establishment now requires both the exact-once boot-seed handout and admitted measured-boot evidence. The aarch64 syscall-entry probe executes EL0 code through the production vector entry and proves exact frame restoration plus the four full-width x0–x3 result contract; x64 VT-d queued invalidation is encoded and exercised by a live COM1 retargeting probe; aarch64 processor evidence decodes FEAT_S1POE; and the rv64 processor-admission probe reduces real OpenSBI/QEMU device tree, SBI and `vlenb` evidence through the production decoder.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17489-17542").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2944-2951")

        DocMarkdown(#"""
        Execution, memory and security: LibTessera canonically produces the defined System events and rejects event byte strings that cannot be one whole aligned wire-format message. Work-interval boosts are applied to resident processor state without switching a remote processor. Memory reclamation separates compression-cold from coldest recompression/swap eligibility, and volatile purge is joined to backing-transfer epochs. The complete loader core compiles allocation-free on all three kernel targets; late TLS proves thread-list, ordering and copy scratch disjoint before writing. Lifecycle standing and footprint work drains fairly in FIFO order. `KernelSecurityBoot` composes boot-state, randomization, hardening, speculation and keyring admission as one all-or-nothing transition.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17489-17542").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2952-2963")

        DocMarkdown(#"""
        Devices, storage and GPU: PS/2 resume resets Elantech before redetection. TRFS adapts fixed-sector media to byte-range volumes and mounts removable FAT/exFAT servers over hosted block images. USB4 power-down sleep tears down tunnels and rebuilds the fabric at resume. Machine inventory publishes exact IOMMU translation programming identities and kernel-owned translation-unit windows. KMetal queue timeline waits and signals are ordered around deferred serial-frame publication with fixed bounded operation storage.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17489-17542").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2964-2971")

        DocMarkdown(#"""
        Hypervisor and reference VMM: `SVMGuestCpu` implements the AMD VMRUN loop over the real VMCB page, including event injection and redelivery, interrupt windows, CPUID/APIC/MSR answers, control-register policy, MMIO and port-I/O exits, hypercalls, halt semantics, entry-failure quarantine and extended-register snapshots. Virtio entropy retains a waiting descriptor chain inside the device without publishing partial ownership, retries it before younger work and cancels it only at reset.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17489-17542").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "2972-2978")

        DocMarkdown(#"""
        Diagnostics and suites: the remote debug stub implements the bounded all-stop `vCont` subset (`c` and single-processor `s`) instead of an approximated independent-CPU model. The platform gate uses the canonical case-sensitive power-probe `Tests` paths and no longer carries a dangling block-QoS embedded-check path; the rv64 processor-admission probe is wired into the same gate. These are development gates, not acceptance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17489-17542").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "2979-2985")
    }
}
