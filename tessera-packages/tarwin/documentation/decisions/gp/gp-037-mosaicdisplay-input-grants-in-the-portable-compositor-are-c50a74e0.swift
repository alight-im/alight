import DocKit

/// DocKit conversion of `GP-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-037 — MosaicDisplay input grants in the portable compositor are compositor-local fixed…", path: "tarwin/decisions/gp/gp-037-mosaicdisplay-input-grants-in-the-portable-compositor-are-c50a74e0")
enum DecisionGP037MosaicdisplayInputGrantsInThePortableC50A74E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MosaicDisplay input grants in the portable compositor are compositor-local fixed generation slots, not wire objects. A hit is routable only as the exact client/context/surface/epoch tuple in local pixel coordinates; pointer routing revalidates the live input grant for that tuple, keyboard routing additionally requires the same live grant to be the seat's current focus grant, and focus is an activation state of an input grant rather than a separate object family. Routing decisions carry slot generation plus one router epoch and must be revalidated immediately before delivery; revoking the surface or output, replacing a grant or changing focus invalidates them. The router stores no event payload, performs no IPC or allocation, and keeps route/pending checks direct-indexed while publication and revocation use fixed intrusive slots.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay.md requires routing only with a live input grant, topmost latched local coordinates, invalidation of pending routing on surface/output revocation or focus change, and an additional focus grant for keyboard input, but does not define input-grant object representation or pending-input ownership. The compositor/seat is already the trusted input authority, so making its grants compositor-local avoids inventing a client-visible wire capability. Treating focus as activation of a live input grant satisfies the stricter keyboard rule without letting focus exist for a surface that cannot receive input at all; clipboard, camera, audio and file-picker grants remain outside this mechanism as the profile requires. Revalidating routing decisions rather than queueing payload keeps revocation exact without copying input data or making delivery order a driver responsibility.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2227, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
