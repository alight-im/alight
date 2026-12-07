import DocKit

/// DocKit conversion of `LD-152` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-152 — KernelImageTrust.enrollPinnedRoot is the boot-time enrolment operation for a root whose…", path: "tarwin/decisions/ld/ld-152-kernelimagetrust-enrollpinnedroot-is-the-boot-time-9739f064")
enum DecisionLD152KernelimagetrustEnrollpinnedrootIsTheBootTime9739F064 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelImageTrust.enrollPinnedRoot` is the boot-time enrolment operation for a root whose bytes came from a boot handoff. The handoff bytes are transport, not trust storage: the root is copied into one pinned kernel allocation before enrolment, and a successful copy is the trust state's for the kernel's life. Duplicate, invalid and full-store answers are decided before allocation; a memory failure enrols nothing; every failure frees any copy it made and leaves the catalog epoch unchanged. `ImageTrustStore.capacity` exposes the fixed capacity the check needs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 6 and 25.3 put the enrolled roots on the boot chain's side of the kernel boundary but do not make the handoff memory permanent kernel storage. If the store pointed at that memory, later reuse or corruption of the handoff could change what a signed image is judged against without an epoch advance. Copying once at boot keeps lookup exact and constant-cost without making launch-time enrolment copying or allocation part of every judgement. Tests `KernelImageTrustTests.testABootRootIsCopiedIntoPinnedTrustStorage`, `testPinnedEnrolmentFailuresCopyNothingAndDoNotAdvanceTheEpoch` and `testPinnedEnrolmentOfAFullStoreCopiesNothing`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2753, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
