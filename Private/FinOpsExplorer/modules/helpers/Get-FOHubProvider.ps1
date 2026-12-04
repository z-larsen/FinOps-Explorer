# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseOutputTypeCorrectly', '', Justification = 'Private helper; the returned shape varies by scan and is not a declared contract.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Private helper named for the collection it processes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Subscriptions and Decision remain accepted for caller compatibility; Kusto requires an explicit endpoint.')]
param()

###########################################################################
# GET-FOHUBPROVIDER.PS1
# FINOPS HUB - SCALABLE DATA PROVIDER (KUSTO-FIRST)
###########################################################################
# Purpose: Resolve which FinOps Hub data provider to use and serve the
#          cost-family scans by pushing aggregation into the Kusto engine,
#          returning ONLY summarized results. This is the scalable hub path
#          for large customer datasets (tens of GB / hundreds of millions of
#          rows) that must never be loaded into PowerShell objects.
# Date: Created for FinOps Explorer scalable hub data path
#
# Description:
# Provider selection:
#   1. Explicit override  - FINOPS_HUB_KUSTO_URI (+ FINOPS_HUB_KUSTO_DB).
#      Covers the offline ftklocal Kusto emulator (anonymous) AND a user-
#      pinned ADX/Fabric cluster. Mirrors the toolkit's "use a provided
#      cluster URI" connect option.
#   2. None               - no explicit cluster; caller falls back to the storage
#      export reader (small-dataset path).
#
# Each intent (Get-FOHubCostSummary / Get-FOHubResourceCosts /
# Get-FOHubCostByTag) builds a KQL summarize against the Hub database's
# versioned cost function (Costs - the latest-version alias the toolkit
# exposes) and returns the SAME shape the storage converters
# (ConvertTo-*FromHub) produce, so the cost tools are unchanged.
#
# Cost parity: actual-cost summaries use BilledCost, including measured zero.
#
# Coverage: a selected subscription with no rows in the reporting window fails
# the query unless the caller passes -Coverage @{}. That hashtable then receives
# MissingSubscriptionIds, FirstMonth, and LastMonth (yyyy-MM), so the caller can
# report the gap. A query where no selected subscription has rows always fails.
#
# ── Functions ───────────────────────────────────────────────────
# Resolve-FOHubProvider     Decide provider (override | none)
# Get-FOHubCostSummary      -> @{ subId = @{ Actual; Forecast; Currency } }
# Get-FOHubResourceCosts    -> @(PSCustomObject Subscription/RG/Type/Path/...)
# Get-FOHubResourceCostsById -> @{ Costs; Month; MissingSubscriptionIds } for named resources
# Get-FOHubCostByTag        -> @{ TagsQueried; CostByTag; NoTagsFound; ... }
# New-FOHubCoverage         -> coverage record for the scan runner and report
# Add-FOHubCoverageNote     Mark hub-sourced results as limited, with the note
#
# Prerequisites:
# - Invoke-FOHubKustoQuery.ps1, Get-PlainAccessToken.ps1
#
# Usage:
#   $p = Resolve-FOHubProvider -Subscriptions $subs
#   if ($p.Found) { $cost = Get-FOHubCostSummary -Provider $p }
###########################################################################

# -- Shared KQL snippets --------------------------------------------------
$script:FOHubCostExpr = 'todouble(BilledCost)'

function Get-FOHubAnchorLet {
    # Anchor the reporting window to the latest month that actually has data
    # (max ChargePeriodStart), not the calendar month. On a live hub the latest
    # month IS the current month, so this matches the storage reader; on stale or
    # historical data (e.g. a demo/ftklocal dataset) it still returns the newest
    # available months instead of an empty calendar-month window.
    # -CompleteMonth anchors to the latest month that has ended instead, so a
    # monthly amount isn't a month-to-date one.
    param([switch]$CompleteMonth)
    if ($CompleteMonth) { return 'let _anchor = toscalar(Costs | summarize x = startofmonth(max(ChargePeriodStart)) | project x = iff(x >= startofmonth(now()), startofmonth(now(), -1), x));' }
    return 'let _anchor = toscalar(Costs | summarize x = startofmonth(max(ChargePeriodStart)) | project x);'
}

