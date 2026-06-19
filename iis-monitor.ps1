[CmdletBinding()]
param(
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$LogPath = 'C:\Logs\iis-monitor.log'
$IntervalSeconds = 60
$EventWindowMinutes = 10

$script:StopMonitoring = $false
$script:InitialPoolStates = @{}
$script:RollbackPerformed = $false
$script:ExitEventSubscriber = $null
$script:CancelHandler = $null

function Write-Log {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $entry = "[$timestamp] $Message"

    try {
        $logDirectory = Split-Path -Path $LogPath -Parent
        if (-not (Test-Path -Path $logDirectory)) {
            New-Item -Path $logDirectory -ItemType Directory -Force | Out-Null
        }
        Add-Content -Path $LogPath -Value $entry
    }
    catch {
        Write-Warning "Failed to write log entry: $entry. Error: $($_.Exception.Message)"
    }

    Write-Host $entry
}

function Get-AppPoolsSafe {
    try {
        return Get-ChildItem IIS:\AppPools
    }
    catch {
        Write-Log "ERROR: Failed to enumerate IIS application pools. $_"
        return @()
    }
}

function Get-PoolStateSafe {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PoolName
    )

    try {
        $poolItem = Get-Item -Path "IIS:\AppPools\$PoolName"
        return [string]$poolItem.state
    }
    catch {
        Write-Log "ERROR: Failed to get state for pool '$PoolName'. $_"
        return $null
    }
}

function Capture-RecentEventLogErrors {
    param(
        [Parameter(Mandatory = $true)]
        [string]$PoolName
    )

    $startTime = (Get-Date).AddMinutes(-$EventWindowMinutes)

    try {
        $events = Get-WinEvent -FilterHashtable @{
            LogName   = 'Application'
            Level     = 2
            StartTime = $startTime
        } -ErrorAction Stop

        if (-not $events) {
            Write-Log "No Application log errors found in the last $EventWindowMinutes minutes for pool '$PoolName'."
            return
        }

        Write-Log "Captured $($events.Count) Application log error event(s) from the last $EventWindowMinutes minutes for pool '$PoolName'."
        foreach ($event in $events) {
            $provider = if ($event.ProviderName) { $event.ProviderName } else { 'UnknownProvider' }
            $summary = "EventId=$($event.Id); Provider=$provider; TimeCreated=$($event.TimeCreated); Message=$($event.Message -replace '[\r\n]+',' ' )"
            Write-Log "EVENT: $summary"
        }
    }
    catch {
        Write-Log "ERROR: Failed to capture recent event log errors for pool '$PoolName'. $_"
    }
}

function Restore-PoolStates {
    if ($script:RollbackPerformed) {
        Write-Log 'Rollback already performed. Skipping duplicate rollback request.'
        return
    }

    $script:RollbackPerformed = $true
    Write-Log 'Rollback initiated: restoring IIS application pools to their initial states.'

    foreach ($poolName in $script:InitialPoolStates.Keys) {
        $initialState = $script:InitialPoolStates[$poolName]

        try {
            $currentState = Get-PoolStateSafe -PoolName $poolName
            if (-not $currentState) {
                continue
            }

            if ($initialState -eq 'Started') {
                if ($currentState -eq 'Started') {
                    Write-Log "Rollback idempotency check: pool '$poolName' already Started; no action needed."
                }
                elseif ($DryRun) {
                    Write-Log "DRYRUN: Would start pool '$poolName' to restore initial state (current=$currentState, initial=$initialState)."
                }
                else {
                    Start-WebAppPool -Name $poolName -ErrorAction Stop
                    Write-Log "Rollback action: started pool '$poolName' (restored to initial state)."
                }
            }
            elseif ($initialState -eq 'Stopped') {
                if ($currentState -eq 'Stopped') {
                    Write-Log "Rollback idempotency check: pool '$poolName' already Stopped; no action needed."
                }
                elseif ($DryRun) {
                    Write-Log "DRYRUN: Would stop pool '$poolName' to restore initial state (current=$currentState, initial=$initialState)."
                }
                else {
                    Stop-WebAppPool -Name $poolName -ErrorAction Stop
                    Write-Log "Rollback action: stopped pool '$poolName' (restored to initial state)."
                }
            }
            else {
                Write-Log "Rollback note: pool '$poolName' initial state '$initialState' is not explicitly handled."
            }
        }
        catch {
            Write-Log "ERROR: Rollback failed for pool '$poolName'. $_"
        }
    }

    Write-Log 'Rollback processing complete.'
}

