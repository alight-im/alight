import DocKit

/// DocKit conversion of `FZ-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-026 — The migration harness (tvmm-migration) is the hostile other end of both migration streams.", path: "tarwin/decisions/fz/fz-026-the-migration-harness-tvmm-migration-is-the-hostile-805ccf79")
enum DecisionFZ026TheMigrationHarnessTvmmMigrationIs805CCF79 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The migration harness (`tvmm-migration`) is the hostile other end of both migration streams. An input is a machine shape (page size, memory pages, CPUs, required devices, epoch) and a script of operations against one memory receiver and one stopped-state receiver that live for the whole execution, so a refusal is judged by what the receiver does next. Each frame is offered through one of four transports (values, exact bytes, a stream with bytes after it, a sealed envelope) and each is judged by a reader and writer of the `TVMM`, `TVMS` and `TVMA` bytes written from VM-024, never by tvmm's own encoder: tampering happens on the reference's bytes and the reference names the one reason they are unsound. Envelope tags are computed by the harness's own SHA-256 and HMAC, which a test holds to the FIPS 180-4 and RFC 4231 examples. Page and state contents are a function of page number, object and generation, so a write is right or wrong where it lands. The source side is judged the same way: runs of a dirty bitmap by a reference walk of its bits, emitted frames by the reference reader, and a failing page read, state read or transport at a chosen ordinal must end the emission there. One execution builds at most 4 MiB of payload; an operation beyond that is skipped and reported as its own behavior class, which keeps frames at and one byte over the 1 MiB limit reachable while an execution's cost stays bounded (about 600 executions a second, equal at short and long runs).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 and VM-024 make the migration peer the network: its bytes arrive before the destination trusts anything, and one accepted malformed frame is a write into a guest's memory or CPU state. Receivers that persist across operations are the only way to see the property that matters most, that a refused frame moves nothing. An oracle that used tvmm's encoder or its HMAC would agree with their defects.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        One receiver per operation: cannot see state left behind by a refusal. Random payloads compared through a log: cannot judge a page sent again in a later frame. Using tvmm's own digest for the tags: it is the code under test. No payload budget: a few inputs of 48 operations at the limit would take the cost of thousands.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2428, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
