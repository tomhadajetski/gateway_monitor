# Power BI Gateway Monitor — Fabric Real-Time Dashboard

Real-time monitoring of 3 VMs running Power BI On-Premises Data Gateway. Tracks VM online status, gateway service health, CPU, and RAM usage via a Fabric Real-Time Dashboard.

## Architecture

```
VM 1 ─┐
VM 2 ─┼─ PowerShell (every 30s) ──► Fabric Eventhouse ──► Real-Time Dashboard
VM 3 ─┘
```

## Setup

### Step 1: Create Fabric Eventhouse

1. Go to **Microsoft Fabric** → your workspace
2. Click **+ New** → **Eventhouse**
3. Name it `GatewayMonitor`
4. Open the Eventhouse and click into the **KQL Database** (auto-created)
5. Open a **KQL queryset** and run the commands in `fabric/create-table.kql` to create the table and ingestion mapping

### Step 2: Get the Ingestion URI

1. In your Eventhouse, go to **Database details**
2. Copy the **Query URI** — it looks like:
   ```
   https://xyz123.z0.kusto.fabric.microsoft.com
   ```
3. The streaming ingestion endpoint is:
   ```
   https://xyz123.z0.kusto.fabric.microsoft.com/v1/rest/ingest/GatewayMonitor/GatewayMetrics?streamFormat=Json
   ```

### Step 3: Deploy Collector to Each VM

1. Copy the `collector/` folder to each VM (e.g., `C:\GatewayMonitor\`)
2. Copy `config.sample.json` to `config.json`
3. Fill in your ingestion URL:
   ```json
   {
       "IngestionUrl": "https://xyz123.z0.kusto.fabric.microsoft.com/v1/rest/ingest/GatewayMonitor/GatewayMetrics?streamFormat=Json",
       "ClusterName": "xyz123",
       "DatabaseName": "GatewayMonitor",
       "TableName": "GatewayMetrics"
   }
   ```
4. Test it manually:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\GatewayMonitor.ps1
   ```
5. Install as a scheduled task (run as Administrator):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\Install-ScheduledTask.ps1
   ```

### Step 4: Create the Real-Time Dashboard

1. In Fabric, click **+ New** → **Real-Time Dashboard**
2. Name it `Gateway Monitor`
3. Add a **data source** pointing to your `GatewayMonitor` KQL database
4. Add tiles using the queries in `fabric/dashboard-queries.kql`:

| Tile | Type | Query | Auto-refresh |
|------|------|-------|-------------|
| VM Status Overview | Table | Tile 1 | 30s |
| VM Online/Offline | Stat cards | Tile 2 | 30s |
| Gateway Service | Stat cards | Tile 3 | 30s |
| CPU Over Time | Line chart | Tile 4 | 30s |
| RAM Over Time | Line chart | Tile 5 | 30s |
| Current CPU | Bar/Gauge | Tile 6 | 30s |
| Current RAM | Bar/Gauge | Tile 7 | 30s |
| Alerts | Table | Tile 8 | 30s |

5. Set each tile's **auto-refresh** to 30 seconds for near real-time updates

### Step 5: Authentication

The streaming ingestion endpoint requires authentication. Options:

Since the VMs are on-premises, authentication uses a **Service Principal** (Entra ID App Registration):

1. Go to **Entra ID** → **App registrations** → **New registration**
   - Name: `GatewayMonitor-Collector`
   - Supported account types: Single tenant
2. Go to **Certificates & secrets** → **New client secret** → copy the value
3. Note down the **Application (client) ID** and your **Tenant ID**
4. In Fabric, open your Eventhouse KQL database → **Permissions** → **Add** → grant the app `Ingestor` role
5. Fill in `config.json` on each VM:
   ```json
   {
       "TenantId": "your-tenant-id",
       "ClientId": "your-app-client-id",
       "ClientSecret": "your-client-secret",
       ...
   }
   ```

The script automatically caches the OAuth token to disk and refreshes it before expiry, so the 30-second collection cycle doesn't re-authenticate every time.

> **Security note**: The `config.json` contains a client secret. Ensure the file is only readable by the SYSTEM account and local admins. The `.tokencache` file is also sensitive — both are excluded from git via `.gitignore`.

## Files

```
collector/
  GatewayMonitor.ps1         # Main collector script (deploy to each VM)
  config.sample.json          # Config template
  Install-ScheduledTask.ps1   # One-time setup to run collector on a schedule

fabric/
  create-table.kql            # KQL commands to create the Eventhouse table
  dashboard-queries.kql       # KQL queries for each dashboard tile
```

## Troubleshooting

- **No data appearing**: Check `error.log` in the collector folder on the VM
- **Gateway shows NotFound**: The service name may differ — run `Get-Service *gateway*` on the VM to find it
- **VM shows Offline**: The 2-minute threshold in the dashboard query can be adjusted
