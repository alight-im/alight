import DocKit

@DocPage(title: "Early debug console authority", path: "tarwin/boot/early-debug-console")
enum EarlyDebugConsoleDocumentation {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    The framebuffer fields of the boot information block are display evidence,
    not console authority by themselves. Tarwin permits an early framebuffer
    console only on an authenticated debug image, so `EarlyBootComposition`
    derives that answer from the admitted handoff's signed debug-image bit instead of
    trusting a caller-supplied boolean. The full canonical security-state
    representation remains in TarwinSecurity; this layer uses only the one boot
    protocol bit that gates console authority.
    """#)

    DocText("Exactly one machine answer").docHeading(1).tocID("one-answer")
    DocText(#"""
    Console admission is exact-once. A release machine receives a negative
    answer because its debug-image bit is clear. A debug machine without a
    usable linear aperture also receives a negative answer: tarboot may
    describe no display, and console absence is not a boot failure. When the
    handoff carries both the debug-image fact and a usable aperture, the
    composition issues one noncopyable `DebugConsoleAdmission` carrying the
    physical base and exact display mode. The train's suppress-early-console
    option is not part of this proof: it only removes output, so the higher
    boot-options layer may drop the token. Keep-console policy is a later
    display-driver handoff decision, not authority to create the early writer.
    """#)

    DocText("Mapping remains architecture evidence").docHeading(1).tocID("mapping")
    DocText(#"""
    The admission token does not map memory. Architecture boot code must map
    exactly the token's physical aperture as writable framebuffer memory and
    then consume the token to construct `DebugConsole`. Consumption is the
    single-writer handoff: the token cannot be copied into two consoles, and
    the noncopyable console itself stops at the bottom of the mode rather than
    scrolling beyond memory it owns.
    """#)
  }
}
