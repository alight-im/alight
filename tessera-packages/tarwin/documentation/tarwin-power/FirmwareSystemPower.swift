import DocKit

/// Conceptual guide to devicetree system-power evidence and the ownership
/// boundary between decoding, register access and shutdown composition.
@DocPage(title: "Firmware system power", path: "tarwin/power/firmware-system-power")
enum FirmwareSystemPowerGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's Off transition has two distinct halves. `SystemShutdown` owns the ordered machine transition: devices quiesce dependent before provider, a pre-effect refusal resumes the completed prefix in reverse order, and a platform report of the point of no return is terminal. Firmware supplies only the final platform primitive. On devicetree syscon boards that primitive is commonly a `syscon-poweroff` or `syscon-reboot` register write.
        """#)

        DocText("Evidence, not policy").docHeading(1).tocID("evidence-not-policy")

        DocText(#"""
        `deviceTreeSystemPowerMethods` decodes those nodes as immutable evidence. It checks the complete method table before publication, resolves legacy `regmap` references through a sorted table of phandled syscon providers, accepts the modern child-of-syscon structural form, preserves exact method and provider node identity, and keeps disabled rows visible as disabled firmware evidence. The register write itself is validated as a shape: a 32-bit-aligned offset supplied explicitly or decoded from one exact-width `reg` tuple, nonzero mask and value bits contained by the mask. Firmware's legacy mask-only form uses the mask as the value of a whole-register write; an absent mask is also a whole-register write. Contradictory poweroff/reboot compatibles, unknown or disabled syscon providers and malformed write shapes fail closed rather than becoming partial shutdown behavior.
        """#)

        DocText(#"""
        The decoder deliberately does not interpret a method node name as more trustworthy than its compatible string, infer a register aperture from `reg`, or decide which of several poweroff rows machine policy should prefer. Those are composition questions. Decoding a table is not proof that the machine has wired it into shutdown.
        """#)

        DocText("GPIO power-off").docHeading(1).tocID("gpio-power-off")

        DocText(#"""
        `deviceTreeGPIOPowerOffMethods` covers boards whose power control is a GPIO pulse rather than a syscon register. It validates the provider as a real GPIO controller, matches the singular `gpios` tuple exactly to the provider's declared width, preserves controller-specific leading cells in the immutable tree and exposes the standard final flag cell for polarity. The `input` property remains exact evidence about the line's initial state, and explicit delay values remain distinct from omission; only the row's resolved timing applies the binding's defaults.
        """#)

        DocText(#"""
        `SystemPowerGPIOPulse` supplies the binding's exact active/inactive/active/timeout step order and saturating Boot-time deadlines. It still does not actuate a GPIO line or own a timer: machine composition owns the controller, knows how to drive the exact physical line and decides how its waits are implemented. That separation matters because firmware evidence must be complete and immutable long before the shutdown cursor reaches the platform primitive.
        """#)

        DocText("GPIO restart").docHeading(1).tocID("gpio-restart")

        DocText(#"""
        Restart is related but not interchangeable with power-off. `deviceTreeGPIORestartMethods` decodes `gpio-restart` rows with the same exact provider and variable-width specifier validation, while preserving restart's own vocabulary: the `open-source` initial-line state, unsuffixed `active-delay`, `inactive-delay` and `wait-delay` millisecond properties, and a restart-handler priority whose default is 129. Omitting a delay remains distinct from specifying zero; only `timing` applies the binding's 100/100/3,000 ms defaults.
        """#)

        DocText(#"""
        The pulse itself is deliberately shared. Firmware asks for active, inactive, active, then a wait in which a functioning reset should remove the machine. Reaching the final deadline is evidence that the CPU survived and that composition may try the next lower-priority restart handler; it is not proof that reset was accepted. Open-source electrical configuration, initial GPIO acquisition and the decision to continue a handler chain remain machine composition because they depend on the board's controller and restart ordering policy.
        """#)

        DocText(#"""
        `deviceTreeRestartChain` is the narrow join for the priority vocabulary the two restart bindings share. It drops power-off and disabled rows, orders enabled syscon and GPIO restart rows from higher to lower priority in caller-pinned storage and copies their complete validated primitives. Equal priorities have no firmware preference; the chain's syscon-before-GPIO tie order is only deterministic evidence ordering. Whether a handler can reset the whole machine, and what happens after it is accepted, remain composition decisions.
        """#)

        DocText("Power-off ordering").docHeading(1).tocID("power-off-ordering")

        DocText(#"""
        Power-off needs a related but separate chain. `deviceTreePowerOffChain` admits only enabled `syscon-poweroff` and `gpio-poweroff` rows. GPIO rows use their binding-resolved priority; syscon rows use the power-off handler family's normal priority of zero because the syscon binding has no priority property. The projection copies each complete primitive, validates capacity before publication and sorts in caller-pinned storage. A deterministic syscon-before-GPIO tie makes immutable input reproducible, but it is not firmware preference and it is not evidence that a handler can power off the whole board.
        """#)

        DocText(#"""
        This ordering is deliberately not execution. If a CPU is still alive after one handler's wait, only machine composition knows whether another handler may be tried, how long the board must wait and whether hardware state makes fallback unsafe. Once a primitive is accepted as the Off transition, the kernel instance is terminal: no lower-priority handler, device resume or later power transition belongs to the old instance.
        """#)

        DocText("The composition boundary").docHeading(1).tocID("composition-boundary")

        DocText(#"""
        Machine composition owns the syscon aperture base, its serialization, memory ordering and little-endian access accessors. `SystemPowerRegisterWrite.write` uses those accessors to perform exactly the validated write: a masked write reads once and preserves bits outside the mask, while a whole-register write performs no read. Overflow of the composition's aperture address arithmetic is a pre-access refusal, not a partial mutation.
        """#)

        DocText(#"""
        Only the composition can give the write `SystemShutdown`'s terminal meaning. If the register access is known to have failed before any effect, the platform closure reports refusal and shutdown resumes the device prefix. If the write is accepted as power-off or restart, the old kernel instance is at the point of no return and must never resume devices or admit another shutdown through the stale state. Register decoding supplies exact evidence; it does not relax that transition contract.
        """#)
    }
}
