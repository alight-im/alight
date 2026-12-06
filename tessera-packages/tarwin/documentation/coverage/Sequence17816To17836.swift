import DocKit

/// Landed Tarwin evidence supplement for 17816–17836.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2677-2722.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17816–17836", path: "tarwin/coverage/sequences-17816-17836")
enum CoverageSequence17816To17836 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17816–17836").docHeading(1).tocID("landed-evidence-supplement-sequences-17816-17836").docAttribute("tarwin.coverage.sequence", "17816-17836").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2677")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17816-17836").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2679-2681")

        DocMarkdown(#"""
        Boot, platform and architecture: ACPI processor inventory admission now binds the complete checksum-covered RSDP/XSDT/MADT root chain to immutable handoff memory ownership before the inventory artifact exists, with the one-pass location evidence carried rather than re-read and allocator overlap terminal per table (BO-133). The rv64 QEMU boot machine can compose the platform RISC-V IOMMU on explicit request where firmware programs it, requiring QEMU 11 for a RIMT covering every requester ID. aarch64 publishes live user permission-overlay state to each CPU's exception entry under machine-wide FEAT_S1POE evidence, separating the running thread's POR_EL0 value from the translation mechanism. The rv64 cache-block zero probe proves the production Zicboz span loop exactly on QEMU, and the rv64 system-reset probe proves SRST discovery and the terminal ECALL sequence at the machine boundary; both are wired into the platform gate.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17816-17836").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2683-2696")

        DocMarkdown(#"""
        Execution, memory and power: process-load memory ownership is proved before any object or mapping is made, so staging or the page frame can never rewrite the immutable file or protection plan the load and its rollback still read. Job realtime ceiling validation refuses resetting a stated cap to inheritance as a loosening and validates explicit caps against the current effective ceiling, completing the JT-010 semantics. Sleep entry is a machine comparator-disarm rendezvous over an irreversible clock publication (TS-187): exactly one suspended clock is published, the initiating lane's comparator is disarmed before remote delivery is accepted, a superseded ticket is explicit uncertainty rather than permission to rearm, and delivery retry arranges exactly the incomplete captured targets. Work-interval frequency composition is proven end to end: an active interval's completion history reaches the cluster frequency pass as an independent demand floor in the hosted world and the SMP scheduling probe.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17816-17836").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2697-2711")

        DocMarkdown(#"""
        Devices and validation: ACPI GPIO line direction configuration commits the grant's direction in the same critical section as the controller operation, so no concurrent read observes configured hardware while the endpoint believes the line unconfigured. The hosted user-mode ABI lane joins the conformance host-suite registry: LibTessera's native call transport, port-ring waiting, seeded random fast path and hosted image trap rewrite run as machine-checked host evidence beside the block kernel-ports and kernel QoS suites, without claiming verified guest application execution. These remain development and host/emulator gates, not release acceptance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17816-17836").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2712-2721")
    }
}
