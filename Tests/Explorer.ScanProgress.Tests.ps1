# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

###########################################################################
# EXPLORER.SCANPROGRESS.TESTS.PS1
# KEEPING WEB REQUEST PROGRESS BARS OUT OF THE SCAN OUTPUT
###########################################################################
# The scans run in FinOpsMultitool.psm1, so a progress preference set by the
# launcher doesn't reach them. These tests load Invoke-WithoutWebProgress
# from Explorer's launcher and run it against a stand-in module.
###########################################################################
Describe 'Hiding web request progress during scans' {
    BeforeAll {
        $launcher = Join-Path $PSScriptRoot '../Private/FinOpsMultitool/Invoke-FinOpsMultitool.ps1'
        $ast = [Management.Automation.Language.Parser]::ParseFile($launcher, [ref]$null, [ref]$null)
        foreach ($definition in $ast.FindAll({
                    param($node)
                    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-WithoutWebProgress'
                }, $true)) {
            . ([scriptblock]::Create($definition.Extent.Text))
        }
    }

    BeforeEach {
        $script:GlobalProgress = $global:ProgressPreference
        $global:ProgressPreference = 'Continue'
        $script:ScanModule = New-Module -Name 'FinOpsProgressProbe' -ScriptBlock {
            function Get-ScanProgressPreference { $ProgressPreference }
        } | Import-Module -PassThru
    }

    AfterEach {
        Remove-Module -ModuleInfo $script:ScanModule -ErrorAction SilentlyContinue
        $global:ProgressPreference = $script:GlobalProgress
    }

    It 'Silences progress for functions in the scan module during the run' {
        Invoke-WithoutWebProgress -Module $script:ScanModule -ScriptBlock { Get-ScanProgressPreference } | Should -Be 'SilentlyContinue'
    }

    It 'Restores the module after a run that <Outcome>' -ForEach @(
        @{ Outcome = 'completes'; Fails = $false }
        @{ Outcome = 'fails'; Fails = $true }
    ) {
        $run = if ($Fails) { { throw 'Scan stopped.' } } else { { 'done' } }
        if ($Fails) { { Invoke-WithoutWebProgress -Module $script:ScanModule -ScriptBlock $run } | Should -Throw 'Scan stopped.' }
        else { Invoke-WithoutWebProgress -Module $script:ScanModule -ScriptBlock $run | Should -Be 'done' }

        Get-ScanProgressPreference | Should -Be 'Continue'
        & $script:ScanModule { Get-Variable -Name ProgressPreference -Scope Script -ErrorAction Ignore } | Should -BeNullOrEmpty
        $global:ProgressPreference | Should -Be 'Continue'
    }

    It 'Puts back a preference the module had already set' {
        & $script:ScanModule { $script:ProgressPreference = 'Stop' }

        Invoke-WithoutWebProgress -Module $script:ScanModule -ScriptBlock { Get-ScanProgressPreference } | Should -Be 'SilentlyContinue'

        Get-ScanProgressPreference | Should -Be 'Stop'
    }

    It 'Runs the scan unchanged when the module object is <Case>' -ForEach @(
        @{ Case = 'missing'; Value = $null }
        @{ Case = 'not a module'; Value = [pscustomobject]@{ Name = 'FinOpsMultitool' } }
    ) {
        Mock Get-Module { [pscustomobject]@{ Name = 'FinOpsMultitool' } }

        Invoke-WithoutWebProgress -Module $Value -ScriptBlock { 'scan output' } | Should -Be 'scan output'
    }
}
