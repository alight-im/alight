import DocKit

@DocPage(title: "Device-tree overlay application", path: "tarwin/boot/device-tree-overlays")
enum DeviceTreeOverlaysDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Section 6.3 makes the platform's device-tree overlays part of the
    measured boot set. The boot package owns the merge engine: the
    platform's flattened tree is copied into loader memory with room to
    grow, and each overlay of the boot set is merged into that copy in
    member order before any image byte is written. An overlay that does not
    apply refuses the boot set, so the kernel never starts against a
    platform description fragments of which were silently dropped.
    """#)

    DocText("Validation before walking").docHeading(1).tocID("validation")
    DocText(#"""
    Every structure is validated before it is walked, so a walk never
    leaves its blob. The tree copy must be exactly what `openDeviceTree`
    wrote, meaning the overlay engine's own growth layout with its reservations,
    and the overlay must be a well-formed flattened tree in the format
    `dtc -@` writes, with `__fixups__`, `__local_fixups__` and
    `__symbols__` describing its references. Node nesting is bounded so the
    walks keep one offset per level in fixed storage, and scratch geometry
    is proven before the first copy byte because the merge must never run
    out of memory halfway through a machine-visible mutation.
    """#)

    DocText("The merge sequence").docHeading(1).tocID("merge")
    DocText(#"""
    The overlay is copied into scratch and merged in a fixed order: local
    phandles are adjusted beyond the tree's largest existing phandle so no
    node identity aliases, local references follow the same adjustment,
    symbolic references resolve against the tree's own labels, a reference
    to a label the tree does not define is exact refusal evidence rather
    than a dangling pointer, and only then do the fragments merge into the
    named nodes. Symbols the overlay exports merge last, so a fragment of
    one overlay can reference nodes an earlier overlay added, in the boot
    set's member order. Every refusal is exact: malformed structure,
    insufficient scratch, a fixup naming what the overlay does not have and
    phandle-range exhaustion are distinct public evidence because a boot
    stopped here must be diagnosable from its refusal alone.
    """#)

    DocText("Where the engine applies").docHeading(1).tocID("scope")
    DocText(#"""
    On the raw SoC payload the chain copies the platform tree into its
    arena and merges every overlay in member order before the kernel image
    is written; the measured boot set's overlay inventory is at most
    sixteen `dtoverlays/` members, validated in load order. Under UEFI the
    platform description is ACPI, so a firmware-published device tree is
    passed through unchanged while overlays are authenticated and measured
    but not applied, the boot population's exact evidence of which
    description the machine actually runs.
    """#)
  }
}