function Get-FOHubWindowClause {
    # Trailing N calendar months ending at the latest data month (_anchor). With
    # -CompleteMonth, rows after the anchor month (the month in progress) are left out.
    param([int]$Months = 1, [switch]$CompleteMonth)
    $back = [math]::Max(0, $Months - 1)
    if ($CompleteMonth) { return "| where isnull(ChargePeriodStart) or (ChargePeriodStart >= datetime_add('month', -$back, _anchor) and ChargePeriodStart < datetime_add('month', 1, _anchor))" }
    return "| where isnull(ChargePeriodStart) or ChargePeriodStart >= datetime_add('month', -$back, _anchor)"
}

function Get-FOHubScopeClause {
    # Restrict to specific subscriptions (FOCUS SubAccountId is
    # /subscriptions/{guid}). Parsing every id keeps the interpolation to hex
    # and hyphens, and an unparseable one fails rather than dropping the filter
    # and silently returning every subscription in the hub.
    param([string[]]$SubscriptionIds)

    if (-not $SubscriptionIds -or @($SubscriptionIds).Count -eq 0) { return '' }

    $guids = foreach ($id in $SubscriptionIds) {
        $parsed = [guid]::Empty
        if (-not [guid]::TryParse($id, [ref]$parsed)) {
            throw "'$id' is not a subscription GUID. Refusing to drop the scope filter."
        }
        $parsed.ToString()
    }

    $arr = (@($guids) | ForEach-Object { '"' + $_ + '"' }) -join ', '
    return "| where SubAccountId has_any (dynamic([$arr]))"
}

# -- Private: run a query through the resolved provider --------------------
function Invoke-FOHubProviderQuery {
    param(
        [Parameter(Mandatory)][hashtable]$Provider,
        [Parameter(Mandatory)][string]$Query
    )
    $token = $null
    try { $null = Resolve-FinOpsRequestUri -Uri $Provider.ClusterUri -AllowAnonymousLoopback:(-not $Provider.UseAuth) }
    catch { return @{ Ok = $false; Rows = @(); RowCount = 0; Error = $_.Exception.Message } }
    if ($Provider.UseAuth) {
        try {
            $token = Get-PlainAccessToken -ResourceUrl $Provider.ClusterUri -ErrorAction Stop
            if ($token -isnot [string] -or [string]::IsNullOrWhiteSpace($token)) { throw 'Authentication returned no usable token.' }
        }
        catch { return @{ Ok = $false; Rows = @(); RowCount = 0; Error = "Could not acquire a Kusto token for $($Provider.ClusterUri): $($_.Exception.Message)" } }
    }
    return Invoke-FOHubKustoQuery -ClusterUri $Provider.ClusterUri -Database $Provider.Database -Query $Query -AccessToken $token
}

