import DocKit

/// Navigation for the `SY` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "SY decision shard", path: "tarwin/decisions/shards/sy")
enum DecisionShardSY {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("SY decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 30 Tarwin implementation decision pages whose identifier prefix is SY.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "SY-050", destination: "doc:tarwin/decisions/sy/sy-050-kernelmutex-adaptive-spinning-consumes-caller-supplied-7d315df0").docListItem()

        DocLink(title: "SY-049", destination: "doc:tarwin/decisions/sy/sy-049-addressqueue-bucket-gates-use-the-same-wrapping-ticket-df313dbf").docListItem()

        DocLink(title: "SY-048", destination: "doc:tarwin/decisions/sy/sy-048-sleeping-lock-cancellation-publishes-inheritance-evidence-8eb1e488").docListItem()

        DocLink(title: "SY-047", destination: "doc:tarwin/decisions/sy/sy-047-hostedtranslationshootdown-is-the-hosted-machine-s-package-7e874070").docListItem()

        DocLink(title: "SY-045", destination: "doc:tarwin/decisions/sy/sy-045-translationshootdown-target-cpus-use-servetarget-as-the-3a71964d").docListItem()

        DocLink(title: "SY-044", destination: "doc:tarwin/decisions/sy/sy-044-translationshootdown-has-interrupt-safe-forms-of-explicit-67037ad9").docListItem()

        DocLink(title: "SY-043", destination: "doc:tarwin/decisions/sy/sy-043-kernelspinlock-acquisition-is-a-wrapping-ticket-fifo-5b90f472").docListItem()

        DocLink(title: "SY-042", destination: "doc:tarwin/decisions/sy/sy-042-kernelmutex-kernelrwlock-and-kernelseqlock-have-interrupt-139a33c5").docListItem()

        DocLink(title: "SY-041", destination: "doc:tarwin/decisions/sy/sy-041-kernelwaitqueue-has-interrupt-safe-forms-of-admission-95d84c90").docListItem()

        DocLink(title: "SY-040", destination: "doc:tarwin/decisions/sy/sy-040-addressqueue-has-interrupt-safe-forms-of-address-sleep-af5f30ee").docListItem()

        DocLink(title: "SY-039", destination: "doc:tarwin/decisions/sy/sy-039-kerneledgewaitqueue-has-interrupt-safe-forms-of-admission-f6bc689d").docListItem()

        DocLink(title: "SY-038", destination: "doc:tarwin/decisions/sy/sy-038-epochreclaimer-has-interrupt-safe-forms-of-retirement-and-3841c55b").docListItem()

        DocLink(title: "SY-037", destination: "doc:tarwin/decisions/sy/sy-037-a-bounded-sequence-lock-reader-that-falls-back-0f38809a").docListItem()

        DocLink(title: "SY-001", destination: "doc:tarwin/decisions/sy/sy-001-lock-order-release-is-valid-only-in-exact-ac43135b").docListItem()

        DocLink(title: "SY-001", destination: "doc:tarwin/decisions/sy/sy-001-reader-writer-lock-owner-inheritance-stores-both-inherited-e11d9742").docListItem()

        DocLink(title: "SY-002", destination: "doc:tarwin/decisions/sy/sy-002-mutex-owner-inheritance-is-snapshot-as-both-context-16bdfae1").docListItem()

        DocLink(title: "SY-003", destination: "doc:tarwin/decisions/sy/sy-003-the-32-bit-pi-wait-word-stores-the-a7776aa3").docListItem()

        DocLink(title: "SY-004", destination: "doc:tarwin/decisions/sy/sy-004-sync-requeue-resolves-priority-inheritance-for-the-a0421911").docListItem()

        DocLink(title: "SY-005", destination: "doc:tarwin/decisions/sy/sy-005-reader-writer-lock-waiters-use-two-kind-specific-b081b970").docListItem()

        DocLink(title: "SY-027", destination: "doc:tarwin/decisions/sy/sy-027-tarwin-sync-advanced-tarwinsyncadvanced-is-a-layer-2-e40bb50a").docListItem()

        DocLink(title: "SY-028", destination: "doc:tarwin/decisions/sy/sy-028-edge-exact-condition-waiting-samples-its-condition-once-e0fd0f4b").docListItem()

        DocLink(title: "SY-029", destination: "doc:tarwin/decisions/sy/sy-029-thread-parking-is-one-coalesced-token-plus-one-9ca015ad").docListItem()

        DocLink(title: "SY-030", destination: "doc:tarwin/decisions/sy/sy-030-requeueplancursor-is-the-streaming-classifier-for-sync-c89e6fbd").docListItem()

        DocLink(title: "SY-031", destination: "doc:tarwin/decisions/sy/sy-031-lock-order-witness-and-depth-analysis-live-outside-cf6c9c27").docListItem()

        DocLink(title: "SY-033", destination: "doc:tarwin/decisions/sy/sy-033-lockorderdepth-audithelddepths-is-the-live-depth-half-of-55d6ad27").docListItem()

        DocLink(title: "SY-034", destination: "doc:tarwin/decisions/sy/sy-034-edge-queue-wake-completion-is-two-edges-removal-b1d4b505").docListItem()

        DocLink(title: "SY-035", destination: "doc:tarwin/decisions/sy/sy-035-sequence-lock-writer-publication-uses-a-sequentially-c5d95d80").docListItem()

        DocLink(title: "SY-032", destination: "doc:tarwin/decisions/sy/sy-032-deadline-aware-edge-admission-uses-the-same-private-642f0220").docListItem()

        DocLink(title: "SY-036", destination: "doc:tarwin/decisions/sy/sy-036-translationshootdown-is-built-over-caller-pinned-target-efcbda55").docListItem()

        DocLink(title: "SY-046", destination: "doc:tarwin/decisions/sy/sy-046-published-translation-shootdown-generations-are-explicitly-dcc1652c").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
