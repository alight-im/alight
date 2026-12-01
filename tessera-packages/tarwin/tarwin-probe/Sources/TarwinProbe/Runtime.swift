// §27.3 hook-result discipline. Verification constrains what the native probe
// can touch; the hook dispatcher still treats its verdict as untrusted because
// a filter verdict is control input to the kernel fast path.
public enum ProbeVerdict {
  case none, pass, drop, redirect(UInt64), mark(UInt64)
}
public enum ProbeHitResult {
  case inactive, wrongHook, invalidVerdict, budgetExceeded, completed(ProbeVerdict)
}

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

// enter is the pinned native image's entry point. The instruction meter is the
// architecture's closest exact retired-instruction counter; composition brackets
// only the probe entry, not dispatcher validation. A wrapped or decreasing meter
// fails closed. The static bound is part of the signed manifest recorded at attach.
public func runProbe(
  _ attachment: ProbeAttachment,
  _ hook: ProbeHook,
  _ hookToken: UInt64,
  _ meter: () -> UInt64,
  _ enter: () -> ProbeVerdict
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
  if !verdictAllowed(hook, verdict) { return .invalidVerdict }
  return .completed(verdict)
}