function Invoke-FOHubCostQuery {
    param(
        [Parameter(Mandatory)][hashtable]$Provider,
        [Parameter(Mandatory)][string]$Query,
        [string[]]$SubscriptionIds,
        [int]$Months = 1,
        [hashtable]$Coverage,
        # Read the latest month that has ended, for amounts reported as monthly.
        [switch]$CompleteMonth
    )

    $scope = Get-FOHubScopeClause -SubscriptionIds $SubscriptionIds
    $selectedIds = @($SubscriptionIds | Where-Object { $_ } | ForEach-Object { ([guid]$_).ToString() } | Select-Object -Unique)
    $expectedIds = ConvertTo-Json -InputObject $selectedIds -Compress
    $back = [math]::Max(0, $Months - 1)
    # Set difference is case-sensitive; extracted IDs must match the normalized GUIDs.
    # Months are returned as text so the client's time zone can't shift them.
    $validatedQuery = @"
$(Get-FOHubAnchorLet -CompleteMonth:$CompleteMonth)
let src = Costs
$(Get-FOHubWindowClause -Months $Months -CompleteMonth:$CompleteMonth)
$scope
| extend _cost = $($script:FOHubCostExpr), _sub = tolower(extract('([0-9a-fA-F-]{36})', 1, SubAccountId));
let validation = src
| summarize _InvalidCosts = countif(isnull(_cost) or not(isfinite(_cost)) or isempty(BillingCurrency) or isnull(ChargePeriodStart)),
    _CurrencyCount = array_length(make_set(BillingCurrency, 2)), _SourceRows = count(),
    _MissingSubscriptions = array_length(set_difference(dynamic($expectedIds), make_set(_sub))),
    _MissingSubscriptionIds = strcat_array(set_difference(dynamic($expectedIds), make_set(_sub)), ',')
| extend _CostValidation = true, _FirstMonth = format_datetime(datetime_add('month', -$back, _anchor), 'yyyy-MM'), _LastMonth = format_datetime(_anchor, 'yyyy-MM');
union validation, (
$Query
)
"@
    $result = Invoke-FOHubProviderQuery -Provider $Provider -Query $validatedQuery
    if (-not $result.Ok) { return $result }
    $validation = @($result.Rows | Where-Object { $_._CostValidation -eq $true })
    $failed = 'Hub cost validation failed:'
    if ($validation.Count -ne 1 -or $null -eq $validation[0]._InvalidCosts -or $null -eq $validation[0]._MissingSubscriptions -or
        $null -eq $validation[0]._SourceRows -or $null -eq $validation[0]._CurrencyCount) {
        return @{ Ok = $false; Rows = @(); Error = "$failed the hub returned an incomplete validation result." }
    }
    $check = $validation[0]
    if ($check._InvalidCosts -ne 0) {
        return @{ Ok = $false; Rows = @(); Error = "$failed $($check._InvalidCosts) cost row(s) have a missing or invalid amount, currency, or charge date." }
    }
    if ($check._SourceRows -gt 0 -and $check._CurrencyCount -ne 1) {
        return @{ Ok = $false; Rows = @(); Error = "$failed the selected rows use more than one billing currency." }
    }
    $missingIds = @(([string]$check._MissingSubscriptionIds) -split ',' | Where-Object { $_ })
    if ($missingIds.Count -ne $check._MissingSubscriptions -or @($missingIds | Where-Object { $_ -cnotin $selectedIds }).Count -gt 0) {
        return @{ Ok = $false; Rows = @(); Error = "$failed the hub returned an incomplete validation result." }
    }
    if ($missingIds.Count -gt 0 -and $missingIds.Count -ge $selectedIds.Count) {
        return @{ Ok = $false; Rows = @(); Error = "$failed none of the $($selectedIds.Count) selected subscription(s) have hub cost rows for the reporting month." }
    }
    if ($missingIds.Count -gt 0 -and $null -eq $Coverage) {
        return @{ Ok = $false; Rows = @(); Error = "$failed $($missingIds.Count) of $($selectedIds.Count) selected subscription(s) have no hub cost rows for the reporting month." }
    }
    if ($null -ne $Coverage) {
        $Coverage.MissingSubscriptionIds = $missingIds
        $Coverage.FirstMonth = [string]$check._FirstMonth
        $Coverage.LastMonth = [string]$check._LastMonth
    }
    $rows = @($result.Rows | Where-Object { $_._CostValidation -ne $true })
    try {
        foreach ($row in $rows) {
            $column = if ($row.PSObject.Properties.Name -contains 'Actual') { 'Actual' } else { 'Cost' }
            $null = Get-HubCostValue -Row $row -Column $column
        }
    }
    catch { return @{ Ok = $false; Rows = @(); Error = $_.Exception.Message } }
    return @{ Ok = $true; Rows = $rows; RowCount = $rows.Count; Error = $null }
}

