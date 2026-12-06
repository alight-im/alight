import DocKit

/// Conceptual guide to the device-tree overlay contract at staged handoff:
/// how authenticated boot-set members become the flattened tree the kernel
/// receives in emulator bring-up.
@DocPage(title: "Device-tree overlay staging", path: "tarwin/image/device-tree-overlay-staging")
enum DeviceTreeOverlayStagingGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        On device-tree platforms a boot set can carry platform overlays in its fixed `dtoverlays/` namespace. Those members are authenticated boot-set content, not files the boot chain may scan opportunistically. Tarboot canonicalizes the platform tree into overlay-capable backing and applies every digest-proved overlay in inventory application order before the kernel handoff. `tarwin-image-stage` now reproduces exactly that behavior for a sparse emulator image, so a staged boot is evidence for the machine tarboot would produce rather than for an unmerged tree no production boot chain hands over.
        """#)

        DocText("Authenticated extents").docHeading(1).tocID("authenticated-extents")

        DocText(#"""
        `BootSetVerification` publishes `deviceTreeOverlayExtents` beside the inventory count. Each range names one archive member the inventory has already structure-checked and digest-proved, in canonical application order. The ranges are evidence references, not independent authority: they are meaningful only against the exact archive bytes whose whole-archive digest the same verification reports. This is the boundary that lets staging consume overlay authority without performing a second, weaker archive scan.
        """#)

        DocText(#"""
        The staging merge deliberately has no fallback path. An extent outside the archive, an incomplete byte-source read, a malformed platform tree or any overlay refusal makes the whole handoff construction fail. A partially merged tree is never published, because partial device state would let one missing or malformed overlay silently become machine configuration.
        """#)

        DocText("Production parity").docHeading(1).tocID("production-parity")

        DocText(#"""
        The host staging operation uses tarboot's own primitives and bounds: `openDeviceTree` canonicalizes the platform tree into storage sized with the fixed 64 KiB overlay growth room, `applyDeviceTreeOverlay` applies each member in order through the fixed overlay scratch, and `deviceTreeByteCount` names the exact merged tree. A member larger than tarboot's fixed scratch is the production `scratchTooSmall` refusal before staging allocates the unbounded member bytes.
        """#)

        DocText(#"""
        The staged image writes only the merged tree's exact bytes as tree content but reserves the canonical backing extent, including unused growth room, in the handoff layout and memory map. The unused tail is owned padding, never usable memory and never part of the tree byte count. Thus boot information, sparse-image contents and memory-map ownership describe one bounded object.
        """#)

        DocText("Failure evidence").docHeading(1).tocID("failure-evidence")

        DocText(#"""
        `StagedDeviceTreeOverlayRejection` names the application-order index of a failed overlay and preserves tarboot's exact refusal cause. That distinction matters operationally: `targetMissing`, protected-target and fixup failures describe the overlay content, while an invalid extent or unreadable archive read describes misuse or loss of the authenticated evidence itself. Automation can therefore report which verified member broke composition without parsing prose or guessing from a generic staging failure.
        """#)

        DocText(#"""
        A boot set with no overlays is not a bypass around canonicalization. Staging still opens the platform tree through the same production operation, so malformed trees are refused before they can be dressed as a bootable handoff. Overlay count is behavior of the archive; canonical well-formedness is behavior of every device-tree handoff.
        """#)

        DocText(#"""
        A resident device-tree root outside the sparse image is not writable staging storage. When a verified boot set carries overlays, `tarwin-image-stage` therefore refuses the resident-tree form instead of silently publishing the unmerged tree. The overlay-capable staged handoff is the copied `--device-tree` form, whose backing the tool owns and can merge before layout.
        """#)
    }
}
