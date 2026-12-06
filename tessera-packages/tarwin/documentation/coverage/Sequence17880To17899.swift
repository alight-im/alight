import DocKit

/// Landed Tarwin evidence supplement for 17880–17899.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2533-2586.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17880–17899", path: "tarwin/coverage/sequences-17880-17899")
enum CoverageSequence17880To17899 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17880–17899").docHeading(1).tocID("landed-evidence-supplement-sequences-17880-17899").docAttribute("tarwin.coverage.sequence", "17880-17899").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2533")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17880-17899").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2535-2537")

        DocMarkdown(#"""
        Distribution, boot and validation: served-mirror checking now closes the discovery half of release distribution. After authenticating the package under installation trust, `mirrordiscoverycheck` derives the canonical TRM1 metadata, fetches `train.trm` and the mirror root's `catalog.trc` as bounded whole documents over the same plain HTTP/1.1 transport, requires the metadata bytes to reproduce the authenticated train exactly and requires the canonical catalog entry's train facts and metadata binding to match. x64 multiprocessor-wakeup discovery now carries the complete checksum-covered ACPI root chain into early-boot ownership validation before either a present mailbox or an absent-mechanism answer becomes firmware evidence (BO-134). Host-suite path validation normalizes `.` and `..` lexically while checking every real component with exact case, and the platform gate now compiles the architecture entropy adapters for all three freestanding targets. An intermediate expansion of the driver test loop was corrected in the same fold because `drivers/rtc`, `drivers/usb` and the nested KMetal address/fence test graphs still conflict with the train's macOS 26 floor; no additional driver-suite evidence is claimed.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17880-17899").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2539-2555")

        DocMarkdown(#"""
        Execution, memory and networking: process creation's exact single-handle kernel move now propagates transfer withdrawal through `RevokingHandleTable.takeForKernel` only after exact object and rights revalidation (RV-005). Loader page-in entry points prove the writable frame and witness scratch disjoint from the immutable image file as well as from one another and the page-index storage before the first storage read, with fault-entry refusal reported as unavailability rather than a signature failure. UDP endpoint mailboxes are fixed-memory `UdpMailboxCore` mechanisms: receive, direct-fill, egress, multicast and cork state occupy owner memory fixed before binding, direct fills carry tokens rather than closures, buffer budgets move only inside their memory and the hosted object/array facade remains outside the kernel profile (NET-120). Static image conversion consumes zero-addend DISPATCH64 source fixups in non-kernel images by proving each field's immutable featureless fallback word in `.data.rel.ro`, canonicalising the generated TLD1 v2 field table without rewriting the field and refusing competing authorities, malformed placement or kernel-role use. The three SMP scheduling probes now compose scheduler wakes through per-CPU deep deadline centers and token-3 scheduler registrations instead of folding every wake directly onto the architectural comparator.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17880-17899").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2556-2575")

        DocMarkdown(#"""
        Power, diagnostics and object lifetime: terminal wake-lock expiry and revocation are observed through a machine hook at the serialized power-state transition before PEER_CLOSED publication, and the kernel log turns the same attributed terminal state into the §28.1 wake-lock entry without logging ordinary release or active locks (PW-150). The kernel block-port tests now model close, retention, final release and deinitialization exactly, proving that a closed port refuses new work while an I/O reservation's retention keeps destruction ordered until the last release. These remain host, emulator, compile-gate and release-tooling development evidence, not release acceptance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17880-17899").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2576-2585")
    }
}
