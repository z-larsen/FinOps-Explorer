# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingWriteHost', '', Justification = 'Interactive console tool; the formatted console output is the user interface.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseSingularNouns', '', Justification = 'Private helper named for the collection it processes.')]
param()

###########################################################################
# GET-LEGACYRESOURCES.PS1
# FINOPS EXPLORER - Retired and retiring resources, and what moving them costs
###########################################################################
# Purpose: Find resources on retired or retiring Azure SKUs. For each one,
#          say what the retirement means, what Microsoft recommends instead
#          (with the Microsoft Learn page as evidence), and what the move
#          changes at list price:
#   - VMs and scale sets in a size series with an announced retirement
#   - VMs on unmanaged (VHD) disks, retired March 31, 2026
#   - Standard HDD OS disks, retiring September 8, 2028, and Standard HDD
#     data disks of 128 GiB or more, which aren't retiring
#   - Basic public IPs and Basic load balancers, retired September 30, 2025
#   - Application Gateway v1, retired April 28, 2026
#
# Dates, replacement series, and reservation changes come from the Microsoft
# Learn pages linked in the catalog below and in each row. Add a series to
# $script:LegacyVmSeries when Microsoft announces another retirement.
#
# Cost impact uses USD retail list prices from Get-FinOpsRetailPrice, at 730
# hours a month. They leave out negotiated discounts, reservations, and
# savings plans. A price that can't be read leaves that row's cost impact
# unavailable, never zero.
#
# Requests: 3 Resource Graph queries, then a few cached list price requests
# for each region with flagged resources.
###########################################################################

$script:LegacyHoursPerMonth = 730

# VM size series with an announced retirement, from "VM size series retirements,
# capacity growth restrictions, and modernization guidance" on Microsoft Learn.
# ReservationsEnded: after this date, reservations for the series can't be bought
# or renewed. Target: the size family the cost impact compares with (see
# Get-LegacyVmTargetSize); empty when sizes don't map one to one. PublicCloudOnly:
# the retirement doesn't apply to Azure Government, Azure operated by 21Vianet, or
# sovereign cloud regions.
$script:LegacyVmSeries = & {
    $guide = 'https://learn.microsoft.com/azure/virtual-machines/sizes/lifecycle/retirement/retired-sizes-modernization-guide'
    $notice = 'https://learn.microsoft.com/azure/virtual-machines/sizes/lifecycle/retirement'
    $new = {
        param([string]$Name, [string]$Pattern, [string]$Retires, [string]$Url, [string]$Replacement, [string]$Target, [string]$ReservationsEnded, [bool]$PublicCloudOnly)
        [pscustomobject]@{
            Name = $Name; Pattern = $Pattern; Retires = $Retires; Url = $Url; Replacement = $Replacement
            Target = $(if ($Target) { $Target }); ReservationsEnded = $(if ($ReservationsEnded) { $ReservationsEnded }); PublicCloudOnly = $PublicCloudOnly
        }
    }
    $dTargets = 'Dsv5 or Dasv5, or the v6 and v7 D and E series'
    $fTargets = 'Dlsv5, Dlsv6, or Falsv6'
    $lTargets = 'Lsv3, Lasv3, Lsv4, or Lasv4'
    $hpcTargets = 'HBv3, HBv4, HBv5, or HX'
    $noticeTargets = 'the sizes in the retirement notice'
    @(
        & $new 'Av1-series' 'Basic_A[0-4]|Standard_A[0-7]' '2024-08-31' "$notice/av1-series-retirement" 'a current series, such as Bsv2 or Dsv5'
        & $new 'Av2 and Amv2-series' 'Standard_A[1248]_v2|Standard_A[248]m_v2' '2028-11-15' $guide 'Bsv2, Dsv5, or Esv5' '' '2026-07-01'
        & $new 'Bv1-series' 'Standard_B\d+(ls|s|ms)' '2028-11-15' $guide 'Bsv2, Basv2, Dlsv5, or Dlsv6' 'Bsv2' '2026-07-01'
        & $new 'D-series' 'Standard_D\d+' '2028-05-01' $guide $dTargets 'DsEsv5' '2026-07-01'
        & $new 'Ds-series' 'Standard_DS\d+' '2028-05-01' $guide $dTargets 'DsEsv5' '2026-07-01'
        & $new 'Dv2-series' 'Standard_D\d+_v2(_Promo)?' '2028-05-01' $guide $dTargets 'DsEsv5' '2026-07-01'
        & $new 'Dsv2-series' 'Standard_DS\d+(-\d+)?_v2(_Promo)?' '2028-05-01' $guide $dTargets 'DsEsv5' '2026-07-01'
        & $new 'Dv3-series' 'Standard_D\d+_v3' '2029-11-15' $guide 'Dv5, or the v6 and v7 D series' 'SameV5' '2026-07-01' $true
        & $new 'Dsv3-series' 'Standard_D\d+s_v3' '2029-11-15' $guide 'Dsv5, or the v6 and v7 D series' 'SameV5' '2026-07-01' $true
        & $new 'Ev3-series' 'Standard_E\d+i?_v3' '2029-11-15' $guide 'Ev5, or the v6 and v7 E series' 'SameV5' '2026-07-01' $true
        & $new 'Esv3-series' 'Standard_E\d+(-\d+)?i?s_v3' '2029-11-15' $guide 'Esv5, or the v6 and v7 E series' 'SameV5' '2026-07-01' $true
        & $new 'F-series' 'Standard_F\d+' '2028-11-15' $guide $fTargets 'Dlsv5' '2026-07-01'
        & $new 'Fs-series' 'Standard_F\d+s' '2028-11-15' $guide $fTargets 'Dlsv5' '2026-07-01'
        & $new 'Fsv2-series' 'Standard_F\d+s_v2' '2028-11-15' $guide $fTargets 'Dlsv5' '2026-07-01'
        & $new 'G-series' 'Standard_G\d+' '2028-11-15' $guide $lTargets '' '2026-07-01'
        & $new 'Gs-series' 'Standard_GS\d+(-\d+)?' '2028-11-15' $guide $lTargets '' '2026-07-01'
        & $new 'Ls-series' 'Standard_L\d+s' '2028-05-01' $guide $lTargets 'Lsv3' '2026-07-01'
        & $new 'Lsv2-series' 'Standard_L\d+s_v2' '2028-11-15' $guide $lTargets 'Lsv3' '2026-07-01'
        & $new 'HBv2-series' 'Standard_HB120(-\d+)?rs_v2' '2027-05-31' "$notice/hbv2-series-retirement" $hpcTargets '' '2026-04-02'
        & $new 'HC-series' 'Standard_HC44(-\d+)?rs' '2027-05-31' "$notice/hc-series-retirement" $hpcTargets '' '2026-04-02'
        & $new 'NP-series' 'Standard_NP\d+s' '2027-05-31' "$notice/np-series-retirement" 'NDv2, NCads H100 v5, or NCasT4 v3, after the workload moves from FPGA to GPU frameworks' '' '2026-04-02'
        & $new 'M192 v2 sizes' 'Standard_M192idms_v2|Standard_M192ids_v2|Standard_M192ims_v2|Standard_M192is_v2' '2027-03-31' "$notice/msv2-mdsv2-retirement" $noticeTargets
        & $new 'NVv3-series' 'Standard_NV\d+s_v3' '2026-09-30' "$notice/nvv3-series-retirement" $noticeTargets
        & $new 'NVv4-series' 'Standard_NV\d+as_v4' '2026-09-30' "$notice/nvv4-retirement" $noticeTargets
        & $new 'NCv3-series' 'Standard_NC\d+r?s_v3' '2025-09-30' "$notice/ncv3-retirement" $noticeTargets
        & $new 'DCsv2-series' 'Standard_DC\d+s?_v2' '2026-06-30' "$notice/dcsv2-series-retirement" $noticeTargets
        & $new 'DCas_cc_v5 and DCads_cc_v5-series' 'Standard_DC\d+ad?s_cc_v5' '2026-09-01' "$notice/dcccv5-series-retirement" $noticeTargets
        & $new 'ECas_cc_v5 and ECads_cc_v5-series' 'Standard_EC\d+ad?s_cc_v5' '2026-09-01' "$notice/ecccv5-series-retirement" $noticeTargets
        & $new 'DCsv3 and DCdsv3-series' 'Standard_DC\d+d?s_v3' '2029-10-31' 'https://learn.microsoft.com/azure/virtual-machines/sizes/retirement/dcsv3-series-retirement' $noticeTargets
    )
}

