# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

###########################################################################
# EXPLORER.COMPATIBILITY.TESTS.PS1
# THE DEPRECATED START-FINOPSMULTITOOL COMMAND
###########################################################################
# Start-FinOpsExplorer is replaced by a mock, so no sign-in, scan, or
# console output runs.
###########################################################################
Describe 'Deprecated Start-FinOpsMultitool' {
    BeforeAll {
        . (Join-Path $PSScriptRoot '../Public/Start-FinOpsExplorer.ps1')
        . (Join-Path $PSScriptRoot '../Public/Start-FinOpsMultitool.ps1')
        $script:Deprecation = 'Start-FinOpsMultitool is deprecated*Use Start-FinOpsExplorer instead.'
    }

    It 'Passes every parameter to Start-FinOpsExplorer and then warns' {
        Mock Start-FinOpsExplorer { }

        Start-FinOpsMultitool -SubscriptionId '00000000-0000-0000-0000-000000000001' -OutputPath 'TestDrive:\reports' `
            -Scans 'Get-IdleVMs', 'Get-OrphanedResources' -DataSource Export -NonInteractive -Accessible `
            -WarningVariable warned -WarningAction SilentlyContinue

        Should -Invoke Start-FinOpsExplorer -Times 1 -Exactly -ParameterFilter {
            $SubscriptionId -eq '00000000-0000-0000-0000-000000000001' -and $OutputPath -eq 'TestDrive:\reports' -and
            ($Scans -join ',') -eq 'Get-IdleVMs,Get-OrphanedResources' -and $DataSource -eq 'Export' -and
            $NonInteractive.IsPresent -and $Accessible.IsPresent
        }
        @($warned).Count | Should -Be 1
        "$warned" | Should -BeLike $script:Deprecation
    }

    It 'Warns even when Start-FinOpsExplorer fails' {
        Mock Start-FinOpsExplorer { throw 'Scan failed.' }

        $failure = $null
        try { Start-FinOpsMultitool -NonInteractive -WarningVariable warned -WarningAction SilentlyContinue } catch { $failure = $_ }

        "$failure" | Should -Be 'Scan failed.'
        "$warned" | Should -BeLike $script:Deprecation
    }

    It 'Accepts the same parameters as Start-FinOpsExplorer' {
        $common = [Management.Automation.PSCmdlet]::CommonParameters
        $explorer = @((Get-Command Start-FinOpsExplorer -CommandType Function).Parameters.Keys | Where-Object { $_ -notin $common } | Sort-Object)
        $wrapper = @((Get-Command Start-FinOpsMultitool -CommandType Function).Parameters.Keys | Where-Object { $_ -notin $common } | Sort-Object)
        $wrapper | Should -Be $explorer
    }
}
