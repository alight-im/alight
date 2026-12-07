import DocKit

/// DocKit conversion of `FZ-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-034 — The power-wakelocks target fuzzes one WakeLocks table as an operation lattice rather…", path: "tarwin/decisions/fz/fz-034-the-power-wakelocks-target-fuzzes-one-wakelocks-table-eb9c9cd0")
enum DecisionFZ034ThePowerWakelocksTargetFuzzesOneEB9C9CD0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `power-wakelocks` target fuzzes one `WakeLocks` table as an operation lattice rather than random bytes alone: a shape selects a valid capacity and bucket count (or the deliberately non-power-of-two bucket count), and up to 32 twelve-byte operations select acquisition, final release, revocation, expiry, holder and state queries, sleep-admission probes and paged holder reads. Arguments are normalized into meaningful classes (authority or none, zero or live processes, CPU and non-CPU kinds, absent, zero, near and far deadlines, system and extreme device scopes, valid and overlong reasons, live, terminal, released, zero, fabricated and bit-corrupted identifiers). An independent model of section 26.2 decides what each operation must do and is advanced only by the operation's externally visible result; after every operation the implementation's counts, next expiry, active holder list, object state, sleep admission and pagination must equal that model exactly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.2 requires attributed wake locks and network/system wake behavior, while section 34.1 requires negative power coverage, but neither specifies a malformed-input encoding. Pure bytes almost never reach lifetime transitions deep enough to test expiry and revocation; normalization keeps mutations inside meaningful object states while the fabricated identifiers, invalid authority and malformed reasons remain negative gates. Exact comparison is appropriate because the table's public contract fixes which assertions hold power and which terminal objects remain queryable. Construction corruption is limited to the documented bucket-shape contract: slot memory is caller-pinned composition state, not input a kernel operation can receive. Tests `PowerWakeFuzzTests`; target `tarwin-fuzz --target power-wakelocks`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2742, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
