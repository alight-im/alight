import DocKit

/// Landed Tarwin evidence supplement for 18649–18715.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 1167-1271.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 18649–18715", path: "tarwin/coverage/sequences-18649-18715")
enum CoverageSequence18649To18715 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 18649–18715").docHeading(1).tocID("landed-evidence-supplement-sequences-18649-18715").docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "1167")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after the previous supplement without changing the release-blocked status. Documentation-only folds, public-mirror work, Cairn infrastructure work and non-Tarwin framework work in the same sequence range are not listed as implementation evidence.
        """#).docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "1169-1173")

        DocMarkdown(#"""
        Boot, processor, loader and memory evidence: processor publication of a multi-processor population now requires the composition's own secondary startup drive (BO-145, copied centrally). Scratch that merely reads kernel-entered is no longer accepted when the composition never consumed its one drive attempt, so raw drives and substitute issue closures cannot bypass mechanism, trampoline or entry-point proofs. The process image installer now proves exact memory ownership before mutation: overlapping pinned slots, TLS layout or page-frame memory disables mutation until the exact extents are restored, image resources aliasing the installer frame are refused before a slot or hold is consumed, and closure-batch input overlapping rollback scratch is malformed before placement. The embedded loader probe now specializes the process code-fault composition as well, so that path is compile-proved allocation-free. These are composition and freestanding-compile facts, not linked-kernel boot evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "1175-1188")

        DocMarkdown(#"""
        Machine-boundary evidence: the x64 system-reset probe now compiles only its measured production dependency closure, discovers checksum-valid ACPI firmware tables, feeds the exact FADT reset register to the production system-I/O primitive, proves wrong-space refusal before the terminal write and scans the booted image for retained vector or x87 register use before executing the validated q35 reset write in QEMU. The probe remains package evidence rather than a root-gate verdict. aarch64's instruction-meter probe executes discovery below the watchdog reservation, exact kernel-only event programming, kernel counting, user-mode exclusion and the stopped-counter guarantee; precise icount is required because QEMU's adaptive mode does not implement the architected instruction-retirement event. These are QEMU machine-boundary facts, not physical-processor acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "1189-1200")

        DocMarkdown(#"""
        Execution, synchronization and job-policy evidence: address-queue bucket gates now share the wrapping-ticket FIFO mechanism of the kernel spinlock (SY-049, copied centrally), removing starvation of an earlier bucket waiter by a continuous stream of wake, timeout, cancellation or requeue operations while preserving requeue nesting and lock-order discipline. Realtime-cap tightening remains monotonic in a job's own stored cap even when an ancestor tightening currently masks it (JT-011, copied centrally); only a first cap compares with the ancestry-effective ceiling, and reset to inheritance is still refused. The LibTessera target probe now covers W^X refusals, partial unmaps that split mappings, floor-hint placement of mappings and reservations in the ordinary region, query records for fixed mappings and reservations, and commit/decommit accounting. TVISA parity now also proves that a masked pending interrupt makes wait-for-interrupt complete as a no-op while remaining pending, rather than stopping the vCPU.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "1201-1214")

        DocMarkdown(#"""
        Hypervisor evidence: KVM repeated string port I/O is exposed to the tvmm device lane as scalar port transactions. KVM still owns the architectural memory and register iteration, but each element is serviced in turn and the guest is re-entered only after the last completion; malformed packed buffers are bad-state evidence. Redirecting a CPU by writing program state now abandons any pending scalar string-I/O completion as well as ordinary pending loads, so a stale completion cannot be applied to the redirected instruction stream.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "1215-1222")

        DocMarkdown(#"""
        Device, storage and power evidence: the macOS power host now observes the root power domain's vetoable idle-sleep question, non-abortable will-sleep, early power-on, completed power-on and idle-sleep cancellation, publishes exact service frames and acknowledges power messages without scanning notification history. DeviceKit removal diagnostics gain DV-164 (copied centrally): exact outstanding-request counts indexed by live node produce exactly one typed DK-0050 removal record with exact node attribution, while unknown or post-removal reports are inert and diagnostic payloads carry their normative codes in the type. TRFS lookup-walk tests now cover input grant refusal before publication and output refusal mid-walk withdrawing the already granted input stage. `pinctrl-single` decodes GPIO-range tuples in firmware order and refuses malformed ranges rather than guessing. USB CCID now drives character-exchange readers itself: T=0 procedure bytes, T=1 framing, protocol negotiation, waiting-time extension, resend and suspend/resume behavior are implemented host-side over readers that know no protocol, with out-of-turn cards refused rather than guessed.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "1223-1238")

        DocMarkdown(#"""
        Network evidence: the multipath pipe receive plane joins the send plane in fixed creation memory (NET-125, copied centrally). One creation-sized out-of-order byte ring and 32 run words hold reassembly state, adoption narrows the position-indexed window inside that memory before input, ordered and held bytes are both charged against the session ReceiveBuffer, and mappings outside the adopted window drop whole for retransmission rather than silently widening fixed memory.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "evidence-bullet-6").docAttribute("tarwin.coverage.source-lines", "1239-1245")

        DocMarkdown(#"""
        Diagnostics evidence: `tarwin-dump-inspect` now inspects committed kernel memory dumps on a host (OB-128, copied centrally). It validates the copied image whole with the canonical writer-side readers before rendering the architecture, boot context and exact physical extents, and copies or hex renders memory only inside one extent; a corrupted header, table or payload byte yields no partial diagnosis. The panic inspector hex renderer compile repair restores that existing evidence without changing its contract.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "evidence-bullet-7").docAttribute("tarwin.coverage.source-lines", "1246-1252")

        DocMarkdown(#"""
        Hosted user-mode evidence: the hosted I/O preflight now requires a second concurrent boot of the same data image to be refused while the first kernel holds it, before continuing through warm remount persistence and damaged anchor refusal. This is macOS media-exclusion development evidence, not native storage acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "evidence-bullet-8").docAttribute("tarwin.coverage.source-lines", "1253-1257")

        DocMarkdown(#"""
        Validation and release evidence: syscall and IPC embedded compile gates route their compiler work through `swiftq`; rv64 compile-queue shims are machine-checked for direct admissions, selected-tool reuse, no nested queue admission and no silent unqueued fallback. The root integration gate now wires the lifecycle embedded compile gate and the rv64 compile-queue boundary explicitly. CI action-pin enforcement was repaired, mirror CI checkouts use immutable commits, and object-cache probes/restores are explicitly non-normative: cache corruption or service failure cannot red-mark a sound revision, while a cold rebuild remains the evidence. Boot-set verification now uses bounded bulk file reads when copying authenticated native-image member extents into contiguous ELF-verification storage; the copy remains only the member extent and truncation refuses the artifact rather than producing evidence over substitute bytes.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18649-18715").docAttribute("tarwin.coverage.item", "evidence-bullet-9").docAttribute("tarwin.coverage.source-lines", "1258-1270")
    }
}
