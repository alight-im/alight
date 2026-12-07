import DocKit

/// DocKit conversion of `IM-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-009 — tarwin-image-link --role <kernel|system-executable|system-framework|driver>…", path: "tarwin/decisions/im/im-009-tarwin-image-link-role-kernel-system-executable-system-a7e6c20d")
enum DecisionIM009TarwinImageLinkRoleKernelSystemA7E6C20D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-image-link --role <kernel|system-executable|system-framework|driver>` (`ImageRole`) links the other images a boot set carries through the same converter: note 7 becomes (system, executable), (system, framework) or (driver, driver), and a framework's entry point is zero whatever the static link named. Everything else (accepted sections, relative-only relocations, notes 1, 3, 4, 5) is unchanged, and the default role stays the kernel.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.3 requires every boot-set image to be native unfinalized code of the device target and tarboot checks each member's profile, kind and entry shape (BO-034), but only the kernel had a producer. The image form is the same for all of them, so the role is one field of the metadata rather than a second converter.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2252, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
