DefinitionBlock ("", "DSDT", 2, "TARWIN", "TZPOLL", 1)
{
    Scope (\_TZ)
    {
        ThermalZone (TZ00)
        {
            Name (_TMP, 3000)
            Name (_CRT, 3732)
            Name (_TZP, 0x10000000)
        }
    }
}
