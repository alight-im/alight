import DocKit

/// Navigation for the `GP` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "GP decision shard", path: "tarwin/decisions/shards/gp")
enum DecisionShardGP {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("GP decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 84 Tarwin implementation decision pages whose identifier prefix is GP.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "GP-077", destination: "doc:tarwin/decisions/gp/gp-077-the-paravirtual-device-interface-register-file-case-is-34cfc47e").docListItem()

        DocLink(title: "GP-078", destination: "doc:tarwin/decisions/gp/gp-078-the-guest-driver-speaks-to-tessera-tvgpu-through-4f0002c4").docListItem()

        DocLink(title: "GP-079", destination: "doc:tarwin/decisions/gp/gp-079-tessera-tvgpu-transport-memory-ownership-is-evaluated-as-db4fadca").docListItem()

        DocLink(title: "GP-080", destination: "doc:tarwin/decisions/gp/gp-080-the-host-binding-of-a-live-tessera-tvgpu-77bbc1c5").docListItem()

        DocLink(title: "GP-073", destination: "doc:tarwin/decisions/gp/gp-073-kmetal-entitlement-authority-uses-the-seven-exact-4db8abbd").docListItem()

        DocLink(title: "GP-074", destination: "doc:tarwin/decisions/gp/gp-074-the-tessera-tvgpu-guest-visible-device-is-a-484d622a").docListItem()

        DocLink(title: "GP-075", destination: "doc:tarwin/decisions/gp/gp-075-lane-negotiation-and-image-registration-on-the-tessera-d772c413").docListItem()

        DocLink(title: "GP-076", destination: "doc:tarwin/decisions/gp/gp-076-on-the-tessera-tvgpu-control-page-a-reg-c0871eb7").docListItem()

        DocLink(title: "GP-001", destination: "doc:tarwin/decisions/gp/gp-001-fence-wait-queues-use-two-caller-owned-fixed-1e8a5846").docListItem()

        DocLink(title: "GP-002", destination: "doc:tarwin/decisions/gp/gp-002-device-local-gpu-memory-validation-is-bound-to-657dd927").docListItem()

        DocLink(title: "GP-003", destination: "doc:tarwin/decisions/gp/gp-003-the-provisional-mosaicdisplay-presentation-transport-is-a-e1304e50").docListItem()

        DocLink(title: "GP-004", destination: "doc:tarwin/decisions/gp/gp-004-doorbell-designations-are-validated-once-into-a-caller-f6f8d21f").docListItem()

        DocLink(title: "GP-005", destination: "doc:tarwin/decisions/gp/gp-005-a-system-backed-gpu-allocation-may-be-published-6392a273").docListItem()

        DocLink(title: "GP-006", destination: "doc:tarwin/decisions/gp/gp-006-ember-user-mode-queue-validation-is-a-composition-92dc54ae").docListItem()

        DocLink(title: "GP-007", destination: "doc:tarwin/decisions/gp/gp-007-gpu-translation-bookkeeping-validates-composition-and-6ecff5b3").docListItem()

        DocLink(title: "GP-008", destination: "doc:tarwin/decisions/gp/gp-008-a-user-mode-queue-becomes-publishable-only-as-d562183f").docListItem()

        DocLink(title: "GP-009", destination: "doc:tarwin/decisions/gp/gp-009-a-charged-device-local-allocation-binds-exactly-once-a21df1f7").docListItem()

        DocLink(title: "GP-010", destination: "doc:tarwin/decisions/gp/gp-010-trusted-dma-mapping-facts-carry-the-nonzero-kernel-5bb477c7").docListItem()

        DocLink(title: "GP-011", destination: "doc:tarwin/decisions/gp/gp-011-gpu-translations-require-the-backing-byte-selected-by-f7557466").docListItem()

        DocLink(title: "GP-012", destination: "doc:tarwin/decisions/gp/gp-012-mosaicdisplay-has-an-allocation-free-portable-software-0a184ddb").docListItem()

        DocLink(title: "GP-013", destination: "doc:tarwin/decisions/gp/gp-013-ember-operation-class-entitlement-bits-occupy-4b8f565d").docListItem()

        DocLink(title: "GP-014", destination: "doc:tarwin/decisions/gp/gp-014-a-device-local-allocation-binds-to-a-live-b1c15962").docListItem()

        DocLink(title: "GP-015", destination: "doc:tarwin/decisions/gp/gp-015-buffer-and-texture-admission-uses-fixed-direct-index-9e493638").docListItem()

        DocLink(title: "GP-016", destination: "doc:tarwin/decisions/gp/gp-016-mosaicgrant-carries-both-the-client-process-identity-and-15c5c984").docListItem()

        DocLink(title: "GP-017", destination: "doc:tarwin/decisions/gp/gp-017-ember-entitlement-authority-is-queried-against-the-live-ba71fc8e").docListItem()

        DocLink(title: "GP-018", destination: "doc:tarwin/decisions/gp/gp-018-tvgpusoftwaredevicelane-composes-one-authenticated-mosaic-7f75cbe6").docListItem()

        DocLink(title: "GP-019", destination: "doc:tarwin/decisions/gp/gp-019-paravirtual-software-lane-diagnostics-are-fixed-context-6003aba8").docListItem()

        DocLink(title: "GP-020", destination: "doc:tarwin/decisions/gp/gp-020-ember-resource-sharing-uses-separate-fixed-export-and-8097fb23").docListItem()

        DocLink(title: "GP-021", destination: "doc:tarwin/decisions/gp/gp-021-sparse-resources-have-one-caller-owned-record-per-46ca7c5b").docListItem()

        DocLink(title: "GP-022", destination: "doc:tarwin/decisions/gp/gp-022-a-paravirtual-user-queue-ring-object-is-one-e59086b1").docListItem()

        DocLink(title: "GP-023", destination: "doc:tarwin/decisions/gp/gp-023-paravirtual-queue-notification-is-an-explicit-caller-bound-0d5141d0").docListItem()

        DocLink(title: "GP-024", destination: "doc:tarwin/decisions/gp/gp-024-paravirtual-queue-teardown-is-one-allocation-free-2a9f3a92").docListItem()

        DocLink(title: "GP-025", destination: "doc:tarwin/decisions/gp/gp-025-paravirtual-capability-negotiation-is-an-immutable-value-ffaa5af9").docListItem()

        DocLink(title: "GP-026", destination: "doc:tarwin/decisions/gp/gp-026-mosaic-blit-source-resolution-returns-a-trusted-retained-7e71bf71").docListItem()

        DocLink(title: "GP-027", destination: "doc:tarwin/decisions/gp/gp-027-paravirtual-software-lane-revocation-is-also-a-terminal-bddbcab5").docListItem()

        DocLink(title: "GP-028", destination: "doc:tarwin/decisions/gp/gp-028-mosaic-output-ownership-is-a-fixed-compositor-local-ff1c0cd2").docListItem()

        DocLink(title: "GP-029", destination: "doc:tarwin/decisions/gp/gp-029-gpu-timeline-completion-ordering-is-a-fixed-direct-3f4147f8").docListItem()

        DocLink(title: "GP-030", destination: "doc:tarwin/decisions/gp/gp-030-explicit-video-sessions-use-a-fixed-direct-index-2e01ad80").docListItem()

        DocLink(title: "GP-031", destination: "doc:tarwin/decisions/gp/gp-031-portable-w4-paravirtual-presentation-evidence-composes-the-a08ce467").docListItem()

        DocLink(title: "GP-032", destination: "doc:tarwin/decisions/gp/gp-032-a-mediated-gpu-queue-is-a-fixed-driver-c3d2ed70").docListItem()

        DocLink(title: "GP-033", destination: "doc:tarwin/decisions/gp/gp-033-tvgpu-adapter-wide-performance-counters-are-fixed-driver-9ed20efe").docListItem()

        DocLink(title: "GP-034", destination: "doc:tarwin/decisions/gp/gp-034-a-serial-presentation-queue-names-its-exact-operation-0144d89f").docListItem()

        DocLink(title: "GP-035", destination: "doc:tarwin/decisions/gp/gp-035-tvgpu-log-control-represents-subsystem-and-category-as-df27a807").docListItem()

        DocLink(title: "GP-036", destination: "doc:tarwin/decisions/gp/gp-036-tvgpu-device-execution-revalidates-a-presentation-deadline-4be3eddd").docListItem()

        DocLink(title: "GP-037", destination: "doc:tarwin/decisions/gp/gp-037-mosaicdisplay-input-grants-in-the-portable-compositor-are-c50a74e0").docListItem()

        DocLink(title: "GP-038", destination: "doc:tarwin/decisions/gp/gp-038-output-protection-levels-are-nonzero-ordered-family-11107dd1").docListItem()

        DocLink(title: "GP-039", destination: "doc:tarwin/decisions/gp/gp-039-the-kernel-gpu-package-records-program-admission-from-ab51f5fd").docListItem()

        DocLink(title: "GP-040", destination: "doc:tarwin/decisions/gp/gp-040-recovery-indication-is-reset-when-the-driver-reports-9a7b5200").docListItem()

        DocLink(title: "GP-041", destination: "doc:tarwin/decisions/gp/gp-041-the-ember-client-gives-each-presentation-queue-one-8a006ccc").docListItem()

        DocLink(title: "GP-042", destination: "doc:tarwin/decisions/gp/gp-042-the-kernel-gpu-package-admits-performance-counter-access-46b291b5").docListItem()

        DocLink(title: "GP-043", destination: "doc:tarwin/decisions/gp/gp-043-a-shared-virtual-gpu-address-space-admits-a-0a47f575").docListItem()

        DocLink(title: "GP-044", destination: "doc:tarwin/decisions/gp/gp-044-whether-a-platform-can-enforce-a-doorbell-mapping-2500b195").docListItem()

        DocLink(title: "GP-045", destination: "doc:tarwin/decisions/gp/gp-045-a-tessera-tvgpu-queue-pair-has-one-doorbell-2c16e2a1").docListItem()

        DocLink(title: "GP-046", destination: "doc:tarwin/decisions/gp/gp-046-the-on-target-gpu-doorbell-revocation-case-makes-42ee7574").docListItem()

        DocLink(title: "GP-047", destination: "doc:tarwin/decisions/gp/gp-047-fence-wait-and-fence-signal-reach-the-kernel-08dd5e64").docListItem()

        DocLink(title: "GP-048", destination: "doc:tarwin/decisions/gp/gp-048-the-position-of-a-process-gpu-address-space-b22947b1").docListItem()

        DocLink(title: "GP-049", destination: "doc:tarwin/decisions/gp/gp-049-the-native-kernel-s-fence-objects-are-owned-ef29b226").docListItem()

        DocLink(title: "GP-050", destination: "doc:tarwin/decisions/gp/gp-050-the-client-s-process-handle-in-gpufootprint-charge-03729989").docListItem()

        DocLink(title: "GP-051", destination: "doc:tarwin/decisions/gp/gp-051-the-fence-signal-trace-event-section-28-2-43fca95b").docListItem()

        DocLink(title: "GP-052", destination: "doc:tarwin/decisions/gp/gp-052-mmiorange-grantdoorbell-in-the-native-kernel-is-8beb9285").docListItem()

        DocLink(title: "GP-053", destination: "doc:tarwin/decisions/gp/gp-053-fence-waits-reach-a-driver-s-completion-handling-e7bc1556").docListItem()

        DocLink(title: "GP-054", destination: "doc:tarwin/decisions/gp/gp-054-device-local-memory-reaches-the-native-kernel-through-5aea1d23").docListItem()

        DocLink(title: "GP-055", destination: "doc:tarwin/decisions/gp/gp-055-the-word-of-a-fence-s-timeline-value-0caec257").docListItem()

        DocLink(title: "GP-056", destination: "doc:tarwin/decisions/gp/gp-056-a-shared-virtual-gpu-address-space-is-made-d7778b4c").docListItem()

        DocLink(title: "GP-057", destination: "doc:tarwin/decisions/gp/gp-057-gpu-doorbell-revocation-also-runs-on-the-rv64-3f0b2ef2").docListItem()

        DocLink(title: "GP-058", destination: "doc:tarwin/decisions/gp/gp-058-gpu-doorbell-revocation-also-runs-on-the-x64-f5a47af1").docListItem()

        DocLink(title: "GP-059", destination: "doc:tarwin/decisions/gp/gp-059-sections-13-13-and-22-1-rule-2-daed53ac").docListItem()

        DocLink(title: "GP-060", destination: "doc:tarwin/decisions/gp/gp-060-section-22-has-a-driver-describe-device-local-bb6800fa").docListItem()

        DocLink(title: "GP-061", destination: "doc:tarwin/decisions/gp/gp-061-ember-md-section-11-says-cpu-visible-shared-44d99111").docListItem()

        DocLink(title: "GP-062", destination: "doc:tarwin/decisions/gp/gp-062-by-the-user-s-direction-of-2026-12-eee734f0").docListItem()

        DocLink(title: "GP-064", destination: "doc:tarwin/decisions/gp/gp-064-section-13-9-has-the-kernel-randomize-the-84249d3d").docListItem()

        DocLink(title: "GP-065", destination: "doc:tarwin/decisions/gp/gp-065-section-22-1-rule-3-says-a-kmetal-415267f6").docListItem()

        DocLink(title: "GP-066", destination: "doc:tarwin/decisions/gp/gp-066-ember-md-section-9-says-buffers-are-linear-110238e2").docListItem()

        DocLink(title: "GP-067", destination: "doc:tarwin/decisions/gp/gp-067-the-doorbell-page-queue-pump-and-completion-interrupt-ab19e276").docListItem()

        DocLink(title: "GP-068", destination: "doc:tarwin/decisions/gp/gp-068-tvgpudoorbellstore-drivers-tvgpu-sources-tvgpuguest-2de0a3eb").docListItem()

        DocLink(title: "GP-069", destination: "doc:tarwin/decisions/gp/gp-069-the-gpu-conformance-case-and-host-suite-relations-9388a487").docListItem()

        DocLink(title: "GP-081", destination: "doc:tarwin/decisions/gp/gp-081-surface-retirement-and-re-registration-rebind-the-existing-9cec05dc").docListItem()

        DocLink(title: "GP-070", destination: "doc:tarwin/decisions/gp/gp-070-profile-1-tessera-tvgpu-power-loss-is-terminal-2c143fc3").docListItem()

        DocLink(title: "GP-071", destination: "doc:tarwin/decisions/gp/gp-071-kmetaltexturetable-carries-the-exact-texture-facts-of-5fa06b03").docListItem()

        DocLink(title: "GP-072", destination: "doc:tarwin/decisions/gp/gp-072-a-presentation-backend-publishes-its-exact-copy-source-d8a5e94d").docListItem()

        DocLink(title: "GP-082", destination: "doc:tarwin/decisions/gp/gp-082-a-tessera-tvgpu-lane-whose-first-ringed-command-54a2c962").docListItem()

        DocLink(title: "GP-084", destination: "doc:tarwin/decisions/gp/gp-084-the-serialized-whole-device-service-of-one-machine-e09284d4").docListItem()

        DocLink(title: "GP-085", destination: "doc:tarwin/decisions/gp/gp-085-kmetal-gpu-memory-composition-validates-the-memory-manager-e17c6f7d").docListItem()

        DocLink(title: "GP-086", destination: "doc:tarwin/decisions/gp/gp-086-kmetal-performance-counter-authority-reaches-cbfe3417").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
