# Copyright (c) Microsoft Corporation.
# Licensed under the MIT License.

###########################################################################
# GET-FINOPSTREND.PS1
# FINOPS EXPLORER - Month-over-month changes and the report's trend arrows
###########################################################################
# Purpose: Compare a value with the one before it, and show the change as an
#          arrow with a percentage.
#
# Spend changes stay neutral. A rise can be planned investment, such as a
# new workload, so the arrow doesn't call it good or bad. Color is used only
# where one direction is clearly better (-Better Lower or Higher), such as
# carbon emissions. The arrow is never the only signal: the percentage and
# a screen reader label carry the direction too.
#
# -- Functions -----------------------------------------------------------
# Get-FinOpsChange           -> percent change and direction, or $null
# Get-FinOpsMonthChange      -> latest full month against the month before
# ConvertTo-FinOpsTrendHtml  -> the report's trend chip
# Format-FinOpsTrendText     -> 'up 4.2% from Oct 2026' for text output
###########################################################################

function Get-FinOpsChange {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()]$Current,
        [AllowNull()]$Previous
    )

    if ($null -eq $Current -or $null -eq $Previous) { return $null }
    $previousValue = [double]$Previous
    # A change from zero or a credit has no meaningful percentage.
    if ($previousValue -le 0) { return $null }
    $percent = [math]::Round(100 * ([double]$Current - $previousValue) / $previousValue, 1)
    [pscustomobject]@{
        Percent   = $percent
        Direction = if ($percent -gt 0) { 'Up' } elseif ($percent -lt 0) { 'Down' } else { 'Flat' }
    }
}

function Get-FinOpsMonthChange {
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Months,
        # The end of the query window. Its month is partial, so it's never compared.
        [datetime]$PeriodEndUtc = [datetime]::UtcNow
    )

    $currentStart = [datetime]::new($PeriodEndUtc.Year, $PeriodEndUtc.Month, 1)
    $complete = @($Months | Where-Object { $_ -and $_.MonthDate -and ([datetime]$_.MonthDate) -lt $currentStart } |
        Sort-Object { [datetime]$_.MonthDate } -Descending | Select-Object -First 2)
    if ($complete.Count -lt 2) { return $null }
    $latest = [datetime]$complete[0].MonthDate
    $earlier = [datetime]$complete[1].MonthDate
    $latestStart = [datetime]::new($latest.Year, $latest.Month, 1)
    $earlierStart = [datetime]::new($earlier.Year, $earlier.Month, 1)
    if ($earlierStart.AddMonths(1) -ne $latestStart) { return $null }
    $currency = [string]$complete[0].Currency
    if (-not $currency -or $currency -eq 'Mixed' -or $currency -ne [string]$complete[1].Currency) { return $null }
    $change = Get-FinOpsChange -Current $complete[0].Cost -Previous $complete[1].Cost
    if (-not $change) { return $null }
    [pscustomobject]@{
        Month         = $latestStart.ToString('MMM yyyy', [cultureinfo]::InvariantCulture)
        PreviousMonth = $earlierStart.ToString('MMM yyyy', [cultureinfo]::InvariantCulture)
        Cost          = [double]$complete[0].Cost
        PreviousCost  = [double]$complete[1].Cost
        Currency      = $currency
        Change        = $change
    }
}

function Format-FinOpsTrendText {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Change,
        # Completes the sentence, for example 'from Oct 2026'.
        [string]$Comparison
    )

    $suffix = if ($Comparison) { " $Comparison" } else { '' }
    if ($Change.Direction -eq 'Flat') { return "no change$suffix" }
    $word = if ($Change.Direction -eq 'Up') { 'up' } else { 'down' }
    return [string]::Format([cultureinfo]::InvariantCulture, '{0} {1:#,0.0}%{2}', $word, [math]::Abs([double]$Change.Percent), $suffix)
}

function ConvertTo-FinOpsTrendHtml {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]$Change,
        [string]$Comparison,
        # Which direction is better. None keeps the chip neutral, as for spend.
        [ValidateSet('None', 'Higher', 'Lower')][string]$Better = 'None'
    )

    $label = Format-FinOpsTrendText -Change $Change -Comparison $Comparison
    $label = $label.Substring(0, 1).ToUpperInvariant() + $label.Substring(1)
    $encoded = [System.Net.WebUtility]::HtmlEncode($label)
    $percent = [string]::Format([cultureinfo]::InvariantCulture, '{0:#,0.0}%', [math]::Abs([double]$Change.Percent))
    $arrow, $tone = switch ($Change.Direction) {
        'Up' { '&#9650;', $(switch ($Better) { 'Higher' { ' trend-good' } 'Lower' { ' trend-bad' } default { '' } }) }
        'Down' { '&#9660;', $(switch ($Better) { 'Higher' { ' trend-bad' } 'Lower' { ' trend-good' } default { '' } }) }
        default { '&#9654;', '' }
    }
    "<span class=`"trend trend-$($Change.Direction.ToLowerInvariant())$tone`" title=`"$encoded`"><span class=`"trend-arrow`" aria-hidden=`"true`">$arrow</span><span aria-hidden=`"true`">$percent</span><span class=`"visually-hidden`">$encoded</span></span>"
}
