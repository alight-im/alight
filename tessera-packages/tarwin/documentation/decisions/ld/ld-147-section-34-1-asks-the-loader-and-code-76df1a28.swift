import DocKit

/// DocKit conversion of `LD-147` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-147 — Section 34.1 asks the Loader and code signing suite for \"revocation\" and \"expiry\" on…", path: "tarwin/decisions/ld/ld-147-section-34-1-asks-the-loader-and-code-76df1a28")
enum DecisionLD147Section341AsksTheLoader76DF1A28 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 34.1 asks the Loader and code signing suite for "revocation" and "expiry" on target and names no case for the state the kernel keeps between loads. The guest case `loader.trust-state` (`conformance/guest/Sources/GuestCases/Loader.swift`, in the plan of `conformance/check-loader-guest.sh`) runs `KernelImageTrust` and `ImageCatalog` (LD-146) on the aarch64, x64 and rv64 QEMU machines over the signed interop image and its root: (1) with no root enrolled the image is refused; under a developer root it is refused outside developer mode and admitted inside; under a release root it is admitted; a root enrolled already is not enrolled as another class, and a certified installation enrolls no user platform key. (2) A judgement takes one block of workspace and returns it; without memory it answers neither way, and a load through the catalog then records nothing against the image. (3) Loads through the catalog judge the image once and use the answer until the epoch advances; a revocation member naming the build identifier is installed, advances the epoch and the next load refuses the image, and that refusal stands without another judgement; an empty member and a truncated one are not installed and change nothing; another day makes the next load judge again, a later time of the same day does not. The case uses the guest heap for the workspace and builds the catalog image with the executable's page index only (no export index: the fixture is an executable).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hosted tests of LD-146 run the same calls on the host; the state is kernel state (pinned buffers, no allocation outside the one workspace block, noncopyable values behind `inout`), so the Embedded Swift build on each ISA is what has to be shown to behave the same. As with AC-032 the image is the aarch64 fixture on every machine, and the case is an object of the guest image: no kernel owns the trust state or takes the catalog's lock, which stays the gap named in the audit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2748, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
