# ADR-0018: W9: self-modification with local packages, an overlay and local ISO rebuilds

- **Status:** proposed (to be confirmed by the owner at the end of W9)
- **Date:** 2026-12-10
- **Milestone:** W9

## Context

Spec §8.8 asks for three things:

- persistent changes kept as local packages (`Guilda.Local.*`) in git, which the builder can reuse;
- GuildaOS updates that do not overwrite the user's changes, through an overrides layer in
  `%ProgramData%\GuildaOS\overlay`;
- a `guilda iso rebuild`.

The W9 acceptance test (spec §11) is: "the AI adds a function, packages it and rebuilds a local ISO that
includes it".

Spec §8.5 adds a limit. The AI may not change its own policy, the service or the never-list.

## Decisions taken with the owner (W9 kickoff)

| Topic | Decision | Why |
|---|---|---|
| Package form | **A provisioning profile plus an optional PowerShell module.** | It reuses the engine everyone already trusts (`-WhatIf`, journal, undo). A module is the natural way to "add a function". |
| AI editing | **Typed tools on a local git repository**, `%USERPROFILE%\guildaos-local`. Every edit is one commit. Packages are validated. Undo is `git revert`. Edits are T1, and applying a package to the system is T2. | Typed tools give no free-form file access or shell. Git makes every change visible and reversible. |
| Overlay | **`%ProgramData%\GuildaOS\overlay`, written only by GuildaPrivSvc.** The ACL is admin-only, and the operations are typed, journalled and undoable. Overlay profiles override shipped settings by `Id`. When an update changes a setting the user overrode, the difference is **reported with a diff and never merged automatically**. | A machine-wide folder must not be writable by the user's AI session. A silent merge could quietly undo a security fix. |
| ISO rebuild | **GuildaPrivSvc runs it** as the typed operation `iso.rebuild`. | DISM needs administrator rights; the AI session does not have them. |
| Module trust | **Modules load straight from the git repository.** The packages folder is put on the user's `PSModulePath`. **Every module edit always asks**, whatever the autonomy profile. | Owner's choice: it keeps "add a function" immediate. The risk is recorded below. |
| Module checks | **PSScriptAnalyzer plus a forbidden-command scan of the parsed AST.** | Catches the obvious ways to reach the protections GuildaOS never touches, or to run generated code. It is a guard rail, not a sandbox. |
| Build limits | **Fixed input and output, a verified ISO and a consent dialog.** The ISO must match `builder/manifests/iso-hashes.json`. The output folder is fixed. Packages come only from the overlay. The dialog names the ISO, the edition and the packages. The build runs in the background with progress and cancel, one at a time. | The service never builds from a folder the user's session controls, and the user sees exactly what goes in. |
| Unattended install | **No `autounattend.xml` in AI builds.** | An AI-made ISO must never be able to wipe a disk without a person at the keyboard. |

## Decisions taken while building

### The package format (`provisioning/local/Guilda.LocalPackage.psm1`)

