// An Arm machine: two clusters of processors with `_LPI`, flattened with
// their clusters' states (ACPI 6.5 §8.4.3.3, Arm FFH specification).
DefinitionBlock ("", "DSDT", 2, "TARWIN", "PWRARM", 1)
{
    Scope (\_SB)
    {
        Device (CLU0)
        {
            Name (_HID, "ACPI0010")
            Name (_UID, 0x100)
            // Cluster states are integers added to the core's power state.
            Name (_LPI, Package ()
            {
                0, 0x1000000, 2,
                Package () { 2500, 500, 1, 0, 0, 0, 0x01000000, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "CluRet" },
                Package () { 3500, 1000, 1, 1, 0, 0, 0x02000000, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "CluPwrDn" }
            })
            Name (PLPI, Package ()
            {
                0, 0, 4,
                Package () { 1, 1, 1, 0, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0xFFFFFFFF, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "WFI" },
                Package () { 150, 10, 1, 0, 0, 1, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0x00000001, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "CoreRet" },
                // Disabled: not a state, though it still has position 3.
                Package () { 900, 300, 0, 1, 0, 2, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0x40000003, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "CoreOff" },
                Package () { 2000, 350, 1, 1, 0, 2, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0x40000002, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "CorePwrDn" }
            })
            Device (CP00)
            {
                Name (_HID, "ACPI0007")
                Name (_UID, 0)
                Method (_LPI, 0, NotSerialized) { Return (PLPI) }
            }
            Device (CP01)
            {
                Name (_HID, "ACPI0007")
                Name (_UID, 1)
                Method (_LPI, 0, NotSerialized) { Return (PLPI) }
            }
        }
        Device (CLU1)
        {
            Name (_HID, "ACPI0010")
            Name (_UID, 0x101)
            // No `_LPI`: its processors have their own states only.
            Device (CP02)
            {
                Name (_HID, "ACPI0007")
                Name (_UID, 2)
                Name (_LPI, Package ()
                {
                    0, 0, 2,
                    Package () { 1, 1, 1, 0, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0xFFFFFFFF, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "WFI" },
                    Package () { 400, 40, 1, 0, 0, 1, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0x00000001, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "CoreRet" }
                })
            }
            // A processor with neither `_LPI` nor `_CST`.
            Device (CP03)
            {
                Name (_HID, "ACPI0007")
                Name (_UID, 3)
            }
        }
        // Not a processor, though its `_UID` is a CPU's.
        Device (UART)
        {
            Name (_HID, "ARMH0011")
            Name (_UID, 0)
        }
    }
}
