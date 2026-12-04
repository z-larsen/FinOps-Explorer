# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

<#
    .SYNOPSIS
    Deprecated. Use Start-FinOpsExplorer.

    .DESCRIPTION
    Start-FinOpsMultitool is deprecated and will be removed in a future release. It
    accepts the same parameters, runs Start-FinOpsExplorer, and then shows a
    deprecation warning. Update existing scripts to call Start-FinOpsExplorer.

    .PARAMETER SubscriptionId
    Optional subscription ID in the current tenant.

    .PARAMETER OutputPath
    Optional local parent directory for reports.

    .PARAMETER Scans
    Optional list of scans to run.

    .PARAMETER DataSource
    Optional data source: Hub, Export, API, or GraphOnly.

    .PARAMETER NonInteractive
    Runs without prompting.

    .PARAMETER Accessible
    Uses numbered prompts instead of interactive arrow-key menus.

    .EXAMPLE
    Start-FinOpsMultitool -NonInteractive -Scans Get-OrphanedResources

    Runs Start-FinOpsExplorer with these options, and then warns that
    Start-FinOpsMultitool is deprecated.
#>
function Start-FinOpsMultitool {
    [CmdletBinding()]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Deprecated wrapper for a read-only interactive scanner.')]
    [OutputType([void])]
    param(
        [Parameter()]
        [string]$SubscriptionId,

        [Parameter()]
        [string]$OutputPath,

        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string[]]$Scans,

        [Parameter()]
        [ValidateSet('Hub', 'Export', 'API', 'GraphOnly')]
        [string]$DataSource,

        [Parameter()]
        [switch]$NonInteractive,

        [Parameter()]
        [switch]$Accessible
    )

    if (-not (Get-Command -Name 'Start-FinOpsExplorer' -CommandType Function -ErrorAction SilentlyContinue)) {
        $explorerScript = Join-Path -Path $PSScriptRoot -ChildPath 'Start-FinOpsExplorer.ps1'
        if (-not (Test-Path -LiteralPath $explorerScript -PathType Leaf)) {
            throw "FinOps Explorer entry point not found at '$explorerScript'. The module installation may be incomplete."
        }
        . $explorerScript
    }

    try {
        Start-FinOpsExplorer @PSBoundParameters
    }
    finally {
        # Warn afterward: the TUI clears the screen when it starts.
        Write-Warning 'Start-FinOpsMultitool is deprecated and will be removed in a future release. Use Start-FinOpsExplorer instead.'
    }
}
