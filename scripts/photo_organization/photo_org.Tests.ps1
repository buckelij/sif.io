Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw $Message
    }
}

# Substitute only Explorer metadata; directory enumeration and moves remain real.
function New-Object {
    param([string]$ComObject)
    if ($ComObject -ne 'Shell.Application') {
        throw "Unexpected COM object: $ComObject"
    }
    $folder = [pscustomobject]@{ State = $testState }
    $folder | Add-Member ScriptMethod ParseName {
        param($Name)
        $item = [pscustomobject]@{ FileName = $Name; State = $this.State }
        $item | Add-Member ScriptMethod ExtendedProperty {
            param($Property)
            if ($this.State.FailMetadata) {
                throw 'Simulated metadata read failure'
            }
            if ($Property -eq 'System.Photo.DateTaken') {
                return $this.State.Metadata[$this.FileName].Taken
            }
            return $this.State.Metadata[$this.FileName].Created
        }
        return $item
    }
    $shell = [pscustomobject]@{ Folder = $folder }
    $shell | Add-Member ScriptMethod Namespace {
        param($Path)
        return $this.Folder
    }
    return $shell
}

function Convert-ToShellDate {
    param([datetime]$Date)
    return [datetime]::SpecifyKind($Date.ToUniversalTime(), [DateTimeKind]::Unspecified)
}

