import DocKit

/// Navigation for the `OB` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "OB decision shard", path: "tarwin/decisions/shards/ob")
enum DecisionShardOB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("OB decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 128 Tarwin implementation decision pages whose identifier prefix is OB.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "OB-131", destination: "doc:tarwin/decisions/ob/ob-131-a-debugger-memory-mutation-already-proved-impossible-by-4f9efda2").docListItem()

        DocLink(title: "OB-130", destination: "doc:tarwin/decisions/ob/ob-130-a-breakpoint-or-watchpoint-stop-cause-belongs-only-ece3eb3a").docListItem()

        DocLink(title: "OB-128", destination: "doc:tarwin/decisions/ob/ob-128-tarwin-dump-inspect-is-the-host-inspection-of-263977ed").docListItem()

        DocLink(title: "OB-127", destination: "doc:tarwin/decisions/ob/ob-127-counter-evidence-on-x64-is-a-bare-metal-c56ab7d5").docListItem()

        DocLink(title: "OB-126", destination: "doc:tarwin/decisions/ob/ob-126-counter-evidence-on-rv64-is-a-bare-metal-cb0506c1").docListItem()

        DocLink(title: "OB-125", destination: "doc:tarwin/decisions/ob/ob-125-the-remote-stub-answers-qxfer-memory-map-read-3e0618ee").docListItem()

        DocLink(title: "OB-119", destination: "doc:tarwin/decisions/ob/ob-119-the-remote-stub-reports-vcontsupported-and-implements-the-e2901b5c").docListItem()

        DocLink(title: "OB-118", destination: "doc:tarwin/decisions/ob/ob-118-exact-panic-evidence-validation-requires-the-newest-a5731805").docListItem()

        DocLink(title: "OB-117", destination: "doc:tarwin/decisions/ob/ob-117-perfettotraceevidence-is-the-trace-service-s-one-live-4d39239c").docListItem()

        DocLink(title: "OB-116", destination: "doc:tarwin/decisions/ob/ob-116-a-counter-track-descriptor-is-retired-by-output-93c4f6b5").docListItem()

        DocLink(title: "OB-115", destination: "doc:tarwin/decisions/ob/ob-115-perfettousertracering-is-the-export-composition-boundary-cf3c36a9").docListItem()

        DocLink(title: "OB-114", destination: "doc:tarwin/decisions/ob/ob-114-perfettokernelevidence-is-the-trace-service-s-one-63ead71b").docListItem()

        DocLink(title: "OB-113", destination: "doc:tarwin/decisions/ob/ob-113-the-debugger-s-stop-is-two-phased-as-dd6afdb2").docListItem()

        DocLink(title: "OB-112", destination: "doc:tarwin/decisions/ob/ob-112-validatepanicrecordevidence-is-the-panic-format-owner-s-85bfa537").docListItem()

        DocLink(title: "OB-111", destination: "doc:tarwin/decisions/ob/ob-111-fixed-format-panic-record-validation-produces-one-1a25eba7").docListItem()

        DocLink(title: "OB-089", destination: "doc:tarwin/decisions/ob/ob-089-boot-diagnostics-are-constructed-where-the-boot-package-5683ac59").docListItem()

        DocLink(title: "OB-001", destination: "doc:tarwin/decisions/ob/ob-001-publish-a-panic-record-with-version-bounded-length-729d0fac").docListItem()

        DocLink(title: "OB-002", destination: "doc:tarwin/decisions/ob/ob-002-build-debug-transport-inspection-separately-with-neither-70888bf1").docListItem()

        DocLink(title: "OB-003", destination: "doc:tarwin/decisions/ob/ob-003-crash-reports-use-a-commit-last-256-kib-ccf61767").docListItem()

        DocLink(title: "OB-004", destination: "doc:tarwin/decisions/ob/ob-004-user-trace-ring-records-are-fixed-at-256-1fff2b34").docListItem()

        DocLink(title: "OB-005", destination: "doc:tarwin/decisions/ob/ob-005-kernel-memory-dumps-contain-at-most-4-096-0a7560d7").docListItem()

        DocLink(title: "OB-006", destination: "doc:tarwin/decisions/ob/ob-006-the-debug-image-rsp-stub-supports-stop-reason-cf9983b6").docListItem()

        DocLink(title: "OB-007", destination: "doc:tarwin/decisions/ob/ob-007-performance-samples-use-a-bounded-2-072-byte-5ef5175c").docListItem()

        DocLink(title: "OB-008", destination: "doc:tarwin/decisions/ob/ob-008-each-kernel-trace-ring-has-one-composition-bound-eb6ac4ef").docListItem()

        DocLink(title: "OB-009", destination: "doc:tarwin/decisions/ob/ob-009-shared-kernel-observability-rings-carry-canonical-bytes-f52593de").docListItem()

        DocLink(title: "OB-010", destination: "doc:tarwin/decisions/ob/ob-010-a-performancesession-object-is-noncopyable-and-permanently-819aaf3b").docListItem()

        DocLink(title: "OB-011", destination: "doc:tarwin/decisions/ob/ob-011-a-user-trace-producer-writes-all-256-bytes-face68dd").docListItem()

        DocLink(title: "OB-012", destination: "doc:tarwin/decisions/ob/ob-012-a-user-trace-producer-stores-the-composition-s-73a1e361").docListItem()

        DocLink(title: "OB-013", destination: "doc:tarwin/decisions/ob/ob-013-sampling-backend-selection-is-centralized-in-0b841940").docListItem()

        DocLink(title: "OB-014", destination: "doc:tarwin/decisions/ob/ob-014-a-panic-record-s-first-payload-is-a-5a42c6bc").docListItem()

        DocLink(title: "OB-015", destination: "doc:tarwin/decisions/ob/ob-015-crash-report-validation-requires-the-capture-order-exactly-46cb4457").docListItem()

        DocLink(title: "OB-016", destination: "doc:tarwin/decisions/ob/ob-016-the-kernel-log-ring-has-a-service-owned-ec68e935").docListItem()

        DocLink(title: "OB-017", destination: "doc:tarwin/decisions/ob/ob-017-panic-record-validation-requires-the-canonical-evidence-42b6a89a").docListItem()

        DocLink(title: "OB-018", destination: "doc:tarwin/decisions/ob/ob-018-ring-producer-and-drain-owner-objects-are-noncopyable-b1e4d4ce").docListItem()

        DocLink(title: "OB-019", destination: "doc:tarwin/decisions/ob/ob-019-the-debug-stub-advertises-qxfer-features-read-only-ee9b4a49").docListItem()

        DocLink(title: "OB-020", destination: "doc:tarwin/decisions/ob/ob-020-the-debugger-transport-is-one-noncopyable-byte-pump-1b92245b").docListItem()

        DocLink(title: "OB-021", destination: "doc:tarwin/decisions/ob/ob-021-performance-sample-records-are-variable-length-canonical-73315727").docListItem()

        DocLink(title: "OB-022", destination: "doc:tarwin/decisions/ob/ob-022-boot-time-panic-collection-is-a-commit-last-019cb79b").docListItem()

        DocLink(title: "OB-023", destination: "doc:tarwin/decisions/ob/ob-023-kernel-log-lists-are-compiled-into-a-fixed-f90dd9ac").docListItem()

        DocLink(title: "OB-024", destination: "doc:tarwin/decisions/ob/ob-024-performance-session-creation-is-split-at-the-public-45c006c5").docListItem()

        DocLink(title: "OB-025", destination: "doc:tarwin/decisions/ob/ob-025-a-qxfer-target-xml-chunk-is-copied-into-527810c6").docListItem()

        DocLink(title: "OB-026", destination: "doc:tarwin/decisions/ob/ob-026-ring-producer-construction-validates-the-section-32-714143c9").docListItem()

        DocLink(title: "OB-027", destination: "doc:tarwin/decisions/ob/ob-027-a-kernel-debugger-session-has-explicit-disconnected-10cc9272").docListItem()

        DocLink(title: "OB-028", destination: "doc:tarwin/decisions/ob/ob-028-the-panic-record-s-two-fixed-header-bytes-f9435327").docListItem()

        DocLink(title: "OB-029", destination: "doc:tarwin/decisions/ob/ob-029-a-gdb-m-memory-read-reply-copies-the-7b50f7ec").docListItem()

        DocLink(title: "OB-030", destination: "doc:tarwin/decisions/ob/ob-030-crash-record-container-version-2-stores-the-libtessera-f851fef0").docListItem()

        DocLink(title: "OB-031", destination: "doc:tarwin/decisions/ob/ob-031-performancesession-destruction-is-unconditional-kernel-2f4b4398").docListItem()

        DocLink(title: "OB-032", destination: "doc:tarwin/decisions/ob/ob-032-each-kernel-trace-class-has-one-payload-definition-7abb7ce5").docListItem()

        DocLink(title: "OB-033", destination: "doc:tarwin/decisions/ob/ob-033-kernel-tracing-is-gated-per-event-class-by-dc611711").docListItem()

        DocLink(title: "OB-034", destination: "doc:tarwin/decisions/ob/ob-034-the-perfetto-exporter-names-a-kernel-event-by-7545e6cb").docListItem()

        DocLink(title: "OB-035", destination: "doc:tarwin/decisions/ob/ob-035-a-run-time-diagnostic-is-a-tarwindiagnosticreport-the-dce51b97").docListItem()

        DocLink(title: "OB-036", destination: "doc:tarwin/decisions/ob/ob-036-tarwin-d0002-carries-its-cause-in-the-detail-cd101e46").docListItem()

        DocLink(title: "OB-037", destination: "doc:tarwin/decisions/ob/ob-037-a-per-cpu-kernel-trace-ring-shared-with-18d54385").docListItem()

        DocLink(title: "OB-038", destination: "doc:tarwin/decisions/ob/ob-038-every-kernel-emit-site-writes-through-kerneltracerings-8bf520ca").docListItem()

        DocLink(title: "OB-039", destination: "doc:tarwin/decisions/ob/ob-039-the-kernel-s-observation-points-are-one-type-18761d1c").docListItem()

        DocLink(title: "OB-040", destination: "doc:tarwin/decisions/ob/ob-040-kernelblockoperation-names-every-block-layer-operation-98cf8fc1").docListItem()

        DocLink(title: "OB-041", destination: "doc:tarwin/decisions/ob/ob-041-a-system-power-state-change-is-traced-with-e8da442c").docListItem()

        DocLink(title: "OB-042", destination: "doc:tarwin/decisions/ob/ob-042-the-system-call-trace-record-s-call-number-2f53b8af").docListItem()

        DocLink(title: "OB-043", destination: "doc:tarwin/decisions/ob/ob-043-kernelobserverplatform-enterprobe-receives-the-hit-s-387d8e22").docListItem()

        DocLink(title: "OB-044", destination: "doc:tarwin/decisions/ob/ob-044-the-kernel-log-ring-shared-with-the-logger-e804844e").docListItem()

        DocLink(title: "OB-045", destination: "doc:tarwin/decisions/ob/ob-045-every-kernel-path-logs-through-one-kernellog-naming-01622d08").docListItem()

        DocLink(title: "OB-046", destination: "doc:tarwin/decisions/ob/ob-046-tarwinobservesites-turns-the-diagnostics-other-packages-a0ebaca4").docListItem()

        DocLink(title: "OB-047", destination: "doc:tarwin/decisions/ob/ob-047-the-panic-record-s-two-tails-are-read-6c099a47").docListItem()

        DocLink(title: "OB-048", destination: "doc:tarwin/decisions/ob/ob-048-the-firmware-s-persistent-error-store-of-section-27c0401d").docListItem()

        DocLink(title: "OB-049", destination: "doc:tarwin/decisions/ob/ob-049-tarwinobservesites-reports-the-security-memory-and-c99a7301").docListItem()

        DocLink(title: "OB-050", destination: "doc:tarwin/decisions/ob/ob-050-the-counters-a-performancesession-reads-are-driven-by-0156fbc3").docListItem()

        DocLink(title: "OB-051", destination: "doc:tarwin/decisions/ob/ob-051-started-sessions-live-in-one-machine-wide-table-d29719fc").docListItem()

        DocLink(title: "OB-052", destination: "doc:tarwin/decisions/ob/ob-052-a-counter-narrower-than-64-bits-starts-2-7b841cf7").docListItem()

        DocLink(title: "OB-053", destination: "doc:tarwin/decisions/ob/ob-053-tarwincountercalls-binds-the-performancesession-start-read-babe8b07").docListItem()

        DocLink(title: "OB-054", destination: "doc:tarwin/decisions/ob/ob-054-a-statistical-profiling-extension-samples-beside-the-4d0bd092").docListItem()

        DocLink(title: "OB-055", destination: "doc:tarwin/decisions/ob/ob-055-arm-spe-armpmu-useprofiling-page-is-used-when-08cd3b35").docListItem()

        DocLink(title: "OB-056", destination: "doc:tarwin/decisions/ob/ob-056-a-sample-the-extension-took-and-the-unit-ca85406e").docListItem()

        DocLink(title: "OB-057", destination: "doc:tarwin/decisions/ob/ob-057-intel-pebs-x64pmu-useprofiling-area-is-used-when-1ed3c4b1").docListItem()

        DocLink(title: "OB-058", destination: "doc:tarwin/decisions/ob/ob-058-amd-ibs-operation-sampling-useprofiling-area-nil-is-223749ff").docListItem()

        DocLink(title: "OB-059", destination: "doc:tarwin/decisions/ob/ob-059-a-sample-record-s-frame-chain-may-start-4563f0af").docListItem()

        DocLink(title: "OB-060", destination: "doc:tarwin/decisions/ob/ob-060-the-page-fault-interrupt-fence-signal-and-security-def1cc33").docListItem()

        DocLink(title: "OB-061", destination: "doc:tarwin/decisions/ob/ob-061-network-i-o-reaches-the-trace-rings-through-ecbba5f1").docListItem()

        DocLink(title: "OB-062", destination: "doc:tarwin/decisions/ob/ob-062-tarwincountershosted-counters-hosted-composes-the-counters-40b5dc05").docListItem()

        DocLink(title: "OB-063", destination: "doc:tarwin/decisions/ob/ob-063-the-kernel-dump-is-block-oriented-format-version-f642f08e").docListItem()

        DocLink(title: "OB-064", destination: "doc:tarwin/decisions/ob/ob-064-the-polled-writer-drives-the-boot-device-through-4f2be41e").docListItem()

        DocLink(title: "OB-065", destination: "doc:tarwin/decisions/ob/ob-065-pollednvme-disables-and-re-enables-the-controller-so-0bb470b8").docListItem()

        DocLink(title: "OB-066", destination: "doc:tarwin/decisions/ob/ob-066-polledvirtioblock-drives-version-1-virtio-block-devices-ea50636c").docListItem()

        DocLink(title: "OB-067", destination: "doc:tarwin/decisions/ob/ob-067-polledufs-is-the-polled-dump-writer-for-a-9085bee9").docListItem()

        DocLink(title: "OB-068", destination: "doc:tarwin/decisions/ob/ob-068-polledufs-reads-a-command-s-outcome-from-the-129125fe").docListItem()

        DocLink(title: "OB-069", destination: "doc:tarwin/decisions/ob/ob-069-the-debugger-stub-shows-the-machine-s-processors-db71e179").docListItem()

        DocLink(title: "OB-070", destination: "doc:tarwin/decisions/ob/ob-070-stops-all-cpus-while-connected-is-debugstopboard-debug-29fcbb3a").docListItem()

        DocLink(title: "OB-071", destination: "doc:tarwin/decisions/ob/ob-071-the-stub-s-serial-transport-is-polledserial16550-a-3ca6103e").docListItem()

        DocLink(title: "OB-072", destination: "doc:tarwin/decisions/ob/ob-072-the-stub-is-run-on-a-target-by-d758a579").docListItem()

        DocLink(title: "OB-073", destination: "doc:tarwin/decisions/ob/ob-073-a-log-or-trace-ring-is-attended-or-37c34627").docListItem()

        DocLink(title: "OB-074", destination: "doc:tarwin/decisions/ob/ob-074-the-kernel-image-composition-tessera-build-tarwin-kernel-2323eb8e").docListItem()

        DocLink(title: "OB-075", destination: "doc:tarwin/decisions/ob/ob-075-performancesession-objects-and-their-four-calls-over-the-c42be7b7").docListItem()

        DocLink(title: "OB-076", destination: "doc:tarwin/decisions/ob/ob-076-the-calls-answer-libtessera-errors-in-the-kernel-ef833ab4").docListItem()

        DocLink(title: "OB-077", destination: "doc:tarwin/decisions/ob/ob-077-sessions-come-from-a-fixed-pool-of-pinned-a0055317").docListItem()

        DocLink(title: "OB-078", destination: "doc:tarwin/decisions/ob/ob-078-the-debugger-s-breakpoints-are-software-breakpoints-only-afcb928c").docListItem()

        DocLink(title: "OB-079", destination: "doc:tarwin/decisions/ob/ob-079-while-a-breakpoint-is-set-the-debugger-s-75e0b1b5").docListItem()

        DocLink(title: "OB-080", destination: "doc:tarwin/decisions/ob/ob-080-s-steps-one-processor-while-every-other-stays-a3ae6741").docListItem()

        DocLink(title: "OB-081", destination: "doc:tarwin/decisions/ob/ob-081-the-step-is-the-architecture-s-own-where-b3ff3872").docListItem()

        DocLink(title: "OB-082", destination: "doc:tarwin/decisions/ob/ob-082-the-interrupt-byte-0x03-outside-a-packet-while-4f5ef291").docListItem()

        DocLink(title: "OB-083", destination: "doc:tarwin/decisions/ob/ob-083-breakpoints-steps-and-the-interrupt-byte-are-run-8acc0557").docListItem()

        DocLink(title: "OB-084", destination: "doc:tarwin/decisions/ob/ob-084-debugstopboard-resumeall-also-returns-true-when-another-485d28f1").docListItem()

        DocLink(title: "OB-085", destination: "doc:tarwin/decisions/ob/ob-085-on-aarch64-the-composition-steps-at-the-exception-129623a4").docListItem()

        DocLink(title: "OB-086", destination: "doc:tarwin/decisions/ob/ob-086-debugstep-is-public-finishstep-with-it-takes-the-0d1f0ee4").docListItem()

        DocLink(title: "OB-087", destination: "doc:tarwin/decisions/ob/ob-087-the-kernel-image-s-scheduler-emits-the-wake-250cfd72").docListItem()

        DocLink(title: "OB-088", destination: "doc:tarwin/decisions/ob/ob-088-the-trace-service-owns-the-writing-end-of-4ad31c00").docListItem()

        DocLink(title: "OB-090", destination: "doc:tarwin/decisions/ob/ob-090-kernel-log-lists-have-a-canonical-train-private-d7cb3b23").docListItem()

        DocLink(title: "OB-091", destination: "doc:tarwin/decisions/ob/ob-091-a-per-thread-user-trace-ring-has-a-baf4d88e").docListItem()

        DocLink(title: "OB-094", destination: "doc:tarwin/decisions/ob/ob-094-hostedcounters-exposes-the-probe-instruction-meter-as-per-fdcf2ac0").docListItem()

        DocLink(title: "OB-095", destination: "doc:tarwin/decisions/ob/ob-095-tarwinobservehosted-is-the-hosted-machine-observation-800d96b8").docListItem()

        DocLink(title: "OB-096", destination: "doc:tarwin/decisions/ob/ob-096-hostedcounters-carries-the-two-counter-hooks-of-6b820a22").docListItem()

        DocLink(title: "OB-097", destination: "doc:tarwin/decisions/ob/ob-097-hostedobservation-is-the-hosted-machine-s-fixed-boot-6565f243").docListItem()

        DocLink(title: "OB-098", destination: "doc:tarwin/decisions/ob/ob-098-hostedkernellog-is-the-hosted-machine-s-fixed-boot-c406d675").docListItem()

        DocLink(title: "OB-099", destination: "doc:tarwin/decisions/ob/ob-099-usertracethreadring-is-the-producing-composition-boundary-4ac4436b").docListItem()

        DocLink(title: "OB-100", destination: "doc:tarwin/decisions/ob/ob-100-usertraceservicering-is-the-trace-service-s-consuming-6e0cf2f7").docListItem()

        DocLink(title: "OB-092", destination: "doc:tarwin/decisions/ob/ob-092-perfetto-track-uuids-for-one-exported-trace-come-026cdf5e").docListItem()

        DocLink(title: "OB-093", destination: "doc:tarwin/decisions/ob/ob-093-the-probe-instruction-meter-of-section-27-2-3336b46b").docListItem()

        DocLink(title: "OB-101", destination: "doc:tarwin/decisions/ob/ob-101-the-debug-stub-s-polled-network-endpoint-uses-cbfb456d").docListItem()

        DocLink(title: "OB-102", destination: "doc:tarwin/decisions/ob/ob-102-the-debug-network-transport-is-one-fixed-port-fad27760").docListItem()

        DocLink(title: "OB-103", destination: "doc:tarwin/decisions/ob/ob-103-the-network-debugger-s-composition-boundary-is-a-3ba25fda").docListItem()

        DocLink(title: "OB-104", destination: "doc:tarwin/decisions/ob/ob-104-receivedebugnetworktransportframe-returns-whether-a-421ea0fa").docListItem()

        DocLink(title: "OB-105", destination: "doc:tarwin/decisions/ob/ob-105-the-serial-debugger-composition-is-a-set-of-de42c65c").docListItem()

        DocLink(title: "OB-106", destination: "doc:tarwin/decisions/ob/ob-106-kerneltraceservicering-and-kernellogservicering-are-the-2f79d792").docListItem()

        DocLink(title: "OB-107", destination: "doc:tarwin/decisions/ob/ob-107-the-debug-network-device-boundary-is-pollednetworkdevice-7609df43").docListItem()

        DocLink(title: "OB-108", destination: "doc:tarwin/decisions/ob/ob-108-polldebugnetworkdevicetransport-is-the-bounded-composition-001b3ef3").docListItem()

        DocLink(title: "OB-109", destination: "doc:tarwin/decisions/ob/ob-109-perfettokerneltracering-and-perfettokernellogring-are-the-e89e1465").docListItem()

        DocLink(title: "OB-110", destination: "doc:tarwin/decisions/ob/ob-110-panic-record-validation-proves-each-register-payload-s-28167cf5").docListItem()

        DocLink(title: "OB-122", destination: "doc:tarwin/decisions/ob/ob-122-the-remote-stub-answers-the-protocol-s-binary-03383a08").docListItem()

        DocLink(title: "OB-123", destination: "doc:tarwin/decisions/ob/ob-123-no-acknowledgement-mode-is-a-transport-fact-not-075b84e7").docListItem()

        DocLink(title: "OB-124", destination: "doc:tarwin/decisions/ob/ob-124-a-stop-reply-carries-the-target-s-expedited-7e870bf4").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
