import DocKit

/// Landed Tarwin evidence supplement for 19022–19034.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 381-443.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 19022–19034", path: "tarwin/coverage/sequences-19022-19034")
enum CoverageSequence19022To19034 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 19022–19034").docHeading(1).tocID("landed-evidence-supplement-sequences-19022-19034").docAttribute("tarwin.coverage.sequence", "19022-19034").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "381")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after sequence 19021 without changing the release-blocked status. Documentation-only folds, Tessera user-interface work, Apple-framework compatibility work under `kios/` and non-Tarwin framework or infrastructure work in the same sequence range are not listed as implementation evidence. Test-only corrections are folded only where they change what the evidence proves.
        """#).docAttribute("tarwin.coverage.sequence", "19022-19034").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "383-389")

        DocMarkdown(#"""
        Boot, architecture, image and loader evidence: link-closure resolution and installation now prove ownership of the module table's pinned record backing as part of the closure memory contract. The caller supplies the exact backing buffer with which `ImageModuleTable` was initialized because the table keeps that storage private; resolution and withdrawal prove it disjoint from the closure images, dependency order, import-start input, flat import words, handles, order marks, immutable image file/section/name bytes and install evidence before the first write or placement. Overlap is malformed input rather than a partial resolution, rollback or module write, and the loader-memory embedded probe carries the same ownership boundary. rv64 live-translation probe evidence now measures ASID width at the exact Bare-satp boot state before translation is first enabled, records width-plus-one in direct-mapped RAM, restores zero and fences the trial, then requires the same width after translation is live. Zero can only mean the boot measurement never ran, so boot admission and later scheduler setup cannot silently disagree about ASID discovery. These are host, embedded-compile and QEMU probe facts, not physical-hardware acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19022-19034").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "391-408")

        DocMarkdown(#"""
        Memory evidence: measured reclamation and virt-joined background LZ4-to-zstd recompression now compose as one serialized pressure-thread maintenance turn. When the pass clock opens an epoch, the resident and compressed aging join runs exactly once inside the measured reclamation pass before availability is snapshotted, and victim-ordered recompression consumes that same aging report after reclamation rather than halving ages a second time. A clean full conversion quantum still continues on a later turn, but continuation caused by spent conversion budget performs victim work without inventing another aging epoch; the recompression scheduler and clock mutation remain owned by the maintenance state. The independent recompression entry point remains intact, every quantum is bounded, scratch is reused only after the measured pass has returned, and no step sleeps, allocates or re-enters the memory owner.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19022-19034").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "409-421")

        DocMarkdown(#"""
        Hosted macOS power evidence: `MacPowerHost.assertions` centralizes the process's proactive IOKit power assertions for the hosted machine. While policy requires continuity, `.userIdleSystemSleep` prevents automatic user-idle system sleep and `.userIdleDisplaySleep` prevents user-idle display dimming while scanout is active; neither assertion prevents lid close, explicit user sleep, low-battery sleep or thermal sleep. State changes are idempotent rather than churning assertions, acquisition is all-or-nothing, release failure keeps the exact assertion identifier tracked for a later retry, `stop()` releases every owned assertion, and transition cost is scale-tested without retained history. This is hosted power-policy integration evidence, not physical battery or thermal endurance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19022-19034").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "422-433")

        DocMarkdown(#"""
        Harness and CI evidence: continuous-integration object-cache keys now include the workflow object's own fingerprint because the workflow defines the compile and test invocations. Objects built under earlier validation flags therefore cannot be restored as exact same-input evidence after a workflow-flag change, and the workflow-shape check refuses matrix cache keys that omit this input. Unrelated workflow edits deliberately cost one cache generation, which is the safe direction for an input this broad. This strengthens CI evidence hygiene but does not itself add a boot, conformance or performance verdict.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "19022-19034").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "434-442")
    }
}
