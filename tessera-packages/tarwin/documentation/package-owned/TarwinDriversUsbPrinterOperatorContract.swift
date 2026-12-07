import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/usb-printer/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "UsbPrinter", path: "tarwin/drivers/usb-printer/operator-contract")
enum TarwinDriversUsbPrinterOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The generic driver for USB printers (DeviceKit.md 10.2, section 15
        `Printer`): IPP over USB, the printer class's interface protocol 4, which
        every driverless printer made in the last decade has. The driver carries
        bytes; the HTTP and IPP that travel in them are the print service's.
        Decisions PD-098 to PD-104 record what the specifications leave open.

        - `PrinterDevice` (its own target) is the `Printer` family as a driver
          registers it: `PrinterChannelDescription` with the printer's
          `PrinterIdentity` (its IEEE 1284 device ID, parsed), `PrinterChannelState`
          with its counters, the `PrinterChannelEndpoint` control interface (state,
          port status, abort), and the stream wire both sides of the channel's ring
          pair speak (`PrinterRequest`, `PrinterEvent`): bytes inline in the
          records, drain as a tagged request with a reply, and port status, bytes
          that did not reach the printer and the restart after an abort as events.
        - `UsbPrinterFunction` is one IPP over USB interface as the configuration
          descriptor describes it: the interface, the setting that has protocol 4
          and a bulk endpoint each way, and that pair. It also reads the device ID
          out of what a printer answers, whichever way its length was written.
        - `UsbPrinterDriver` is the driver of one channel. It holds the client end
          of a `UsbDevice` ring session (`drivers/usb`, `UsbDeviceRing`) scoped to
          the interface and serves the driver end of the channel's ring pair.
          `start()` brings the channel up (setting selected, device ID read);
          `service()` is one turn of its loop, to be called when either ring has
          news; it never waits. Bytes are held back, never dropped: a client that
          does not read keeps the receive transfers off the bus, and a printer
          that does not take bytes keeps the client's records in its ring.
          `requestStatus()` reads the port status (paper, selected, fault) even
          while the printer takes no bytes. `abortExchange()` gives up the exchange
          under way: what waited either way is discarded, the transfers are taken
          off the bus, the printer's buffers are flushed with a soft reset, and the
          client reads `restarted` where the next exchange begins. `suspend` takes
          the transfers off the bus and `resume` puts them back, bytes that were
          under way first. A printer that resumes itself by remote wakeup is put
          back on the bus as soon as the USB core reports it, with bytes that
          waited while it slept following in order.
        - `UsbPrinterNodeDriver` is the DeviceKit driver of the interface's node:
          probe, start within a bring-up budget, the registered `Printer` endpoint,
          stop, suspend, resume and removal. The node is wake-capable when the
          printer's configuration advertises remote wakeup, and the driver declares
          the printer wake event.
        - `UsbPrinterSimulation` is a Swift model of such a printer for
          `UsbSimulation`'s controller: several channels, optionally behind an
          older setting and a scanner's interface; it checks every class request
          against the class's rules and can stall, hold its output, burst input and
          wake itself when its configuration advertises remote wakeup.

        The USB core's ring session (`drivers/usb`, `UsbDeviceRing`) lets an
        interface's driver send the printer class's GET_DEVICE_ID, whose index
        names the interface in its high byte.
        """#)

        DocText("Tests").docHeading(1).tocID("tests")

        DocMarkdown(#"""
        `tests/UsbPrinterTests`: the wire, descriptor and device ID parsing, the
        driver against the simulated printer on a simulated xHCI controller, the
        node driver, and `ScaleTests`, the benchmarks: bytes each way and aborts
        cost the same after millions of bytes and thousands of aborts as at the
        start.

            nice -n 10 swift test -j 2 --filter UsbPrinterTests.DriverTests
        """#)

        DocText("Not written").docHeading(1).tocID("not-written")

        DocMarkdown(#"""
        - The IPP over USB capabilities descriptor (type 0x21): it tells nothing
          the print service does not learn from the printer over IPP.
        - The older printer protocols (unidirectional, bidirectional, IEEE
          1284.4): they need a driver for each printer's language, which Tessera
          does not have; a printer without an IPP over USB setting gets no driver.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
