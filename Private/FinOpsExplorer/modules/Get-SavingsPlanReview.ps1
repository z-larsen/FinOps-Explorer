# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Interactive console tool; the formatted console output is the user interface.')]
param()

###########################################################################
# GET-SAVINGSPLANREVIEW.PS1
# FINOPS EXPLORER - Savings plans: what you own, how it's used, what it saves
###########################################################################
# Purpose: One scan that answers a savings plan review on its own: the plans
#          the signed-in account can see, how much of each hourly commitment
#          was used, the dollars left unused, the savings the plans produced,
#          how much compute spend commitments cover, and what a new plan
#          would save.
#
# Each source is optional. A source that can't be read is reported as a gap,
# never as zero:
#   Plans, terms, expiry, renewal,   Billing Benefits savings plan list. Needs the
#   and 1/7/30-day utilization       Savings plan reader role at tenant scope, a
#                                    role on the plan, or a billing reader role.
#   Daily utilization (30 days)      Cost Management benefit utilization
#                                    summaries, one request per active plan.
#   Measured savings and unused      A FinOps hub (ContractedCost minus
#   cost                             EffectiveCost). The Cost Management API has
#                                    no pay-as-you-go price, so it reports unused
#                                    cost and covered cost but not savings.
#   Compute coverage                 The hub, or Cost Management amortized cost.
#   Purchase recommendations         Cost Management benefit recommendations:
#                                    1- and 3-year terms for each subscription
#                                    with compute, plus the shared scope when a
#                                    billing reader role is available.
#
# Requests: 1 billing account list, 1 billing profile list per MCA or MPA
# account, 1 plan list (and 1 per billing account when a billing reader sees
# no plans there), 1 per active plan, 2 per subscription with compute or with
# no resources the account can see, 2 per billing scope, and 1 Resource Graph
# query per 500 subscriptions. Recommendation requests go out four at a time;
# with a hub, cost is one Kusto query.
###########################################################################

$script:SavingsPlanComputeMeterCategories = @('Virtual Machines', 'Azure App Service', 'Container Instances', 'Azure Container Apps', 'Functions', 'Azure Spring Apps', 'Azure Dedicated Host')
# Resource types that savings plans can discount. A subscription with none of them gets no recommendation request.
$script:SavingsPlanComputeTypes = @(
    'microsoft.compute/virtualmachines', 'microsoft.compute/virtualmachinescalesets', 'microsoft.compute/hostgroups/hosts',
    'microsoft.web/serverfarms', 'microsoft.containerinstance/containergroups', 'microsoft.app/managedenvironments',
    'microsoft.app/containerapps', 'microsoft.appplatform/spring'
)

function ConvertTo-SavingsPlanRow {
    param([Parameter(Mandatory)]$Item, [datetime]$NowUtc = [datetime]::UtcNow)

    $p = $Item.properties
    $orderId = $null
    $planId = $null
    if ([string]$Item.id -match '(?i)/savingsPlanOrders/([^/]+)/savingsPlans/([^/]+)') { $orderId = $Matches[1]; $planId = $Matches[2] }
    $aggregate = @{}
    foreach ($entry in @($p.utilization.aggregates)) {
        if ($entry -and [string]$entry.grainUnit -match '^day' -and $null -ne $entry.value) { $aggregate[[int]$entry.grain] = [math]::Round([double]$entry.value, 1) }
    }
    $hourly = $null
    if ($p.commitment -and [string]$p.commitment.grain -eq 'Hourly' -and $null -ne $p.commitment.amount) { $hourly = [double]$p.commitment.amount }
    $expiry = if ($p.expiryDateTime) { ([datetime]$p.expiryDateTime).ToUniversalTime() } else { $null }
    $start = if ($p.benefitStartTime) { ([datetime]$p.benefitStartTime).ToUniversalTime() } elseif ($p.effectiveDateTime) { ([datetime]$p.effectiveDateTime).ToUniversalTime() } else { $null }
    $state = if ($p.displayProvisioningState) { [string]$p.displayProvisioningState } else { [string]$p.provisioningState }
    $scopeType = if ($p.userFriendlyAppliedScopeType) { [string]$p.userFriendlyAppliedScopeType } else { [string]$p.appliedScopeType }
    $appliesTo = switch -Regex ($scopeType) {
        '^Shared' { 'Shared (billing scope)'; break }
        default {
            $sp = $p.appliedScopeProperties
            if ($sp.displayName) { [string]$sp.displayName } elseif ($sp.subscriptionId) { [string]$sp.subscriptionId } elseif ($sp.managementGroupId) { [string]$sp.managementGroupId } elseif ($sp.resourceGroupId) { [string]$sp.resourceGroupId } else { $scopeType }
        }
    }
    [pscustomobject]@{
        Name             = if ($p.displayName) { [string]$p.displayName } else { [string]$planId }
        PlanId           = $planId
        OrderId          = $orderId
        ResourceId       = [string]$Item.id
        Term             = [string]$p.term
        Billing          = if ([string]$p.billingPlan -eq 'P1M') { 'Monthly' } else { 'Upfront' }
        AppliedScope     = $scopeType
        AppliesTo        = $appliesTo
        HourlyCommitment = $hourly
        Currency         = if ($p.commitment.currencyCode) { ([string]$p.commitment.currencyCode).ToUpperInvariant() } else { $null }
        Start            = $start
        Expiry           = $expiry
        DaysToExpiry     = if ($expiry) { [int][math]::Floor(($expiry - $NowUtc).TotalDays) } else { $null }
        Renew            = [bool]$p.renew
        State            = $state
        Active           = ($state -match '^(Succeeded|Warning|Expiring|NoBenefit|No Benefit)$' -and (-not $expiry -or $expiry -gt $NowUtc))
        Utilization1Day  = $aggregate[1]
        Utilization7Day  = $aggregate[7]
        Utilization30Day = $aggregate[30]
        UnusedCost30Day  = $null
        UnusedBasis      = $null
        MeasuredSavings  = $null
        MeasuredUnused   = $null
        SavingsPeriod    = $null
    }
}

# Plans listed through a billing account have a Microsoft.Billing ID prefix, while
# cost data uses the Billing Benefits ID, so plans are matched on order and plan ID.
function Get-SavingsPlanKey {
    param([AllowEmptyString()][string]$Id)
    if ($Id -match '(?i)/savingsPlanOrders/([^/]+)/savingsPlans/([^/]+)') { return "$($Matches[1])/$($Matches[2])".ToLowerInvariant() }
    return $Id.ToLowerInvariant()
}

