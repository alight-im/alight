// Processors whose idle-state objects are each wrong in one way. One table
// holds them all: only the processors asked for are read.
DefinitionBlock ("", "DSDT", 2, "TARWIN", "PWRBAD", 1)
{
    Scope (\_SB)
    {
        Name (PBAD, Package () { 0, 0, 1, 7 })
        // UID 0: the count is not the number of states.
        Device (P000)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 0)
            Name (_LPI, Package ()
            {
                0, 0, 2,
                Package () { 1, 1, 1, 0, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0xFFFFFFFF, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "WFI" }
            })
        }
        // UID 1: a revision the kernel does not know.
        Device (P001)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 1)
            Name (_LPI, Package ()
            {
                1, 0, 1,
                Package () { 1, 1, 1, 0, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0xFFFFFFFF, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "WFI" }
            })
        }
        // UID 2: a processor's own state entered by an integer.
        Device (P002)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 2)
            Name (_LPI, Package ()
            {
                0, 0, 1,
                Package () { 1, 1, 1, 0, 0, 0, 0x01000000, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "Int" }
            })
        }
        // UID 3: the evaluation fails.
        Device (P003)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 3)
            Method (_LPI, 0, NotSerialized)
            {
                Local0 = 0
                Local1 = 1 / Local0
                Return (PBAD)
            }
        }
        // UID 4: a latency that is not a 32-bit count of microseconds.
        Device (P004)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 4)
            Name (_LPI, Package ()
            {
                0, 0, 1,
                Package () { 1, 0x100000000, 1, 0, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0xFFFFFFFF, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "WFI" }
            })
        }
        // UID 5: the same state twice.
        Device (P005)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 5)
            Name (_LPI, Package ()
            {
                0, 0, 2,
                Package () { 1, 1, 1, 0, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0xFFFFFFFF, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "WFI" },
                Package () { 2, 2, 1, 0, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0xFFFFFFFF, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "WFI" }
            })
        }
        // UID 10: the first state loses context.
        Device (P010)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 10)
            Name (_LPI, Package ()
            {
                0, 0, 1,
                Package () { 2000, 350, 1, 1, 0, 0, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0x40000002, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "CorePwrDn" }
            })
        }
        // UID 6: a C-state of a type that does not exist.
        Device (P006)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 6)
            Name (_CST, Package ()
            {
                1,
                Package () { ResourceTemplate () { Register (FFixedHW, 0, 0, 0) }, 4, 2, 1000 }
            })
        }
        // UID 7: a C-state whose register is not a register.
        Device (P007)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 7)
            Name (_CST, Package ()
            {
                1,
                Package () { Buffer () { 0x82, 0x0C }, 1, 2, 1000 }
            })
        }
        // UID 8, twice.
        Device (P008)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 8)
        }
        Device (P108)
        {
            Name (_HID, "ACPI0007")
            Name (_UID, 8)
        }
        // UID 9: a container state that cannot be read.
        // UID 11 is sound: its container's state is entered through a
        // register of its own, which replaces the processor's.
        Device (CLUB)
        {
            Name (_HID, "ACPI0010")
            Name (_UID, 0x10B)
            Name (_LPI, Package ()
            {
                0, 0, 1,
                Package () { 4000, 900, 1, 0, 0, 0, ResourceTemplate () { Register (SystemIO, 8, 0, 0x500, 1) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "PC6" }
            })
            Device (P011)
            {
                Name (_HID, "ACPI0007")
                Name (_UID, 11)
                Name (_LPI, Package ()
                {
                    0, 0, 1,
                    Package () { 2, 1, 1, 0, 0, 1, ResourceTemplate () { Register (FFixedHW, 1, 1, 0x00, 1) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "C1" }
                })
            }
        }
        Device (CLU9)
        {
            Name (_HID, "ACPI0010")
            Name (_UID, 0x109)
            Method (_LPI, 0, NotSerialized) { Return (PBAD) }
            Device (P009)
            {
                Name (_HID, "ACPI0007")
                Name (_UID, 9)
                Name (_LPI, Package ()
                {
                    0, 0, 1,
                    Package () { 1, 1, 1, 0, 0, 1, ResourceTemplate () { Register (FFixedHW, 0x20, 0, 0xFFFFFFFF, 3) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, ResourceTemplate () { Register (SystemMemory, 0, 0, 0, 0) }, "WFI" }
                })
            }
        }
    }
}
