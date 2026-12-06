import DocKit

/// Navigation for the `AX` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "AX decision shard", path: "tarwin/decisions/shards/ax")
enum DecisionShardAX {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("AX decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 73 Tarwin implementation decision pages whose identifier prefix is AX.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "AX-073", destination: "doc:tarwin/decisions/ax/ax-073-x64-protection-keys-for-user-are-optional-user-c1b7be60").docListItem()

        DocLink(title: "AX-068", destination: "doc:tarwin/decisions/ax/ax-068-the-x64-package-has-the-platform-entropy-fill-c67e303f").docListItem()

        DocLink(title: "AX-001", destination: "doc:tarwin/decisions/ax/ax-001-x64-kernel-and-user-segment-selectors-are-fixed-f6596d22").docListItem()

        DocLink(title: "AX-002", destination: "doc:tarwin/decisions/ax/ax-002-the-x64-machine-context-reserves-a-1-024-112223b9").docListItem()

        DocLink(title: "AX-003", destination: "doc:tarwin/decisions/ax/ax-003-an-x64-thread-s-initial-supervisor-shadow-stack-28b03e02").docListItem()

        DocLink(title: "AX-004", destination: "doc:tarwin/decisions/ax/ax-004-x64-fixed-physical-edge-ipis-write-vector-fixed-5155f73e").docListItem()

        DocLink(title: "AX-005", destination: "doc:tarwin/decisions/ax/ax-005-device-ioapic-routing-is-represented-in-interrupt-aa1b8b51").docListItem()

        DocLink(title: "AX-006", destination: "doc:tarwin/decisions/ax/ax-006-x64-secondary-start-support-represents-both-startup-327f9bef").docListItem()

        DocLink(title: "AX-007", destination: "doc:tarwin/decisions/ax/ax-007-x64-first-user-entry-installs-the-thread-control-d4b6df77").docListItem()

        DocLink(title: "AX-008", destination: "doc:tarwin/decisions/ax/ax-008-x64-transparent-large-pages-are-inserted-only-as-7190123a").docListItem()

        DocLink(title: "AX-009", destination: "doc:tarwin/decisions/ax/ax-009-x64-root-activation-encodes-cr3-directly-from-the-ef9807b0").docListItem()

        DocLink(title: "AX-010", destination: "doc:tarwin/decisions/ax/ax-010-x64-invlpgb-serializes-its-three-architectural-register-0ccde7f4").docListItem()

        DocLink(title: "AX-011", destination: "doc:tarwin/decisions/ax/ax-011-x64-virtualization-admission-decomposes-5-1-into-vmx-2dfe43c2").docListItem()

        DocLink(title: "AX-012", destination: "doc:tarwin/decisions/ax/ax-012-x64-and-vt-d-page-table-builders-preflight-83d827c7").docListItem()

        DocLink(title: "AX-013", destination: "doc:tarwin/decisions/ax/ax-013-x64-common-exception-interrupt-entry-executes-cld-before-2e2e5629").docListItem()

        DocLink(title: "AX-014", destination: "doc:tarwin/decisions/ax/ax-014-x64-kernel-mappings-are-built-as-a-frozen-114e9cc9").docListItem()

        DocLink(title: "AX-015", destination: "doc:tarwin/decisions/ax/ax-015-x64-machine-context-dispatch-resumes-through-the-4a3e9c2f").docListItem()

        DocLink(title: "AX-016", destination: "doc:tarwin/decisions/ax/ax-016-x64-bounded-user-word-copies-validate-an-aligned-4a54956d").docListItem()

        DocLink(title: "AX-017", destination: "doc:tarwin/decisions/ax/ax-017-x64-page-fault-decoding-preserves-the-complete-raw-bc98c6d9").docListItem()

        DocLink(title: "AX-018", destination: "doc:tarwin/decisions/ax/ax-018-x64-control-protection-decoding-treats-error-code-bits-304382bb").docListItem()

        DocLink(title: "AX-019", destination: "doc:tarwin/decisions/ax/ax-019-the-x64-deadline-timer-privileged-boundary-is-five-0218328e").docListItem()

        DocLink(title: "AX-020", destination: "doc:tarwin/decisions/ax/ax-020-x64-gate-syscall-entry-and-tss-stack-validation-66cc8e42").docListItem()

        DocLink(title: "AX-021", destination: "doc:tarwin/decisions/ax/ax-021-an-x64-user-root-cannot-be-finished-until-47b35262").docListItem()

        DocLink(title: "AX-022", destination: "doc:tarwin/decisions/ax/ax-022-x64-memory-error-disposition-consumes-the-architectural-04fc92e8").docListItem()

        DocLink(title: "AX-023", destination: "doc:tarwin/decisions/ax/ax-023-the-x64-secondary-cpu-trampoline-is-one-relocation-3e592e0d").docListItem()

        DocLink(title: "AX-024", destination: "doc:tarwin/decisions/ax/ax-024-an-x64-supervisor-shadow-stack-page-is-published-ef439086").docListItem()

        DocLink(title: "AX-025", destination: "doc:tarwin/decisions/ax/ax-025-the-x64-kernelfloatingpoint-bracket-s-register-copies-use-002b3e16").docListItem()

        DocLink(title: "AX-026", destination: "doc:tarwin/decisions/ax/ax-026-an-x64-switch-between-threads-whose-processes-do-b4cb0c58").docListItem()

        DocLink(title: "AX-027", destination: "doc:tarwin/decisions/ax/ax-027-an-x64-per-cpu-control-block-is-initialized-c2e54691").docListItem()

        DocLink(title: "AX-028", destination: "doc:tarwin/decisions/ax/ax-028-x64-bulk-user-copies-keep-ac-set-around-49fe1e5f").docListItem()

        DocLink(title: "AX-029", destination: "doc:tarwin/decisions/ax/ax-029-x64-exception-dispatch-treats-the-synthetic-syscall-frame-b65ff0ed").docListItem()

        DocLink(title: "AX-030", destination: "doc:tarwin/decisions/ax/ax-030-the-x64-feature-snapshot-keeps-the-existing-36-783ceb7b").docListItem()

        DocLink(title: "AX-031", destination: "doc:tarwin/decisions/ax/ax-031-lazy-x64-amx-state-uses-a-separate-pinned-b79ac026").docListItem()

        DocLink(title: "AX-032", destination: "doc:tarwin/decisions/ax/ax-032-an-x64-pre-activation-kernel-thread-stack-topology-55271c76").docListItem()

        DocLink(title: "AX-033", destination: "doc:tarwin/decisions/ax/ax-033-on-machines-exposing-avx-512-or-avx10-zmm-2b1910de").docListItem()

        DocLink(title: "AX-034", destination: "doc:tarwin/decisions/ax/ax-034-x64-processor-identity-is-decoded-in-the-architecture-8896fed3").docListItem()

        DocLink(title: "AX-035", destination: "doc:tarwin/decisions/ax/ax-035-x64-protection-keys-for-supervisor-are-optional-gated-f88bbc7e").docListItem()

        DocLink(title: "AX-036", destination: "doc:tarwin/decisions/ax/ax-036-x64-machine-wide-cpu-admission-is-a-fixed-d674a36d").docListItem()

        DocLink(title: "AX-037", destination: "doc:tarwin/decisions/ax/ax-037-x64-entropy-primitives-expose-rdseed-and-rdrand-as-b720ec3a").docListItem()

        DocLink(title: "AX-038", destination: "doc:tarwin/decisions/ax/ax-038-x64-mmio-primitives-operate-only-on-naturally-aligned-c10a4716").docListItem()

        DocLink(title: "AX-039", destination: "doc:tarwin/decisions/ax/ax-039-an-x64-per-cpu-exception-interrupt-stack-allocation-a963b0cc").docListItem()

        DocLink(title: "AX-040", destination: "doc:tarwin/decisions/ax/ax-040-the-x64-tarwin-k0002-stack-depth-check-is-5ee24c36").docListItem()

        DocLink(title: "AX-041", destination: "doc:tarwin/decisions/ax/ax-041-the-x64-user-to-kernel-mitigations-are-one-65df6a70").docListItem()

        DocLink(title: "AX-042", destination: "doc:tarwin/decisions/ax/ax-042-tarwin-x64-kernel-entry-turns-on-the-boot-30ebe10d").docListItem()

        DocLink(title: "AX-043", destination: "doc:tarwin/decisions/ax/ax-043-the-x64-kernel-ipis-x64kernelipi-are-x2apic-interrupt-e4fa1744").docListItem()

        DocLink(title: "AX-044", destination: "doc:tarwin/decisions/ax/ax-044-the-memory-routines-that-compiled-swift-and-the-aa82ee23").docListItem()

        DocLink(title: "AX-045", destination: "doc:tarwin/decisions/ax/ax-045-the-x64-guest-entry-and-exit-are-two-bac5d39f").docListItem()

        DocLink(title: "AX-046", destination: "doc:tarwin/decisions/ax/ax-046-tarwin-arch-x64-is-held-to-the-section-a0281a49").docListItem()

        DocLink(title: "AX-047", destination: "doc:tarwin/decisions/ax/ax-047-the-x64-boot-cpu-moves-onto-the-kernel-f984dd9f").docListItem()

        DocLink(title: "AX-048", destination: "doc:tarwin/decisions/ax/ax-048-edits-to-live-x64-tables-follow-x64liveedit-a-b7efce45").docListItem()

        DocLink(title: "AX-049", destination: "doc:tarwin/decisions/ax/ax-049-x64-exceptions-run-on-the-per-cpu-exception-24268a14").docListItem()

        DocLink(title: "AX-050", destination: "doc:tarwin/decisions/ax/ax-050-the-x64-kernel-ipis-x64kernelipi-x64sendkernelipi-c864088c").docListItem()

        DocLink(title: "AX-051", destination: "doc:tarwin/decisions/ax/ax-051-x64-pcids-are-assigned-by-kcore-contextidgenerations-kc-a4c52678").docListItem()

        DocLink(title: "AX-052", destination: "doc:tarwin/decisions/ax/ax-052-the-x64-and-rv64-kernel-builds-fail-on-ec9d258b").docListItem()

        DocLink(title: "AX-053", destination: "doc:tarwin/decisions/ax/ax-053-x64-enters-idle-states-sections-12-7-and-a99bbf01").docListItem()

        DocLink(title: "AX-054", destination: "doc:tarwin/decisions/ax/ax-054-x64memoryfault-vector-errorcode-faultaddress-768d13bd").docListItem()

        DocLink(title: "AX-055", destination: "doc:tarwin/decisions/ax/ax-055-x64-carries-a-translation-invalidation-to-the-other-0e6584ff").docListItem()

        DocLink(title: "AX-056", destination: "doc:tarwin/decisions/ax/ax-056-x64-idles-without-a-wake-word-in-two-1862c2c4").docListItem()

        DocLink(title: "AX-057", destination: "doc:tarwin/decisions/ax/ax-057-the-words-the-x64-entry-assembly-reads-through-5806ae72").docListItem()

        DocLink(title: "AX-058", destination: "doc:tarwin/decisions/ax/ax-058-the-kernel-build-runs-tarwin-arch-x64-tests-d18a89ec").docListItem()

        DocLink(title: "AX-059", destination: "doc:tarwin/decisions/ax/ax-059-the-x64-machine-check-path-tarwin-arch-x64-3fd8f334").docListItem()

        DocLink(title: "AX-060", destination: "doc:tarwin/decisions/ax/ax-060-the-x64-source-of-the-hard-lockup-check-b7153299").docListItem()

        DocLink(title: "AX-061", destination: "doc:tarwin/decisions/ax/ax-061-apx-section-5-1-used-when-present-is-a59fe17f").docListItem()

        DocLink(title: "AX-062", destination: "doc:tarwin/decisions/ax/ax-062-the-x64-half-of-the-kernel-floating-point-0185263f").docListItem()

        DocLink(title: "AX-063", destination: "doc:tarwin/decisions/ax/ax-063-the-x64-boot-cpu-is-moved-into-five-ac1417e9").docListItem()

        DocLink(title: "AX-064", destination: "doc:tarwin/decisions/ax/ax-064-x64-optional-machine-feature-evidence-is-one-architecture-371b4052").docListItem()

        DocLink(title: "AX-065", destination: "doc:tarwin/decisions/ax/ax-065-the-x64-cet-execution-probe-is-tarwin-arch-0deddd94").docListItem()

        DocLink(title: "AX-066", destination: "doc:tarwin/decisions/ax/ax-066-x64-linear-address-space-separation-cr4-bit-27-ebc9db78").docListItem()

        DocLink(title: "AX-067", destination: "doc:tarwin/decisions/ax/ax-067-fred-s-architectural-surface-is-represented-in-tarwin-7bb14fda").docListItem()

        DocLink(title: "AX-069", destination: "doc:tarwin/decisions/ax/ax-069-the-x64-package-has-the-architecture-half-of-7c291f31").docListItem()

        DocLink(title: "AX-070", destination: "doc:tarwin/decisions/ax/ax-070-x64fredconfiguration-and-x64fredexceptionstacklevels-50f3f885").docListItem()

        DocLink(title: "AX-071", destination: "doc:tarwin/decisions/ax/ax-071-the-x64-kernel-debug-execution-probe-proves-the-28ad738f").docListItem()

        DocLink(title: "AX-072", destination: "doc:tarwin/decisions/ax/ax-072-the-x64-kernel-debug-smp-execution-probe-is-fc82b931").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
