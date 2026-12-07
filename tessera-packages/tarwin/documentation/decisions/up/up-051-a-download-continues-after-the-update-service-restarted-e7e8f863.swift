import DocKit

/// DocKit conversion of `UP-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-051 — A download continues after the update service restarted or the device rebooted.", path: "tarwin/decisions/up/up-051-a-download-continues-after-the-update-service-restarted-e7e8f863")
enum DecisionUP051ADownloadContinuesAfterTheUpdateE7E8F863 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A download continues after the update service restarted or the device rebooted. `TrainDownload.checkpoint(into:)` writes a 224-byte record of the progress: the artifact under way, the bytes of it taken, the manifest signature's size, the root the train was asked by and whether the edition is the delta from it, the SHA-256 of the artifact as it stands after those bytes (working words, count and the partial block), the digest of the staged manifest, and a digest of the record itself against a torn write. The service stores it beside the staging memory, which it backs with a file of the data volume (UP-023), after storing the staged bytes the record speaks of; `advance(…budget:)` ends a step after that many bytes with `.interrupted`, the transfer still sound, so the service chooses how much a power cut may cost. `TrainDownload(staging:resuming:authority:)` continues from a record: it authenticates the staged manifest again with the authority, takes every bound from that manifest, and takes the hash from the record without reading the staged bytes again. Neither the record nor the staging memory is trusted: the artifact under way is held to its signed digest when it ends, so a record that is not what was written ends as `.corrupt` for that artifact, which is fetched again alone; staged bytes that are no longer what was downloaded (the hash is of the bytes as they arrived) are found by `installTrain`, which hashes every staged artifact against the manifest itself before it changes anything, and `TrainDownload.stagedBytesRefused(_:)` takes that refusal up: the system image is fetched again when it was the one refused (`deltaCorrupt`), the boot set and what follows it when that was (`bootSetCorrupt`), everything when the manifest was, and nothing for a refusal of the train itself. A record that is damaged, of another revision, taken before the manifest was authenticated (the manifest and its signature are under nine kilobytes and are fetched again), or of another manifest than the one staged gives a download that starts with the manifest. The first step after a continuation holds it to the system that runs now: when the train is no longer newer than the running one, is for the slot the system now runs from, extends a snapshot the inactive slot no longer holds, or is a whole image for a volume the running image was activated from, the download starts again and the manifest then served is judged as any other.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.1 says the update service downloads a train, and UP-023's resumption lived in the value held by the service's process. The update service is a system service: §29.2 restarts every system service at each live activation, a crash restarts it (§30.2), and a device is switched off during a download of gigabytes more often than a link drops, so the progress that mattered most was the progress that was lost. Carrying the hash in the record makes the cost of a continuation independent of what has been downloaded, where hashing the staged bytes again would read gigabytes at every start; it costs no trust, because the signed digest is still what the artifact is compared with, there and once more at installation. Before this decision an installation refused for its staged bytes left a download that stayed complete and was refused again each time. Checking the system again at the first step, rather than when the record is read, uses the one place that already knows the running train, the slot and the held root, and a stale continuation simply becomes a new download. A budget on the step rather than a new step outcome keeps `TrainDownloadStep` as recovery and the conformance fuzzer switch over it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2137, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
