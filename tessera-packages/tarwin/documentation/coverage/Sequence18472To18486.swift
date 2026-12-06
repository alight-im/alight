import DocKit

/// Landed Tarwin evidence supplement for 18472–18486.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 1679-1726.
/// The strict DocKit pipeline renders this tree end-to-end. The markdown
/// original remains the input ledger for later evidence updates pending the
/// separate tree-wide markdown-retirement migration; do not delete it here.
@DocPage(title: "Tarwin coverage sequences 18472–18486", path: "tarwin/coverage/sequences-18472-18486")
enum CoverageSequence18472To18486 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown("Landed evidence supplement: sequences 18472–18486").docHeading(1).tocID("landed-evidence-supplement-sequences-18472-18486").docAttribute("tarwin.coverage.sequence", "18472-18486").docAttribute("tarwin.coverage.item", "heading").docAttribute("tarwin.coverage.source-lines", "1679")

        DocMarkdown(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation and harness evidence landed after the previous supplement without changing the release-blocked status. Documentation-only folds in the same sequence range are not listed as implementation evidence.
        """#).docAttribute("tarwin.coverage.sequence", "18472-18486").docAttribute("tarwin.coverage.item", "introduction").docAttribute("tarwin.coverage.source-lines", "1681-1684")

        DocMarkdown(#"""
        Update evidence: train publication now treats the previous train's kernel and system-call-table facts as release-signing authority rather than unsigned release input (UP-074, copied centrally). `TrainRelease` carries the previous train's manifest together with the detached signature it was published with, and `publishTrain` authenticates that pair exactly as a device does, within the same `trainSignatureCapacity` bound, before decoding or using any fact of it; a missing, oversized, malformed, substituted or differently signed pair refuses as `previousTrain` before any output object is withdrawn or written, so a corrupted or substituted release input cannot mark a kernel-changing train as unchanged and send devices down the unsafe live-update path.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18472-18486").docAttribute("tarwin.coverage.item", "evidence-bullet-1").docAttribute("tarwin.coverage.source-lines", "1686-1696")

        DocMarkdown(#"""
        Device evidence: PCI message-signaled interrupt vector retirement orders its failures exactly — every ordinal in a retired batch is proven known before batch-exactness and MSI vector-identity consistency are judged, so an unknown ordinal is reported as unknown rather than being misreported as inconsistent vector ownership, and the consistency refusal still precedes any state change.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18472-18486").docAttribute("tarwin.coverage.item", "evidence-bullet-2").docAttribute("tarwin.coverage.source-lines", "1697-1702")

        DocMarkdown(#"""
        Harness evidence: the platform gate's suite coverage audit is exact rather than textual. Package-list loops count as suite wiring only while their bodies still invoke `swift test`; the audit extracts exactly those loop entries, so an embedded compile gate, a skip diagnostic or prose mentioning a package never counts as executed evidence, and deleting the invocation makes every entry in the loop unwired again. The hosted conformance registry gains four exact limit rows proven through production admission rather than inspection: the 2^46-byte memory-object size ceiling through tarwin-mm's object-space capacity admission at both architecture page sizes, the 1,048,576-mapping per-process maximum through the production user address space with complete drain admitting a later generation, the 1,000,000-instruction worst-case probe maximum through tarwin-probe's cost algebra with one instruction beyond poisoning the algebra before anything publishes, and the 16,777,216-entry probe map maximum through integer-exact byte-quota division — each with exact boundary acceptance, whole refusal one element beyond and simultaneous actors on separate hosted processors.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18472-18486").docAttribute("tarwin.coverage.item", "evidence-bullet-3").docAttribute("tarwin.coverage.source-lines", "1703-1719")

        DocMarkdown(#"""
        Scheduler evidence: hotplug evacuation scans make progress exactly. Each scan continues where the last one stopped, and the resident scan rotates past the window it copied, so an unmigratable resident at the front of narrow storage cannot hide migratable residents behind it forever; the scan reads at most the storage capacity in resident slots of the one queue, however long evacuation takes.
        """#).docListItem().docAttribute("tarwin.coverage.sequence", "18472-18486").docAttribute("tarwin.coverage.item", "evidence-bullet-4").docAttribute("tarwin.coverage.source-lines", "1720-1725")
    }
}
