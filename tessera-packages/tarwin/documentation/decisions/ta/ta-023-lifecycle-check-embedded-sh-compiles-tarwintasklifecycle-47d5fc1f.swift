import DocKit

/// DocKit conversion of `TA-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-023 — lifecycle/check-embedded.sh compiles TarwinTaskLifecycle and every kernel module it…", path: "tarwin/decisions/ta/ta-023-lifecycle-check-embedded-sh-compiles-tarwintasklifecycle-47d5fc1f")
enum DecisionTA023LifecycleCheckEmbeddedShCompilesTarwintasklifecycle47D5FC1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `lifecycle/check-embedded.sh` compiles `TarwinTaskLifecycle` and every kernel module it joins in dependency order as freestanding Embedded Swift with heap allocation disabled for aarch64, x64 and rv64, submitting every compiler invocation through the machine-wide Swift queue. The gate compiles the lifecycle target itself rather than relying on the host SwiftPM build or on the embedded gates of its dependencies.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Lifecycle composition is kernel code, but it was the only layer in its dependency edge without target-package proof that the whole module could enter the kernel image. Its host build uses the ordinary Swift runtime and can hide allocation or host-only standard-library use in lifecycle-specific generic instantiation and module glue; dependency gates prove their own modules, never this one. Compiling the exact dependency chain catches that packaging regression where the lifecycle layer changes, while linking and boot evidence remain the kernel composition's responsibility.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 58, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
