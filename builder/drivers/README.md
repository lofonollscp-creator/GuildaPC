# builder/drivers

Put here (locally, never committed) the manufacturer drivers that the target PC needs during
setup: storage and network first, then chipset and graphics. Each driver must be an extracted
folder with its `.inf` files. Pass the folder with `-DriverPath builder\drivers` to
`New-GuildaIso.ps1`; stage 06 adds them with `Add-WindowsDriver -Recurse`.

Only drivers from the PC maker or the chip vendor. Everything in this folder except this README is
git-ignored: drivers are third-party binaries.
