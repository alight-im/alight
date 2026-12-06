import DocKit

/// Landed Tarwin evidence supplement for 18015–18031.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2215-2286.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 18015–18031", path: "tarwin/coverage/sequences-18015-18031")
enum CoverageSequence18015To18031 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 18015–18031").docHeading(1).tocID("landed-evidence-supplement-sequences-18015-18031").docAttribute("tarwin.coverage.sequence", "18015-18031").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "2215")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#).docAttribute("tarwin.coverage.sequence", "18015-18031").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "2217-2219")

        DocMarkdown(#"""
        Boot and release evidence: detached boot-set signature preparation now accepts any `ByteSource`, streaming the complete archive through the same BLAKE3 composition the consumer uses while constructing the domain- separated transcript. `tarwin-image-bootsign` reads the immutable archive through one bounded 64 KiB file window rather than one archive-sized resident copy, and a short or failing read refuses the transcript instead of signing bytes the file did not contain. Byte-source preparation is byte-identical to in-memory preparation across a BLAKE3 chunk boundary.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18015-18031").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "2221-2228")

        DocMarkdown(#"""
        Objects and IPC evidence: event endpoint publication rollback is total even when a composition error defeats capacity preflight (EV-001). A failed move-installation drops the unpublished grant, closes any first endpoint name before it can escape the locked publication edge, restores both endpoints' pre-publication signal words and returns `.limit`; event resolution likewise drops its temporary pin without a kernel trap. The platform embedded gate now compiles the large-message copy-on-write IPC composition beside the memory and syscall provider modules, allocation-free for aarch64, x86-64 and RISC-V kernel targets.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18015-18031").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "2230-2238")

        DocMarkdown(#"""
        GPU and compositor evidence: `MosaicMetalOutput` binds the portable output-generation ownership contract to real Metal textures and `MosaicComposition` copies. Registration validates exact mode extent and rejects backing-identity or texture-object aliasing; acquisition carries a never-reset per-slot nonce that makes copied proofs stale; completion is the bound composition's exact GPU completion receipts; a copy failure leaves backing acquired until positive drain evidence; and latch is atomic generation-owned replacement whose retired scanout hit map dies in the same operation. After generation retirement an old acquired backing can finish its one drain transition but cannot latch or acquire again. Hosted tests drive complete frames through real Metal composition and compare scanout pixels and hit geometry across replacement, retirement and drain refusal.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18015-18031").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "2240-2252")

        DocMarkdown(#"""
        Networking evidence: NET-121 converts the Ethernet link mechanism to `EthernetLinkCore`, allocation-free over owner-supplied word and byte memory fixed before the link exists. The keyed pending-next-hop index, per-hop packet queues, destination-unreachable reports, input tag scratch and output framing scratch are fixed mechanism state; each held packet occupies one owner-configured packet slot, so admission remains packet- count backpressure rather than lazy allocation. Neighbor runtimes stay composition-owned behind the serialized `EthernetLinkRuntimes` access surface, and the hosted facade keeps array copies outside the kernel profile. The kernel-profile checker now includes `EthernetLink` for all three embedded targets.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18015-18031").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "2254-2264")

        DocMarkdown(#"""
        Memory evidence: compressed-shard evacuation can carry exact free-byte target buckets. Target selection scans only the fixed architecture-sized free-byte bitset and one bucket head rather than shard geometry, while the victim shard is suppressed so it cannot become its own best target. One bounded pass attempts at most 32 distinct occupants, moves immutable bytes without changing compressed-page identity or owner slots, and reports exact attempted, moved, failed and byte counts plus victim/target exhaustion. The memory kernel supplies the target heads and uses this production `evacuateShard` operation for its bounded maintenance quanta.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18015-18031").docAttribute("tarwin.coverage.item", "evidence-bullet-5").docAttribute("tarwin.coverage.source-lines", "2266-2274")

        DocMarkdown(#"""
        Storage and power evidence: hosted zoned-block validation now proves that writes sharing one device-wide zone write pointer remain ordered across independent hardware queues even when the later write is more urgent and its queue is empty; only completion of the earlier write publishes the later one. The scheduler model also compares zoned media against the issuance rule through partial zones, zone-management operations, flush barriers, cancellation and restart replay. In power logging, `DeviceSleepLogClock` is explicitly noncopyable so the serialized noncopyable composition link can expose the Monotonic clock used by PW-151's unanswered-device record.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18015-18031").docAttribute("tarwin.coverage.item", "evidence-bullet-6").docAttribute("tarwin.coverage.source-lines", "2276-2285")
    }
}
