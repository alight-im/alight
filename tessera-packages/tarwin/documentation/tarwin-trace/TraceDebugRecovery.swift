import DocKit

/// Panic recovery, kernel dumps and debugger transport design.
@DocPage(title: "Panic recovery, dumps and remote debugging", path: "tarwin/trace/debug-recovery")
enum TraceDebugRecovery {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Tarwin's failure path is built around evidence first and machine control second. A panic or fatal fault captures and commits evidence before a mirror writer, debugger announcement, firmware error store or reset can destroy volatile state. Kernel dumps and remote debugging use fixed composition state and polled devices because interrupts, allocators and ordinary drivers cannot be assumed to work on a stopped machine.
    """#)

    DocText("Panic capture and recovery").docHeading(1).tocID("panic-recovery")

    DocText(#"""
    Panic capture is orchestrated: the panicking CPU stops sibling CPUs, reads their stopped state, serializes the cause and per-CPU evidence, commits the RAM record and only then mirrors or resets. Capture on one CPU must not skip evidence merely because a sibling was offline; offline and unresponsive states are explicit in the record. Validation is streaming so recovery can prove a record without allocating memory proportional to it.
    """#)

    DocText(#"""
    Recovery distinguishes panic evidence from ordinary boots. Before export or clear it proves the canonical shape, checksum, dense CPU evidence and newest untruncated log-tail panic cause. A corrupt record is preserved as corrupt evidence where the platform permits; it is not interpreted by skipping to a valid-looking suffix. Firmware error-store and warm-reset paths are platform capabilities composed after RAM evidence exists, not substitutes for that evidence.
    """#)

    DocText("Kernel dumps").docHeading(1).tocID("kernel-dumps")

    DocText(#"""
    A kernel dump uses a commit-last container and a physical memory map. Writers are bounded and polled: NVMe, UFS, virtio-blk and directly attached USB mass-storage boot devices consume fixed work areas, validate geometry before writing, and fail closed if a device or medium cannot accept the complete evidence; network dump writers carry the same bounded fail-closed evidence over their transport rather than becoming a second format. `tarwin-dump-inspect` independently validates and summarizes dump images so inspection does not depend on the writer's private assumptions.
    """#)

    DocText(#"""
    Device-specific stopped-machine state machines stay below the debug image's layering boundary. `TarwinDebugImage` composes them through one `PolledBlockDevice` contract: NVMe, UFS, virtio-blk and USB mass storage are panic-path writers beside the dump planner rather than dependencies on their running user-space driver services. That boundary carries register access, the reserved work area, partition geometry and bounded waits exactly. USB support is deliberately the direct root-port Bulk-Only boot-device case; hubs, UAS and multi-device topology stay out of the panic path, and the debug image does not create a second runtime USB enumeration or storage policy.

    UFS link bring-up is likewise evidence-oriented rather than controller folklore. The writer performs the standard reset, link start-up, capability readback, lane/gear/termination programming and power-mode change itself. A controller that needs proprietary programming supplies one bounded `PolledUfsLink.vendorSetup` callback at the four fixed composition phases; a missing or failing required setup means no dump bytes are written, never a silent partial-link fallback. Controllers without vendor programming use exactly the same standard sequence with no callback.
    """#)

    DocText("Remote debugging").docHeading(1).tocID("remote-debugging")

    DocText(#"""
    The debugger implements the GDB remote serial protocol with exact packet checksums, binary memory escaping, no-acknowledgement mode, target XML, memory maps, register access, software breakpoints, continue/step and asynchronous stop replies. `vCont` operations are validated before the machine moves; an invalid operation changes no machine state. Memory writes that cross a forbidden memory-map region are rejected before any byte changes.
    """#)

    DocText(#"""
    Network debugging separates TCP endpoint state, packet scratch, output stream, remote-protocol state and the polled network device. One bounded poll receives at most one frame, handles retransmission and output, and abandons the debugger stream on transport failure rather than leaving a half-usable connection. Interrupt bytes never stop CPUs inside protocol parsing: they request the architecture-owned all-CPU stop, whose result is published afterward.
    """#)

    DocText("Debug-image trust").docHeading(1).tocID("debug-image-trust")

    DocText(#"""
    A debug image is powerful enough to inspect and mutate the machine, so it is not merely another boot option. Connection requires verified debug state, exclusive-transport rules are explicit, and release images are expected to exclude the stub at image-composition time. The package provides protocol-correct machinery and fail-closed transport composition; the release exclusion itself belongs to the image policy that owns what is linked.
    """#)
  }
}
