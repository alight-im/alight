import DocKit

/// DocKit conversion of `IM-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-006 — The kernel admits its placement itself before using any relocated pointer…", path: "tarwin/decisions/im/im-006-the-kernel-admits-its-placement-itself-before-using-4cc4a35c")
enum DecisionIM006TheKernelAdmitsItsPlacementItself4CC4A35C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel admits its placement itself before using any relocated pointer: `admitKernelPlacement` takes the five image boundaries from relocated read-only slots (so their values prove tarboot applied relative relocations for the handed-off base), requires the base to be one of the 2^18 positions and requires the code start to be executing at the handed-off physical base. The first translation tables are then built by `KernelBootTables` in a fixed pool of zeroed table pages inside the image, with the image's four protections, the largest leaves alignment allows, and a transition window at the image's physical address that is dropped once the kernel runs at its virtual base. The builder never remaps an occupied slot and fails closed on pool exhaustion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.5 has tarboot apply the relocations and §6.6 enters the kernel at its physical placement with translation off (or an identity map), so the kernel itself must cross to the randomized base of §7.6; the spec does not say how. A fixed pool is needed because x64's entry identity map covers only the loaded images and the TBIB, so no other memory is reachable before the kernel's own tables are live. Refusing remaps keeps W^X of §13.14 a structural property of the tables rather than of call order.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2249, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