# vCPUs and GiB of memory for the retiring sizes the cost impact maps, and for the
# sizes it compares them with, from the size pages on Microsoft Learn.
$script:LegacyVmSpecs = & {
    $specs = @{}
    foreach ($entry in @(
            'Standard_D1:1:3.5', 'Standard_D2:2:7', 'Standard_D3:4:14', 'Standard_D4:8:28', 'Standard_D11:2:14', 'Standard_D12:4:28', 'Standard_D13:8:56', 'Standard_D14:16:112',
            'Standard_DS1:1:3.5', 'Standard_DS2:2:7', 'Standard_DS3:4:14', 'Standard_DS4:8:28', 'Standard_DS11:2:14', 'Standard_DS12:4:28', 'Standard_DS13:8:56', 'Standard_DS14:16:112',
            'Standard_D1_v2:1:3.5', 'Standard_D2_v2:2:7', 'Standard_D3_v2:4:14', 'Standard_D4_v2:8:28', 'Standard_D5_v2:16:56',
            'Standard_D11_v2:2:14', 'Standard_D12_v2:4:28', 'Standard_D13_v2:8:56', 'Standard_D14_v2:16:112', 'Standard_D15_v2:20:140',
            'Standard_DS1_v2:1:3.5', 'Standard_DS2_v2:2:7', 'Standard_DS3_v2:4:14', 'Standard_DS4_v2:8:28', 'Standard_DS5_v2:16:56',
            'Standard_DS11_v2:2:14', 'Standard_DS12_v2:4:28', 'Standard_DS13_v2:8:56', 'Standard_DS14_v2:16:112', 'Standard_DS15_v2:20:140',
            'Standard_F1:1:2', 'Standard_F2:2:4', 'Standard_F4:4:8', 'Standard_F8:8:16', 'Standard_F16:16:32',
            'Standard_F1s:1:2', 'Standard_F2s:2:4', 'Standard_F4s:4:8', 'Standard_F8s:8:16', 'Standard_F16s:16:32',
            'Standard_F2s_v2:2:4', 'Standard_F4s_v2:4:8', 'Standard_F8s_v2:8:16', 'Standard_F16s_v2:16:32', 'Standard_F32s_v2:32:64', 'Standard_F48s_v2:48:96', 'Standard_F64s_v2:64:128', 'Standard_F72s_v2:72:144',
            'Standard_B1ls:1:0.5', 'Standard_B1s:1:1', 'Standard_B1ms:1:2', 'Standard_B2s:2:4', 'Standard_B2ms:2:8', 'Standard_B4ms:4:16', 'Standard_B8ms:8:32', 'Standard_B12ms:12:48', 'Standard_B16ms:16:64', 'Standard_B20ms:20:80',
            'Standard_L4s:4:32', 'Standard_L8s:8:64', 'Standard_L16s:16:128', 'Standard_L32s:32:256',
            'Standard_L8s_v2:8:64', 'Standard_L16s_v2:16:128', 'Standard_L32s_v2:32:256', 'Standard_L48s_v2:48:384', 'Standard_L64s_v2:64:512', 'Standard_L80s_v2:80:640'
        )) {
        $name, $vCpu, $memory = $entry -split ':'
        $specs[$name.ToLowerInvariant()] = [pscustomobject]@{ VCpu = [double]$vCpu; MemoryGiB = [double]$memory }
    }
    $specs
}

