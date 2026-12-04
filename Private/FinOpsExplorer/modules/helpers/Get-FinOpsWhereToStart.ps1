# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

###########################################################################
# GET-FINOPSWHERETOSTART.PS1
# WHERE TO START, AND WHICH SCANS ACCESS LIMITED
###########################################################################
# Purpose: Turn a run's results into a short, ranked list of places to start,
#          and group the scans that access limited by the role that unblocks
#          them. The report, ScanSummary.txt, and the terminal share both.
#
# Each amount is either spend a step could free for other priorities (Kind
# Frees) or added spend a step needs, such as moving off a retiring SKU
# (Kind Needs).
#
# Ranking: steps that could free money come first, largest first, when they
# share one currency. With more than one currency they keep a fixed order:
# commitments, Advisor, orphaned resources, unused savings plans, Azure
# Hybrid Benefit. Steps that need added spend follow, then steps without an
# amount, in a fixed order. Estimates can overlap (Advisor can also flag an
# orphaned disk), so the list never adds them together.
#
# -- Functions -----------------------------------------------------------
# Get-FinOpsWhereToStart   -> up to -Top items, ranked
# Get-FinOpsAccessGap      -> one entry per role, with the scans it would unblock
###########################################################################

function Get-FinOpsWhereToStart {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][hashtable]$Results,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Modules,
        [ValidateRange(1, 50)][int]$Top = 5
    )

    $selected = @{}
    foreach ($module in $Modules) { if ($module.Selected) { $selected[[string]$module.Fn] = $module } }
    $items = [System.Collections.Generic.List[pscustomobject]]::new()

    $usable = {
        param([string]$Fn)
        $selected.ContainsKey($Fn) -and -not $Results.ContainsKey("_error_$Fn") -and $null -ne $Results[$Fn]
    }
    $isCurrency = { param($Value) ([string]$Value) -cmatch '^[A-Z]{3}$' -and [string]$Value -notin @('XXX', 'XTS') }
    $new = {
        param([string]$Fn, [int]$Order, [string]$Title, [string]$Detail, [string]$NextStep, $Monthly, [string]$Currency, [string]$Kind = 'Frees', [bool]$Partial = $false)
        $module = $selected[$Fn]
        # A scan that couldn't read everything gives a lower bound.
        $about = if ($Partial) { 'at least about' } else { 'about' }
        $amountText = if ($null -eq $Monthly) { $null }
        elseif ($Kind -eq 'Needs') { [string]::Format([cultureinfo]::InvariantCulture, 'needs {0} {1} {2:N0} a month more', $about, $Currency, [double]$Monthly) }
        else { [string]::Format([cultureinfo]::InvariantCulture, 'could free {0} {1} {2:N0} a month', $about, $Currency, [double]$Monthly) }
        [pscustomobject]@{
                Title         = $Title
                Detail        = $Detail
                NextStep      = $NextStep
                MonthlyAmount = if ($null -ne $Monthly) { [math]::Round([double]$Monthly, 2) } else { $null }
                Currency      = if ($null -ne $Monthly) { $Currency } else { $null }
                Kind          = if ($null -ne $Monthly) { $Kind } else { $null }
                Partial       = ($null -ne $Monthly -and $Partial)
                AmountText    = $amountText
                Function      = $Fn
                ScanName      = [string]$module.Name
                Target        = 'tab-' + ([string]$module.Category -replace '[^A-Za-z0-9]', '')
                Anchor        = 'scan-' + ($Fn -replace '[^a-zA-Z0-9\-]', '')
                Order         = $Order
            }
    }
    $unpriced = [System.Collections.Generic.List[pscustomobject]]::new()
    $add = { param([string]$Fn, [int]$Order, [string]$Title, [string]$Detail, [string]$NextStep, $Monthly, [string]$Currency, [string]$Kind = 'Frees', [bool]$Partial = $false) $items.Add((& $new $Fn $Order $Title $Detail $NextStep $Monthly $Currency $Kind $Partial)) }
    $addUnpriced = { param([string]$Fn, [int]$Order, [string]$Title, [string]$Detail, [string]$NextStep) $unpriced.Add((& $new $Fn $Order $Title $Detail $NextStep $null $null)) }
    $plural = { param([int]$Count, [string]$One, [string]$Many) if ($Count -eq 1) { "1 $One" } else { "$Count $Many" } }

    # -- Priced ---------------------------------------------------------------
    $commitmentAdded = $false
    if (& $usable 'Get-ReservationAdvice') {
        $recs = @($Results['Get-ReservationAdvice'].AdvisorRecommendations | Where-Object { $_ -and $null -ne $_.AnnualSavings -and [double]$_.AnnualSavings -gt 0 })
        $currencies = @($recs | ForEach-Object { ([string]$_.Currency).Trim().ToUpperInvariant() } | Select-Object -Unique)
        if ($recs.Count -gt 0 -and $currencies.Count -eq 1 -and (& $isCurrency $currencies[0])) {
            # Terms and plan types are alternatives: a savings plan or the reservations, never both.
            $annual = 0.0
            $subscriptions = @($recs | Group-Object SubscriptionId)
            foreach ($group in $subscriptions) {
                $planBest = [double](@($group.Group | Where-Object { "$($_.Solution) $($_.Problem)" -match '(?i)savings plan' }) | Measure-Object AnnualSavings -Maximum).Maximum
                $reservationTotal = 0.0
                foreach ($sku in @(@($group.Group | Where-Object { "$($_.Solution) $($_.Problem)" -notmatch '(?i)savings plan' }) | Group-Object SKU, Region, ResourceType)) {
                    $reservationTotal += [double]($sku.Group | Measure-Object AnnualSavings -Maximum).Maximum
                }
                $annual += [math]::Max($planBest, $reservationTotal)
            }
            & $add 'Get-ReservationAdvice' 1 'Buy reservations or savings plans' "Advisor's best option in each of $(& $plural $subscriptions.Count 'subscription' 'subscriptions'). Terms and plan types are alternatives, so only the best one counts." 'Open Reservation Advice, compare the options for each subscription, and check current coverage before you buy.' ($annual / 12) $currencies[0] 'Frees' ($Results['Get-ReservationAdvice'].CoverageIncomplete -eq $true)
            $commitmentAdded = $true
        }
    }
    $savingsPlan = if (& $usable 'Get-SavingsPlanReview') { $Results['Get-SavingsPlanReview'] } else { $null }
    # Unused commitment comes from the plans under 95% when the account can see plans, and from
    # cost data when it can't. Healthy plans are left out, so the amount is what fixing them can recover.
    $unusedItem = $null
    if ($savingsPlan) {
        $activePlans = @($savingsPlan.Plans | Where-Object { $_ -and $_.Active })
        $low = @($activePlans | Where-Object { $null -ne $_.Utilization30Day -and $_.Utilization30Day -lt 95 -and $null -ne $_.UnusedCost30Day -and [string]$_.Currency -eq [string]$savingsPlan.CommitmentCurrency })
        $lowUnused = [double]($low | Measure-Object UnusedCost30Day -Sum).Sum
        $costData = $savingsPlan.Savings
        if ($low.Count -gt 0 -and $lowUnused -gt 0 -and (& $isCurrency $savingsPlan.CommitmentCurrency)) {
            $shared = @($low | Where-Object { [string]$_.AppliedScope -match '^Shared' }).Count
            $nextStep = if ($shared -eq $low.Count) { 'Check whether the usage the plans were sized for moved, shrank, or now runs under reservations.' }
            elseif ($shared -eq 0) { 'Widen their scope, up to Shared, so usage in other subscriptions can use them.' }
            else { 'Widen the scope of the plans that aren''t shared so usage elsewhere can use them. For the shared plans, check whether the usage they were sized for moved or shrank.' }
            $detail = if ($activePlans.Count -eq 1) { "The active savings plan used $($low[0].Utilization30Day)% of its hourly commitment over the last 30 days. This much went unused." }
            else { "$($low.Count) of $($activePlans.Count) active savings plans used less than 95% of their hourly commitment over the last 30 days. This much of their commitment went unused." }
            $unusedItem = @{ Detail = $detail; NextStep = $nextStep; Amount = $lowUnused; Currency = $savingsPlan.CommitmentCurrency; Partial = ($savingsPlan.UtilizationComplete -eq $false) }
        }
        elseif (@($savingsPlan.Plans).Count -eq 0 -and $costData -and $costData.UnusedCost -gt 0 -and (& $isCurrency $costData.Currency)) {
            $during = if ([string]$costData.Period -match '^\d{4}-\d{2}-\d{2} to ') { "from $($costData.Period)" } else { "in $($costData.Period)" }
            $unusedItem = @{
                Detail   = "$($costData.Source) data shows this much savings plan commitment went unused $during. Your account can't see which plans."
                NextStep = 'Ask for the Savings plan reader role to see each plan''s utilization and scope, then widen the scope of the underused plans.'
                Amount   = $costData.UnusedCost; Currency = $costData.Currency
            }
        }
    }
    $fixFirst = if ($unusedItem) { 'Fix the underused plans first, because a wider scope may cover some of this usage. Then ' } else { '' }
    if (-not $commitmentAdded -and $savingsPlan -and $savingsPlan.BestRecommendation) {
        $best = $savingsPlan.BestRecommendation
        $term = ([string]$best.Term) -replace '^P(\d)Y$', '$1-year'
        $recommendationsPartial = ($savingsPlan.RecommendationsChecked -eq $false)
        if ([string]$best.Scope -like 'Shared:*' -and $best.AnnualSavings -gt 0 -and (& $isCurrency $best.Currency)) {
            $hourly = [string]::Format([cultureinfo]::InvariantCulture, '{0:#,0.00#}', [double]$best.HourlyCommitment)
            & $add 'Get-SavingsPlanReview' 1 'Buy a savings plan' "A $term shared savings plan at $($best.Currency) $hourly an hour, covering $($best.CoveragePercent)% of eligible compute." "$(if ($fixFirst) { "$($fixFirst)compare" } else { 'Compare' }) it with reservations for steady VMs before you buy it in the Azure portal under Savings plans." ($best.AnnualSavings / 12) $best.Currency 'Frees' $recommendationsPartial
        }
        elseif ($savingsPlan.PerSubscriptionAnnualSavings -gt 0 -and (& $isCurrency $best.Currency)) {
            & $add 'Get-SavingsPlanReview' 1 'Buy savings plans' 'Per-subscription savings plans, using the best option in each subscription. A shared plan usually saves more.' "$(if ($fixFirst) { "$($fixFirst)ask" } else { 'Ask' }) a billing reader for the shared-scope recommendation before you buy." ($savingsPlan.PerSubscriptionAnnualSavings / 12) $best.Currency 'Frees' $recommendationsPartial
        }
    }

    if (& $usable 'Get-OptimizationAdvice') {
        $advice = $Results['Get-OptimizationAdvice']
        $currency = ([string]$advice.Currency).Trim().ToUpperInvariant()
        if ($advice.EstimatedAnnualSavings -gt 0 -and (& $isCurrency $currency)) {
            $recs = @($advice.Recommendations | Where-Object { $_ })
            $high = @($recs | Where-Object { $_.Impact -eq 'High' }).Count
            $topCategory = @($recs | Group-Object Category | Sort-Object Count -Descending | Select-Object -First 1)
            $detail = "$(& $plural $recs.Count 'Advisor recommendation' 'Advisor recommendations'), $high high impact."
            if ($topCategory.Count -gt 0) { $detail += " Most common: $($topCategory[0].Name) ($($topCategory[0].Count))." }
            & $add 'Get-OptimizationAdvice' 2 'Act on Advisor cost recommendations' $detail 'Start with the high-impact rightsizing and shutdown items in Optimization Advice.' ($advice.EstimatedAnnualSavings / 12) $currency 'Frees' ($advice.CoverageIncomplete -eq $true)
        }
    }

    $orphanUnpriced = $null
    if (& $usable 'Get-OrphanedResources') {
        $orphans = $Results['Get-OrphanedResources']
        $count = [int]$orphans.TotalCount
        if ($count -gt 0) {
            $title = "Delete $(& $plural $count 'orphaned resource' 'orphaned resources')"
            if ($orphans.MonthlyCost -gt 0 -and (& $isCurrency $orphans.Currency)) {
                & $add 'Get-OrphanedResources' 3 $title "Observed cost in $($orphans.CostPeriod), across $($orphans.CostedCount) of $count resources with cost data." 'Confirm each owner, then delete unattached disks, IPs, and empty resources.' $orphans.MonthlyCost $orphans.Currency 'Frees' ([int]$orphans.CostedCount -lt $count -or -not [string]::IsNullOrWhiteSpace([string]$orphans.CostIssue))
            }
            else { $orphanUnpriced = $title }
        }
    }

    if ($unusedItem) {
        & $add 'Get-SavingsPlanReview' 4 'Fix underused savings plans' $unusedItem.Detail $unusedItem.NextStep $unusedItem.Amount $unusedItem.Currency 'Frees' ($unusedItem.Partial -eq $true)
    }

    if (& $usable 'Get-AHBOpportunities') {
        $ahb = $Results['Get-AHBOpportunities']
        $vms = @($ahb.WindowsVMs | Where-Object { $_ }).Count
        if ($vms -gt 0 -and $ahb.EstMonthlyVMSavings -gt 0 -and (& $isCurrency $ahb.SavingsCurrency)) {
            & $add 'Get-AHBOpportunities' 5 "Turn on Azure Hybrid Benefit for $(& $plural $vms 'Windows VM' 'Windows VMs')" 'List-price estimate for 730 hours. It applies only where the customer has qualifying Windows Server licenses.' 'Confirm license entitlement with the licensing team, then enable it on the VMs.' $ahb.EstMonthlyVMSavings $ahb.SavingsCurrency
        }
    }

    # Moving off a retired or retiring SKU can free money (newer VM sizes often list lower) or
    # need more (Standard SSD, Standard Load Balancer). The amount is the net list-price change.
    $legacyUnpriced = $null
    if (& $usable 'Get-LegacyResources') {
        $legacy = $Results['Get-LegacyResources']
        $moving = @($legacy.LegacyResources | Where-Object { $_ -and $_.Status -in @('Retired', 'Retiring') })
        if ($moving.Count -gt 0) {
            $retired = @($moving | Where-Object { $_.Status -eq 'Retired' }).Count
            $next = @($moving | Where-Object { $_.Status -eq 'Retiring' -and $_.RetirementDate } | Sort-Object RetirementDate | Select-Object -First 1)
            $increase = [double]$legacy.MonthlyListPriceIncrease
            $decrease = [double]$legacy.MonthlyListPriceDecrease
            $net = [math]::Round($increase - $decrease, 2)
            $detail = @(
                if ($retired -gt 0) { "$(& $plural $retired 'resource is' 'resources are') already retired and unsupported." }
                if ($next.Count -gt 0) { "The next retirement is on $(([datetime]::ParseExact([string]$next[0].RetirementDate, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)).ToString('MMMM d, yyyy', [cultureinfo]::InvariantCulture))." }
                if ($increase -gt 0 -and $decrease -gt 0) { [string]::Format([cultureinfo]::InvariantCulture, 'At USD list prices, some moves need about USD {0:N0} a month more and others free about USD {1:N0}.', $increase, $decrease) }
                elseif ($increase -gt 0 -or $decrease -gt 0) { 'Amounts are USD list prices.' }
                # Unpriced resources can move the net either way, so the reason is shown, not a lower bound.
                if (-not [string]::IsNullOrWhiteSpace([string]$legacy.CostIssue)) { [string]$legacy.CostIssue }
            ) -join ' '
            $title = "Move $(& $plural $moving.Count 'resource' 'resources') off retired or retiring SKUs"
            $nextStep = 'Start with the retired ones in Legacy Resources. Each row links to Microsoft''s guidance and shows the list-price change.'
            if ([math]::Abs($net) -ge 0.5) {
                & $add 'Get-LegacyResources' 6 $title $detail $nextStep ([math]::Abs($net)) 'USD' $(if ($net -gt 0) { 'Needs' } else { 'Frees' })
            }
            else { $legacyUnpriced = @{ Title = $title; Detail = $detail; NextStep = $nextStep; Order = $(if ($retired -gt 0) { 9 } else { 16 }) } }
        }
    }

    # -- Unpriced -------------------------------------------------------------
    if ($legacyUnpriced) {
        & $addUnpriced 'Get-LegacyResources' $legacyUnpriced.Order $legacyUnpriced.Title $legacyUnpriced.Detail $legacyUnpriced.NextStep
    }
    if ($orphanUnpriced) {
        & $addUnpriced 'Get-OrphanedResources' 10 $orphanUnpriced 'No cost was read for them, so they aren''t ranked by amount.' 'Confirm each owner, then delete unattached disks, IPs, and empty resources.'
    }
    if (& $usable 'Get-IdleVMs') {
        $idle = [int]$Results['Get-IdleVMs'].Count
        if ($idle -gt 0) { & $addUnpriced 'Get-IdleVMs' 11 "Review $(& $plural $idle 'idle or underused VM' 'idle or underused VMs')" 'Low CPU and network use over 14 days.' 'Shut down, resize, or delete them after you check with each owner.' }
    }
    if (& $usable 'Get-CommitmentUtilization') {
        $low = @($Results['Get-CommitmentUtilization'].UnderutilizedRIs | Where-Object { $_ }).Count
        if ($low -gt 0) { & $addUnpriced 'Get-CommitmentUtilization' 12 "Review $(& $plural $low 'reservation' 'reservations') under 80% used" 'Unused reservation hours are paid for anyway.' 'Change the reservation scope, or exchange it for a size that matches current usage.' }
    }
    if (& $usable 'Get-BudgetStatus') {
        $budgets = $Results['Get-BudgetStatus']
        if ($budgets.OverBudgetCount -gt 0) { & $addUnpriced 'Get-BudgetStatus' 13 "$(& $plural ([int]$budgets.OverBudgetCount) 'budget is' 'budgets are') over" 'Spend passed the budget amount for the current period.' 'Find the cost driver in Resource Costs and agree on a fix with the budget owner.' }
        elseif ($budgets.AtRiskCount -gt 0) { & $addUnpriced 'Get-BudgetStatus' 13 "$(& $plural ([int]$budgets.AtRiskCount) 'budget is' 'budgets are') at risk" 'The forecast or spend is close to the budget amount.' 'Review the forecast with each budget owner before the period ends.' }
    }
    if (& $usable 'Get-AnomalyAlerts') {
        $active = [int]$Results['Get-AnomalyAlerts'].ActiveAlertCount
        if ($active -gt 0) { & $addUnpriced 'Get-AnomalyAlerts' 14 "Investigate $(& $plural $active 'active cost alert' 'active cost alerts')" 'Cost Management raised these alerts and they are still active.' 'Open each alert in Cost Management, find the cause, and dismiss or resolve it.' }
    }
    if (& $usable 'Get-StorageTierAdvice') {
        $storage = [int]$Results['Get-StorageTierAdvice'].Count
        if ($storage -gt 0) { & $addUnpriced 'Get-StorageTierAdvice' 15 "Move $(& $plural $storage 'storage account' 'storage accounts') to a cooler tier" 'Few transactions in 30 days for the data they hold.' 'Set a lifecycle management rule to move data to Cool or Archive.' }
    }

    # Money a step could free is ranked by amount; added spend a step needs comes after it.
    $frees = @($items | Where-Object { $_.Kind -ne 'Needs' })
    $currencies = @($frees | ForEach-Object Currency | Select-Object -Unique)
    $rankedFrees = if ($currencies.Count -le 1) { @($frees | Sort-Object @{ Expression = { $_.MonthlyAmount }; Descending = $true }, Order) } else { @($frees | Sort-Object Order) }
    $ranked = @(@($rankedFrees) + @($items | Where-Object { $_.Kind -eq 'Needs' } | Sort-Object Order) + @($unpriced | Sort-Object Order) | Select-Object -First $Top)
    for ($i = 0; $i -lt $ranked.Count; $i++) { $ranked[$i] | Add-Member -NotePropertyName Rank -NotePropertyValue ($i + 1) -Force }
    return $ranked
}

