param(
    [switch]$Watch
)

$ErrorActionPreference = 'Stop'
$RepositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$LabPath = Join-Path $RepositoryRoot 'LAB'
$LogPath = Join-Path (Join-Path $RepositoryRoot '.git') 'auto-push.log'
$MutexName = 'Local\CSA0904JavaAutoPush'

function Write-Log {
    param([string]$Message)
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Add-Content -LiteralPath $LogPath -Value $line
}

function Invoke-Git {
    param([string[]]$Arguments)
    $output = & git -C $RepositoryRoot @Arguments 2>&1
    $exitCode = $LASTEXITCODE
    if ($output) {
        Write-Log (($output | Out-String).Trim())
    }
    return $exitCode
}

function Sync-JavaFilesToLab {
    if (-not (Test-Path -LiteralPath $LabPath -PathType Container)) {
        New-Item -ItemType Directory -Path $LabPath -Force | Out-Null
    }

    $copiedCount = 0
    $javaFiles = Get-ChildItem -LiteralPath $RepositoryRoot -Filter '*.java' -File -Recurse -Force
    foreach ($javaFile in $javaFiles) {
        $relativePath = $javaFile.FullName.Substring($RepositoryRoot.Length).TrimStart('\')
        $pathSegments = $relativePath -split '[\\/]'
        if ($pathSegments[0] -ieq 'LAB' -or $pathSegments -contains '.git') {
            continue
        }

        $destination = Join-Path $LabPath $relativePath
        $destinationDirectory = Split-Path -Parent $destination
        if (-not (Test-Path -LiteralPath $destinationDirectory -PathType Container)) {
            New-Item -ItemType Directory -Path $destinationDirectory -Force | Out-Null
        }

        $needsCopy = $true
        if (Test-Path -LiteralPath $destination -PathType Leaf) {
            $existingFile = Get-Item -LiteralPath $destination
            $needsCopy = $javaFile.Length -ne $existingFile.Length -or
                $javaFile.LastWriteTimeUtc -ne $existingFile.LastWriteTimeUtc
        }

        if ($needsCopy) {
            Copy-Item -LiteralPath $javaFile.FullName -Destination $destination -Force
            $copiedCount++
        }
    }

    if ($copiedCount -gt 0) {
        Write-Log ('Copied {0} Java file(s) into LAB.' -f $copiedCount)
    }
}

function Sync-JavaChanges {
    $mutex = New-Object System.Threading.Mutex($false, $MutexName)
    if (-not $mutex.WaitOne([TimeSpan]::FromSeconds(30))) {
        Write-Log 'Could not acquire sync lock; will retry after the next file change.'
        return
    }

    try {
        Sync-JavaFilesToLab

        if ((Invoke-Git @('add', '--all', '--', '*.java')) -ne 0) {
            Write-Log 'ERROR: Could not stage Java source changes.'
            return
        }

        & git -C $RepositoryRoot diff --cached --quiet -- '*.java'
        if ($LASTEXITCODE -eq 1) {
            $commitOutput = & git -C $RepositoryRoot commit --only -m 'Auto-sync Java changes' -m 'Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>' -- '*.java' 2>&1
            if ($LASTEXITCODE -ne 0) {
                Write-Log ('ERROR: Could not commit Java changes. {0}' -f (($commitOutput | Out-String).Trim()))
                return
            }
            Write-Log (($commitOutput | Out-String).Trim())
        }
        elseif ($LASTEXITCODE -ne 0) {
            Write-Log 'ERROR: Could not check staged Java changes.'
            return
        }

        $aheadOutput = & git -C $RepositoryRoot rev-list --count origin/main..HEAD
        if ($LASTEXITCODE -ne 0) {
            Write-Log 'ERROR: Could not check whether local commits need pushing.'
            return
        }
        $ahead = [int]$aheadOutput
        if ($ahead -gt 0) {
            $pushOutput = & git -C $RepositoryRoot push origin main 2>&1
            if ($LASTEXITCODE -ne 0) {
                Write-Log ('ERROR: Push failed; local commit is retained for retry. {0}' -f (($pushOutput | Out-String).Trim()))
                return
            }
            Write-Log (($pushOutput | Out-String).Trim())
        }
    }
    catch {
        Write-Log ('ERROR: {0}' -f $_.Exception.Message)
    }
    finally {
        $mutex.ReleaseMutex()
        $mutex.Dispose()
    }
}

if (-not $Watch) {
    Sync-JavaChanges
    exit
}

$watcher = New-Object System.IO.FileSystemWatcher
$watcher.Path = $RepositoryRoot
$watcher.Filter = '*.java'
$watcher.IncludeSubdirectories = $true
$watcher.NotifyFilter = [System.IO.NotifyFilters]::FileName -bor [System.IO.NotifyFilters]::LastWrite -bor [System.IO.NotifyFilters]::CreationTime
$watcher.EnableRaisingEvents = $true
$sourceIds = @('JavaAutoPush.Changed', 'JavaAutoPush.Created', 'JavaAutoPush.Deleted', 'JavaAutoPush.Renamed')

try {
    Register-ObjectEvent $watcher Changed -SourceIdentifier $sourceIds[0] | Out-Null
    Register-ObjectEvent $watcher Created -SourceIdentifier $sourceIds[1] | Out-Null
    Register-ObjectEvent $watcher Deleted -SourceIdentifier $sourceIds[2] | Out-Null
    Register-ObjectEvent $watcher Renamed -SourceIdentifier $sourceIds[3] | Out-Null
    Write-Log 'Started watching Java files for changes.'

    $lastChange = $null
    $nextRetry = (Get-Date).AddMinutes(1)
    while ($true) {
        $event = Wait-Event -Timeout 1
        if ($event) {
            Remove-Event -EventIdentifier $event.EventIdentifier
            $lastChange = Get-Date
        }
        if ($lastChange -and ((Get-Date) - $lastChange).TotalSeconds -ge 2) {
            Sync-JavaChanges
            $lastChange = $null
            $nextRetry = (Get-Date).AddMinutes(1)
        }
        elseif ((Get-Date) -ge $nextRetry) {
            Sync-JavaChanges
            $nextRetry = (Get-Date).AddMinutes(1)
        }
    }
}
finally {
    $watcher.EnableRaisingEvents = $false
    $watcher.Dispose()
    foreach ($sourceId in $sourceIds) {
        Unregister-Event -SourceIdentifier $sourceId -ErrorAction SilentlyContinue
        Get-Event -SourceIdentifier $sourceId -ErrorAction SilentlyContinue | Remove-Event -ErrorAction SilentlyContinue
    }
}
