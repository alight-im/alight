import DocKit

/// DocKit conversion of `UP-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-077 — TrainDirectory holds one exclusive advisory lock of the publication directory itself for the sink's life.", path: "tarwin/decisions/up/up-077-traindirectory-holds-one-exclusive-advisory-lock-of-the-2882bae2")
enum DecisionUP077TraindirectoryHoldsOneExclusiveAdvisoryLock2882BAE2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TrainDirectory` holds one exclusive advisory lock of the publication directory itself for the sink's life. Making the sink creates the output directory when the first publication has not made it yet, opens that directory and takes a nonblocking exclusive `flock`; no lock object appears in the namespace a server serves. A directory another hosted publisher holds, or a volume that cannot take the lock, makes withdrawal, object streaming, completion and aliasing refuse rather than wait or publish without exclusion, and the end of the sink's life releases it for a later publisher. Tests: `TrainPublishTests.onePublicationDirectoryAdmitsOnePublisherAtATime` and `TrainPublishTests.aPublicationLockEndsWithItsPublisher`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-073 and UP-075 order one publisher's writes and withdrawal against a power cut, but two hosted publishers pointed at the same output could still interleave them: one can withdraw the other's manifests or replace a boot set between that other's image and manifest renames, leaving either a mixed train or no train while both report progress. Locking the directory itself keeps the publication namespace exactly the train's objects; the advisory nature is sufficient because conforming hosted publishers enter through `TrainDirectory`, while a writer outside it is foreign damage rather than a publisher.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 44, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
