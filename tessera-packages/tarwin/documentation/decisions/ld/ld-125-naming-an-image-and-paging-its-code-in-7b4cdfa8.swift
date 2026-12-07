import DocKit

/// DocKit conversion of `LD-125` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-125 — Naming an image and paging its code in against the protected records are…", path: "tarwin/decisions/ld/ld-125-naming-an-image-and-paging-its-code-in-7b4cdfa8")
enum DecisionLD125NamingAnImageAndPagingIts7B4CDFA8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Naming an image and paging its code in against the protected records are `KernelProtectedData.nameImage(_:train:)` and `pageIn` in `tarwin-loader/loader-kernel` (package `TarwinLoaderKernel`), with the LD-123 rules: the frame is verified outside the store lock, a failing frame marks the instance `invalid` through `invalidate`, and a store that finds the instance already `invalid` under the same identity counts as recorded. The hosted `HostedProtectedData.pageIn` forwards to it and still answers `notExecutable` on a thread that executes for no CPU. The package sits beside the loader core because it needs kcore through `TarwinSecurityKernel`, which the core does not depend on.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3 rule 2; the spec is silent on packaging. One page-in for the hosted machine and the kernel image (tests `ProtectedPageInTests`, benchmark `ProtectedPageInBenchmarks`, `loader-kernel/check-embedded.sh`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2440, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
