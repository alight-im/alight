import DocKit

/// Conceptual documentation for USB4 device-ROM identity evidence: how the
/// connection manager reads it, why validation is all-or-nothing, and how it
/// changes PCIe tunnel approval without making a port position meaningful.
@DocPage(title: "USB4 DROM identity", path: "tarwin/drivers/usb4-drom-identity")
enum Usb4DromIdentityDocumentation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        USB4 PCIe tunnel approval is a security decision about a device, never about the socket the device happened to use. A route string is only the fabric position at one instant: unplugging and replugging the same dock elsewhere changes it, while a different device can appear later at the old one. Tarwin therefore binds approval evidence to the router's stable UID and to validated device-ROM product identity when the router proves it. The port remains useful for operation and diagnostics, but it is not the identity.
        """#)

        DocText("Router operations are configuration-space transactions").docHeading(1).tocID("operations")

        DocText(#"""
        Native USB4 router operations are not another control-packet type. They are a serialized transaction in the target router configuration space: operation metadata in ROUTER_CS_25, input or output data in the sixteen-dword buffer beginning at ROUTER_CS_9, and the opcode with operation-valid set in ROUTER_CS_26. The router clears operation-valid when the transaction is complete. The same dword then distinguishes operation-not-supported from an operation-specific nonzero status, because those are different facts: the first is a legitimate capability boundary, while the second is failure evidence from a router that claims the operation.
        """#)

        DocText(#"""
        Completion polling is bounded. A router that accepts an operation and never clears operation-valid does not make fabric enumeration unbounded; the operation times out and no DROM evidence is produced. This is fail-closed in the correct direction: the machine can still use configuration-space vendor and device evidence, but it never treats partial or absent ROM output as product identity.
        """#)

        DocText("Byte alignment is part of the wire contract").docHeading(1).tocID("alignment")

        DocText(#"""
        DROM_READ addresses dwords and returns at most sixteen of them, while the ROM format is a byte format. The driver performs alignment once at the boundary: each operation names a dword-aligned base, unneeded leading and trailing bytes are discarded, and data-buffer dwords are serialized least-significant byte first as the router data buffer architecture defines. Reads larger than one operation are chunked, but repeated bounded reads cost the same number of fabric accesses however many reads came before; there is no cache scan or history-dependent behaviour.
        """#)

        DocText("Validation is all-or-nothing").docHeading(1).tocID("validation")

        DocText(#"""
        A DROM image is identity evidence only as a whole. The UID has its own CRC-8; everything from the revision byte through the end of the entries is covered by CRC32C; the length's reserved bits must be zero; and the declared terminal byte must be exactly the image's terminal byte. Entries are then walked without overrun. The vendor and product strings must be printable ASCII, the product descriptor must have its complete wire shape, and port entries must fit the layout they claim. Unknown well-formed generic entries are allowed because the format is extensible, but they carry no approval meaning.
        """#)

        DocText(#"""
        This discipline matters because partial parsing is not neutral. A corrupted image may still contain a plausible vendor string by accident. Tarwin does not salvage such strings: one checksum or boundary failure makes the entire DROM absent as identity evidence. The topology records why evidence was rejected separately from legitimate absence, so diagnostics can distinguish a router without DROM support from a router whose ROM could not be trusted.
        """#)

        DocText("What approval receives").docHeading(1).tocID("approval")

        DocText(#"""
        Enumeration reads the stable UID in the same router configuration-space access as the rest of the router record, then reads DROM once for each device router. Approval receives a single `Usb4DeviceIdentity`: silicon vendor and device IDs, the UID when the router answered it, and validated vendor name, product name, USB product vendor/product IDs and revision evidence when a DROM proved them. The policy service can therefore remember or present the device itself. A router with no DROM is not invented into a richer identity; it simply offers the smaller configuration-space identity. A corrupt DROM is likewise not an upgrade or downgrade opportunity, only missing optional evidence with explicit failure state.
        """#)

        DocText(#"""
        Hot-plug preserves the same rule. A plug rescans only the subtree that appeared and reads that subtree's identity evidence; an unplug forgets pending approval with the departing subtree. A replacement at the same port is asked as a new device even if its route string is identical, because route reuse is exactly the ambiguity UID and DROM evidence exist to remove.
        """#)
    }
}
