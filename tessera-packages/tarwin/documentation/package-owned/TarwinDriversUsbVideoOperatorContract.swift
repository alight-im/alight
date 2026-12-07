import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/usb-video/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "usb-video", path: "tarwin/drivers/usb-video/operator-contract")
enum TarwinDriversUsbVideoOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The generic USB video class driver (DeviceKit.md sections 6.4 and 12.5; USB
        Video Class 1.0, 1.1 and 1.5) and the `Camera` family it offers.

        - `CameraDevice` is the family: a camera's description (its modes: pixel
          format, size and frame intervals; its controls with their ranges; whether
          it has a button, whether it captures stills), the requests and events of
          its stream (`Wire.swift`: configure, start, stop, close, set a control,
          capture a still; replies, controls the
          camera changed itself, the button, unasked stops) and the frame buffer
          the driver and the camera service share (`Buffer.swift`): a round of
          slots the driver writes whole frames into, each with its number and the
          monotonic time it arrived, read by the client without a copy through the
          driver and without a lock.
        - `UsbVideo` is the driver. `UsbVideoFunction` reads a function out of the
          configuration descriptor: the VideoControl interface's terminals and
          units, and each VideoStreaming interface's formats, frames and settings.
          The uncompressed layouts served are YUY2, UYVY, NV12, I420, YV12 and
          8-bit monochrome; the compressed ones are MJPEG and frame-based H.264,
          HEVC, VP8 and VP9. Both GUID spellings of 8-bit monochrome, and the
          damaged GUID tail Apple iSight cameras put on YUY2, name the layouts
          they are. The path to a stream carries its camera terminal and
          processing unit. `UsbVideoDriver` runs it over a `UsbDevice` ring
          session: it reads which controls the camera has and their ranges,
          negotiates a format with the probe and commit controls, selects the
          smallest isochronous setting that carries the agreed payload (or reads
          the bulk endpoint), and assembles frames from payloads by their headers.
          Only whole frames are delivered: one that lost a payload, that the camera
          marked as wrong, or that has not the bytes its format says is dropped
          and counted, and the next one still arrives. A camera that stamps its
          payloads (the presentation time and source clock reference of the
          payload headers) has its frames timed as they were captured: the
          reference is the camera's clock read as the frame's first bytes went on
          the bus, so the capture is that clock reference's arrival less the
          ticks between the two stamps, in the units dwClockFrequency names. A
          frame whose stamps are absent or a second or more apart is timed as its
          first bytes arrive, as every frame of a camera that does not stamp is.
          Changes the camera reports on its status endpoint (a privacy shutter, a
          control it adjusts itself, its button) are read back and told to the
          client. Absolute pan and tilt are separate `Camera` controls in arc
          seconds, as the family exposes them, while the class carries them as one
          eight-byte pair: setting either carries the other's current value unchanged.
          A camera whose streaming interface has the class's still image trigger
          control captures stills (`captureStill` while the stream runs): the
          driver negotiates the still's shape through the still probe and commit
          controls, triggers one capture, and the still comes as a frame of the
          running stream whose payloads carry the still image mark (the class's
          method 2), in the stream's own format and size, answered with its
          number in the buffer. A still the bus loses fails its capture; one the
          camera never sends fails with whatever ends the stream.
        - `UsbVideoNodeDriver` is the DeviceKit driver around it (`NodeDriver.swift`),
          bound to the node of the function's VideoControl interface. It opens the
          `UsbDevice` session on that node (refusing a node that does not reach the
          function's streaming interfaces), takes the session's and the streams'
          memory from its process (`UsbVideoEnvironment`), brings the function up
          within a budget, then publishes one child node for each stream and
          registers `Camera` on it. Clients are woken for replies, events and
          frames, never polled. Suspend takes the transfers off the bus and resume
          puts them back with the stream as it was; a camera that is unplugged or
          given up has its node unpublished and its endpoint answers with an
          error; stop closes the session and gives everything back.
        - `UsbVideoSimulation` is a camera for tests, written from the class
          specification: uncompressed, MJPEG and frame-based H.264 frames over
          isochronous settings or a bulk endpoint, in any of the three revisions,
          with controls, a
          status endpoint, still image capture into the video stream and frames
          that go wrong on request. It checks the
          negotiation, the setting chosen and every control request against the
          class rules.
        """#)

        DocText("Tests").docHeading(1).tocID("tests")

        DocMarkdown(#"""
        ```
        nice -n 10 swift test -j 2 --filter UsbVideoTests
        ```

        `ScaleTests` is the benchmark: a stream runs for a long stretch of bus time
        and a late frame costs what an early one did, over isochronous and over
        bulk transfers.
        """#)

        DocText("Not written").docHeading(1).tocID("not-written")

        DocMarkdown(#"""
        - A conformer of `UsbVideoEnvironment` over the driver runtime, which does
          not exist yet.
        - Stream-based formats (the payload formats of their own that are not
          frame-based), still capture over a dedicated pipe and stills of their
          own format and size (method 1, and shapes other than the stream's in
          method 2), extension units, and the controls
          `CameraControl` does not name: the relative and momentary controls, the
          digital window and the region of interest.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
