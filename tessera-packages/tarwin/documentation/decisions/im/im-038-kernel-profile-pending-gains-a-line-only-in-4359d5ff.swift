import DocKit

/// DocKit conversion of `IM-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-038 — kernel-profile.pending gains a line only in the request that brings a module into the…", path: "tarwin/decisions/im/im-038-kernel-profile-pending-gains-a-line-only-in-4359d5ff")
enum DecisionIM038KernelProfilePendingGainsALine4359D5FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `kernel-profile.pending` gains a line only in the request that brings a module into the kernel image, and only for files of that module whose kernel profile diagnostics were already on main; a file of a module the image already holds is never added. `TarwinMMPorts` joins the image with IM-037 and brings five files: two `unsafe` stores without a stated invariant in `KernelEntryStore`'s initializer (`TARWIN-K0003`), and the four functions that build a `LargeMappingPlatform` or `MemoryTagPlatform` in `@AnyContext` through an initializer that declares no context (`TARWIN-K0001`). Every build counts and reports them as not yet refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.1's diagnostics are run by the kernel build over the modules of the image, so a package outside the image is not checked until the composition links it. The list is a ratchet on what the image already holds; refusing a module for diagnostics its own package was never shown would leave §14.4's guard pages uncomposed for a finding that is about declarations, not behaviour (an initializer that only stores its arguments, and two stores of nil). The files stay named, so their owner sees them in every build and the line is removed when they are clean.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2281, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
