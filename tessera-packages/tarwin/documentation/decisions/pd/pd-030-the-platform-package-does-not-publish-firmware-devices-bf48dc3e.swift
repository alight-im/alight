import DocKit

/// DocKit conversion of `PD-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-030 — The platform package does not publish firmware devices as a bus driver: the kernel…", path: "tarwin/decisions/pd/pd-030-the-platform-package-does-not-publish-firmware-devices-bf48dc3e")
enum DecisionPD030ThePlatformPackageDoesNotPublishBF48DC3E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The platform package does not publish firmware devices as a bus driver: the kernel enumerates them and its registry is where their slots come from (§19.1), so a second set of nodes would have no slots. What the registry record lacks is the text DeviceKit matches on (`dt.compatible`, `acpi.hid`/`cid`/`uid`, model; DeviceKit.md §10.4, A.3), and `PlatformInventory.bind` supplies it per registry node. The join key is the stable identifier, derived by the caller's `stableIdentity` from the node's bus path written as the kernel writes it (`PlatformNode.busPath`: a device-tree path unchanged, an ACPI path with each name segment at four characters); nothing is joined by order or resemblance. A description is withheld, and reported, when the record grants a register aperture outside every memory block the description lists, more wired interrupts than it lists, or when two records or two paths share an identifier; a slot granting less than firmware lists is accepted. Described nodes without a record (kernel-owned, folded into a PCI function, unusable) are listed as unregistered and get no node.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §19.1 leaves the registry record without firmware strings and DeviceKit.md §10.4 requires them on the node; the specs do not say who joins the two.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2345, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