# The sizes a retiring size can be compared with, smallest first.
$script:LegacyVmTargets = & {
    $parse = {
        param([string[]]$Entries)
        foreach ($entry in $Entries) {
            $name, $vCpu, $memory = $entry -split ':'
            [pscustomobject]@{ Name = $name; VCpu = [double]$vCpu; MemoryGiB = [double]$memory }
        }
    }
    @{
        Dsv5  = @(& $parse 'Standard_D2s_v5:2:8', 'Standard_D4s_v5:4:16', 'Standard_D8s_v5:8:32', 'Standard_D16s_v5:16:64', 'Standard_D32s_v5:32:128', 'Standard_D48s_v5:48:192', 'Standard_D64s_v5:64:256', 'Standard_D96s_v5:96:384')
        Esv5  = @(& $parse 'Standard_E2s_v5:2:16', 'Standard_E4s_v5:4:32', 'Standard_E8s_v5:8:64', 'Standard_E16s_v5:16:128', 'Standard_E20s_v5:20:160', 'Standard_E32s_v5:32:256', 'Standard_E48s_v5:48:384', 'Standard_E64s_v5:64:512', 'Standard_E96s_v5:96:672')
        Dlsv5 = @(& $parse 'Standard_D2ls_v5:2:4', 'Standard_D4ls_v5:4:8', 'Standard_D8ls_v5:8:16', 'Standard_D16ls_v5:16:32', 'Standard_D32ls_v5:32:64', 'Standard_D48ls_v5:48:96', 'Standard_D64ls_v5:64:128', 'Standard_D96ls_v5:96:192')
        Bsv2  = @(& $parse 'Standard_B2ts_v2:2:1', 'Standard_B2ls_v2:2:4', 'Standard_B2s_v2:2:8', 'Standard_B4ls_v2:4:8', 'Standard_B4s_v2:4:16', 'Standard_B8ls_v2:8:16', 'Standard_B8s_v2:8:32', 'Standard_B16ls_v2:16:32', 'Standard_B16s_v2:16:64', 'Standard_B32ls_v2:32:64', 'Standard_B32s_v2:32:128')
        Lsv3  = @(& $parse 'Standard_L8s_v3:8:64', 'Standard_L16s_v3:16:128', 'Standard_L32s_v3:32:256', 'Standard_L48s_v3:48:384', 'Standard_L64s_v3:64:512', 'Standard_L80s_v3:80:640')
    }
}

# Managed disk size tiers: disks bill at the smallest tier that holds them.
# Standard HDD starts at S4 (32 GiB); Standard SSD at E1 (4 GiB).
$script:LegacyDiskTiers = & {
    foreach ($entry in @('4:S4:E1', '8:S4:E2', '16:S4:E3', '32:S4:E4', '64:S6:E6', '128:S10:E10', '256:S15:E15', '512:S20:E20', '1024:S30:E30',
            '2048:S40:E40', '4096:S50:E50', '8192:S60:E60', '16384:S70:E70', '32767:S80:E80')) {
        $max, $hdd, $ssd = $entry -split ':'
        [pscustomobject]@{ MaxGiB = [double]$max; Hdd = $hdd; Ssd = $ssd }
    }
}

# Resource Graph keeps the casing a VM was created with; the price list uses the canonical name.
function ConvertTo-LegacyVmSizeName {
    param([AllowEmptyString()][string]$VmSize)
    if ($VmSize -match '^(standard|basic)_([a-z]+)(\d.*)$') {
        $prefix = if ($Matches[1] -eq 'basic') { 'Basic' } else { 'Standard' }
        return "${prefix}_$($Matches[2].ToUpperInvariant())$($Matches[3].ToLowerInvariant() -replace '_promo$', '_Promo')"
    }
    return $VmSize
}

# The size the cost impact compares with: the v5 size of the same name for v3 sizes;
# otherwise the smallest size in the target family with at least the same vCPUs and
# memory. Memory-heavy D sizes (more than 4 GiB a vCPU) compare with Esv5.
function Get-LegacyVmTargetSize {
    param([Parameter(Mandatory)][string]$VmSize, [AllowEmptyString()][string]$Target)
    if (-not $Target) { return $null }
    if ($Target -eq 'SameV5') { return ($VmSize -replace '_v3$', '_v5') }
    $spec = $script:LegacyVmSpecs[($VmSize -replace '_Promo$', '' -replace '-\d+', '').ToLowerInvariant()]
    if (-not $spec) { return $null }
    $family = if ($Target -ne 'DsEsv5') { $Target } elseif ($spec.MemoryGiB / $spec.VCpu -gt 4) { 'Esv5' } else { 'Dsv5' }
    $match = @($script:LegacyVmTargets[$family] | Where-Object { $_.VCpu -ge $spec.VCpu -and $_.MemoryGiB -ge $spec.MemoryGiB } | Select-Object -First 1)
    if ($match.Count -gt 0) { return $match[0].Name }
    return $null
}