function Request-StopMonitoring {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Reason
    )

    if (-not $script:StopMonitoring) {
        $script:StopMonitoring = $true
        Write-Log "Stop requested: $Reason"
    }
}

function Invoke-Rollback {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Reason
    )

    Request-StopMonitoring -Reason $Reason
    Restore-PoolStates
}

function Register-CtrlCHandler {
    try {
        $script:CancelHandler = [ConsoleCancelEventHandler]{
            param($sender, $eventArgs)
            $eventArgs.Cancel = $true
            Request-StopMonitoring -Reason 'Ctrl+C received.'
        }
        [Console]::CancelKeyPress += $script:CancelHandler
        Write-Log 'Ctrl+C handler registered.'
    }
    catch {
        Write-Log "ERROR: Failed to register Ctrl+C handler. $_"
    }
}

function Unregister-CtrlCHandler {
    try {
        if ($script:CancelHandler) {
            [Console]::CancelKeyPress -= $script:CancelHandler
            $script:CancelHandler = $null
            Write-Log 'Ctrl+C handler unregistered.'
        }
    }
    catch {
        Write-Log "ERROR: Failed to unregister Ctrl+C handler. $_"
    }
}

try {
    Import-Module WebAdministration -ErrorAction Stop
    Write-Log 'WebAdministration module imported successfully.'
}
catch {
    Write-Log "ERROR: Unable to import WebAdministration module. $_"
    throw
}

$pools = Get-AppPoolsSafe
foreach ($pool in $pools) {
    $poolName = [string]$pool.Name
    $initialState = Get-PoolStateSafe -PoolName $poolName
    if ($initialState) {
        $script:InitialPoolStates[$poolName] = $initialState
    }
}

Write-Log "Captured initial state for $($script:InitialPoolStates.Count) application pool(s)."

$script:ExitEventSubscriber = Register-EngineEvent -SourceIdentifier PowerShell.Exiting -Action {
    Invoke-Rollback -Reason 'PowerShell.Exiting event received.'
}

Write-Log "IIS monitor started. Interval=$IntervalSeconds seconds. DryRun=$DryRun"

Register-CtrlCHandler

try {
    while (-not $script:StopMonitoring) {
        $currentPools = Get-AppPoolsSafe

        foreach ($pool in $currentPools) {
            $poolName = [string]$pool.Name

            try {
                $state = Get-PoolStateSafe -PoolName $poolName
                if (-not $state) {
                    continue
                }

                if ($state -eq 'Stopped') {
                    Write-Log "Detected stopped pool '$poolName'."
                    Capture-RecentEventLogErrors -PoolName $poolName

                    if ($DryRun) {
                        Write-Log "DRYRUN: Would restart stopped pool '$poolName'."
                        continue
                    }

                    # Idempotency check before attempting restart.
                    $stateBeforeRestart = Get-PoolStateSafe -PoolName $poolName
                    if ($stateBeforeRestart -eq 'Started') {
                        Write-Log "Idempotency check: pool '$poolName' already running; skipping restart."
                        continue
                    }

                    try {
                        Start-WebAppPool -Name $poolName -ErrorAction Stop
                        Write-Log "Restart action: started previously stopped pool '$poolName'."
                    }
                    catch {
                        Write-Log "ERROR: Failed to start pool '$poolName'. $_"
                    }
                }
            }
            catch {
                Write-Log "ERROR: Pool monitoring failure for '$poolName'. $_"
            }
        }

        if (-not $script:StopMonitoring) {
            Start-Sleep -Seconds $IntervalSeconds
        }
    }
}
finally {
    Write-Log 'Monitoring loop exiting.'

    Invoke-Rollback -Reason 'Final cleanup executing.'

    if ($script:ExitEventSubscriber) {
        try {
            Unregister-Event -SourceIdentifier PowerShell.Exiting -ErrorAction Stop
        }
        catch {
            Write-Log "ERROR: Failed to unregister PowerShell.Exiting event. $_"
        }

        try {
            Remove-Job -Id $script:ExitEventSubscriber.Id -Force -ErrorAction Stop
        }
        catch {
            Write-Log "ERROR: Failed to remove event job. $_"
        }
    }

    Unregister-CtrlCHandler
    Write-Log 'IIS monitor stopped cleanly.'
}
