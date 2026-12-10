# ADR-0010: Software through the provisioning engine (winget), Microsoft 365 Apps via the ODT

- **Status:** accepted (owner, 2026-12-10). **Supersedes the software part of ADR-0009** (which
  planned WinGet Configuration / DSC v3 documents for software).
- **Date:** 2026-12-10
- **Milestone:** W2

## Context

W2 installs the software catalogue (spec section 7). The owner asked for Brave, Chrome, VS Code with
telemetry disabled by policy, Claude Desktop, Microsoft 365 and the rest of the W2 catalogue.
`winget configure` (DSC v3) converges to a state but keeps no journal, so a run could not be
undone with `-Undo` (spec principle 1). The owner chose to extend the W1 engine instead.

## Decision

1. **New setting types** in `Guilda.Provision`:
   - `WinGetPackage`: exact `PackageId`, `Source` (`winget` by default; `msstore` allowed),
     `Scope` (`Machine` by default, `User`, `Any` for packages without a machine installer, such as
     MSIX apps), optional `Version` pin and `Custom` installer arguments (restricted characters).
     Present-only: an installed package is left alone at any version; upgrades are
     `winget upgrade`'s job. Undo uninstalls only what the run installed.
   - `OfficeC2R`: Microsoft 365 Apps through the **Office Deployment Tool**. The engine generates
     `configuration.xml`, downloads `setup.exe` from Microsoft's CDN and **requires a valid
     Microsoft Authenticode signature** before running it. Undo runs a `<Remove>` configuration.
   - `WslDistribution`: `wsl --install --distribution <name> --no-launch`. Undo does **not**
     unregister (that would delete the user's Linux files); it prints the command instead.
   - `Optional = $true` on any setting: skipped unless selected with `-IncludeOptional <Id>` or `'*'`.
2. **winget only**, through the official `Microsoft.WinGet.Client` module (typed results instead
   of parsing `winget.exe` text). Every winget manifest carries the installer's SHA-256 and winget
   refuses a mismatch. **Chocolatey and Scoop are not added**: every package in the catalogue
   exists in winget, and each extra source widens the supply chain (spec section 10.4).
3. **Profiles**: `essentials` (spec 7.1), `web` (7.4), `office` (7.3), `dev` (7.5, includes
   `essentials`) and `full` (`base` + all of them).
4. **Microsoft 365 Apps for enterprise** (`O365ProPlusRetail`, owner's E3/E5/A3-type licence),
   64-bit, Current Channel, `es-es` (primary), `en-us`, `ca-es`; Teams, Skype for Business, Bing
   and Publisher (retired in October 2026) excluded; OneDrive kept (ADR-0008). No product key, no
   activation settings: the user signs in. Diagnostic data set to *Neither*, optional connected
   experiences, feedback and surveys off, with the documented Office policies.
5. **Browsers**: Brave and Chrome (owner's choice; both self-update and are in winget), plus
   Firefox and Thunderbird. Brave: Rewards, Wallet, VPN, Leo, P3A, stats ping, Web Discovery and
   metrics off. Chrome: metrics and feedback off. Firefox: telemetry off. The spec's
   ungoogled-chromium option is dropped: it does not update itself.
6. **VS Code**: system installer plus machine policies `TelemetryLevel = off` and
   `EnableFeedback = 0` (`HKLM\SOFTWARE\Policies\Microsoft\VSCode`, VS Code 1.99+).
7. **Claude Code** comes from winget (`Anthropic.ClaudeCode`) instead of `irm | iex`, so the
   installer hash is checked; still verified with `claude doctor` (ADR-0008 note).
8. Interoperability: `tools/software/Export-GuildaDscConfiguration.ps1` writes the packages of a
   profile as a DSC v3 WinGet Configuration file, for machines without GuildaOS.

## Consequences

- Software runs are journaled and reversible like settings; the engine stays testable with fakes.
- Browser policies make Brave/Chrome show "Managed by your organization". That is expected.
- `Scope = Any` packages (Claude Desktop, Claude Code, Podman Desktop, uv...) are per-user
  installers: they land in the profile of the account that runs the provisioning. On a single-user
  PC that is the owner; other accounts install them themselves.
- The Office privacy policies are documented for Microsoft 365 Apps for enterprise; with a consumer
  licence some would be ignored.
- Package ids can be renamed upstream. `tools/software/Test-GuildaWinGetIds.ps1` checks them all
  in the VM before each milestone closes.

## Alternatives considered

- **WinGet Configuration only**: simpler, but no undo journal and no Office/WSL/policy handling.
- **Chocolatey/Scoop as extra sources**: not needed for the current catalogue.
- **`winget install Microsoft.Office`**: installs a fixed default configuration (language and apps
  cannot be chosen), so the ODT is driven directly.
