import DocKit

/// DocKit conversion of `BO-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-064 — tarboot draws the kernel's virtual base from KernelPositions(machine:) in Tarboot: the…", path: "tarwin/decisions/bo/bo-064-tarboot-draws-the-kernel-s-virtual-base-from-ba0a5b66")
enum DecisionBO064TarbootDrawsTheKernelSVirtualBA0A5B66 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tarboot draws the kernel's virtual base from `KernelPositions(machine:)` in `Tarboot`: the position set of decision IM-004 (2^18 positions one last-level block apart, 32 MiB on aarch64 and 2 MiB on x64 and rv64, in the lower of the top two position spans, with 1 GiB above the last position). The spacing is the positions' own, not the image's alignment: an image whose alignment the spacing does not honor, or larger than 1 GiB, is refused. `Tarboot` cannot import `TarwinImage` (the image tools depend on `Tarboot`), so each side states the set and `tarbootDrawsExactlyTheKernelsPositions` in `tarwin-image` fails when they differ. This replaces the programs' own region (the whole upper half) and the image-alignment spacing of BO-024.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.6 gives "2^18 aligned positions in the kernel's region" without naming them; the kernel admits only its own positions (IM-004, IM-006), so a loader drawing from any other set boots a kernel that halts before its first stage, which is what the composed Tarwin image did under tarboot. One stated set per side with an agreement test keeps the dependency direction and makes drift a test failure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1751, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
