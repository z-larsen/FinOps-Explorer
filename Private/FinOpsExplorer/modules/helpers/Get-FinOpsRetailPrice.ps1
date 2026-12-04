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
# rather than zero, and a later scan tries again. A throttled (429) or
# server-error answer is retried up to MaxRetries times, after the delay the
# service asked for or a short backoff. Next-page links are followed only on
# prices.azure.com.
#
# Usage: Get-FinOpsRetailPrice -Filter "armRegionName eq 'eastus' and serviceName eq 'Load Balancer'"
###########################################################################

function Get-FinOpsRetailPrice {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory)][string]$Filter,
        [ValidateRange(0, 5)][int]$MaxRetries = 3
    )

    if (-not $script:RetailPriceCache) { $script:RetailPriceCache = @{} }
    if ($script:RetailPriceCache.ContainsKey($Filter)) { return $script:RetailPriceCache[$Filter] }

    try {
        $items = [System.Collections.Generic.List[object]]::new()
        $url = "https://prices.azure.com/api/retail/prices?`$filter=$([uri]::EscapeDataString($Filter))"
        for ($page = 0; $url -and $page -lt 10; $page++) {
            if (-not $url.StartsWith('https://prices.azure.com/', [System.StringComparison]::OrdinalIgnoreCase)) { throw 'The price list named a next page on another host.' }
            for ($attempt = 0; ; $attempt++) {
                $answer = Invoke-WebRequest -Uri $url -Method GET -TimeoutSec 20 -SkipHttpErrorCheck
                $status = [int]$answer.StatusCode
                if ($status -ne 429 -and ($status -lt 500 -or $status -gt 599)) { break }
                if ($attempt -ge $MaxRetries) { throw "The price list returned HTTP $status after $($attempt + 1) attempts." }
                $serverDelay = Get-ServerRetryDelay -Headers $answer.Headers -IsThrottled ($status -eq 429)
                $wait = if ($serverDelay -ge 0) { Get-JitteredDelay -RetryAfterSeconds ([math]::Min($serverDelay, 60)) } else { Get-JitteredDelay -BaseSeconds ([math]::Min(2 * [math]::Pow(2, $attempt), 30)) }
                Wait-WithDispatcher -Milliseconds ($wait * 1000)
            }
            if ($status -ne 200) { throw "The price list returned HTTP $status." }
            $response = $answer.Content | ConvertFrom-Json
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
