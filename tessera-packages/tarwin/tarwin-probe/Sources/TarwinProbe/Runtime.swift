// §27.3 hook-result discipline. Verification constrains what the native probe
// can touch; the hook dispatcher still treats its verdict as untrusted because
// a filter verdict is control input to the kernel fast path.
public enum ProbeVerdict {
  case none, pass, drop, redirect(UInt64), mark(UInt64)
}
public enum ProbeHitResult {
  case inactive, wrongHook, invalidVerdict, budgetExceeded, completed(ProbeVerdict)
}

@inlinable @inline(__always)
public func verdictAllowed(_ hook: ProbeHook, _ verdict: ProbeVerdict) -> Bool {
  switch verdict {
  case .none:
    return hook != .packet && hook != .endpoint
  case .pass:
    return effectAllowed(hook, .pass)
  case .drop:
    return effectAllowed(hook, .drop)
  case .redirect:
    return effectAllowed(hook, .redirect)
  case .mark:
    return effectAllowed(hook, .mark)
  }
}

/// Shape validation is not enough for a redirect: the verdict is authority only
/// when its identifier names a resolved endpoint object in the network
/// composition. The callback is intentionally outside the probe entry so probe
/// code cannot influence what counts as an endpoint.
@inlinable @inline(__always)
public func verdictAccepted(
  _ hook: ProbeHook, _ verdict: ProbeVerdict,
  redirectEndpointValid: (UInt64) -> Bool
) -> Bool {
  if !verdictAllowed(hook, verdict) { return false }
  if case .redirect(let endpoint) = verdict {
    return hook == .packet && endpoint != 0 && redirectEndpointValid(endpoint)
  }
  return true
}

// enter is the pinned native image's entry point. The instruction meter is the
// architecture's closest exact retired-instruction counter; composition brackets
// only the probe entry, not dispatcher validation. A wrapped or decreasing meter
// fails closed. The static bound is part of the signed manifest recorded at attach.
@inlinable @inline(__always)
public func runProbe(
  _ attachment: borrowing ProbeAttachment,
  _ hook: ProbeHook,
  _ hookToken: UInt64,
  _ meter: () -> UInt64,
  _ enter: () -> ProbeVerdict,
  redirectEndpointValid: (UInt64) -> Bool = { _ in false }
) -> ProbeHitResult {
  if attachment.image == 0 { return .inactive }
  if attachment.hook != hook || attachment.hookToken != hookToken { return .wrongHook }
  let before = meter()
  let verdict = enter()
  let after = meter()
  if after < before || after - before > attachment.verifiedCost
    || after - before > ProbeLimit.instructions
  {
    return .budgetExceeded
  }
  if !verdictAccepted(hook, verdict, redirectEndpointValid: redirectEndpointValid) {
    return .invalidVerdict
  }
  return .completed(verdict)
}
