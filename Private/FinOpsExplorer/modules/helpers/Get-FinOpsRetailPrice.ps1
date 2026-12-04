# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

###########################################################################
# GET-FINOPSRETAILPRICE.PS1
# FINOPS EXPLORER - Azure retail list prices
###########################################################################
# Purpose: Read list prices from the Azure Retail Prices API for one OData
#          filter, following continuation pages. Prices are in USD and need
#          no sign-in. They leave out negotiated discounts, reservations, and
#          savings plans, so callers label them as list prices.
#
# Successful reads are cached for the session. A failed read returns
# nothing and isn't cached, so callers report the price as unavailable
# rather than zero, and a later scan tries again.
#
# Usage: Get-FinOpsRetailPrice -Filter "armRegionName eq 'eastus' and serviceName eq 'Load Balancer'"
###########################################################################

function Get-FinOpsRetailPrice {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string]$Filter
    )

    if (-not $script:RetailPriceCache) { $script:RetailPriceCache = @{} }
    if ($script:RetailPriceCache.ContainsKey($Filter)) { return $script:RetailPriceCache[$Filter] }

    try {
        $items = [System.Collections.Generic.List[object]]::new()
        $url = "https://prices.azure.com/api/retail/prices?`$filter=$([uri]::EscapeDataString($Filter))"
        for ($page = 0; $url -and $page -lt 10; $page++) {
            $response = Invoke-RestMethod -Uri $url -Method GET -TimeoutSec 20
            foreach ($item in @($response.Items)) { if ($item) { $items.Add($item) } }
            $url = [string]$response.NextPageLink
        }
        # Ten pages is far more than any filter here returns; more means the filter is wrong.
        if ($url) { throw 'The price list has more than 10 pages.' }
        $script:RetailPriceCache[$Filter] = $items.ToArray()
        return $script:RetailPriceCache[$Filter]
    }
    catch {
        Write-Verbose "Retail price lookup failed for '$Filter': $($_.Exception.Message)"
        return
    }
}
