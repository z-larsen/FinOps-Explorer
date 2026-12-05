<!-- markdownlint-disable -->
<p align="center">
  <img src="docs/images/finops-explorer-logo.png" alt="FinOps Explorer logo: a sailboat on waves inside a compass ring, with the tagline Navigate Your Cloud Costs." width="360">
</p>

# FinOps Explorer

An **unofficial, standalone preview snapshot** of the FinOps Explorer terminal
UI. Download it to run interactive FinOps scans against Azure subscriptions.
This is not an official Microsoft release.

The runtime uses the **v15.0-dev-wip.20261001.1** version label. Preview status does not
imply production support or complete live-data validation. This repository
contains a clean source snapshot, not previous private development history or
test release archives.

Use the TUI for a scoped assessment that brings cost drivers, resource
inventory, and optimization findings into a local report. It complements
ongoing reporting in Cost Management, Power BI, and FinOps hubs; it doesn't
replace their ingestion pipelines or monitor the environment between runs.

- [What's new](#whats-new)
- [Choose your cost data source](#choose-your-cost-data-source)
- [Run a scan from start to finish](#run-a-scan-from-start-to-finish)
- [Review and share the results](#review-and-share-the-results)
- [Use FinOps Explorer with Fabric](#use-finops-explorer-with-fabric)
- [Forecast pre-credit cost and workload growth](#forecast-pre-credit-cost-and-workload-growth)

## What's new

Updated December 4, 2026.

- **Legacy Resources shows what each move involves.** Each retired or
  retiring resource now lists its retirement date, why the date matters, what
  to move it to, a link to the Microsoft Learn page behind the date, and the
  change in monthly list price. The scan covers the VM size series with
  announced retirements, unmanaged disks, Standard HDD OS disks of any size,
  Basic public IPs, Basic Load Balancer, and Application Gateway v1. Prices
  come from the public Azure Retail Prices API, which doesn't need a sign-in.
  They're USD list prices, so they leave out negotiated discounts,
  reservations, and savings plans.
- **Month-over-month arrows.** Observed spend, Cost Trend, and Budget History
  show each full month's change from the month before as an arrow and a
  percentage. Spend arrows stay gray, because a rise can be planned
  investment, such as a new workload. Carbon emissions use green for a
  decrease and red for an increase. The terminal summary and `ScanSummary.txt`
  include the last full month's spend and its change.
- **Where to start.** The report's **FinOps story** now opens with up to five
  next steps. Steps that could free money for other priorities come first,
  ranked by the monthly amount: commitments, Advisor recommendations, orphaned
  resources, unused commitment on underused savings plans, and Azure Hybrid
  Benefit. Steps that need added spend, such as moving off retired or retiring
  SKUs, come next, then items without an amount, such as idle VMs or budgets
  that are over. Each one links to the scan with the detail. Estimates can
  overlap, so the list never adds them up. `ScanSummary.txt` and the end of the
  run show the same list.
- **A short terminal summary.** A large tenant could print tens of thousands of
  rows when a run finished; Reservation Advice alone scrolled for about three
  minutes. Now the terminal shows each scan's status, source, and run time,
  then **Where to start**, the roles that would fill any access gaps, and
  **Report** and **Folder** links. Windows Terminal and the Visual Studio Code
  terminal make the links clickable. Every table is still in the report, the
  CSV files, and `$FinOpsResults`.
- **New Savings Plans scan.** It reviews savings plans on its own: each plan's
  hourly commitment, 1-, 7-, and 30-day utilization, expiry, and renewal; the
  unused dollars from 30 days of daily utilization; measured savings when a
  FinOps hub is the source; how much compute spend commitments cover; and
  1-year and 3-year purchase recommendations for each subscription with
  compute. Plans need the Savings plan reader role at tenant scope; without it,
  the report names the role to ask for and still shows unused commitment from
  cost data. For about 100 subscriptions with a hub, it takes a minute or two.
- **Savings Realized measures unused commitment.** Unused reservation and
  savings plan charges appear only in amortized cost, and the scan used to read
  actual cost, so it always found none. It now reads them from amortized cost,
  and compute coverage counts only compute services.
- **Fixes from a large hub scan.** Resource costs from a Kusto hub now show
  their cost period instead of "Not recorded." A hub month that has ended shows
  its forecast as **Not needed**, because hubs hold actual cost only. EA
  reservation recommendations that come back without a currency use the
  subscription's billing currency from Cost Data instead of "Unknown currency."
  Cost per GB stored no longer stops at 500 storage accounts; Explorer reads up
  to 50 accounts in one Azure Monitor request.
- **Faster Reservation Advice.** The scan used to ask the Consumption API
  about all 15 reservation types in every subscription, one request at a time.
  For 100 subscriptions, that's 1,500 requests. Now it skips subscriptions
  whose offer type doesn't get reservation discounts, such as Visual Studio,
  and resource types that Resource Graph doesn't find in a subscription. The
  rest go out four at a time, and a throttled request waits as long as Azure
  asks before it tries again. If Cost Management asks for more than two
  minutes, Explorer stops sending the requests still waiting instead of
  repeating calls that can't succeed. The run screen reports progress about
  every 30 seconds, with the time left based on the requests already answered,
  and the report notes how many requests were skipped.
- **Faster Anomaly Alerts.** Each subscription's alerts and alert rules are read
  four requests at a time instead of one after another.
- **Orphan costs from the hub.** With a FinOps hub as the cost source, Orphaned
  Resources reads orphan costs from the hub instead of sending one Cost
  Management query per subscription. With hub storage, it reads only the latest
  month in the loaded rows, so it doesn't add in an earlier month's charges.
  Orphans in subscriptions the hub doesn't cover show no cost, and the report
  says how many.
- **See which scans take longest.** The report's **Scan status** table and
  `ScanSummary.txt` show how long each scan took, and the run screen names the
  three slowest when it finishes. Loading a hub or an export happens before the
  scans that read it, so those lists show the load as its own entry.
- **Each scan shows its source.** The scan menu lists where each scan reads
  its data: **hub**, **hub + live API**, **export**, **live API**, or **not
  available**. When selected scans make live API calls, the menu and the run
  screen say how many, and how many of those call Cost Management or billing
  APIs, which take the longest. With hub storage, Cost Data's forecast now comes
  from Cost Management only when Cost Data runs. See
  [Choose your cost data source](#choose-your-cost-data-source).
- **Hub subscriptions without cost rows don't stop the run.** Selected
  subscriptions with no hub cost rows, such as Visual Studio subscriptions
  billed outside your enrollment, are listed as having no hub cost data
  instead of stopping Cost Data, Resource Costs, and Cost by Tag. They're never
  counted as zero.
- **New name.** This repository is now
  [z-larsen/FinOps-Explorer](https://github.com/z-larsen/FinOps-Explorer), and
  reports and messages say "FinOps Explorer." GitHub redirects links that use
  the old `FinOps-Explorer-TUI` name. To point an existing clone at the new
  name, run `git remote set-url origin https://github.com/z-larsen/FinOps-Explorer.git`.
- **Internal names follow the Toolkit rename.** The command is
  `Start-FinOpsExplorer` and the runtime folder is `Private/FinOpsExplorer`.
  `Start-FinOpsMultitool` still works but is deprecated. The Parquet reader
  keeps its cache under `FinOpsToolkit\Explorer\parquet` and downloads a new
  copy the first time it runs.
- **Faster Idle VMs scans.** The scan reads Azure Monitor metrics for up to 50
  VMs in one request, grouped by subscription and region, instead of one request
  per VM. The batch read needs Monitoring Reader on the subscription and runs
  only in the Azure public cloud. If a batch is denied, fails, or leaves out a
  VM, Explorer reads those VMs one at a time, so coverage doesn't drop. In
  sovereign clouds, it always reads them one at a time. Scans also hide the web
  request progress bar that flickered over the scan status.
- **Clearer export checks.** Explorer takes an export's dataset type from the
  run's `manifest.json` first, then from the export definition. When an export
  can't supply actual cost, the message now names the reason. See
  [Start with a regular Cost Management export](#start-with-a-regular-cost-management-export).
- **Remembered export locations.** Interactive runs remember where your exports
  live and offer them again for the same cloud, tenant, account, and
  subscriptions. Press Enter to pick the export you used last. A search that
  can't check everything no longer drops locations an earlier search found.
- **Scan one storage account by name.** With more than 100 storage accounts,
  type the name of the one that holds your exports instead of scanning them
  all. Explorer still reads export definitions first.
- **Live API scans with exports.** When you choose a CSV export, the 15 scans it
  supports are selected by default. The other 12, such as budgets and
  commitments, are marked **live API** in the menu; select them to gather that
  context live. The report labels each one.
- **No more guessed export types.** An export found only in storage whose
  folder name doesn't show its type is listed as **type checked when read**,
  not as usage-only.
- **Subscription totals stay in scope.** A report for selected subscriptions
  says it excludes charges that have no subscription ID, without showing their
  count or amount.

## Startup screen

![FinOps Explorer startup with the banner and a prompt to choose between scans and the pre-credit forecast.](docs/images/finops-explorer-startup.png)

## Download

- [Download the source ZIP](https://github.com/z-larsen/FinOps-Explorer/archive/refs/heads/main.zip)
  and extract it into a **new folder**. GitHub normally names that folder
  `FinOps-Explorer-main`.
- Alternatively, clone `https://github.com/z-larsen/FinOps-Explorer.git`.

No GitHub account is required to download the public source. Keep `Public`,
`Private`, and `en-US` together with the root files; do not copy just the public
entry-point script.

## Prerequisites

- **PowerShell 7** (`pwsh`), not Windows PowerShell 5.1. The separate Azure Tool
  Launcher requires **PowerShell 7.4+**.
- PowerShell modules **Az.Accounts**, **Az.ResourceGraph**, and **Az.Storage**,
  installed in the PowerShell 7 environment.
- Azure sign-in and appropriate access to the scope being scanned. Reader is a
  starting point; billing, cost, storage export, and hub data can require
  additional permissions. See the
  [FinOps Explorer documentation](Private/FinOpsExplorer/README.md) for details.
- Optional: **Monitoring Reader** on each subscription lets the Idle VMs scan
  read Azure Monitor metrics in batches of up to 50 VMs in the Azure public
  cloud. Without it, or in a sovereign cloud, the scan reads each VM
  separately, which takes longer.
- Network access to Azure and any data-source/dependency endpoints used by your
  selections. This is not an offline scanner.

Windows is the documented launch path for this distribution. Native Linux and
macOS operation has not been verified for this public snapshot.

## Start FinOps Explorer

Open a fresh PowerShell 7 terminal in the extracted folder. After reviewing and
trusting the downloaded code, unblock the PowerShell files if Windows marked
them as downloaded:

```powershell
Get-ChildItem -LiteralPath . -Recurse -File |
    Where-Object Extension -in '.ps1', '.psm1', '.psd1' |
    Unblock-File
```

Load the public entry point, then call the function:

```powershell
$ErrorActionPreference = 'Stop'
. .\Public\Start-FinOpsExplorer.ps1
Start-FinOpsExplorer
```

Running the public file with `-File` alone only defines the function; it does
**not** open the TUI. Interactive startup handles authentication and lets you
select subscriptions, data sources, and scans. Numbered prompts are used when
the terminal cannot support arrow-key menus. `Start-FinOpsMultitool` still works
but is deprecated. It runs `Start-FinOpsExplorer` and then shows a warning, so
update existing scripts to call `Start-FinOpsExplorer`.

Interactive startup lists the tenants you can reach by name, never by ID, so you
can choose the customer to scan. Type part of a name to narrow the list, then
press Enter. Only the chosen tenant's subscriptions are listed. If a saved
sign-in has expired, or the tenant asks for MFA again, the TUI says so and signs
you in to that tenant again before it reads anything. Numbered prompts and
`-Accessible` take a number or part of a name instead, and unattended runs stay
in the signed-in tenant.

For an unattended run, authenticate separately with the intended Azure identity
first, then use `-NonInteractive` and explicit scope/scan parameters. Do not
assume the current Azure context belongs to the intended tenant.

An explicit `-SubscriptionId` must resolve in that tenant. The tool stops on an
unresolved or mismatched subscription instead of searching other tenants or
widening the scan. To target another tenant, sign in to it first. A valid
subscription selection changes context only in the current PowerShell process.

The root `FinOpsToolkit.psm1` loader is also included for compatibility. Importing
it exports the additional commands packaged in this snapshot, including
commands unrelated to the TUI. The direct entry-point instructions above avoid
importing that broader command surface. Only the FinOps Explorer scan modules are
described as read-only; this is not a blanket statement about every packaged
command.

## Choose your cost data source

The data source controls where supported cost scans read their data. It doesn't
replace Azure sign-in or the permissions needed by other scans.

| Your starting point | Path in this TUI | What to expect |
| --- | --- | --- |
| FinOps hub with Azure Data Explorer or a compatible Microsoft Fabric KQL database | **FinOps Hub**, with the query endpoint and database configured when needed | Cost queries aggregate in the database and return summaries to PowerShell. |
| Recognized FinOps hub with storage only | **FinOps Hub**, using the storage reader when no Kusto provider is selected | Reads supported Hub Parquet or CSV data into local memory. Use this path for small datasets. |
| Regular Cost Management CSV/CSV.gz export in Azure Storage | **Cost Management exports (CSV storage)** or `-DataSource Export` | Discovers selected-scope definitions and export-like storage containers. Reads one chosen export, filters row subscriptions, and labels partial coverage. No Hub required. Needs an actual-cost or FOCUS export. Interactive runs remember the locations they find. |
| Parquet exports or downloaded local files | Not supported by the ordinary CSV export source | Use a compatible FinOps hub for Parquet. `-OutputPath` is a report destination, not an input-file parameter. |
| No hub, or you want to query Cost Management directly | **Cost Management API** or `-DataSource API` | Uses the Cost Management APIs for cost scans. Costs can lag usage, and API throttling can extend the run. |

`-DataSource` accepts `Hub`, `Export`, `API`, and `GraphOnly`. `GraphOnly` excludes
cost-dependent scans, but remaining scans can still call services such as
Azure Monitor, Advisor, and Azure Policy. `Export` reads ActualCost or FOCUS
BilledCost CSV data for cost totals, resource costs, cost by tag, and the months
present in the selected run. Inventory and metrics scans still query Azure.
Scans that need Cost Management or billing APIs, such as budgets, commitments,
anomalies, and contract details, are off by default. Select them to gather that
context live alongside the export; the report labels each one. Export failures
never switch to live costs.
Explorer takes the dataset type from the chosen run's `manifest.json` when it
names one, and otherwise from the export definition. A usage-only or amortized
export is rejected, and the message says why.

The scan menu shows where each scan reads its data:

| Label | Meaning |
|---|---|
| **hub** | Reads the FinOps hub you chose. |
| **hub + live API** | Reads the hub, then calls Azure while the scan runs. With hub storage, Cost Data adds this month's forecast from Cost Management. |
| **export** | Reads the Cost Management export you chose. |
| **live API** | Calls Azure while the scan runs, even when a hub or an export is your cost source. |
| **not available** | The chosen source can't run it, so it starts unchecked. AI Workload Metrics with a Kusto hub is one example. |

With a Kusto hub, only Cost Data, Resource Costs, and Cost by Tag read the hub;
every other scan makes live API calls. Hub storage also supplies Tag Inventory,
Tag Recommendations, and AI Workload Metrics. Loading hub storage runs two
quick Resource Graph queries to count tagged resources, and AI Workload Metrics
runs one to find AI resources. Orphaned Resources still finds orphans live in
Resource Graph, but it reads their costs from the hub. If the hub can't supply
them, it queries Cost Management instead. When selected scans make
live API calls, the menu and the run screen say how many, and how many of those
call Cost Management or billing APIs. Azure limits how often those APIs can be
called, so across many subscriptions those scans take the longest. To finish
sooner, clear scans you don't need or select fewer subscriptions. The report's
**Scan status** table and `ScanSummary.txt` show how long each scan took.
There is no local input-file parameter; `-OutputPath` sets the report destination.

To skip Hub detection and look for ordinary exports directly, run
`Start-FinOpsExplorer -DataSource Export`. Keep the intended tenant and subscriptions
selected. Choose an export from the displayed destinations; unattended mode requires
exactly one candidate. Storage Blob Data Reader or equivalent data access and a
permitted network path are required. The picker discovers subscription exports,
exports at management-group ancestors, and exports at linked billing accounts.
It also discovers likely storage destinations automatically; you don't need to know
a container name. Container metadata is checked before blob-service enumeration,
and unavailable locations produce a summary rather than a warning flood. Use
`-Verbose` for details. CSV parts are loaded into memory, and a part larger than 512 MB uncompressed stops the read; use Kusto for larger datasets.

Interactive runs can remember export locations for the same Azure cloud, tenant,
signed-in account, and set of subscriptions. Press Enter to select the last export
you used. Choose **Search again** if it moved or its run doesn't confirm the cost
type. Explorer searches again if the selection changes or it can't verify the
account or protect the local folder. Unattended runs always search.

Automatic Hub discovery stays within the selected tenant and subscriptions.
If a Hub can't be verified because discovery probes fail, the tool warns and
continues to the API/GraphOnly menu, or defaults to API with `-NonInteractive`.
This also applies when every probe fails. An explicit `-DataSource Hub` never
switches to API automatically. Explicit API and GraphOnly choices skip Hub discovery.

Provider-discovery exceptions for a detected Hub warn and allow its storage
reader to be considered, with the existing size and reachability warnings.
The scan runner keeps the selected storage path without rediscovering a provider.
Explicit Kusto endpoints and failed Kusto cost queries never silently switch sources.

Selected subscriptions with no Hub cost rows for the reporting month, such as
Visual Studio subscriptions billed outside your enrollment or billing account,
don't stop the Hub cost views. Cost totals, resource costs, and cost by tag
report the subscriptions that have rows. The report lists the others as having
no Hub cost data and marks those scans as limited; it never counts them as zero.
The Hub cost views fail only when none of the selected subscriptions has rows,
or when amounts, charge dates, or currencies don't pass validation.

## Run a scan from start to finish

Prepare the session once, follow the path for your data source, and finish with
[Review and share the results](#review-and-share-the-results). These examples
use one subscription so you can check access and data coverage before expanding
the scope. They don't create a hub, configure an export, or change Azure resources.

![Scans running in the terminal with a progress bar, per-scan result counts, and elapsed time for each module.](docs/images/finops-explorer-running-scans.png)

### Prepare your session

1. Complete the [prerequisites](#prerequisites) and open PowerShell 7 in the
    extracted folder. Replace both placeholders with your intended scope.

    ```powershell
    $ErrorActionPreference = 'Stop'
    $tenantId = '<tenant-id>'
    $subscriptionId = '<subscription-id>'
    . .\Public\Start-FinOpsExplorer.ps1
    Connect-AzAccount -Tenant $tenantId -Subscription $subscriptionId
    ```

2. Confirm the signed-in account, tenant, and subscription before continuing.
    Azure permissions and data-source permissions are separate: subscription
    Reader access doesn't grant access to Hub storage or a KQL database.

    ```powershell
    Get-AzContext | Select-Object Account, Tenant, Subscription
    ```

3. Start with a small set of scans. This example combines cost summaries and
    allocation data with resource tags and VM activity.

    ```powershell
    $scanNames = @(
        'Get-CostData',
        'Get-ResourceCosts',
        'Get-TagInventory',
        'Get-CostByTag',
        'Get-IdleVMs'
    )
    ```

The commands below preselect these scans. Review the selection in the menu,
then press Enter to run it. Required dependencies can be added automatically.
For a repeatable run without prompts, add `-NonInteractive` after you've
verified the source and scope. That mode requires an existing Azure session.

### Read a hub in Fabric or Azure Data Explorer

Use this path when a FinOps hub already ingests costs into Azure Data Explorer
(ADX) or a Microsoft Fabric Eventhouse KQL database.

1. Ask the hub owner for the HTTPS query endpoint, database name, and permission
    to query the data. Use database Viewer or equivalent data-read access,
    including any dependent databases. Confirm the endpoint is reachable from
    your machine through the approved network path.
2. Confirm that ingestion has completed for the subscriptions you plan to scan.
    The selected database must expose the FinOps hubs `Costs` function and the
    fields this snapshot queries: `BilledCost`, `BillingCurrency`,
    `ChargePeriodStart`, `SubAccountId`, `SubAccountName`, `ResourceId`,
    `ResourceType`, `x_ResourceGroupName`, and `Tags`. An arbitrary cost table
    isn't automatically compatible. See the
    [Kusto provider](Private/FinOpsExplorer/modules/helpers/Get-FOHubProvider.ps1)
    for the query contract.
3. For Fabric, open the KQL database and copy **Query URI** from **Database
    details**. Don't use the ingestion URI, a workspace sharing link, or a SQL
    endpoint. See [Access an existing KQL database](https://learn.microsoft.com/fabric/real-time-intelligence/access-database-copy-uri).
    For ADX, use the cluster's query URI. Configure Fabric explicitly: automatic
    discovery in this snapshot searches Azure Resource Graph for tagged ADX
    clusters, not Fabric workspaces.
4. In the same PowerShell session, replace the endpoint placeholder and set the
    database name. `Hub` is the default; use the database that exposes `Costs`,
    not the raw `Ingestion` database.

    ```powershell
    $env:FINOPS_HUB_KUSTO_URI = 'https://<your-query-host>'
    $env:FINOPS_HUB_KUSTO_DB = 'Hub'
    Start-FinOpsExplorer -SubscriptionId $subscriptionId -DataSource Hub -Scans $scanNames
    ```

5. Confirm that the console shows **Querying FinOps Hub Kusto database** and the
    intended endpoint and database. After the run, open the generated report and
    check the selected scope, cost period, and scan status.

**Expected result:** Cost Data, Resource Costs, and Cost by Tag use summaries
calculated in Kusto. The raw cost dataset isn't downloaded into PowerShell.
These summaries use `BilledCost` and a window anchored to the latest month in
the database, so check dates rather than assuming the results cover today.
Resource results are limited to the top 500 rows returned by this query path.

Other scans call live Azure APIs, and the scan menu marks them **live API**.
Orphaned Resources reads its orphan costs from the same Kusto database, for the
same month, instead of querying Cost Management for each subscription.
The Kusto cost summary doesn't include a forecast, and the AI Workload Metrics
scan isn't supported on this Kusto path, so it starts unchecked and is marked
**not available**. Use a separate API run when you need those results. A query
failure against the selected Kusto endpoint is reported as a failure, not
silently replaced with API costs.

### Read a storage-only FinOps hub

Use this path for small datasets in an existing FinOps hub that doesn't have a
selected Kusto provider.

1. Confirm Storage Blob Data Reader or equivalent access to the Hub data, along
    with network access to its storage endpoints. The TUI discovers Hub storage
    only in the selected subscriptions. This single-subscription example needs
    the Hub storage account to be discoverable in that subscription.
2. Clear any Kusto override from this PowerShell session, then start a Hub run.

    ```powershell
    Remove-Item Env:\FINOPS_HUB_KUSTO_URI, Env:\FINOPS_HUB_KUSTO_DB -ErrorAction SilentlyContinue
    Start-FinOpsExplorer -SubscriptionId $subscriptionId -DataSource Hub -Scans $scanNames
    ```

3. Check the source shown in the console. **Loading cost data from FinOps Hub
    storage (small-dataset reader)** identifies the storage path. `Hub` doesn't
    force storage: a discovered Kusto provider takes precedence. If no Hub is
    found, stop and check the selected scope; don't broaden a customer scan just
    to locate a storage account. Use an explicit Kusto endpoint or an API run
    when appropriate.
4. Review the file-read messages and resulting cost period. The reader looks
    for current-month Parquet data under `ingestion/Costs/yyyy/MM`. When that
    data isn't available, it can read uncompressed CSV files from the Hub's
    `msexports` container, selecting the newest populated billing period. The
    [storage reader](Private/FinOpsExplorer/modules/helpers/Read-FinOpsHubData.ps1)
    has specific format and folder expectations; it isn't a general file importer.
5. After report generation, review scan status and compare the cost dates and
    currency with the source exports before sharing the report.

**Expected result:** Supported cost scans reuse the Hub rows, aggregated locally.
This path downloads files and loads rows into memory. For large datasets, use
Fabric or ADX to aggregate in the database. Parquet reads also need the verified
reader dependencies; missing dependencies or failed reads require investigation.
For current-month storage data, the tool can request a separate full-month
forecast from Cost Management when access and matching currency allow it.

### Start with a regular Cost Management export

Use this path when Cost Management already writes CSV or CSV.gz exports to
Azure Storage and you don't have a hub. The TUI reads the one export you
choose. It doesn't create or run exports, read downloaded files, or parse
Parquet.

1. Check whether the export already feeds a FinOps hub. If it does, wait for
    ingestion to finish and use the matching Hub walkthrough above.
2. Confirm that the export is a dataset the TUI accepts: **Cost and usage
    details (actual)**, also called ActualCost, or a **FOCUS** export, which
    supplies `BilledCost`. A **usage-only** export leaves out purchases such as
    reservations and Marketplace, so its totals would be understated. An
    **amortized** export spreads purchases instead of showing what was billed.
    The TUI rejects both and says which one it found.
3. Confirm access. Reading the export needs Storage Blob Data Reader or
    equivalent on its storage and a network path to it, such as a firewall rule
    or private endpoint. Discovery summarizes the locations your account can't
    read instead of treating them as missing; use `-Verbose` for details.
4. Start an interactive run so you can choose among exports. An unattended run
    stops when it finds more than one readable export.

    ```powershell
    Start-FinOpsExplorer -SubscriptionId $subscriptionId -DataSource Export -Scans $scanNames
    ```

    With more than 100 storage accounts in the selected subscriptions, the TUI
    asks before scanning them all, because Azure allows 100 container listings
    per 5 minutes in each subscription and region. If you know which storage
    account holds your exports, type its name to scan only that one. Enter Y to
    scan them all, or N to skip the storage scan.

5. Choose the export from the list. Each entry shows its name, format, dataset
    type, and scope, with its storage path below. **Type checked when read**
    means the type comes from the export run when you choose it. The label
    **not readable by this source** marks Parquet and amortized exports. If you've searched before as
    the same account in the same cloud and tenant with the same subscriptions,
    the TUI offers the remembered locations first. Press Enter to use them, or
    enter 2 to search again, which you need when an export moved or is new. If
    one export is marked **last used**, press Enter again to pick it. When a new
    search can't check everything, locations an earlier search found stay in
    the list, marked **from an earlier search**.
6. Read the coverage note after the export loads. It gives the export period and
    how many of your selected subscriptions returned rows. A subscription
    without rows is unverified, not zero cost. Charges with no subscription ID,
    such as purchases or refunds billed outside a subscription, aren't in
    subscription totals, and the note says so without showing amounts.
7. To reconcile the report with your export, compare the same subscription,
    dates, currency, and cost basis. The report covers only the months in the
    export's newest run, and an earlier run might not contain the latest charges.

**Expected result:** Cost Data, Resource Costs, Cost by Tag, and Cost Trend use
only the chosen export's rows for your selected subscriptions. Inventory and
metrics scans, such as Idle VMs, still query Azure. The 11 scans that need
Cost Management or billing APIs, such as Budget Status and Reservation Advice,
are marked **live API** and off by default. Select them in the menu, or name
them in `-Scans`, to run them live. `-Scans All` keeps the export default. The
report marks each live scan, and the cost-source line lists them. If the export
can't be read, the cost scans report an error; the TUI never fills the gap with
live Cost Management costs. CSV parts load into
memory, and Cost Management writes parts up to 1 GB uncompressed. If a part is larger
than 512 MB, the error names it; use a hub with Kusto, a local ftklocal Kusto
emulator, or the Cost Management API for an export that size.

If the message says the export doesn't provide actual cost, it names one of
these reasons:

- **Usage-only.** The export leaves out purchases. Recreate it as **Cost and
  usage details (actual)** or a FOCUS export.
- **Amortized.** The export spreads purchases instead of showing what was
  billed. Recreate it the same way.
- **Type unconfirmed.** Neither the run's `manifest.json` nor an export
  definition names the dataset type. This happens for an export found only in
  storage, or restored from remembered locations, when its newest run has no
  manifest type. Choose **Search again** so the TUI can read its definition, if
  it has one, or use a FOCUS export, which doesn't need one.
- **No cost column.** The CSV has no cost column the reader recognizes.

For a Parquet export or a downloaded file, use a FinOps hub instead, or follow
[Run an API scan](#run-an-api-scan) to assess the same subscription directly.
See the
[documented FinOps hubs ingestion process](https://learn.microsoft.com/cloud-computing/finops/toolkit/hubs/deploy#configure-scopes-to-monitor)
to onboard export data. Renaming a container or adding a Hub tag doesn't
configure that process.

### Run an API scan

Use this path without a Hub, or when you want to query Cost Management directly.

1. Confirm access to Cost Management for the selected subscription, such as
    Cost Management Reader or equivalent permissions. Resource scans also need
    resource read access. Billing structure, commitment utilization, and MACC
    investigations can require separate, agreement-specific billing access.
2. Start the scan with an explicit source and scope.

    ```powershell
    Start-FinOpsExplorer -SubscriptionId $subscriptionId -DataSource API -Scans $scanNames
    ```

3. Review the selected scans, then run them. `API` skips Hub discovery and
    preloading, even if `FINOPS_HUB_KUSTO_URI` is set. The tool reads cost data
    from Cost Management and supporting inventory or metrics from other Azure APIs.
4. Check for failed queries, throttling, and missing forecasts, then review the
    generated report. Cost Management data can lag usage; the console's
    **real-time** label describes a direct API query, not a real-time billing feed.

**Expected result:** An assessment of the data Azure currently makes available
for the selected scope, without deploying ingestion infrastructure. Run time
depends on the selected scans, scope, access, and service throttling.

## Review and share the results

Want to see the output before running anything? [Browse a complete sample export](samples/scan-export)
with the HTML report, per-scan CSVs, and the text summary. That data is synthetic.

Finish every source-specific walkthrough with these checks:

1. When the run finishes, read **Where to start** in the terminal, then open the
  **Report** or **Folder** link. In Windows Terminal and the Visual Studio Code
  terminal, Ctrl+click opens it. The run's folder contains `FinOpsReport.html`,
  one CSV per selected scan, and `ScanSummary.txt`. Failed or empty scans
  include a CSV status record.
2. Open **FinOps story** in the HTML report. Verify the tenant, selected scope,
  primary cost source, and observed cost period. A Hub can contain more
  subscriptions than you selected; don't present this run as a whole-Hub audit.
  **Where to start** links each next step to the scan with the detail.
3. Read **Scan status** before interpreting the largest costs or savings
  estimates. **Data returned** doesn't mean every field is available or that
  the environment is optimized. **Limited data**, **No data**, and **Failed**
  need different follow-up. Missing data isn't zero spend, and a high cost
  alone isn't evidence of waste.
4. Open **KPI reference** to search all 27 catalog entries or filter by
    **Computed**, **Unavailable**, **Not run**, or **Informational**. Expand
    **Calculation and interpretation** for the formula, required inputs, and
    limitations. Computed means a value was derived, not that it meets a
    universal target. Some values are estimates or proxies.
5. Use **Calculation and thresholds** in Unit Economics, Idle VMs, Storage Tier
    Advice, and Budget Status to check the denominator, measurement window, or
    screening criteria. Missing measurements aren't treated as measured zero.
6. Use the category details, per-scan CSVs, and `$FinOpsResults` for follow-up
  analysis. Some HTML sections show only a subset of the returned rows. Check
  currency, period, cost basis, and whether a value is measured or estimated
  before comparing it with another source.
7. Agree on a next action with the workload owner. The scans don't apply the
  recommendations. Review sensitive data before sharing any report and follow
  [Reports and privacy](#reports-and-privacy).

## Use FinOps Explorer with Fabric

If your organization already ingests FinOps data into a Fabric Eventhouse,
the TUI can reuse its compatible KQL database. You don't need to deploy a
separate ADX cluster just for this tool. Fabric and ADX use the same Kusto
query path in this snapshot; choosing Fabric doesn't change the scan formulas.
Queries still consume the chosen platform's resources and require data access.

- **Reuse the cost data you already curate.** Keep ingestion, retention, and
  normalization in the existing pipeline. Use the TUI for a focused working
  session or an assessment alongside your ongoing Fabric and Power BI reporting.
- **Reduce local data processing.** Compared with reading raw exports from Hub
  storage, Kusto calculates subscription totals, resource rankings, and tag
  groupings in the database. Only summaries return to PowerShell, reducing
  raw-file transfer and local memory needs for those scans.
- **Add resource context.** Combine stored costs with the selected Azure
  inventory and metric scans to investigate a workload, tagging gap, or idle
  resource. Stored cost data alone isn't a complete inventory of the environment.
- **Produce a portable assessment.** Share a reviewed HTML report or CSV results
  without building a new dashboard for each investigation. Existing dashboards
  remain the better fit for ongoing reporting and broader historical analysis.

**Fabric ingestion alone isn't enough.** Data held only in a Lakehouse,
Warehouse, OneLake files, or a Power BI semantic model isn't a direct input to
this TUI. It needs a reachable Kusto query endpoint and the expected `Costs`
schema. The tool doesn't create an Eventhouse, transform arbitrary tables, or
set up an ingestion pipeline. See Microsoft's
[Fabric setup for FinOps hubs](https://learn.microsoft.com/cloud-computing/finops/toolkit/hubs/deploy#optional-set-up-microsoft-fabric)
and [FinOps hubs overview](https://learn.microsoft.com/cloud-computing/finops/toolkit/hubs/finops-hubs-overview)
for the upstream architecture and setup requirements.

## Forecast pre-credit cost and workload growth

This standalone copy adds a fiscal-year forecast of Azure spend. It shows
actuals to date plus the rest of the year as a central estimate with a
sensitivity range, and which workloads drove the growth. Amounts are pre-credit
(cost before Azure credits and prepayment), with Marketplace and tax excluded by
default. It reads EA, MCA, and FOCUS actual cost, and joins EA and MCA history
across a migration.

The forecast reads Azure data only. With a live source, the one request that
isn't a plain read asks Cost Management to generate a temporary report. It never
creates exports, changes permissions, or provisions anything.

```powershell
. .\Public\Start-FinOpsForecast.ps1
Start-FinOpsForecast
```

You can also choose **Pre-credit forecast and workload growth** at the first
prompt of `Start-FinOpsExplorer`. Scripted Explorer runs (`-NonInteractive`,
`-Scans`, or `-DataSource`) skip that prompt.

### Guided setup

In a new or empty workspace, guided setup walks you through four steps:

1. **Sign in and choose the tenant by name.** If your saved sign-in has
   expired, you're asked to sign in again. Unless you pass `-WorkspaceName`, the
   forecast then opens a private workspace named for that tenant, so one
   customer's saved forecasts and decisions never mix with another's.
2. **Pick the history.** Choose 3 to 36 months (live reads reach back 12) and
   the month your fiscal year starts.
3. **See how it works.** A screen explains how the forecast is built and ranks
   the ways to read the history by estimated time, fastest first. Press **H** on
   the review page to see it again.
4. **Choose the source.** Setup saves your choices and offers to refresh right
   away. For live reads, it says how many reports the first refresh needs and
   roughly how long they'll take.

The ways to read the history, fastest first:

1. **Exports.** Cost Management actual-cost or FOCUS CSV exports in Azure
   Storage, or a local copy of the export container. Usually minutes, once
   exports already cover the months.
2. **Live, at the billing account.** The forecast asks Cost Management to
   generate ActualCost reports (the Cost Details API) for the one EA or MCA
   billing account that owns all your subscriptions, so one set of weekly
   reports covers every subscription. It needs an EA or MCA billing reader role
   there, and it's offered for more than three subscriptions.
3. **Live, one subscription at a time.** The same reports, one subscription per
   report, and the slowest. On one live tenant, 124 subscriptions over 5 months
   (620 reports) took 9.7 hours, about a minute a report. Leave the window open
   while it runs. Cost Details reads only EA and MCA subscriptions; after a
   refresh, **U** in 1 Source removes the pay-as-you-go and Visual Studio
   subscriptions it turned down.

With no access to any of these, type in monthly totals from invoices. Above 3
months of history, the screen recommends exports if they already cover the
months, then the fastest live read your sign-in can use. See [how long reading
the history takes](docs/forecast.md#how-long-reading-the-history-takes) for the
estimates and ways to speed up a first read.

### Ready and Preliminary forecasts

With 12 or more complete months, the forecast can be **Ready** and saved as a
vintage (a frozen copy). With 3 to 11 months it's **Preliminary**: reported,
with the range running from the lowest to the highest month-to-month change,
but never saved.

By default, a month counts as final from 00:00 UTC on the 5th of the next month,
when a daily cost export writes its last copy. Until then, later refreshes read
it again. If Cost Details can no longer return a month that was read early, the
forecast keeps that copy as provisional and says so.

The forecast asks for a decision whenever the data is ambiguous, records your
answer with a reason, and asks again if the data changes. Press **C** in
**5 Exceptions** to review any month-to-month change yourself, for example
after new reservations. That matters most with 3 months of history, where
nothing is flagged on its own. A forecast is saved only when every required
check passes. Press **H** in **5 Exceptions**, or in the scheduled items in
**4 Assumptions**, for a plain-language explanation of how reviews and
scheduled items work.

It also helps with gaps and commitments:

- A recurring purchase without a scheduled item gets a proposed one. Press
  **A** on its review to add it.
- A reservation or savings plan paid up front within the last year, which would
  bill again before the fiscal year ends if it renews, gets a proposed yearly
  renewal. Cost data doesn't show the term, so the review asks you to check it.
- Cost already billed that the data doesn't include, such as EA charges before
  a move to MCA, can be added as an external actual. It shows on its own line
  and never changes growth.
- A scheduled item that changes nothing, such as one dated in a month that has
  ended, is flagged, and the report shows what each item adds.
- A change between months on different agreements, such as EA and MCA, needs
  a review, because their prices can differ.
- A month whose charges start partway through is flagged, since that's how a
  new agreement looks.
- The report lists what each source's reads returned, and every subscription
  left out of the scope with its reason.
- Marketplace charges get their own section for tracking commitments. They're
  still left out of the forecast by default.

The HTML report looks like the scan report. It opens on an overview written for
executives and finance: the status and what needs attention, a chart of the
fiscal year by month, how the central estimate adds up, what drives it, and
quarter totals. Each section has its own tab with the full tables.

See the [usage guide](docs/forecast.md) and the
[design and integration plan](docs/forecast-design.md).

## Reports and privacy

Scans read Azure data and write **local reports**. By default, each run creates
a private timestamped directory beneath `FinOpsToolkit\Explorer\Reports` in
the current user's local application data directory. It contains CSV results,
an HTML report, and a text summary. The forecast also keeps a private
workspace beneath `FinOpsToolkit\Explorer\Forecast`, named for the tenant unless
you pass a name, with its settings, review decisions, cached history, and saved
forecasts. The temporary download links for live Cost Management reports are
never written to the console, the workspace, or any report.
Interactive export searches save locations under `FinOpsToolkit\Explorer\ExportLocations`,
not cost data, keys, or tokens. Explorer ignores files saved by earlier versions.
Delete the folder to forget all saved locations.

Reports can include tenant/subscription identifiers, resource names, tags,
billing information, and costs. Do not upload reports, credentials, access
tokens, screenshots with sensitive data, or customer information to this
repository or its issues. Keep custom output paths outside Git repositories,
network shares, and OneDrive or other synced folders.

Missing access, incomplete reads, unavailable forecasts, and API throttling can
affect results. Inspect reported errors and scan status before relying on a
result; a preview scan is not a substitute for reviewing Azure's source data.

## Use with Azure Tool Launcher

Download [Azure Tool Launcher](https://github.com/z-larsen/AzureToolLauncher)
and set its local configuration's `FinOpsToolkitRoot` to this extracted folder.
For sibling folders named `AzureToolLauncher` and `FinOps-Explorer`:

```powershell
FinOpsToolkitRoot = '..\FinOps-Explorer'
```

That setting belongs **inside the launcher's PSD1 configuration**, not at a
PowerShell prompt. Use `..\FinOps-Explorer-main` instead if you kept the
ZIP's original folder name. The launcher recognizes the standalone `Public`
and `Private` layout as well as the alternative `src\powershell` source layout.

**FTKLocal is not bundled in this snapshot.** The existing FTKLocal scripts
expect a source installation with `src\powershell`. Keep that installation
configured for FTKLocal, or leave `FTKLocalScript` empty when using only this
standalone preview. Synthetic hub costs do not make other scans offline or
prevent access to real Azure tenant information.

## Scope and validation

This runtime distribution includes a local source-parity check, not an automated
Azure scan test suite or CI setup. See the [detailed documentation](Private/FinOpsExplorer/README.md) for
scan behavior and limitations. Publishing or loading the code does not prove
that every Azure scan works for your identity and data source.

Use a test scope first and review results before wider use. Report reproducible
issues with sanitized details only.

The forecast has its own Pester 6 suite in `Tests/`, using synthetic data only:

```powershell
.\scripts\Invoke-ForecastTests.ps1 -ToolkitRoot '<path-to-finops-toolkit-repository>'
```

It covers export selection and verification, EA-to-MCA joins, the Cost Details
source against a synthetic Cost Management API, the forecast method, review
decisions, workloads, manual inputs, the workspace store, guided setup and its
time estimates, the console screens, end-to-end runs, and read-only safety. It
also covers Explorer's tenant picker and sign-in renewal against stubbed Az
commands. It doesn't test live Azure access.

For the original public packaging, all 79 PowerShell files passed syntax parsing,
the KPI catalog parsed as JSON, and the root module and public entry point loaded
without running scans. The bundled empty Power BI template had its opaque
encrypted `SecurityBindings` entry and corresponding content-type reference
removed; all other template payloads were preserved. The sanitized template
opened successfully in Power BI Desktop with all four report pages present.
These are local packaging checks, not end-to-end Azure scan tests.

The KPI parity update passed syntax parsing for all 80 PowerShell files and
43 existing Toolkit report and unit-cost regression cases against the
standalone runtime on Windows; one Linux-only case was skipped. These cases
use synthetic data and mocked service responses. Browser-event checks covered
KPI search, status filters, source links, keyboard handlers, and narrow layouts;
they don't establish live Azure data access.

The November 2026 updates to the Idle VMs scan, the export reader, and remembered
export locations were checked with unit tests that use synthetic data and mocked
Azure responses, PSScriptAnalyzer, and the parity comparison against a local
Toolkit checkout. Those tests aren't part of this snapshot, and none of these
checks establish live Azure behavior. The batched metrics read applies only to
the Azure public cloud.

The December 2026 updates to Reservation Advice, Anomaly Alerts, hub orphan
costs, scan sources, and run times have unit tests that use synthetic data and
mocked Azure responses. Breaking each change on purpose made a test fail,
PSScriptAnalyzer found nothing, and the hub orphan-cost query matched a local
Kusto hub. Those tests aren't part of this snapshot, and none of these checks
establish live Azure behavior.

The Savings Plans scan has a synthetic check that needs no Azure access:

```powershell
.\scripts\New-SyntheticSavingsPlanReport.ps1 -Open
```

It runs the scan against made-up plans, recommendations, and FOCUS costs for
five subscriptions, in four access cases: Savings plan reader, billing reader,
and a FinOps hub; no hub; no plan access; and a billing reader only. It writes
each case's report and checks every amount against values worked out by hand
in the script, and it exits with code 1 if a check fails. Add
`-KustoUri http://localhost:8082` to run the hub query on a local Kusto
emulator as well. The costs travel inside the query, so nothing is written to
the emulator. Passing these checks doesn't establish live Azure behavior.

### Keep the runtime in parity

The public launchers and shared runtime should match the Toolkit
implementation. Distribution differences are limited to standalone version
loading and report labels, the forecast hook, documentation, and the sanitized
Power BI template. The KPI helper and catalog are copied unchanged; the report
renderer retains four standalone version overlays, and the launcher has one
nine-line hook that offers the forecast. The forecast itself lives in
`Private/FinOpsForecast` and `Public/Start-FinOpsForecast.ps1`, outside the
compared runtime, so a Toolkit sync doesn't touch it.

To compare a future refresh with a local Toolkit source checkout, run:

```powershell
.\scripts\Test-ToolkitParity.ps1 -ToolkitRoot '<path-to-finops-toolkit-repository>'
```

The [parity check](scripts/Test-ToolkitParity.ps1) compares the public launcher
and runtime files without contacting Azure or changing either checkout. It
fails on unexpected file or content differences. Review the source revision
before syncing; a passing comparison doesn't establish live service compatibility.

## License

Distributed under the [MIT License](LICENSE). Original Microsoft copyright and
license notices are preserved.
