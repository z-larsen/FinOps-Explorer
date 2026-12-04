# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

###########################################################################
# GET-SCANSOURCE.PS1
# WHERE EACH SCAN READS ITS DATA, AND HOW LONG IT TOOK
###########################################################################
# Purpose: Label each scan with the source it reads, so the scan menu and the
#          progress lines can show it, and warn before a run that makes live
#          API calls.
#
# Description:
# A FinOps hub or a Cost Management export supplies only the cost views it
# holds. Every other scan calls Azure while it runs (Resource Graph, Azure
# Monitor, Advisor, policy, carbon, Cost Management, and billing APIs), even
# when a hub or an export is the selected source. Azure limits how often Cost
# Management and billing APIs can be called, so across many subscriptions
# those scans take the longest.
#
# Labels:
#   hub             Reads the selected FinOps hub.
#   hub + live API  Reads the hub, then calls Azure while the scan runs. Cost Data
#                   from hub storage adds Cost Management's forecast this way, and
#                   Savings Plans reads plans and recommendations from Azure.
#   export          Reads the selected Cost Management export.
#   live API        Calls Azure while the scan runs.
#   not available   The selected source can't supply it.
#
# A hub scan can still send a quick Resource Graph query. Loading hub storage
# counts tagged resources, and AI Workload Metrics finds the AI resources whose
# hub costs it reads. Each is one query, not one per subscription.
#
# -- Functions -----------------------------------------------------------
# Get-ScanSourceLabel   -> one of the labels above, or '' when unknown
# Get-LiveApiNotice     -> a notice, or $null when no selected scan makes live API calls
# Format-ScanDuration   -> a scan's run time for the run screen and reports
# Get-ScanRunTime       -> the run's recorded times, slowest first
###########################################################################

function Get-ScanSourceLabel {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][object]$Module,
        [AllowNull()][hashtable]$DataSource
    )

    if ($Module.Source) { return [string]$Module.Source }
    $fn = [string]$Module.Fn
    $source = if ($DataSource) { [string]$DataSource.Source } else { '' }
    if ($source -eq 'Hub') {
        # A Kusto endpoint returns summaries only. The storage reader loads the hub's
        # rows, which the tag inventory and the AI metrics also read.
        $kusto = ($DataSource.HubProvider -and $DataSource.HubProvider.Found) -or -not [string]::IsNullOrWhiteSpace($env:FINOPS_HUB_KUSTO_URI)
        if ($fn -eq 'Get-CostData' -and -not $kusto) { return 'hub + live API' }
        if ($fn -in @('Get-CostData', 'Get-ResourceCosts', 'Get-CostByTag')) { return 'hub' }
        if ($fn -eq 'Get-AIWorkloadMetrics') { if ($kusto) { return 'not available' } return 'hub' }
        if (-not $kusto -and $fn -in @('Get-TagInventory', 'Get-TagRecommendations')) { return 'hub' }
        # Savings come from the hub; plans, utilization, and recommendations come from Azure.
        if ($fn -eq 'Get-SavingsPlanReview') { return 'hub + live API' }
        return 'live API'
    }
    if ($source -eq 'Export') {
        if ($fn -in @('Get-CostData', 'Get-ResourceCosts', 'Get-CostByTag', 'Get-CostTrend')) { return 'export' }
        return 'live API'
    }
    if ($source) { return 'live API' }
    # Without a known source, only a scan already marked as live can be labeled.
    if ($Module.LiveApi) { return 'live API' }
    return ''
}

