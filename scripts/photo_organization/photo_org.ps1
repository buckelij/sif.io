[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true)]
    [string]$Path,

    [switch]$Audit,

    [switch]$Apply,

    [switch]$AsObject
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($env:OS -ne 'Windows_NT') {
    throw 'This script requires Windows Explorer property handlers.'
}
if ($Audit -and $Apply) {
    throw 'Use either -Audit or -Apply, not both.'
}

$root = Get-Item -LiteralPath $Path -Force
if (-not $root.PSIsContainer -or $root.PSProvider.Name -ne 'FileSystem') {
    throw 'Path must be a filesystem directory.'
}

$shell = New-Object -ComObject Shell.Application
$folder = $shell.Namespace($root.FullName)
if ($null -eq $folder) {
    throw "Explorer could not open '$($root.FullName)'."
}

# Snapshot before creating folders or moving files; never recurse.
$files = @(Get-ChildItem -LiteralPath $root.FullName -File -Force)
if (-not $AsObject) {
    $report = [System.Collections.Generic.List[object]]::new()
}
foreach ($file in $files) {
    $item = $folder.ParseName($file.Name)
    if ($null -eq $item) {
        throw "Explorer could not resolve '$($file.FullName)'."
    }

    $dates = @{}
    foreach ($property in 'System.Photo.DateTaken', 'System.Media.DateEncoded') {
        $value = $item.ExtendedProperty($property)
        if ($null -eq $value -or ($value -is [string] -and $value.Length -eq 0)) {
            $dates[$property] = $null
        } elseif ($value -is [datetime]) {
            # COM dates lose their UTC kind; restore it before matching Explorer's local display.
            if ($value.Kind -eq [DateTimeKind]::Unspecified) {
                $value = [datetime]::SpecifyKind($value, [DateTimeKind]::Utc)
            }
            $dates[$property] = $value.ToLocalTime()
        } else {
            throw "Explorer returned an unexpected date type for '$property' on '$($file.FullName)'."
        }
    }

    $taken = $dates['System.Photo.DateTaken']
    $created = $dates['System.Media.DateEncoded']
    $date = $null
    $dateSource = $null
    if ($null -ne $taken) {
        $date = $taken
        $dateSource = 'DateTaken'
    } elseif ($null -ne $created) {
        $date = $created
        $dateSource = 'MediaCreated'
    }

    $destinationDirectory = $null
    $destination = $null
    $status = 'MissingDate'
    if ($null -ne $date) {
        $month = $date.ToString('yyyy-MM', [System.Globalization.CultureInfo]::InvariantCulture)
        $destinationDirectory = Join-Path $root.FullName $month
        $destination = Join-Path $destinationDirectory $file.Name
        $status = 'Dated'
        if (-not $Audit) {
            $directoryConflict = (Test-Path -LiteralPath $destinationDirectory) -and
                -not (Test-Path -LiteralPath $destinationDirectory -PathType Container)
            if ($directoryConflict -or (Test-Path -LiteralPath $destination)) {
                $status = 'Conflict'
                if ($Apply) {
                    Write-Warning "Leaving '$($file.FullName)' untouched: destination '$destination' conflicts with an existing item."
                }
            } else {
                $status = 'Planned'
                if ($Apply -and $PSCmdlet.ShouldProcess($file.FullName, "Move to '$destination'")) {
                    [void][System.IO.Directory]::CreateDirectory($destinationDirectory)
                    # The two-argument overload refuses to overwrite, including a race after the check.
                    [System.IO.File]::Move($file.FullName, $destination)
                    $status = 'Moved'
                }
            }
        }
    }

    $result = [pscustomobject]@{
        Path = $file.FullName
        DateTaken = $taken
        MediaCreated = $created
        SelectedDate = $date
        DateSource = $dateSource
        TargetDirectory = $destinationDirectory
        Destination = $destination
        Status = $status
    }
    if ($AsObject) {
        $result
    } else {
        $report.Add($result)
    }
}

if (-not $AsObject) {
    $columns = @(
        'Status'
        @{ Label = 'Date Taken'; Expression = 'DateTaken'; FormatString = 'yyyy-MM-dd HH:mm' }
        @{ Label = 'Media Created'; Expression = 'MediaCreated'; FormatString = 'yyyy-MM-dd HH:mm' }
        @{ Label = 'Target Directory'; Expression = 'TargetDirectory' }
        @{ Label = 'File'; Expression = { Split-Path $_.Path -Leaf } }
    )
    $report | Format-Table -Property $columns -AutoSize -Wrap
}