# -- Provider resolution --------------------------------------------------
function Resolve-FOHubProvider {
    [CmdletBinding()]
    param(
        [string[]]$Subscriptions,
        [object]$Decision
    )

    # 1. Explicit override (ftklocal emulator or a pinned ADX/Fabric cluster).
    if (-not [string]::IsNullOrWhiteSpace($env:FINOPS_HUB_KUSTO_URI)) {
        $uri = $env:FINOPS_HUB_KUSTO_URI.Trim()
        $db = if ($env:FINOPS_HUB_KUSTO_DB) { $env:FINOPS_HUB_KUSTO_DB.Trim() } else { 'Hub' }
        $endpoint = Resolve-FinOpsRequestUri -Uri $uri -AllowAnonymousLoopback
        if ($endpoint.Query) { throw 'The cluster URL cannot contain a query string.' }
        $isLocal = $endpoint.IsLoopback
        return @{
            Found      = $true
            Mode       = if ($isLocal) { 'KustoLocal' } else { 'Kusto' }
            ClusterUri = $uri
            Database   = $db
            UseAuth    = (-not $isLocal)
            HubVersion = $null
            Source     = 'EnvOverride'
        }
    }

    return @{ Found = $false; Mode = 'None'; ClusterUri = $null; Database = $null; UseAuth = $false; HubVersion = $null; Source = 'None' }
}

# -- Intent: cost by subscription (matches ConvertTo-CostDataFromHub) ------
function Get-FOHubCostSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Provider,
        [string[]]$SubscriptionIds,
        [int]$Months = 1,
        [hashtable]$Coverage
    )
    $query = @"
src
| summarize Actual = sum(_cost), Currency = take_any(BillingCurrency), Name = take_any(SubAccountName),
    ActualPeriodStart = min(ChargePeriodStart), ActualPeriodEnd = max(ChargePeriodStart) by _sub
"@
    $r = Invoke-FOHubCostQuery -Provider $Provider -Query $query -SubscriptionIds $SubscriptionIds -Months $Months -Coverage $Coverage
    if (-not $r.Ok) { return @{ Error = $r.Error; Source = 'Kusto' } }

    $costMap = @{}
    foreach ($row in $r.Rows) {
        $subId = if ($row._sub) { [string]$row._sub } else { 'unknown' }
        $currency = if ($row.Currency) { [string]$row.Currency } else { 'USD' }
        # Carry the subscription's display name from the FOCUS data so the UI can
        # show a friendly name even for subscriptions that aren't in the caller's
        # selected list (a hub commonly covers more subs than are being scanned).
        $subName = if ($row.Name) { [string]$row.Name } else { '' }
        $costMap[$subId] = @{
            Actual         = [math]::Round([double]$row.Actual, 2)
            Forecast       = $null
            ForecastSource = Get-HubForecastStatus -PeriodEnd $row.ActualPeriodEnd
            Currency       = $currency
            Name           = $subName
            ActualPeriod   = if ($row.ActualPeriodStart -and $row.ActualPeriodEnd) { '{0:yyyy-MM-dd} to {1:yyyy-MM-dd}' -f [datetime]$row.ActualPeriodStart, [datetime]$row.ActualPeriodEnd } else { 'Unknown' }
        }
    }
    return $costMap
}

# -- Intent: top resources by cost (matches ConvertTo-ResourceCostsFromHub) -
function Get-FOHubResourceCosts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Provider,
        [string[]]$SubscriptionIds,
        [int]$Months = 1,
        [int]$Top = 500,
        [hashtable]$Coverage
    )
    # Each row carries its subscription's charge-date range, the period Cost Data reports for it.
    $query = @"
src
| summarize Actual = sum(_cost), Currency = take_any(BillingCurrency)
    by SubscriptionId = _sub, Subscription = SubAccountName, ResourceGroup = x_ResourceGroupName, ResourceType, ResourcePath = ResourceId
