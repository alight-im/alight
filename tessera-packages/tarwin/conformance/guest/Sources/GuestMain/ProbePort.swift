import GuestCases

// The architecture port's part of the probe helper entries (PR-045): the
// helper frame of the hit running on this processor. The Probes cases that
// enter compiled probes own the dispatcher that knows it.
@_cdecl("tarwin_probe_current_frame")
public func tarwinProbeCurrentFrame() -> UnsafeMutableRawPointer? {
  guestProbeCurrentFrame()
}
