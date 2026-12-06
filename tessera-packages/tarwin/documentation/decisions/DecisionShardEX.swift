import DocKit

/// Navigation for the `EX` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "EX decision shard", path: "tarwin/decisions/shards/ex")
enum DecisionShardEX {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("EX decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 217 Tarwin implementation decision pages whose identifier prefix is EX.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "EX-219", destination: "doc:tarwin/decisions/ex/ex-219-the-blocking-form-of-channel-call-is-its-88ed75dd").docListItem()

        DocLink(title: "EX-218", destination: "doc:tarwin/decisions/ex/ex-218-the-exact-syscall-argument-error-dispatch-and-architecture-fe80249c").docListItem()

        DocLink(title: "EX-214", destination: "doc:tarwin/decisions/ex/ex-214-tarwinchannelcalls-is-part-of-the-system-call-layer-eac31f11").docListItem()

        DocLink(title: "EX-213", destination: "doc:tarwin/decisions/ex/ex-213-a-domain-provider-owning-a-call-wider-than-bc886b81").docListItem()

        DocLink(title: "EX-212", destination: "doc:tarwin/decisions/ex/ex-212-production-thread-create-copies-the-64-byte-initial-ed2ede88").docListItem()

        DocLink(title: "EX-211", destination: "doc:tarwin/decisions/ex/ex-211-production-thread-create-validates-the-control-block-3fd3b70a").docListItem()

        DocLink(title: "EX-001", destination: "doc:tarwin/decisions/ex/ex-001-number-the-135-named-public-23-calls-from-9df802ed").docListItem()

        DocLink(title: "EX-002", destination: "doc:tarwin/decisions/ex/ex-002-generate-train-extensions-separately-from-0x10000-domain-ae144a06").docListItem()

        DocLink(title: "EX-003", destination: "doc:tarwin/decisions/ex/ex-003-use-23-3-vm-vcpu-spelling-probe-attach-2f545569").docListItem()

        DocLink(title: "EX-004", destination: "doc:tarwin/decisions/ex/ex-004-keep-public-presence-at-16-give-fence-the-a74055ac").docListItem()

        DocLink(title: "EX-005", destination: "doc:tarwin/decisions/ex/ex-005-devicekit-calls-occupy-a-separate-0x10100-bank-in-1b558f54").docListItem()

        DocLink(title: "EX-006", destination: "doc:tarwin/decisions/ex/ex-006-resource-handles-carry-only-transfer-inspect-their-0008f76d").docListItem()

        DocLink(title: "EX-007", destination: "doc:tarwin/decisions/ex/ex-007-kernel-entitlement-bits-use-section-25-4-order-bcebee8c").docListItem()

        DocLink(title: "EX-008", destination: "doc:tarwin/decisions/ex/ex-008-diagnostic-names-live-in-the-object-header-as-e6f2d196").docListItem()

        DocLink(title: "EX-009", destination: "doc:tarwin/decisions/ex/ex-009-byte-granular-user-buffers-need-no-alignment-and-a3001d6d").docListItem()

        DocLink(title: "EX-010", destination: "doc:tarwin/decisions/ex/ex-010-thread-current-returns-one-cached-process-local-borrowed-a08f22d3").docListItem()

        DocLink(title: "EX-011", destination: "doc:tarwin/decisions/ex/ex-011-job-create-setpolicy-decode-the-64-byte-jobpolicy-1994a672").docListItem()

        DocLink(title: "EX-012", destination: "doc:tarwin/decisions/ex/ex-012-timer-set-setperiodic-and-cancel-require-write-on-c858e399").docListItem()

        DocLink(title: "EX-013", destination: "doc:tarwin/decisions/ex/ex-013-private-port-enter-takes-two-register-words-port-6519e101").docListItem()

        DocLink(title: "EX-014", destination: "doc:tarwin/decisions/ex/ex-014-time-realtimedetails-takes-one-register-word-the-user-ebc1479b").docListItem()

        DocLink(title: "EX-015", destination: "doc:tarwin/decisions/ex/ex-015-thread-yield-thread-tlsbase-take-zero-words-and-98bacc0b").docListItem()

        DocLink(title: "EX-016", destination: "doc:tarwin/decisions/ex/ex-016-thread-setqos-takes-handle-qos-and-rejects-a-c3b86349").docListItem()

        DocLink(title: "EX-017", destination: "doc:tarwin/decisions/ex/ex-017-log-write-takes-seven-register-words-level-then-77610b84").docListItem()

        DocLink(title: "EX-018", destination: "doc:tarwin/decisions/ex/ex-018-thread-exit-takes-one-register-word-holding-the-7ed1d095").docListItem()

        DocLink(title: "EX-019", destination: "doc:tarwin/decisions/ex/ex-019-async-signal-waiters-live-in-a-central-kernel-44bfd64d").docListItem()

        DocLink(title: "EX-020", destination: "doc:tarwin/decisions/ex/ex-020-channel-signal-mutations-report-through-a-notify-closure-03e5564c").docListItem()

        DocLink(title: "EX-021", destination: "doc:tarwin/decisions/ex/ex-021-trace-wire-shapes-use-pointer-length-pairs-per-3891555f").docListItem()

        DocLink(title: "EX-022", destination: "doc:tarwin/decisions/ex/ex-022-power-wire-shapes-power-read-takes-one-output-3d9edee1").docListItem()

        DocLink(title: "EX-023", destination: "doc:tarwin/decisions/ex/ex-023-system-info-takes-topic-version-out-pointer-out-425cb034").docListItem()

        DocLink(title: "EX-024", destination: "doc:tarwin/decisions/ex/ex-024-thread-spawn-takes-entry-argument-options-pointer-the-0fb80bf0").docListItem()

        DocLink(title: "EX-025", destination: "doc:tarwin/decisions/ex/ex-025-the-spec-defines-the-canonical-errorcode-enum-4-adc28076").docListItem()

        DocLink(title: "EX-026", destination: "doc:tarwin/decisions/ex/ex-026-process-launch-takes-executable-options-pointer-port-key-5f22a338").docListItem()

        DocLink(title: "EX-027", destination: "doc:tarwin/decisions/ex/ex-027-channel-call-takes-channel-request-pointer-request-length-330c5be4").docListItem()

        DocLink(title: "EX-028", destination: "doc:tarwin/decisions/ex/ex-028-thread-setrealtime-refusal-splits-two-spec-distinct-errors-49b2a57c").docListItem()

        DocLink(title: "EX-029", destination: "doc:tarwin/decisions/ex/ex-029-file-data-plane-wire-shapes-read-write-take-1ffc02f7").docListItem()

        DocLink(title: "EX-030", destination: "doc:tarwin/decisions/ex/ex-030-endpoint-wire-shapes-create-takes-family-protocol-options-f04a4888").docListItem()

        DocLink(title: "EX-031", destination: "doc:tarwin/decisions/ex/ex-031-namespace-wire-shapes-lookup-base-path-pointer-path-eade7d94").docListItem()

        DocLink(title: "EX-032", destination: "doc:tarwin/decisions/ex/ex-032-stream-wire-shapes-devicelist-class-out-pointer-out-bc4387d0").docListItem()

        DocLink(title: "EX-033", destination: "doc:tarwin/decisions/ex/ex-033-hosted-endpoint-composition-uses-one-serialized-networker-bfb4d718").docListItem()

        DocLink(title: "EX-034", destination: "doc:tarwin/decisions/ex/ex-034-trfs-directory-enumeration-is-snapshot-scoped-and-returns-6eeeb58b").docListItem()

        DocLink(title: "EX-035", destination: "doc:tarwin/decisions/ex/ex-035-endpoint-keepalive-u32-values-use-socket-units-keepalive-9d88a691").docListItem()

        DocLink(title: "EX-036", destination: "doc:tarwin/decisions/ex/ex-036-datagram-sendflags-more-accumulates-fragments-per-endpoint-d4a6d52b").docListItem()

        DocLink(title: "EX-037", destination: "doc:tarwin/decisions/ex/ex-037-datagram-receiveerrorqueue-is-a-u32-boolean-default-off-ac23d705").docListItem()

        DocLink(title: "EX-038", destination: "doc:tarwin/decisions/ex/ex-038-datagram-receivebuffer-and-sendbuffer-are-u32-byte-budgets-70748e1f").docListItem()

        DocLink(title: "EX-039", destination: "doc:tarwin/decisions/ex/ex-039-endpoint-linger-is-a-u32-stream-close-deadline-20e0653c").docListItem()

        DocLink(title: "EX-040", destination: "doc:tarwin/decisions/ex/ex-040-bindtointerface-is-the-exact-utf-8-byte-identity-bfcf64d3").docListItem()

        DocLink(title: "EX-041", destination: "doc:tarwin/decisions/ex/ex-041-tcpfastopen-uses-rfc-7413-option-kind-34-valid-604a189d").docListItem()

        DocLink(title: "EX-042", destination: "doc:tarwin/decisions/ex/ex-042-passive-tcpfastopen-syn-data-wire-handling-validates-the-74330cc4").docListItem()

        DocLink(title: "EX-043", destination: "doc:tarwin/decisions/ex/ex-043-active-tcpfastopen-sends-cookie-data-only-on-the-6de0a08e").docListItem()

        DocLink(title: "EX-044", destination: "doc:tarwin/decisions/ex/ex-044-tcpfastopen-is-endpoint-option-20-with-the-15-868354a2").docListItem()

        DocLink(title: "EX-045", destination: "doc:tarwin/decisions/ex/ex-045-endpoint-option-values-use-exact-wire-widths-at-4c16de94").docListItem()

        DocLink(title: "EX-046", destination: "doc:tarwin/decisions/ex/ex-046-ttl-hoplimit-and-typeofservice-are-endpoint-owned-ip-0da2c399").docListItem()

        DocLink(title: "EX-047", destination: "doc:tarwin/decisions/ex/ex-047-datagram-endpointinfo-byte-counters-use-the-same-822f3701").docListItem()

        DocLink(title: "EX-048", destination: "doc:tarwin/decisions/ex/ex-048-multipath-endpointinfo-byte-counters-are-session-surface-0439001e").docListItem()

        DocLink(title: "EX-049", destination: "doc:tarwin/decisions/ex/ex-049-nettxbridge-dispatch-passes-wire-bytes-as-a-borrowed-cfb6e303").docListItem()

        DocLink(title: "EX-050", destination: "doc:tarwin/decisions/ex/ex-050-multi-subflow-dss-checksum-failure-closes-the-affected-84a6274a").docListItem()

        DocLink(title: "EX-051", destination: "doc:tarwin/decisions/ex/ex-051-a-valid-received-mp-fastclose-whether-on-an-13972f02").docListItem()

        DocLink(title: "EX-052", destination: "doc:tarwin/decisions/ex/ex-052-locally-initiated-mp-fastclose-uses-rfc-8684-option-e19a80ef").docListItem()

        DocLink(title: "EX-053", destination: "doc:tarwin/decisions/ex/ex-053-a-checksum-failure-on-the-sole-remaining-subflow-9e8a09af").docListItem()

        DocLink(title: "EX-054", destination: "doc:tarwin/decisions/ex/ex-054-when-an-unconfirmed-joined-subflow-acknowledges-data-931d000d").docListItem()

        DocLink(title: "EX-055", destination: "doc:tarwin/decisions/ex/ex-055-a-session-mode-dss-data-ack-is-only-5fd04c55").docListItem()

        DocLink(title: "EX-056", destination: "doc:tarwin/decisions/ex/ex-056-a-missing-or-invalid-mp-join-syn-ack-c92a1601").docListItem()

        DocLink(title: "EX-057", destination: "doc:tarwin/decisions/ex/ex-057-an-active-mp-join-is-not-attached-to-d1851a07").docListItem()

        DocLink(title: "EX-058", destination: "doc:tarwin/decisions/ex/ex-058-an-mptcp-aware-listener-rejects-unknown-or-malformed-58627533").docListItem()

        DocLink(title: "EX-059", destination: "doc:tarwin/decisions/ex/ex-059-a-standalone-data-fin-sent-on-a-tcp-c3cfd3e0").docListItem()

        DocLink(title: "EX-060", destination: "doc:tarwin/decisions/ex/ex-060-the-mp-capable-checksum-decision-belongs-to-the-12ff3db4").docListItem()

        DocLink(title: "EX-061", destination: "doc:tarwin/decisions/ex/ex-061-a-structurally-valid-dss-mapping-whose-checksum-presence-a62e166a").docListItem()

        DocLink(title: "EX-062", destination: "doc:tarwin/decisions/ex/ex-062-dss-mappings-and-their-checksum-pseudo-headers-use-41da01b1").docListItem()

        DocLink(title: "EX-063", destination: "doc:tarwin/decisions/ex/ex-063-mp-capable-s-syn-occupies-the-initial-data-e8c918aa").docListItem()

        DocLink(title: "EX-064", destination: "doc:tarwin/decisions/ex/ex-064-a-passive-mp-capable-carrying-complete-first-data-3f492d75").docListItem()

        DocLink(title: "EX-065", destination: "doc:tarwin/decisions/ex/ex-065-when-the-initial-dsn-is-scheduled-on-the-51daf150").docListItem()

        DocLink(title: "EX-066", destination: "doc:tarwin/decisions/ex/ex-066-outgoing-mp-join-waits-until-a-valid-dss-53776678").docListItem()

        DocLink(title: "EX-067", destination: "doc:tarwin/decisions/ex/ex-067-listener-promotion-pumps-the-newly-accepted-connection-0d2015ff").docListItem()

        DocLink(title: "EX-068", destination: "doc:tarwin/decisions/ex/ex-068-tfo-bytes-acknowledged-with-the-syn-remain-outside-1a89096a").docListItem()

        DocLink(title: "EX-069", destination: "doc:tarwin/decisions/ex/ex-069-ordinary-tcp-endpoint-connects-offer-mp-capable-and-ccd4a77c").docListItem()

        DocLink(title: "EX-070", destination: "doc:tarwin/decisions/ex/ex-070-an-endpoint-listener-resolves-mp-join-tokens-against-7941d1c9").docListItem()

        DocLink(title: "EX-071", destination: "doc:tarwin/decisions/ex/ex-071-when-a-zero-window-prevents-scheduling-and-no-76dbb556").docListItem()

        DocLink(title: "EX-072", destination: "doc:tarwin/decisions/ex/ex-072-worker-generated-tcp-initial-sequence-numbers-use-the-3d23eb5c").docListItem()

        DocLink(title: "EX-073", destination: "doc:tarwin/decisions/ex/ex-073-a-session-mapping-whose-publication-failed-can-be-7b0a18dc").docListItem()

        DocLink(title: "EX-074", destination: "doc:tarwin/decisions/ex/ex-074-active-mp-join-nonces-are-generated-by-hmac-f1de03da").docListItem()

        DocLink(title: "EX-075", destination: "doc:tarwin/decisions/ex/ex-075-a-worker-managed-mptcp-session-binds-its-initial-244a47de").docListItem()

        DocLink(title: "EX-076", destination: "doc:tarwin/decisions/ex/ex-076-a-standalone-data-fin-uses-subflow-sequence-zero-3dfc6619").docListItem()

        DocLink(title: "EX-077", destination: "doc:tarwin/decisions/ex/ex-077-an-initiating-mptcp-endpoint-closing-before-sending-any-f370aac7").docListItem()

        DocLink(title: "EX-078", destination: "doc:tarwin/decisions/ex/ex-078-session-attachment-records-each-established-subflow-s-22ff6fde").docListItem()

        DocLink(title: "EX-079", destination: "doc:tarwin/decisions/ex/ex-079-valid-peer-add-addr-advertisements-queue-an-identical-97e48c61").docListItem()

        DocLink(title: "EX-080", destination: "doc:tarwin/decisions/ex/ex-080-a-confirmed-peer-mp-capable-c-flag-prevents-facc9db7").docListItem()

        DocLink(title: "EX-081", destination: "doc:tarwin/decisions/ex/ex-081-authenticated-peer-advertisements-are-stored-by-address-id-8b37267f").docListItem()

        DocLink(title: "EX-082", destination: "doc:tarwin/decisions/ex/ex-082-tcp-keepalive-activity-is-refreshed-only-after-sequence-aef09159").docListItem()

        DocLink(title: "EX-083", destination: "doc:tarwin/decisions/ex/ex-083-after-remove-addr-withdrawal-each-affected-subflow-ee941a42").docListItem()

        DocLink(title: "EX-084", destination: "doc:tarwin/decisions/ex/ex-084-locally-initiated-remove-addr-immediately-removes-affected-dc5fb3a2").docListItem()

        DocLink(title: "EX-085", destination: "doc:tarwin/decisions/ex/ex-085-worker-managed-mp-capable-keys-are-checked-against-1695840c").docListItem()

        DocLink(title: "EX-086", destination: "doc:tarwin/decisions/ex/ex-086-a-published-single-subflow-mp-fail-ack-remains-f8d26c14").docListItem()

        DocLink(title: "EX-087", destination: "doc:tarwin/decisions/ex/ex-087-accecn-newly-acknowledged-time-is-a-strict-advance-d42b2bc3").docListItem()

        DocLink(title: "EX-088", destination: "doc:tarwin/decisions/ex/ex-088-single-subflow-infinite-fallback-is-connection-wide-and-1ff2bee3").docListItem()

        DocLink(title: "EX-089", destination: "doc:tarwin/decisions/ex/ex-089-session-mode-finite-dss-mappings-may-span-tcp-e276a30f").docListItem()

        DocLink(title: "EX-090", destination: "doc:tarwin/decisions/ex/ex-090-retransmission-of-an-already-published-mapping-preserves-322045f4").docListItem()

        DocLink(title: "EX-091", destination: "doc:tarwin/decisions/ex/ex-091-a-passive-connection-created-by-a-valid-fast-824ecdef").docListItem()

        DocLink(title: "EX-092", destination: "doc:tarwin/decisions/ex/ex-092-an-unacknowledged-active-fast-open-suffix-continues-as-3434cc2c").docListItem()

        DocLink(title: "EX-093", destination: "doc:tarwin/decisions/ex/ex-093-inbound-infinite-fallback-signaled-by-an-infinite-mapping-302da52e").docListItem()

        DocLink(title: "EX-094", destination: "doc:tarwin/decisions/ex/ex-094-multi-queue-input-staging-is-lane-based-rather-2ce6164d").docListItem()

        DocLink(title: "EX-095", destination: "doc:tarwin/decisions/ex/ex-095-rss-queue-counts-are-not-limited-to-powers-4d749ca9").docListItem()

        DocLink(title: "EX-096", destination: "doc:tarwin/decisions/ex/ex-096-physical-receive-ring-composition-owns-exactly-one-bounded-4fa7257e").docListItem()

        DocLink(title: "EX-097", destination: "doc:tarwin/decisions/ex/ex-097-network-ring-entries-encode-offload-metadata-as-words-54ef41e9").docListItem()

        DocLink(title: "EX-100", destination: "doc:tarwin/decisions/ex/ex-100-receive-train-splitting-is-keyed-on-the-driver-7ae68dbd").docListItem()

        DocLink(title: "EX-101", destination: "doc:tarwin/decisions/ex/ex-101-receive-checksum-offload-consumption-happens-inside-the-8c3794da").docListItem()

        DocLink(title: "EX-102", destination: "doc:tarwin/decisions/ex/ex-102-receive-driver-runtime-composition-copies-frame-bytes-out-71c9c93a").docListItem()

        DocLink(title: "EX-103", destination: "doc:tarwin/decisions/ex/ex-103-transmit-checksum-offload-uses-the-partial-sum-contract-95171ee9").docListItem()

        DocLink(title: "EX-104", destination: "doc:tarwin/decisions/ex/ex-104-oversized-udp-datagrams-are-carried-never-rejected-with-c482393d").docListItem()

        DocLink(title: "EX-105", destination: "doc:tarwin/decisions/ex/ex-105-receive-checksum-offload-consumption-applies-to-tcp-095a2dd3").docListItem()

        DocLink(title: "EX-106", destination: "doc:tarwin/decisions/ex/ex-106-transmit-checksum-offload-for-tcp-uses-the-same-8ca089ed").docListItem()

        DocLink(title: "EX-107", destination: "doc:tarwin/decisions/ex/ex-107-the-composition-ping-client-owns-one-fixed-echo-b1914c65").docListItem()

        DocLink(title: "EX-108", destination: "doc:tarwin/decisions/ex/ex-108-zero-copy-network-transmit-scatter-gather-uses-a-1d6afc16").docListItem()

        DocLink(title: "EX-109", destination: "doc:tarwin/decisions/ex/ex-109-contiguous-endpoint-zero-copy-transmit-applies-first-to-a303269f").docListItem()

        DocLink(title: "EX-110", destination: "doc:tarwin/decisions/ex/ex-110-accecn-byte-counter-feedback-emits-the-full-length-8354e091").docListItem()

        DocLink(title: "EX-111", destination: "doc:tarwin/decisions/ex/ex-111-accecn-path-probing-reserves-one-padded-full-byte-e97ef287").docListItem()

        DocLink(title: "EX-112", destination: "doc:tarwin/decisions/ex/ex-112-loopback-worker-generations-publish-transmit-frames-359dbb4b").docListItem()

        DocLink(title: "EX-113", destination: "doc:tarwin/decisions/ex/ex-113-udp-endpoint-receive-and-endpoint-receivefrom-operations-9aa9c766").docListItem()

        DocLink(title: "EX-114", destination: "doc:tarwin/decisions/ex/ex-114-tessera-network-raw-occupies-kernel-entitlement-bit-9-015718ef").docListItem()

        DocLink(title: "EX-115", destination: "doc:tarwin/decisions/ex/ex-115-raw-icmp-endpoint-packet-semantics-are-copy-tap-82ac26d9").docListItem()

        DocLink(title: "EX-116", destination: "doc:tarwin/decisions/ex/ex-116-packetdrill-conformance-begins-with-a-deterministic-in-1627dc8b").docListItem()

        DocLink(title: "EX-117", destination: "doc:tarwin/decisions/ex/ex-117-packetdrill-passive-open-execution-composes-tcplistener-e2c7da4c").docListItem()

        DocLink(title: "EX-118", destination: "doc:tarwin/decisions/ex/ex-118-packetdrill-tcp-option-annotations-are-exact-wire-input-bb671367").docListItem()

        DocLink(title: "EX-119", destination: "doc:tarwin/decisions/ex/ex-119-virtio-net-receive-checksum-offload-is-the-first-6ae33254").docListItem()

        DocLink(title: "EX-120", destination: "doc:tarwin/decisions/ex/ex-120-virtio-net-transmit-checksum-offload-consumes-ring-18dbf794").docListItem()

        DocLink(title: "EX-121", destination: "doc:tarwin/decisions/ex/ex-121-compose-independent-syscall-providers-with-a-compile-time-bad38e90").docListItem()

        DocLink(title: "EX-122", destination: "doc:tarwin/decisions/ex/ex-122-encode-private-thread-create-as-five-register-words-e9cefd1f").docListItem()

        DocLink(title: "EX-123", destination: "doc:tarwin/decisions/ex/ex-123-keep-synchronous-object-wait-sleepers-in-a-separate-86041854").docListItem()

        DocLink(title: "EX-124", destination: "doc:tarwin/decisions/ex/ex-124-implement-the-system-call-continuous-fuzzer-as-a-ab3f6391").docListItem()

        DocLink(title: "EX-125", destination: "doc:tarwin/decisions/ex/ex-125-process-launch-s-private-kernel-submission-accepts-at-18adf0b4").docListItem()

        DocLink(title: "EX-126", destination: "doc:tarwin/decisions/ex/ex-126-handle-info-s-private-native-syscall-takes-the-af1a2eed").docListItem()

        DocLink(title: "EX-127", destination: "doc:tarwin/decisions/ex/ex-127-in-process-launch-startup-entries-a-parent-may-1e945519").docListItem()

        DocLink(title: "EX-128", destination: "doc:tarwin/decisions/ex/ex-128-the-eight-grant-picker-and-interactive-authority-calls-42608cdd").docListItem()

        DocLink(title: "EX-129", destination: "doc:tarwin/decisions/ex/ex-129-file-clone-is-rejected-with-invalidargument-when-file-18b38cc9").docListItem()

        DocLink(title: "EX-130", destination: "doc:tarwin/decisions/ex/ex-130-in-the-jobpolicy-wire-record-a-zero-maxthreads-769b1cf8").docListItem()

        DocLink(title: "EX-131", destination: "doc:tarwin/decisions/ex/ex-131-the-system-call-layer-s-kernel-modules-tarwinabi-f59dfbb1").docListItem()

        DocLink(title: "EX-132", destination: "doc:tarwin/decisions/ex/ex-132-system-call-entry-and-exit-sections-27-3-f54eb7e3").docListItem()

        DocLink(title: "EX-133", destination: "doc:tarwin/decisions/ex/ex-133-waitqueuecontext-monotonic-is-an-anycontext-requirement-8f65d19a").docListItem()

        DocLink(title: "EX-134", destination: "doc:tarwin/decisions/ex/ex-134-the-native-kernel-s-side-of-the-handle-f0b37bc1").docListItem()

        DocLink(title: "EX-135", destination: "doc:tarwin/decisions/ex/ex-135-kernelcallcontext-also-conforms-to-objectpropertycontext-90b3951b").docListItem()

        DocLink(title: "EX-136", destination: "doc:tarwin/decisions/ex/ex-136-the-native-kernel-s-jobs-and-processes-are-a7a16771").docListItem()

        DocLink(title: "EX-137", destination: "doc:tarwin/decisions/ex/ex-137-callmachine-gains-kick-process-stop-thread-of-e6d789ac").docListItem()

        DocLink(title: "EX-138", destination: "doc:tarwin/decisions/ex/ex-138-a-creation-that-finds-its-pool-empty-retries-c8949e7f").docListItem()

        DocLink(title: "EX-139", destination: "doc:tarwin/decisions/ex/ex-139-the-native-kernel-s-threads-are-kernelthreadspace-in-f1c487a1").docListItem()

        DocLink(title: "EX-140", destination: "doc:tarwin/decisions/ex/ex-140-a-thread-made-by-thread-create-starts-at-b295cb64").docListItem()

        DocLink(title: "EX-141", destination: "doc:tarwin/decisions/ex/ex-141-thread-kill-is-accepted-once-for-a-thread-d56e1e3a").docListItem()

        DocLink(title: "EX-142", destination: "doc:tarwin/decisions/ex/ex-142-the-native-kernel-answers-thread-yield-thread-sleep-a6e78afa").docListItem()

        DocLink(title: "EX-143", destination: "doc:tarwin/decisions/ex/ex-143-kernelobjectspace-expire-machine-ends-a-sleep-by-its-a20efc29").docListItem()

        DocLink(title: "EX-144", destination: "doc:tarwin/decisions/ex/ex-144-thread-settlsbase-answers-invalidargument-for-a-value-that-4fad111f").docListItem()

        DocLink(title: "EX-145", destination: "doc:tarwin/decisions/ex/ex-145-the-call-kernel-s-spin-locks-are-classed-0e70c1ac").docListItem()

        DocLink(title: "EX-146", destination: "doc:tarwin/decisions/ex/ex-146-process-creation-is-two-tarwin-only-calls-in-d0751f74").docListItem()

        DocLink(title: "EX-147", destination: "doc:tarwin/decisions/ex/ex-147-kerneltaskcontext-runs-process-create-when-its-machine-is-a5b23158").docListItem()

        DocLink(title: "EX-148", destination: "doc:tarwin/decisions/ex/ex-148-usercopyprimitive-has-two-more-requirements-loaduserbytes-3010bda6").docListItem()

        DocLink(title: "EX-149", destination: "doc:tarwin/decisions/ex/ex-149-a-process-s-standing-in-the-job-tree-000cda11").docListItem()

        DocLink(title: "EX-150", destination: "doc:tarwin/decisions/ex/ex-150-what-a-wait-lends-its-owner-is-the-2d866e00").docListItem()

        DocLink(title: "EX-151", destination: "doc:tarwin/decisions/ex/ex-151-exception-lanes-live-in-kernelexceptionspace-4bc5f11f").docListItem()

        DocLink(title: "EX-152", destination: "doc:tarwin/decisions/ex/ex-152-kerneltaskcontext-raise-is-the-fault-path-run-by-59345984").docListItem()

        DocLink(title: "EX-153", destination: "doc:tarwin/decisions/ex/ex-153-when-the-route-ends-unhandled-exceptionmachine-recordcrash-ea608d12").docListItem()

        DocLink(title: "EX-154", destination: "doc:tarwin/decisions/ex/ex-154-the-wait-on-address-priority-inheritance-boundary-passes-a7386e99").docListItem()

        DocLink(title: "EX-155", destination: "doc:tarwin/decisions/ex/ex-155-object-waitasync-is-a-five-register-synchronous-submission-02159d95").docListItem()

        DocLink(title: "EX-156", destination: "doc:tarwin/decisions/ex/ex-156-a-stream-is-two-objects-of-type-stream-bd771fe9").docListItem()

        DocLink(title: "EX-157", destination: "doc:tarwin/decisions/ex/ex-157-the-kernel-decides-who-holds-each-ring-slot-5d978fff").docListItem()

        DocLink(title: "EX-158", destination: "doc:tarwin/decisions/ex/ex-158-stream-stop-ends-the-run-enqueued-slots-complete-786c6b18").docListItem()

        DocLink(title: "EX-159", destination: "doc:tarwin/decisions/ex/ex-159-stream-lost-stream-count-flags-is-how-the-584a6fd9").docListItem()

        DocLink(title: "EX-160", destination: "doc:tarwin/decisions/ex/ex-160-when-the-last-handle-to-the-device-end-af8f7cce").docListItem()

        DocLink(title: "EX-161", destination: "doc:tarwin/decisions/ex/ex-161-stream-reconfigure-is-accepted-only-while-the-stream-3ccb359b").docListItem()

        DocLink(title: "EX-162", destination: "doc:tarwin/decisions/ex/ex-162-device-list-stream-open-and-stream-control-are-53adbc89").docListItem()

        DocLink(title: "EX-163", destination: "doc:tarwin/decisions/ex/ex-163-object-info-for-job-process-and-thread-is-fcda1092").docListItem()

        DocLink(title: "EX-164", destination: "doc:tarwin/decisions/ex/ex-164-the-time-service-sets-utc-through-three-train-d9cfc736").docListItem()

        DocLink(title: "EX-165", destination: "doc:tarwin/decisions/ex/ex-165-tarwintimekernel-providers-sources-tarwintimekernel-is-the-cbb98f69").docListItem()

        DocLink(title: "EX-166", destination: "doc:tarwin/decisions/ex/ex-166-kerneltaskcontext-proveresource-kind-need-is-the-one-check-58115c0e").docListItem()

        DocLink(title: "EX-167", destination: "doc:tarwin/decisions/ex/ex-167-the-fused-thread-spawn-tarwincall-threadspawn-runs-over-a4aaf79f").docListItem()

        DocLink(title: "EX-168", destination: "doc:tarwin/decisions/ex/ex-168-thread-spawn-admits-the-thread-installs-its-handle-0897d013").docListItem()

        DocLink(title: "EX-169", destination: "doc:tarwin/decisions/ex/ex-169-crash-setreporter-tarwincall-crashsetreporter-libtessera-588c2c4c").docListItem()

        DocLink(title: "EX-170", destination: "doc:tarwin/decisions/ex/ex-170-the-crash-report-is-written-at-the-end-4b7cf7a6").docListItem()

        DocLink(title: "EX-171", destination: "doc:tarwin/decisions/ex/ex-171-system-info-tarwincall-systeminfo-libtessera-20-3-runs-e49d7d09").docListItem()

        DocLink(title: "EX-172", destination: "doc:tarwin/decisions/ex/ex-172-debug-isattached-and-debug-break-tarwincall-857fa907").docListItem()

        DocLink(title: "EX-173", destination: "doc:tarwin/decisions/ex/ex-173-debug-break-with-a-debugger-attached-delivers-a-96a4b582").docListItem()

        DocLink(title: "EX-174", destination: "doc:tarwin/decisions/ex/ex-174-log-write-tarwincall-logwrite-libtessera-20-1-runs-dbe3052b").docListItem()

        DocLink(title: "EX-175", destination: "doc:tarwin/decisions/ex/ex-175-the-kernel-does-not-interpret-a-log-write-c9e49938").docListItem()

        DocLink(title: "EX-176", destination: "doc:tarwin/decisions/ex/ex-176-the-six-trace-calls-tarwincall-traceenabled-tracebegin-7623446f").docListItem()

        DocLink(title: "EX-177", destination: "doc:tarwin/decisions/ex/ex-177-a-trace-category-is-enabled-for-a-call-ab53d5db").docListItem()

        DocLink(title: "EX-178", destination: "doc:tarwin/decisions/ex/ex-178-process-launch-tarwincall-processlaunch-libtessera-11-2-0fc22ea4").docListItem()

        DocLink(title: "EX-179", destination: "doc:tarwin/decisions/ex/ex-179-the-launcher-receives-as-handles-in-its-own-68784e2e").docListItem()

        DocLink(title: "EX-180", destination: "doc:tarwin/decisions/ex/ex-180-the-completion-is-reserved-on-the-caller-s-5ddf5943").docListItem()

        DocLink(title: "EX-181", destination: "doc:tarwin/decisions/ex/ex-181-launch-next-launch-out-capacity-writes-one-request-b9a23798").docListItem()

        DocLink(title: "EX-182", destination: "doc:tarwin/decisions/ex/ex-182-launch-complete-launch-id-status-process-channel-with-b1a5ea62").docListItem()

        DocLink(title: "EX-183", destination: "doc:tarwin/decisions/ex/ex-183-the-eight-presence-calls-run-over-the-native-9fd420e2").docListItem()

        DocLink(title: "EX-184", destination: "doc:tarwin/decisions/ex/ex-184-a-call-that-names-a-presence-fails-notmainprocess-030dc5ca").docListItem()

        DocLink(title: "EX-185", destination: "doc:tarwin/decisions/ex/ex-185-forprocess-is-in-the-caller-s-job-tree-bfc6bf17").docListItem()

        DocLink(title: "EX-186", destination: "doc:tarwin/decisions/ex/ex-186-grant-request-fails-invalidargument-in-the-kernel-when-12218ebd").docListItem()

        DocLink(title: "EX-187", destination: "doc:tarwin/decisions/ex/ex-187-the-kernel-copies-the-interaction-token-and-the-ac81c7cc").docListItem()

        DocLink(title: "EX-188", destination: "doc:tarwin/decisions/ex/ex-188-workinterval-create-join-leave-begin-and-complete-are-ae2a5901").docListItem()

        DocLink(title: "EX-189", destination: "doc:tarwin/decisions/ex/ex-189-the-owner-a-scheduler-workinterval-checks-is-its-ad6507c8").docListItem()

        DocLink(title: "EX-190", destination: "doc:tarwin/decisions/ex/ex-190-random-fill-has-one-kernel-provider-tarwin-security-425b15ba").docListItem()

        DocLink(title: "EX-191", destination: "doc:tarwin/decisions/ex/ex-191-object-operations-whose-type-and-rights-both-decide-d71b9528").docListItem()

        DocLink(title: "EX-192", destination: "doc:tarwin/decisions/ex/ex-192-the-conformance-guest-seeds-its-kernel-random-generator-e9573515").docListItem()

        DocLink(title: "EX-193", destination: "doc:tarwin/decisions/ex/ex-193-object-waitasync-has-one-kernel-provider-tarwin-ipc-bd9850ba").docListItem()

        DocLink(title: "EX-194", destination: "doc:tarwin/decisions/ex/ex-194-boot-resource-objects-are-made-by-kernelresourcespace-6be5cfd9").docListItem()

        DocLink(title: "EX-195", destination: "doc:tarwin/decisions/ex/ex-195-kernelresourcespace-createandinstallbootset-is-the-boot-b1e5ace1").docListItem()

        DocLink(title: "EX-196", destination: "doc:tarwin/decisions/ex/ex-196-exact-dispatch-distinguishes-a-train-unassigned-call-17946be2").docListItem()

        DocLink(title: "EX-197", destination: "doc:tarwin/decisions/ex/ex-197-job-freeze-does-not-cancel-or-restart-a-825f377e").docListItem()

        DocLink(title: "EX-198", destination: "doc:tarwin/decisions/ex/ex-198-a-blocking-syscall-s-completion-timeout-cancellation-and-07457eaf").docListItem()

        DocLink(title: "EX-199", destination: "doc:tarwin/decisions/ex/ex-199-a-process-carries-the-address-range-of-libtessera-0512bdde").docListItem()

        DocLink(title: "EX-200", destination: "doc:tarwin/decisions/ex/ex-200-the-per-process-system-call-range-is-write-bc367c14").docListItem()

        DocLink(title: "EX-201", destination: "doc:tarwin/decisions/ex/ex-201-a-completion-or-service-reply-structured-error-carries-b92816d3").docListItem()

        DocLink(title: "EX-202", destination: "doc:tarwin/decisions/ex/ex-202-a-process-carries-the-address-range-of-libtessera-cc063528").docListItem()

        DocLink(title: "EX-203", destination: "doc:tarwin/decisions/ex/ex-203-an-exception-lane-with-no-handler-a-handler-3a2e35fc").docListItem()

        DocLink(title: "EX-204", destination: "doc:tarwin/decisions/ex/ex-204-register-preservation-conformance-treats-x64-rcx-and-r11-2fe88818").docListItem()

        DocLink(title: "EX-205", destination: "doc:tarwin/decisions/ex/ex-205-a-restartable-blocking-syscall-uses-a-two-step-ba8d8b34").docListItem()

        DocLink(title: "EX-206", destination: "doc:tarwin/decisions/ex/ex-206-process-termination-causes-have-no-priority-order-the-822d695f").docListItem()

        DocLink(title: "EX-207", destination: "doc:tarwin/decisions/ex/ex-207-launch-entry-validation-treats-a-zero-length-name-cf3ca74f").docListItem()

        DocLink(title: "EX-208", destination: "doc:tarwin/decisions/ex/ex-208-jobpolicy-wire-validation-rejects-unknown-flags-every-8a148f4b").docListItem()

        DocLink(title: "EX-209", destination: "doc:tarwin/decisions/ex/ex-209-floating-point-vector-syscall-preservation-conformance-1b8bd7c9").docListItem()

        DocLink(title: "EX-210", destination: "doc:tarwin/decisions/ex/ex-210-thread-control-block-creation-validation-separates-the-5d442a18").docListItem()

        DocLink(title: "EX-215", destination: "doc:tarwin/decisions/ex/ex-215-timer-create-distinguishes-fixed-kernel-object-storage-5998f435").docListItem()

        DocLink(title: "EX-216", destination: "doc:tarwin/decisions/ex/ex-216-object-waitasync-reports-exhaustion-of-either-its-fixed-eea85068").docListItem()

        DocLink(title: "EX-217", destination: "doc:tarwin/decisions/ex/ex-217-timer-set-and-timer-setperiodic-report-exhaustion-of-8252129a").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