| order by Actual desc
| take $Top
| join kind=leftouter (src | summarize ActualPeriodStart = min(ChargePeriodStart), ActualPeriodEnd = max(ChargePeriodStart) by SubscriptionId = _sub) on SubscriptionId
| project-away SubscriptionId1
"@
    $r = Invoke-FOHubCostQuery -Provider $Provider -Query $query -SubscriptionIds $SubscriptionIds -Months $Months -Coverage $Coverage
    if (-not $r.Ok) { return @{ Error = $r.Error; Source = 'Kusto' } }

    $out = foreach ($row in $r.Rows) {
        $period = 'Unknown'
        try {
            if ($row.ActualPeriodStart -and $row.ActualPeriodEnd) {
                $period = '{0:yyyy-MM-dd} to {1:yyyy-MM-dd}' -f (ConvertTo-HubChargeDate -Value $row.ActualPeriodStart), (ConvertTo-HubChargeDate -Value $row.ActualPeriodEnd)
            }
        }
        catch { $period = 'Unknown' }
        [PSCustomObject]@{
            SubscriptionId = [string]$row.SubscriptionId
            Subscription  = if ($row.Subscription) { [string]$row.Subscription } else { 'unknown' }
            ResourceGroup = if ($row.ResourceGroup) { [string]$row.ResourceGroup } else { 'unknown' }
            ResourceType  = if ($row.ResourceType) { [string]$row.ResourceType } else { 'unknown' }
            ResourcePath  = [string]$row.ResourcePath
            Actual        = [math]::Round([double]$row.Actual, 2)
            Forecast      = $null
            Currency      = if ($row.Currency) { [string]$row.Currency } else { 'USD' }
            ActualPeriod  = $period
        }
    }
    # Sort in PowerShell too (matches ConvertTo-ResourceCostsFromHub and is
    # robust even if the transport ever returns rows out of engine order).
    return @($out | Sort-Object -Property Actual -Descending)
}

# -- Intent: actual cost of named resources (orphan costs) ----------------
function Get-FOHubResourceCostsById {
    # Only resources with cost rows appear in Costs. MissingSubscriptionIds lists
    # selected subscriptions with no hub rows at all, so their resources' costs
    # are unknown rather than zero. Costs come from the latest month that has
    # ended, so they're a full month's cost like the Cost Management path.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Provider,
        [string[]]$SubscriptionIds,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$ResourceIds
    )
    $ids = @($ResourceIds | Where-Object { $_ } | ForEach-Object { ([string]$_).ToLowerInvariant() } | Select-Object -Unique)
    $costs = @{}
    $coverage = @{}
    # Each query names the resources it reads, so a long list is split to keep the query text small.
    for ($offset = 0; $offset -lt $ids.Count; $offset += 400) {
        $chunk = @($ids[$offset..([math]::Min($offset + 400, $ids.Count) - 1)])
        $query = @"
src
| where ResourceId in~ (dynamic($(ConvertTo-Json -InputObject $chunk -Compress)))
| summarize Cost = sum(_cost), Currency = take_any(BillingCurrency) by ResourceId = tolower(ResourceId)
"@
        $r = Invoke-FOHubCostQuery -Provider $Provider -Query $query -SubscriptionIds $SubscriptionIds -Coverage $coverage -CompleteMonth
        if (-not $r.Ok) { return @{ Error = $r.Error; Source = 'Kusto' } }
        foreach ($row in $r.Rows) {
            $costs[[string]$row.ResourceId] = [pscustomobject]@{
                Amount   = [math]::Round((Get-HubCostValue -Row $row -Column 'Cost'), 2)
                Currency = ([string]$row.Currency).Trim().ToUpperInvariant()
            }
        }
    }
    $month = if ($coverage.LastMonth) { [datetime]::ParseExact("$($coverage.LastMonth)-01", 'yyyy-MM-dd', [cultureinfo]::InvariantCulture) } else { $null }
    return @{ Costs = $costs; Month = $month; MissingSubscriptionIds = @($coverage.MissingSubscriptionIds | Where-Object { $_ }); Source = 'Kusto' }
}

