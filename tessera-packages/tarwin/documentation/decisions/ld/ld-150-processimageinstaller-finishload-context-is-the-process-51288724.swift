import DocKit

/// DocKit conversion of `LD-150` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-150 — ProcessImageInstaller.finishLoad(context:) is the process-wide completion point…", path: "tarwin/decisions/ld/ld-150-processimageinstaller-finishload-context-is-the-process-51288724")
enum DecisionLD150ProcessimageinstallerFinishloadContextIsTheProcess51288724 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ProcessImageInstaller.finishLoad(context:)` is the process-wide completion point `ProcessImageSet` calls after every image of one dependency closure is bound, sealed and registered and before any initializer is given out. `ProcessImageMemoryInstaller` reserves the 64 KiB static-TLS late-load surplus there for `.processMainThread` only; the call is idempotent and every later context is a no-op. Once published the surplus is process-lifetime state rather than the newest image's state: removing an image restores the pre-image layout for its own blocks and then re-reserves the surplus when it had been published, so a rollback cannot strand existing surplus content behind the wrong end offset or erase a reservation a late image may already use. A failure to finish the closure refuses the whole load and rolls it back newest first before any initializer can run.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA.md section 19.2 fixes the exact moment the initial layout may be closed: every initial image's block is known, while no initializer can yet have consumed offsets. Making the image-set hook generic keeps the ordering in the package that knows when a dependency closure is complete; making the surplus process-lifetime state follows from threads retaining their layouts independently of any one image. Tests `ProcessImageSetTests.testAFinishRefusalAfterEveryInstallUndoesTheWholeLoadBeforeInitializers` and `ProcessImageInstallTests` cover rollback-before-initializers, automatic reservation, late-template use and preservation across image removal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2751, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
