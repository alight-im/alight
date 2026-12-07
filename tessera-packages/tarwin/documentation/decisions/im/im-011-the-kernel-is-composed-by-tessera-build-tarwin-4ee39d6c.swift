import DocKit

/// DocKit conversion of `IM-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-011 — The kernel is composed by tessera/build/tarwin-kernel/build-kernel.sh: every kernel…", path: "tarwin/decisions/im/im-011-the-kernel-is-composed-by-tessera-build-tarwin-4ee39d6c")
enum DecisionIM011TheKernelIsComposedByTessera4EE39D6C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel is composed by `tessera/build/tarwin-kernel/build-kernel.sh`: every kernel package compiled as one Embedded Swift module per package with `-no-allocations`, the architecture package's assembly, one `ld.lld -pie` link under `kernel.ld`, then `tarwin-image-link`. A package that fails the kernel profile fails the build; `TARWIN_KERNEL_PARTIAL=1` links without it and records it in `tarwin-kernel-<arch>.excluded`. rv64 assembly is assembled soft-float (`-mabi=lp64`) to match the Swift objects; aarch64 modules are compiled `-mstrict-align`; the composition module is compiled with loop-idiom recognition off because it defines `memcpy`, `memmove`, `memset` and `memcmp`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.5 names the image, not its build. One module per package keeps package boundaries visible to the linker. aarch64 is entered with the MMU off, where data accesses are device accesses and an unaligned one faults. A memory primitive whose loop is turned back into a call to itself never returns.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2254, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
