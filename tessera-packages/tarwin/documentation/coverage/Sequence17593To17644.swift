import DocKit

/// Landed Tarwin evidence supplement for 17593–17644.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2836-2892.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17593–17644", path: "tarwin/coverage/sequences-17593-17644")
enum CoverageSequence17593To17644 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17593–17644").docHeading(1).tocID("landed-evidence-supplement-sequences-17593-17644").docAttribute("tarwin.coverage.sequence", "17593-17644").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2836")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17593-17644").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2838-2840")

        DocMarkdown(#"""
        Platform, boot and time: the rv64 system-reset probe proves the production SRST presence primitive and terminal system-reset ECALL sequence at the firmware boundary under QEMU/OpenSBI, and the x64 MONITOR/MWAIT power idle port itself runs on QEMU through `X64IdlePort` — admission and rejection, early wake-word stores, real timer wakes in taken and held-pending interrupt delivery, register preservation, withdrawal and residency accounting (PW-147). Published clock-refresh generations are explicitly abandonable: withdrawal of exactly the active ticket from every captured mailbox under the generation reservation, completion preserved when every target already acknowledged, and repair admission only after withdrawal (TS-185). Hosted memory range validation refuses wrapping addresses and non-page-multiple sizes before any host memory operation.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17593-17644").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2842-2853")

        DocMarkdown(#"""
        Execution, memory and security: lifecycle footprint mutation exists only as term-wise publication edges with the raw total-footprint setter removed (TA-015). The compressed pool evacuates victim shards during aging through a continuation that finishes the same evacuation across bounded passes. Timer objects are accounted per creating process against the §32 live timer-object quota with exact generation-safe release. Every unsafe construct in the reclamation and virtual-memory handoff packages is marked exactly once under strict memory safety with no behavior change. The kernel image linker carries native dynamic exports in linked images, and closure-batch rollback clears installed-image output evidence before placement and again when rollback starts.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17593-17644").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2854-2864")

        DocMarkdown(#"""
        Devices, storage and networking: x64 VT-d translation retires device mappings exactly one leaf at a time with the retired leaf bound to the pin owner's page-selective invalidation. PS/2 supports Cypress precision touchpads with exact identity, metrics, absolute-mode and packet decoding. USB mass storage serves optical units read-only at their medium's geometry. TRFS mounts partitioned removable media through the canonical confined byte-range window and the hosted MBR/authenticated-GPT probe. tarwin-net keeps lent connection-slab memory lent until the connection over it ends. LibTessera's DeviceKit validates DeviceRoot records strictly against their exact widths and enumerations.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17593-17644").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2865-2874")

        DocMarkdown(#"""
        Hypervisor, reference VMM and graphics: virtio-fs and virtio-console retain a validated chain head plus an immutable snapshot inside the device across backpressure, retry before younger work and transfer ownership exactly once at completion with reset as cancellation. MosaicMetal executes commands through the ring transport, and the hosted Metal composition and presentation validations are wired into the platform gate.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17593-17644").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "2875-2880")

        DocMarkdown(#"""
        Composition, diagnostics and suites: `TarwinBlockKernel` is the production IoPorts adapter over the kernel's real completion-port objects. UEFI runtime services are invoked under exact nonblocking reentry serialization through the one noncopyable caller the composition vends. The remote debug stub reports exact stop causes through both transports. The SMP scheduling probe runs governed frequency passes over synthetic operating points, and the platform gate wires the MWAIT idle probe, the Linux IPC round-trip comparator, the hosted Metal checks and the kernel net-wake checks. Release automation gains authenticated local mirror staging with hardened byte comparison. These remain development and host/emulator gates, not release acceptance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17593-17644").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "2881-2891")
    }
}
