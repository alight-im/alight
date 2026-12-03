// An x64 machine: `_CST` C-states and thermal zones.
DefinitionBlock ("", "DSDT", 2, "TARWIN", "PWRX64", 1)
{
    Scope (\_SB)
    {
        Device (PR00)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 0)
            Method (_CST, 0, NotSerialized)
            {
                Return (Package ()
                {
                    3,
                    Package () { ResourceTemplate () { Register (FFixedHW, 1, 1, 0x00, 1) }, 1, 1, 1000 },
                    Package () { ResourceTemplate () { Register (FFixedHW, 1, 1, 0x10, 1) }, 2, 50, 500 },
                    Package () { ResourceTemplate () { Register (SystemIO, 8, 0, 0x0415) }, 3, 400, 100 }
                })
            }
        }
        Device (PR01)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 1)
            Name (_CST, Package ()
            {
                3,
                // C1 through a register that is not a native C-state: halt.
                Package () { ResourceTemplate () { Register (FFixedHW, 0, 0, 0) }, 1, 2, 1000 },
                Package () { ResourceTemplate () { Register (SystemIO, 8, 0, 0x0414) }, 2, 80, 400 },
                // Neither I/O nor fixed hardware: no state.
                Package () { ResourceTemplate () { Register (SystemMemory, 8, 0, 0xFED00000) }, 3, 900, 50 }
            })
        }
        // A processor that has both: `_LPI` is the one read.
        Device (PR02)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 2)
            Name (_LPI, Package ()
            {
                0, 0, 3,
                Package () { 2, 1, 1, 0, 0, 0, ResourceTemplate () { Register (FFixedHW, 1, 1, 0x00, 1) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "C1" },
                Package () { 800, 120, 1, 0, 0, 0, ResourceTemplate () { Register (FFixedHW, 1, 1, 0x20, 1) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "C6" },
                Package () { 5000, 1000, 1, 0, 0, 0, ResourceTemplate () { Register (SystemIO, 8, 0, 0x0416) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "C10" }
            })
            Name (_CST, Package ()
            {
                1,
                Package () { ResourceTemplate () { Register (FFixedHW, 0, 0, 0) }, 1, 2, 1000 }
            })
        }
        Device (EC0)
        {
            Name (_HID, "PNP0C09")
            Name (TEMP, 3182)
            ThermalZone (TZ01)
            {
                Method (_TMP, 0, NotSerialized) { Return (TEMP) }
                Name (_CRT, 3732)
            }
        }
    }
    Scope (\_TZ)
    {
        Name (SKIN, 3032)
        ThermalZone (TZ00)
        {
            Method (_TMP, 0, NotSerialized) { Return (SKIN) }
            Method (_CRT, 0, NotSerialized) { Return (3782) }
            Name (_HOT, 3682)
            Name (_PSV, 3532)
            Name (_AC0, 3432)
            Name (_AC1, 3332)
            Name (_TZP, 50)
            Name (_TC1, 1)
            Name (_TC2, 2)
            Name (_TSP, 10)
        }
    }
}