# A recommendation response item as one row, or $null when Azure found nothing to recommend.
function ConvertTo-SavingsPlanRecommendation {
    param([Parameter(Mandatory)]$Item, [string]$Scope, [string]$SubscriptionId)

    $p = $Item.properties
    $d = $p.recommendationDetails
    if (-not $d -or $null -eq $d.commitmentAmount -or [double]$d.commitmentAmount -le 0) { return $null }
    $hours = if ($p.totalHours) { [double]$p.totalHours } else { 0 }
    [pscustomobject]@{
        Scope            = if ($p.resourceGroup) { "$Scope, resource group $($p.resourceGroup)" } else { $Scope }
        SubscriptionId   = $SubscriptionId
        ResourceGroup    = if ($p.resourceGroup) { [string]$p.resourceGroup } else { $null }
        RecommendationId = [string]$Item.name
        Term             = [string]$p.term
        LookBack         = [string]$p.lookBackPeriod
        HourlyCommitment = [math]::Round([double]$d.commitmentAmount, 3)
        Currency         = if ($p.currencyCode) { ([string]$p.currencyCode).ToUpperInvariant() } else { $null }
        AnnualSavings    = if ($hours -gt 0 -and $null -ne $d.savingsAmount) { [math]::Round([double]$d.savingsAmount / $hours * 8760, 2) } else { $null }
        SavingsPercent   = if ($null -ne $d.savingsPercentage) { [math]::Round([double]$d.savingsPercentage, 1) } else { $null }
        CoveragePercent  = if ($null -ne $d.coveragePercentage) { [math]::Round([double]$d.coveragePercentage, 1) } else { $null }
        ExpectedUtilization = if ($null -ne $d.averageUtilizationPercentage) { [math]::Round([double]$d.averageUtilizationPercentage, 1) } else { $null }
        OnDemandCostInLookBack = if ($null -ne $p.costWithoutBenefit) { [math]::Round([double]$p.costWithoutBenefit, 2) } else { $null }
        # Set on the one option per scope that counts toward totals.
        Best             = $false
    }
}

# Savings, unused cost, and compute coverage from FOCUS rows (hub storage or a
# summarized Kusto result). Rows need Kind, Cost, Contracted, ComputeCost, PlanId.
function Measure-SavingsPlanHubCost {
    param([AllowEmptyCollection()][object[]]$Rows, [string]$Currency, [string]$Period, [string]$Source)

    $plan = @{}
    $gross = 0.0; $unused = 0.0; $covered = 0.0; $committedCompute = 0.0; $onDemandCompute = 0.0
    foreach ($row in $Rows) {
        $cost = [double]$row.Cost
        $key = if ($row.PlanId) { Get-SavingsPlanKey -Id ([string]$row.PlanId) } else { $null }
        if ($key -and -not $plan.ContainsKey($key) -and [string]$row.Kind -like 'SavingsPlan*') { $plan[$key] = @{ Saved = 0.0; Unused = 0.0 } }
        switch ([string]$row.Kind) {
            'SavingsPlanUsed' {
                $saved = [double]$row.Contracted - $cost
                $gross += $saved; $covered += $cost
                $committedCompute += [double]$row.ComputeCost
                if ($key) { $plan[$key].Saved += $saved }
            }
            'SavingsPlanUnused' {
                $unused += $cost
                if ($key) { $plan[$key].Unused += $cost }
            }
            'ReservationUsed' { $committedCompute += [double]$row.ComputeCost }
            'ComputeOnDemand' { $onDemandCompute += [double]$row.ComputeCost }
        }
    }
    $onDemandEquivalent = $covered + $gross
    [pscustomobject]@{
        Savings  = [pscustomobject]@{
            Period = $Period; Source = $Source; Measured = $true; Currency = $Currency
            CoveredCost = [math]::Round($covered, 2); OnDemandEquivalent = [math]::Round($onDemandEquivalent, 2)
            GrossSavings = [math]::Round($gross, 2); UnusedCost = [math]::Round($unused, 2); NetSavings = [math]::Round($gross - $unused, 2)
            SavingsRate = if ($onDemandEquivalent -gt 0) { [math]::Round(100 * ($gross - $unused) / $onDemandEquivalent, 1) } else { $null }
            Note = 'Savings are ContractedCost minus EffectiveCost on usage the plans covered; net savings subtract unused commitment.'
        }
        Coverage = [pscustomobject]@{
            Pct = if (($committedCompute + $onDemandCompute) -gt 0) { [math]::Round(100 * $committedCompute / ($committedCompute + $onDemandCompute), 1) } else { $null }
            Committed = [math]::Round($committedCompute, 2); OnDemand = [math]::Round($onDemandCompute, 2); Currency = $Currency; Period = $Period; Source = $Source
            Basis = "Effective cost of compute usage ($($script:SavingsPlanComputeMeterCategories -join ', ')) covered by a reservation or savings plan, out of covered plus on-demand compute. Spot is excluded."
        }
        ByPlan   = $plan
    }
}

# '1 subscription has' or '3 subscriptions have', for the messages below.
function Format-SavingsPlanCount {
    param([int]$Count, [string]$One, [string]$Many)
    if ($Count -eq 1) { return "1 $One" }
    return "$Count $Many"
}

# What to do about an underused plan depends on how far its scope already reaches.
function Get-SavingsPlanScopeTip {
    param([string]$ScopeType)
    switch -Regex ($ScopeType) {
        '^Shared' { return 'Check whether the usage it was sized for moved, shrank, or now runs under reservations.' }
        '^ManagementGroup' { return 'Widen its scope to Shared so usage outside the management group can use it, or check whether the usage it was sized for moved or shrank.' }
        '^ResourceGroup' { return 'Widen its scope to the subscription, management group, or Shared so usage outside the resource group can use it.' }
        default { return 'Widen its scope to the management group or Shared so usage in other subscriptions can use it.' }
    }
}