$testState = @{ FailMetadata = $false; Metadata = @{
    'photo.jpg' = @{ Taken = (Convert-ToShellDate '2024-01-31T23:59:00'); Created = (Convert-ToShellDate '2025-02-01') }
    'video.mov' = @{ Taken = $null; Created = (Convert-ToShellDate '2023-12-31T23:59:00') }
    'missing.png' = @{ Taken = $null; Created = '' }
    'collision.jpg' = @{ Taken = (Convert-ToShellDate '2024-01-01'); Created = $null }
    'blocked.jpg' = @{ Taken = (Convert-ToShellDate '2024-02-01'); Created = $null }
} }
$organizer = Join-Path $PSScriptRoot 'photo_org.ps1'
$root = Join-Path ([System.IO.Path]::GetTempPath()) ('photo-org-test-' + [guid]::NewGuid().ToString('N'))
[void][System.IO.Directory]::CreateDirectory($root)
Push-Location -LiteralPath $root
try {
    foreach ($name in $testState.Metadata.Keys) {
        [System.IO.File]::WriteAllText((Join-Path $root $name), "source:$name")
    }
    $nested = Join-Path $root 'existing'
    [void][System.IO.Directory]::CreateDirectory($nested)
    [System.IO.File]::WriteAllText((Join-Path $nested 'nested.jpg'), 'nested')
    $month = Join-Path $root '2024-01'
    [void][System.IO.Directory]::CreateDirectory($month)
    $collision = Join-Path $month 'collision.jpg'
    [System.IO.File]::WriteAllText($collision, 'existing destination')
    # A file occupying a month folder must also be reported as a conflict.
    [System.IO.File]::WriteAllText((Join-Path $root '2024-02'), 'not a directory')
    $testState.Metadata['2024-02'] = @{ Taken = $null; Created = $null }

    $auditTable = & $organizer -Path $root -Audit | Out-String -Width 240
    Assert-True ($auditTable -match '(?m)^Status\s+Date Taken\s+Media Created\s+Target Directory\s+File\s*$') 'The default output must have one table header.'
    $escapedMonth = [regex]::Escape($month)
    Assert-True ($auditTable -match "(?m)^Dated\s+2024-01-31 23:59\s+2025-02-01 00:00\s+$escapedMonth\s+photo\.jpg\s*$") 'An audit row must show both dates and the full target directory.'
    Assert-True ($auditTable -match '(?m)^MissingDate\s+missing\.png\s*$') 'Entries with no dates must still appear in the table.'

    $audit = @(& $organizer -Path $root -Audit -AsObject)
    Assert-True ($audit.Count -eq 6) 'Audit must scan top-level files only.'
    $photo = $audit | Where-Object { (Split-Path $_.Path -Leaf) -eq 'photo.jpg' }
    Assert-True ($photo.TargetDirectory -eq $month) 'The target directory must be rooted in Path, not the working directory.'
    $missing = $audit | Where-Object { (Split-Path $_.Path -Leaf) -eq 'missing.png' }
    Assert-True ($null -eq $missing.TargetDirectory) 'Missing-date files must have no target directory.'
    Assert-True ($photo.DateSource -eq 'DateTaken' -and (Split-Path (Split-Path $photo.Destination) -Leaf) -eq '2024-01') 'Date Taken must win when both dates exist.'
    $video = $audit | Where-Object { (Split-Path $_.Path -Leaf) -eq 'video.mov' }
    Assert-True ($video.DateSource -eq 'MediaCreated' -and (Split-Path (Split-Path $video.Destination) -Leaf) -eq '2023-12') 'Media Created must be the fallback.'
    Assert-True ($photo.SelectedDate.ToString('yyyy-MM-dd HH:mm') -eq '2024-01-31 23:59') 'Photo timestamps must use Explorer local time at month boundaries.'
    Assert-True ($video.SelectedDate.ToString('yyyy-MM-dd HH:mm') -eq '2023-12-31 23:59') 'Video timestamps must use Explorer local time at month boundaries.'
    Assert-True (@($audit | Where-Object Status -eq 'MissingDate').Count -eq 2) 'Null and empty dates must be reported as missing.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root '2023-12'))) 'Audit must not create folders.'

    $preview = @(& $organizer -Path $root -AsObject)
    Assert-True (@($preview | Where-Object Status -eq 'Planned').Count -eq 2) 'Default must preview moves.'
    Assert-True (@($preview | Where-Object Status -eq 'Conflict').Count -eq 2) 'Both destination file and folder conflicts must be reported.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root '2023-12'))) 'Preview must not create folders.'

    $whatIf = @(& $organizer -Path $root -Apply -WhatIf -AsObject -WarningAction SilentlyContinue)
    Assert-True (@($whatIf | Where-Object Status -eq 'Moved').Count -eq 0) 'WhatIf must not move files.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root '2023-12'))) 'WhatIf must not create folders.'

    $testState.FailMetadata = $true
    $failed = $false
    try {
        & $organizer -Path $root -Audit | Out-Null
    } catch {
        $failed = $true
    }
    Assert-True $failed 'Metadata errors must not become missing dates.'
    $testState.FailMetadata = $false

    $applied = @(& $organizer -Path $root -Apply -AsObject -Confirm:$false -WarningAction SilentlyContinue)
    Assert-True (@($applied | Where-Object Status -eq 'Moved').Count -eq 2) 'Apply must move exactly the planned files.'
    Assert-True ([System.IO.File]::ReadAllText((Join-Path $month 'photo.jpg')) -eq 'source:photo.jpg') 'Moved photo contents must be preserved.'
    Assert-True ([System.IO.File]::ReadAllText((Join-Path (Join-Path $root '2023-12') 'video.mov')) -eq 'source:video.mov') 'Moved video contents must be preserved.'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $root 'photo.jpg'))) 'Moved source must be gone.'
    Assert-True (Test-Path -LiteralPath (Join-Path $root 'missing.png')) 'Missing-date files must remain.'
    Assert-True (Test-Path -LiteralPath (Join-Path $root 'blocked.jpg')) 'Folder-conflict sources must remain.'
    Assert-True (Test-Path -LiteralPath (Join-Path $root 'collision.jpg')) 'Collision sources must remain.'
    Assert-True ([System.IO.File]::ReadAllText($collision) -eq 'existing destination') 'Existing destinations must never be overwritten.'
    Assert-True (Test-Path -LiteralPath (Join-Path $nested 'nested.jpg')) 'Nested files must remain untouched.'
    Write-Output 'All photo organizer script tests passed.'
} finally {
    Pop-Location
    # Delete only this test's uniquely named fixture directory.
    [System.IO.Directory]::Delete($root, $true)
}
