# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS profile "dev" (W2, spec 7.5): editors, toolchains, containers and WSL2. No GuildaOS AI
# layer yet (W4+); Claude Code is installed as a third-party developer tool.
# Includes "essentials" (Git, PowerShell 7...). Run "full" to get every profile at once.
@{
    Description = 'GuildaOS dev: VS Code (telemetry off by policy), Claude Code, CLI tools, Python/Node/Go/Rust/Java/.NET, Podman, WSL2 Ubuntu 26.04, Hyper-V.'
    Version     = '1.0.0'
    Includes    = @('essentials')
    Settings    = @(
        # ---------------------------------------------------------------- editors -----------
        @{ Id = 'dev.vscode'; Type = 'WinGetPackage'; PackageId = 'Microsoft.VisualStudioCode'
            Description = 'Visual Studio Code (system installer).'; Explain = 'Editor VS Code para todos los usuarios.'; Linux = 'Repositorio apt de Microsoft o VSCodium.' }
        @{ Id = 'dev.vscode-telemetry-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\Microsoft\VSCode'; Name = 'TelemetryLevel'; Kind = 'String'; Value = 'off'
            Description = 'VS Code policy TelemetryLevel = off (VS Code 1.99+). Also applies to Microsoft extensions that honour telemetry.telemetryLevel. Users cannot turn it back on.'
            Explain = 'Política de VS Code: telemetría desactivada y bloqueada (el ajuste aparece gris con "gestionado por la organización").'; Linux = '/etc/vscode/policy.json con {"TelemetryLevel": "off"} (VS Code 1.106+).' }
        @{ Id = 'dev.vscode-feedback-off'; Type = 'Registry'; Hive = 'Machine'; Path = 'SOFTWARE\Policies\Microsoft\VSCode'; Name = 'EnableFeedback'; Kind = 'DWord'; Value = 0
            Description = 'VS Code policy EnableFeedback = false (no surveys or issue-reporter prompts).'; Explain = 'Sin encuestas ni peticiones de opinión en VS Code.'; Linux = '/etc/vscode/policy.json.' }
        @{ Id = 'dev.neovim'; Type = 'WinGetPackage'; PackageId = 'Neovim.Neovim'
            Description = 'Neovim.'; Explain = 'Editor Neovim para terminal.'; Linux = 'apt install neovim.' }
        @{ Id = 'dev.jetbrains-toolbox'; Type = 'WinGetPackage'; PackageId = 'JetBrains.Toolbox'; Scope = 'Any'; Optional = $true
            Description = 'JetBrains Toolbox (optional).'; Explain = 'Gestor de IDEs de JetBrains (opcional).'; Linux = 'Tarball de JetBrains.' }
        @{ Id = 'dev.vs-community'; Type = 'WinGetPackage'; PackageId = 'Microsoft.VisualStudio.Community'; Optional = $true
            Description = 'Visual Studio Community (optional; licence limits use by organisations).'; Explain = 'Visual Studio Community (opcional; gratis para uso personal, académico y open source).'; Linux = 'Sin equivalente; Rider o VS Code.' }
        @{ Id = 'dev.vs-buildtools'; Type = 'WinGetPackage'; PackageId = 'Microsoft.VisualStudio.BuildTools'; Optional = $true
            Description = 'Visual Studio Build Tools (optional; MSVC linker for Rust/C++). Add the "Desktop development with C++" workload in the installer.'; Explain = 'Compilador de C++ de Microsoft (opcional; lo necesita Rust con el destino MSVC).'; Linux = 'apt install build-essential.' }

        # ---------------------------------------------------------------- AI for developers --
        @{ Id = 'dev.claude-code'; Type = 'WinGetPackage'; PackageId = 'Anthropic.ClaudeCode'; Scope = 'Any'
            Description = 'Claude Code (native Windows build). Check it with "claude doctor"; sign in on first run, no key is stored by GuildaOS.'; Explain = 'Claude Code nativo. Compruébalo con "claude doctor"; inicias sesión al abrirlo.'; Linux = 'curl -fsSL https://claude.ai/install.sh | bash.' }
        @{ Id = 'dev.ollama'; Type = 'WinGetPackage'; PackageId = 'Ollama.Ollama'; Scope = 'Any'; Optional = $true
            Description = 'Ollama local models (optional).'; Explain = 'Modelos de IA locales (opcional).'; Linux = 'Script oficial de Ollama.' }
        @{ Id = 'dev.llama-cpp'; Type = 'WinGetPackage'; PackageId = 'ggml.llamacpp'; Scope = 'Any'; Optional = $true
            Description = 'llama.cpp (optional).'; Explain = 'llama.cpp para modelos GGUF (opcional).'; Linux = 'Compilar desde el código o paquete de la distro.' }

        # ---------------------------------------------------------------- CLI tools ---------
        @{ Id = 'dev.github-cli'; Type = 'WinGetPackage'; PackageId = 'GitHub.cli'
            Description = 'GitHub CLI (gh).'; Explain = 'Cliente de GitHub en terminal.'; Linux = 'apt install gh.' }
        @{ Id = 'dev.cmake'; Type = 'WinGetPackage'; PackageId = 'Kitware.CMake'
            Description = 'CMake.'; Explain = 'Generador de proyectos de compilación.'; Linux = 'apt install cmake.' }
        @{ Id = 'dev.ninja'; Type = 'WinGetPackage'; PackageId = 'Ninja-build.Ninja'; Scope = 'Any'
            Description = 'Ninja build system.'; Explain = 'Sistema de compilación Ninja.'; Linux = 'apt install ninja-build.' }
        @{ Id = 'dev.jq'; Type = 'WinGetPackage'; PackageId = 'jqlang.jq'; Scope = 'Any'
            Description = 'jq JSON processor.'; Explain = 'Procesador de JSON.'; Linux = 'apt install jq.' }
        @{ Id = 'dev.yq'; Type = 'WinGetPackage'; PackageId = 'MikeFarah.yq'; Scope = 'Any'
            Description = 'yq YAML processor.'; Explain = 'Procesador de YAML.'; Linux = 'snap/binario de yq.' }
        @{ Id = 'dev.ripgrep'; Type = 'WinGetPackage'; PackageId = 'BurntSushi.ripgrep.MSVC'; Scope = 'Any'
            Description = 'ripgrep (rg).'; Explain = 'Búsqueda rápida en código.'; Linux = 'apt install ripgrep.' }
        @{ Id = 'dev.fd'; Type = 'WinGetPackage'; PackageId = 'sharkdp.fd'; Scope = 'Any'
            Description = 'fd file finder.'; Explain = 'Alternativa rápida a find.'; Linux = 'apt install fd-find.' }
        @{ Id = 'dev.fzf'; Type = 'WinGetPackage'; PackageId = 'junegunn.fzf'; Scope = 'Any'
            Description = 'fzf fuzzy finder.'; Explain = 'Buscador difuso interactivo.'; Linux = 'apt install fzf.' }
        @{ Id = 'dev.shellcheck'; Type = 'WinGetPackage'; PackageId = 'koalaman.shellcheck'; Scope = 'Any'
            Description = 'ShellCheck.'; Explain = 'Linter de scripts bash.'; Linux = 'apt install shellcheck.' }
        @{ Id = 'dev.sqlite'; Type = 'WinGetPackage'; PackageId = 'SQLite.SQLite'; Scope = 'Any'
            Description = 'sqlite3 command-line shell.'; Explain = 'Cliente de SQLite.'; Linux = 'apt install sqlite3.' }
        @{ Id = 'dev.dbeaver'; Type = 'WinGetPackage'; PackageId = 'DBeaver.DBeaver.Community'
            Description = 'DBeaver Community database client.'; Explain = 'Cliente gráfico de bases de datos.'; Linux = 'Flatpak o .deb de DBeaver.' }

        # ---------------------------------------------------------------- languages ---------
        @{ Id = 'dev.uv'; Type = 'WinGetPackage'; PackageId = 'astral-sh.uv'; Scope = 'Any'
            Description = 'uv Python package and project manager (also replaces pipx: "uv tool install").'; Explain = 'Gestor de Python y de entornos; "uv tool install" sustituye a pipx.'; Linux = 'curl -LsSf https://astral.sh/uv/install.sh | sh.' }
        @{ Id = 'dev.python'; Type = 'WinGetPackage'; PackageId = 'Python.Python.3.14'
            Description = 'Python 3.14.'; Explain = 'Python 3.14 (GuildaOS pide 3.12 o superior).'; Linux = 'apt install python3.' }
        @{ Id = 'dev.node'; Type = 'WinGetPackage'; PackageId = 'OpenJS.NodeJS.LTS'
            Description = 'Node.js LTS.'; Explain = 'Node.js, versión de soporte largo.'; Linux = 'NodeSource o nvm.' }
        @{ Id = 'dev.go'; Type = 'WinGetPackage'; PackageId = 'GoLang.Go'
            Description = 'Go.'; Explain = 'Lenguaje Go.'; Linux = 'Tarball oficial de go.dev.' }
        @{ Id = 'dev.rustup'; Type = 'WinGetPackage'; PackageId = 'Rustlang.Rustup'; Scope = 'Any'
            Description = 'rustup (Rust toolchain manager). The MSVC target needs dev.vs-buildtools.'; Explain = 'Instalador de Rust; para enlazar necesita las Build Tools (opcional dev.vs-buildtools).'; Linux = 'curl https://sh.rustup.rs | sh.' }
        @{ Id = 'dev.jdk'; Type = 'WinGetPackage'; PackageId = 'EclipseAdoptium.Temurin.25.JDK'
            Description = 'Eclipse Temurin JDK 25 (LTS).'; Explain = 'Java 25 LTS (OpenJDK de Adoptium).'; Linux = 'apt install openjdk-25-jdk.' }
        @{ Id = 'dev.dotnet'; Type = 'WinGetPackage'; PackageId = 'Microsoft.DotNet.SDK.10'
            Description = '.NET 10 SDK (LTS).'; Explain = 'SDK de .NET 10 (soporte largo).'; Linux = 'apt install dotnet-sdk-10.0.' }

        # ---------------------------------------------------------------- containers & VMs --
        @{ Id = 'dev.virtual-machine-platform'; Type = 'OptionalFeature'; FeatureName = 'VirtualMachinePlatform'; State = 'Enabled'
            Description = 'Virtual Machine Platform (needed by WSL2).'; Explain = 'Plataforma de máquina virtual, base de WSL2.'; Linux = 'KVM (módulo kvm del kernel).' }
        @{ Id = 'dev.hyper-v'; Type = 'OptionalFeature'; FeatureName = 'Microsoft-Hyper-V-All'; State = 'Enabled'; Editions = @('Pro', 'Enterprise', 'Education')
            Description = 'Hyper-V (test VMs, isolated labs).'; Explain = 'Hyper-V para máquinas virtuales de pruebas.'; Linux = 'KVM + libvirt + virt-manager.' }
        @{ Id = 'dev.wsl'; Type = 'WinGetPackage'; PackageId = 'Microsoft.WSL'
            Description = 'Windows Subsystem for Linux (current WSL package).'; Explain = 'WSL actualizado (el paquete, no la versión integrada antigua).'; Linux = 'Es Linux.' }
        @{ Id = 'dev.wsl-ubuntu'; Type = 'WslDistribution'; Distribution = 'Ubuntu-26.04'
            Description = 'Ubuntu 26.04 LTS in WSL2 (not launched; you create your Linux user on first start).'; Explain = 'Ubuntu 26.04 dentro de WSL2. Al abrirlo por primera vez creas tu usuario Linux.'; Linux = 'Es la misma Ubuntu que la edición Linux de GuildaOS.' }
        @{ Id = 'dev.podman'; Type = 'WinGetPackage'; PackageId = 'RedHat.Podman'
            Description = 'Podman CLI (ADR-0008: default container engine).'; Explain = 'Motor de contenedores Podman (por defecto en GuildaOS).'; Linux = 'apt install podman.' }
        @{ Id = 'dev.podman-desktop'; Type = 'WinGetPackage'; PackageId = 'RedHat.Podman-Desktop'; Scope = 'Any'
            Description = 'Podman Desktop.'; Explain = 'Interfaz gráfica de Podman.'; Linux = 'Flatpak de Podman Desktop.' }
        @{ Id = 'dev.docker-desktop'; Type = 'WinGetPackage'; PackageId = 'Docker.DockerDesktop'; Optional = $true
            Description = 'Docker Desktop (optional; its licence requires a paid plan in larger companies).'; Explain = 'Docker Desktop (opcional; de pago en empresas grandes).'; Linux = 'docker-ce desde el repositorio de Docker.' }
    )
}
