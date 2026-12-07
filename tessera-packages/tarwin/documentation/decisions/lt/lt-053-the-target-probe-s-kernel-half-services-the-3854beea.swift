import DocKit

/// DocKit conversion of `LT-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-053 — The target probe's kernel half services the Random bank through RandomCalls with a…", path: "tarwin/decisions/lt/lt-053-the-target-probe-s-kernel-half-services-the-3854beea")
enum DecisionLT053TheTargetProbeSKernelHalf3854BEEA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The target probe's kernel half services the Random bank through `RandomCalls` with a deterministic probe context: each accepted seed is one ChaCha20 block under a key varied by seed number, carries the same virtual-machine generation the page publishes, and is copied to the process through the unprivileged accessors. The unprivileged process checks that the first draw of each `ThreadRandom` enters the kernel once, later draws do not, distinct generators receive distinct streams, and the kernel seeded exactly two generators. The cryptographic boot and reseed policy itself remains `RandomKernelTests` on the host.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 31 requires a kernel-seeded per-thread fast path on a real trap boundary, while the one-program probe machine has no entropy device. Fixing its boot entropy does not replace `KernelRandom`; it makes target evidence deterministic while keeping the kernel provider, copy-out and LibTessera seed behavior real. Counting seeds distinguishes one seed per generator from a kernel entered for every draw.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2225, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
