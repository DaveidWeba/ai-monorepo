<#
.SYNOPSIS
    {{PROJECT_NAME}} - {{PROJECT_DESCRIPTION}}

.DESCRIPTION
    Production-ready PowerShell automation script designed for unattended RMM execution
    (e.g. Datto RMM PowerShell component running as SYSTEM). Compatible with Windows
    PowerShell 5.1 and PowerShell 7+.
#>

[CmdletBinding()]
param(
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-Main {
    param([bool]$IsDryRun = $false)

    $mode = if ($IsDryRun) { 'DRY-RUN' } else { 'LIVE' }
    Write-Output "{{PROJECT_NAME}}: ready ($mode)"
    return 0
}

if ($MyInvocation.InvocationName -ne '.') {
    $envDryRun = ($env:dryRun -match '^(?i:1|true|yes)$') -or $DryRun.IsPresent
    $exitCode = Invoke-Main -IsDryRun $envDryRun
    exit $exitCode
}
