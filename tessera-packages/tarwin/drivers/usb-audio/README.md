# usb-audio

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
  end and the feature unit on the way. `UsbAudioDriver` runs it over a
  `UsbDevice` ring session: it reads the clock's rates and the controls'
  ranges, then for each stream selects the setting, sets the rate (the
  clock source in revision 2, the endpoint in revision 1) and moves frames
  between the shared buffer and isochronous transfers. Playback packets
  carry the rate's frames with the fraction carried over, or what an
  asynchronous device asks for on its feedback endpoint. The position is
  the count of frames in completed transfers, stamped from the
  controller's frame counter carried to the monotonic clock, at least once
  a period. Changes the device reports on its status endpoint (a volume
  wheel, a jack) are read back and told to the client.
- `UsbAudioSimulation` is a headset for tests, written from the class
  specifications: stereo playback and mono capture in either revision,
  adaptive or on its own clock with a feedback endpoint. It checks packet
  sizes, rates and requests against the class rules.

## Tests

```
nice -n 10 swift test -j 2 --filter UsbAudioTests
```

`ScaleTests` is the benchmark: both streams run for most of a minute of
bus time and a late second costs what an early one did.

## Not written

- The DeviceKit node driver around `UsbAudioDriver` (probe, bring-up
  budget, endpoint registration, power transitions), as `usb-serial` has
  for its engine.
- Implicit feedback (an asynchronous playback endpoint that takes its rate
  from the capture stream), revision 3, compressed and 8-bit formats,
  selector and mixer controls, clock selectors, DSP offload (13.1 item 3).
