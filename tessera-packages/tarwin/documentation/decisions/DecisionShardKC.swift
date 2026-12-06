import DocKit

/// Navigation for the `KC` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "KC decision shard", path: "tarwin/decisions/shards/kc")
enum DecisionShardKC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("KC decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 28 Tarwin implementation decision pages whose identifier prefix is KC.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "KC-001", destination: "doc:tarwin/decisions/kc/kc-001-kcore-uses-caller-pinned-fixed-storage-for-collections-1b96f2f3").docListItem()

        DocLink(title: "KC-002", destination: "doc:tarwin/decisions/kc/kc-002-translation-context-identities-aarch64-rv64-asid-x64-pcid-7d4ddb57").docListItem()

        DocLink(title: "KC-003", destination: "doc:tarwin/decisions/kc/kc-003-kcore-atomic-words-are-concrete-32-bit-and-29eb759e").docListItem()

        DocLink(title: "KC-006", destination: "doc:tarwin/decisions/kc/kc-006-kcore-s-owning-contiguous-vector-requires-an-explicit-175b0589").docListItem()

        DocLink(title: "KC-007", destination: "doc:tarwin/decisions/kc/kc-007-kcore-s-sequence-lock-carries-writer-mutual-exclusion-41f0b820").docListItem()

        DocLink(title: "KC-008", destination: "doc:tarwin/decisions/kc/kc-008-kcore-epochs-use-monotonically-advancing-55-bit-epochs-535331f6").docListItem()

        DocLink(title: "KC-009", destination: "doc:tarwin/decisions/kc/kc-009-per-cpu-variable-layout-is-a-fixed-replicated-ab7091c8").docListItem()

        DocLink(title: "KC-010", destination: "doc:tarwin/decisions/kc/kc-010-epoch-slot-depth-255-is-reserved-as-a-13018247").docListItem()

        DocLink(title: "KC-011", destination: "doc:tarwin/decisions/kc/kc-011-debug-lock-order-validation-is-a-fixed-storage-e5187e55").docListItem()

        DocLink(title: "KC-012", destination: "doc:tarwin/decisions/kc/kc-012-interrupt-masking-spin-locks-in-kcore-are-generic-046a4024").docListItem()

        DocLink(title: "KC-013", destination: "doc:tarwin/decisions/kc/kc-013-kcore-integer-keyed-associative-lookup-is-a-fixed-248fefd8").docListItem()

        DocLink(title: "KC-014", destination: "doc:tarwin/decisions/kc/kc-014-kcore-kernelmutex-is-a-fixed-storage-sleeping-mutex-2732d313").docListItem()

        DocLink(title: "KC-017", destination: "doc:tarwin/decisions/kc/kc-017-kcore-priority-ordering-is-a-fixed-capacity-intrusive-97336bc1").docListItem()

        DocLink(title: "KC-015", destination: "doc:tarwin/decisions/kc/kc-015-kcore-kernelcompletion-is-a-one-shot-fixed-storage-7e9361ad").docListItem()

        DocLink(title: "KC-016", destination: "doc:tarwin/decisions/kc/kc-016-kcore-kernelrwlock-uses-one-fixed-64-bit-state-6e8f273e").docListItem()

        DocLink(title: "KC-018", destination: "doc:tarwin/decisions/kc/kc-018-kcore-static-stack-analysis-consumes-a-dense-compiler-c2fb506c").docListItem()

        DocLink(title: "KC-019", destination: "doc:tarwin/decisions/kc/kc-019-kcore-kernelhashmap-is-the-allocating-integer-keyed-map-21f69a67").docListItem()

        DocLink(title: "KC-020", destination: "doc:tarwin/decisions/kc/kc-020-section-8-1-s-function-attributes-are-spelled-e4941f0d").docListItem()

        DocLink(title: "KC-021", destination: "doc:tarwin/decisions/kc/kc-021-under-tarwin-k0001-an-anycontext-function-may-call-d926041b").docListItem()

        DocLink(title: "KC-022", destination: "doc:tarwin/decisions/kc/kc-022-allocates-with-sleeping-allocation-flags-is-the-3e9cbdd1").docListItem()

        DocLink(title: "KC-023", destination: "doc:tarwin/decisions/kc/kc-023-rules-2-and-4-of-section-8-1-76f07817").docListItem()

        DocLink(title: "KC-024", destination: "doc:tarwin/decisions/kc/kc-024-remote-function-calls-section-18-3-go-through-c939e7b4").docListItem()

        DocLink(title: "KC-025", destination: "doc:tarwin/decisions/kc/kc-025-address-space-identifiers-section-18-3-asids-pcids-9dd727b3").docListItem()

        DocLink(title: "KC-026", destination: "doc:tarwin/decisions/kc/kc-026-supersedes-kc-018-where-it-refuses-every-call-da7841e1").docListItem()

        DocLink(title: "KC-027", destination: "doc:tarwin/decisions/kc/kc-027-percpusectionlayout-requireblockalignment-raises-the-3e2763ed").docListItem()

        DocLink(title: "KC-028", destination: "doc:tarwin/decisions/kc/kc-028-the-kernel-build-runs-tarwin-kernel-check-over-39f335c1").docListItem()

        DocLink(title: "KC-029", destination: "doc:tarwin/decisions/kc/kc-029-supersedes-the-wake-chain-half-of-kc-014-8f98eeec").docListItem()

        DocLink(title: "KC-030", destination: "doc:tarwin/decisions/kc/kc-030-kcore-exposes-standalone-system-scope-memory-ordering-9dd1d796").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
