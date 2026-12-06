import DocKit

/// Navigation for the `NET` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "NET decision shard", path: "tarwin/decisions/shards/net")
enum DecisionShardNET {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("NET decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 127 Tarwin implementation decision pages whose identifier prefix is NET.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "NET-129", destination: "doc:tarwin/decisions/net/net-129-the-multipath-pipe-s-per-session-state-is-b63384a2").docListItem()

        DocLink(title: "NET-128", destination: "doc:tarwin/decisions/net/net-128-the-multipath-pipe-s-wire-order-control-and-b1cd7f59").docListItem()

        DocLink(title: "NET-127", destination: "doc:tarwin/decisions/net/net-127-the-multipath-pipe-s-per-subflow-facts-live-14d99bf6").docListItem()

        DocLink(title: "NET-126", destination: "doc:tarwin/decisions/net/net-126-pending-first-transmission-assignments-of-the-multipath-e088a4c3").docListItem()

        DocLink(title: "NET-125", destination: "doc:tarwin/decisions/net/net-125-the-multipath-pipe-s-receive-plane-runs-over-c557ad10").docListItem()

        DocLink(title: "NET-124", destination: "doc:tarwin/decisions/net/net-124-the-multipath-pipe-s-mpsendschedule-runs-over-fixed-aca46d9a").docListItem()

        DocLink(title: "NET-122", destination: "doc:tarwin/decisions/net/net-122-multipath-reassembly-output-is-mpreadablering-over-memory-5a07fb74").docListItem()

        DocLink(title: "NET-121", destination: "doc:tarwin/decisions/net/net-121-ethernet-link-mechanism-state-is-ethernetlinkcore-receive-ee4b96d9").docListItem()

        DocLink(title: "NET-120", destination: "doc:tarwin/decisions/net/net-120-udp-endpoint-mailbox-mechanism-state-is-udpmailboxcore-one-00898472").docListItem()

        DocLink(title: "NET-119", destination: "doc:tarwin/decisions/net/net-119-raw-and-icmp-mailbox-mechanism-state-is-rawmailboxcore-1e0368b0").docListItem()

        DocLink(title: "NET-118", destination: "doc:tarwin/decisions/net/net-118-nettxbridge-remains-the-worker-s-hosted-owner-of-807385e8").docListItem()

        DocLink(title: "NET-115", destination: "doc:tarwin/decisions/net/net-115-tcp-connection-objects-live-in-the-table-s-9eb1136f").docListItem()

        DocLink(title: "NET-114", destination: "doc:tarwin/decisions/net/net-114-tcp-listener-backlog-and-promotion-memory-are-owner-09acda25").docListItem()

        DocLink(title: "NET-113", destination: "doc:tarwin/decisions/net/net-113-tcpconnection-is-part-of-tarwin-net-s-kernel-53d3414b").docListItem()

        DocLink(title: "NET-112", destination: "doc:tarwin/decisions/net/net-112-kernel-profile-network-files-spell-no-string-literal-432acc3e").docListItem()

        DocLink(title: "NET-111", destination: "doc:tarwin/decisions/net/net-111-a-tcp-connection-s-slab-is-owner-supplied-da02001c").docListItem()

        DocLink(title: "NET-110", destination: "doc:tarwin/decisions/net/net-110-a-multipath-subflow-s-bound-mappings-are-mpmappingslab-70c59c3e").docListItem()

        DocLink(title: "NET-108", destination: "doc:tarwin/decisions/net/net-108-a-stream-s-unacknowledged-flights-are-tcpflightslab-one-abfd0ddf").docListItem()

        DocLink(title: "NET-109", destination: "doc:tarwin/decisions/net/net-109-tcp-emission-scratch-is-tcpsegmentscratchslab-memory-fixed-e04b2909").docListItem()

        DocLink(title: "NET-085", destination: "doc:tarwin/decisions/net/net-085-a-pump-s-last-rendered-transport-state-of-1c3793ec").docListItem()

        DocLink(title: "NET-087", destination: "doc:tarwin/decisions/net/net-087-network-service-authority-is-networkauthority-alone-in-c5ad213b").docListItem()

        DocLink(title: "NET-088", destination: "doc:tarwin/decisions/net/net-088-udp-icmp-error-classification-is-udpicmperrorclass-in-08952f9a").docListItem()

        DocLink(title: "NET-001", destination: "doc:tarwin/decisions/net/net-001-reassembly-keeps-one-bounded-cache-per-interface-68449056").docListItem()

        DocLink(title: "NET-002", destination: "doc:tarwin/decisions/net/net-002-the-network-worker-s-initial-route-mtu-is-15dacd90").docListItem()

        DocLink(title: "NET-003", destination: "doc:tarwin/decisions/net/net-003-neighbor-caches-implement-one-rfc-4861-shaped-reachability-20b55523").docListItem()

        DocLink(title: "NET-006", destination: "doc:tarwin/decisions/net/net-006-ipv4-receive-validates-option-tlv-framing-before-transport-4269d551").docListItem()

        DocLink(title: "NET-007", destination: "doc:tarwin/decisions/net/net-007-connectiontable-indexes-exact-tcp-4-tuples-directly-to-bac89c1f").docListItem()

        DocLink(title: "NET-008", destination: "doc:tarwin/decisions/net/net-008-listener-input-walks-intrusive-registration-order-links-b81ec447").docListItem()

        DocLink(title: "NET-009", destination: "doc:tarwin/decisions/net/net-009-udp-endpoint-demux-indexes-mailboxes-by-family-and-598e0352").docListItem()

        DocLink(title: "NET-010", destination: "doc:tarwin/decisions/net/net-010-automatic-mptcp-adoption-is-a-pump-event-drained-b2a8bb47").docListItem()

        DocLink(title: "NET-011", destination: "doc:tarwin/decisions/net/net-011-mp-capable-receiver-token-uniqueness-is-a-reference-5ccca760").docListItem()

        DocLink(title: "NET-012", destination: "doc:tarwin/decisions/net/net-012-raw-and-icmp-input-is-indexed-by-address-5426f8eb").docListItem()

        DocLink(title: "NET-013", destination: "doc:tarwin/decisions/net/net-013-vectored-udp-zero-copy-groups-every-nonempty-payload-6c58aa62").docListItem()

        DocLink(title: "NET-014", destination: "doc:tarwin/decisions/net/net-014-driverless-loopback-transmit-is-composed-through-the-same-bc070a19").docListItem()

        DocLink(title: "NET-015", destination: "doc:tarwin/decisions/net/net-015-endpoint-peek-copies-the-presently-readable-ordered-prefix-16d30e08").docListItem()

        DocLink(title: "NET-016", destination: "doc:tarwin/decisions/net/net-016-endpoint-readiness-rendering-is-event-invalidated-rather-547bce35").docListItem()

        DocLink(title: "NET-025", destination: "doc:tarwin/decisions/net/net-025-ipv4-mapped-dual-stack-endpoints-keep-ipv4-mapped-32ef221e").docListItem()

        DocLink(title: "NET-004", destination: "doc:tarwin/decisions/net/net-004-vpn-tunnel-endpoints-are-kernel-endpoint-objects-whose-bd4f8204").docListItem()

        DocLink(title: "NET-005", destination: "doc:tarwin/decisions/net/net-005-the-family-unspecified-address-is-a-wildcard-endpoint-0c33b05f").docListItem()

        DocLink(title: "NET-017", destination: "doc:tarwin/decisions/net/net-017-mp-join-session-lookup-and-referenced-transmit-vector-8866ff4d").docListItem()

        DocLink(title: "NET-018", destination: "doc:tarwin/decisions/net/net-018-stream-receivebuffer-is-immutable-once-connect-or-listen-1b8454f2").docListItem()

        DocLink(title: "NET-019", destination: "doc:tarwin/decisions/net/net-019-tcp-segmentation-offload-is-a-transport-publication-batch-cdcee6ce").docListItem()

        DocLink(title: "NET-020", destination: "doc:tarwin/decisions/net/net-020-ipv6-router-solicitation-retransmission-is-runtime-state-8aa96fbc").docListItem()

        DocLink(title: "NET-021", destination: "doc:tarwin/decisions/net/net-021-ipv6-extension-header-error-generation-is-split-between-644bad26").docListItem()

        DocLink(title: "NET-022", destination: "doc:tarwin/decisions/net/net-022-tcp-small-segment-avoidance-is-split-at-the-9e4f55b0").docListItem()

        DocLink(title: "NET-023", destination: "doc:tarwin/decisions/net/net-023-tcp-delayed-acknowledgments-are-a-bounded-policy-layered-7579e4dd").docListItem()

        DocLink(title: "NET-024", destination: "doc:tarwin/decisions/net/net-024-sender-silly-window-avoidance-is-exact-byte-window-b6894844").docListItem()

        DocLink(title: "NET-026", destination: "doc:tarwin/decisions/net/net-026-packet-filter-probes-compose-with-tarwin-net-through-271b65b7").docListItem()

        DocLink(title: "NET-027", destination: "doc:tarwin/decisions/net/net-027-per-application-interface-policy-is-one-decision-per-d3dd5244").docListItem()

        DocLink(title: "NET-028", destination: "doc:tarwin/decisions/net/net-028-endpoint-multicast-membership-drives-the-interface-s-bfbe9ca0").docListItem()

        DocLink(title: "NET-029", destination: "doc:tarwin/decisions/net/net-029-a-stream-send-span-at-or-above-networker-85dda4d9").docListItem()

        DocLink(title: "NET-030", destination: "doc:tarwin/decisions/net/net-030-the-ethernet-layer-of-an-interface-is-ethernetlink-49b1b076").docListItem()

        DocLink(title: "NET-031", destination: "doc:tarwin/decisions/net/net-031-the-multicast-host-state-of-net-028-speaks-e102a408").docListItem()

        DocLink(title: "NET-032", destination: "doc:tarwin/decisions/net/net-032-autoconfigured-ipv6-addresses-use-stable-opaque-8d2510f3").docListItem()

        DocLink(title: "NET-033", destination: "doc:tarwin/decisions/net/net-033-the-streams-a-listener-has-promoted-and-nobody-b4765796").docListItem()

        DocLink(title: "NET-034", destination: "doc:tarwin/decisions/net/net-034-endpoint-filter-probes-compose-with-tarwin-net-through-57a501b3").docListItem()

        DocLink(title: "NET-035", destination: "doc:tarwin/decisions/net/net-035-section-21-4-lists-receive-coalescing-among-the-e8634944").docListItem()

        DocLink(title: "NET-036", destination: "doc:tarwin/decisions/net/net-036-tarwinnet-is-converted-to-the-kernel-profile-embedded-77842122").docListItem()

        DocLink(title: "NET-037", destination: "doc:tarwin/decisions/net/net-037-converted-tables-of-the-network-runtime-index-through-806978a9").docListItem()

        DocLink(title: "NET-038", destination: "doc:tarwin/decisions/net/net-038-the-connection-table-s-slots-ids-and-demultiplexing-2d0f59e1").docListItem()

        DocLink(title: "NET-039", destination: "doc:tarwin/decisions/net/net-039-the-receive-half-of-a-stream-is-tcpreassembly-0e9ace03").docListItem()

        DocLink(title: "NET-040", destination: "doc:tarwin/decisions/net/net-040-ip-fragment-reassembly-is-ipreassembly-in-words-the-e0f5557a").docListItem()

        DocLink(title: "NET-041", destination: "doc:tarwin/decisions/net/net-041-the-neighbor-cache-is-neighborcache-in-words-the-4e5f2bb5").docListItem()

        DocLink(title: "NET-042", destination: "doc:tarwin/decisions/net/net-042-receive-side-input-staging-is-rsslanes-in-words-62f88c34").docListItem()

        DocLink(title: "NET-043", destination: "doc:tarwin/decisions/net/net-043-a-packet-filter-invocation-s-packetfiltercontext-holds-a-0802a8cc").docListItem()

        DocLink(title: "NET-044", destination: "doc:tarwin/decisions/net/net-044-an-endpoint-s-qos-is-one-bit-whether-f9b59d75").docListItem()

        DocLink(title: "NET-045", destination: "doc:tarwin/decisions/net/net-045-the-interface-transmit-queue-keeps-its-indexes-inside-49f6ec63").docListItem()

        DocLink(title: "NET-046", destination: "doc:tarwin/decisions/net/net-046-the-mptcp-option-codecs-mptcp-swift-write-through-cfa5a282").docListItem()

        DocLink(title: "NET-047", destination: "doc:tarwin/decisions/net/net-047-a-datagram-sender-gives-a-packet-s-transmit-8e7dc6e1").docListItem()

        DocLink(title: "NET-048", destination: "doc:tarwin/decisions/net/net-048-the-interface-receive-queue-interfacerxqueue-keeps-its-b8b727b0").docListItem()

        DocLink(title: "NET-049", destination: "doc:tarwin/decisions/net/net-049-an-interface-in-the-kernel-profile-is-two-0bbdf217").docListItem()

        DocLink(title: "NET-050", destination: "doc:tarwin/decisions/net/net-050-the-per-application-interface-policy-state-of-a-0b7fb3b0").docListItem()

        DocLink(title: "NET-051", destination: "doc:tarwin/decisions/net/net-051-ipv6-router-discovery-and-address-configuration-of-a-62e8e709").docListItem()

        DocLink(title: "NET-052", destination: "doc:tarwin/decisions/net/net-052-igmpv3-mldv2-host-membership-of-one-interface-and-de58cf1b").docListItem()

        DocLink(title: "NET-053", destination: "doc:tarwin/decisions/net/net-053-one-interface-s-neighbor-and-address-runtime-is-b5be0355").docListItem()

        DocLink(title: "NET-054", destination: "doc:tarwin/decisions/net/net-054-the-mptcp-connection-level-data-planes-are-mpsendstream-86047e0a").docListItem()

        DocLink(title: "NET-055", destination: "doc:tarwin/decisions/net/net-055-the-mptcp-session-scheduler-is-mpsendschedule-a-value-59b62467").docListItem()

        DocLink(title: "NET-056", destination: "doc:tarwin/decisions/net/net-056-the-mptcp-session-is-mpsessiontable-a-value-over-bc9a8db3").docListItem()

        DocLink(title: "NET-057", destination: "doc:tarwin/decisions/net/net-057-a-datagram-endpoint-s-receive-side-is-converted-cdb5f221").docListItem()

        DocLink(title: "NET-058", destination: "doc:tarwin/decisions/net/net-058-a-datagram-endpoint-s-send-side-is-converted-cae8a9f2").docListItem()

        DocLink(title: "NET-059", destination: "doc:tarwin/decisions/net/net-059-tarwinnet-reads-a-buffer-list-endpoint-send-sendto-bd383f30").docListItem()

        DocLink(title: "NET-060", destination: "doc:tarwin/decisions/net/net-060-endpoint-operations-are-carried-on-a-port-s-3e7082d9").docListItem()

        DocLink(title: "NET-061", destination: "doc:tarwin/decisions/net/net-061-the-vpn-tunnel-mechanism-of-section-21-3-7092306d").docListItem()

        DocLink(title: "NET-062", destination: "doc:tarwin/decisions/net/net-062-a-stream-s-untransmitted-payload-is-tcpoutputring-tarwin-4cc163fb").docListItem()

        DocLink(title: "NET-063", destination: "doc:tarwin/decisions/net/net-063-the-segments-a-stream-has-sent-and-holds-f54f8de3").docListItem()

        DocLink(title: "NET-064", destination: "doc:tarwin/decisions/net/net-064-a-tcp-connection-s-path-and-the-writer-0eaf91df").docListItem()

        DocLink(title: "NET-065", destination: "doc:tarwin/decisions/net/net-065-the-mappings-a-subflow-has-bound-and-its-8bb00390").docListItem()

        DocLink(title: "NET-066", destination: "doc:tarwin/decisions/net/net-066-what-a-subflow-reports-to-its-mptcp-session-37a17f59").docListItem()

        DocLink(title: "NET-067", destination: "doc:tarwin/decisions/net/net-067-the-pinned-sources-a-stream-still-holds-are-f9a44273").docListItem()

        DocLink(title: "NET-068", destination: "doc:tarwin/decisions/net/net-068-a-connection-puts-every-segment-together-through-a-94949825").docListItem()

        DocLink(title: "NET-069", destination: "doc:tarwin/decisions/net/net-069-a-connection-sends-from-views-what-it-is-22e2c7b6").docListItem()

        DocLink(title: "NET-070", destination: "doc:tarwin/decisions/net/net-070-a-connection-receives-from-views-a-segment-reaches-90e36015").docListItem()

        DocLink(title: "NET-071", destination: "doc:tarwin/decisions/net/net-071-what-a-listener-or-a-crossed-open-keeps-c8c71ec5").docListItem()

        DocLink(title: "NET-072", destination: "doc:tarwin/decisions/net/net-072-a-listener-s-half-open-handshakes-are-held-5bf785d9").docListItem()

        DocLink(title: "NET-073", destination: "doc:tarwin/decisions/net/net-073-the-join-rejections-a-listener-could-not-send-f20245e0").docListItem()

        DocLink(title: "NET-074", destination: "doc:tarwin/decisions/net/net-074-a-listener-takes-segments-and-hands-answers-on-d36af9df").docListItem()

        DocLink(title: "NET-075", destination: "doc:tarwin/decisions/net/net-075-a-connection-hands-its-session-one-event-at-6f4bde04").docListItem()

        DocLink(title: "NET-076", destination: "doc:tarwin/decisions/net/net-076-what-a-connection-says-of-a-segment-travels-ecddc167").docListItem()

        DocLink(title: "NET-077", destination: "doc:tarwin/decisions/net/net-077-where-a-connection-reports-the-sources-it-no-6f3036f2").docListItem()

        DocLink(title: "NET-078", destination: "doc:tarwin/decisions/net/net-078-a-multi-queue-receive-bridge-is-netrxlanes-tarwin-edfa5c94").docListItem()

        DocLink(title: "NET-079", destination: "doc:tarwin/decisions/net/net-079-the-endpoint-operations-taken-from-port-rings-and-86c723a1").docListItem()

        DocLink(title: "NET-080", destination: "doc:tarwin/decisions/net/net-080-the-release-reports-zero-copy-stream-sources-make-a059c99b").docListItem()

        DocLink(title: "NET-081", destination: "doc:tarwin/decisions/net/net-081-a-receive-operation-s-snapshot-of-pinned-writable-34d7c3f9").docListItem()

        DocLink(title: "NET-082", destination: "doc:tarwin/decisions/net/net-082-the-grant-every-asynchronous-endpoint-operation-holds-is-f7260d75").docListItem()

        DocLink(title: "NET-083", destination: "doc:tarwin/decisions/net/net-083-an-endpoint-filter-invocation-reads-its-packet-through-57328e67").docListItem()

        DocLink(title: "NET-084", destination: "doc:tarwin/decisions/net/net-084-per-flow-departure-pacing-state-is-flowpacertable-tarwin-8ebc0512").docListItem()

        DocLink(title: "NET-086", destination: "doc:tarwin/decisions/net/net-086-raw-and-icmp-endpoint-input-parsing-is-rawpacketview-7f8c6d4f").docListItem()

        DocLink(title: "NET-089", destination: "doc:tarwin/decisions/net/net-089-an-ethernet-receive-frame-header-is-ethernetframeview-b2e4efd5").docListItem()

        DocLink(title: "NET-090", destination: "doc:tarwin/decisions/net/net-090-a-link-s-on-link-prefixes-and-default-a99aa6a0").docListItem()

        DocLink(title: "NET-091", destination: "doc:tarwin/decisions/net/net-091-a-receive-driver-s-validated-but-unsynchronized-completion-46928dde").docListItem()

        DocLink(title: "NET-092", destination: "doc:tarwin/decisions/net/net-092-an-interface-transmit-bridge-s-outstanding-pin-identities-b4ecef75").docListItem()

        DocLink(title: "NET-093", destination: "doc:tarwin/decisions/net/net-093-the-transmit-bridge-itself-is-txbridge-tarwin-net-17f796df").docListItem()

        DocLink(title: "NET-094", destination: "doc:tarwin/decisions/net/net-094-the-receive-driver-itself-is-rxdriver-tarwin-net-d1bea04a").docListItem()

        DocLink(title: "NET-095", destination: "doc:tarwin/decisions/net/net-095-the-checksum-of-logically-concatenated-transmit-spans-is-61a8ec46").docListItem()

        DocLink(title: "NET-096", destination: "doc:tarwin/decisions/net/net-096-the-endpoint-shutdown-syscall-provider-names-a-7cd5f0dd").docListItem()

        DocLink(title: "NET-097", destination: "doc:tarwin/decisions/net/net-097-a-tcp-connection-tuple-is-an-inline-tcptuple-136afe87").docListItem()

        DocLink(title: "NET-098", destination: "doc:tarwin/decisions/net/net-098-an-interfaceaddress-carries-whether-it-is-an-rfc-f11039d0").docListItem()

        DocLink(title: "NET-100", destination: "doc:tarwin/decisions/net/net-100-a-transmit-pin-entry-carries-the-packet-s-d37a9356").docListItem()

        DocLink(title: "NET-101", destination: "doc:tarwin/decisions/net/net-101-referenced-scatter-gather-ethernet-transmission-keeps-the-b7962a12").docListItem()

        DocLink(title: "NET-099", destination: "doc:tarwin/decisions/net/net-099-completion-of-a-referenced-tcp-payload-s-checksum-1a98376e").docListItem()

        DocLink(title: "NET-102", destination: "doc:tarwin/decisions/net/net-102-ipv6-fragmentation-in-tarwin-tarwin-net-ipv6-uses-bdb70b17").docListItem()

        DocLink(title: "NET-103", destination: "doc:tarwin/decisions/net/net-103-ipv6-redirects-in-tarwin-tarwin-net-ipv6-are-786ce9e8").docListItem()

        DocLink(title: "NET-104", destination: "doc:tarwin/decisions/net/net-104-ping-echo-tracking-is-pingtracker-in-owner-supplied-0c2e2787").docListItem()

        DocLink(title: "NET-105", destination: "doc:tarwin/decisions/net/net-105-tcp-receive-reassembly-is-tcpreceiveslab-over-memory-fixed-0e5bf364").docListItem()

        DocLink(title: "NET-106", destination: "doc:tarwin/decisions/net/net-106-one-connection-s-reference-holds-are-tcpreferenceholdslab-696af2ba").docListItem()

        DocLink(title: "NET-107", destination: "doc:tarwin/decisions/net/net-107-a-stream-s-untransmitted-payload-is-tcpoutputslab-one-7dcfae73").docListItem()

        DocLink(title: "NET-117", destination: "doc:tarwin/decisions/net/net-117-the-networker-accept-queue-is-sized-once-at-24d1dab2").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
