import DocKit

/// DocKit conversion of `PD-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-034 — ACPI changes after boot are followed by the platform package (ACPIPlatform), not guessed by rescanning.", path: "tarwin/decisions/pd/pd-034-acpi-changes-after-boot-are-followed-by-the-2ee8e314")
enum DecisionPD034AcpiChangesAfterBootAreFollowed2EE8E314 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI changes after boot are followed by the platform package (`ACPIPlatform`), not guessed by rescanning. `Notify` on a device, processor or thermal zone is queued by the interpreter (256 entries; past that the queue is marked lossy and the whole namespace is looked at once). Values 0, 1 and 4 (bus check, device check, device check light) re-enumerate the notified object's subtree only, once per object per round (starting at the outermost ancestor device that was not present when last seen, since nothing exists below an absent device), and the result is compared with the inventory: removals are reported deepest first, then arrivals and changed descriptions parent first, then `_ADR`-only devices. Value 2 is reported as wake, 3 as an eject request, anything else as a device-specific notification; none of them changes the inventory. `eject` evaluates `_EJ0(1)` and looks again. Notifications raised while following are followed too, for at most 8 rounds. A device that was absent and is present again, and everything below it, has `_INI` run again; `\_SB._INI` runs once. A handler that fails is still followed. The inventory is updated in place and no longer keeps firmware order once it has changed. `Load` and `LoadTable` return Ones or Zero (ACPI 6.4), accept any signature whose length and checksum hold, load at the root or at LoadTable's RootPath, and are charged to the step budget and nesting bound of the evaluation that asked; a block that fails leaves what it had defined and firmware is told Zero. Tables for `LoadTable` and `DataTableRegion` come from `AMLHost.table`; a data table region over a table the host does not hold exists and refuses every access, and all data table regions refuse writes. `Unload` is not carried out. `Match` converts each package element to the kind of the value it is matched against, as ACPICA does, and an element that cannot be converted does not match.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §19.1 has the registry report hot-plug and removal and DeviceKit.md §10.4 has drivers matched on firmware descriptions, but neither says how an ACPI machine learns of a change; ACPI 6.4 §5.6.6 defines exactly these notification values. Looking only where firmware pointed keeps one dock arriving independent of the size of the machine (benchmarked). The registry stays the owner of devices (PD-030), so changes are reported, and `PlatformNode.description(for:stableIdentity:)` binds an arrival under the rules of `bind`. Unload has no users in shipped firmware and ACPICA does not carry it out either; refusing it loudly is safer than removing objects methods may be running in. Results are checked against ACPICA's `acpiexec` where it is installed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2349, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
