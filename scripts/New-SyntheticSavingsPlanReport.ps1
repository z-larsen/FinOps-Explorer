###########################################################################
# NEW-SYNTHETICSAVINGSPLANREPORT.PS1
# RUN THE SAVINGS PLANS SCAN ON SYNTHETIC DATA AND CHECK THE RESULTS
###########################################################################
# Purpose: See what the Savings Plans scan reports when every source can be
#          read, and check its amounts, without access to a real tenant.
# Description: Feeds Get-SavingsPlanReview made-up savings plans, daily
# utilization, FinOps hub cost rows, Cost Management amortized cost, and
# purchase recommendations shaped like the Azure API responses. It writes
# the same FinOpsReport.html, CSV, and ScanSummary.txt a real run writes,
# then compares each amount with a value worked out by hand from the inputs.
# A wrong amount fails the run. The scenarios cover the access a customer
# might have:
#   Hub                Savings plan reader, billing reader, and a FinOps hub
#   Api                Savings plan reader and billing reader, no hub
#   NoPlanAccess       A hub, but no Savings plan reader or billing reader
#   BillingReaderOnly  A hub and an EA billing reader, no Savings plan reader
# Nothing calls Azure. With -KustoUri, a HubKusto scenario also runs the hub
# query on a local Kusto emulator. The synthetic rows travel inside the query
# as a datatable, so nothing is created and no database is read.
# Prerequisites: PowerShell 7.
# Usage: ./scripts/New-SyntheticSavingsPlanReport.ps1 [-Scenario Hub] [-KustoUri http://localhost:8082] [-Open]
###########################################################################

