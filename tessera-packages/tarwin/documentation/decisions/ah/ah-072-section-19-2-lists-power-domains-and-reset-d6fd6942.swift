import DocKit

/// DocKit conversion of `AH-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-072 — Section 19.2 lists power domains and reset lines among what the kernel assigns a…", path: "tarwin/decisions/ah/ah-072-section-19-2-lists-power-domains-and-reset-d6fd6942")
enum DecisionAH072Section192ListsPowerDomainsD6FD6942 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 19.2 lists power domains and reset lines among what the kernel assigns a driver, section 19.6 has the kernel sequence a device's power and reset, and section 26.3 turns domains off in suspend; nothing says what a hosted board's domains are, so a kernel's sequencing ran against no hardware in which a wrong order shows.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A board may have one `HostedPowerController` (`PlatformPower.swift`), a register block of 32-bit registers: an identification word (domain count, revision) and, per domain at 0x40 + 0x20 n, request (bit 0), state (0 up, 3 not), reset (bit 0 holds the line, writing bit 1 pulls it once), flags (requested, rising, waiting for the domain above), parent (all ones for none) and rise time in microseconds (rounded up). A domain is up once it is requested, the domain above is up, and its rise time has passed on the machine's counter since the later of the two; domains firmware left on are up at entry. A device placed behind a domain with `gate` answers only while the domain is up and its line is not held: otherwise loads read all ones and stores are dropped, both counted. Releasing a request takes the state of the devices in the domain and in requested domains below it at once (`.power`); a reset pull or a new hold takes the state of the powered domain's own devices (`.reset`). Accesses of another width read zero, store nothing and are counted. The device tree states the block as `tessera,hosted-power-controller` with `#power-domain-cells` and `#reset-cells` of 1 and each device's `power-domains` and `resets`; the hierarchy is read from the parent registers. The ACPI namespace states an operation region over the block and gives each such device `_PS0` (requests its domain chain, topmost first), `_PS3` (releases its own domain), `_PSC` (the state register) and `_RST` (a pull); the methods return at once and the kernel polls `_PSC`. ACPI tables are refused for a board where a device's domain is another device's or feeds another device's.
        """#)

        DocText("Additional implementation rationale").docHeading(1).tocID("additional-implementation-rationale")

        DocMarkdown(#"""
        Sequencing is testable only where a mistake has its hardware consequence: a register of a device that is not yet up reads all ones, a store before the rise is lost, and what a driver programmed is gone after a power cycle or reset. Timing on the machine counter keeps it deterministic under a manual counter. One specifier cell for both power and reset keeps the binding within what tarwin-device's firmware reader takes (`power-domains`, `resets`). Methods that only store and return need no AML `Sleep` or loop, so the kernel's interpreter subset suffices and waiting stays the kernel's (bounded by its own timeout). `_PS3` of one device must not take another's power, which per-device methods can guarantee only when no domain is shared, hence the refusal rather than a silent wrong table; the tree has no such limit because the kernel counts references there.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2080, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
