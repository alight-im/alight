import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/usb-dfu/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "UsbDfu", path: "tarwin/drivers/usb-dfu/operator-contract")
enum TarwinDriversUsbDfuOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The USB Device Firmware Upgrade class driver (USB DFU 1.1) and the
        `FirmwareUpdate` family it registers (DeviceKit.md sections 15 and 17.4):
        the path by which the update service replaces firmware a USB device stores
        in itself.
        """#)

        DocText("Targets").docHeading(1).tocID("targets")

        DocMarkdown(#"""
        - `FirmwareUpdateDevice`: the `FirmwareUpdate` family. One endpoint is one
          update path of one device: `description` (path, mode, the device's
          identity and what it can do), `state()`, `prepare()` (a device running
          its firmware enters its update mode), `beginWrite`/`write` (an image of a
          stated length, given in pieces the endpoint takes as it has room),
          `beginRead`/`read`, and `cancel()`. Nothing waits: the driver signals the
          client when the state moved. The family is defined here, beside its first
          driver; UEFI capsule, NVMe and vendor paths implement the same endpoint.
        - `UsbDfu`: `UsbDfuFunction` reads a DFU interface (class 0xFE, subclass 1)
          and its functional descriptor from a configuration; `UsbDfuDriver` drives
          it over a `UsbDevice` ring session without ever waiting; and
          `UsbDfuNodeDriver` is the DeviceKit driver of the interface's node.
        - `UsbDfuSimulation`: `SimulatedDfuDevice`, a device for tests written from
          the class specification's state diagram, which records every breach of
          the class rules by the host.
        """#)

        DocText("How an update runs").docHeading(1).tocID("how-an-update-runs")

        DocMarkdown(#"""
        A device running its firmware offers a run-time DFU interface. `prepare()`
        sends DFU_DETACH and, unless the device says it detaches by itself, asks
        the USB host to reset it (ring operation `reset`). The device leaves the
        bus and what answers afterwards is another node, in update mode, with a
        driver instance of its own; the update service finds it by the port it
        is on.

        In update mode `beginWrite(target:bytes:)` selects the memory (one
        alternate setting each) and `write` hands the image over. The driver sends
        blocks of the device's transfer size, asks after each how it went
        (DFU_GETSTATUS), and leaves the device alone for as long as it says it is
        busy. When the stated length is through, the empty block that ends the
        image follows and the device makes the image its own. A device that
        survives that (`manifestationTolerant`) ends at `written(restarts: false)`;
        any other is reset and ends at `written(restarts: true)`, which is still
        read from the endpoint after the device left.

        A device that refuses reports its own status code (`failed(.device)`), and
        the driver brings it back to where it takes an image again (DFU_CLRSTATUS,
        DFU_ABORT). The same is done at start for a device another process left in
        the middle of something. `cancel()` works until the image is whole; a
        commit is not interrupted, and neither is an update by a suspend (refused)
        or an announced removal.
        """#)

        DocText("Cost").docHeading(1).tocID("cost")

        DocMarkdown(#"""
        One block is one control transfer and one status request, whatever the
        image's length: `ScaleTests` measures the controller accesses and turns
        per block at the start and at the end of a 4 MiB image, and the same for
        reading. The driver holds a bounded part of the image
        (`UsbDfuConfiguration.bufferBytes`) in either direction.
        """#)

        DocText("Tests").docHeading(1).tocID("tests")

        DocMarkdown(#"""
        `nice -n 10 swift test -j 2 --filter UsbDfuTests`
        """#)

        // tarwin-operator-conversion-source-end
    }
}
