import DocKit

/// DocKit conversion of `PW-137` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-137 — The x64 halt idle probe chooses an Embedded Swift toolchain instead of assuming the host compiler.", path: "tarwin/decisions/pw/pw-137-the-x64-halt-idle-probe-chooses-an-embedded-368bdcea")
enum DecisionPW137TheX64HaltIdleProbeChooses368BDCEA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 halt idle probe chooses an Embedded Swift toolchain instead of assuming the host compiler. `EMBEDDED_SWIFTC` and then `SWIFTC` name the compiler, `EMBEDDED_CLANG` and `EMBEDDED_LLD` override its sibling clang and LLD, a one-function compile of the probe target refuses early with a toolchain diagnostic when the freestanding standard library is absent, and every compiler and linker invocation is submitted through `TARWIN_SWIFTQ` or `swiftq` on `PATH`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Xcode's macOS compiler can build the hosted power tests but does not carry the freestanding Embedded Swift standard library, so the probe previously failed on macOS before its first module with a target-library error. Toolchain locations are machine-specific and must stay outside the repository; explicit environment variables let CI and a development machine supply the right one while the small probe makes the cause actionable. Routing compilation and linking through the queue keeps a live probe build within the shared-machine discipline rather than making the script depend on being wrapped correctly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 208, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
