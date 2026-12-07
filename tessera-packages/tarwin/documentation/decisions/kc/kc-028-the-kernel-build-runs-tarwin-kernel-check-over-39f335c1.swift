import DocKit

/// DocKit conversion of `KC-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-028 — The kernel build runs tarwin-kernel-check over every module of the linked image…", path: "tarwin/decisions/kc/kc-028-the-kernel-build-runs-tarwin-kernel-check-over-39f335c1")
enum DecisionKC028TheKernelBuildRunsTarwinKernel39F335C1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel build runs `tarwin-kernel-check` over every module of the linked image together (`build-kernel.sh`, step `PROFILE`), reading each module as the compiler lowers it before optimization. A Swift function the entry assembly enters where nothing may block is named by an `entry <C symbol>` line in the architecture package's `kernel-profile.annotations`; the function exported under that name must declare `@AnyContext`, which holds its body to the rule, and an entry no module defines is refused. Source files whose diagnostics were on main when the check joined the build are listed in the composition's `kernel-profile.pending`: their diagnostics are counted and reported by every build, and a diagnostic in any other file fails it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.1 makes the context rule, the `unsafe` invariant rule and the recursion bound properties of the kernel, and they cross module boundaries: a package checked alone proves nothing about a callee in another. An exception handler has no Swift caller, so nothing but a stated fact can make it a root; a function entered on a thread's own stack (aarch64 thread work, AA-046) may sleep and is not named. The pending list exists because the files it names belong to other packages' owners: refusing them at once would stop every kernel build for diagnostics their owners have to resolve, while leaving the check out lets new ones in everywhere. The list only shrinks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1684, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
