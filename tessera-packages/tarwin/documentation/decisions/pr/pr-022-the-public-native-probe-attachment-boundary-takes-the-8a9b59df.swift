import DocKit

/// DocKit conversion of `PR-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-022 — The public native probe-attachment boundary takes the pinned resource object and boot…", path: "tarwin/decisions/pr/pr-022-the-public-native-probe-attachment-boundary-takes-the-8a9b59df")
enum DecisionPR022ThePublicNativeProbeAttachmentBoundary8A9B59DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The public native probe-attachment boundary takes the pinned resource object and boot resource directory directly. It is the only public attach entry; scalar-boolean manifest/image attach helpers are module-internal implementation and conformance seams. The exact Probe resource is authenticated before the first image byte is read, and only then does the internal signed ELF/manifest state machine run.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 makes the Probe resource a condition of attachment. A public boolean native API could not distinguish the singleton resource object from a caller-supplied claim, while validating the image before authority did unauthenticated work and invited composition mistakes. Object identity is already the kernel's authority model, so the boundary consumes it directly; keeping the older helpers internal preserves focused state-machine tests without exposing a bypass.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 353, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