# -- Intent: cost by tag (matches ConvertTo-CostByTagFromHub) --------------
function Get-FOHubCostByTag {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Provider,
        [string[]]$SubscriptionIds,
        [int]$Months = 1,
        [string[]]$TagKeys,
        [hashtable]$Coverage
    )
    $keys = @($TagKeys | Where-Object { $_ })

    # One snapshot: a sentinel *TOTAL* row plus per-(key,value) cost. Untagged
    # cost per key is derived in PowerShell as total minus the key's tagged sum
    # (mirrors the converter assigning '(untagged)' to rows lacking the key).
    # Escape backslash before quote, matching ConvertTo-KqlLiteral, so a tag key
    # ending in a backslash cannot terminate the KQL string early.
    $keyList = ($keys | Where-Object { $_ } | ForEach-Object { '"' + $_.Replace('\', '\\').Replace('"', '\"') + '"' }) -join ', '
    $tagFilter = if ($keys.Count -gt 0) { "| where k in~ ($keyList)" } else { '' }
    $query = @"
union (src | summarize Cost = sum(_cost), Currency = take_any(BillingCurrency) | extend TagKey = '*TOTAL*', TagValue = '*TOTAL*'),
(src
| mv-expand k = bag_keys(Tags) to typeof(string)
$tagFilter
| extend TagValue = tostring(Tags[k])
| summarize Cost = sum(_cost), Currency = take_any(BillingCurrency) by TagKey = k, TagValue)
"@
    $r = Invoke-FOHubCostQuery -Provider $Provider -Query $query -SubscriptionIds $SubscriptionIds -Months $Months -Coverage $Coverage
    if (-not $r.Ok) { return @{ Error = $r.Error; Source = 'Kusto' } }

    $currency = 'USD'
    $total = 0.0
    $tagged = @{}   # key -> @{ value -> cost }
    foreach ($row in $r.Rows) {
        $tk = [string]$row.TagKey
        $cost = [double]$row.Cost
        if ($row.Currency) { $currency = [string]$row.Currency }
        if ($tk -eq '*TOTAL*') { $total = $cost; continue }
        if (-not $tagged.ContainsKey($tk)) { $tagged[$tk] = [System.Collections.Generic.Dictionary[string, double]]::new([System.StringComparer]::Ordinal) }
        $tv = if ($null -ne $row.TagValue -and "$($row.TagValue)" -ne '') { [string]$row.TagValue } else { '(empty)' }
        if (-not $tagged[$tk].ContainsKey($tv)) { $tagged[$tk][$tv] = 0.0 }
        $tagged[$tk][$tv] += $cost
    }

    if ($keys.Count -eq 0) { $keys = @($tagged.Keys) }
    $costByTagOut = @{}
    foreach ($key in $keys) {
        $values = if ($tagged.ContainsKey($key)) { $tagged[$key] } else { @{} }
        $taggedSum = 0.0
        foreach ($v in $values.Values) { $taggedSum += $v }
        $untagged = [math]::Round($total - $taggedSum, 2)

        $entries = @($values.GetEnumerator() | ForEach-Object {
                [PSCustomObject]@{ TagValue = $_.Key; Cost = [math]::Round($_.Value, 2); Currency = $currency }
            })
        if ($untagged -ne 0) {
            $entries += [PSCustomObject]@{ TagValue = '(untagged)'; Cost = $untagged; Currency = $currency }
        }
        $costByTagOut[$key] = @($entries | Sort-Object Cost -Descending)
    }

    return [PSCustomObject]@{
        TagsQueried   = @($costByTagOut.Keys)
        CostByTag     = $costByTagOut
        NoTagsFound   = ($costByTagOut.Count -eq 0)
        UsedTimeframe = 'Hub query period'
        Source        = 'Kusto'
    }
}

# -- Partial coverage: report the gap, never a zero -------------------------
function Get-FOHubSubscriptionKind {
    # The offer type explains most gaps: Visual Studio subscriptions, for
    # example, aren't billed through an organization's enrollment.
    param($Subscription)
    switch -Regex ([string]$Subscription.SubscriptionPolicies.QuotaId) {
        '^MSDN_' { return 'Visual Studio' }
        '^MSDNDevTest_' { return 'Dev/Test' }
        '^EnterpriseAgreement_' { return 'Enterprise Agreement' }
        '^PayAsYouGo_' { return 'pay-as-you-go' }
        '^CSP_' { return 'CSP' }
        '^Sponsored_' { return 'sponsorship' }
        default { return 'other' }
    }
}

function New-FOHubCoverage {
    # Combines the -Coverage tables that hub reads filled in.
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory record; changes no state.')]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Subscriptions,
        [hashtable[]]$Coverages,
        [string]$Source
    )
    $missing = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $months = [System.Collections.Generic.List[string]]::new()
    foreach ($coverage in @($Coverages | Where-Object { $_ })) {
        foreach ($id in @($coverage.MissingSubscriptionIds)) { if ($id) { [void]$missing.Add([string]$id) } }
        foreach ($month in @($coverage.FirstMonth, $coverage.LastMonth)) { if ($month -match '^\d{4}-\d{2}$') { $months.Add([string]$month) } }
    }
    $unverified = @($Subscriptions | Where-Object { $_.Id -and $missing.Contains([string]$_.Id) })
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $monthNames = @($months | Sort-Object -Unique | ForEach-Object { [datetime]::ParseExact($_, 'yyyy-MM', $culture).ToString('MMMM yyyy', $culture) })
    $period = if ($monthNames.Count -eq 0) { 'the loaded hub period' } elseif ($monthNames.Count -eq 1) { $monthNames[0] } else { "$($monthNames[0]) to $($monthNames[-1])" }
    $note = $null
    if ($unverified.Count -gt 0) {
        $kinds = @($unverified | Group-Object { Get-FOHubSubscriptionKind $_ } | Sort-Object -Property @{ Expression = 'Count'; Descending = $true }, Name)
        $kindNames = @($kinds | ForEach-Object { if ($unverified.Count -eq 1) { $_.Name } else { "$($_.Count) $($_.Name)" } })
        $kindText = if (@($kinds | Where-Object Name -NE 'other').Count -gt 0) { " ($($kindNames -join ', '))" } else { '' }
        $rest = if ($unverified.Count -eq 1) { "The other subscription$kindText has no hub cost rows, so its costs are unverified, not zero." }
        else { "The other $($unverified.Count)$kindText have no hub cost rows, so their costs are unverified, not zero." }
        $note = "Hub cost data for $period covers $($Subscriptions.Count - $unverified.Count) of $($Subscriptions.Count) selected subscriptions. $rest"
    }
    return [PSCustomObject]@{
        Name                      = $Source
        CoverageIncomplete        = ($unverified.Count -gt 0)
        CoveredSubscriptionIds    = @($Subscriptions | Where-Object { $_.Id -and -not $missing.Contains([string]$_.Id) } | ForEach-Object { [string]$_.Id })
        UnverifiedSubscriptionIds = @($unverified | ForEach-Object { [string]$_.Id })
        TotalSubs                 = $Subscriptions.Count
        ScannedSubs               = $Subscriptions.Count - $unverified.Count
        Period                    = $period
        Scans                     = @('Get-CostData', 'Get-ResourceCosts', 'Get-CostByTag')
        Note                      = $note
    }
}

function Add-FOHubCoverageNote {
    # Keeps any note a result already carries. Cost data holds one entry per
    # subscription, so -PerSubscription marks each entry instead of the table.
    param(
        [Parameter(Mandatory)][AllowNull()]$Output,
        [Parameter(Mandatory)]$Coverage,
        [switch]$PerSubscription
    )
    if ($null -eq $Output -or -not $Coverage.CoverageIncomplete) { return }
    $targets = if ($PerSubscription -and $Output -is [System.Collections.IDictionary]) { @($Output.Values) } else { @($Output) }
    foreach ($target in $targets) {
        if ($null -eq $target) { continue }
        $note = (@($target.Note, $Coverage.Note) | Where-Object { $_ } | Select-Object -Unique) -join ' '
        if ($target -is [System.Collections.IDictionary]) { $target['CoverageIncomplete'] = $true; $target['Note'] = $note }
        else { $target | Add-Member -NotePropertyMembers @{ CoverageIncomplete = $true; Note = $note } -Force }
    }
}