function Get-LiveApiNotice {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Modules,
        [AllowNull()][hashtable]$DataSource,
        [int]$SubscriptionCount,
        # The hub rows didn't load, so Orphaned Resources reads its costs from Cost Management.
        [switch]$OrphanCostsFromApi
    )

    $selected = @($Modules | Where-Object { $_.Selected })
    $labels = @(foreach ($module in $selected) { Get-ScanSourceLabel -Module $module -DataSource $DataSource })
    $live = @(for ($i = 0; $i -lt $selected.Count; $i++) { if ($labels[$i] -like '*live API') { $selected[$i] } })
    if ($live.Count -eq 0) { return $null }

    $costApiScans = @('Get-CostData', 'Get-ResourceCosts', 'Get-CostByTag', 'Get-CostTrend', 'Get-UnitEconomics', 'Get-AIWorkloadMetrics',
        'Get-ReservationAdvice', 'Get-CommitmentUtilization', 'Get-SavingsRealized', 'Get-SavingsPlanReview', 'Get-BudgetStatus', 'Get-BudgetHistory',
        'Get-AnomalyAlerts', 'Get-BillingStructure', 'Get-ContractInfo', 'Get-MaccCommitment',
        'Get-VmCostBreakdown', 'Get-SharedCostAllocation', 'Get-UsageProportionalAllocation')
    # Orphaned Resources looks up each subscription's orphan costs with the API; a hub supplies them instead.
    if (($DataSource -and $DataSource.Source -eq 'API') -or $OrphanCostsFromApi) { $costApiScans += 'Get-OrphanedResources' }
    $slow = @($live | Where-Object { $_.Fn -in $costApiScans }).Count
    $read = @($labels | ForEach-Object { if ($_ -like 'hub*') { 'hub' } elseif ($_ -eq 'export') { 'export' } } | Select-Object -First 1)

    $scope = if ($SubscriptionCount -gt 1) { " across $SubscriptionCount subscriptions" } else { '' }
    $text = if ($selected.Count -eq 1) { "The selected scan makes live API calls$scope" }
    elseif ($live.Count -eq $selected.Count) { "All $($selected.Count) selected scans make live API calls$scope" }
    elseif ($live.Count -eq 1) { "1 of $($selected.Count) selected scans makes live API calls$scope" }
    else { "$($live.Count) of $($selected.Count) selected scans make live API calls$scope" }
    $text += if ($read) { ", so this run can take much longer than reading the $($read[0])." } else { ', so this run can take a long time.' }

    if ($slow -eq 0) { return $text }
    if ($slow -eq $live.Count) {
        $who = if ($slow -eq 1) { 'It calls' } else { 'All of them call' }
        return "$text $who Cost Management or billing APIs, and Azure limits how often those can be called."
    }
    $who = if ($slow -eq 1) { '1 of them calls' } else { "$slow of them call" }
    $takes = if ($slow -eq 1) { 'it takes' } else { 'they take' }
    return "$text $who Cost Management or billing APIs. Azure limits how often those can be called, so $takes the longest."
}

function Format-ScanDuration {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Seconds)

    $value = 0.0
    if ($null -eq $Seconds -or -not [double]::TryParse([string]$Seconds, [Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture, [ref]$value) -or $value -lt 0) {
        return 'Not recorded'
    }
    $whole = [long][math]::Round($value)
    if ($whole -lt 1) { return 'under 1 sec' }
    if ($whole -lt 60) { return "$whole sec" }
    if ($whole -lt 3600) { return "$([math]::Floor($whole / 60)) min $($whole % 60) sec" }
    return "$([math]::Floor($whole / 3600)) hr $([math]::Floor(($whole % 3600) / 60)) min"
}

# Loading a hub or an export happens before the scans that read it, so it's listed
# as its own entry instead of being counted in their times.
function Get-ScanRunTime {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Modules,
        [Parameter(Mandatory)][hashtable]$Results
    )

    $times = @(foreach ($module in @($Modules | Where-Object { $_.Selected })) {
            if ($Results.ContainsKey("_duration_$($module.Fn)")) { [pscustomobject]@{ Name = [string]$module.Name; Seconds = [double]$Results["_duration_$($module.Fn)"] } }
        })
    if ($Results.ContainsKey('_duration_preload')) {
        $times += [pscustomobject]@{ Name = "Loading $($Results['_preload_source']) data"; Seconds = [double]$Results['_duration_preload'] }
    }
    return @($times | Sort-Object Seconds -Descending)
}