function Get-SavingsPlanReview {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$Subscriptions,

        [Parameter()]
        [string]$TenantId,

        # A Kusto FinOps hub, or rows already loaded from hub storage, for measured savings.
        [hashtable]$HubProvider,
        [object[]]$HubData
    )

    Write-Host "  Reviewing savings plans..." -ForegroundColor Cyan
    $now = [datetime]::UtcNow
    $gaps = [System.Collections.Generic.List[string]]::new()
    $sourcesRead = [System.Collections.Generic.List[string]]::new()
    $subIds = @($Subscriptions | ForEach-Object { [string]$_.Id })

    # -- 1: Billing scopes, for shared-scope recommendations and billing plan lists --
    $billingScopes = [System.Collections.Generic.List[pscustomobject]]::new()
    try {
        $baResp = Invoke-AzRestMethodWithRetry -Path '/providers/Microsoft.Billing/billingAccounts?api-version=2024-04-01' -Method GET
        if ($baResp.StatusCode -eq 200) {
            $accounts = @((Get-FinOpsListResult -FirstResponse $baResp -Context 'savings plan billing accounts').value)
            $scope = Get-FinOpsBillingScope -BillingAccounts $accounts -Subscriptions $Subscriptions
            foreach ($ba in @($scope.Accounts)) {
                if ($ba.properties.agreementType -in @('MicrosoftCustomerAgreement', 'MicrosoftPartnerAgreement')) {
                    $bpResp = Invoke-AzRestMethodWithRetry -Path "$($ba.id)/billingProfiles?api-version=2024-04-01" -Method GET
                    if ($bpResp.StatusCode -eq 200) {
                        foreach ($bp in @((Get-FinOpsListResult -FirstResponse $bpResp -Context 'savings plan billing profiles').value)) {
                            $billingScopes.Add([pscustomobject]@{ Id = [string]$bp.id; Account = [string]$ba.id; Name = if ($bp.properties.displayName) { [string]$bp.properties.displayName } else { [string]$bp.name } })
                        }
                    }
                }
                else {
                    $billingScopes.Add([pscustomobject]@{ Id = [string]$ba.id; Account = [string]$ba.id; Name = if ($ba.properties.displayName) { [string]$ba.properties.displayName } else { [string]$ba.name } })
                }
            }
        }
    }
    catch { Write-Verbose "Billing scope lookup failed: $($_.Exception.Message)" }

    # -- 2: Plans ----------------------------------------------------------
    $plans = [System.Collections.Generic.List[pscustomobject]]::new()
    $planAccess = 'Read'
    try {
        $resp = Invoke-AzRestMethodWithRetry -Path '/providers/Microsoft.BillingBenefits/savingsPlans?api-version=2022-11-01' -Method GET
        if ($resp.StatusCode -in @(401, 403)) { $planAccess = 'Denied' }
        elseif ($resp.StatusCode -ne 200) { throw "HTTP $($resp.StatusCode)" }
        else { foreach ($item in @((Get-FinOpsListResult -FirstResponse $resp -Context 'savings plans').value)) { if ($item) { $plans.Add((ConvertTo-SavingsPlanRow -Item $item -NowUtc $now)) } } }
    }
    catch {
        $planAccess = 'Failed'
        [void]$gaps.Add("The savings plan list couldn't be read: $($_.Exception.Message)")
    }
    # A billing reader sees the plans paid for in its billing scope.
    if ($plans.Count -eq 0 -and $billingScopes.Count -gt 0) {
        foreach ($accountId in @($billingScopes.Account | Select-Object -Unique)) {
            try {
                $resp = Invoke-AzRestMethodWithRetry -Path "$accountId/savingsPlans?api-version=2024-04-01" -Method GET
                if ($resp.StatusCode -eq 200) {
                    foreach ($item in @((Get-FinOpsListResult -FirstResponse $resp -Context 'billing account savings plans').value)) { if ($item) { $plans.Add((ConvertTo-SavingsPlanRow -Item $item -NowUtc $now)) } }
                    $planAccess = 'Read'
                }
            }
            catch { Write-Verbose "Billing account savings plan list failed: $($_.Exception.Message)" }
        }
    }
    if ($planAccess -eq 'Read') { [void]$sourcesRead.Add('savings plan list') }
    elseif ($planAccess -eq 'Denied') {
        [void]$gaps.Add("Your account can't list savings plans. Ask for the Savings plan reader role at tenant scope (/providers/Microsoft.BillingBenefits), or EA Enterprise Administrator (read only) or MCA billing profile reader, to see plans, terms, expiry, and utilization.")
    }
    $activePlans = @($plans | Where-Object Active)

    # -- 3: Daily utilization for the last 30 days, one request per active plan --
    $daily = [System.Collections.Generic.List[pscustomobject]]::new()
    $from = $now.Date.AddDays(-30)
    $to = $now.Date.AddDays(-1)
    if ($activePlans.Count -gt 0) {
        $filter = [uri]::EscapeDataString("properties/usageDate ge $($from.ToString('yyyy-MM-dd')) and properties/usageDate le $($to.ToString('yyyy-MM-dd'))")
        $requests = @(foreach ($plan in $activePlans) {
                if ($plan.OrderId -and $plan.PlanId) {
                    @{ Plan = $plan; Method = 'GET'; Path = "/providers/Microsoft.BillingBenefits/savingsPlanOrders/$($plan.OrderId)/savingsPlans/$($plan.PlanId)/providers/Microsoft.CostManagement/benefitUtilizationSummaries?api-version=2023-11-01&grainParameter=Daily&`$filter=$filter" }
                }
            })
        if ($requests.Count -gt 0) { Invoke-AzRestMethodParallel -Requests $requests }
        $dailyFailed = 0
        foreach ($request in $requests) {
            $plan = $request.Plan
            try {
                $records = @((Get-FinOpsListResult -FirstResponse $request.Response -Context "savings plan utilization for $($plan.Name)").value)
                # Sorted on the parsed date: ConvertFrom-Json turns the dates into DateTime values, and their
                # text form starts with the month, which would put January ahead of December.
                $dated = @(foreach ($record in $records) {
                        $usageDate = $null
                        try { $usageDate = ConvertTo-HubChargeDate -Value $record.properties.usageDate }
                        catch { Write-Verbose "Skipped a utilization record for $($plan.Name) with an unreadable date." }
                        if ($null -ne $usageDate -and $null -ne $record.properties.avgUtilizationPercentage) { [pscustomobject]@{ Date = $usageDate; Properties = $record.properties } }
                    })
                $unused = 0.0
                foreach ($entry in ($dated | Sort-Object Date)) {
                    $r = $entry.Properties
                    $dayUnused = if ($null -ne $plan.HourlyCommitment) { [math]::Round((1 - [double]$r.avgUtilizationPercentage / 100) * $plan.HourlyCommitment * 24, 2) } else { $null }
                    if ($null -ne $dayUnused) { $unused += $dayUnused }
                    $daily.Add([pscustomobject]@{
                            Plan = $plan.Name; Date = $entry.Date.ToString('yyyy-MM-dd')
                            AvgUtilization = [math]::Round([double]$r.avgUtilizationPercentage, 1)
                            MinUtilization = if ($null -ne $r.minUtilizationPercentage) { [math]::Round([double]$r.minUtilizationPercentage, 1) } else { $null }
                            MaxUtilization = if ($null -ne $r.maxUtilizationPercentage) { [math]::Round([double]$r.maxUtilizationPercentage, 1) } else { $null }
                            UnusedCost = $dayUnused; Currency = $plan.Currency
                        })
                }
                if ($dated.Count -gt 0 -and $null -ne $plan.HourlyCommitment) {
                    $plan.UnusedCost30Day = [math]::Round($unused, 2)
                    $plan.UnusedBasis = 'Daily utilization x hourly commitment x 24 hours'
                }
            }
            catch { $dailyFailed++ }
        }
        if ($dailyFailed -gt 0) { [void]$gaps.Add("Daily utilization couldn't be read for $dailyFailed of $(Format-SavingsPlanCount -Count $requests.Count -One 'plan' -Many 'plans'); their unused cost uses the 30-day average instead.") }
        elseif ($requests.Count -gt 0) { [void]$sourcesRead.Add('daily utilization') }
        # Without daily records, the 30-day average gives the same commitment math.
        foreach ($plan in $activePlans) {
            if ($null -ne $plan.UnusedCost30Day -or $null -eq $plan.Utilization30Day -or $null -eq $plan.HourlyCommitment) { continue }
            $days = if ($plan.Start) { [math]::Min(30, [math]::Max(0, ($now - $plan.Start).TotalDays)) } else { 30 }
            $plan.UnusedCost30Day = [math]::Round((1 - $plan.Utilization30Day / 100) * $plan.HourlyCommitment * 24 * $days, 2)
            $plan.UnusedBasis = '30-day utilization x hourly commitment'
        }
    }

    # -- 4: Savings, unused cost, and coverage from cost data --------------
    $savings = $null
    $coverage = $null
    $computeList = ($script:SavingsPlanComputeMeterCategories | ForEach-Object { "'$_'" }) -join ', '
    $missingNote = {
        param([int]$Count, [string]$Period)
        "$(Format-SavingsPlanCount -Count $Count -One 'selected subscription has' -Many 'selected subscriptions have') no hub cost rows for $Period, so $(if ($Count -eq 1) { 'its' } else { 'their' }) savings and coverage aren't included."
    }
    if ($HubProvider) {
        $coverageInfo = @{}
        $query = @"
src
| where ChargeCategory == 'Usage'
| extend _compute = x_SkuMeterCategory in ($computeList)
| extend _kind = case(CommitmentDiscountCategory == 'Spend' and CommitmentDiscountStatus == 'Unused', 'SavingsPlanUnused',
    CommitmentDiscountCategory == 'Spend', 'SavingsPlanUsed',
    CommitmentDiscountCategory == 'Usage' and CommitmentDiscountStatus == 'Used', 'ReservationUsed',
    PricingCategory == 'Standard' and _compute, 'ComputeOnDemand', '')
| where isnotempty(_kind)
| summarize Cost = sum(coalesce(todouble(EffectiveCost), 0.0)), Contracted = sum(coalesce(todouble(ContractedCost), 0.0)),
    ComputeCost = sumif(coalesce(todouble(EffectiveCost), 0.0), _compute), Currency = take_any(BillingCurrency)
    by Kind = _kind, PlanId = tolower(CommitmentDiscountId)
"@
        $r = Invoke-FOHubCostQuery -Provider $HubProvider -Query $query -SubscriptionIds $subIds -Coverage $coverageInfo -CompleteMonth
        if ($r.Ok) {
            $period = if ($coverageInfo.LastMonth) { ([datetime]::ParseExact("$($coverageInfo.LastMonth)-01", 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)).ToString('MMM yyyy') } else { 'Latest hub month' }
            $currency = @($r.Rows | ForEach-Object { [string]$_.Currency } | Where-Object { $_ } | Select-Object -Unique)
            $measured = Measure-SavingsPlanHubCost -Rows @($r.Rows) -Currency $(if ($currency.Count -eq 1) { $currency[0].ToUpperInvariant() } else { $null }) -Period $period -Source 'FinOps hub'
            $savings = $measured.Savings; $coverage = $measured.Coverage; $byPlan = $measured.ByPlan
            [void]$sourcesRead.Add('FinOps hub')
            if (@($coverageInfo.MissingSubscriptionIds).Count -gt 0) { [void]$gaps.Add((& $missingNote @($coverageInfo.MissingSubscriptionIds).Count $period)) }
        }
        else { [void]$gaps.Add("Hub savings couldn't be read, so Cost Management was used instead: $($r.Error)") }
    }
    elseif ($HubData -and @($HubData).Count -gt 0) {
        try {
            $props = @($HubData[0].PSObject.Properties.Name)
            if ($props -notcontains 'CommitmentDiscountCategory' -or $props -notcontains 'ContractedCost' -or $props -notcontains 'EffectiveCost') { throw 'The hub rows have no commitment discount columns.' }
            $schema = Get-HubCostSchema -HubData $HubData
            if ($null -eq $schema.PeriodEnd) { throw 'Some hub rows have no readable charge date.' }
            # The latest month that has ended, so the amounts are a full month's.
            $month = Get-HubCompleteMonth -PeriodEnd $schema.PeriodEnd
            $monthEnd = $month.AddMonths(1)
            $monthRows = 0
            # Any row in the month shows the hub covers that subscription, whatever its charge type.
            $rowSubscriptions = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $rows = foreach ($row in $HubData) {
                $date = ConvertTo-HubChargeDate -Value (Get-HubRowValue -Row $row -Props $props -Names @('ChargePeriodStart', 'Date', 'UsageDate', 'UsageDateTime'))
                if ($date -lt $month -or $date -ge $monthEnd) { continue }
                $monthRows++
                $rowSubscription = Get-FinOpsHubRowSubscriptionId $row
                if ($rowSubscription) { [void]$rowSubscriptions.Add($rowSubscription) }
                if ([string](Get-HubRowValue -Row $row -Props $props -Names @('ChargeCategory')) -ne 'Usage') { continue }
                $category = [string]$row.CommitmentDiscountCategory
                $status = [string]$row.CommitmentDiscountStatus
                $compute = [string](Get-HubRowValue -Row $row -Props $props -Names @('x_SkuMeterCategory', 'MeterCategory')) -in $script:SavingsPlanComputeMeterCategories
                $kind = if ($category -eq 'Spend' -and $status -eq 'Unused') { 'SavingsPlanUnused' }
                elseif ($category -eq 'Spend') { 'SavingsPlanUsed' }
                elseif ($category -eq 'Usage' -and $status -eq 'Used') { 'ReservationUsed' }
                elseif ([string]$row.PricingCategory -eq 'Standard' -and $compute) { 'ComputeOnDemand' }
                else { continue }
                $effective = Get-HubCostValue -Row $row -Column 'EffectiveCost'
                [pscustomobject]@{ Kind = $kind; Cost = $effective; Contracted = (Get-HubCostValue -Row $row -Column 'ContractedCost'); ComputeCost = $(if ($compute) { $effective } else { 0.0 }); PlanId = ([string]$row.CommitmentDiscountId).ToLowerInvariant() }
            }
            $monthLabel = $month.ToString('MMM yyyy')
            if ($monthRows -eq 0) { throw "The hub rows have no charges in $monthLabel, the latest month that has ended." }
            $measured = Measure-SavingsPlanHubCost -Rows @($rows) -Currency $schema.Currency -Period $monthLabel -Source 'FinOps hub'
            $savings = $measured.Savings; $coverage = $measured.Coverage; $byPlan = $measured.ByPlan
            [void]$sourcesRead.Add('FinOps hub')
            # Rows that name no subscription can't show which subscriptions are missing.
            $missing = @($subIds | Where-Object { $rowSubscriptions.Count -gt 0 -and -not $rowSubscriptions.Contains([string]$_) })
            if ($missing.Count -gt 0) { [void]$gaps.Add((& $missingNote $missing.Count $monthLabel)) }
        }
        catch { [void]$gaps.Add("Hub savings couldn't be read, so Cost Management was used instead: $($_.Exception.Message)") }
    }
    if (-not $savings) {
        # Cost Management reports covered and unused cost, but no pay-as-you-go price to measure savings against.
        $periodFrom = $now.Date.AddDays(-30)
        $periodTo = $now.Date.AddSeconds(-1)
        $periodLabel = '{0:yyyy-MM-dd} to {1:yyyy-MM-dd}' -f $periodFrom, $periodTo
        $costFilter = @{ or = @(
                @{ dimensions = @{ name = 'ChargeType'; operator = 'In'; values = @('UnusedSavingsPlan', 'UnusedReservation') } }
                @{ and = @(
                        @{ dimensions = @{ name = 'ChargeType'; operator = 'In'; values = @('Usage') } }
                        @{ dimensions = @{ name = 'MeterCategory'; operator = 'In'; values = $script:SavingsPlanComputeMeterCategories } }
                    ) }
            ) }
        $newBody = {
            param([hashtable]$SubscriptionFilter)
            $f = if ($SubscriptionFilter) { @{ and = @($costFilter, $SubscriptionFilter) } } else { $costFilter }
            @{
                type = 'AmortizedCost'; timeframe = 'Custom'
                timePeriod = @{ from = $periodFrom.ToString('yyyy-MM-ddTHH:mm:ssZ'); to = $periodTo.ToString('yyyy-MM-ddTHH:mm:ssZ') }
                dataset = @{ granularity = 'None'; aggregation = @{ totalCost = @{ name = 'Cost'; function = 'Sum' } }
                    grouping = @(@{ type = 'Dimension'; name = 'PricingModel' }, @{ type = 'Dimension'; name = 'ChargeType' }); filter = $f }
            } | ConvertTo-Json -Depth 12
        }
        $requests = @()
        $mgScopeId = $null
        try {
            if ($TenantId) { $mgScopeId = Resolve-CostMgId -TenantId $TenantId -Subscriptions $Subscriptions }
            if ($mgScopeId -and -not (Test-CostMgCoverage -ManagementGroupId $mgScopeId -TenantId $TenantId -Subscriptions $Subscriptions)) { $mgScopeId = $null }
        }
        catch { $mgScopeId = $null }
        if ($mgScopeId) {
            $body = & $newBody (Get-CostSubscriptionFilter -Subscriptions $Subscriptions)
            $requests = @(@{ Method = 'POST'; Path = "/providers/Microsoft.Management/managementGroups/$mgScopeId/providers/Microsoft.CostManagement/query?api-version=2023-11-01"; Payload = $body })
        }
        else {
            $body = & $newBody $null
            $requests = @(foreach ($id in $subIds) { @{ Method = 'POST'; Path = "/subscriptions/$id/providers/Microsoft.CostManagement/query?api-version=2023-11-01"; Payload = $body } })
        }
        Invoke-AzRestMethodParallel -Requests $requests
        $spCovered = 0.0; $spUnused = 0.0; $committedCompute = 0.0; $onDemandCompute = 0.0
        $currencies = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $costFailed = 0
        foreach ($request in $requests) {
            try {
                if (-not $request.Response -or $request.Response.StatusCode -ne 200) { throw "HTTP $(if ($request.Response) { $request.Response.StatusCode })" }
                $result = Get-CostQueryResult -FirstResponse $request.Response -Payload $request.Payload -Context 'savings plan costs'
                $cols = @{}
                $columns = @($result.properties.columns)
                for ($c = 0; $c -lt $columns.Count; $c++) { $cols[[string]$columns[$c].name] = $c }
                foreach ($row in @($result.properties.rows)) {
                    $cost = [double]$row[$cols['Cost']]
                    $model = [string]$row[$cols['PricingModel']]
                    $charge = [string]$row[$cols['ChargeType']]
                    if ($cols.ContainsKey('Currency') -and $row[$cols['Currency']]) { [void]$currencies.Add([string]$row[$cols['Currency']]) }
                    if ($charge -match 'Unused') { if ($charge -match 'SavingsPlan' -or $model -match 'SavingsPlan') { $spUnused += $cost } }
                    elseif ($model -match 'SavingsPlan') { $spCovered += $cost; $committedCompute += $cost }
                    elseif ($model -match 'Reservation') { $committedCompute += $cost }
                    elseif ($model -and $model -notmatch 'Spot') { $onDemandCompute += $cost }
                }
            }
            catch { $costFailed++ }
        }
        $costCurrency = if ($currencies.Count -eq 1) { @($currencies)[0].ToUpperInvariant() } else { $null }
        if ($costFailed -ge $requests.Count) {
            [void]$gaps.Add("Savings plan costs couldn't be read from Cost Management. Unused cost from cost data and compute coverage are unavailable.")
        }
        elseif ($currencies.Count -gt 1) { [void]$gaps.Add('Savings plan costs use more than one billing currency, so they aren''t combined.') }
        else {
            if ($costFailed -gt 0) { [void]$gaps.Add("Savings plan costs couldn't be read for $costFailed of $(Format-SavingsPlanCount -Count $requests.Count -One 'subscription' -Many 'subscriptions'), so cost totals and coverage leave them out.") }
            [void]$sourcesRead.Add('Cost Management amortized cost')
            $savings = [pscustomobject]@{
                Period = $periodLabel; Source = 'Cost Management API'; Measured = $false; Currency = $costCurrency
                CoveredCost = [math]::Round($spCovered, 2); OnDemandEquivalent = $null
                GrossSavings = $null; UnusedCost = [math]::Round($spUnused, 2); NetSavings = $null; SavingsRate = $null
                Note = 'The Cost Management API returns no pay-as-you-go price, so savings aren''t measured. Covered cost is the amortized commitment applied to usage. Select a FinOps hub as the data source to measure savings.'
            }
            $coverage = [pscustomobject]@{
                Pct = if (($committedCompute + $onDemandCompute) -gt 0) { [math]::Round(100 * $committedCompute / ($committedCompute + $onDemandCompute), 1) } else { $null }
                Committed = [math]::Round($committedCompute, 2); OnDemand = [math]::Round($onDemandCompute, 2); Currency = $costCurrency; Period = $periodLabel; Source = 'Cost Management API'
                Basis = "Amortized compute usage ($($script:SavingsPlanComputeMeterCategories -join ', ')) covered by a reservation or savings plan, out of covered plus on-demand compute. Spot is excluded."
            }
        }
    }
    if ($byPlan) {
        foreach ($plan in $plans) {
            $key = Get-SavingsPlanKey -Id ([string]$plan.ResourceId)
            if ($byPlan.ContainsKey($key)) {
                $plan.MeasuredSavings = [math]::Round($byPlan[$key].Saved, 2)
                $plan.MeasuredUnused = [math]::Round($byPlan[$key].Unused, 2)
                $plan.SavingsPeriod = $savings.Period
            }
        }
    }

    # -- 5: Purchase recommendations ----------------------------------------
    # A subscription that shows resources but no compute is skipped. One that shows no resources at all
    # may be one the account can't read, so it still gets requests.
    $eligibleSubs = @($Subscriptions | Where-Object { -not (Get-ReservationIneligibleOffer -Subscription $_) })
    $computeSubs = $null
    $seenSubs = $null
    if ($eligibleSubs.Count -gt 0) {
        try {
            $computeSubs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $seenSubs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            $types = ($script:SavingsPlanComputeTypes | ForEach-Object { "'$_'" }) -join ', '
            $ids = @($eligibleSubs | ForEach-Object { [string]$_.Id })
            for ($offset = 0; $offset -lt $ids.Count; $offset += 500) {
                $chunk = @($ids[$offset..([math]::Min($offset + 499, $ids.Count - 1))])
                $inventory = Search-AzGraphSafe -Query "resources | summarize resources = count(), compute = countif(type in~ ($types)) by subscriptionId" -Subscription $chunk -First 1000 -All
                if ($null -eq $inventory -or $null -eq $inventory.Data) { throw 'Resource Graph response is unreadable.' }
                foreach ($row in @($inventory.Data)) {
                    [void]$seenSubs.Add([string]$row.subscriptionId)
                    if ([int]$row.compute -gt 0) { [void]$computeSubs.Add([string]$row.subscriptionId) }
                }
            }
        }
        catch {
            $computeSubs = $null
            $seenSubs = $null
            Write-Host "    Couldn't read the compute inventory, so every subscription gets a recommendation request: $($_.Exception.Message)" -ForegroundColor DarkGray
        }
    }
    $recSubs = @($eligibleSubs | Where-Object { $null -eq $computeSubs -or $computeSubs.Contains([string]$_.Id) -or -not $seenSubs.Contains([string]$_.Id) })
    $unseen = if ($seenSubs) { @($recSubs | Where-Object { -not $seenSubs.Contains([string]$_.Id) }).Count } else { 0 }
    $recRequests = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($term in @('P1Y', 'P3Y')) {
        foreach ($sub in $recSubs) {
            $f = [uri]::EscapeDataString("properties/lookBackPeriod eq 'Last30Days' and properties/term eq '$term' and properties/scope eq 'Single'")
            $recRequests.Add(@{ Method = 'GET'; Scope = "Subscription: $($sub.Name)"; SubscriptionId = [string]$sub.Id; Path = "/subscriptions/$($sub.Id)/providers/Microsoft.CostManagement/benefitRecommendations?api-version=2023-11-01&`$filter=$f" })
        }
        foreach ($billingScope in $billingScopes) {
            $f = [uri]::EscapeDataString("properties/lookBackPeriod eq 'Last30Days' and properties/term eq '$term' and properties/scope eq 'Shared'")
            $recRequests.Add(@{ Method = 'GET'; Scope = "Shared: $($billingScope.Name)"; SubscriptionId = $null; Path = "$($billingScope.Id)/providers/Microsoft.CostManagement/benefitRecommendations?api-version=2023-11-01&`$filter=$f" })
        }
    }
    $skipped = $Subscriptions.Count - $recSubs.Count
    Write-Host "    Reading savings plan recommendations: $(Format-SavingsPlanCount -Count $recRequests.Count -One 'request' -Many 'requests') for $(Format-SavingsPlanCount -Count $recSubs.Count -One 'subscription' -Many 'subscriptions')$(if ($unseen -gt 0) { ", including $unseen with no resources your account can see" })$(if ($billingScopes.Count) { " and $(Format-SavingsPlanCount -Count $billingScopes.Count -One 'billing scope' -Many 'billing scopes')" })$(if ($skipped -gt 0) { "; skipped $(Format-SavingsPlanCount -Count $skipped -One 'subscription' -Many 'subscriptions') with no compute or an offer that can't use savings plans" })." -ForegroundColor Gray
    $recommendations = [System.Collections.Generic.List[pscustomobject]]::new()
    $recFailed = 0
    if ($recRequests.Count -gt 0) {
        Invoke-AzRestMethodParallel -Requests $recRequests.ToArray()
        foreach ($request in $recRequests) {
            try {
                if ($request.Response -and $request.Response.StatusCode -eq 204) { continue }
                foreach ($item in @((Get-FinOpsListResult -FirstResponse $request.Response -Context "savings plan recommendations for $($request.Scope)").value)) {
                    $row = ConvertTo-SavingsPlanRecommendation -Item $item -Scope $request.Scope -SubscriptionId $request.SubscriptionId
                    if ($row) { $recommendations.Add($row) }
                }
            }
            catch { $recFailed++ }
        }
        if ($recFailed -ge $recRequests.Count) {
            [void]$gaps.Add('Savings plan recommendations couldn''t be read.')
        }
        else {
            if ($recFailed -gt 0) { [void]$gaps.Add("Savings plan recommendations couldn't be read for $recFailed of $(Format-SavingsPlanCount -Count $recRequests.Count -One 'request' -Many 'requests').") }
            [void]$sourcesRead.Add('benefit recommendations')
        }
    }
    if ($billingScopes.Count -eq 0) { [void]$gaps.Add('Shared-scope recommendations need a billing reader role (EA Enterprise Administrator read only, or MCA billing profile reader). Per-subscription recommendations are shown instead; a shared plan usually saves more.') }

    if ($sourcesRead.Count -eq 0) {
        throw "No savings plan data could be read. $($gaps -join ' ')"
    }

    # -- 6: Totals and findings ---------------------------------------------
    $hourlyByCurrency = @($activePlans | Where-Object { $null -ne $_.HourlyCommitment -and $_.Currency } | Group-Object Currency)
    $commitCurrency = if ($hourlyByCurrency.Count -eq 1) { $hourlyByCurrency[0].Name } else { $null }
    $hourlyTotal = if ($commitCurrency) { [math]::Round(($hourlyByCurrency[0].Group | Measure-Object HourlyCommitment -Sum).Sum, 3) } else { $null }
    $weighted = @($activePlans | Where-Object { $null -ne $_.Utilization30Day -and $null -ne $_.HourlyCommitment -and $_.Currency -eq $commitCurrency })
    $weightedHours = ($weighted | Measure-Object HourlyCommitment -Sum).Sum
    $utilization30 = if ($commitCurrency -and $weightedHours -gt 0) { [math]::Round((($weighted | ForEach-Object { $_.Utilization30Day * $_.HourlyCommitment }) | Measure-Object -Sum).Sum / $weightedHours, 1) } else { $null }
    $unusedPlans = @($activePlans | Where-Object { $null -ne $_.UnusedCost30Day -and $_.Currency -eq $commitCurrency })
    $unused30 = if ($commitCurrency -and $unusedPlans.Count -gt 0) { [math]::Round(($unusedPlans | Measure-Object UnusedCost30Day -Sum).Sum, 2) } else { $null }

    # One option per scope counts toward totals. The 1- and 3-year terms are alternatives, and so is a
    # second item Azure sometimes returns for the same subscription and term. Billing profiles can bill
    # in different currencies, so amounts are only compared within one currency.
    $scopeKey = { param($Rec) if ($Rec.SubscriptionId) { 'subscription:' + ([string]$Rec.SubscriptionId).ToLowerInvariant() } else { 'shared:' + ([string]$Rec.Scope).ToLowerInvariant() } }
    $bestByScope = @($recommendations | Where-Object { $null -ne $_.AnnualSavings } | Group-Object { "$(& $scopeKey $_)|$([string]$_.Currency)" } | ForEach-Object { $_.Group | Sort-Object AnnualSavings -Descending | Select-Object -First 1 })
    foreach ($rec in $bestByScope) { $rec.Best = $true }
    $sharedBest = @($bestByScope | Where-Object { $_.Scope -like 'Shared:*' })
    $sharedCurrencies = @($sharedBest | ForEach-Object { [string]$_.Currency } | Where-Object { $_ } | Select-Object -Unique)
    $bestShared = if ($sharedCurrencies.Count -eq 1) { @($sharedBest | Where-Object { [string]$_.Currency -eq $sharedCurrencies[0] } | Sort-Object AnnualSavings -Descending | Select-Object -First 1) } else { @() }
    $bestSingle = @($bestByScope | Where-Object { $_.Scope -like 'Subscription:*' })
    $singleCurrency = @($bestSingle | ForEach-Object Currency | Select-Object -Unique)
    $singleTotal = if ($bestSingle.Count -gt 0 -and $singleCurrency.Count -eq 1) { [math]::Round(($bestSingle | Measure-Object AnnualSavings -Sum).Sum, 2) } else { $null }

    $findings = [System.Collections.Generic.List[pscustomobject]]::new()
    $addFinding = { param($Severity, $Finding, $NextStep, $MonthlyAmount, $Currency)
        $findings.Add([pscustomobject]@{ Severity = $Severity; Finding = $Finding; NextStep = $NextStep; MonthlyAmount = $MonthlyAmount; Currency = $Currency }) }
    $money = { param($Value, $Currency) if ($null -eq $Value -or -not $Currency) { 'an unknown amount' } else { '{0} {1:N2}' -f $Currency, [double]$Value } }
    $perHour = { param($Value, $Currency) if ($null -eq $Value -or -not $Currency) { 'an unknown amount an hour' } else { '{0} {1:#,0.00#} an hour' -f $Currency, [double]$Value } }
    # Hub periods are a month ('Nov 2026'); Cost Management periods are a date range.
    $during = { param($Period) if ($Period -match '^\d{4}-\d{2}-\d{2} to ') { "from $Period" } else { "in $Period" } }
    $underused = @($activePlans | Where-Object { $null -ne $_.Utilization30Day -and $_.Utilization30Day -lt 95 })
    $hiddenUnused = ($plans.Count -eq 0 -and $savings -and $savings.UnusedCost -gt 0)
    $fixFirst = if ($underused.Count -gt 0 -or $hiddenUnused) { 'Fix the unused commitment first, because a wider scope on the plans you have may cover some of this usage. ' } else { '' }
    foreach ($plan in $activePlans) {
        if ($null -ne $plan.Utilization30Day -and $plan.Utilization30Day -lt 95) {
            $severity = if ($plan.Utilization30Day -lt 80) { 'Red' } else { 'Yellow' }
            $window = if ($plan.Start -and ($now - $plan.Start).TotalDays -lt 30) { "since it started on $($plan.Start.ToString('yyyy-MM-dd'))" } else { 'over 30 days' }
            & $addFinding $severity "$($plan.Name) used $($plan.Utilization30Day)% of its hourly commitment $window. About $(& $money $plan.UnusedCost30Day $plan.Currency) of commitment went unused." (Get-SavingsPlanScopeTip -ScopeType $plan.AppliedScope) $(if ($null -ne $plan.UnusedCost30Day) { $plan.UnusedCost30Day }) $plan.Currency
        }
        if ($null -ne $plan.DaysToExpiry -and $plan.DaysToExpiry -le 90) {
            if ($plan.Renew) {
                & $addFinding 'Green' "$($plan.Name) renews automatically on $($plan.Expiry.ToString('yyyy-MM-dd'))." 'Confirm the renewal amount still matches steady compute usage.' $null $null
            }
            else {
                & $addFinding 'Red' "$($plan.Name) expires on $($plan.Expiry.ToString('yyyy-MM-dd')) ($($plan.DaysToExpiry) days) and won't renew. The usage it covers goes back to pay-as-you-go rates." 'Turn on renewal or buy a replacement plan before it expires.' $null $null
            }
        }
    }
    if ($hiddenUnused) {
        # Covered cost is the amortized commitment that usage used, so used plus unused is the commitment.
        $committed = $savings.CoveredCost + $savings.UnusedCost
        $unusedPct = if ($committed -gt 0) { [math]::Round(100 * $savings.UnusedCost / $committed, 1) } else { $null }
        & $addFinding $(if ($null -ne $unusedPct -and $unusedPct -gt 20) { 'Red' } else { 'Yellow' }) "Savings plans left $(& $money $savings.UnusedCost $savings.Currency) of commitment unused $(& $during $savings.Period)$(if ($null -ne $unusedPct) { ", $unusedPct% of the $(& $money $committed $savings.Currency) committed" }). This is from $($savings.Source) data; your account can't see which plans." 'Ask for the Savings plan reader role to see each plan''s utilization and scope. Then widen the scope of the underused plans, or check whether the usage they were sized for moved.' $savings.UnusedCost $savings.Currency
    }
    $bestOverall = if ($bestShared.Count -gt 0) { $bestShared[0] }
    elseif ($sharedBest.Count -eq 0 -and $singleCurrency.Count -eq 1) { @($bestSingle | Sort-Object AnnualSavings -Descending | Select-Object -First 1)[0] }
    else { $null }
    if ($bestShared.Count -gt 0) {
        $b = $bestShared[0]
        & $addFinding 'Yellow' "A $($b.Term -replace 'P(\d)Y', '$1-year') shared savings plan at $(& $perHour $b.HourlyCommitment $b.Currency) would save about $(& $money $b.AnnualSavings $b.Currency) a year ($($b.SavingsPercent)% of eligible usage cost, $($b.CoveragePercent)% coverage)." "$($fixFirst)$(if ($fixFirst) { 'Then compare' } else { 'Compare' }) it with the reservation recommendations before you buy it in the Azure portal under Savings plans." $([math]::Round($b.AnnualSavings / 12, 2)) $b.Currency
    }
    elseif ($sharedCurrencies.Count -gt 1) {
        & $addFinding 'Yellow' "Shared savings plan recommendations came back in $($sharedCurrencies.Count) currencies ($($sharedCurrencies -join ', ')), one for each billing scope, so they aren't ranked against each other." "$($fixFirst)Compare the best option for each billing scope in the recommendations table before you buy." $null $null
    }
    elseif ($singleTotal -gt 0) {
        & $addFinding 'Yellow' "Per-subscription savings plans would save about $(& $money $singleTotal $singleCurrency[0]) a year across $(Format-SavingsPlanCount -Count $bestSingle.Count -One 'subscription' -Many 'subscriptions'), using the best option in each." "$($fixFirst)A shared plan usually saves more; ask a billing reader to check the shared-scope recommendation." $([math]::Round($singleTotal / 12, 2)) $singleCurrency[0]
    }
    if ($savings -and $savings.Measured -and $savings.NetSavings -gt 0) {
        & $addFinding 'Green' "Savings plans saved $(& $money $savings.NetSavings $savings.Currency) net $(& $during $savings.Period), from $($savings.Source) data: $(& $money $savings.GrossSavings $savings.Currency) on the usage they covered, less $(& $money $savings.UnusedCost $savings.Currency) of unused commitment." 'Track this monthly. A falling number means usage moved off covered services or the plans are underused.' $null $null
    }
    elseif ($savings -and $savings.Measured -and $savings.NetSavings -lt 0) {
        & $addFinding 'Red' "Savings plans cost $(& $money (-$savings.NetSavings) $savings.Currency) more than pay-as-you-go rates would have $(& $during $savings.Period), from $($savings.Source) data: $(& $money $savings.GrossSavings $savings.Currency) saved on the usage they covered, less $(& $money $savings.UnusedCost $savings.Currency) of unused commitment." 'Fix the unused commitment first. Widen the scope of underused plans, or check whether the usage they were sized for moved.' $null $null
    }
    if ($coverage -and $null -ne $coverage.Pct -and $coverage.Pct -lt 50 -and $recommendations.Count -gt 0) {
        & $addFinding 'Yellow' "Reservations and savings plans covered $($coverage.Pct)% of compute spend $(& $during $coverage.Period), from $($coverage.Source) data." 'Steady compute usage above that is a candidate for a savings plan or reservation.' $null $null
    }
    if ($plans.Count -eq 0 -and $planAccess -eq 'Read') {
        & $addFinding 'Yellow' 'No savings plans are visible to your account.' 'If the customer has plans, ask for the Savings plan reader role at tenant scope; plans scoped elsewhere are hidden without it.' $null $null
    }
    $severityOrder = @{ Red = 0; Yellow = 1; Green = 2 }
    $sortedFindings = @($findings | Sort-Object @{ Expression = { $severityOrder[$_.Severity] } }, @{ Expression = { if ($null -ne $_.MonthlyAmount) { [double]$_.MonthlyAmount } else { 0 } }; Descending = $true })

    $note = @(
        "$(Format-SavingsPlanCount -Count $plans.Count -One 'savings plan' -Many 'savings plans') visible, $($activePlans.Count) active."
        if ($null -ne $utilization30) { "30-day utilization $utilization30% (weighted by hourly commitment)." }
        if ($savings -and -not $savings.Measured) { 'Savings aren''t measured without a FinOps hub.' }
        $gaps
    ) -join ' '

    return [pscustomobject]@{
        Plans                 = @($plans)
        DailyUtilization      = @($daily)
        Recommendations       = @($recommendations | Sort-Object Scope, Term, @{ Expression = 'Best'; Descending = $true }, @{ Expression = 'AnnualSavings'; Descending = $true })
        Findings              = $sortedFindings
        PlanCount             = $plans.Count
        ActivePlanCount       = $activePlans.Count
        PlanAccess            = $planAccess
        HourlyCommitmentTotal = $hourlyTotal
        CommitmentCurrency    = $commitCurrency
        Utilization30Day      = $utilization30
        UnusedCost30Day       = $unused30
        Savings               = $savings
        Coverage              = $coverage
        BestRecommendation    = $bestOverall
        PerSubscriptionAnnualSavings = $singleTotal
        # Whether a clean result can be claimed: every recommendation request was read, and every active plan's utilization is known.
        # Without a billing scope, the shared-scope recommendation isn't read, and a shared plan could still help.
        RecommendationsChecked = ($recRequests.Count -gt 0 -and $recFailed -eq 0 -and $billingScopes.Count -gt 0)
        UtilizationComplete   = (@($activePlans | Where-Object { $null -eq $_.Utilization30Day }).Count -eq 0)
        SourcesRead           = @($sourcesRead)
        AccessGaps            = @($gaps)
        CoverageIncomplete    = ($gaps.Count -gt 0)
        HasData               = $true
        Note                  = $note
    }
}
