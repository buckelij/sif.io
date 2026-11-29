# Photo organizer

## Windows: use Explorer metadata

`photo_org.ps1` reads the same Windows property handlers as Explorer:

- **Date Taken**: `System.Photo.DateTaken` (preferred).
- **Media Created**: `System.Media.DateEncoded` (fallback).

It scans **top-level files only**, including hidden files. Go remains available,
but this script avoids maintaining separate image and video metadata parsers.
Windows PowerShell 5.1 or PowerShell on Windows is required.

The [batch launcher](./photo_org.bat) targets `D:\OneDrive\Pictures` and runs
Windows PowerShell without loading a profile. It sets `RemoteSigned` for that
process only (Group Policy still applies). From Command Prompt or PowerShell:

```bat
.\photo_org.bat
.\photo_org.bat -Audit
.\photo_org.bat -Apply -WhatIf
```

With no arguments, the launcher previews the sort. The console table shows the
status, both Explorer dates, the full target directory, and the filename. Pass
`-Apply` without `-WhatIf` only when you're ready to move files.

The launcher locates the PowerShell script next to itself, so it can be invoked
by its full path from any working directory. When invoking the PowerShell
script directly, use its full path and an absolute `-Path` for the same behavior;
a relative `-Path` is resolved against your current working directory.

### Audit without moving anything

```powershell
# Use -AsObject to filter or export results instead of displaying the table.
$report = .\photo_org.ps1 -Path 'D:\OneDrive\Pictures' -Audit -AsObject
$report | Group-Object Status | Select-Object Name, Count

# Files missing BOTH properties (neither can be used to sort).
$report | Where-Object { $null -eq $_.SelectedDate } |
    Select-Object Path, DateTaken, MediaCreated

# Files missing either individual property.
$report | Where-Object { $null -eq $_.DateTaken } | Select-Object Path
$report | Where-Object { $null -eq $_.MediaCreated } | Select-Object Path

$report | Export-Csv -LiteralPath '.\photo-dates.csv' -NoTypeInformation -Encoding UTF8
```

A photo lacking Media Created, or a video lacking Date Taken, is normal; only
missing **both** prevents sorting. Errors reading metadata terminate the script
rather than being reported as missing dates. A blank property means Windows did
not expose that value, not necessarily that no metadata exists inside the file.
Support depends on installed property handlers/codecs. OneDrive placeholders may
require downloading content to obtain metadata.

### Preview, then explicitly apply

```powershell
# Default: report proposed YYYY-MM destinations; no filesystem changes.
.\photo_org.ps1 -Path 'D:\OneDrive\Pictures'

# Exercise the apply path without making changes.
.\photo_org.ps1 -Path 'D:\OneDrive\Pictures' -Apply -WhatIf

# Only after reviewing the preview and ensuring you have a backup.
.\photo_org.ps1 -Path 'D:\OneDrive\Pictures' -Apply
```

Files with neither date stay in place (`MissingDate`). Existing destination
items are never overwritten or renamed (`Conflict`). Moves preserve filenames.
Missing `YYYY-MM` target directories are created only during `-Apply`, never
during preview, audit, or `-WhatIf`. Existing month directories are reused;
other named folders and their contents are not scanned or changed.
Property timestamps are converted from UTC to local time to match Explorer's
display, including at month boundaries. There is no fallback to filesystem
creation/modification dates. Media Created
is an encoding date, so re-encoded videos may not reflect the original capture
date. Check dates near month boundaries before applying.

An apply run is not transactional: a later error stops the run but does not
undo earlier moves. Moving OneDrive files changes their synchronized locations.
Do not run multiple organizers against the same directory concurrently.

### Validate

```powershell
.\photo_org.Tests.ps1
go test ./...
```

The script tests use mocked Explorer properties and real temporary files; they
do not read or move your picture library.
