import DocKit

/// DocKit conversion of `NET-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-049 — An interface in the kernel profile is two things.", path: "tarwin/decisions/net/net-049-an-interface-in-the-kernel-profile-is-two-0bbdf217")
enum DecisionNET049AnInterfaceInTheKernelProfile0BBDF217 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An interface in the kernel profile is two things. `InterfaceRegistration` is an inline value: index, kind, MTU range, queue count, offloads, epoch, link, speed, counters, the RSS key, the hardware address as a `LinkAddress` (nil on loopback), the number of entries in the driver's indirection table (the owner holds the table and passes it to `rssLanes(formatting:indirection:capacity:)`, which refuses any other table), and the name as an `InterfaceName`, UTF-8 held inline and at most 32 bytes. `InterfaceAddressList` holds the assigned addresses in words the owner supplies (`storageWords(limit:)`), dense and in assignment order, at most 64 per interface; an `InterfaceAddress` holds a `NetAddress`. `NetInterface`, with array names, addresses and indirection table, is their array form in `LegacyArrayForms.swift`; it now refuses a name longer than 32 bytes and an address limit above 64. `NetInterface.swift` joins `check-kernel-profile.sh`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The registration held four arrays (name, hardware address, addresses, indirection table), so an interface was not a kernel-profile value and nothing built on it could be converted. Section 21.4 does not bound an interface's name or its addresses. 32 bytes is twice the longest name Linux and the BSDs allow, and BindToInterface compares the exact bytes, so a fixed inline value is enough. Addresses are per interface and assigned by the network service (static, DHCP, SLAAC with temporary addresses), a handful; a fixed bound of 64 makes every list operation a pass over at most 64 five-word records, independent of traffic, endpoints and other interfaces, which `tests/TarwinNetTests/InterfaceAddressList.swift` measures at one address and at the bound and checks against a plain model. A dense list keeps assignment order, which source selection depends on, and lets two lists be compared by their words.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1952, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
