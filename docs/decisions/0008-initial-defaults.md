# ADR-0008: Initial defaults from spec §15 (accepted as proposed)

- **Status:** accepted (owner did not change the spec §15 proposals, 2026-12-10)
- **Date:** 2026-12-10
- **Milestone:** W0

| # | Topic | Decision |
|---|---|---|
| 1 | Strategy | Layer plus local builder (ADR-0001) |
| 2 | Edition | Pro on the PC, Enterprise Evaluation in VMs (ADR-0002) |
| 3 | Use | Academic, personal, non-commercial. No images published |
| 4 | UI | WinUI 3 **and** Tauri 2 (ADR-0003) |
| 5 | Core | Python core plus a .NET service (ADR-0004) |
| 6 | Containers | **Podman Desktop** by default. Docker Desktop opt-in, because its license limits use in larger companies |
| 7 | Edge, Copilot, Recall, OneDrive | **Copilot and Recall removed or disabled** with supported policies and optional features. **Edge and OneDrive kept** unless the user asks (removing Edge affects WebView2 and is region-dependent) |
| 8 | AI autonomy default | **Cauteloso** (cautious) |
| 9 | Third-party shell mods (Windhawk, ExplorerPatcher) | **Off**, opt-in only, flagged unsupported |
| 10 | Architecture | **x64** (ARM64 on the roadmap) |
| 11 | Code license | Mixed (ADR-0005) |

## Other notes recorded at W0

- **Local account at install.** Microsoft removed `oobe\bypassnro` (2025) and
  `ms-cxh:localonly` (October 2025). GuildaOS does not rely on bypass tricks: it uses the
  documented `LocalAccounts` element of the `oobeSystem` pass in `autounattend.xml`. Community
  reports disagree on whether this still works on 25H2 and later, so it is the **first thing W1
  tests in the VM**. If it fails, the owner is asked (fallback: create the Microsoft account at
  OOBE and add the local account afterwards).
- **Claude Code** has a native Windows installer (`irm https://claude.ai/install.ps1 | iex`).
  Git for Windows is recommended so that it can use bash. The W2 `dev` profile uses it, and checks
  the result with `claude doctor`, because the script has been reported to print success on failure.
