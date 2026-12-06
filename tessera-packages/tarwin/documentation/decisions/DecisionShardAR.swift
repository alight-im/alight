import DocKit

/// Navigation for the `AR` decision shard.
///
/// This page is derived navigation only. It carries no compressed decision text;
/// every linked row page preserves its decision, rationale, references and provenance.
@DocPage(title: "AR decision shard", path: "tarwin/decisions/shards/ar")
enum DecisionShardAR {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("AR decision shard").docHeading(1).tocID("source-title")

        DocText(#"""
        This shard navigation page links all 78 Tarwin implementation decision pages whose identifier prefix is AR.
        """#)

        DocText("Navigation shape").docHeading(1).tocID("navigation-shape")

        DocText(#"""
        The links below are in markdown-ledger source order. Their labels are only ledger identifiers; no decision or reason is summarised here. Repeated identifiers therefore appear once for each source occurrence, in the same order as the ledger.
        """#)

        DocText("Decision pages").docHeading(1).tocID("decision-pages")

        DocLink(title: "AR-068", destination: "doc:tarwin/decisions/ar/ar-068-the-rv64-package-has-the-platform-entropy-fill-1e96a7d6").docListItem()

        DocLink(title: "AR-001", destination: "doc:tarwin/decisions/ar/ar-001-rv64-trap-frames-store-x1-x31-in-register-0b001aa5").docListItem()

        DocLink(title: "AR-002", destination: "doc:tarwin/decisions/ar/ar-002-while-rv64-kernel-code-runs-tp-is-the-e1edc814").docListItem()

        DocLink(title: "AR-003", destination: "doc:tarwin/decisions/ar/ar-003-an-rv64-machine-context-s-shadow-field-is-60b5d4e0").docListItem()

        DocLink(title: "AR-004", destination: "doc:tarwin/decisions/ar/ar-004-the-rv64-aia-implementation-treats-imsic-eip-eie-98e7ea9e").docListItem()

        DocLink(title: "AR-005", destination: "doc:tarwin/decisions/ar/ar-005-rv64-address-space-construction-exposes-both-sv48-and-c7d4bb31").docListItem()

        DocLink(title: "AR-006", destination: "doc:tarwin/decisions/ar/ar-006-rv64-user-shadow-stacks-use-the-zicfiss-write-1a88fe37").docListItem()

        DocLink(title: "AR-007", destination: "doc:tarwin/decisions/ar/ar-007-rv64-initial-user-frames-set-uxl-64-spie-fe88f941").docListItem()

        DocLink(title: "AR-008", destination: "doc:tarwin/decisions/ar/ar-008-rv64-transparent-large-pages-are-inserted-only-as-15d13ee2").docListItem()

        DocLink(title: "AR-009", destination: "doc:tarwin/decisions/ar/ar-009-rv64-finished-roots-carry-their-sv48-sv57-construction-3a33cf45").docListItem()

        DocLink(title: "AR-010", destination: "doc:tarwin/decisions/ar/ar-010-rv64-processor-feature-validation-consumes-a-fixed-six-575571a0").docListItem()

        DocLink(title: "AR-011", destination: "doc:tarwin/decisions/ar/ar-011-ar-010-s-extension-numbering-is-the-explicit-681a006a").docListItem()

        DocLink(title: "AR-012", destination: "doc:tarwin/decisions/ar/ar-012-rv64-per-cpu-installation-is-one-privileged-primitive-700edd2b").docListItem()

        DocLink(title: "AR-013", destination: "doc:tarwin/decisions/ar/ar-013-rv64-leaf-invalidation-selects-sinval-vma-when-svinval-362ceefa").docListItem()

        DocLink(title: "AR-014", destination: "doc:tarwin/decisions/ar/ar-014-rv64-exact-vma-invalidation-accepts-only-page-aligned-a24c8429").docListItem()

        DocLink(title: "AR-015", destination: "doc:tarwin/decisions/ar/ar-015-rv64-machine-context-switch-is-a-resumable-kernel-4a619439").docListItem()

        DocLink(title: "AR-016", destination: "doc:tarwin/decisions/ar/ar-016-rv64-kernel-mappings-use-the-same-frozen-upper-0cfc2107").docListItem()

        DocLink(title: "AR-017", destination: "doc:tarwin/decisions/ar/ar-017-rv64-bounded-user-word-copies-use-the-same-e92ce779").docListItem()

        DocLink(title: "AR-018", destination: "doc:tarwin/decisions/ar/ar-018-rv64-scause-decoding-keeps-the-interrupt-bit-in-929cadf1").docListItem()

        DocLink(title: "AR-019", destination: "doc:tarwin/decisions/ar/ar-019-rv64-software-check-decoding-treats-stval-value-2-34e02efe").docListItem()

        DocLink(title: "AR-020", destination: "doc:tarwin/decisions/ar/ar-020-an-rv64-user-root-carries-the-same-finish-1022673e").docListItem()

        DocLink(title: "AR-021", destination: "doc:tarwin/decisions/ar/ar-021-rv64-satp-activation-is-exactly-the-architectural-csr-bab5460a").docListItem()

        DocLink(title: "AR-022", destination: "doc:tarwin/decisions/ar/ar-022-an-rv64-machine-context-has-a-machine-dependent-eadf898d").docListItem()

        DocLink(title: "AR-023", destination: "doc:tarwin/decisions/ar/ar-023-rv64-user-threads-start-with-scalar-floating-point-a26a26af").docListItem()

        DocLink(title: "AR-024", destination: "doc:tarwin/decisions/ar/ar-024-rv64-system-call-result-publication-advances-sepc-by-ba34ebf4").docListItem()

        DocLink(title: "AR-025", destination: "doc:tarwin/decisions/ar/ar-025-rv64-hfence-gvma-operand-validation-treats-rs1-0-77315d42").docListItem()

        DocLink(title: "AR-026", destination: "doc:tarwin/decisions/ar/ar-026-rv64-memory-error-disposition-is-a-normalized-platform-6be3be64").docListItem()

        DocLink(title: "AR-027", destination: "doc:tarwin/decisions/ar/ar-027-rv64-secondary-harts-enter-through-the-privileged-tarwin-ab5983c0").docListItem()

        DocLink(title: "AR-028", destination: "doc:tarwin/decisions/ar/ar-028-an-rv64-supervisor-shadow-stack-page-is-published-c1d14574").docListItem()

        DocLink(title: "AR-029", destination: "doc:tarwin/decisions/ar/ar-029-the-rv64-kernelfloatingpoint-bracket-s-register-copies-use-1292c9dd").docListItem()

        DocLink(title: "AR-030", destination: "doc:tarwin/decisions/ar/ar-030-an-rv64-per-cpu-control-block-is-initialized-555a20c6").docListItem()

        DocLink(title: "AR-031", destination: "doc:tarwin/decisions/ar/ar-031-rv64-bulk-user-copies-keep-sstatus-sum-set-1a450043").docListItem()

        DocLink(title: "AR-032", destination: "doc:tarwin/decisions/ar/ar-032-rv64-exception-dispatch-treats-every-scause-interrupt-bit-e31627af").docListItem()

        DocLink(title: "AR-033", destination: "doc:tarwin/decisions/ar/ar-033-aarch64-lazy-non-streaming-sve-state-uses-a-b4f6d177").docListItem()

        DocLink(title: "AR-034", destination: "doc:tarwin/decisions/ar/ar-034-an-rv64-pre-activation-kernel-thread-stack-topology-c7cc2244").docListItem()

        DocLink(title: "AR-035", destination: "doc:tarwin/decisions/ar/ar-035-aarch64-sme-lazy-state-is-split-into-exact-0d428ab1").docListItem()

        DocLink(title: "AR-036", destination: "doc:tarwin/decisions/ar/ar-036-aarch64-mte-uses-mair-index-4-0xf0-normal-a3de0718").docListItem()

        DocLink(title: "AR-037", destination: "doc:tarwin/decisions/ar/ar-037-rv64-processor-identity-is-read-through-sbi-2-0cd0dfaf").docListItem()

        DocLink(title: "AR-038", destination: "doc:tarwin/decisions/ar/ar-038-tarwin-s-aarch64-psci-client-admits-only-an-b0a594d4").docListItem()

        DocLink(title: "AR-039", destination: "doc:tarwin/decisions/ar/ar-039-rv64-machine-wide-cpu-admission-is-a-fixed-a8940def").docListItem()

        DocLink(title: "AR-040", destination: "doc:tarwin/decisions/ar/ar-040-rv64-zkr-entropy-access-is-one-exact-csrrw-162afb52").docListItem()

        DocLink(title: "AR-041", destination: "doc:tarwin/decisions/ar/ar-041-rv64-mmio-primitives-operate-only-on-naturally-aligned-9f75cfc8").docListItem()

        DocLink(title: "AR-042", destination: "doc:tarwin/decisions/ar/ar-042-an-rv64-per-cpu-exception-interrupt-stack-allocation-ece993a7").docListItem()

        DocLink(title: "AR-043", destination: "doc:tarwin/decisions/ar/ar-043-the-rv64-tarwin-k0002-stack-depth-check-is-d3ae2681").docListItem()

        DocLink(title: "AR-044", destination: "doc:tarwin/decisions/ar/ar-044-every-function-of-tarwin-arch-aarch64-is-anycontext-f09e151c").docListItem()

        DocLink(title: "AR-045", destination: "doc:tarwin/decisions/ar/ar-045-the-memory-routines-that-compiled-swift-and-the-1dcc1328").docListItem()

        DocLink(title: "AR-045", destination: "doc:tarwin/decisions/ar/ar-045-tarwin-rv64-kernel-entry-and-tarwin-rv64-secondary-a989cacb").docListItem()

        DocLink(title: "AR-046", destination: "doc:tarwin/decisions/ar/ar-046-the-rv64-kernel-ipis-rvkernelipi-are-msis-written-d8736b43").docListItem()

        DocLink(title: "AR-047", destination: "doc:tarwin/decisions/ar/ar-047-the-memory-routines-that-compiled-swift-and-the-0010c50c").docListItem()

        DocLink(title: "AR-048", destination: "doc:tarwin/decisions/ar/ar-048-the-rv64-context-switch-probe-tarwin-arch-rv64-f30b826e").docListItem()

        DocLink(title: "AR-049", destination: "doc:tarwin/decisions/ar/ar-049-the-rv64-guest-entry-and-exit-are-one-0d2c9dc4").docListItem()

        DocLink(title: "AR-050", destination: "doc:tarwin/decisions/ar/ar-050-tarwin-arch-rv64-is-held-to-the-section-a80480db").docListItem()

        DocLink(title: "AR-051", destination: "doc:tarwin/decisions/ar/ar-051-rv64-leaves-satp-0-section-6-6-the-4575cbd1").docListItem()

        DocLink(title: "AR-052", destination: "doc:tarwin/decisions/ar/ar-052-live-rv64-page-table-entries-are-edited-by-2ca6a48f").docListItem()

        DocLink(title: "AR-053", destination: "doc:tarwin/decisions/ar/ar-053-rv64-traps-run-on-the-per-cpu-exception-f8982025").docListItem()

        DocLink(title: "AR-054", destination: "doc:tarwin/decisions/ar/ar-054-the-rv64-kernel-ipis-are-live-and-complete-81ed4404").docListItem()

        DocLink(title: "AR-055", destination: "doc:tarwin/decisions/ar/ar-055-rv64-asids-are-assigned-by-kcore-contextidgenerations-kc-d90cc72c").docListItem()

        DocLink(title: "AR-056", destination: "doc:tarwin/decisions/ar/ar-056-rv64-applies-section-25-8-with-instruction-sequences-508fe8c2").docListItem()

        DocLink(title: "AR-057", destination: "doc:tarwin/decisions/ar/ar-057-each-rv64-hart-turns-supervisor-control-flow-integrity-a4c8bd9e").docListItem()

        DocLink(title: "AR-058", destination: "doc:tarwin/decisions/ar/ar-058-the-rv64-context-switch-puts-the-suspended-thread-f1341ac0").docListItem()

        DocLink(title: "AR-059", destination: "doc:tarwin/decisions/ar/ar-059-tarwin-arch-rv64-tests-controlflowprobe-executes-rv64-b1fbc9bd").docListItem()

        DocLink(title: "AR-060", destination: "doc:tarwin/decisions/ar/ar-060-tarwin-stack-depth-rv64-proves-the-compiler-s-7bdac46c").docListItem()

        DocLink(title: "AR-061", destination: "doc:tarwin/decisions/ar/ar-061-rv64-enters-firmware-idle-states-sections-12-7-96d3671d").docListItem()

        DocLink(title: "AR-062", destination: "doc:tarwin/decisions/ar/ar-062-the-rv64-supervisor-shadow-stack-leaf-afa4cf92").docListItem()

        DocLink(title: "AR-063", destination: "doc:tarwin/decisions/ar/ar-063-rvmemoryfault-cause-trapvalue-exceptionpc-fromuser-41bef604").docListItem()

        DocLink(title: "AR-064", destination: "doc:tarwin/decisions/ar/ar-064-rv64-carries-a-translation-invalidation-to-the-other-68fe4471").docListItem()

        DocLink(title: "AR-065", destination: "doc:tarwin/decisions/ar/ar-065-the-words-the-rv64-entry-assembly-reads-through-4e4c59a6").docListItem()

        DocLink(title: "AR-066", destination: "doc:tarwin/decisions/ar/ar-066-the-kernel-build-runs-tarwin-arch-rv64-tests-10d3110f").docListItem()

        DocLink(title: "AR-067", destination: "doc:tarwin/decisions/ar/ar-067-the-rv64-half-of-the-kernel-floating-point-cdf2cee4").docListItem()

        DocLink(title: "AR-071", destination: "doc:tarwin/decisions/ar/ar-071-the-rv64-kernel-debug-execution-probe-proves-the-dbfc97b5").docListItem()

        DocLink(title: "AR-072", destination: "doc:tarwin/decisions/ar/ar-072-the-rv64-kernel-debug-smp-execution-probe-is-d998d531").docListItem()

        DocLink(title: "AR-073", destination: "doc:tarwin/decisions/ar/ar-073-the-rv64-entropy-execution-probe-is-its-own-2d60de8c").docListItem()

        DocLink(title: "AR-074", destination: "doc:tarwin/decisions/ar/ar-074-the-rv64-source-of-the-hard-lockup-check-35d071be").docListItem()

        DocLink(title: "AR-075", destination: "doc:tarwin/decisions/ar/ar-075-the-rv64-kernel-composition-s-generic-archmaskinterrupts-60fa9e03").docListItem()

        DocLink(title: "AR-076", destination: "doc:tarwin/decisions/ar/ar-076-rv64-supervisor-control-flow-enforcement-is-proven-by-78c76d17").docListItem()

        DocLink(title: "AR-070", destination: "doc:tarwin/decisions/ar/ar-070-rv64-kernel-debug-classification-separates-the-c58b81c8").docListItem()

        DocLink(title: "AR-077", destination: "doc:tarwin/decisions/ar/ar-077-rv64-terminal-power-off-and-reset-use-the-3f173fcc").docListItem()

        DocLink(title: "AR-078", destination: "doc:tarwin/decisions/ar/ar-078-x64-terminal-reset-uses-the-fadt-reset-register-9f2f7a31").docListItem()

        DocText(#"""
        Every linked page carries its source line provenance. The eight hexadecimal digits immediately before `.swift` in each linked filename are the leading eight digits of the SHA-256 digest of the markdown row text excluding its line terminator.
        """#)
    }
}
