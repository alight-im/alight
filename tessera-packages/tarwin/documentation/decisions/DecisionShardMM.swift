import DocKit

/// Navigation for the `MM` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "MM decision shard", path: "tarwin/decisions/shards/mm")
enum DecisionShardMM {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("MM decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 242 Tarwin implementation decision pages whose identifier prefix is MM.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "MM-246", destination: "doc:tarwin/decisions/mm/mm-246-demand-zero-fill-copy-on-write-private-file-8542b9c6").docListItem()

        DocLink(title: "MM-245", destination: "doc:tarwin/decisions/mm/mm-245-virtmemoryfaultlookup-is-the-serialized-memory-owner-s-19651ed4").docListItem()

        DocLink(title: "MM-001", destination: "doc:tarwin/decisions/mm/mm-001-memory-object-records-page-records-and-backing-bytes-f2312366").docListItem()

        DocLink(title: "MM-002", destination: "doc:tarwin/decisions/mm/mm-002-memory-map-dynamic-placement-accepts-an-already-randomized-fb9ee8fc").docListItem()

        DocLink(title: "MM-003", destination: "doc:tarwin/decisions/mm/mm-003-initial-file-readahead-is-conservative-and-bounded-at-18827471").docListItem()

        DocLink(title: "MM-004", destination: "doc:tarwin/decisions/mm/mm-004-background-zstd-level-1-frames-use-standard-single-891ac4f4").docListItem()

        DocLink(title: "MM-005", destination: "doc:tarwin/decisions/mm/mm-005-swap-stream-encryption-is-xchacha20-with-a-per-04e3e255").docListItem()

        DocLink(title: "MM-006", destination: "doc:tarwin/decisions/mm/mm-006-freed-small-objects-enter-per-cpu-caches-only-8235e12d").docListItem()

        DocLink(title: "MM-007", destination: "doc:tarwin/decisions/mm/mm-007-host-side-mte-heap-tests-model-architecturally-tagged-d6396d2c").docListItem()

        DocLink(title: "MM-008", destination: "doc:tarwin/decisions/mm/mm-008-pressure-notices-are-generated-in-strict-reverse-band-4b60989c").docListItem()

        DocLink(title: "MM-009", destination: "doc:tarwin/decisions/mm/mm-009-the-portable-kernel-copy-tag-model-compares-the-6532d23b").docListItem()

        DocLink(title: "MM-010", destination: "doc:tarwin/decisions/mm/mm-010-individually-guarded-large-allocations-use-the-same-tag-18672a1f").docListItem()

        DocLink(title: "MM-011", destination: "doc:tarwin/decisions/mm/mm-011-allocator-entry-points-charge-the-full-backing-extent-fb363de8").docListItem()

        DocLink(title: "MM-012", destination: "doc:tarwin/decisions/mm/mm-012-physical-memory-object-creation-requires-an-explicit-use-1038e6ef").docListItem()

        DocLink(title: "MM-013", destination: "doc:tarwin/decisions/mm/mm-013-memory-object-contiguous-reserves-are-a-boot-frozen-cf7aec01").docListItem()

        DocLink(title: "MM-014", destination: "doc:tarwin/decisions/mm/mm-014-physical-memory-objects-are-backed-only-by-pages-0350f8f8").docListItem()

        DocLink(title: "MM-015", destination: "doc:tarwin/decisions/mm/mm-015-shared-virtual-addressing-uses-one-active-binding-per-8c9a858f").docListItem()

        DocLink(title: "MM-016", destination: "doc:tarwin/decisions/mm/mm-016-memory-object-backing-pages-store-architecture-tags-packed-6ac6db13").docListItem()

        DocLink(title: "MM-017", destination: "doc:tarwin/decisions/mm/mm-017-swap-metadata-records-whether-each-encrypted-compressed-05664baf").docListItem()

        DocLink(title: "MM-018", destination: "doc:tarwin/decisions/mm/mm-018-compressed-blocks-carry-explicit-reference-counts-0f96d532").docListItem()

        DocLink(title: "MM-019", destination: "doc:tarwin/decisions/mm/mm-019-memory-object-entries-own-compressed-block-references-d8f1c8e7").docListItem()

        DocLink(title: "MM-020", destination: "doc:tarwin/decisions/mm/mm-020-swap-write-out-publishes-one-compressed-frame-per-2f6cf675").docListItem()

        DocLink(title: "MM-021", destination: "doc:tarwin/decisions/mm/mm-021-memory-object-entries-reference-swap-slots-by-index-a85f033a").docListItem()

        DocLink(title: "MM-022", destination: "doc:tarwin/decisions/mm/mm-022-13-13-footprint-accounting-uses-opaque-compressedpage-7aeec5d5").docListItem()

        DocLink(title: "MM-023", destination: "doc:tarwin/decisions/mm/mm-023-coldness-is-clock-pro-style-saturation-aging-in-55baeb41").docListItem()

        DocLink(title: "MM-024", destination: "doc:tarwin/decisions/mm/mm-024-compressed-blocks-carry-the-same-saturating-age-as-cdb98226").docListItem()

        DocLink(title: "MM-025", destination: "doc:tarwin/decisions/mm/mm-025-object-level-zstd-recompression-converts-the-object-entry-3074b7bd").docListItem()

        DocLink(title: "MM-026", destination: "doc:tarwin/decisions/mm/mm-026-one-object-level-fault-driver-resolves-every-backing-fd3514ec").docListItem()

        DocLink(title: "MM-027", destination: "doc:tarwin/decisions/mm/mm-027-user-fault-composition-is-one-useraddressspace-c3f0dc90").docListItem()

        DocLink(title: "MM-028", destination: "doc:tarwin/decisions/mm/mm-028-reclamation-is-one-composed-reclaimstep-purge-then-715d8811").docListItem()

        DocLink(title: "MM-029", destination: "doc:tarwin/decisions/mm/mm-029-file-kind-memory-objects-bind-one-immutable-file-509d18be").docListItem()

        DocLink(title: "MM-030", destination: "doc:tarwin/decisions/mm/mm-030-kernel-read-write-pin-have-fully-backing-transparent-944b532d").docListItem()

        DocLink(title: "MM-031", destination: "doc:tarwin/decisions/mm/mm-031-swap-backing-access-is-slot-indexed-in-both-9cd1a0f9").docListItem()

        DocLink(title: "MM-032", destination: "doc:tarwin/decisions/mm/mm-032-device-page-requests-are-serviced-through-one-servicefault-43c20f5c").docListItem()

        DocLink(title: "MM-033", destination: "doc:tarwin/decisions/mm/mm-033-clone-fails-closed-on-pinned-frames-a-pin-5666d66c").docListItem()

        DocLink(title: "MM-034", destination: "doc:tarwin/decisions/mm/mm-034-large-page-promotion-is-decided-end-to-end-4699c726").docListItem()

        DocLink(title: "MM-035", destination: "doc:tarwin/decisions/mm/mm-035-file-memory-objects-and-file-backed-clones-may-9da6225c").docListItem()

        DocLink(title: "MM-036", destination: "doc:tarwin/decisions/mm/mm-036-file-fault-access-pattern-is-per-object-and-6056e871").docListItem()

        DocLink(title: "MM-037", destination: "doc:tarwin/decisions/mm/mm-037-file-backed-dma-pins-require-writable-backing-because-caaf3124").docListItem()

        DocLink(title: "MM-038", destination: "doc:tarwin/decisions/mm/mm-038-a-successful-object-fault-resolution-carries-both-b67fb3a3").docListItem()

        DocLink(title: "MM-039", destination: "doc:tarwin/decisions/mm/mm-039-a-copy-on-write-page-in-a-private-26e349ef").docListItem()

        DocLink(title: "MM-040", destination: "doc:tarwin/decisions/mm/mm-040-unique-object-destruction-is-part-of-object-entry-43a4b75c").docListItem()

        DocLink(title: "MM-041", destination: "doc:tarwin/decisions/mm/mm-041-allocator-object-slot-generations-are-a-monotonic-reuse-eff681ee").docListItem()

        DocLink(title: "MM-042", destination: "doc:tarwin/decisions/mm/mm-042-buddy-leaf-assignment-is-one-shot-boot-composition-0e384498").docListItem()

        DocLink(title: "MM-043", destination: "doc:tarwin/decisions/mm/mm-043-raw-reallocation-validates-exact-ownership-of-the-old-9a1fb04a").docListItem()

        DocLink(title: "MM-044", destination: "doc:tarwin/decisions/mm/mm-044-large-allocation-guard-extents-are-zero-canaries-in-56426eb7").docListItem()

        DocLink(title: "MM-045", destination: "doc:tarwin/decisions/mm/mm-045-allocator-entry-points-are-single-attempt-sleepable-e4ceaa59").docListItem()

        DocLink(title: "MM-046", destination: "doc:tarwin/decisions/mm/mm-046-typeid-zero-is-never-a-valid-heap-type-47213ab0").docListItem()

        DocLink(title: "MM-047", destination: "doc:tarwin/decisions/mm/mm-047-job-memory-charges-use-overflow-checked-exact-arithmetic-eb6f97b3").docListItem()

        DocLink(title: "MM-048", destination: "doc:tarwin/decisions/mm/mm-048-a-cache-line-whose-count-reaches-zero-is-62389d0d").docListItem()

        DocLink(title: "MM-049", destination: "doc:tarwin/decisions/mm/mm-049-every-successful-cache-policy-mutation-increments-a-per-7e1a831f").docListItem()

        DocLink(title: "MM-050", destination: "doc:tarwin/decisions/mm/mm-050-memorycachepolicy-lives-in-kcore-shared-by-the-memory-ed6be877").docListItem()

        DocLink(title: "MM-051", destination: "doc:tarwin/decisions/mm/mm-051-generation-triggered-cache-invalidation-compares-encodings-78897013").docListItem()

        DocLink(title: "MM-052", destination: "doc:tarwin/decisions/mm/mm-052-tlb-invalidation-primitives-are-per-isa-operand-82eb3639").docListItem()

        DocLink(title: "MM-053", destination: "doc:tarwin/decisions/mm/mm-053-stage-2-invalidation-primitives-mirror-the-mm-052-0c86f0e6").docListItem()

        DocLink(title: "MM-054", destination: "doc:tarwin/decisions/mm/mm-054-vt-d-second-level-translation-uses-one-4-573c597c").docListItem()

        DocLink(title: "MM-055", destination: "doc:tarwin/decisions/mm/mm-055-register-based-vt-d-iotlb-invalidation-constructs-8183a6e1").docListItem()

        DocLink(title: "MM-056", destination: "doc:tarwin/decisions/mm/mm-056-conformance-pins-for-the-memory-arch-primitive-surface-7300ca46").docListItem()

        DocLink(title: "MM-057", destination: "doc:tarwin/decisions/mm/mm-057-useraddressspace-range-operations-are-atomic-record-ac4dff91").docListItem()

        DocLink(title: "MM-058", destination: "doc:tarwin/decisions/mm/mm-058-the-memory-syscall-provider-composes-libtessera-6-3-6bf9bf6d").docListItem()

        DocLink(title: "MM-059", destination: "doc:tarwin/decisions/mm/mm-059-copy-on-write-slices-are-windowed-clones-slicecopyonwrite-cb4e9f53").docListItem()

        DocLink(title: "MM-060", destination: "doc:tarwin/decisions/mm/mm-060-the-nocommit-creation-option-forbids-pre-commit-exactly-93d2182a").docListItem()

        DocLink(title: "MM-061", destination: "doc:tarwin/decisions/mm/mm-061-shared-slices-are-flattened-per-entry-write-through-8df6ed73").docListItem()

        DocLink(title: "MM-062", destination: "doc:tarwin/decisions/mm/mm-062-contiguous-memory-objects-never-accept-a-caller-supplied-11e7de5e").docListItem()

        DocLink(title: "MM-063", destination: "doc:tarwin/decisions/mm/mm-063-memory-map-accepts-a-file-handle-by-acquiring-e106e827").docListItem()

        DocLink(title: "MM-064", destination: "doc:tarwin/decisions/mm/mm-064-memory-resize-is-range-exact-under-mappings-growth-b713b671").docListItem()

        DocLink(title: "MM-065", destination: "doc:tarwin/decisions/mm/mm-065-mappinginfo-committed-counts-only-bytes-whose-current-aec7bcbf").docListItem()

        DocLink(title: "MM-066", destination: "doc:tarwin/decisions/mm/mm-066-memory-lock-and-memory-unlock-are-valid-only-31db8325").docListItem()

        DocLink(title: "MM-067", destination: "doc:tarwin/decisions/mm/mm-067-contiguous-memory-objects-resize-in-place-shrinking-d65745d2").docListItem()

        DocLink(title: "MM-068", destination: "doc:tarwin/decisions/mm/mm-068-kernel-entitlement-bit-8-is-tessera-driver-matching-4f58e026").docListItem()

        DocLink(title: "MM-069", destination: "doc:tarwin/decisions/mm/mm-069-memory-composition-bindings-retain-the-validated-creation-1ede1517").docListItem()

        DocLink(title: "MM-070", destination: "doc:tarwin/decisions/mm/mm-070-copy-on-write-clones-and-slices-of-contiguous-9f4940a2").docListItem()

        DocLink(title: "MM-071", destination: "doc:tarwin/decisions/mm/mm-071-volatile-contiguous-memory-is-discarded-all-or-nothing-0c6d32fa").docListItem()

        DocLink(title: "MM-072", destination: "doc:tarwin/decisions/mm/mm-072-user-address-space-memory-accounting-is-a-query-c70208ad").docListItem()

        DocLink(title: "MM-073", destination: "doc:tarwin/decisions/mm/mm-073-memory-setcachepolicy-rejects-changes-after-the-first-fc513cfb").docListItem()

        DocLink(title: "MM-074", destination: "doc:tarwin/decisions/mm/mm-074-memory-read-and-memory-write-validate-the-complete-d746426f").docListItem()

        DocLink(title: "MM-075", destination: "doc:tarwin/decisions/mm/mm-075-mappinginfo-options-reports-the-map-s-fixed-private-4f648b4f").docListItem()

        DocLink(title: "MM-076", destination: "doc:tarwin/decisions/mm/mm-076-a-private-mapping-of-a-nocommit-memory-source-e0363805").docListItem()

        DocLink(title: "MM-077", destination: "doc:tarwin/decisions/mm/mm-077-memory-creation-and-slicing-reserve-a-composition-binding-0de5b4c6").docListItem()

        DocLink(title: "MM-078", destination: "doc:tarwin/decisions/mm/mm-078-a-slice-handle-receives-the-source-handle-s-ca60589b").docListItem()

        DocLink(title: "MM-079", destination: "doc:tarwin/decisions/mm/mm-079-memory-unmap-releases-only-the-requested-intersection-of-987eebc8").docListItem()

        DocLink(title: "MM-080", destination: "doc:tarwin/decisions/mm/mm-080-shrinking-a-memory-object-across-a-live-shared-09d6ba1b").docListItem()

        DocLink(title: "MM-081", destination: "doc:tarwin/decisions/mm/mm-081-zero-length-memory-read-and-memory-write-still-d207de32").docListItem()

        DocLink(title: "MM-082", destination: "doc:tarwin/decisions/mm/mm-082-a-private-file-mapping-preflights-internal-ownership-339e40d2").docListItem()

        DocLink(title: "MM-083", destination: "doc:tarwin/decisions/mm/mm-083-mapping-or-protecting-with-permissions-forbidden-by-the-56151007").docListItem()

        DocLink(title: "MM-084", destination: "doc:tarwin/decisions/mm/mm-084-memory-reserve-searches-for-the-requested-length-at-d75f3bbd").docListItem()

        DocLink(title: "MM-085", destination: "doc:tarwin/decisions/mm/mm-085-a-sealed-backing-object-cannot-be-modified-through-0b6cc247").docListItem()

        DocLink(title: "MM-086", destination: "doc:tarwin/decisions/mm/mm-086-sealing-a-shared-slice-protects-exactly-its-backing-c599e6f9").docListItem()

        DocLink(title: "MM-087", destination: "doc:tarwin/decisions/mm/mm-087-dynamic-memory-map-validates-the-source-handle-required-e10511df").docListItem()

        DocLink(title: "MM-088", destination: "doc:tarwin/decisions/mm/mm-088-memory-query-accepts-an-output-buffer-of-at-85a8dc14").docListItem()

        DocLink(title: "MM-089", destination: "doc:tarwin/decisions/mm/mm-089-memory-commit-and-memory-decommit-validate-complete-00beb1cd").docListItem()

        DocLink(title: "MM-090", destination: "doc:tarwin/decisions/mm/mm-090-the-pagerless-commit-path-refuses-compressed-or-swapped-cb37fefc").docListItem()

        DocLink(title: "MM-091", destination: "doc:tarwin/decisions/mm/mm-091-memory-decommit-requires-the-mapping-s-retained-write-2003015b").docListItem()

        DocLink(title: "MM-092", destination: "doc:tarwin/decisions/mm/mm-092-shared-windows-use-the-backing-object-s-cache-5b186fc2").docListItem()

        DocLink(title: "MM-093", destination: "doc:tarwin/decisions/mm/mm-093-object-space-memory-tag-changes-check-backing-and-1554709d").docListItem()

        DocLink(title: "MM-094", destination: "doc:tarwin/decisions/mm/mm-094-volatile-reclaim-keeps-a-file-cache-lease-while-3aadfabd").docListItem()

        DocLink(title: "MM-095", destination: "doc:tarwin/decisions/mm/mm-095-discard-of-volatile-anonymous-contents-is-whole-object-b69db4bd").docListItem()

        DocLink(title: "MM-096", destination: "doc:tarwin/decisions/mm/mm-096-swap-publication-retires-its-reserved-ledger-slot-when-3b551c49").docListItem()

        DocLink(title: "MM-097", destination: "doc:tarwin/decisions/mm/mm-097-a-reclaim-step-tries-eligible-compression-and-swap-96cba1f1").docListItem()

        DocLink(title: "MM-098", destination: "doc:tarwin/decisions/mm/mm-098-committing-any-page-of-a-discarded-contiguous-object-f78d5d68").docListItem()

        DocLink(title: "MM-099", destination: "doc:tarwin/decisions/mm/mm-099-pagerless-commit-succeeds-for-already-resident-file-leases-1438840d").docListItem()

        DocLink(title: "MM-100", destination: "doc:tarwin/decisions/mm/mm-100-decommitting-a-private-file-page-records-an-anonymous-b94b129c").docListItem()

        DocLink(title: "MM-101", destination: "doc:tarwin/decisions/mm/mm-101-when-volatile-reclaim-loses-private-file-clone-data-5c4c1124").docListItem()

        DocLink(title: "MM-102", destination: "doc:tarwin/decisions/mm/mm-102-a-pager-equipped-memory-context-can-decommit-shared-1ec87d52").docListItem()

        DocLink(title: "MM-103", destination: "doc:tarwin/decisions/mm/mm-103-commit-dispatches-through-the-memory-composition-and-may-dff5088c").docListItem()

        DocLink(title: "MM-105", destination: "doc:tarwin/decisions/mm/mm-105-copy-on-write-slices-retain-compressed-and-swapped-e38a1952").docListItem()

        DocLink(title: "MM-106", destination: "doc:tarwin/decisions/mm/mm-106-memory-resize-dispatches-through-the-owning-composition-so-b03ddfa1").docListItem()

        DocLink(title: "MM-107", destination: "doc:tarwin/decisions/mm/mm-107-the-uncached-syscall-policy-is-accepted-only-for-efb8ed38").docListItem()

        DocLink(title: "MM-108", destination: "doc:tarwin/decisions/mm/mm-108-commit-may-make-sealed-pages-resident-without-changing-0a8a6a51").docListItem()

        DocLink(title: "MM-109", destination: "doc:tarwin/decisions/mm/mm-109-lock-and-unlock-may-update-purgeability-on-sealed-cf95a72a").docListItem()

        DocLink(title: "MM-110", destination: "doc:tarwin/decisions/mm/mm-110-a-failed-backend-object-copy-reports-unsupported-after-8f714741").docListItem()

        DocLink(title: "MM-111", destination: "doc:tarwin/decisions/mm/mm-111-a-failed-backend-decommit-reports-unsupported-after-bd116685").docListItem()

        DocLink(title: "MM-112", destination: "doc:tarwin/decisions/mm/mm-112-cross-core-tlb-shootdown-coordination-uses-monotonically-2ffbf357").docListItem()

        DocLink(title: "MM-113", destination: "doc:tarwin/decisions/mm/mm-113-memorycomposition-may-be-initialized-with-one-caller-8ae43d86").docListItem()

        DocLink(title: "MM-114", destination: "doc:tarwin/decisions/mm/mm-114-memory-translation-revocation-is-a-per-context-composition-a9b6377e").docListItem()

        DocLink(title: "MM-115", destination: "doc:tarwin/decisions/mm/mm-115-memory-unmap-memory-protect-and-memory-decommit-invoke-94c9c9e3").docListItem()

        DocLink(title: "MM-116", destination: "doc:tarwin/decisions/mm/mm-116-completion-waiting-makes-the-completion-check-and-queue-1b4e01b1").docListItem()

        DocLink(title: "MM-117", destination: "doc:tarwin/decisions/mm/mm-117-transparent-large-page-promotion-requires-every-base-page-2b1db9eb").docListItem()

        DocLink(title: "MM-118", destination: "doc:tarwin/decisions/mm/mm-118-kernel-mutex-ownership-is-a-two-phase-publication-5ef022ca").docListItem()

        DocLink(title: "MM-119", destination: "doc:tarwin/decisions/mm/mm-119-process-residentbytes-accounting-counts-exclusive-resident-54b0a754").docListItem()

        DocLink(title: "MM-120", destination: "doc:tarwin/decisions/mm/mm-120-the-critical-memory-pressure-boundary-is-inclusive-jetsam-5a86dc27").docListItem()

        DocLink(title: "MM-121", destination: "doc:tarwin/decisions/mm/mm-121-large-allocations-accept-any-nonzero-power-of-two-f0b6eea5").docListItem()

        DocLink(title: "MM-122", destination: "doc:tarwin/decisions/mm/mm-122-small-payloads-whose-alignment-exceeds-the-64-kib-bd56a130").docListItem()

        DocLink(title: "MM-123", destination: "doc:tarwin/decisions/mm/mm-123-tarwin-memory-pressure-uses-ts-001-s-established-bfc81e51").docListItem()

        DocLink(title: "MM-124", destination: "doc:tarwin/decisions/mm/mm-124-cross-core-translation-shootdown-evidence-is-implemented-33cb421d").docListItem()

        DocLink(title: "MM-125", destination: "doc:tarwin/decisions/mm/mm-125-kernel-stack-retirement-binds-the-exact-odd-shootdown-65ed9991").docListItem()

        DocLink(title: "MM-126", destination: "doc:tarwin/decisions/mm/mm-126-user-address-space-range-operations-carry-serialized-hit-3863cc0e").docListItem()

        DocLink(title: "MM-127", destination: "doc:tarwin/decisions/mm/mm-127-memory-call-user-copies-cross-the-composition-boundary-d21e4084").docListItem()

        DocLink(title: "MM-128", destination: "doc:tarwin/decisions/mm/mm-128-transparent-large-page-promotion-requires-resident-frames-c77c2f25").docListItem()

        DocLink(title: "MM-129", destination: "doc:tarwin/decisions/mm/mm-129-file-lease-reverse-pin-ownership-is-a-per-3db88997").docListItem()

        DocLink(title: "MM-130", destination: "doc:tarwin/decisions/mm/mm-130-shared-slice-shape-ownership-is-a-per-backing-36998db0").docListItem()

        DocLink(title: "MM-131", destination: "doc:tarwin/decisions/mm/mm-131-memory-object-spaces-use-a-caller-owned-allocator-a68d8376").docListItem()

        DocLink(title: "MM-132", destination: "doc:tarwin/decisions/mm/mm-132-allocator-object-metadata-is-an-open-addressed-index-79c94149").docListItem()

        DocLink(title: "MM-133", destination: "doc:tarwin/decisions/mm/mm-133-job-kernel-memory-charge-lookup-is-an-open-0dab5199").docListItem()

        DocLink(title: "MM-134", destination: "doc:tarwin/decisions/mm/mm-134-small-allocator-slab-ownership-and-zone-lookup-are-b24d6389").docListItem()

        DocLink(title: "MM-135", destination: "doc:tarwin/decisions/mm/mm-135-dynamic-first-fit-placement-uses-the-address-space-4ddd1eb4").docListItem()

        DocLink(title: "MM-136", destination: "doc:tarwin/decisions/mm/mm-136-background-zstd-level-1-compression-emits-interoperable-8b9a99d9").docListItem()

        DocLink(title: "MM-137", destination: "doc:tarwin/decisions/mm/mm-137-compression-and-recompression-frame-scratch-may-be-larger-6a69c3ff").docListItem()

        DocLink(title: "MM-138", destination: "doc:tarwin/decisions/mm/mm-138-contiguous-reserve-free-extents-are-indexed-as-maximal-6b1dd733").docListItem()

        DocLink(title: "MM-139", destination: "doc:tarwin/decisions/mm/mm-139-shared-virtual-addressing-bindings-use-two-exact-match-30ddabdd").docListItem()

        DocLink(title: "MM-140", destination: "doc:tarwin/decisions/mm/mm-140-per-cpu-buddy-leaves-carry-intrusive-per-order-d732ec53").docListItem()

        DocLink(title: "MM-141", destination: "doc:tarwin/decisions/mm/mm-141-physical-memory-inventory-consumes-the-canonical-ordered-6c29bf9c").docListItem()

        DocLink(title: "MM-142", destination: "doc:tarwin/decisions/mm/mm-142-large-object-slots-carry-intrusive-exact-match-hash-4d6969e5").docListItem()

        DocLink(title: "MM-143", destination: "doc:tarwin/decisions/mm/mm-143-swap-publication-slots-form-an-intrusive-free-list-4996f653").docListItem()

        DocLink(title: "MM-144", destination: "doc:tarwin/decisions/mm/mm-144-kernel-stack-slots-carry-an-intrusive-base-address-7d7bf635").docListItem()

        DocLink(title: "MM-145", destination: "doc:tarwin/decisions/mm/mm-145-user-address-space-reservations-carry-their-own-intrusive-30c46952").docListItem()

        DocLink(title: "MM-146", destination: "doc:tarwin/decisions/mm/mm-146-memory-composition-bindings-and-mapping-owned-internal-09445ee1").docListItem()

        DocLink(title: "MM-147", destination: "doc:tarwin/decisions/mm/mm-147-small-heap-slabs-join-intrusive-pending-and-draining-a9be4d49").docListItem()

        DocLink(title: "MM-148", destination: "doc:tarwin/decisions/mm/mm-148-volatile-memory-objects-carry-an-intrusive-doubly-linked-dda5500c").docListItem()

        DocLink(title: "MM-149", destination: "doc:tarwin/decisions/mm/mm-149-jetsam-event-serials-are-append-only-and-contiguous-aa2aa3f8").docListItem()

        DocLink(title: "MM-150", destination: "doc:tarwin/decisions/mm/mm-150-shared-memory-windows-carry-intrusive-doubly-linked-cache-6d06b9f5").docListItem()

        DocLink(title: "MM-151", destination: "doc:tarwin/decisions/mm/mm-151-kernel-virtual-width-is-explicit-composition-evidence-x64-d0243f8e").docListItem()

        DocLink(title: "MM-152", destination: "doc:tarwin/decisions/mm/mm-152-resident-frame-reverse-sharing-is-an-intrusive-doubly-e2f29265").docListItem()

        DocLink(title: "MM-153", destination: "doc:tarwin/decisions/mm/mm-153-user-address-space-mappings-carry-an-exact-object-c8242576").docListItem()

        DocLink(title: "MM-154", destination: "doc:tarwin/decisions/mm/mm-154-compressed-memory-object-entries-carry-intrusive-exact-698023d3").docListItem()

        DocLink(title: "MM-155", destination: "doc:tarwin/decisions/mm/mm-155-physical-memory-objects-choose-their-cache-policy-domain-7375e2ff").docListItem()

        DocLink(title: "MM-156", destination: "doc:tarwin/decisions/mm/mm-156-resident-compression-candidates-are-exact-intrusive-37b5e584").docListItem()

        DocLink(title: "MM-157", destination: "doc:tarwin/decisions/mm/mm-157-pressure-jetsam-victim-candidates-live-in-a-caller-6dff6b3e").docListItem()

        DocLink(title: "MM-158", destination: "doc:tarwin/decisions/mm/mm-158-process-footprint-accounting-traverses-the-address-space-s-6ade88f9").docListItem()

        DocLink(title: "MM-159", destination: "doc:tarwin/decisions/mm/mm-159-the-complete-14-allocator-surface-is-a-composition-7c8dc977").docListItem()

        DocLink(title: "MM-160", destination: "doc:tarwin/decisions/mm/mm-160-the-synchronous-cache-policy-wire-numbers-are-exact-4738764c").docListItem()

        DocLink(title: "MM-161", destination: "doc:tarwin/decisions/mm/mm-161-process-footprint-accounting-deduplicates-compressed-22aaa8a3").docListItem()

        DocLink(title: "MM-162", destination: "doc:tarwin/decisions/mm/mm-162-the-memory-pressure-thread-composes-bounded-steps-rather-6b27e12e").docListItem()

        DocLink(title: "MM-163", destination: "doc:tarwin/decisions/mm/mm-163-transparent-large-page-state-is-a-caller-provisioned-1a2bed22").docListItem()

        DocLink(title: "MM-164", destination: "doc:tarwin/decisions/mm/mm-164-kernel-address-space-region-payloads-carry-intrusive-base-23444509").docListItem()

        DocLink(title: "MM-165", destination: "doc:tarwin/decisions/mm/mm-165-address-space-teardown-drains-the-mapping-avl-in-04a79734").docListItem()

        DocLink(title: "MM-166", destination: "doc:tarwin/decisions/mm/mm-166-direct-map-publication-validates-sorted-disjoint-aligned-79f2d054").docListItem()

        DocLink(title: "MM-167", destination: "doc:tarwin/decisions/mm/mm-167-transparent-large-page-contiguity-treats-a-pinned-file-60d797bc").docListItem()

        DocLink(title: "MM-168", destination: "doc:tarwin/decisions/mm/mm-168-resident-frame-aging-uses-the-frame-slots-themselves-7b6bff69").docListItem()

        DocLink(title: "MM-169", destination: "doc:tarwin/decisions/mm/mm-169-kernel-indirect-branch-landing-pads-are-a-boot-e43ee101").docListItem()

        DocLink(title: "MM-170", destination: "doc:tarwin/decisions/mm/mm-170-fixed-address-mapping-authority-covers-the-complete-5ee51172").docListItem()

        DocLink(title: "MM-171", destination: "doc:tarwin/decisions/mm/mm-171-memory-object-page-capacity-is-a-boot-provisioned-fa5bdf26").docListItem()

        DocLink(title: "MM-172", destination: "doc:tarwin/decisions/mm/mm-172-the-complete-kernel-allocator-is-noncopyable-fixed-21224e2d").docListItem()

        DocLink(title: "MM-173", destination: "doc:tarwin/decisions/mm/mm-173-memorycomposition-is-noncopyable-fixed-composition-value-74af83d8").docListItem()

        DocLink(title: "MM-174", destination: "doc:tarwin/decisions/mm/mm-174-kernel-memory-code-never-uses-variadic-min-max-5c89a87d").docListItem()

        DocLink(title: "MM-175", destination: "doc:tarwin/decisions/mm/mm-175-jetsam-enforcement-preflights-exact-event-record-c67ca9d5").docListItem()

        DocLink(title: "MM-176", destination: "doc:tarwin/decisions/mm/mm-176-the-memory-composition-exposes-bounded-cold-memory-epochs-7226a237").docListItem()

        DocLink(title: "MM-177", destination: "doc:tarwin/decisions/mm/mm-177-small-heap-exact-type-size-zones-maintain-an-830d35fc").docListItem()

        DocLink(title: "MM-178", destination: "doc:tarwin/decisions/mm/mm-178-compressed-memory-access-age-is-evidence-of-data-b4b6cb97").docListItem()

        DocLink(title: "MM-179", destination: "doc:tarwin/decisions/mm/mm-179-the-compressed-memory-pool-scales-as-a-fixed-197af83c").docListItem()

        DocLink(title: "MM-180", destination: "doc:tarwin/decisions/mm/mm-180-compressed-candidate-owner-resolution-and-swap-retry-2743e7de").docListItem()

        DocLink(title: "MM-181", destination: "doc:tarwin/decisions/mm/mm-181-transparent-large-page-promotion-never-uses-aarch64-s-e7079345").docListItem()

        DocLink(title: "MM-182", destination: "doc:tarwin/decisions/mm/mm-182-swap-out-migrates-clone-shared-compressed-blocks-by-f59c851c").docListItem()

        DocLink(title: "MM-183", destination: "doc:tarwin/decisions/mm/mm-183-background-zstd-level-1-compression-emits-single-segment-230e459c").docListItem()

        DocLink(title: "MM-184", destination: "doc:tarwin/decisions/mm/mm-184-the-buddy-page-allocator-indexes-cpu-fallback-caller-8443da62").docListItem()

        DocLink(title: "MM-185", destination: "doc:tarwin/decisions/mm/mm-185-the-allocator-object-table-indexes-live-objects-by-f3a3dc54").docListItem()

        DocLink(title: "MM-186", destination: "doc:tarwin/decisions/mm/mm-186-the-13-5-fault-entry-is-useraddressspace-handlepagefault-bde27850").docListItem()

        DocLink(title: "MM-187", destination: "doc:tarwin/decisions/mm/mm-187-a-kernel-address-fault-is-diagnosed-against-the-b927da6a").docListItem()

        DocLink(title: "MM-188", destination: "doc:tarwin/decisions/mm/mm-188-the-frame-pool-behind-memory-objects-memoryobjectspace-is-5369e8cf").docListItem()

        DocLink(title: "MM-189", destination: "doc:tarwin/decisions/mm/mm-189-frozen-processes-are-first-in-line-for-memory-6a846a87").docListItem()

        DocLink(title: "MM-190", destination: "doc:tarwin/decisions/mm/mm-190-the-memory-pressure-thread-13-10-14-5-a851216e").docListItem()

        DocLink(title: "MM-191", destination: "doc:tarwin/decisions/mm/mm-191-placement-without-an-address-13-9-tw-034-9b683a89").docListItem()

        DocLink(title: "MM-192", destination: "doc:tarwin/decisions/mm/mm-192-the-user-regions-follow-appendix-a-2-as-5cdb5b80").docListItem()

        DocLink(title: "MM-193", destination: "doc:tarwin/decisions/mm/mm-193-the-aarch64-direct-map-13-2-kerneldirectmapblocklength-f7873138").docListItem()

        DocLink(title: "MM-194", destination: "doc:tarwin/decisions/mm/mm-194-tarwin-mm-depends-on-kcore-only-36-1-5953ab98").docListItem()

        DocLink(title: "MM-195", destination: "doc:tarwin/decisions/mm/mm-195-32-mappings-per-process-is-maximummappingsperprocess-1-048-e924d6c7").docListItem()

        DocLink(title: "MM-196", destination: "doc:tarwin/decisions/mm/mm-196-16-1-s-copy-on-write-transfer-of-db528475").docListItem()

        DocLink(title: "MM-197", destination: "doc:tarwin/decisions/mm/mm-197-a-copy-on-write-snapshot-is-taken-only-0b06a71c").docListItem()

        DocLink(title: "MM-198", destination: "doc:tarwin/decisions/mm/mm-198-no-function-of-tarwin-mm-recurses-every-ordered-94a1b180").docListItem()

        DocLink(title: "MM-199", destination: "doc:tarwin/decisions/mm/mm-199-tarwin-mm-is-held-to-the-kernel-profile-b797247b").docListItem()

        DocLink(title: "MM-200", destination: "doc:tarwin/decisions/mm/mm-200-the-tagged-kernel-heap-14-3-stores-its-1c7a4933").docListItem()

        DocLink(title: "MM-201", destination: "doc:tarwin/decisions/mm/mm-201-the-tagged-kernel-heap-is-bound-to-aarch64-13b40c94").docListItem()

        DocLink(title: "MM-202", destination: "doc:tarwin/decisions/mm/mm-202-the-translation-tables-of-a-running-user-address-90966268").docListItem()

        DocLink(title: "MM-203", destination: "doc:tarwin/decisions/mm/mm-203-every-edit-of-a-live-entry-is-ordered-c46c8c14").docListItem()

        DocLink(title: "MM-204", destination: "doc:tarwin/decisions/mm/mm-204-userpagetable-keeps-no-count-or-record-per-table-5591cbfa").docListItem()

        DocLink(title: "MM-205", destination: "doc:tarwin/decisions/mm/mm-205-userpagetable-refuses-a-leaf-that-is-writable-and-da23045a").docListItem()

        DocLink(title: "MM-206", destination: "doc:tarwin/decisions/mm/mm-206-the-x64-and-rv64-formats-set-accessed-on-183ac176").docListItem()

        DocLink(title: "MM-207", destination: "doc:tarwin/decisions/mm/mm-207-an-rv64-leaf-carries-a-memory-type-override-8fbbdeaf").docListItem()

        DocLink(title: "MM-208", destination: "doc:tarwin/decisions/mm/mm-208-one-value-per-address-space-usertranslations-owns-both-8eef4fab").docListItem()

        DocLink(title: "MM-209", destination: "doc:tarwin/decisions/mm/mm-209-a-page-s-frame-is-named-to-the-4fdd5af4").docListItem()

        DocLink(title: "MM-210", destination: "doc:tarwin/decisions/mm/mm-210-a-translation-is-published-as-tagged-memory-when-c54382ae").docListItem()

        DocLink(title: "MM-211", destination: "doc:tarwin/decisions/mm/mm-211-reclamation-asks-a-revoker-pagetranslationrevoke-before-it-09849142").docListItem()

        DocLink(title: "MM-212", destination: "doc:tarwin/decisions/mm/mm-212-the-kernel-s-table-memory-for-user-translations-f0dbae6b").docListItem()

        DocLink(title: "MM-213", destination: "doc:tarwin/decisions/mm/mm-213-aarch64-invalidates-a-user-range-with-the-inner-d740c335").docListItem()

        DocLink(title: "MM-214", destination: "doc:tarwin/decisions/mm/mm-214-on-x64-and-rv64-the-port-chooses-what-c6c8b410").docListItem()

        DocLink(title: "MM-215", destination: "doc:tarwin/decisions/mm/mm-215-a-counted-or-unique-object-s-destruction-can-18926a2f").docListItem()

        DocLink(title: "MM-216", destination: "doc:tarwin/decisions/mm/mm-216-the-kernel-s-heap-is-kernelheap-mask-tarwin-8de81f7e").docListItem()

        DocLink(title: "MM-217", destination: "doc:tarwin/decisions/mm/mm-217-where-one-root-translates-both-halves-x64-rv64-86a17dfd").docListItem()

        DocLink(title: "MM-218", destination: "doc:tarwin/decisions/mm/mm-218-the-guard-pages-of-an-allocation-above-64-463af54f").docListItem()

        DocLink(title: "MM-219", destination: "doc:tarwin/decisions/mm/mm-219-tarwinmmports-supplies-the-largemappingplatform-of-mm-218-449fa9df").docListItem()

        DocLink(title: "MM-220", destination: "doc:tarwin/decisions/mm/mm-220-kernel-memory-allocated-on-no-job-s-behalf-fee3d62e").docListItem()

        DocLink(title: "MM-221", destination: "doc:tarwin/decisions/mm/mm-221-the-native-kernel-s-owner-of-memory-objects-6fd99ca4").docListItem()

        DocLink(title: "MM-222", destination: "doc:tarwin/decisions/mm/mm-222-tarwinmemorykernel-publishes-settles-and-revokes-user-2ac8d676").docListItem()

        DocLink(title: "MM-223", destination: "doc:tarwin/decisions/mm/mm-223-section-13-13-defines-a-process-s-footprint-4d90196c").docListItem()

        DocLink(title: "MM-224", destination: "doc:tarwin/decisions/mm/mm-224-sections-13-10-and-14-5-require-a-f2bdc2f2").docListItem()

        DocLink(title: "MM-225", destination: "doc:tarwin/decisions/mm/mm-225-section-13-6-requires-coldness-aging-and-background-174625f5").docListItem()

        DocLink(title: "MM-226", destination: "doc:tarwin/decisions/mm/mm-226-in-the-hosted-pressure-composition-15c9235e").docListItem()

        DocLink(title: "MM-227", destination: "doc:tarwin/decisions/mm/mm-227-kernelmutex-s-owner-word-is-the-one-record-f350ce7c").docListItem()

        DocLink(title: "MM-228", destination: "doc:tarwin/decisions/mm/mm-228-the-malformed-input-target-for-memory-system-calls-abd4a1e2").docListItem()

        DocLink(title: "MM-229", destination: "doc:tarwin/decisions/mm/mm-229-kernelmemoryspace-setfrozen-ofaddressspace-is-the-memory-afdc7946").docListItem()

        DocLink(title: "MM-230", destination: "doc:tarwin/decisions/mm/mm-230-swap-frames-are-authenticated-before-decryption-with-eece2a0f").docListItem()

        DocLink(title: "MM-231", destination: "doc:tarwin/decisions/mm/mm-231-sharedvirtualaddressingtable-carries-a-third-fixed-index-f7725841").docListItem()

        DocLink(title: "MM-232", destination: "doc:tarwin/decisions/mm/mm-232-kernelmemoryspace-is-the-memory-composition-s-shared-b03ae6b9").docListItem()

        DocLink(title: "MM-233", destination: "doc:tarwin/decisions/mm/mm-233-compressed-memory-aging-collects-processor-access-evidence-5f73baed").docListItem()

        DocLink(title: "MM-234", destination: "doc:tarwin/decisions/mm/mm-234-file-read-ahead-context-is-optional-input-to-a28d4be1").docListItem()

        DocLink(title: "MM-235", destination: "doc:tarwin/decisions/mm/mm-235-a-user-fault-that-finds-no-free-frame-11c810c2").docListItem()

        DocLink(title: "MM-236", destination: "doc:tarwin/decisions/mm/mm-236-buddy-contiguous-allocations-above-one-64-page-leaf-6392632c").docListItem()

        DocLink(title: "MM-237", destination: "doc:tarwin/decisions/mm/mm-237-the-boot-contiguous-reserve-is-the-highest-address-dab83618").docListItem()

        DocLink(title: "MM-238", destination: "doc:tarwin/decisions/mm/mm-238-tarwin-mm-virt-tarwinmmvirt-is-a-layer-1-212321e0").docListItem()

        DocLink(title: "MM-239", destination: "doc:tarwin/decisions/mm/mm-239-tarwinmmvirt-treats-transparent-large-pages-as-a-20804153").docListItem()

        DocLink(title: "MM-243", destination: "doc:tarwin/decisions/mm/mm-243-a-backing-operation-s-lifecycle-inside-tarwinmmvirt-is-59f7f0ec").docListItem()

        DocLink(title: "MM-244", destination: "doc:tarwin/decisions/mm/mm-244-a-fault-that-will-publish-the-backing-it-1c978685").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
