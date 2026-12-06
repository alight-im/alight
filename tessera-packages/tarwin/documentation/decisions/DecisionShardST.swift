import DocKit

/// Navigation for the `ST` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "ST decision shard", path: "tarwin/decisions/shards/st")
enum DecisionShardST {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("ST decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 87 Tarwin implementation decision pages whose identifier prefix is ST.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "ST-088", destination: "doc:tarwin/decisions/st/st-088-a-hosted-removable-server-whose-protocol-ends-is-960610ea").docListItem()

        DocLink(title: "ST-086", destination: "doc:tarwin/decisions/st/st-086-tarwin-trfs-journal-is-a-separate-layer-5-adce590e").docListItem()

        DocLink(title: "ST-078", destination: "doc:tarwin/decisions/st/st-078-the-a-5-watch-operation-is-a-volume-e7620c0f").docListItem()

        DocLink(title: "ST-079", destination: "doc:tarwin/decisions/st/st-079-server-originated-watch-routing-has-one-exact-object-d1323719").docListItem()

        DocLink(title: "ST-080", destination: "doc:tarwin/decisions/st/st-080-recursive-delete-on-an-a-5-server-volume-171646f2").docListItem()

        DocLink(title: "ST-001", destination: "doc:tarwin/decisions/st/st-001-positional-trfs-range-writes-commit-one-authenticated-copy-840b66b2").docListItem()

        DocLink(title: "ST-002", destination: "doc:tarwin/decisions/st/st-002-a-positional-trfs-range-read-stops-with-an-d6a81c14").docListItem()

        DocLink(title: "ST-003", destination: "doc:tarwin/decisions/st/st-003-recursive-trfs-directory-removal-enumerates-only-the-1e94ca00").docListItem()

        DocLink(title: "ST-004", destination: "doc:tarwin/decisions/st/st-004-trfs-file-clone-publishes-a-key-zero-truncate-1e236e3d").docListItem()

        DocLink(title: "ST-005", destination: "doc:tarwin/decisions/st/st-005-encrypted-trfs-media-construction-requires-a-trusted-3b8ce803").docListItem()

        DocLink(title: "ST-006", destination: "doc:tarwin/decisions/st/st-006-advisory-trfs-byte-range-locks-are-owned-by-84fef2c8").docListItem()

        DocLink(title: "ST-007", destination: "doc:tarwin/decisions/st/st-007-trfs-kernel-node-payloads-carry-the-trusted-nonzero-233a0436").docListItem()

        DocLink(title: "ST-008", destination: "doc:tarwin/decisions/st/st-008-a-terminal-symbolic-link-is-followed-only-when-70a03a8a").docListItem()

        DocLink(title: "ST-009", destination: "doc:tarwin/decisions/st/st-009-a-same-directory-same-name-replace-or-exchange-a8ab8600").docListItem()

        DocLink(title: "ST-010", destination: "doc:tarwin/decisions/st/st-010-trfs-v1-supports-no-replace-directory-moves-and-e842fed7").docListItem()

        DocLink(title: "ST-011", destination: "doc:tarwin/decisions/st/st-011-trfs-namespace-write-resize-and-clone-take-the-f91ba7f7").docListItem()

        DocLink(title: "ST-012", destination: "doc:tarwin/decisions/st/st-012-trfs-computes-sha-256-itself-in-fixed-storage-35424478").docListItem()

        DocLink(title: "ST-013", destination: "doc:tarwin/decisions/st/st-013-trfsaes256xtscipher-is-trfs-s-fixed-storage-portable-aes-0f1773af").docListItem()

        DocLink(title: "ST-014", destination: "doc:tarwin/decisions/st/st-014-trfs-namespace-symbolic-link-creation-exposes-the-format-a12a0e31").docListItem()

        DocLink(title: "ST-015", destination: "doc:tarwin/decisions/st/st-015-blockqueue-registration-owns-an-immutable-blocklimits-41cabc62").docListItem()

        DocLink(title: "ST-016", destination: "doc:tarwin/decisions/st/st-016-a-namespace-lookup-with-followlinks-false-returns-a-1e3f1d28").docListItem()

        DocLink(title: "ST-017", destination: "doc:tarwin/decisions/st/st-017-the-portable-aes-256-cipher-uses-key-independent-5e629811").docListItem()

        DocLink(title: "ST-018", destination: "doc:tarwin/decisions/st/st-018-blockqueue-pending-state-is-an-exact-caller-pinned-d790395e").docListItem()

        DocLink(title: "ST-019", destination: "doc:tarwin/decisions/st/st-019-background-block-bandwidth-is-a-decaying-completed-block-6c39b689").docListItem()

        DocLink(title: "ST-020", destination: "doc:tarwin/decisions/st/st-020-trfs-file-allocate-treats-punchhole-and-zerorange-as-f5504904").docListItem()

        DocLink(title: "ST-021", destination: "doc:tarwin/decisions/st/st-021-a-5-statfilesystem-carries-one-fixed-64-byte-2be284b8").docListItem()

        DocLink(title: "ST-022", destination: "doc:tarwin/decisions/st/st-022-trfs-record-validation-rejects-any-record-that-uses-27cec30f").docListItem()

        DocLink(title: "ST-023", destination: "doc:tarwin/decisions/st/st-023-the-private-fsentry-type-byte-is-file-0-6f247ae3").docListItem()

        DocLink(title: "ST-024", destination: "doc:tarwin/decisions/st/st-024-a-block-zone-action-is-part-of-blockcommand-61386cc0").docListItem()

        DocLink(title: "ST-025", destination: "doc:tarwin/decisions/st/st-025-when-both-trfs-anchors-are-checksum-valid-and-9b25173a").docListItem()

        DocLink(title: "ST-026", destination: "doc:tarwin/decisions/st/st-026-a-5-pending-server-operations-live-in-caller-1e19c646").docListItem()

        DocLink(title: "ST-027", destination: "doc:tarwin/decisions/st/st-027-block-zone-operations-are-ordered-by-their-target-287f990b").docListItem()

        DocLink(title: "ST-028", destination: "doc:tarwin/decisions/st/st-028-a-writable-or-read-only-host-folder-server-06829ea8").docListItem()

        DocLink(title: "ST-029", destination: "doc:tarwin/decisions/st/st-029-in-a-5-a-successful-reply-s-produced-f8286895").docListItem()

        DocLink(title: "ST-030", destination: "doc:tarwin/decisions/st/st-030-a-5-preserves-libtessera-s-append-sentinel-a-3076b94a").docListItem()

        DocLink(title: "ST-031", destination: "doc:tarwin/decisions/st/st-031-a-5-share-direction-is-an-operation-property-221dfa93").docListItem()

        DocLink(title: "ST-032", destination: "doc:tarwin/decisions/st/st-032-the-block-scheduler-implements-the-20-2-one-b884d0f8").docListItem()

        DocLink(title: "ST-033", destination: "doc:tarwin/decisions/st/st-033-a-trfs-watch-payload-owns-caller-pinned-fixed-713eeae5").docListItem()

        DocLink(title: "ST-034", destination: "doc:tarwin/decisions/st/st-034-a-5-fsentry-stores-its-at-most-255-60f0de42").docListItem()

        DocLink(title: "ST-035", destination: "doc:tarwin/decisions/st/st-035-complete-block-dma-vector-validation-is-split-into-96929986").docListItem()

        DocLink(title: "ST-036", destination: "doc:tarwin/decisions/st/st-036-trfs-publication-failures-are-classified-at-the-volume-92259572").docListItem()

        DocLink(title: "ST-037", destination: "doc:tarwin/decisions/st/st-037-trfs-byte-range-lock-capacity-admission-uses-the-92485711").docListItem()

        DocLink(title: "ST-038", destination: "doc:tarwin/decisions/st/st-038-trfs-namespace-protected-object-membership-is-a-cb5560cf").docListItem()

        DocLink(title: "ST-039", destination: "doc:tarwin/decisions/st/st-039-a-confined-trfs-path-walk-uses-caller-pinned-132b60a4").docListItem()

        DocLink(title: "ST-040", destination: "doc:tarwin/decisions/st/st-040-kernel-trfs-namespace-lookup-confined-path-resolution-and-817bbb35").docListItem()

        DocLink(title: "ST-041", destination: "doc:tarwin/decisions/st/st-041-a-host-folder-symboliclink-input-share-is-the-35a3589c").docListItem()

        DocLink(title: "ST-042", destination: "doc:tarwin/decisions/st/st-042-trfs-namespace-enumeration-recursive-unlink-directory-b8d4fa47").docListItem()

        DocLink(title: "ST-043", destination: "doc:tarwin/decisions/st/st-043-the-kernel-s-own-trfs-volume-reaches-a-3548ad84").docListItem()

        DocLink(title: "ST-044", destination: "doc:tarwin/decisions/st/st-044-blockqueue-keeps-its-whole-scheduling-index-inside-the-793fb131").docListItem()

        DocLink(title: "ST-045", destination: "doc:tarwin/decisions/st/st-045-two-ordering-exceptions-to-block-qos-admission-a-fd41f4da").docListItem()

        DocLink(title: "ST-046", destination: "doc:tarwin/decisions/st/st-046-the-hook-sites-for-27-3-block-and-9d8e50e6").docListItem()

        DocLink(title: "ST-047", destination: "doc:tarwin/decisions/st/st-047-trfs-answers-lookups-enumeration-inode-and-page-reads-c327293a").docListItem()

        DocLink(title: "ST-048", destination: "doc:tarwin/decisions/st/st-048-a-head-whose-record-has-no-index-reference-2a3698a7").docListItem()

        DocLink(title: "ST-049", destination: "doc:tarwin/decisions/st/st-049-a-directory-entry-s-index-key-is-the-c49efde9").docListItem()

        DocLink(title: "ST-050", destination: "doc:tarwin/decisions/st/st-050-index-nodes-written-by-the-transaction-in-progress-089f7290").docListItem()

        DocLink(title: "ST-051", destination: "doc:tarwin/decisions/st/st-051-aes-256-xts-with-the-cpu-s-aes-babb6f88").docListItem()

        DocLink(title: "ST-052", destination: "doc:tarwin/decisions/st/st-052-portblockqueue-reserves-a-block-operation-s-completion-296c0bb4").docListItem()

        DocLink(title: "ST-053", destination: "doc:tarwin/decisions/st/st-053-a-positional-file-write-and-a-scatter-gather-3b930e01").docListItem()

        DocLink(title: "ST-054", destination: "doc:tarwin/decisions/st/st-054-trfs-namespace-mutations-create-symlink-creation-file-and-090dc20e").docListItem()

        DocLink(title: "ST-055", destination: "doc:tarwin/decisions/st/st-055-the-swap-file-is-a-regular-trfs-file-bca36ab4").docListItem()

        DocLink(title: "ST-056", destination: "doc:tarwin/decisions/st/st-056-the-guest-check-of-a-volume-on-a-053ea7ee").docListItem()

        DocLink(title: "ST-057", destination: "doc:tarwin/decisions/st/st-057-a-mounted-trfs-volume-takes-its-key-from-65fee92d").docListItem()

        DocLink(title: "ST-058", destination: "doc:tarwin/decisions/st/st-058-a-command-of-the-kernel-s-own-block-09bf933b").docListItem()

        DocLink(title: "ST-059", destination: "doc:tarwin/decisions/st/st-059-the-native-kernel-s-node-file-and-watch-2f30cb5d").docListItem()

        DocLink(title: "ST-060", destination: "doc:tarwin/decisions/st/st-060-node-list-resumes-from-a-cursor-that-trfs-ed52bdfa").docListItem()

        DocLink(title: "ST-061", destination: "doc:tarwin/decisions/st/st-061-kernelfilecontext-trfskernel-runs-every-namespace-and-file-57df7e4a").docListItem()

        DocLink(title: "ST-062", destination: "doc:tarwin/decisions/st/st-062-trfsfilepager-s-indexes-live-in-the-page-and-35491201").docListItem()

        DocLink(title: "ST-063", destination: "doc:tarwin/decisions/st/st-063-a-file-memory-object-over-a-mounted-volume-08ca49ff").docListItem()

        DocLink(title: "ST-064", destination: "doc:tarwin/decisions/st/st-064-section-20-2-s-background-share-is-measured-8d70ade5").docListItem()

        DocLink(title: "ST-065", destination: "doc:tarwin/decisions/st/st-065-names-under-a-node-of-a-file-system-8c4a2861").docListItem()

        DocLink(title: "ST-066", destination: "doc:tarwin/decisions/st/st-066-the-kernel-presents-a-file-system-server-s-fae89b16").docListItem()

        DocLink(title: "ST-067", destination: "doc:tarwin/decisions/st/st-067-a-file-of-a-file-system-server-s-5fc19fc7").docListItem()

        DocLink(title: "ST-068", destination: "doc:tarwin/decisions/st/st-068-the-kernel-s-block-client-issues-forced-unit-e8877fea").docListItem()

        DocLink(title: "ST-069", destination: "doc:tarwin/decisions/st/st-069-the-fat-server-for-removable-media-section-20-b932f6dc").docListItem()

        DocLink(title: "ST-070", destination: "doc:tarwin/decisions/st/st-070-the-exfat-server-for-removable-media-section-20-3981222c").docListItem()

        DocLink(title: "ST-071", destination: "doc:tarwin/decisions/st/st-071-the-background-floor-of-st-019-yields-to-feb622c0").docListItem()

        DocLink(title: "ST-072", destination: "doc:tarwin/decisions/st/st-072-the-on-target-storage-suite-cases-conformance-guest-ae2fc739").docListItem()

        DocLink(title: "ST-074", destination: "doc:tarwin/decisions/st/st-074-the-independent-trfs-reader-s-sector-use-accounting-a85af76c").docListItem()

        DocLink(title: "ST-075", destination: "doc:tarwin/decisions/st/st-075-the-independent-trfs-reader-treats-overlapping-reserved-ed26df9d").docListItem()

        DocLink(title: "ST-076", destination: "doc:tarwin/decisions/st/st-076-the-independent-trfs-reader-treats-a-cycle-in-ab84d528").docListItem()

        DocLink(title: "ST-077", destination: "doc:tarwin/decisions/st/st-077-the-second-trfs-writer-used-for-format-interoperability-1d1d0474").docListItem()

        DocLink(title: "ST-081", destination: "doc:tarwin/decisions/st/st-081-appendix-a-5-extended-attribute-payloads-use-exact-c0c7020b").docListItem()

        DocLink(title: "ST-082", destination: "doc:tarwin/decisions/st/st-082-a-host-folder-volume-s-link-request-gives-aceb794a").docListItem()

        DocLink(title: "ST-083", destination: "doc:tarwin/decisions/st/st-083-a-rename-request-carries-its-mode-in-the-1f008a4d").docListItem()

        DocLink(title: "ST-084", destination: "doc:tarwin/decisions/st/st-084-the-a-5-allocate-request-names-the-file-c71b531a").docListItem()

        DocLink(title: "ST-085", destination: "doc:tarwin/decisions/st/st-085-the-a-5-clone-request-names-the-destination-d21f49a2").docListItem()

        DocLink(title: "ST-087", destination: "doc:tarwin/decisions/st/st-087-the-class-on-a-kernel-mediated-client-block-d670860e").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
