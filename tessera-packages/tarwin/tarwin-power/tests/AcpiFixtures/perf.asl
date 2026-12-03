// A machine whose processors state performance in each way ACPI has:
// `_PSS` tables with `_PCT`, `_PSD` and `_PPC`, and `_CPC` of each revision.
DefinitionBlock ("", "DSDT", 2, "TARWIN", "PWRPERF", 1)
{
    Scope (\_SB)
    {
        Device (PR00)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 0)
            Name (_PSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Name (_PCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Name (_PSD, Package () { Package () { 5, 0, 0, 0xFD, 2 } })
            Name (_PPC, 0)
        }
        Device (PR01)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 1)
            Name (_PSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Name (_PCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Name (_PSD, Package () { Package () { 5, 0, 0, 0xFD, 2 } })
            Name (PPCV, 1)
            Method (_PPC, 0, NotSerialized) { Return (PPCV) }
        }
        // Listed out of order, with a state of no stated power and one whose
        // power does not fit; a port-programmed control register.
        Device (PR02)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 2)
            Name (_PSS, Package () { Package () { 1600, 12000, 20, 5, 2, 2 }, Package () { 2400, 0, 20, 5, 1, 1 }, Package () { 800, 5000, 20, 5, 3, 3 }, Package () { 3200, 5000000, 20, 5, 0, 0 } })
            Name (_PCT, Package () { ResourceTemplate () { Register (SystemIO, 16, 0, 0x880) }, ResourceTemplate () { Register (SystemIO, 16, 0, 0x882) } })
        }
        Device (PR03)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 3)
            Name (_CPC, Package () { 23, 3, 300, 200, 100, 50, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x774, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x771, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x772, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE7, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE8, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x770, 4) }, 0, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, 800, 2400 })
        }
        Device (PR04)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 4)
            Name (_CPC, Package () { 21, 2, ResourceTemplate () { Register (PCC, 32, 0, 0x0, 2) }, ResourceTemplate () { Register (PCC, 32, 0, 0x4, 2) }, ResourceTemplate () { Register (PCC, 32, 0, 0x8, 2) }, ResourceTemplate () { Register (PCC, 32, 0, 0xC, 2) }, ResourceTemplate () { Register (PCC, 32, 0, 0x10, 2) }, ResourceTemplate () { Register (PCC, 32, 0, 0x14, 2) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, ResourceTemplate () { Register (PCC, 32, 0, 0x20, 2) }, ResourceTemplate () { Register (PCC, 32, 0, 0x28, 2) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, 0, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 150 })
            Name (_PSD, Package () { Package () { 5, 0, 4, 0xFE, 1 } })
        }
        Device (PR05)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 5)
        }
        Device (PR06)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 6)
            Name (_CPC, Package () { 17, 1, 255, 128, 32, 1, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0x774, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, 0, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE7, 4) }, ResourceTemplate () { Register (FFixedHW, 64, 0, 0xE8, 4) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) } })
            Name (_PSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Name (_PCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
        }
        // A limit outside the table, and one that cannot be evaluated.
        Device (PR07)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 7)
            Name (_PSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Name (_PCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Name (_PPC, 3)
        }
        Device (PR08)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 8)
            Name (_PSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Name (_PCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Method (_PPC, 0, NotSerialized)
            {
                Local0 = 0
                Local1 = 1 / Local0
                Return (Local1)
            }
        }
        Device (PR09)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 9)
            Name (_PSS, Package () { Package () { 3000, 35000, 10, 10, 7680, 7680 }, Package () { 2000, 20000, 10, 10, 5120, 5120 }, Package () { 1000, 9000, 10, 10, 2560, 2560 } })
            Name (_PCT, Package () { ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x199, 4) }, ResourceTemplate () { Register (FFixedHW, 0x40, 0, 0x198, 4) } })
            Name (_PPC, 2)
        }
    }
}