function Get-FinOpsAccessGap {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][hashtable]$Results,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Modules,
        [hashtable]$PermissionInfo = @{}
    )

    if ($null -eq $PermissionInfo) { $PermissionInfo = @{} }
    $byRole = [ordered]@{}
    foreach ($module in @($Modules | Where-Object { $_.Selected })) {
        $fn = [string]$module.Fn
        $data = $Results[$fn]
        $errorMessage = [string]$Results["_error_$fn"]
        $role = $null
        if ($fn -eq 'Get-SavingsPlanReview' -and -not $errorMessage -and $data.PlanAccess -eq 'Denied') {
            $role = 'Savings plan reader at tenant scope'
        }
        elseif (($errorMessage -and (Test-ScanPermissionError -Message $errorMessage)) -or (-not $errorMessage -and $data.AccessDenied -contains $true)) {
            $role = if ($PermissionInfo.ContainsKey($fn)) { [string]$PermissionInfo[$fn].Role } else { 'A role this scan needs' }
        }
        if (-not $role) { continue }
        if (-not $byRole.Contains($role)) { $byRole[$role] = [System.Collections.Generic.List[string]]::new() }
        $byRole[$role].Add([string]$module.Name)
    }
    return @(foreach ($entry in $byRole.GetEnumerator()) { [pscustomobject]@{ Role = $entry.Key; Scans = @($entry.Value) } })
}
