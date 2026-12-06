import DocKit

/// Landed Tarwin evidence supplement for 19105–19160.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 25-128.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 19105–19160", path: "tarwin/coverage/sequences-19105-19160")
enum CoverageSequence19105To19160 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 19105–19160").docHeading(1).tocID("landed-evidence-supplement-sequences-19105-19160").docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "25")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed through sequence 19160 without changing the release-blocked status. Kios, Tessera user-interface, Apple-framework compatibility, mirror infrastructure and other non-Tarwin work in the same range is not listed. Documentation-only corrections are folded only where they affect how evidence is read.
        """#).docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "27-32")

        DocMarkdown(#"""
        Boot-chain and loader evidence: BO-150 now proves the randomly placed kernel heap allocator range disjoint from the measured kernel image's virtual extent before heap establishment is consumed, with adjacent ranges still valid and every refusal pre-machine. SE-103 adds the loader-kept BLAKE3 chaining-value table: filling hashes an image once into the complete inorder tree, while production proof extraction copies the canonical logarithmic sibling path without rereading or recompressing image bytes. rv64 first-user-thread admission now accepts the transparent 2 MiB/1 GiB leaf forms the memory composition may publish when proving the entry, stack, TCB and guard translations. These are host composition and package proofs, not a new firmware boot or signed userland launch.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "34-44")

        DocMarkdown(#"""
        Boot artifact evidence: file-backed boot-set archive packing now installs through a same-directory temporary archive, validates the canonical bytes after synchronization and then performs one POSIX atomic rename followed by synchronization of the containing directory. A pack failure leaves no partial destination; `undurableArchive` is the distinct outcome in which replacement succeeded but durability of the new name is unproven. This is release/compose tooling evidence, not target boot acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "45-51")

        DocMarkdown(#"""
        Memory evidence: demand-zero fill, copy-on-write/private-file copies, pager reads and pager write upgrades now execute through the virt fault director's backing-completion contract (MM-246), revalidating backing identity and class after admission, distinguishing free-frame exhaustion from corruption and publishing only the replacement frame or lease the memory owner actually produced. Compressed-pool victim-shard evacuation is now scheduled in the pressure maintenance pass after recompression (RC-027), with pool-wide victim selection at fixed directory/geometry cost and continuation only after a clean full-budget quantum. A test correction tightened exhaustion evidence so continuation is not claimed when victim work was already proved absent or blocked. These are host memory-composition proofs, not booted-kernel pressure evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "52-63")

        DocMarkdown(#"""
        Architecture and platform evidence: the aarch64 hardware dirty-state probe runs the production translation machinery on QEMU `-cpu max`: TCR_EL2 HA and HD are programmed, reads leave a clean dirty-tracked leaf clean, the first write completes while the walker publishes the exact dirty DBM encoding, and software can consume, invalidate, re-arm and observe a later write. The probe is wired into the root gate. It is QEMU page-table-walker evidence, not physical FEAT_HAFDBS acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "64-70")

        DocMarkdown(#"""
        Nested-virtualization and reference-VMM evidence: rv64 nested stage-one translation now gates Svnapot, Svpbmt and Svrsw60t59b behind explicit control evidence (HV-037). Reserved encodings remain faults without their feature; with evidence the walker implements the architectural 64 KiB NAPOT shape, treats PBMT as metadata rather than physical-address or permission bits and ignores bits 60...59 as supervisor software state. Separately, KVM vCPU handle close is exact ownership (VM-080): close is refused while `KVM_RUN` owns the vCPU and, once successful, stale or racing handles cannot enter it. These are model/host-backend ownership proofs, not hardware nested-virtualization acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "71-80")

        DocMarkdown(#"""
        Hosted conformance evidence: the hosted runner now has a separate thirty-seven-case extended population covering device DMA/interrupts, restart-under-load, hot-plug removal, power, probe verifier/hook behavior, deep exact limits and implemented trace cases. Its strict execution and envelope validation share the core script's common harness, and the root macOS gate invokes both core and extended drivers. `trace.debug-dump` also has a hosted production-polled-NVMe composition over the machine's NVMe controller and IOMMU, byte-checking the committed dump and proving DMA confinement to the work area; it is registered in the hosted driver but is deliberately not one of the thirty-seven recurring extended-gate cases. All of this remains `tarwin-hosted` development evidence, never native or reference-ISA acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "evidence-bullet-6").docAttribute("tarwin.coverage.source-lines", "81-92")

        DocMarkdown(#"""
        Device, storage and network evidence: USB mass storage now exposes write zero only when the unit positively reports WRITE SAME support. The command sends exactly one zero pattern block however long the range is, honors the reported block ceiling, chooses WRITE SAME (10) or (16) by capability and never replays an ambiguous command; the A.4 block service advertises and executes it without payload vectors. tarwin-net completes the MpPipe fixed-memory conversion at the session object itself (NET-129): keys, role, checksum decision, nonce draws, withdrawal history and live records freeze into fixed owner words at pipe creation, so wire-driven session state cannot grow behind the memory contract. These are simulation/package proofs, not physical USB-device or remote MPTCP-peer interoperability results.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "evidence-bullet-7").docAttribute("tarwin.coverage.source-lines", "93-104")

        DocMarkdown(#"""
        Packaging evidence: TRB1 release-family inventories now bind a macOS release bundle's layout inventory and both transport artifacts (UP-080). The fixed record names train, security version and target system root plus the size and SHA-256 of `release/release.trl`, `release.zip` and `release.dmg` in contract order, with a trailing digest of the record; bundle validation rejects substituted, mixed-family, foreign or wrongly sized/digested members before accepting the family. TRB1 is transport inventory evidence only; installation trust still comes solely from the signed train and recovery boot set inside `release/`.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "evidence-bullet-8").docAttribute("tarwin.coverage.source-lines", "105-113")

        DocMarkdown(#"""
        Lifecycle evidence: footprint-violation enforcement now rereads the current footprint and lifecycle publication order under one live-generation epoch, then validates that order again after job accounting. A retry passed by a newer memory or external publication is superseded rather than treated as resolution or jetsam refusal, and enforcement is requeued for the newest level state. This closes a wrong-process/wrong-level accounting race in lifecycle host tests; it is not target memory-pressure acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "evidence-bullet-9").docAttribute("tarwin.coverage.source-lines", "114-120")

        DocMarkdown(#"""
        Harness evidence: CI object-cache reuse is now keyed by fingerprints of the normative build/test/release-product commands, so cache widening can share package generations but not objects compiled under different validation flags or commands. `KernelServiceTables` and `KernelServiceLocal` ownership annotations keep the IPC kernel's allocation-free compile/profile evidence accurate. These are evidence hygiene and compile-profile facts, not additional machine behavior.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19105-19160").docAttribute("tarwin.coverage.item", "evidence-bullet-10").docAttribute("tarwin.coverage.source-lines", "121-127")
    }
}