- **Layout.** A package is one folder, `Guilda.Local.<Name>\`, with:
  - `package.psd1`, a profile with `Name`, `Version`, `Description`, `Includes`, `Overrides` and `Settings`;
  - optionally `Guilda.Local.<Name>.psm1` and `.psd1`, the module;
  - an optional `README.md`;
  - `files\…`, data for `File` settings. Only data extensions are allowed: no scripts or binaries.

  The folder name is the module name, so the folder holding all packages can go on `PSModulePath`.
- **Names.** `^Guilda\.Local\.[A-Z][A-Za-z0-9]{1,39}$`. A local module can therefore never have the same
  name as a shipped or third-party module.
- **Limits.** At most 64 files, 256 KiB per file and 512 KiB in total. A package then fits inline, base64
  encoded, in one GuildaPrivSvc message, whose limit was raised to 1 MiB.
- **What a package may contain.**
  - Settings go through the same validation as shipped profiles. They may not name the areas on the
    never-list: Defender, UAC, SmartScreen, the firewall, Device Guard, LSA, SAM, GuildaOS's own policy
    key and Windows Update switches.
  - A package's own settings are named `local.<name>.*`. To replace a shipped setting, its `Id` goes in
    `Overrides`, and loading fails if no included profile has it.
- **Module manifests** may not use `ScriptsToProcess`, `RequiredAssemblies`, `NestedModules`, type or
  format files, DSC resources or `RequiredModules`.
- **The AST scan** (`Find-GuildaForbiddenCode`) refuses:
  - the commands that change the protections or boot;
  - disk, account and ACL commands;
  - commands that run other code: `Invoke-Expression`, `Add-Type`, jobs, remoting, downloads, other
    interpreters, `msiexec`, `certutil`;
  - direct service, registry and scheduled-task tools;
  - .NET types that bypass those checks (reflection, `Process`, `ScriptBlock`, `PowerShell`, web clients);
  - `-EncodedCommand`;
  - the abbreviations of `-Verb` that would let `Start-Process` elevate.

  Commands are compared after stripping the path, the module prefix and `.exe`. The scan never runs the
  code.
- **Override diffs.**
  - `Get-GuildaLocalPackage` returns `OverrideDiff`: for each override, the shipped and the local
    setting, as sorted text.
  - `Invoke-GuildaProvision -LocalPackage` prints both every time it applies the package.
  - After an update, the user sees what Microsoft or GuildaOS changed next to what they chose. Nothing is
    merged.

### The engine (`Guilda.Provision`)

- **New `PowerShellModule` setting type.** It copies a package's module to the all-users module folder.
  It backs up what was there, and undo puts it back.
- **`File` settings take their source from the package folder** (`SourceRoot`) instead of the shipped
  `provisioning\` folder. Their backup and undo are unchanged.
- **`Invoke-GuildaProvision -LocalPackage <Name>`** reads the package from the overlay first, then from
  the copy an ISO carried (`%ProgramData%\GuildaOS\layer\local`). It refuses `-Profile` and
  `-LocalPackage` together.

### The repository and the AI tools (`guilda_core/localrepo.py`, `tools/local.py`)

- **The repository is `%USERPROFILE%\guildaos-local`, not a clone of the GuildaOS sources** as spec §8.8
  suggested. It holds only `packages/`.
  - The AI never edits the shipped engine, the service or its policy. That matches §8.5.
  - The sources stay what the hashes in `build.json` describe.
- **Every git command runs with hooks, fsmonitor and signing turned off:**
  - `core.hooksPath=` (empty), `core.fsmonitor=false` and `commit.gpgsign=false`;
  - a fixed author;
  - `--no-verify`;
  - `.gitattributes` `* -text`, so files are stored as they are.

  A repository the user cloned, or one somebody else prepared, cannot run code through git. Verified: an
  empty `core.hooksPath` stops every hook, including those that `git revert` would run.
- **Paths are checked twice.** They must stay inside `packages/<Name>/`, and no folder on the way may be
  a link.
- **Tools.** The T0 tools read: `local_list`, `local_read`, `local_history`, `local_validate` and
  `local_package_summary`. The tools that change things are:
  - **`local_write`** (T1): data files and `package.psd1`.
  - **`local_delete`** (T1): it refuses module code, and refuses a whole package that has a module.
  - **`local_module_write` and `local_undo`** (T1 and **always ask**): a module change, or a revert that
    could bring one back, is code that loads in the user's next terminal.
- **`always_ask` is a new tool flag.** The policy returns ASK for it in every profile, including the most
  permissive one.
  - guilda-mcp **does not offer** always-ask tools at all: an MCP client has no GuildaOS consent dialog.
  - The delegated approver refuses them.
- **`PSModulePath`.** `ensure_module_path` appends the packages folder to the **user** `PSModulePath`
  (`HKCU\Environment`) and broadcasts `WM_SETTINGCHANGE`.
  - PowerShell 7 puts its own module folders before the user value.
  - Names are always `Guilda.Local.*`, so a local module cannot shadow another module.
  - Once a package is applied, the same module also sits in the all-users folder. When the versions
    differ, the higher one loads.

### GuildaPrivSvc (`overlay.apply`, `overlay.remove`, `iso.rebuild`)

- **`overlay.apply`.**
  - The client sends the whole package: name, commit, and files with their path, SHA-256 and data.
  - The service checks the hashes, sizes, duplicates and paths. It writes the package to a staging
    folder and runs the **package checker from its own admin-only copy**:
    `%ProgramFiles%\GuildaOS\provisioning\local\Test-GuildaLocalPackage.ps1`.
  - Only then does it swap the staging folder in.
  - Undo restores the previous files, or removes the package if there were none.
- **`overlay.remove`** removes a package. Undo puts it back.
- **`iso.rebuild`.**
  - Inputs: the ISO path, the edition and the package names. The packages must already be in the overlay.
  - When the plan is read, it records the hashes of the overlay files. A package that changes between
    consent and build fails the build.
  - Only one build runs at a time; a second request is a `Conflict`.
  - The ISO is copied into the service's work folder and must match the official hash manifest.
  - The builder runs from `%ProgramFiles%\GuildaOS\builder` with no unattend file and no first-logon
    profile.
  - The output goes to `%ProgramData%\GuildaOS\builds\out`. Users can read it there; they cannot write
    to it.
  - It is not reversible, and it takes no restore point: it changes no system setting.
- **Build progress.** New actions `BuildStatus` and `BuildCancel`, with the last 40 log lines.
  - Cancel kills the builder and discards the mounted image.
  - Cancelling is audited (`build.cancel`).
- **The consent text lists at most 25 changes**, then "… and N more". A large package stays readable.
- **The installer copies the layer the service runs from:** `builder`, `provisioning`, `tools/common` and
  the analyzer settings, into `%ProgramFiles%\GuildaOS`, and checks that folder is admin-only. It
  creates `overlay\packages` and `builds\out` with their ACLs.
  - Overlay: `O:SYG:SYD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)`.
  - Build output: the overlay ACL plus read for Users.

### The builder

- **`New-GuildaIso -LocalPackagesPath`.** Stage 06 **checks every package again** and copies it to
  `layer\local\<Name>`. It records each package's name, version and file hashes in `build.json`.
  - An invalid package stops the build, and the mounted image is discarded.
- Local packages are **not applied while Windows installs**. After installing, the user runs
  `Invoke-GuildaProvision -LocalPackage <Name>`. This matches "no autounattend in AI builds".

### Commands

- **`guilda local`:**
  - `init`, `list`, `validate`, `history`, `undo` and `delete`, on the repository;
  - `apply` and `unapply`, to the overlay through GuildaPrivSvc;
  - `build <pkg…> --iso --edition`, `build-status` and `build-cancel`.

  These replace spec §8.8's `guilda iso rebuild`; a build is always made of local packages.
- **AI tools:** `system_local_package` (apply or remove), `system_iso_rebuild` and
  `system_iso_build_status`.

## Accepted risks

1. **Modules load from the user's repository** (owner's choice). Code the assistant wrote runs in the
   user's next PowerShell session with the user's rights, before anything is applied system-wide. What
   limits it:
   - the user is always asked first;
   - the analyzer and AST scan;
   - git history and undo;
   - the user's own rights: the module has no administrator rights unless the user's session does.

   The scan is static, so a determined author can get around it. Its job is to stop accidents and plain
   attempts, not a hostile author.
2. **Conflicts are not resolved for the user.** After an update, an override keeps winning until the user
   changes or removes it. The diff is shown every time the package is applied. Spec §8.8 wanted
   AI-assisted resolution: the AI can read the diff and propose an edit, which is an ordinary, asked
   `local_write`.
3. **The local ISO is not signed and not published.** It stays in `builds\out`. It is unmodified Windows
   media, with a GuildaOS layer added inside `install.wim` (ADR-0002, ADR-0011).

## Checks left for the VM (⏳)

- DISM mounts and services an image from GuildaPrivSvc under its trimmed LocalSystem privileges (ADR-0013).
  If a privilege is missing, the service's required-privilege list is widened only by what DISM needs, and
  this ADR is updated.
- `ensure_module_path`: a new terminal sees the packages folder, and `Import-Module Guilda.Local.X` loads
  it. With a newer version in the all-users folder, the newer one wins.
- `Invoke-GuildaProvision -LocalPackage` applies a package, prints the override diff, and `-Undo` reverts
  the module and the file.
- The whole W9 acceptance path: add a function, validate, apply, `guilda local build`, install the new
  ISO in a fresh VM, then `-LocalPackage` brings the function back.

## Consequences

- The shipped sources, the service and its policy stay out of the AI's reach. Self-modification happens
  only through packages the user can read, diff and revert.
- The builder now has two inputs from outside the repository: the official ISO and local packages. Both
  are checked inside the builder.
- W10 can build on the same operations, for example to show `build.json` and the override diffs in the
  shell.
