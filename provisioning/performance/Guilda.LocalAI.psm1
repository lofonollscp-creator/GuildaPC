# SPDX-License-Identifier: GPL-3.0-or-later
# GuildaOS local AI advisor (W12, ADR-0023): which Ollama models fit this PC's graphics memory and RAM, so
# the assistant can run with no API key and nothing leaving the PC. It reads the hardware and suggests;
# 'guilda ai use <model>' (Python, guilda-cli) writes the choice to core.toml.

#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Guilda.Performance.psm1')

# Example models, by the memory they need at Ollama's default 4-bit quantisation. Names are the ones Ollama's
# own documentation uses (docs/verification/2026-12-w12.md); sizes are estimates (about 0.6 GB per billion
# parameters plus room for the context). 'ollama show <model>' gives the exact size before you pull it.
$script:Models = @(
    @{ Model = 'gemma4:e2b'; Params = 'e2B'; NeedGB = 3; Note = @{ es = 'Muy ligero; va bien hasta sin gráfica.'; en = 'Very light; fine even without a graphics card.' } }
    @{ Model = 'llama3.2'; Params = '3B'; NeedGB = 3; Note = @{ es = 'Ligero y rápido para tareas sencillas.'; en = 'Light and fast for simple tasks.' } }
    @{ Model = 'llama3.1:8b'; Params = '8B'; NeedGB = 6; Note = @{ es = 'Buen equilibrio para el día a día.'; en = 'A good balance for daily work.' } }
    @{ Model = 'mistral'; Params = '7B'; NeedGB = 6; Note = @{ es = 'Alternativa de tamaño parecido.'; en = 'An alternative of a similar size.' } }
    @{ Model = 'gemma4:31b'; Params = '31B'; NeedGB = 22; Note = @{ es = 'El más capaz de la lista; necesita una gráfica grande.'; en = 'The most capable here; needs a large graphics card.' } }
)

function Get-GuildaGpuMemory {
    <#
    .SYNOPSIS
        Graphics adapters with their dedicated memory in GB. Read-only.
    .NOTES
        Win32_VideoController.AdapterRAM is a 32-bit value and stops at 4 GB, so the display driver's
        HardwareInformation.qwMemorySize registry value is read first (⏳ checked in a VM and on real GPUs).
    #>
    [CmdletBinding()]
    param()
    $class = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    $fromRegistry = @(Get-ChildItem -LiteralPath $class -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^\d{4}$' } | ForEach-Object {
            $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
            if ($p -and $p.PSObject.Properties['DriverDesc'] -and $p.PSObject.Properties['HardwareInformation.qwMemorySize']) {
                @{ Name = [string]$p.DriverDesc; VramGB = [math]::Round([double]$p.'HardwareInformation.qwMemorySize' / 1GB, 1) }
            }
        })
    if ($fromRegistry.Count) { return $fromRegistry }
    @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object {
            @{ Name = [string]$_.Name; VramGB = if ($_.AdapterRAM) { [math]::Round([double]$_.AdapterRAM / 1GB, 1) } else { 0 } }
        })
}

function Get-GuildaAiHardware {
    <# The largest dedicated graphics memory and the installed RAM. #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()
    if (-not $IsWindows) { throw 'The local AI advisor reads Windows hardware.' }
    $gpus = @(Get-GuildaGpuMemory)
    $ram = try { [math]::Round((Get-CimInstance -ClassName Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1) } catch { $null }
    @{ Gpus = $gpus; VramGB = if ($gpus.Count) { ($gpus | ForEach-Object { $_.VramGB } | Measure-Object -Maximum).Maximum } else { 0 }; RamGB = $ram }
}

function Get-GuildaAiModelAdvice {
    <#
    .SYNOPSIS
        Which example models fit, and the largest model size that fits. Pure.
    .NOTES
        A graphics card with at least 4 GB counts as "GPU"; below that (integrated graphics share system
        memory) the model runs on the processor from RAM, which works but is several times slower. On the
        processor half the RAM is budgeted, so Windows and your apps keep the rest.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [double]$VramGB = 0,
        [double]$RamGB = 0,
        [ValidateSet('es', 'en')][string]$Language = (Get-GuildaPerformanceLanguage)
    )
    $onGpu = $VramGB -ge 4
    $budget = if ($onGpu) { $VramGB - 1 } else { [math]::Max(0, $RamGB / 2 - 1) }
    $maxB = [math]::Max(0, [math]::Floor(($budget - 1) / 0.6))
    $fits = @($script:Models | Where-Object { $_.NeedGB -le $budget } | ForEach-Object {
            [pscustomobject]@{ Model = $_.Model; Params = $_.Params; NeedGB = $_.NeedGB; Note = $_.Note[$Language] }
        })
    $best = $fits | Sort-Object NeedGB -Descending | Select-Object -First 1
    $es = $Language -eq 'es'
    $where = if ($onGpu) { if ($es) { "la gráfica ($VramGB GB)" } else { "the graphics card ($VramGB GB)" } } else { if ($es) { "el procesador, con la RAM ($RamGB GB); irá más lento que con una gráfica" } else { "the processor, from RAM ($RamGB GB); slower than with a graphics card" } }
    $summary = if (-not $fits.Count) {
        if ($es) { 'Este PC tiene poca memoria para un modelo local: usa un proveedor en la nube con tu clave.' } else { 'This PC has too little memory for a local model: use a cloud provider with your key.' }
    } elseif ($es) { "Los modelos irán en $where. Caben modelos de hasta unos $maxB B parámetros (4 bits). Sugerido: $($best.Model)." }
    else { "Models will run on $where. Models up to about $maxB B parameters fit (4-bit). Suggested: $($best.Model)." }
    [pscustomobject]@{
        OnGpu     = $onGpu
        BudgetGB  = [math]::Round($budget, 1)
        MaxParamsB = $maxB
        Suggested = if ($best) { $best.Model } else { $null }
        Models    = $fits
        Summary   = $summary
        Next      = if ($best) { @("ollama pull $($best.Model)", "guilda ai use $($best.Model) --default") } else { @() }
    }
}

Export-ModuleMember -Function Get-GuildaGpuMemory, Get-GuildaAiHardware, Get-GuildaAiModelAdvice
