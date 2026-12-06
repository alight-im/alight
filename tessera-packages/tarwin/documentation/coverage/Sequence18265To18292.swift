import DocKit

/// Landed Tarwin evidence supplement for 18265–18292.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 1937-1993.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 18265–18292", path: "tarwin/coverage/sequences-18265-18292")
enum CoverageSequence18265To18292 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 18265–18292").docHeading(1).tocID("landed-evidence-supplement-sequences-18265-18292").docAttribute("tarwin.coverage.sequence", "18265-18292").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "1937")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous supplement without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "18265-18292").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "1939-1941")

        DocMarkdown(#"""
        Boot, architecture and validation evidence: the aarch64 UEFI transfer probe runs tarboot's production per-CPU survey, PSCI secondary start and hold, boot-services exit, translation withdrawal, entry-state validation and kernel transfer machine code on QEMU/EDK II, proving entry at EL2 with x0 naming the boot-information block, EL2 translation off, interrupts masked and every other CPU off; the probe can require full section 5.1 admission on a capable model or explicitly separate transfer evidence from admission on a lower model. rv64 clean, flush and deterministic clean-then-invalidate cache-maintenance spans execute through the real Zicbom encodings on QEMU/OpenSBI, and the rv64 conformance driver reports environmental non-execution as missing evidence unless `--require-run` makes it a failure. x64 APX context execution proves eager and, where IBPB is enumerated, process-boundary R16...R31 preservation, while bounded absence prints non-evidence rather than a pass. Bootless composition and signed-W0 boundary checks now write machine-readable verdict rows preserved as host-suite evidence, and the root platform gate records every executed gate independently instead of letting the first failure suppress the rest. These are still emulator/host gates, not physical acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18265-18292").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "1943-1960")

        DocMarkdown(#"""
        Time, power and security evidence: cross-CPU deep-timer mutations produce their owner-kick evidence inside the same lane serialization as the mutation, with hosted machine proof that a foreign arm repairs the owner comparator and fires exactly. `KernelPowerDeadlineRouter` joins the power-service and thermal-poll sources to one deep lane, routes the due center root to exactly the owning drain and leaves the finish pass as the only post-drain comparator write. Platform-key enrollment transcript construction is a fallible prewrite boundary with exact length, output, overflow and input/output disjointness proofs before its first byte.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18265-18292").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "1961-1969")

        DocMarkdown(#"""
        Device, input, storage and I/O evidence: machine inventory carries validated PCI power facts, including exact D0-only evidence for a valid function without the capability and fail-closed absence for malformed evidence. Hosted PCI Express evidence covers slot-command completion timing, write-one-to-clear events, no-op writes, unsupported completion reporting and attention-button latching/interrupt edges. macOS tablet input exposes tip, in-range, both barrel switches, inverted and eraser in the digitizer descriptor and preserves eraser inversion across the points of one proximity stream. Terminal hosted removable servers are withdrawn exactly once instead of remaining silent rings. Production block kernel ports compose with QoS stamping, a real IPC ring and the port-backed queue, proving the authenticated ceiling reaches the driver wire and completion returns through the retained port.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18265-18292").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "1970-1982")

        DocMarkdown(#"""
        Network and virtual-machine evidence: multipath reassembly output occupies owner-fixed ring memory, with atomic mapping admission, exact adoption refusal when memory cannot honor a larger budget and cursor reads rather than quadratic array removal. tvmm migration sessions compose transfer and authenticated control-plane ownership in lockstep, so prepared, commit, abort, abandon and retirement facts cannot diverge between the two halves. Nested virtualization exit qualification preserves exact memory-fault shape and kind, hypercall immediates and exception kinds for the outer hypervisor. These remain composition and hosted/emulator evidence, not confidential-machine or hardware GPU acceptance.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18265-18292").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "1983-1992")
    }
}
