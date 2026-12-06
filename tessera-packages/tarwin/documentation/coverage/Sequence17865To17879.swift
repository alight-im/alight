import DocKit

/// Landed Tarwin evidence supplement for 17865–17879.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2587-2626.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 17865–17879", path: "tarwin/coverage/sequences-17865-17879")
enum CoverageSequence17865To17879 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 17865–17879").docHeading(1).tocID("landed-evidence-supplement-sequences-17865-17879").docAttribute("tarwin.coverage.sequence", "17865-17879").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2587")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "17865-17879").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2589-2591")

        DocMarkdown(#"""
        Memory and boot: volatile purge now cancels every backing transfer prepared for an object whose discard cannot run in the opportunistic quantum, including earlier pages of that object, so live users are not stranded behind pre-effect pressure work while completed revocations remain real progress. UEFI panic-record handoff validation now rejects a remembered variable below the first MiB because tarboot's fresh placement never uses that range; the exact non-volatile boot-services variable form and page-aligned extent validation are unchanged.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17865-17879").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2593-2600")

        DocMarkdown(#"""
        Architecture and virtualization: x64 processor admission has a live QEMU probe in which production CPUID/MSR capture, feature decoding, processor identity and machine-wide accumulation are checked against independent harness models, with exact fail-closed behavior for truncated or tampered evidence and both correct complete and incomplete machine verdicts reported. rv64 wired MSI now models exact APLIC edge/level pending and resampling behavior, masked retargeting and genmsi ordering; the QEMU probe proves genmsi synchronization and a real-time-clock level asserted before unmask. Nested virtualization gains a hardware outer-CPU coordinator in which reflected inner exits complete the outer nested-entry instruction before re-entry, outer interception wins, counter scaling composes and outer, nested-entry and inner instruction work share one exact budget.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17865-17879").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2601-2613")

        DocMarkdown(#"""
        Devices and presentation: USB CCID keypad readers can perform secure PIN verification and modification, serializing the CCID PIN structure and keeping entered digits inside the reader while preserving exact timeout and cancellation evidence. KMetal presentation enforces negotiated output protection at admission and again immediately before publication of a waiting frame; a downgrade never submits the protected source, fails only that frame and cannot be widened through exported presentation. virtio-fs pre-effect host backpressure retains the exact gathered FUSE frame bytes per queue and retries those bytes rather than rereading driver memory the uncompleted guest may mutate; reset remains the cancellation point. These remain host, emulator and driver-contract development gates, not release acceptance evidence.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "17865-17879").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2614-2625")
    }
}