function Get-LegacyResources {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]]$Subscriptions,

        # The date retirement status is judged against. Tests pin it.
        [datetime]$NowUtc = [datetime]::UtcNow
    )

    Write-Host "  Scanning for retired and retiring resources..." -ForegroundColor Cyan

    $subIds = @($Subscriptions | ForEach-Object { $_.Id })
    $today = $NowUtc.Date
    $hours = $script:LegacyHoursPerMonth
    $found = [System.Collections.Generic.List[hashtable]]::new()
    $invariant = [cultureinfo]::InvariantCulture
    $toDate = { param([string]$Iso) [datetime]::ParseExact($Iso, 'yyyy-MM-dd', $invariant) }
    $longDate = { param([string]$Iso) (& $toDate $Iso).ToString('MMMM d, yyyy', $invariant) }
    $usd = { param([double]$Value) [string]::Format($invariant, 'USD {0:N2}', $Value) }
    $plural = { param([int]$Count, [string]$One, [string]$Many) if ($Count -eq 1) { "1 $One" } else { "$Count $Many" } }

    # -- 1: VMs and scale sets on retiring sizes, and VMs on unmanaged disks --
    $sizePattern = '(?i)^(?:' + (@($script:LegacyVmSeries | ForEach-Object Pattern) -join '|') + ')$'
    $vmQuery = @"
resources
| where type in~ ('microsoft.compute/virtualmachines', 'microsoft.compute/virtualmachinescalesets')
| extend isScaleSet = type =~ 'microsoft.compute/virtualmachinescalesets'
| extend vmSize = iff(isScaleSet, tostring(sku.name), tostring(properties.hardwareProfile.vmSize)), vhd = tostring(properties.storageProfile.osDisk.vhd.uri)
| where vmSize matches regex @'$sizePattern' or isnotempty(vhd)
| project id, name, resourceGroup, subscriptionId, location, isScaleSet, vmSize, vhd, instances = toint(sku.capacity),
    osType = tostring(iff(isScaleSet, properties.virtualMachineProfile.storageProfile.osDisk.osType, properties.storageProfile.osDisk.osType)),
    licenseType = tostring(iff(isScaleSet, properties.virtualMachineProfile.licenseType, properties.licenseType)),
    powerState = tostring(properties.extended.instanceView.powerState.code), aksPool = tostring(tags['aks-managed-poolName'])
"@
    try {
        $result = Search-AzGraphSafe -Query $vmQuery -Subscription $subIds -First 1000 -All
        $vmRows = if ($result) { @($result.Data) } else { @() }
    }
    catch {
        throw "VM inventory is incomplete: $($_.Exception.Message)"
    }
    foreach ($row in $vmRows) {
        $size = ConvertTo-LegacyVmSizeName -VmSize ([string]$row.vmSize)
        $state = ([string]$row.powerState) -replace '^PowerState/', ''
        if ($row.vhd) { $found.Add(@{ Kind = 'Unmanaged'; Row = $row; State = $state }) }
        $series = @($script:LegacyVmSeries | Where-Object { $size -match "^(?:$($_.Pattern))$" } | Select-Object -First 1)
        # Azure Government and Azure operated by 21Vianet region names.
        if ($series.Count -gt 0 -and $series[0].PublicCloudOnly -and ([string]$row.location) -match '^(?i)(usgov|usdod|usnat|ussec|china)') { $series = @() }
        if ($series.Count -gt 0) { $found.Add(@{ Kind = 'VmSize'; Row = $row; Size = $size; Series = $series[0]; ScaleSet = [bool]$row.isScaleSet; State = $state; Target = $null }) }
    }
    Write-Host "    Retiring VM and scale set sizes: $(@($found | Where-Object { $_.Kind -eq 'VmSize' }).Count). VMs on unmanaged disks: $(@($found | Where-Object { $_.Kind -eq 'Unmanaged' }).Count)" -ForegroundColor Gray

    # -- 2: Standard HDD disks: OS disks of any size, data disks of 128 GiB or more --
    $diskQuery = @"
resources
| where type =~ 'microsoft.compute/disks' and tostring(sku.name) =~ 'Standard_LRS'
| extend osType = tostring(properties.osType), diskSizeGb = toint(properties.diskSizeGB)
| where isnotempty(osType) or diskSizeGb >= 128
| project id, name, resourceGroup, subscriptionId, location, diskSizeGb, osType, diskState = tostring(properties.diskState), managedBy
"@
    try {
        $result = Search-AzGraphSafe -Query $diskQuery -Subscription $subIds -First 1000 -All
        $diskRows = if ($result) { @($result.Data) } else { @() }
    }
    catch {
        throw "HDD disk inventory is incomplete: $($_.Exception.Message)"
    }
    foreach ($row in $diskRows) { $found.Add(@{ Kind = $(if ($row.osType) { 'HddOs' } else { 'HddData' }); Row = $row }) }
    Write-Host "    Standard HDD disks: $(@($diskRows | Where-Object { $_.osType }).Count) OS, $(@($diskRows | Where-Object { -not $_.osType }).Count) data" -ForegroundColor Gray

    # -- 3: Basic public IPs, Basic load balancers, and Application Gateway v1 --
    $networkQuery = @"
resources
| where (type =~ 'microsoft.network/publicipaddresses' and tostring(sku.name) =~ 'Basic')
    or (type =~ 'microsoft.network/loadbalancers' and tostring(sku.name) =~ 'Basic')
    or (type =~ 'microsoft.network/applicationgateways' and tostring(properties.sku.tier) in~ ('Standard', 'WAF'))
| project id, name, resourceGroup, subscriptionId, location, type = tolower(type), allocation = tostring(properties.publicIPAllocationMethod),
    ipVersion = tostring(properties.publicIPAddressVersion), attachedTo = tostring(properties.ipConfiguration.id),
    gatewaySize = tostring(properties.sku.name), gatewayTier = tostring(properties.sku.tier), instances = toint(properties.sku.capacity)
