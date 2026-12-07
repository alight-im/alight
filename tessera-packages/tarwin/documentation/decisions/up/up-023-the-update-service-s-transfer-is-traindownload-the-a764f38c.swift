import DocKit

/// DocKit conversion of `UP-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-023 — The update service's transfer is TrainDownload: the 512-byte manifest and its detached…", path: "tarwin/decisions/up/up-023-the-update-service-s-transfer-is-traindownload-the-a764f38c")
enum DecisionUP023TheUpdateServiceSTransferIsA764F38C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The update service's transfer is `TrainDownload`: the 512-byte manifest and its detached signature (at most 8192 bytes) are fetched and authenticated first, then the boot set's archive, its detached signature and the delta are fetched into caller-provided staging memory in bounded reads, each hashed as it arrives and compared with the digest the manifest signs. A train that is not newer than the running one, or whose signed sizes exceed the staging memory, is refused before any payload byte is requested. An interrupted read leaves the progress in place and the next step asks for the next missing byte; an artifact with the wrong digest is discarded alone and fetched again. The transport (`TrainTransport`) is a protocol that reads an artifact at an offset; what carries the bytes is not part of the kernel package.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.1 says the service "downloads … verifies" without a protocol. Authenticating the manifest first means every later bound is a signed one and an attacker's source cannot make a device download or buffer arbitrary amounts; resuming by offset keeps a multi-gigabyte train from restarting on a dropped link. Staging memory rather than a staging file keeps the type allocation-free and leaves the choice of backing (anonymous memory, a mapped data-volume file) to the service.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2109, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
