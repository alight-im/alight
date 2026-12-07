import DocKit

/// DocKit conversion of `NET-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-090 — A link's on-link prefixes and default gateways are EthernetRouteTable…", path: "tarwin/decisions/net/net-090-a-link-s-on-link-prefixes-and-default-a99aa6a0")
enum DecisionNET090ALinkSOnLinkPrefixesA99AA6A0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A link's on-link prefixes and default gateways are `EthernetRouteTable` (`tarwin-net/Sources/TarwinNet/EthernetRoutes.swift`, compiled by `check-kernel-profile.sh`) in words the owner supplies: exact prefixes are entries of the shared keyed `FlowTable`, each slot carries a declaration reference count, per-length counts and length bitmaps make lookup probe only installed lengths longest first, and the two gateways are inline addresses behind valid bits. A prefix is accepted only in canonical form, a duplicate declaration shares one entry, removal of the last declaration deletes it, gateway admission keeps the link's usable-unicast rule, and a full table refuses without changing it. `EthernetLink` is now only the hosted owner of the table's words, with an optional composition-supplied index key; a kernel composition sizes the table once and uses it directly. `tests/TarwinNetTests/EthernetRoutes.swift` covers longest-prefix selection, duplicate references, invalid and noncanonical spellings, gateway validation and capacity, and measures lookup with 2 and 2001 installed routes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 makes next-hop choice part of the kernel interface path, while the kernel profile (AC-008, NET-036) allows no dictionary or sorted array. The hosted link kept prefix references in a Swift dictionary and their lengths in arrays, so route mutation depended on hosted storage and was not expressible in the kernel image. A keyed exact-prefix index keeps input cost independent of unrelated routes: probing the installed lengths is bounded by the address width, not by how many prefixes share those lengths. Keeping duplicate declarations as references preserves the established configuration semantics rather than redefining repeated prefix installation as replacement or refusal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1990, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