"@
    try {
        $result = Search-AzGraphSafe -Query $networkQuery -Subscription $subIds -First 1000 -All
        $networkRows = if ($result) { @($result.Data) } else { @() }
    }
    catch {
        throw "Network inventory is incomplete: $($_.Exception.Message)"
    }
    foreach ($row in $networkRows) {
        $kind = switch -Regex ([string]$row.type) {
            'publicipaddresses$' { 'BasicIp'; break }
            'loadbalancers$' { 'BasicLb'; break }
            'applicationgateways$' { 'AppGatewayV1'; break }
        }
        if ($kind) { $found.Add(@{ Kind = $kind; Row = $row }) }
    }
    Write-Host "    Basic public IPs: $(@($found | Where-Object { $_.Kind -eq 'BasicIp' }).Count). Basic load balancers: $(@($found | Where-Object { $_.Kind -eq 'BasicLb' }).Count). Application Gateway v1: $(@($found | Where-Object { $_.Kind -eq 'AppGatewayV1' }).Count)" -ForegroundColor Gray

    # -- 4: List prices, after the inventory is complete -----------------
    $regionOf = { param($Row) ([string]$Row.location).ToLowerInvariant() }
    $escape = { param([string]$Value) $Value.Replace("'", "''") }
    $regionsFor = { param([string[]]$Kinds) @($found | Where-Object { $_.Kind -in $Kinds } | ForEach-Object { & $regionOf $_.Row } | Where-Object { $_ } | Select-Object -Unique) }
    $diskPrices = @{}
    $ipPrices = @{}
    $gatewayPrices = @{}
    $vmPrices = @{}
    $lbHourly = $null
    if ($found.Count -gt 0) {
        Write-Host "    Reading list prices for $(& $plural $found.Count 'resource' 'resources')..." -ForegroundColor Gray
        foreach ($region in (& $regionsFor @('HddOs', 'HddData'))) {
            $map = @{}
            foreach ($item in @(Get-FinOpsRetailPrice -Filter "armRegionName eq '$(& $escape $region)' and priceType eq 'Consumption' and (productName eq 'Standard HDD Managed Disks' or productName eq 'Standard SSD Managed Disks')")) {
                if ($item -and [string]$item.meterName -match '^([SE]\d+) LRS Disk$' -and [string]$item.unitOfMeasure -eq '1/Month' -and [double]$item.retailPrice -gt 0) { $map[$Matches[1].ToUpperInvariant()] = [double]$item.retailPrice }
            }
            $diskPrices[$region] = $map
        }
        foreach ($region in (& $regionsFor @('BasicIp'))) {
            $map = @{}
            foreach ($item in @(Get-FinOpsRetailPrice -Filter "armRegionName eq '$(& $escape $region)' and priceType eq 'Consumption' and serviceName eq 'Virtual Network' and productName eq 'IP Addresses'")) {
                if ($item -and [string]$item.unitOfMeasure -eq '1 Hour' -and [double]$item.retailPrice -gt 0) { $map[[string]$item.meterName] = [double]$item.retailPrice }
            }
            $ipPrices[$region] = $map
        }
        if (@($found | Where-Object { $_.Kind -eq 'BasicLb' }).Count -gt 0) {
            # Standard Load Balancer rules are priced globally.
            $item = @(Get-FinOpsRetailPrice -Filter "armRegionName eq 'Global' and priceType eq 'Consumption' and serviceName eq 'Load Balancer' and meterName eq 'Standard Included LB Rules and Outbound Rules'") |
                Where-Object { $_ -and [double]$_.retailPrice -gt 0 } | Select-Object -First 1
            if ($item) { $lbHourly = [double]$item.retailPrice }
        }
        foreach ($region in (& $regionsFor @('AppGatewayV1'))) {
            $map = @{}
            foreach ($item in @(Get-FinOpsRetailPrice -Filter "armRegionName eq '$(& $escape $region)' and priceType eq 'Consumption' and serviceName eq 'Application Gateway'")) {
                if ($item -and [double]$item.retailPrice -gt 0) { $map["$($item.productName)|$($item.meterName)"] = [double]$item.retailPrice }
            }
            $gatewayPrices[$region] = $map
        }
        $vmNeeds = foreach ($entry in @($found | Where-Object { $_.Kind -eq 'VmSize' })) {
            $region = & $regionOf $entry.Row
            if (-not $region) { continue }
            $entry.Target = Get-LegacyVmTargetSize -VmSize $entry.Size -Target $entry.Series.Target
            [pscustomobject]@{ Region = $region; Size = $entry.Size }
            if ($entry.Target) { [pscustomobject]@{ Region = $region; Size = $entry.Target } }
        }
        foreach ($group in @($vmNeeds | Group-Object Region)) {
            $sizes = @($group.Group | ForEach-Object Size | Select-Object -Unique)
            # A handful of sizes a request keeps the filter well inside URL limits.
            for ($offset = 0; $offset -lt $sizes.Count; $offset += 8) {
                $skuFilter = @($sizes[$offset..([math]::Min($offset + 7, $sizes.Count - 1))] | ForEach-Object { "armSkuName eq '$(& $escape $_)'" }) -join ' or '
                foreach ($item in @(Get-FinOpsRetailPrice -Filter "armRegionName eq '$(& $escape $group.Name)' and serviceName eq 'Virtual Machines' and priceType eq 'Consumption' and ($skuFilter)")) {
                    if (-not $item -or [double]$item.retailPrice -le 0 -or [string]$item.unitOfMeasure -ne '1 Hour' -or "$($item.skuName) $($item.meterName)" -match 'Spot|Low Priority') { continue }
                    $key = "$($group.Name)|$($item.armSkuName)".ToLowerInvariant()
                    if (-not $vmPrices.ContainsKey($key)) { $vmPrices[$key] = @{} }
                    $os = if ([string]$item.productName -match 'Windows') { 'Windows' } else { 'Linux' }
                    if (-not $vmPrices[$key].ContainsKey($os)) { $vmPrices[$key][$os] = [double]$item.retailPrice }
                }
            }
        }
    }

    # -- 5: One row per resource: what the retirement means, what to do, what it costs --
    $rows = [System.Collections.Generic.List[pscustomobject]]::new()
    foreach ($entry in $found) {
        $row = $entry.Row
        $region = & $regionOf $row
        $retires = $null; $notRetiring = $false; $chargesNow = $true
        $current = $null; $target = $null; $costImpact = 'List price unavailable.'
        switch ($entry.Kind) {
            'VmSize' {
                $series = $entry.Series
                $retires = $series.Retires
                $retired = (& $toDate $retires) -le $today
                $isScaleSet = $entry.ScaleSet
                $instances = if ($isScaleSet) { [int]$row.instances } else { 1 }
                $chargesNow = if ($isScaleSet) { $instances -gt 0 } else { $entry.State -notmatch '^deallocat' }
                $category = if ($isScaleSet) { 'Scale set size' } else { 'VM size' }
                $detail = @(
                    "$($entry.Size), $($series.Name)"
                    if ($isScaleSet) { & $plural $instances 'instance' 'instances' }
                    if ($row.aksPool) { "AKS node pool $($row.aksPool)" }
                    if (-not $isScaleSet -and $entry.State) { $entry.State }
                ) -join ', '
                $why = if ($retired) { "The $($series.Name) retired $(& $longDate $retires). Its VMs were deallocated and have no SLA or support." }
                else {
                    "The $($series.Name) retires $(& $longDate $retires), when its remaining VMs are deallocated." +
                    $(if ($series.ReservationsEnded -and (& $toDate $series.ReservationsEnded) -le $today) { " Reservations for it can't be bought or renewed after $(& $longDate $series.ReservationsEnded), so its usage moves to pay-as-you-go rates as current reservations end, unless a savings plan covers it." })
                }
                $recommendation = if ($row.aksPool) { "Add an AKS node pool on $($series.Replacement), and move the workloads to it." }
                elseif ($isScaleSet) { "Change the scale set to $($series.Replacement), then update its instances." }
                elseif ($retired) { "Resize it to $($series.Replacement). A resize lets it start again." }
                else { "Resize it to $($series.Replacement)." }
                $url = $series.Url
                $urlTitle = if ($url -like '*retired-sizes-modernization-guide') { 'Modernization guide' } else { 'Retirement notice' }

                # Windows VMs pay the Windows rate unless Azure Hybrid Benefit covers the license.
                $os = if ([string]$row.osType -eq 'Windows' -and [string]$row.licenseType -notin @('Windows_Server', 'Windows_Client')) { 'Windows' } else { 'Linux' }
                $rateLabel = if ($os -eq 'Windows') { 'Windows rate' } elseif ([string]$row.osType -eq 'Windows') { 'rate with Azure Hybrid Benefit' } else { 'Linux rate' }
                $priced = [math]::Max(1, $instances)
                $hourly = { param([string]$Size) if ($Size) { $prices = $vmPrices["$region|$Size".ToLowerInvariant()]; if ($prices) { $prices[$os] } } }
                $currentHourly = & $hourly $entry.Size
                $targetHourly = & $hourly $entry.Target
                if ($null -ne $currentHourly) { $current = [math]::Round($currentHourly * $hours * $priced, 2) }
                if ($null -ne $currentHourly -and $null -ne $targetHourly) { $target = [math]::Round($targetHourly * $hours * $priced, 2) }
                $targetName = if ($null -ne $target) { $entry.Target -replace '^Standard_', '' }
                $scope = if ($isScaleSet -and $instances -gt 1) { " for $instances instances" } else { '' }
                if ($null -eq $current) { $costImpact = 'List price unavailable.' }
                elseif (-not $chargesNow) {
                    $idle = if ($isScaleSet) { 'Scaled to zero instances, so there''s no compute charge now. Each instance lists at' } else { 'Deallocated, so there''s no compute charge now. Running, it lists at' }
                    $costImpact = "$idle $(& $usd $current) a month$(if ($targetName) { " and $targetName at $(& $usd $target)" }) ($rateLabel)."
                }
                elseif (-not $targetName) { $costImpact = "Lists at $(& $usd $current) a month$scope ($rateLabel). The change depends on the replacement size." }
                else {
                    $delta = $target - $current
                    $costImpact = if ([math]::Abs($delta) -lt 0.005) { "$targetName lists at the same $(& $usd $target) a month$scope ($rateLabel)." }
                    else { "$targetName lists at $(& $usd $target) a month$scope, $(& $usd ([math]::Abs($delta))) $(if ($delta -lt 0) { 'less' } else { 'more' }) than now ($(& $usd $current), $rateLabel)." }
                }
            }
            'Unmanaged' {
                $retires = '2026-03-31'
                $chargesNow = $entry.State -notmatch '^deallocat'
                $category = 'Unmanaged disk'
                $detail = "OS disk is a VHD in a storage account$(if ($entry.State) { ", VM $($entry.State)" })"
                $why = 'Unmanaged disks retired March 31, 2026. A VM that uses them can''t start, and running ones were stopped and deallocated.'
                $recommendation = 'Migrate the VM''s disks to managed disks.'
                $url = 'https://learn.microsoft.com/azure/virtual-machines/unmanaged-disks-deprecation'
                $urlTitle = 'Retirement notice'
                $costImpact = 'Not estimated. Unmanaged disks bill for the storage they use, and managed disks bill by provisioned size.'
            }
            { $_ -in @('HddOs', 'HddData') } {
                $isOsDisk = $entry.Kind -eq 'HddOs'
                $sizeGiB = [int]$row.diskSizeGb
                $tier = @($script:LegacyDiskTiers | Where-Object { $sizeGiB -le $_.MaxGiB } | Select-Object -First 1)
                $attachedTo = if ($row.managedBy) { "attached to $(([string]$row.managedBy -split '/')[-1])" } else { 'unattached' }
                $category = if ($isOsDisk) { 'HDD OS disk' } else { 'HDD data disk' }
                $detail = "$sizeGiB GiB Standard HDD $(if ($isOsDisk) { 'OS' } else { 'data' }) disk$(if ($tier.Count -gt 0) { " ($($tier[0].Hdd))" }), $attachedTo"
                if ($isOsDisk) {
                    $retires = '2028-09-08'
                    $why = 'Standard HDD OS disks retire September 8, 2028. Azure then converts them to Standard SSD of the same size, which can disrupt the workload.'
                    $recommendation = if ($row.managedBy) { 'Convert it to Standard SSD, or to Premium SSD if the workload needs more performance.' } else { 'Delete it if it''s no longer needed; otherwise convert it to Standard SSD.' }
                    $url = 'https://learn.microsoft.com/azure/virtual-machines/disks-hdd-os-retirement'
                    $urlTitle = 'Retirement notice'
                }
                else {
                    $notRetiring = $true
                    $why = 'Standard HDD data disks aren''t retiring. Microsoft''s disk guidance lists Standard HDD for backup and other noncritical, infrequently accessed workloads.'
                    $recommendation = 'Keep it for that kind of data. For production data, convert it to Standard SSD.'
                    $url = 'https://learn.microsoft.com/azure/virtual-machines/disks-types'
                    $urlTitle = 'Disk types'
                }
                $prices = $diskPrices[$region]
                if ($tier.Count -gt 0 -and $prices -and $prices.ContainsKey($tier[0].Hdd) -and $prices.ContainsKey($tier[0].Ssd)) {
                    $current = $prices[$tier[0].Hdd]
                    $target = $prices[$tier[0].Ssd]
                    $delta = $target - $current
                    $costImpact = "$($tier[0].Ssd) Standard SSD lists at $(& $usd $target) a month, $(& $usd ([math]::Abs($delta))) $(if ($delta -lt 0) { 'less' } else { 'more' }) than $($tier[0].Hdd) HDD ($(& $usd $current)). Disk transactions bill separately."
                }
            }
            'BasicIp' {
                $retires = '2025-09-30'
                $allocation = if ([string]$row.allocation -eq 'Dynamic') { 'Dynamic' } else { 'Static' }
                $version = if ([string]$row.ipVersion -eq 'IPv6') { 'IPv6' } else { 'IPv4' }
                $attachedLabel, $recommendation = switch -Regex (([string]$row.attachedTo).ToLowerInvariant()) {
                    '/networkinterfaces/' { 'a VM network interface', 'Upgrade it to Standard with the upgrade script for VMs. Standard IPs block inbound traffic until a network security group allows it.'; break }
                    '/loadbalancers/' { 'a Basic load balancer', 'Upgrade it together with its Basic load balancer.'; break }
                    '/virtualnetworkgateways/' { 'a VPN or ExpressRoute gateway', 'Move it to a Standard IP with the VPN Gateway or ExpressRoute gateway migration.'; break }
                    '/applicationgateways/' { 'an Application Gateway v1', 'Migrate the Application Gateway to v2, which uses a Standard IP.'; break }
                    '^$' { $null, 'It isn''t attached to anything. Delete it if it''s unused; otherwise upgrade it to Standard.'; break }
                    default { 'another resource', 'Upgrade it to Standard.' }
                }
                $category = 'Basic public IP'
                $detail = "Basic $($allocation.ToLowerInvariant()) $version address, $(if ($attachedLabel) { "attached to $attachedLabel" } else { 'not attached' })"
                $why = 'Basic public IPs retired September 30, 2025. They still work, but they''re unsupported and have no SLA.'
                $url = 'https://learn.microsoft.com/azure/virtual-network/ip-services/public-ip-basic-upgrade-guidance'
                $urlTitle = 'Upgrade guidance'
                $prices = $ipPrices[$region]
                $basicMeter = "Basic $version $allocation Public IP"
                $standardMeter = "Standard $version Static Public IP"
                if ($prices -and $prices.ContainsKey($basicMeter) -and $prices.ContainsKey($standardMeter)) {
                    $current = [math]::Round($prices[$basicMeter] * $hours, 2)
                    $target = [math]::Round($prices[$standardMeter] * $hours, 2)
                    $delta = $target - $current
                    $costImpact = "A Standard static IP lists at $(& $usd $target) a month, $(& $usd ([math]::Abs($delta))) $(if ($delta -lt 0) { 'less' } else { 'more' }) than this Basic $($allocation.ToLowerInvariant()) IP ($(& $usd $current))."
                }
            }
            'BasicLb' {
                $retires = '2025-09-30'
                $category = 'Basic load balancer'
                $detail = 'Basic SKU'
                $why = 'Basic Load Balancer retired September 30, 2025. It still works, but it''s unsupported and has no SLA.'
                $recommendation = 'Upgrade it to Standard with the AzureBasicLoadBalancerUpgrade module. The move needs downtime and can''t be undone, and Standard blocks outbound internet access until you configure it.'
                $url = 'https://learn.microsoft.com/azure/load-balancer/load-balancer-basic-upgrade-guidance'
                $urlTitle = 'Upgrade guidance'
                if ($null -ne $lbHourly) {
                    $current = 0.0
                    $target = [math]::Round($lbHourly * $hours, 2)
                    $costImpact = "Standard Load Balancer lists at $(& $usd $target) a month for up to five rules, plus data processed. Basic has no list-price charge."
                }
            }
            'AppGatewayV1' {
                $retires = '2026-04-28'
                $isWaf = [string]$row.gatewayTier -match '^WAF'
                $sizeName = [string]$row.gatewaySize -replace '^(Standard|WAF)_', ''
                $instances = [int]$row.instances
                $targetSku = if ($isWaf) { 'WAF_v2' } else { 'Standard_v2' }
                $category = 'Application Gateway v1'
                $detail = "$($row.gatewaySize), $(& $plural $instances 'instance' 'instances')"
                $why = 'Application Gateway v1 retired April 28, 2026. It has no support or SLA, and Microsoft is blocking traffic to the remaining v1 gateways and deleting them.'
                $recommendation = "Migrate it to Application Gateway $targetSku."
                $url = 'https://learn.microsoft.com/azure/application-gateway/migrate-v1-v2'
                $urlTitle = 'Migration guide'
                $prices = $gatewayPrices[$region]
                # In the price list, v1 Standard gateways are named "Basic Application Gateway".
                $v1Key = "$(if ($isWaf) { 'WAF Application Gateway' } else { 'Basic Application Gateway' })|$sizeName Gateway"
                $v2Key = "$(if ($isWaf) { 'Application Gateway WAF v2' } else { 'Application Gateway Standard v2' })|Standard Fixed Cost"
                if ($prices -and $prices.ContainsKey($v2Key)) {
                    $target = [math]::Round($prices[$v2Key] * $hours, 2)
                    if ($instances -gt 0 -and $prices.ContainsKey($v1Key)) { $current = [math]::Round($prices[$v1Key] * $hours * $instances, 2) }
                    $costImpact = "$targetSku lists at $(& $usd $target) a month in fixed cost, plus capacity units for traffic.$(if ($null -ne $current) { " This gateway lists at $(& $usd $current) a month." })"
                }
            }
        }

        $status = if ($notRetiring) { 'Not retiring' } elseif ((& $toDate $retires) -le $today) { 'Retired' } else { 'Retiring' }
        $impact = switch ($status) {
            'Retired' { 'High' }
            'Not retiring' { 'Low' }
            default {
                $daysLeft = ((& $toDate $retires) - $today).TotalDays
                if ($daysLeft -le 365) { 'High' } elseif ($daysLeft -le 730) { 'Medium' } else { 'Low' }
            }
        }
        $rows.Add([PSCustomObject]@{
                Category                = $category
                ResourceName            = [string]$row.name
                ResourceGroup           = [string]$row.resourceGroup
                SubscriptionId          = [string]$row.subscriptionId
                Location                = [string]$row.location
                Detail                  = $detail
                Impact                  = $impact
                Status                  = $status
                RetirementDate          = $retires
                WhyItMatters            = $why
                Recommendation          = $recommendation
                EvidenceTitle           = $urlTitle
                EvidenceUrl             = $url
                CostImpact              = $costImpact
                CurrentMonthlyListPrice = $current
                TargetMonthlyListPrice  = $target
                MonthlyListPriceChange  = if ($null -ne $current -and $null -ne $target) { [math]::Round($target - $current, 2) } else { $null }
                PriceCurrency           = if ($null -ne $current -or $null -ne $target) { 'USD' } else { $null }
                ChargesNow              = $chargesNow
                ResourceId              = [string]$row.id
            })
    }

    # Totals cover retired and retiring resources that bill now; a deallocated VM's move changes nothing yet.
    $moving = @($rows | Where-Object { $_.Status -ne 'Not retiring' -and $_.ChargesNow -and $null -ne $_.MonthlyListPriceChange })
    $increase = ($moving | Where-Object { $_.MonthlyListPriceChange -gt 0 } | Measure-Object MonthlyListPriceChange -Sum).Sum
    $decrease = ($moving | Where-Object { $_.MonthlyListPriceChange -lt 0 } | Measure-Object MonthlyListPriceChange -Sum).Sum
    $unpriced = @($rows | Where-Object { $_.CostImpact -eq 'List price unavailable.' }).Count
    $urgency = @{ High = 0; Medium = 1; Low = 2 }

    return [PSCustomObject]@{
        HasData                  = ($rows.Count -gt 0)
        TotalCount               = $rows.Count
        RetiredCount             = @($rows | Where-Object { $_.Status -eq 'Retired' }).Count
        RetiringCount            = @($rows | Where-Object { $_.Status -eq 'Retiring' }).Count
        NotRetiringCount         = @($rows | Where-Object { $_.Status -eq 'Not retiring' }).Count
        # Most urgent first: retired, then by retirement date.
        LegacyResources          = @($rows | Sort-Object @{ Expression = { $urgency[[string]$_.Impact] } }, @{ Expression = { if ($_.RetirementDate) { $_.RetirementDate } else { '9999-12-31' } } }, Category, ResourceName)
        ByCategory               = @($rows | Group-Object Category | ForEach-Object { [PSCustomObject]@{ Category = $_.Name; Count = $_.Count } } | Sort-Object Count -Descending)
        MonthlyListPriceIncrease = [math]::Round([double]$increase, 2)
        MonthlyListPriceDecrease = [math]::Round(-1 * [double]$decrease, 2)
        PriceCurrency            = 'USD'
        PriceBasis               = 'USD retail list prices from the Azure Retail Prices API, at 730 hours a month. They leave out negotiated discounts, reservations, and savings plans. Windows VMs use the Windows rate unless Azure Hybrid Benefit is on. Totals cover retired and retiring resources that bill now.'
        CostIssue                = if ($unpriced -gt 0) { "List prices couldn't be read for $unpriced of $($rows.Count) resources, so their cost impact is unavailable." }
        ScannedSubs              = $Subscriptions.Count
    }
}