#requires -Version 7.0
[CmdletBinding()]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Developer script; the console report is its output.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'The fakes accept the real functions'' parameters so callers bind, and ignore the ones the synthetic data does not need.')]
param(
    [string]$OutputPath = (Join-Path ([IO.Path]::GetTempPath()) 'FinOpsExplorer-synthetic-savings-plans'),
    [ValidateSet('All', 'Hub', 'Api', 'NoPlanAccess', 'BillingReaderOnly')]
    [string[]]$Scenario = @('All'),
    # A local Kusto emulator, such as http://localhost:8082. Adds the HubKusto scenario.
    [string]$KustoUri,
    [string]$KustoDatabase = 'NetDefaultDB',
    # The runtime to test. The Toolkit's Private/FinOpsMultitool folder works too.
    [string]$RuntimeRoot = (Join-Path (Split-Path $PSScriptRoot -Parent) 'Private/FinOpsExplorer'),
    [switch]$Open
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$invariant = [cultureinfo]::InvariantCulture

$scenarioNames = if ($Scenario -contains 'All') { @('Hub', 'Api', 'NoPlanAccess', 'BillingReaderOnly') } else { @($Scenario | Select-Object -Unique) }
if ($KustoUri) {
    $kustoHost = ([uri]$KustoUri).Host
    if ($kustoHost -notin @('localhost', '127.0.0.1', '::1', '[::1]')) {
        throw '-KustoUri must be a local Kusto emulator, such as http://localhost:8082. The synthetic rows are sent inside each query.'
    }
    $scenarioNames += 'HubKusto'
}

# -- Synthetic tenant -----------------------------------------------------
# Every name, ID, and amount is made up.
$now = [datetime]::UtcNow
$today = $now.Date
$tenantId = '00000000-0000-0000-0000-0000000000aa'
$accountName = '12345678'
$accountId = "/providers/Microsoft.Billing/billingAccounts/$accountName"
$newSubscription = {
    param([string]$Number, [string]$Name, [string]$QuotaId)
    [pscustomobject]@{ Id = "00000000-0000-0000-0000-00000000000$Number"; Name = $Name; TenantId = $tenantId; SubscriptionPolicies = [pscustomobject]@{ QuotaId = $QuotaId } }
}
$subscriptions = @(
    & $newSubscription 1 'Contoso Production' 'EnterpriseAgreement_2014-09-01'
    & $newSubscription 2 'Contoso Data Platform' 'EnterpriseAgreement_2014-09-01'
    & $newSubscription 3 'Contoso Dev/Test' 'MSDNDevTest_2014-09-01'
    & $newSubscription 4 'Contoso Networking' 'EnterpriseAgreement_2014-09-01'
    # Visual Studio offers can't use savings plans, and they're billed outside the enrollment, so the hub has no rows for it.
    & $newSubscription 5 'Visual Studio Enterprise (sandbox)' 'MSDN_2014-09-01'
)
$subscriptionByKey = @{ Prod = $subscriptions[0]; Data = $subscriptions[1]; DevTest = $subscriptions[2]; Network = $subscriptions[3]; Sandbox = $subscriptions[4] }
# Subscriptions with resources a savings plan can cover. Networking has resources but no compute, so it's
# skipped. The sandbox is skipped before this inventory runs.
$computeSubscriptionIds = @($subscriptions[0].Id, $subscriptions[1].Id, $subscriptions[2].Id)
$inventorySubscriptionIds = @($subscriptions[0].Id, $subscriptions[1].Id, $subscriptions[2].Id, $subscriptions[3].Id)

# -- Savings plans --------------------------------------------------------
# Daily average utilization repeats each plan's three values, so the 30-day
# averages are exact: 99, 72, 88, and 60 (the Dev/Test plan is 9 days old).
$utc = { param([int]$Year, [int]$Month, [int]$Day) [datetime]::new($Year, $Month, $Day, 0, 0, 0, [DateTimeKind]::Utc) }
$plans = @(
    @{ Key = 'Shared'; Order = '10000000-0000-0000-0000-000000000001'; Plan = '20000000-0000-0000-0000-000000000001'; Name = 'sp-shared-compute-3yr'; Scope = 'Shared'; Term = 'P3Y'; Monthly = $true; Hourly = 40.0; Start = (& $utc 2025 6 1); Expiry = (& $utc 2028 6 1); Renew = $true; State = 'Succeeded'; Daily = @(98, 100, 99) }
    # Expires in 45 days without renewal.
    @{ Key = 'Prod'; Order = '10000000-0000-0000-0000-000000000002'; Plan = '20000000-0000-0000-0000-000000000002'; Name = 'sp-prod-1yr'; Scope = 'Single'; Target = 'Prod'; Term = 'P1Y'; Monthly = $false; Hourly = 12.0; Start = $today.AddDays(-320); Expiry = $today.AddDays(46); Renew = $false; State = 'Succeeded'; Daily = @(70, 72, 74) }
    @{ Key = 'DataMg'; Order = '10000000-0000-0000-0000-000000000003'; Plan = '20000000-0000-0000-0000-000000000003'; Name = 'sp-data-platform-3yr'; Scope = 'ManagementGroup'; Term = 'P3Y'; Monthly = $true; Hourly = 15.0; Start = (& $utc 2026 1 15); Expiry = (& $utc 2029 1 15); Renew = $false; State = 'Succeeded'; Daily = @(85, 88, 91) }
    @{ Key = 'Expired'; Order = '10000000-0000-0000-0000-000000000004'; Plan = '20000000-0000-0000-0000-000000000004'; Name = 'sp-legacy-1yr'; Scope = 'Shared'; Term = 'P1Y'; Monthly = $true; Hourly = 5.0; Start = (& $utc 2025 8 1); Expiry = (& $utc 2026 8 1); Renew = $false; State = 'Expired'; Daily = @() }
    @{ Key = 'DevTest'; Order = '10000000-0000-0000-0000-000000000005'; Plan = '20000000-0000-0000-0000-000000000005'; Name = 'sp-devtest-1yr'; Scope = 'Single'; Target = 'DevTest'; Term = 'P1Y'; Monthly = $true; Hourly = 2.0; Start = $now.AddDays(-9); Expiry = $now.AddDays(-9).AddYears(1); Renew = $false; State = 'Succeeded'; Daily = @(55, 60, 65) }
)
$planByKey = @{}
foreach ($plan in $plans) { $planByKey[$plan.Key] = $plan }

# The daily utilization the API returns for a plan between two dates.
$getDailyValues = {
    param([hashtable]$Plan, [datetime]$From, [datetime]$To)
    $values = [System.Collections.Generic.List[object]]::new()
    $index = 0
    for ($day = $From.Date; $day -le $To.Date; $day = $day.AddDays(1)) {
        if ($day -lt $Plan.Start.Date -or $Plan.Daily.Count -eq 0) { continue }
        $values.Add([pscustomobject]@{ Date = $day; Average = [double]$Plan.Daily[$index % $Plan.Daily.Count] })
        $index++
    }
    , $values.ToArray()
}

# One item from the savings plan list, as the tenant or billing account list returns it.
$newPlanItem = {
    param([hashtable]$Plan, [string]$IdPrefix)
    $window = & $getDailyValues $Plan $today.AddDays(-30) $today.AddDays(-1)
    $aggregates = @(foreach ($grain in 1, 7, 30) {
            $last = @($window | Select-Object -Last $grain)
            if ($last.Count -gt 0) { @{ grain = $grain; grainUnit = 'days'; value = [math]::Round((($last | Measure-Object Average -Average).Average), 2); valueUnit = 'percentage' } }
        })
    $properties = [ordered]@{
        displayName = $Plan.Name; provisioningState = $Plan.State; displayProvisioningState = $Plan.State
        billingScopeId = "/subscriptions/$($subscriptions[0].Id)"; billingAccountId = $accountId
        term = $Plan.Term; renew = $Plan.Renew
        appliedScopeType = $Plan.Scope; userFriendlyAppliedScopeType = $Plan.Scope
        commitment = @{ grain = 'Hourly'; currencyCode = 'USD'; amount = $Plan.Hourly }
        purchaseDateTime = $Plan.Start.AddMinutes(-2).ToString('o'); effectiveDateTime = $Plan.Start.ToString('o'); benefitStartTime = $Plan.Start.ToString('o')
        expiryDateTime = $Plan.Expiry.ToString('o')
        utilization = @{ trend = ''; aggregates = $aggregates }
    }
    if ($Plan.Monthly) { $properties.billingPlan = 'P1M' }
    if ($Plan.Scope -eq 'Single') {
        $target = $subscriptionByKey[$Plan.Target]
        $properties.appliedScopeProperties = @{ subscriptionId = "/subscriptions/$($target.Id)"; displayName = $target.Name }
    }
    elseif ($Plan.Scope -eq 'ManagementGroup') {
        $properties.appliedScopeProperties = @{ managementGroupId = '/providers/Microsoft.Management/managementGroups/mg-data-platform'; displayName = 'Data Platform'; tenantId = $tenantId }
    }
    @{
        id = "$IdPrefix/savingsPlanOrders/$($Plan.Order)/savingsPlans/$($Plan.Plan)"; name = "$($Plan.Order)/$($Plan.Plan)"
        type = 'Microsoft.BillingBenefits/savingsPlanOrders/savingsPlans'; sku = @{ name = 'Compute_Savings_Plan' }; properties = $properties
    }
}

# -- Purchase recommendations ---------------------------------------------
# Amounts cover a 30-day lookback (720 hours), as the API returns them.
# Annual savings = savings / 720 x 8,760.
$newRecommendation = {
    param([string]$Scope, [string]$Term, [double]$Hourly, [double]$CostWithout, [double]$Savings, [double]$Coverage, [double]$Utilization, [string]$SubscriptionId, [string]$Name)
    $benefitCost = $Hourly * 720
    $totalCost = $CostWithout - $Savings
    $properties = [ordered]@{
        firstConsumptionDate = $today.AddDays(-30).ToString('o'); lastConsumptionDate = $today.AddDays(-1).ToString('o')
        lookBackPeriod = 'Last30Days'; totalHours = 720; armSkuName = 'Compute_Savings_Plan'; term = $Term
        commitmentGranularity = 'Hourly'; currencyCode = 'USD'; costWithoutBenefit = $CostWithout; scope = $Scope
        recommendationDetails = @{
            averageUtilizationPercentage = $Utilization; coveragePercentage = $Coverage; commitmentAmount = $Hourly
            benefitCost = $benefitCost; overageCost = [math]::Round($totalCost - $benefitCost, 2); totalCost = $totalCost
            savingsAmount = $Savings; savingsPercentage = [math]::Round(100 * $Savings / $CostWithout, 3)
            wastageCost = [math]::Round($benefitCost * (100 - $Utilization) / 100, 2)
        }
    }
    if ($SubscriptionId) { $properties.subscriptionId = $SubscriptionId }
    @{ id = "/providers/Microsoft.CostManagement/benefitRecommendations/$Name"; name = $Name; type = 'Microsoft.CostManagement/benefitRecommendations'; kind = 'SavingsPlan'; properties = $properties }
}
$recommendationSets = @{
    'Prod|P1Y'   = @(& $newRecommendation 'Single' 'P1Y' 3.0 4200 720 70.6 99.0 $subscriptions[0].Id '30000000-0000-0000-0000-000000000001')
    'Prod|P3Y'   = @(
        & $newRecommendation 'Single' 'P3Y' 2.8 4200 1152 69.2 99.5 $subscriptions[0].Id '30000000-0000-0000-0000-000000000002'
        # A second, smaller option for the same subscription and term, as some real responses include.
        & $newRecommendation 'Single' 'P3Y' 1.1 1500 390 65.0 100 $subscriptions[0].Id '30000000-0000-0000-0000-000000000003'
    )
    'Data|P1Y'   = @(& $newRecommendation 'Single' 'P1Y' 1.5 2100 270 55.1 98.2 $subscriptions[1].Id '30000000-0000-0000-0000-000000000004')
    'Data|P3Y'   = @(& $newRecommendation 'Single' 'P3Y' 1.4 2100 432 52.7 98.9 $subscriptions[1].Id '30000000-0000-0000-0000-000000000005')
    'Shared|P1Y' = @(& $newRecommendation 'Shared' 'P1Y' 6.5 9800 1950 82.1 98.7 $null '30000000-0000-0000-0000-000000000006')
    'Shared|P3Y' = @(& $newRecommendation 'Shared' 'P3Y' 6.0 9800 3240 83.5 99.2 $null '30000000-0000-0000-0000-000000000007')
}

# -- FinOps hub cost rows (FOCUS), last full month ------------------------
$hubMonth = [datetime]::new($today.Year, $today.Month, 1, 0, 0, 0, [DateTimeKind]::Utc).AddMonths(-1)
$reservationId = '/providers/Microsoft.Capacity/reservationOrders/40000000-0000-0000-0000-000000000001/reservations/50000000-0000-0000-0000-000000000001'
# Subscription, charge category, commitment category, commitment status, commitment, pricing category, meter category, billed, effective, contracted
$hubRowSpecs = @(
    # Usage the savings plans covered. Savings = contracted minus effective cost.
    , @('Prod', 'Usage', 'Spend', 'Used', 'Shared', 'Committed', 'Virtual Machines', 0, 20000, 28000)
    , @('Data', 'Usage', 'Spend', 'Used', 'Shared', 'Committed', 'Virtual Machines', 0, 8500, 12000)
    , @('Prod', 'Usage', 'Spend', 'Used', 'Prod', 'Committed', 'Virtual Machines', 0, 6200, 8000)
    , @('Data', 'Usage', 'Spend', 'Used', 'DataMg', 'Committed', 'Virtual Machines', 0, 9500, 13000)
    , @('DevTest', 'Usage', 'Spend', 'Used', 'DevTest', 'Committed', 'Virtual Machines', 0, 170, 230)
    # Commitment the savings plans paid for but didn't use.
    , @('Prod', 'Usage', 'Spend', 'Unused', 'Shared', 'Committed', '', 0, 300, 300)
    , @('Prod', 'Usage', 'Spend', 'Unused', 'Prod', 'Committed', '', 0, 2440, 2440)
    , @('Data', 'Usage', 'Spend', 'Unused', 'DataMg', 'Committed', '', 0, 1300, 1300)
    , @('DevTest', 'Usage', 'Spend', 'Unused', 'DevTest', 'Committed', '', 0, 118, 118)
    # Reservations: covered compute counts toward coverage; SQL Database and unused hours don't.
    , @('Prod', 'Usage', 'Usage', 'Used', 'Reservation', 'Committed', 'Virtual Machines', 0, 12000, 18000)
    , @('Data', 'Usage', 'Usage', 'Used', 'Reservation', 'Committed', 'SQL Database', 0, 3000, 4200)
    , @('Prod', 'Usage', 'Usage', 'Unused', 'Reservation', 'Committed', '', 0, 250, 250)
    # On-demand compute, Spot, other services, and the monthly plan's purchase.
    , @('Prod', 'Usage', '', '', '', 'Standard', 'Virtual Machines', 30000, 30000, 30000)
    , @('Data', 'Usage', '', '', '', 'Standard', 'Virtual Machines', 22000, 22000, 22000)
    , @('Prod', 'Usage', '', '', '', 'Standard', 'Azure App Service', 6000, 6000, 6000)
    , @('DevTest', 'Usage', '', '', '', 'Standard', 'Functions', 1500, 1500, 1500)
    , @('DevTest', 'Usage', '', '', '', 'Dynamic', 'Virtual Machines', 2000, 2000, 2000)
    , @('Data', 'Usage', '', '', '', 'Standard', 'Storage', 8000, 8000, 8000)
    , @('Network', 'Usage', '', '', '', 'Standard', 'Virtual Network', 900, 900, 900)
    , @('Network', 'Usage', '', '', '', 'Standard', 'Bandwidth', 400, 400, 400)
    , @('Prod', 'Purchase', 'Spend', '', 'Shared', '', '', 28800, 0, 0)
)
$hubRows = @(for ($i = 0; $i -lt $hubRowSpecs.Count; $i++) {
        $spec = $hubRowSpecs[$i]
        $commitmentId = switch ($spec[4]) {
            '' { '' }
            'Reservation' { $reservationId }
            default { $plan = $planByKey[$spec[4]]; "/providers/Microsoft.BillingBenefits/savingsPlanOrders/$($plan.Order)/savingsPlans/$($plan.Plan)" }
        }
        $subscription = $subscriptionByKey[$spec[0]]
        [pscustomobject]@{
            ChargePeriodStart = $hubMonth.AddDays($i % 28); SubAccountId = "/subscriptions/$($subscription.Id)"; SubAccountName = $subscription.Name
            BilledCost = [double]$spec[7]; EffectiveCost = [double]$spec[8]; ContractedCost = [double]$spec[9]; BillingCurrency = 'USD'
            ChargeCategory = $spec[1]; CommitmentDiscountCategory = $spec[2]; CommitmentDiscountStatus = $spec[3]; CommitmentDiscountId = $commitmentId
            PricingCategory = $spec[5]; x_SkuMeterCategory = $spec[6]
        }
    })

# -- Cost Management amortized cost, last 30 days (Api scenario) ----------
# Pricing model, charge type, cost. Spot and unused reservation hours don't count.
$apiCostRows = @{
    Prod    = @(@('SavingsPlan', 'Usage', 30000), @('Reservation', 'Usage', 8000), @('OnDemand', 'Usage', 20000), @('Spot', 'Usage', 1000), @('SavingsPlan', 'UnusedSavingsPlan', 2500), @('Reservation', 'UnusedReservation', 400))
    Data    = @(@('SavingsPlan', 'Usage', 9000), @('OnDemand', 'Usage', 12000), @('SavingsPlan', 'UnusedSavingsPlan', 1300))
    DevTest = @(@('SavingsPlan', 'Usage', 150), @('OnDemand', 'Usage', 4500), @('SavingsPlan', 'UnusedSavingsPlan', 120))
    Network = @()
    Sandbox = @(, @('OnDemand', 'Usage', 300))
}

# -- Expected results, worked out by hand from the inputs above -----------
# Unused, 30 days = sum over days of (1 - utilization) x hourly commitment x 24:
#   shared   10 x (0.02 + 0 + 0.01) x 40 x 24     =   288.00
#   prod     10 x (0.30 + 0.28 + 0.26) x 12 x 24  = 2,419.20
#   data     10 x (0.15 + 0.12 + 0.09) x 15 x 24  = 1,296.00
#   devtest   3 x (0.45 + 0.40 + 0.35) x 2 x 24   =   172.80  (9 days old)
# 30-day utilization, weighted by commitment: (99 x 40 + 72 x 12 + 88 x 15 + 60 x 2) / 69 = 90.8%
# Hub month: covered 44,370; savings 8,000 + 3,500 + 1,800 + 3,500 + 60 = 16,860; unused 4,158;
#   net 12,702; savings rate 12,702 / (44,370 + 16,860) = 20.7%;
#   compute coverage (44,370 + 12,000) / (56,370 + 59,500) = 48.6%.
# API, last 30 days: covered 39,150; unused 3,920; coverage 47,150 / 83,950 = 56.2%.
# Recommendations, annual: prod 8,760 or 14,016 (plus a 4,745 alternative), data 3,285 or 5,256,
#   shared 23,725 or 39,420. Best per subscription: 14,016 + 5,256 = 19,272.
# Where to start, a month: plans under 95% left 2,419.20 + 1,296 + 172.80 = 3,888 unused;
#   the shared plan saves 39,420 / 12 = 3,285; per-subscription plans 19,272 / 12 = 1,606.
$hubExpected = @{
    PlanCount = 5; Active = 4; PlanAccess = 'Read'; Hourly = 69.0; Utilization = 90.8; Unused = 4176.0; Daily = 99
    PlanUnused = [ordered]@{ 'sp-shared-compute-3yr' = 288.0; 'sp-prod-1yr' = 2419.2; 'sp-data-platform-3yr' = 1296.0; 'sp-devtest-1yr' = 172.8 }
    Measured = $true; Covered = 44370.0; Gross = 16860.0; CostUnused = 4158.0; Net = 12702.0; Rate = 20.7; Coverage = 48.6
    PlanSavings = [ordered]@{ 'sp-shared-compute-3yr' = 11500.0; 'sp-prod-1yr' = 1800.0; 'sp-data-platform-3yr' = 3500.0; 'sp-devtest-1yr' = 60.0 }
    Recommendations = 7; BestRows = 3; BestAnnual = 39420.0; PerSubscription = 19272.0; Findings = 7; Red = 3; Gaps = 1; Status = 'Limited data'
    Start = @(@('Fix underused savings plans', 3888.0), @('Buy a savings plan', 3285.0))
}
$apiExpected = $hubExpected.Clone()
$apiExpected.Measured = $false; $apiExpected.Covered = 39150.0; $apiExpected.Gross = $null; $apiExpected.CostUnused = 3920.0
$apiExpected.Net = $null; $apiExpected.Rate = $null; $apiExpected.PlanSavings = $null; $apiExpected.Coverage = 56.2
$apiExpected.Findings = 5; $apiExpected.Gaps = 0; $apiExpected.Status = 'Result returned'
$noAccessExpected = $hubExpected.Clone()
$noAccessExpected.PlanCount = 0; $noAccessExpected.Active = 0; $noAccessExpected.PlanAccess = 'Denied'; $noAccessExpected.Hourly = $null
$noAccessExpected.Utilization = $null; $noAccessExpected.Unused = $null; $noAccessExpected.Daily = 0; $noAccessExpected.PlanUnused = $null
$noAccessExpected.PlanSavings = $null; $noAccessExpected.Recommendations = 5; $noAccessExpected.BestRows = 2; $noAccessExpected.BestAnnual = 14016.0
$noAccessExpected.Findings = 4; $noAccessExpected.Red = 0; $noAccessExpected.Gaps = 3
$noAccessExpected.Start = @(@('Fix underused savings plans', 4158.0), @('Buy savings plans', 1606.0))
$expected = @{ Hub = $hubExpected; HubKusto = $hubExpected; BillingReaderOnly = $hubExpected; Api = $apiExpected; NoPlanAccess = $noAccessExpected }
$descriptions = @{
    Hub               = 'Savings plan reader, billing reader, and a FinOps hub'
    HubKusto          = 'The Hub scenario, with the hub query run on a local Kusto emulator'
    Api               = 'Savings plan reader and billing reader, no hub'
    NoPlanAccess      = 'A FinOps hub, but no Savings plan reader or billing reader'
    BillingReaderOnly = 'A FinOps hub and an EA billing reader, no Savings plan reader'
}

# -- Fake Azure -----------------------------------------------------------
# Answers each request the scan sends from the synthetic data and records it.
# A request in an unexpected shape gets an error, so a wrong filter shows up.
$respond = {
    param([string]$Path, [string]$Method, [string]$Payload)
    $fixture = $script:Fixture
    $fixture.Requests.Add("$Method $Path")
    $request = [uri]::UnescapeDataString($Path)
    $ok = { param($Body) [pscustomobject]@{ StatusCode = 200; Content = (ConvertTo-Json -InputObject $Body -Depth 20 -Compress); Headers = @{} } }
    $fail = { param([int]$Code) [pscustomobject]@{ StatusCode = $Code; Content = '{"error":{"code":"Synthetic","message":"The synthetic caller has no access, or the request had an unexpected shape."}}'; Headers = @{} } }
    $subscriptionKey = { param([string]$Id) @($subscriptionByKey.GetEnumerator() | Where-Object { $_.Value.Id -eq $Id })[0].Key }
    switch -Regex ($request) {
        '^/providers/Microsoft\.Billing/billingAccounts\?' {
            if (-not $fixture.BillingReader) { return & $fail 403 }
            return & $ok @{ value = @(@{ id = $accountId; name = $accountName; properties = @{ agreementType = 'EnterpriseAgreement'; displayName = 'Contoso Enterprise (synthetic)' } }) }
        }
        '^/subscriptions/[^/]+/providers/Microsoft\.Billing/billingProperty/default\?' {
            if (-not $fixture.BillingReader) { return & $fail 403 }
            return & $ok @{ properties = @{ billingAccountId = $accountId } }
        }
        '^/providers/Microsoft\.BillingBenefits/savingsPlans\?' {
            if (-not $fixture.PlanReader) { return & $fail 403 }
            return & $ok @{ value = @(foreach ($plan in $plans) { & $newPlanItem $plan '/providers/microsoft.billingbenefits' }) }
        }
        '^/providers/Microsoft\.Billing/billingAccounts/[^/]+/savingsPlans\?' {
            if (-not $fixture.BillingReader) { return & $fail 403 }
            return & $ok @{ value = @(foreach ($plan in $plans) { & $newPlanItem $plan $accountId }) }
        }
        '/savingsPlanOrders/[^/]+/savingsPlans/([^/]+)/providers/Microsoft\.CostManagement/benefitUtilizationSummaries\?' {
            $planId = $Matches[1]
            $plan = @($plans | Where-Object { $_.Plan -eq $planId })[0]
            if (-not $plan -or -not ($fixture.PlanReader -or $fixture.BillingReader)) { return & $fail 403 }
            if ($request -notmatch 'grainParameter=Daily' -or $request -notmatch 'properties/usageDate ge (\d{4}-\d{2}-\d{2}) and properties/usageDate le (\d{4}-\d{2}-\d{2})') { return & $fail 400 }
            $from = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd', $invariant)
            $to = [datetime]::ParseExact($Matches[2], 'yyyy-MM-dd', $invariant)
            $benefitId = "/providers/Microsoft.BillingBenefits/savingsPlanOrders/$($plan.Order)/savingsPlans/$($plan.Plan)"
            $items = @(foreach ($day in (& $getDailyValues $plan $from $to)) {
                    $name = "$($plan.Order)_$($plan.Plan)_$($day.Date.ToString('yyyyMMdd'))"
                    @{
                        id = "$benefitId/providers/Microsoft.CostManagement/benefitUtilizationSummaries/$name"; name = $name; kind = 'SavingsPlan'; type = 'Microsoft.CostManagement/benefitUtilizationSummaries'
                        properties = @{
                            armSkuName = 'Compute_Savings_Plan'; benefitType = 'SavingsPlan'; benefitId = $benefitId; benefitOrderId = "/providers/Microsoft.BillingBenefits/savingsPlanOrders/$($plan.Order)"
                            usageDate = $day.Date.ToString('yyyy-MM-ddTHH:mm:ssZ', $invariant); avgUtilizationPercentage = $day.Average
                            minUtilizationPercentage = [math]::Max(0, $day.Average - 18); maxUtilizationPercentage = [math]::Min(100, $day.Average + 6)
                        }
                    }
                })
            # Newest first, so the report has to put the days in order itself.
            return & $ok @{ value = @($items | Sort-Object { $_.properties.usageDate } -Descending) }
        }
        '^/subscriptions/([^/]+)/providers/Microsoft\.CostManagement/benefitRecommendations\?' {
            $key = & $subscriptionKey $Matches[1]
            if ($request -notmatch "properties/lookBackPeriod eq 'Last30Days'" -or $request -notmatch "properties/scope eq 'Single'" -or $request -notmatch "properties/term eq '(P1Y|P3Y)'") { return & $fail 400 }
            $items = $recommendationSets["$key|$($Matches[1])"]
            if (-not $items) { return [pscustomobject]@{ StatusCode = 204; Content = ''; Headers = @{} } }
            return & $ok @{ value = @($items) }
        }
        '^/providers/Microsoft\.Billing/billingAccounts/[^/]+/providers/Microsoft\.CostManagement/benefitRecommendations\?' {
            if (-not $fixture.BillingReader) { return & $fail 403 }
            if ($request -notmatch "properties/lookBackPeriod eq 'Last30Days'" -or $request -notmatch "properties/scope eq 'Shared'" -or $request -notmatch "properties/term eq '(P1Y|P3Y)'") { return & $fail 400 }
            return & $ok @{ value = @($recommendationSets["Shared|$($Matches[1])"]) }
        }
        '^/subscriptions/([^/]+)/providers/Microsoft\.CostManagement/query\?' {
            $key = & $subscriptionKey $Matches[1]
            $body = $Payload | ConvertFrom-Json
            if ($body.type -ne 'AmortizedCost' -or $Payload -notmatch 'UnusedSavingsPlan') { return & $fail 400 }
            $rows = @(foreach ($row in $apiCostRows[$key]) { , @([double]$row[2], [string]$row[0], [string]$row[1], 'USD') })
            $columns = @(@{ name = 'Cost'; type = 'Number' }, @{ name = 'PricingModel'; type = 'String' }, @{ name = 'ChargeType'; type = 'String' }, @{ name = 'Currency'; type = 'String' })
            return & $ok @{ properties = @{ columns = $columns; rows = $rows; nextLink = $null } }
        }
    }
    $fixture.Unexpected.Add("$Method $Path")
    return & $fail 404
}

# Resource Graph: each subscription's resource count, and how many of them a savings plan can cover.
$graph = {
    param([string]$Query, [string[]]$Subscription)
    $script:Fixture.Requests.Add("Resource Graph: $(($Query -replace '\s+', ' ').Trim())")
    if ($Query -notmatch 'compute = countif\(') {
        $script:Fixture.Unexpected.Add("Resource Graph: $Query")
        return @{ Data = @() }
    }
    @{ Data = @($Subscription | Where-Object { $_ -in $inventorySubscriptionIds } | ForEach-Object { [pscustomobject]@{ subscriptionId = $_; resources = 5; compute = $(if ($_ -in $computeSubscriptionIds) { 3 } else { 0 }) } }) }
}

# The hub rows as a KQL datatable, sent ahead of each hub query.
$kustoColumns = [ordered]@{
    ChargePeriodStart = 'datetime'; SubAccountId = 'string'; SubAccountName = 'string'; BilledCost = 'real'; EffectiveCost = 'real'; ContractedCost = 'real'
    BillingCurrency = 'string'; ChargeCategory = 'string'; CommitmentDiscountCategory = 'string'; CommitmentDiscountStatus = 'string'
    CommitmentDiscountId = 'string'; PricingCategory = 'string'; x_SkuMeterCategory = 'string'
}
$kqlValue = {
    param($Value, [string]$Type)
    switch ($Type) {
        'datetime' { 'datetime({0})' -f ([datetime]$Value).ToString('yyyy-MM-dd HH:mm:ss', $invariant) }
        'real' { ([double]$Value).ToString('0.0###########', $invariant) }
        default { "'{0}'" -f ([string]$Value).Replace('\', '\\').Replace("'", "\'") }
    }
}
$columnList = @($kustoColumns.GetEnumerator() | ForEach-Object { "$($_.Key):$($_.Value)" }) -join ', '
$valueList = @(foreach ($row in $hubRows) { @($kustoColumns.GetEnumerator() | ForEach-Object { & $kqlValue $row.($_.Key) $_.Value }) -join ', ' }) -join ",`n"
$costsLet = "let Costs = datatable($columnList)[`n$valueList`n];"

# -- Load the runtime and the report writer -------------------------------
$moduleFile = Get-ChildItem -LiteralPath $RuntimeRoot -Filter '*.psm1' -File | Select-Object -First 1
if (-not $moduleFile) { throw "No module (.psm1) was found in '$RuntimeRoot'." }
$launcherName = "Invoke-$($moduleFile.BaseName)"
$module = Import-Module $moduleFile.FullName -Force -PassThru -DisableNameChecking
# The report writer lives inside the launcher, so its functions are loaded from the launcher's syntax tree.
$runnerAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $RuntimeRoot "$launcherName.ps1"), [ref]$null, [ref]$null)
$launcher = $runnerAst.Find({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $args[0].Name -eq $launcherName }, $false)
foreach ($definition in $launcher.Body.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    $parent = $definition.Parent
    while ($parent -and $parent -isnot [System.Management.Automation.Language.FunctionDefinitionAst]) { $parent = $parent.Parent }
    if ($parent -eq $launcher) { . ([scriptblock]::Create($definition.Extent.Text)) }
}
$permissionAssignment = $launcher.Body.Find({ $args[0] -is [System.Management.Automation.Language.AssignmentStatementAst] -and $args[0].Left.Extent.Text -eq '$permissionInfo' }, $true)
. ([scriptblock]::Create($permissionAssignment.Extent.Text))
Set-Variable -Name Accessible -Value $false
. (Join-Path (Split-Path $RuntimeRoot -Parent) 'Get-VersionNumber.ps1')

# Route the module's Azure calls to the fakes. Removing the module at the end undoes this.
& $module {
    param($Respond, $Graph)
    $script:SyntheticRespond = $Respond
    $script:SyntheticGraph = $Graph
    function script:Invoke-AzRestMethodWithRetry {
        param([string]$Path, [string]$Method = 'GET', [string]$Payload, [int]$MaxRetries, [int]$TimeoutSeconds, [int]$MaxRetryWaitSeconds, $FirstResponse, $FirstResponseUtc)
        & $script:SyntheticRespond $Path $Method $Payload
    }
    function script:Invoke-AzRestMethodParallel {
        param([object[]]$Requests, [int]$ThrottleLimit, [int]$TimeoutSeconds, [int]$MaxRetryWaitSeconds)
        foreach ($request in $Requests) {
            $method = if ($request.Method) { [string]$request.Method } else { 'GET' }
            $request.Response = & $script:SyntheticRespond ([string]$request.Path) $method ([string]$request.Payload)
        }
    }
    function script:Search-AzGraphSafe {
        param([string]$Query, [string[]]$Subscription, [int]$First, [string]$SkipToken, [int]$TimeoutSeconds, [int]$MaxRetries, [switch]$All, [int]$MaxPages)
        & $script:SyntheticGraph $Query $Subscription
    }
    # No management group: the Api scenario reads cost one subscription at a time.
    function script:Resolve-CostMgId { param($TenantId, $Subscriptions) $null }
} $respond $graph
$kustoProvider = $null
if ($KustoUri) {
    $kustoProvider = @{ Found = $true; Mode = 'KustoLocal'; ClusterUri = $KustoUri.TrimEnd('/'); Database = $KustoDatabase; UseAuth = $false }
    & $module {
        param([string]$CostsLet)
        $script:SyntheticCostsLet = $CostsLet
        $script:SyntheticKustoQuery = ${function:Invoke-FOHubKustoQuery}
        function script:Invoke-FOHubKustoQuery {
            param([Parameter(Mandatory)][string]$ClusterUri, [Parameter(Mandatory)][string]$Query, [string]$Database = 'Hub', [string]$AccessToken, [int]$TimeoutSec = 120)
            $PSBoundParameters['Query'] = "$script:SyntheticCostsLet`n$Query"
            & $script:SyntheticKustoQuery @PSBoundParameters
        }
    } $costsLet
}

# -- Run each scenario and check the results ------------------------------
$checks = [System.Collections.Generic.List[object]]::new()
$isNumber = { param($Value) $Value -is [double] -or $Value -is [int] -or $Value -is [long] -or $Value -is [decimal] }
$show = { param($Value) if ($null -eq $Value -or [string]$Value -eq '') { '(none)' } elseif (& $isNumber $Value) { ([double]$Value).ToString('#,0.##', $invariant) } else { [string]$Value } }
$addCheck = {
    param([string]$ScenarioName, [string]$Check, $Expected, $Actual)
    $pass = if ($null -eq $Expected) { $null -eq $Actual -or [string]$Actual -eq '' }
    elseif (& $isNumber $Expected) { $null -ne $Actual -and [string]$Actual -ne '' -and [math]::Abs([double]$Actual - [double]$Expected) -lt 0.006 }
    else { [string]$Actual -ceq [string]$Expected }
    $checks.Add([pscustomobject]@{ Scenario = $ScenarioName; Check = $Check; Expected = (& $show $Expected); Actual = (& $show $Actual); Result = $(if ($pass) { 'pass' } else { 'FAIL' }) })
}
$formatStart = { param($Title, $Amount) if ($null -ne $Amount) { '{0} (USD {1})' -f $Title, ([double]$Amount).ToString('#,0.##', $invariant) } else { [string]$Title } }
$planValue = { param($Review, [string]$Name, [string]$Property) @($Review.Plans | Where-Object { $_.Name -eq $Name })[0].$Property }

$reports = [ordered]@{}
foreach ($name in $scenarioNames) {
    $script:Fixture = @{
        PlanReader    = $name -in @('Hub', 'HubKusto', 'Api')
        BillingReader = $name -in @('Hub', 'HubKusto', 'Api', 'BillingReaderOnly')
        Requests      = [System.Collections.Generic.List[string]]::new()
        Unexpected    = [System.Collections.Generic.List[string]]::new()
    }
    $hubParameters = @{}
    if ($name -eq 'HubKusto') { $hubParameters.HubProvider = $kustoProvider }
    elseif ($name -ne 'Api') { $hubParameters.HubData = $hubRows }

    Write-Host ''
    Write-Host "=== $name - $($descriptions[$name])" -ForegroundColor Cyan
    $results = @{}
    $review = $null
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $review = & $module { param($Subscriptions, $TenantId, $HubParameters) Get-SavingsPlanReview -Subscriptions $Subscriptions -TenantId $TenantId @HubParameters } $subscriptions $tenantId $hubParameters
        $results['Get-SavingsPlanReview'] = $review
    }
    catch {
        $results['Get-SavingsPlanReview'] = @()
        $results['_error_Get-SavingsPlanReview'] = $_.Exception.Message
        Write-Host "  The scan failed: $($_.Exception.Message)" -ForegroundColor Red
    }
    $clock.Stop()
    $results['_duration_Get-SavingsPlanReview'] = $clock.Elapsed.TotalSeconds
    $results['_duration_total'] = $clock.Elapsed.TotalSeconds

    $modules = @(@{ Name = 'Savings Plans'; Fn = 'Get-SavingsPlanReview'; Selected = $true; Category = 'Commitments'; Source = $(if ($name -eq 'Api') { 'live API' } else { 'hub + live API' }) })
    $source = switch ($name) { 'Api' { 'Cost Management API' } 'HubKusto' { "FinOps hub on a local Kusto emulator ($KustoUri)" } default { 'FinOps hub storage' } }
    $exportRoot = Join-Path $OutputPath $name
    $null = New-Item -ItemType Directory -Path $exportRoot -Force
    $null = Show-ResultsSummary -Results $results -Modules $modules -ExportPath $exportRoot -Subscriptions $subscriptions -DataSourceLabel "Synthetic data, no Azure queries: $source" -Compact
    $runFolder = Get-ChildItem -LiteralPath $exportRoot -Directory | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
    $reports[$name] = Join-Path $runFolder.FullName 'FinOpsReport.html'

    $e = $expected[$name]
    & $addCheck $name 'Scan ran' 'yes' $(if ($review) { 'yes' } else { $results['_error_Get-SavingsPlanReview'] })
    if ($review) {
        & $addCheck $name 'Plans listed, active' "$($e.PlanCount), $($e.Active)" "$($review.PlanCount), $($review.ActivePlanCount)"
        & $addCheck $name 'Plan access' $e.PlanAccess $review.PlanAccess
        & $addCheck $name 'Hourly commitment' $e.Hourly $review.HourlyCommitmentTotal
        & $addCheck $name '30-day utilization (%)' $e.Utilization $review.Utilization30Day
        & $addCheck $name 'Unused, last 30 days' $e.Unused $review.UnusedCost30Day
        if ($e.PlanUnused) { foreach ($entry in $e.PlanUnused.GetEnumerator()) { & $addCheck $name "  unused: $($entry.Key)" $entry.Value (& $planValue $review $entry.Key 'UnusedCost30Day') } }
        & $addCheck $name 'Daily utilization rows' $e.Daily @($review.DailyUtilization).Count
        & $addCheck $name 'Savings measured' $e.Measured ([bool]$review.Savings.Measured)
        & $addCheck $name 'Covered cost' $e.Covered $review.Savings.CoveredCost
        & $addCheck $name 'Gross savings' $e.Gross $review.Savings.GrossSavings
        & $addCheck $name 'Unused, cost data' $e.CostUnused $review.Savings.UnusedCost
        & $addCheck $name 'Net savings' $e.Net $review.Savings.NetSavings
        & $addCheck $name 'Savings rate (%)' $e.Rate $review.Savings.SavingsRate
        if ($e.PlanSavings) { foreach ($entry in $e.PlanSavings.GetEnumerator()) { & $addCheck $name "  savings: $($entry.Key)" $entry.Value (& $planValue $review $entry.Key 'MeasuredSavings') } }
        & $addCheck $name 'Compute coverage (%)' $e.Coverage $review.Coverage.Pct
        & $addCheck $name 'Recommendations' $e.Recommendations @($review.Recommendations).Count
        & $addCheck $name 'Best option per scope' $e.BestRows @($review.Recommendations | Where-Object { $_.Best }).Count
        & $addCheck $name 'Best option, annual' $e.BestAnnual $review.BestRecommendation.AnnualSavings
        & $addCheck $name 'Best per subscription, annual' $e.PerSubscription $review.PerSubscriptionAnnualSavings
        & $addCheck $name 'Findings (red)' "$($e.Findings) ($($e.Red))" "$(@($review.Findings).Count) ($(@($review.Findings | Where-Object { $_.Severity -eq 'Red' }).Count))"
        & $addCheck $name 'Access gaps' $e.Gaps @($review.AccessGaps).Count
        $start = @(Get-FinOpsWhereToStart -Results $results -Modules $modules)
        & $addCheck $name 'Where to start' (@($e.Start | ForEach-Object { & $formatStart $_[0] $_[1] }) -join '; ') (@($start | ForEach-Object { & $formatStart $_.Title $_.MonthlyAmount }) -join '; ')
    }
    $csv = @(Import-Csv -LiteralPath (Join-Path $runFolder.FullName 'Get-SavingsPlanReview.csv'))
    $counts = @{}
    foreach ($group in ($csv | Group-Object RecordType)) { $counts[$group.Name] = $group.Count }
    & $addCheck $name 'CSV plans, recommendations, days' "$($e.PlanCount), $($e.Recommendations), $($e.Daily)" "$([int]$counts['Plans']), $([int]$counts['Recommendations']), $([int]$counts['DailyUtilization'])"
    $statusLine = @(Get-Content -LiteralPath (Join-Path $runFolder.FullName 'ScanSummary.txt') | Where-Object { $_ -clike 'Savings Plans*:*' })[0]
    & $addCheck $name 'Status in ScanSummary.txt' $e.Status $(if ($statusLine -match '^Savings Plans[^:]*:\s*([^:]+)') { $Matches[1].Trim() })
    $html = Get-Content -LiteralPath $reports[$name] -Raw
    & $addCheck $name 'Report opens with Where to start' 'yes' $(if ($html -match 'id="where-to-start"' -and $html -match 'class="start-list"') { 'yes' } else { 'no' })
    & $addCheck $name 'Unexpected Azure requests' 0 $script:Fixture.Unexpected.Count
    foreach ($unexpected in $script:Fixture.Unexpected) { Write-Host "  Unexpected request: $unexpected" -ForegroundColor Yellow }
    Write-Host "  Synthetic requests answered: $($script:Fixture.Requests.Count)" -ForegroundColor DarkGray
}

Remove-Module $module -Force

Write-Host ''
Write-Host 'Checks against the hand-worked values' -ForegroundColor Cyan
$checks | Format-Table Scenario, Check, Expected, Actual, Result -AutoSize | Out-String -Width 240 | Write-Host
$failed = @($checks | Where-Object { $_.Result -eq 'FAIL' })
Write-Host ('{0} of {1} checks passed.' -f ($checks.Count - $failed.Count), $checks.Count) -ForegroundColor $(if ($failed.Count -gt 0) { 'Red' } else { 'Green' })
Write-Host 'Reports:' -ForegroundColor Cyan
foreach ($entry in $reports.GetEnumerator()) { Write-Host ('  {0,-18} {1}' -f $entry.Key, $entry.Value) }
if ($Open -and $reports.Count -gt 0) { Invoke-Item -LiteralPath @($reports.Values)[0] }
if ($failed.Count -gt 0) { exit 1 }
