import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/usb-audio/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "usb-audio", path: "tarwin/drivers/usb-audio/operator-contract")
enum TarwinDriversUsbAudioOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The generic USB audio class driver (DeviceKit.md sections 6.4 and 13.1; USB
        Audio 1.0 and 2.0) and the `Audio` family it offers.

        - `AudioDevice` is the family: an endpoint's description (direction, kind,
          formats, rates, channel layout, volume range, mute, jack reporting), the
          requests and events of its stream (`Wire.swift`: configure, start, stop,
          close, volume, mute; replies, hardware control changes, jack changes,
          unasked stops) and the sample buffer the driver and the audio service
          share (`Buffer.swift`), in whose header the driver reports the hardware
          position with its monotonic time.
        - `UsbAudio` is the driver. `UsbAudioFunction` reads a function out of the
          configuration descriptor: the AudioControl interface's terminals, units
          and clocks, and each AudioStreaming interface's settings, with the path
          from a stream's USB terminal to the speaker or microphone at its other
          end and the feature or mixer controls on the way. Selector units are walked through
          rather than stopping the path: the stream names the pin its terminal
          enters on (`UsbAudioSelection`), as revision 2's clock selectors name
          the pin that reaches the stream's clock, because a stream whose
          selectors stand on another input is not heard. `UsbAudioDriver` runs it over a
          `UsbDevice` ring session: it reads the clock's rates and the controls'
          ranges, switches every selector on each stream's path to the stream's
          pin before the endpoints are published (a device that refuses still
          comes up: nothing the host does next would be heard either), then for
          each stream selects the setting, sets the rate (the
          clock source in revision 2, the endpoint in revision 1) and moves frames
          between the shared buffer and isochronous transfers. Type I settings of
          signed PCM from one to four bytes a sample, unsigned PCM8 and 32-bit
          float are served. Playback packets
          carry the rate's frames with the fraction carried over, what an
          asynchronous device asks for on its feedback endpoint, or the frame
          counts the device sends on an implicit-feedback input endpoint, in the
          order they arrive. The position is
          the count of frames in completed transfers, stamped from the
          controller's frame counter carried to the monotonic clock, at least once
          a period. Changes the device reports on its status endpoint (a volume
          wheel, a jack) are read back and told to the client.
        - `UsbAudioNodeDriver` is the DeviceKit driver around it (`NodeDriver.swift`),
          bound to the node of the function's AudioControl interface. It opens the
          `UsbDevice` session on that node (refusing a node that does not reach the
          function's streaming interfaces), takes the session's and the streams'
          memory from its process (`UsbAudioEnvironment`), brings the function up
          within a budget, then publishes one child node for each stream and
          registers `Audio` on it. Clients are woken for replies, events and
          elapsed periods, never polled. Suspend takes the transfers off the bus
          and resume puts them back with the streams as they were; a device that
          is unplugged or given up has its nodes unpublished and its endpoints
          answer with an error; stop closes the session and gives everything back.
        - `UsbAudioSimulation` is a headset for tests, written from the class
          specifications: stereo playback and mono capture in either revision,
          adaptive or on its own clock with an explicit or implicit feedback
          endpoint, optionally behind a selector unit that powers up on its other
          input, a clock selector, and a mixer whose matrix carries the playback
          volume while the feature unit carries mute. The selectors take what the
          host selects and answer what they stand on; the mixer answers its
          matrix-control addresses exactly. It checks packet sizes, rates and requests
          against the class rules.
        """#)

        DocText("Tests").docHeading(1).tocID("tests")

        DocMarkdown(#"""
        ```
        nice -n 10 swift test -j 2 --filter UsbAudioTests
        ```

        `ScaleTests` and the last test of `NodeDriverTests` are the benchmarks: both
        streams run for a long stretch of bus time, a late second costs what an
        early one did, and through the node driver each client is woken once a
        period however long the streams have run.
        """#)

        DocText("Not written").docHeading(1).tocID("not-written")

        DocMarkdown(#"""
        - A conformer of `UsbAudioEnvironment` over the driver runtime, which does
          not exist yet.
        - Revision 3, compressed formats, DSP offload (13.1 item 3).
        """#)

        // tarwin-operator-conversion-source-end
    }
}
