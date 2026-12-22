<#
  Driver Tool 1.6
  A small window that lists every device on this PC with its current driver,
  asks Windows Update for available driver updates, and installs only the ones
  you pick. It also writes an HTML report and gives the official vendor pages
  for hardware whose real driver does not come from Windows Update.

  Modes:
    -Mode Gui     (default) the window
    -Mode Worker  background scan / backup / install, writes a JSON result file

  Windows 10 / 11, Windows PowerShell 5.1. No external modules, no installers.
#>

[CmdletBinding()]
param(
    [ValidateSet('','Gui','Worker','Launch','Build')]
    [string]$Mode = '',

    [ValidateSet('','Search','Install','Backup','DeviceFix','UpdateCheck')]
    [string]$WorkerTask = '',

    [string]$OutFile = '',
    [string]$PickFile = ''
)

# The window, the watchdog and the background workers are all this one program.
# When it runs as a compiled exe, the script is inside the exe, so a child
# process is the exe itself. Environment variables carry the mode, because a
# compiled exe and a .ps1 do not take arguments the same way.
if (-not $Mode) {
    if ($env:DRIVERTOOL_MODE) { $Mode = [string]$env:DRIVERTOOL_MODE } else { $Mode = 'Gui' }
}
if (-not $WorkerTask) {
    if ($env:DRIVERTOOL_TASK) { $WorkerTask = [string]$env:DRIVERTOOL_TASK } else { $WorkerTask = 'Search' }
}
if (-not $OutFile -and $env:DRIVERTOOL_OUT) { $OutFile = [string]$env:DRIVERTOOL_OUT }
if (-not $PickFile -and $env:DRIVERTOOL_PICK) { $PickFile = [string]$env:DRIVERTOOL_PICK }

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'

$ScriptVersion = '1.6'
$StartedAt     = Get-Date
$Stamp         = $StartedAt.ToString('yyyy-MM-dd_HH-mm-ss')

$script:LogLines = New-Object System.Collections.ArrayList
$script:Warnings = New-Object System.Collections.ArrayList
$script:LogPath = ''
$script:LogRole = 'gui'

function Get-LogPath {
    $candidates = New-Object System.Collections.ArrayList

    $toolDir = ''
    try { $toolDir = Split-Path -Parent (Get-WorkerScript) } catch { $toolDir = '' }
    if ($toolDir) { $null = $candidates.Add((Join-Path $toolDir 'DriverTool.log')) }

    $local = ''
    try { $local = [string]$env:LOCALAPPDATA } catch { $local = '' }
    if ($local) { $null = $candidates.Add((Join-Path (Join-Path $local 'DriverTool') 'DriverTool.log')) }

    $temp = ''
    try { $temp = [string]$env:TEMP } catch { $temp = '' }
    if ($temp) { $null = $candidates.Add((Join-Path $temp 'DriverTool.log')) }

    foreach ($c in $candidates) {
        try {
            $dir = Split-Path -Parent $c
            if ($dir -and -not (Test-Path -LiteralPath $dir)) {
                $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
            }
            [System.IO.File]::AppendAllText($c, '', (New-Object System.Text.UTF8Encoding($false)))
            return $c
        } catch { continue }
    }
    return ''
}

function Invoke-LogRotation {
    param([string]$Path)
    try {
        if (-not $Path) { return }
        if (-not (Test-Path -LiteralPath $Path)) { return }
        $len = 0
        try { $len = (Get-Item -LiteralPath $Path).Length } catch { $len = 0 }
        if ($len -lt 524288) { return }

        $dir = Split-Path -Parent $Path
        $name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
        $ext = [System.IO.Path]::GetExtension($Path)
        $old = Join-Path $dir ($name + '.1' + $ext)

        if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue }
        Move-Item -LiteralPath $Path -Destination $old -Force -ErrorAction SilentlyContinue
    } catch { }
}

function Write-LogFile {
    param([string]$Text)

    $path = [string]$script:LogPath
    if (-not $path) { return }

    $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  [' + [string]$script:LogRole + '] ' + $Text + "`r`n"

    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        $mutex = $null
        $got = $false
        try {
            $mutex = New-Object System.Threading.Mutex($false, 'Local\DriverToolLogWrite')
            try { $got = $mutex.WaitOne(1500) } catch { $got = $false }
            [System.IO.File]::AppendAllText($path, $line, (New-Object System.Text.UTF8Encoding($false)))
            return
        } catch {
            Start-Sleep -Milliseconds 120
        } finally {
            if ($got) { try { $mutex.ReleaseMutex() } catch { } }
            if ($mutex) { try { $mutex.Dispose() } catch { } }
        }
    }
}

function Initialize-Log {
    param([string]$Role, [switch]$Rotate)

    $script:LogRole = $Role
    $p = Get-LogPath
    $script:LogPath = $p
    if (-not $p) { return }
    if ($Rotate) { Invoke-LogRotation -Path $p }
}

function Log-Line {
    param([string]$Text)
    $null = $script:LogLines.Add((Get-Date).ToString('HH:mm:ss') + '  ' + $Text)
    Write-LogFile $Text
}

function Ok-Line {
    param([string]$Text)
    Log-Line ('OK   ' + $Text)
}

function Warn-Line {
    param([string]$Text)
    $null = $script:Warnings.Add($Text)
    Log-Line ('WARN ' + $Text)
}

function Fmt-Date {
    param([object]$Value)
    if ($null -eq $Value) { return '' }
    try { return ([datetime]$Value).ToString('yyyy-MM-dd') } catch { return [string]$Value }
}

function Test-Admin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $pr = New-Object Security.Principal.WindowsPrincipal($id)
        return $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-FourPartVersion {
    param([string]$Text)
    $v = ''
    if ($Text) { $v = ([string]$Text).Trim() }
    $v = $v -replace '^[vV]', ''
    if ($v -notmatch '^\d+(\.\d+){1,3}$') { $v = '1.0' }
    $out = $v
    while ((($out -split '\.').Count) -lt 4) { $out = $out + '.0' }
    return $out
}

function Get-ChecksumForFile {
    param([string[]]$Lines, [string]$Name)
    if (-not $Name) { return '' }
    foreach ($line in $Lines) {
        $text = [string]$line
        if (-not $text) { continue }
        $hex = [regex]::Match($text, '[0-9a-fA-F]{64}')
        if (-not $hex.Success) { continue }
        $rest = $text.Replace($hex.Value, ' ').Trim().TrimStart('*').Trim()
        if ($rest -and ((Split-Path -Leaf $rest) -eq $Name)) { return $hex.Value.ToLowerInvariant() }
    }
    return ''
}

function Get-AppIconPath {
    $base = ''
    try { if ($PSCommandPath) { $base = Split-Path -Parent $PSCommandPath } } catch { $base = '' }
    if (-not $base) {
        try { $base = Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) } catch { $base = '' }
    }
    if (-not $base) { return '' }
    $p = Join-Path $base 'DriverTool.ico'
    if (Test-Path -LiteralPath $p) { return $p }
    return ''
}

function Get-OutDir {
    $desktop = ''
    try { $desktop = [Environment]::GetFolderPath('Desktop') } catch { }
    if ($desktop -and (Test-Path -LiteralPath $desktop)) { return $desktop }
    if ($PSCommandPath) { return (Split-Path -Parent $PSCommandPath) }
    return (Get-Location).Path
}

function Get-SelfPath {
    # The .ps1 when this runs as a script, the .exe when it was compiled.
    if ($PSCommandPath -and ($PSCommandPath -like '*.ps1')) { return $PSCommandPath }
    try {
        $exe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ($exe) { return [string]$exe }
    } catch { }
    return ''
}

function Get-WorkerScript {
    $self = Get-SelfPath
    if ($self) { return $self }
    return (Join-Path (Get-Location).Path 'DriverTool.ps1')
}

function Get-WorkerLaunch {
    param([string]$Task, [string]$OutPath, [string]$PicksPath)

    $self = Get-SelfPath
    $envs = @{}
    $envs['DRIVERTOOL_MODE'] = 'Worker'
    $envs['DRIVERTOOL_TASK'] = $Task
    if ($OutPath) { $envs['DRIVERTOOL_OUT'] = $OutPath }
    if ($PicksPath) { $envs['DRIVERTOOL_PICK'] = $PicksPath }

    $tail = '-Mode Worker -WorkerTask ' + $Task
    if ($OutPath) { $tail = $tail + ' -OutFile "' + $OutPath + '"' }
    if ($PicksPath) { $tail = $tail + ' -PickFile "' + $PicksPath + '"' }

    if ($self -and ($self -like '*.exe')) {
        return @{ FileName = $self; Arguments = $tail; Env = $envs; IsExe = $true }
    }
    $argLine = '-NoProfile -ExecutionPolicy Bypass -File "' + $self + '" ' + $tail
    return @{ FileName = 'powershell.exe'; Arguments = $argLine; Env = @{}; IsExe = $false }
}

function Html-Text {
    param([object]$Value)
    if ($null -eq $Value) { return '' }
    $s = [string]$Value
    $s = $s -replace '&', '&amp;'
    $s = $s -replace '<', '&lt;'
    $s = $s -replace '>', '&gt;'
    $s = $s -replace '"', '&quot;'
    return $s
}

function Get-VersionFromTitle {
    param([string]$Text)
    if (-not $Text) { return '' }
    try {
        $m = [regex]::Matches($Text, '\d+(?:\.\d+){1,3}')
        if ($m.Count -gt 0) { return $m[$m.Count - 1].Value }
    } catch { }
    return ''
}

function Get-SizeText {
    param([object]$Bytes)
    $n = 0
    try { $n = [double]$Bytes } catch { $n = 0 }
    if ($n -le 0) { return '' }
    if ($n -ge 1073741824) { return ([math]::Round($n / 1073741824, 2)).ToString() + ' GB' }
    return ([math]::Round($n / 1048576, 0)).ToString() + ' MB'
}

function Get-ResultText {
    param([object]$Code)
    $c = -1
    try { $c = [int]$Code } catch { $c = -1 }
    if ($c -eq 0) { return 'not started' }
    if ($c -eq 1) { return 'in progress' }
    if ($c -eq 2) { return 'succeeded' }
    if ($c -eq 3) { return 'succeeded with warnings' }
    if ($c -eq 4) { return 'failed' }
    if ($c -eq 5) { return 'aborted' }
    return 'code ' + $c
}

function Get-HResultText {
    param([object]$Value)
    $h = 0
    try { $h = [int64]$Value } catch { return '' }
    if ($h -lt 0) { $h = $h + 4294967296 }
    if ($h -eq 0) { return '' }
    return '0x' + $h.ToString('X8')
}

function Get-SystemFacts {
    $osText = 'unknown'
    $maker = ''
    $model = ''
    $ramText = ''
    $biosText = ''
    $biosDate = ''
    $cpuText = ''
    $cpuMaker = ''
    $gpuText = ''
    $gpuDriver = ''
    $serial = ''
    $product = ''
    $boardText = ''

    try {
        $o = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $osText = ([string]$o.Caption).Trim() + ' (version ' + [string]$o.Version + ', build ' + [string]$o.BuildNumber + ')'
    } catch { }

    try {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $maker = ([string]$cs.Manufacturer).Trim()
        $model = ([string]$cs.Model).Trim()
        if ($cs.TotalPhysicalMemory) {
            $ramText = ([math]::Round(([double]$cs.TotalPhysicalMemory) / 1073741824, 1)).ToString() + ' GB'
        }
    } catch { }

    try {
        $b = Get-CimInstance -ClassName Win32_BIOS -ErrorAction Stop
        $biosText = (([string]$b.Manufacturer).Trim() + ' ' + ([string]$b.SMBIOSBIOSVersion).Trim()).Trim()
        $biosDate = Fmt-Date $b.ReleaseDate
        $serial = (([string]$b.SerialNumber).Trim())
        if ($serial -match '^(to be filled|default string|system serial|none|n/a|0+|unknown)$') { $serial = '' }
    } catch { }

    # The model string Windows reports is often short. Win32_ComputerSystemProduct
    # carries the full marketing name, and Win32_BaseBoard the board, so the vendor
    # page can be matched to this exact machine.
    try {
        $cp = Get-CimInstance -ClassName Win32_ComputerSystemProduct -ErrorAction Stop
        $pv = (([string]$cp.Version).Trim())
        $pn = (([string]$cp.Name).Trim())
        if ($pv -and ($pv -notmatch 'to be filled|default string|system version|^none$')) { $product = $pv }
        elseif ($pn -and ($pn -notmatch 'to be filled|default string|system product name')) { $product = $pn }
    } catch { }

    try {
        $bb = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction Stop
        $boardText = (([string]$bb.Manufacturer).Trim() + ' ' + ([string]$bb.Product).Trim()).Trim()
    } catch { }

    try {
        $procs = @(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop)
        if ($procs.Count -gt 0) {
            $cpuText = ([string]$procs[0].Name).Trim()
            $cpuMaker = ([string]$procs[0].Manufacturer).Trim()
        }
    } catch { }

    try {
        $vcs = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop)
        $names = New-Object System.Collections.ArrayList
        $vers = New-Object System.Collections.ArrayList
        foreach ($v in $vcs) {
            $nm = ([string]$v.Name).Trim()
            if (-not $nm) { continue }
            if ($nm -match 'Microsoft Basic Display|Microsoft Remote Display|Microsoft Hyper-V') { continue }
            $null = $names.Add($nm)
            $vv = ([string]$v.DriverVersion).Trim()
            if ($vv) { $null = $vers.Add($nm + ' = ' + $vv) } else { $null = $vers.Add($nm) }
        }
        $gpuText = ($names -join ' | ')
        $gpuDriver = ($vers -join ' | ')
    } catch { }

    $modelExact = $model
    if ($product -and ($product -ne $model)) {
        if ($product.Length -gt $model.Length) { $modelExact = $product } else { $modelExact = $model }
    }

    return [pscustomobject]@{
        OS        = $osText
        Maker     = $maker
        Model     = $model
        ModelExact = $modelExact
        Product   = $product
        Serial    = $serial
        Board     = $boardText
        RAM       = $ramText
        BIOS      = $biosText
        BIOSDate  = $biosDate
        CPU       = $cpuText
        CPUMaker  = $cpuMaker
        GPU       = $gpuText
        GPUDriver = $gpuDriver
        Machine   = $env:COMPUTERNAME
        UserName  = $env:USERNAME
    }
}

function Get-Inventory {
    $signedMap = @{}
    try {
        $rows = @(Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction Stop)
        foreach ($r in $rows) {
            if ($r.DeviceID) { $signedMap[([string]$r.DeviceID).ToUpperInvariant()] = $r }
        }
        Log-Line ('Driver records read: ' + [string]$rows.Count)
    } catch {
        Warn-Line ('Could not read driver details: ' + $_.Exception.Message)
    }

    $hwMap = @{}
    try {
        $ents = @(Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop)
        foreach ($e in $ents) {
            if (-not $e.DeviceID) { continue }
            $ids = ''
            if ($e.HardwareID) { $ids = ($e.HardwareID -join '; ') }
            $hwMap[([string]$e.DeviceID).ToUpperInvariant()] = $ids
        }
    } catch { }

    $present = @()
    try { $present = @(Get-PnpDevice -PresentOnly -ErrorAction Stop) } catch {
        Warn-Line ('Could not list present devices: ' + $_.Exception.Message)
    }

    $items = New-Object System.Collections.ArrayList

    if ($present.Count -gt 0) {
        foreach ($d in $present) {
            $iid = ''
            try { $iid = [string]$d.InstanceId } catch { }
            if (-not $iid) { continue }
            $key = $iid.ToUpperInvariant()
            $s = $signedMap[$key]

            $name = ''
            try { if ($d.FriendlyName) { $name = [string]$d.FriendlyName } } catch { }
            if (-not $name -and $s) { $name = [string]$s.DeviceName }
            if (-not $name) { $name = $iid }

            $cls = ''
            try { if ($d.Class) { $cls = [string]$d.Class } } catch { }
            if (-not $cls -and $s) { $cls = [string]$s.DeviceClass }

            $status = ''
            try { $status = [string]$d.Status } catch { }
            $problem = ''
            try {
                $p = $d.PSObject.Properties['Problem']
                if ($p -and $d.Problem) { $problem = [string]$d.Problem }
            } catch { }

            $version = ''
            $drvDate = ''
            $provider = ''
            $inf = ''
            $makerText = ''
            if ($s) {
                $version = [string]$s.DriverVersion
                $drvDate = Fmt-Date $s.DriverDate
                $provider = [string]$s.DriverProviderName
                $inf = [string]$s.InfName
                $makerText = [string]$s.Manufacturer
            }

            $hwid = ''
            if ($hwMap.ContainsKey($key)) { $hwid = [string]$hwMap[$key] }

            $ven = Get-HardwareVendor -Name $name -Ids $hwid -Maker $makerText

            $null = $items.Add([pscustomobject]@{
                Name       = $name
                Class      = $cls
                Status     = $status
                Problem    = $problem
                Version    = $version
                Date       = $drvDate
                Provider   = $provider
                Maker      = $makerText
                Inf        = $inf
                InstanceId = $iid
                HardwareId = $hwid
                Vendor     = [string]$ven['Name']
                VendorUrl  = [string]$ven['Url']
                VendorDirect = [bool]$ven['Direct']
            })
        }
    } else {
        foreach ($k in $signedMap.Keys) {
            $s = $signedMap[$k]
            $null = $items.Add([pscustomobject]@{
                Name       = [string]$s.DeviceName
                Class      = [string]$s.DeviceClass
                Status     = 'unknown'
                Problem    = ''
                Version    = [string]$s.DriverVersion
                Date       = (Fmt-Date $s.DriverDate)
                Provider   = [string]$s.DriverProviderName
                Maker      = [string]$s.Manufacturer
                Inf        = [string]$s.InfName
                InstanceId = [string]$s.DeviceID
                HardwareId = ''
                Vendor     = ''
                VendorUrl  = ''
                VendorDirect = $false
            })
        }
    }

    $sorted = @($items | Sort-Object -Property Class, Name)
    Log-Line ('Devices in inventory: ' + [string]$sorted.Count)
    return ,$sorted
}

function Find-WuDriverUpdates {
    $info = @{ Result = $null; Criteria = ''; Error = ''; Ok = $false }

    $session = $null
    try { $session = New-Object -ComObject Microsoft.Update.Session } catch {
        $info['Error'] = 'Could not open the Windows Update session: ' + $_.Exception.Message
        return $info
    }

    $searcher = $null
    try { $searcher = $session.CreateUpdateSearcher() } catch {
        $info['Error'] = 'Could not create the Windows Update searcher: ' + $_.Exception.Message
        return $info
    }

    try { $searcher.Online = $true } catch { }
    try { $searcher.IncludePotentiallySupersededUpdates = $false } catch { }

    $driverCriteria = "IsInstalled=0 and IsHidden=0 and Type='Driver'"
    $broadCriteria  = "IsInstalled=0 and IsHidden=0"

    # 1. drivers from the Windows Update service
    try {
        try { $searcher.ServerSelection = 2 } catch { }
        $res = $searcher.Search($driverCriteria)
        $info['Result'] = $res
        $info['Criteria'] = $driverCriteria
        $info['Ok'] = $true
        Log-Line ('Windows Update driver search (Windows Update): ' + [string]$res.Updates.Count + ' item(s)')
    } catch {
        $info['Error'] = [string]$_.Exception.Message
        Log-Line ('Windows Update driver search failed on the Windows Update service: ' + $info['Error'])
    }

    # 2. same query through the default (possibly managed) server
    if ($null -eq $info['Result']) {
        try {
            try { $searcher.ServerSelection = 0 } catch { }
            $res = $searcher.Search($driverCriteria)
            $info['Result'] = $res
            $info['Criteria'] = $driverCriteria
            $info['Ok'] = $true
            $info['Error'] = ''
            Log-Line ('Windows Update driver search (default server): ' + [string]$res.Updates.Count + ' item(s)')
        } catch {
            $info['Error'] = [string]$_.Exception.Message
            Log-Line ('Windows Update driver search failed on the default server: ' + $info['Error'])
        }
    }

    # 3. nothing driver-classified came back: look at every pending update and keep the drivers
    $haveAny = $false
    if ($null -ne $info['Result']) {
        try { if ($info['Result'].Updates.Count -gt 0) { $haveAny = $true } } catch { $haveAny = $false }
    }
    if (-not $haveAny) {
        try {
            try { $searcher.ServerSelection = 0 } catch { }
            $res = $searcher.Search($broadCriteria)
            $info['Result'] = $res
            $info['Criteria'] = $broadCriteria
            $info['Ok'] = $true
            Log-Line ('Windows Update broad search: ' + [string]$res.Updates.Count + ' item(s)')
        } catch {
            Log-Line ('Windows Update broad search failed: ' + $_.Exception.Message)
        }
    }

    return $info
}

function Convert-WuUpdates {
    param($Result, [string]$Criteria)

    $out = New-Object System.Collections.ArrayList
    if ($null -eq $Result) { return ,$out }

    $driverOnly = $false
    if ($Criteria -like "*Type='Driver'*") { $driverOnly = $true }

    $count = 0
    try { $count = $Result.Updates.Count } catch { $count = 0 }

    for ($i = 0; $i -lt $count; $i++) {
        $u = $null
        try { $u = $Result.Updates.Item($i) } catch { continue }

        $type = -1
        try { $type = [int]$u.Type } catch { $type = -1 }
        if ($driverOnly) {
            if ($type -eq 1) { continue }
        } else {
            if ($type -ne 2) { continue }
        }

        $row = @{}
        $row['title'] = ''
        $row['provider'] = ''
        $row['class'] = ''
        $row['hwid'] = ''
        $row['maxver'] = ''
        $row['supporturl'] = ''
        $row['sizeBytes'] = 0
        $row['verDate'] = ''
        $row['reboot'] = $false
        $row['com'] = $u

        try { $row['title'] = [string]$u.Title } catch { }
        try { $row['provider'] = [string]$u.DriverProvider } catch { }
        try { $row['class'] = [string]$u.DriverClass } catch { }
        try { $row['hwid'] = [string]$u.DriverHardwareID } catch { }
        try { $row['maxver'] = [string]$u.DriverMaxVersion } catch { }
        try { $row['supporturl'] = [string]$u.SupportUrl } catch { }
        try { $row['sizeBytes'] = [int64]$u.MaxDownloadSize } catch { $row['sizeBytes'] = 0 }
        try { $row['verDate'] = Fmt-Date $u.DriverVerDate } catch { }
        try { $row['reboot'] = [bool]$u.RebootRequired } catch { }

        $null = $out.Add($row)
    }

    return ,$out
}

function Install-OneUpdate {
    param($Session, $Update)

    $rec = @{ title = ''; download = 'not started'; install = 'not started'; hresult = ''; reboot = $false; note = ''; code = -1 }

    if ($null -eq $Update) {
        $rec['install'] = 'failed'
        $rec['note'] = 'The update was not available.'
        return $rec
    }

    try { $rec['title'] = [string]$Update.Title } catch { }
    try { $Update.EulaAccepted = $true } catch { }

    $coll = $null
    try {
        $coll = New-Object -ComObject Microsoft.Update.UpdateColl
        $null = $coll.Add($Update)
    } catch {
        $rec['install'] = 'failed'
        $rec['note'] = 'Could not prepare the update: ' + $_.Exception.Message
        return $rec
    }

    $downloaded = $false
    try { $downloaded = [bool]$Update.IsDownloaded } catch { $downloaded = $false }

    if (-not $downloaded) {
        try {
            $dl = $Session.CreateUpdateDownloader()
            $dl.Updates = $coll
            $res = $dl.Download()
            $rec['download'] = Get-ResultText $res.ResultCode
            $code = -1
            try { $code = [int]$res.ResultCode } catch { $code = -1 }
            if ($code -ne 2 -and $code -ne 3) {
                $rec['install'] = 'skipped'
                $rec['note'] = 'The download did not finish, so nothing was installed for this item.'
                return $rec
            }
        } catch {
            $rec['download'] = 'failed'
            $rec['install'] = 'skipped'
            $rec['note'] = 'Download error: ' + $_.Exception.Message
            return $rec
        }
    } else {
        $rec['download'] = 'already downloaded'
    }

    try {
        $inst = $Session.CreateUpdateInstaller()
        $inst.Updates = $coll
        try { $inst.ForceQuiet = $true } catch { }
        $res = $inst.Install()
        $rec['install'] = Get-ResultText $res.ResultCode
        try { $rec['code'] = [int]$res.ResultCode } catch { $rec['code'] = -1 }
        try { if ([bool]$res.RebootRequired) { $rec['reboot'] = $true } } catch { }
        try {
            $per = $res.GetUpdateResult(0)
            $rec['hresult'] = Get-HResultText $per.HResult
            try { if ([bool]$per.RebootRequired) { $rec['reboot'] = $true } } catch { }
        } catch { }
    } catch {
        $rec['install'] = 'failed'
        $rec['note'] = 'Install error: ' + $_.Exception.Message
    }

    return $rec
}

function Invoke-WorkerSearch {
    $payload = @{ ok = $false; error = ''; criteria = ''; rawCount = 0; items = @() }

    try {
        $found = Find-WuDriverUpdates
        $payload['ok'] = [bool]$found['Ok']
        $payload['error'] = [string]$found['Error']
        $payload['criteria'] = [string]$found['Criteria']
        if ($null -ne $found['Result']) {
            try { $payload['rawCount'] = [int]$found['Result'].Updates.Count } catch { $payload['rawCount'] = 0 }
        }

        $items = Convert-WuUpdates -Result $found['Result'] -Criteria ([string]$found['Criteria'])
        $clean = New-Object System.Collections.ArrayList
        foreach ($it in $items) {
            $c = @{}
            foreach ($k in $it.Keys) {
                if ($k -ne 'com') { $c[$k] = $it[$k] }
            }
            $null = $clean.Add($c)
        }
        $payload['items'] = @($clean)
        Log-Line ('Driver updates offered: ' + [string]$clean.Count)
    } catch {
        $payload['ok'] = $false
        $payload['error'] = [string]$_.Exception.Message
        Log-Line ('Search worker error: ' + $payload['error'])
    }

    $payload['log'] = @($script:LogLines)
    $payload['warn'] = @($script:Warnings)
    return $payload
}

function Invoke-WorkerInstall {
    param([string]$PicksPath)

    $payload = @{ ok = $false; error = ''; results = @(); rebootRequired = $false; backup = $null; blocked = '' }
    $titles = @()
    $skipBackup = $false

    try {
        $raw = [System.IO.File]::ReadAllText($PicksPath, [System.Text.Encoding]::UTF8)
        $data = $raw | ConvertFrom-Json
        $titles = @($data.titles)
        try { $skipBackup = [bool]$data.skipBackup } catch { $skipBackup = $false }
    } catch {
        $payload['error'] = 'Could not read the selection: ' + $_.Exception.Message
        return $payload
    }

    if ($titles.Count -eq 0) {
        $payload['error'] = 'No updates were selected.'
        return $payload
    }

    # Before anything is installed, copy the drivers that are on the PC now.
    # If that copy fails, nothing is installed: the tool stops and the window
    # asks whether to go ahead without a backup.
    if (-not $skipBackup) {
        Log-Line 'backup: copying the current drivers before any install'
        $b = New-DriverBackup
        $payload['backup'] = $b
        if (-not [bool]$b['ok']) {
            $payload['ok'] = $false
            $payload['blocked'] = 'backup'
            $payload['error'] = 'The driver backup did not work, so nothing was installed. ' + [string]$b['error']
            $payload['log'] = @($script:LogLines)
            $payload['warn'] = @($script:Warnings)
            Log-Line 'install stopped: the backup failed, nothing was installed'
            return $payload
        }
    } else {
        Log-Line 'install: running without a backup, as chosen'
    }

    $results = New-Object System.Collections.ArrayList
    $reboot = $false

    try {
        $found = Find-WuDriverUpdates
        if ($null -eq $found['Result']) {
            $payload['error'] = 'Windows Update could not be searched: ' + [string]$found['Error']
            return $payload
        }

        $available = Convert-WuUpdates -Result $found['Result'] -Criteria ([string]$found['Criteria'])
        $session = New-Object -ComObject Microsoft.Update.Session

        foreach ($t in $titles) {
            $want = [string]$t
            $match = $null
            foreach ($u in $available) {
                if ([string]$u['title'] -eq $want) { $match = $u; break }
            }
            if ($null -eq $match) {
                $null = $results.Add(@{ title = $want; download = 'skipped'; install = 'not offered'; hresult = ''; reboot = $false; note = 'Windows Update does not offer this update any more.'; code = -1 })
                continue
            }
            $rec = Install-OneUpdate -Session $session -Update $match['com']
            $null = $results.Add($rec)
            if ([bool]$rec['reboot']) { $reboot = $true }
            $line = 'install: ' + $want + ' -> download ' + [string]$rec['download'] + ', install ' + [string]$rec['install']
            if ([string]$rec['hresult']) { $line = $line + ', code ' + [string]$rec['hresult'] }
            if ([bool]$rec['reboot']) { $line = $line + ', restart needed' }
            if ([string]$rec['note']) { $line = $line + ', note: ' + [string]$rec['note'] }
            Log-Line $line
        }

        $payload['ok'] = $true
    } catch {
        $payload['ok'] = $false
        $payload['error'] = [string]$_.Exception.Message
        Log-Line ('Install worker error: ' + $payload['error'])
    }

    $payload['results'] = @($results)
    $payload['rebootRequired'] = $reboot
    $payload['log'] = @($script:LogLines)
    $payload['warn'] = @($script:Warnings)
    return $payload
}

function Write-WorkerFile {
    param([string]$Path, $Payload)

    $json = $Payload | ConvertTo-Json -Depth 8 -Compress
    $tmp = $Path + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

# =====================================================================
# Backup before install: copy the driver packages that are on this PC,
# try a restore point, and leave a note in the folder on how to go back.
# =====================================================================

function Get-BackupRoot {
    $desktop = ''
    try { $desktop = [Environment]::GetFolderPath('Desktop') } catch { }
    if (-not $desktop -or -not (Test-Path -LiteralPath $desktop)) { $desktop = Get-OutDir }
    return (Join-Path $desktop 'Driver Backups')
}

function Get-FolderInfos {
    param([string]$Path)
    $n = 0
    $bytes = [int64]0
    try {
        $files = @(Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue)
        foreach ($f in $files) {
            if ($f.Name -like '*.inf') { $n = $n + 1 }
            try { $bytes = $bytes + [int64]$f.Length } catch { }
        }
    } catch { }
    return @{ infs = $n; bytes = $bytes }
}

function Get-OneLine {
    param([object]$Text)
    $s = ''
    if ($null -ne $Text) { $s = [string]$Text }
    $s = $s -replace "`r", ' '
    $s = $s -replace "`n", ' '
    $s = $s -replace '\s+', ' '
    return $s.Trim()
}

function Write-BackupNote {
    param([string]$Folder, $Record)

    $lines = New-Object System.Collections.ArrayList
    $null = $lines.Add('Driver Tool ' + $ScriptVersion + ' - backup of the drivers on this PC')
    $null = $lines.Add('')
    $null = $lines.Add('Machine        : ' + [string]$env:COMPUTERNAME)
    $null = $lines.Add('Taken          : ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
    $null = $lines.Add('Copied with    : ' + [string]$Record['method'])
    $null = $lines.Add('Driver packages: ' + [string]$Record['files'])
    $null = $lines.Add('Folder         : ' + $Folder)
    $null = $lines.Add('Restore point  : ' + [string]$Record['restorePoint'])
    $null = $lines.Add('')
    $null = $lines.Add('This folder holds the driver packages Windows already had installed,')
    $null = $lines.Add('copied out by Windows itself. Nothing was downloaded from the internet.')
    $null = $lines.Add('')
    $null = $lines.Add('--- How to put an old driver back ---------------------------------')
    $null = $lines.Add('1. Device Manager -> right-click the device -> Properties -> Driver')
    $null = $lines.Add('   -> Roll back driver. This works while Windows still keeps the')
    $null = $lines.Add('   previous driver, which is usually right after an update.')
    $null = $lines.Add('2. If that button is greyed out: Device Manager -> right-click the')
    $null = $lines.Add('   device -> Update driver -> Browse my computer -> pick this folder')
    $null = $lines.Add('   (tick Include subfolders) -> Next.')
    $null = $lines.Add('3. If the PC itself misbehaves: Start -> "Create a restore point" ->')
    $null = $lines.Add('   System Restore -> choose the point named "Driver Tool".')
    $null = $lines.Add('4. If the screen or the network stops working: hold Shift while you')
    $null = $lines.Add('   click Restart to get into Safe Mode, then do step 1 or 2 there.')
    $null = $lines.Add('')
    $null = $lines.Add('--- بالعربي ---------------------------------------------------------')
    $null = $lines.Add('الفولدر ده فيه نسخة من درايفرات الويندوز اللي كانت متثبتة قبل التحديث،')
    $null = $lines.Add('ونسخها ويندوز نفسه. مفيش أي حاجة اتحمّلت من النت.')
    $null = $lines.Add('لو حصلت مشكلة بعد تثبيت درايفر:')
    $null = $lines.Add('1. Device Manager -> رايت كليك على الجهاز -> Properties -> Driver ->')
    $null = $lines.Add('   Roll back driver. ده بيشتغل لو ويندوز لسه محتفظ بالدرايفر القديم.')
    $null = $lines.Add('2. لو الزرار مش متاح: Update driver -> Browse my computer -> اختار')
    $null = $lines.Add('   الفولدر ده وعلّم على Include subfolders -> Next.')
    $null = $lines.Add('3. لو الجهاز نفسه بايظ: System Restore واختار النقطة اللي اسمها Driver Tool.')
    $null = $lines.Add('4. لو الشاشة أو الشبكة وقعت: Shift + Restart تدخل Safe Mode، ونفّذ 1 أو 2.')

    $notePath = Join-Path $Folder 'how-to-restore.txt'
    try {
        [System.IO.File]::WriteAllText($notePath, ($lines -join "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
    } catch { }
}

function New-DriverBackup {
    param([string]$Root = '')

    $rec = @{
        ok           = $false
        folder       = ''
        files        = 0
        size         = [int64]0
        method       = ''
        error        = ''
        restorePoint = 'not attempted'
        restoreName  = ''
        seconds      = 0
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    if (-not $Root) { $Root = Get-BackupRoot }
    $folder = Join-Path $Root ('driver-backup-' + (Get-Date).ToString('yyyy-MM-dd_HH-mm-ss'))
    $rec['folder'] = $folder

    try {
        $null = New-Item -ItemType Directory -Path $folder -Force -ErrorAction Stop
    } catch {
        $rec['error'] = 'The backup folder could not be created at ' + $folder + '. ' + (Get-OneLine $_.Exception.Message)
        Log-Line ('Backup: folder failed: ' + $_.Exception.Message)
        return $rec
    }

    # --- 1) copy the driver packages that are installed right now -------
    $errors = New-Object System.Collections.ArrayList
    $infs = 0
    $bytes = [int64]0

    $hasExport = $false
    try { $hasExport = [bool](Get-Command -Name 'Export-WindowsDriver' -ErrorAction SilentlyContinue) } catch { $hasExport = $false }

    if ($hasExport) {
        try {
            Log-Line ('Backup: Export-WindowsDriver -> ' + $folder)
            Export-WindowsDriver -Online -Destination $folder -ErrorAction Stop | Out-Null
            $got = Get-FolderInfos $folder
            $infs = [int]$got['infs']
            $bytes = [int64]$got['bytes']
            if ($infs -gt 0) { $rec['method'] = 'Export-WindowsDriver' }
        } catch {
            $null = $errors.Add('Export-WindowsDriver said: ' + (Get-OneLine $_.Exception.Message))
            Log-Line ('Backup: Export-WindowsDriver failed: ' + $_.Exception.Message)
        }
    }

    if ($infs -eq 0) {
        $pnputil = ''
        try { $pnputil = Join-Path $env:SystemRoot 'System32\pnputil.exe' } catch { $pnputil = '' }
        if ($pnputil -and (Test-Path -LiteralPath $pnputil)) {
            try {
                Log-Line ('Backup: pnputil /export-driver -> ' + $folder)
                $out = & $pnputil /export-driver * "$folder" 2>&1
                foreach ($l in @($out)) { if ($l) { Log-Line ('pnputil: ' + [string]$l) } }
                $got = Get-FolderInfos $folder
                $infs = [int]$got['infs']
                $bytes = [int64]$got['bytes']
                if ($infs -gt 0) { $rec['method'] = 'pnputil /export-driver' }
            } catch {
                $null = $errors.Add('pnputil said: ' + (Get-OneLine $_.Exception.Message))
                Log-Line ('Backup: pnputil failed: ' + $_.Exception.Message)
            }
        } else {
            $null = $errors.Add('pnputil.exe was not found in the Windows folder.')
        }
    }

    $rec['files'] = $infs
    $rec['size'] = $bytes

    if ($infs -eq 0) {
        $msg = 'Windows did not copy out any driver package.'
        if ($errors.Count -gt 0) { $msg = $msg + ' ' + ($errors -join ' ') }
        $msg = $msg + ' The most likely cause is that the tool was not running as administrator.'
        $rec['error'] = $msg
        Log-Line ('Backup: nothing was copied. ' + $msg)
        try {
            if (@(Get-ChildItem -LiteralPath $folder -Force -ErrorAction SilentlyContinue).Count -eq 0) {
                Remove-Item -LiteralPath $folder -Force -ErrorAction SilentlyContinue
            }
        } catch { }
        $sw.Stop()
        $rec['seconds'] = [int]$sw.Elapsed.TotalSeconds
        return $rec
    }

    Log-Line ('Backup: ' + [string]$infs + ' driver package(s), ' + (Get-SizeText $bytes) + ' in ' + $folder)

    # --- 2) try a restore point as a second way back --------------------
    # A missing restore point does not fail the backup: the files above are
    # the real backup. It is reported exactly as it happened.
    try {
        $off = $false
        try {
            $v = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -Name 'DisableSR' -ErrorAction Stop).DisableSR
            if ([int]$v -eq 1) { $off = $true }
        } catch { $off = $false }

        if ($off) {
            $rec['restorePoint'] = 'System Protection is turned off on this PC, so no restore point was made.'
        } else {
            $name = 'Driver Tool - before driver install ' + (Get-Date).ToString('yyyy-MM-dd HH:mm')
            $before = -1
            try {
                $pts = @(Get-ComputerRestorePoint -ErrorAction Stop)
                foreach ($p in $pts) {
                    $s = -1
                    try { $s = [int]$p.SequenceNumber } catch { $s = -1 }
                    if ($s -gt $before) { $before = $s }
                }
            } catch { $before = -1 }

            $made = $false
            try {
                Checkpoint-Computer -Description $name -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
                $made = $true
            } catch {
                $rec['restorePoint'] = 'Windows did not make a restore point: ' + (Get-OneLine $_.Exception.Message)
                Log-Line ('Backup: restore point failed: ' + $_.Exception.Message)
            }

            if ($made) {
                $after = -1
                try {
                    $pts2 = @(Get-ComputerRestorePoint -ErrorAction Stop)
                    foreach ($p in $pts2) {
                        $s = -1
                        try { $s = [int]$p.SequenceNumber } catch { $s = -1 }
                        if ($s -gt $after) { $after = $s }
                    }
                } catch { $after = -1 }

                if ($after -gt $before) {
                    $rec['restorePoint'] = 'Restore point created.'
                    $rec['restoreName'] = $name
                    Log-Line ('Backup: restore point created (' + $name + ')')
                } else {
                    $rec['restorePoint'] = 'Windows accepted the request but added no restore point. Windows normally allows one restore point every 24 hours, and System Protection may be off. The driver files are still backed up.'
                    Log-Line ('Backup: no new restore point appeared.')
                }
            }
        }
    } catch {
        $rec['restorePoint'] = 'Restore point not attempted: ' + (Get-OneLine $_.Exception.Message)
    }

    # --- 3) a note in the folder so the backup is usable months later ---
    Write-BackupNote -Folder $folder -Record $rec

    $sw.Stop()
    $rec['seconds'] = [int]$sw.Elapsed.TotalSeconds
    $rec['ok'] = $true
    return $rec
}

function Invoke-WorkerBackup {
    $payload = @{ ok = $false; error = ''; backup = $null }

    try {
        $b = New-DriverBackup
        $payload['backup'] = $b
        $payload['ok'] = [bool]$b['ok']
        if (-not [bool]$b['ok']) { $payload['error'] = [string]$b['error'] }
    } catch {
        $payload['ok'] = $false
        $payload['error'] = [string]$_.Exception.Message
        Log-Line ('Backup worker error: ' + $payload['error'])
    }

    $payload['log'] = @($script:LogLines)
    $payload['warn'] = @($script:Warnings)
    return $payload
}

function Get-OemSupport {
    param([string]$Maker)
    $m = ''
    if ($Maker) { $m = $Maker.ToLowerInvariant() }
    if ($m -match 'dell') { return @{ Name = 'Dell'; Url = 'https://www.dell.com/support/home/en-us' } }
    if ($m -match 'hewlett|hp inc|^hp$|hp ') { return @{ Name = 'HP'; Url = 'https://support.hp.com/us-en/drivers' } }
    if ($m -match 'lenovo') { return @{ Name = 'Lenovo'; Url = 'https://pcsupport.lenovo.com/us/en/' } }
    if ($m -match 'asustek|asus') { return @{ Name = 'ASUS'; Url = 'https://www.asus.com/support/download-center/' } }
    if ($m -match 'acer') { return @{ Name = 'Acer'; Url = 'https://www.acer.com/us-en/support/product-support/drivers' } }
    if ($m -match 'micro-star|msi') { return @{ Name = 'MSI'; Url = 'https://www.msi.com/support' } }
    if ($m -match 'microsoft|surface') { return @{ Name = 'Microsoft Surface'; Url = 'https://support.microsoft.com/en-us/surface' } }
    if ($m -match 'samsung') { return @{ Name = 'Samsung'; Url = 'https://www.samsung.com/us/support/downloads/' } }
    if ($m -match 'toshiba|dynabook') { return @{ Name = 'Dynabook'; Url = 'https://support.dynabook.com/' } }
    if ($m -match 'fujitsu') { return @{ Name = 'Fujitsu'; Url = 'https://support.ts.fujitsu.com/' } }
    if ($m -match 'huawei') { return @{ Name = 'Huawei'; Url = 'https://consumer.huawei.com/en/support/' } }
    return $null
}

function Get-HardwareVendor {
    param([string]$Name, [string]$Ids, [string]$Maker)

    $vendor = @{ Name = ''; Url = ''; Direct = $false }

    $text = (([string]$Name) + ' ' + ([string]$Ids) + ' ' + ([string]$Maker)).ToUpperInvariant()
    if (-not $text.Trim()) { return $vendor }

    $codes = New-Object System.Collections.ArrayList
    try {
        $ms = [regex]::Matches($text, '(?:VEN|VID)_([0-9A-F]{4})')
        foreach ($m in $ms) {
            $c = [string]$m.Groups[1].Value
            if (-not $codes.Contains($c)) { $null = $codes.Add($c) }
        }
    } catch { }

    $intel = @{ Name = 'Intel'; Url = 'https://www.intel.com/content/www/us/en/download-center/home.html'; Direct = $true }
    $nvidia = @{ Name = 'NVIDIA'; Url = 'https://www.nvidia.com/en-us/drivers/'; Direct = $true }
    $amd = @{ Name = 'AMD'; Url = 'https://www.amd.com/en/support/download/drivers.html'; Direct = $true }
    $realtek = @{ Name = 'Realtek'; Url = 'https://www.realtek.com/Download/List?cate_id=584'; Direct = $true }

    $table = @{
        '8086' = $intel
        '8087' = $intel
        '10DE' = $nvidia
        '1002' = $amd
        '1022' = $amd
        '10EC' = $realtek
        '0BDA' = $realtek
        '046D' = @{ Name = 'Logitech'; Url = 'https://support.logitech.com/en_us/downloads'; Direct = $true }
        '14E4' = @{ Name = 'Broadcom'; Url = ''; Direct = $false }
        '168C' = @{ Name = 'Qualcomm Atheros'; Url = ''; Direct = $false }
        '14C3' = @{ Name = 'MediaTek'; Url = ''; Direct = $false }
        '045E' = @{ Name = 'Microsoft'; Url = ''; Direct = $false }
        '06CB' = @{ Name = 'Synaptics'; Url = ''; Direct = $false }
        '04F3' = @{ Name = 'ELAN'; Url = ''; Direct = $false }
        '138A' = @{ Name = 'Validity'; Url = ''; Direct = $false }
        '1B21' = @{ Name = 'ASMedia'; Url = ''; Direct = $false }
        '15B7' = @{ Name = 'SanDisk'; Url = ''; Direct = $false }
        '144D' = @{ Name = 'Samsung'; Url = ''; Direct = $false }
        '1C5C' = @{ Name = 'SK hynix'; Url = ''; Direct = $false }
        '1344' = @{ Name = 'Micron'; Url = ''; Direct = $false }
        '1179' = @{ Name = 'Kioxia'; Url = ''; Direct = $false }
        '1AF4' = @{ Name = 'Red Hat (virtual machine)'; Url = ''; Direct = $false }
        '1414' = @{ Name = 'Microsoft (virtual machine)'; Url = ''; Direct = $false }
        '15AD' = @{ Name = 'VMware (virtual machine)'; Url = ''; Direct = $false }
        '80EE' = @{ Name = 'VirtualBox (virtual machine)'; Url = ''; Direct = $false }
    }

    foreach ($c in $codes) {
        if ($table.ContainsKey($c)) {
            $hit = $table[$c]
            $vendor['Name'] = [string]$hit.Name
            $vendor['Url'] = [string]$hit.Url
            $vendor['Direct'] = [bool]$hit.Direct
            return $vendor
        }
    }

    # Four-letter vendor codes (ACPI\VEN_INTC, HID\VEN_SYNA) are not hex ids.
    # These get a vendor name but no link: the driver for such a device comes
    # from the PC maker, not from a download page of its own.
    $codes2 = New-Object System.Collections.ArrayList
    try {
        $ms2 = [regex]::Matches($text, 'VEN_([A-Z]{4})')
        foreach ($m in $ms2) {
            $c = [string]$m.Groups[1].Value
            if (-not $codes2.Contains($c)) { $null = $codes2.Add($c) }
        }
    } catch { }

    $namesOnly = @{
        'INTC' = 'Intel'; 'AMD' = 'AMD'; 'NVDA' = 'NVIDIA'; 'MSFT' = 'Microsoft'; 'PNP' = 'Microsoft'
        'HPQ' = 'HP'; 'LEN' = 'Lenovo'; 'DEL' = 'Dell'; 'ASU' = 'ASUS'; 'ACR' = 'Acer'
        'SYNA' = 'Synaptics'; 'ELAN' = 'ELAN'; 'ALPS' = 'Alps'; 'ATML' = 'Atmel'; 'WCOM' = 'Wacom'
        'ITE' = 'ITE'; 'FTE' = 'FocalTech'; 'GDIX' = 'Goodix'; 'QCOM' = 'Qualcomm'; 'BCM' = 'Broadcom'
    }
    foreach ($c in $codes2) {
        if ($namesOnly.ContainsKey($c)) {
            $vendor['Name'] = [string]$namesOnly[$c]
            return $vendor
        }
    }

    # No vendor id in the hardware ids: fall back to the device name.
    $byName = @(
        @{ Pattern = 'NVIDIA|GEFORCE|QUADRO|RTX|GTX'; Name = 'NVIDIA'; Url = 'https://www.nvidia.com/en-us/drivers/' },
        @{ Pattern = 'REALTEK'; Name = 'Realtek'; Url = 'https://www.realtek.com/Download/List?cate_id=584' },
        @{ Pattern = 'AMD|RADEON|ATI '; Name = 'AMD'; Url = 'https://www.amd.com/en/support/download/drivers.html' },
        @{ Pattern = 'INTEL'; Name = 'Intel'; Url = 'https://www.intel.com/content/www/us/en/download-center/home.html' },
        @{ Pattern = 'QUALCOMM|ATHEROS'; Name = 'Qualcomm Atheros'; Url = '' },
        @{ Pattern = 'BROADCOM'; Name = 'Broadcom'; Url = '' },
        @{ Pattern = 'MEDIATEK'; Name = 'MediaTek'; Url = '' },
        @{ Pattern = 'SYNAPTICS'; Name = 'Synaptics'; Url = '' },
        @{ Pattern = 'ELAN'; Name = 'ELAN'; Url = '' },
        @{ Pattern = 'ALPS'; Name = 'Alps'; Url = '' },
        @{ Pattern = 'LOGITECH'; Name = 'Logitech'; Url = 'https://support.logitech.com/en_us/downloads' },
        @{ Pattern = 'SAMSUNG'; Name = 'Samsung'; Url = '' },
        @{ Pattern = 'KINGSTON'; Name = 'Kingston'; Url = '' },
        @{ Pattern = 'SANDISK|WESTERN DIGITAL|WD'; Name = 'SanDisk / WD'; Url = '' },
        @{ Pattern = 'TOSHIBA|KIOXIA'; Name = 'Kioxia'; Url = '' },
        @{ Pattern = 'SK HYNIX|HYNIX'; Name = 'SK hynix'; Url = '' },
        @{ Pattern = 'MICRON|CRUCIAL'; Name = 'Micron'; Url = '' },
        @{ Pattern = 'ASMEDIA'; Name = 'ASMedia'; Url = '' },
        @{ Pattern = 'WACOM'; Name = 'Wacom'; Url = 'https://www.wacom.com/en-us/support/product-support/drivers' }
    )

    foreach ($p in $byName) {
        if ($text -match $p.Pattern) {
            $vendor['Name'] = [string]$p.Name
            $vendor['Url'] = [string]$p.Url
            $vendor['Direct'] = [bool]($p.Url)
            return $vendor
        }
    }

    return $vendor
}


# =====================================================================
# Device fix engine: read the problem, put it in a family, then take the
# least invasive step that the evidence supports, and check the result.
# The family comes from the documented problem name and from the state of
# the device, so a code this tool has never seen still gets a safe path.
# =====================================================================

function Get-ProblemFamily {
    param(
        [string]$Name,
        [object]$Code,
        [bool]$HasDriver,
        [bool]$Disabled,
        [string]$Status
    )

    $n = ''
    if ($Name) { $n = ([string]$Name).ToUpperInvariant() }

    # 1) From the documented name. Patterns, not a row per code, so a new
    #    code whose name follows the same wording still classifies.
    if ($n) {
        if ($n -match 'DISABLED_BY_POLICY|DRIVER_BLOCKED|UNSIGNED|SIGNATURE|BLOCKED|NOT_SIGNED') { return 'blocked' }
        if ($n -match 'DISABLED') { return 'disabled' }
        if ($n -match 'NEED_RESTART|WILL_BE_REMOVED|REENUMERATION') { return 'reboot' }
        if ($n -match 'PHANTOM|NOT_THERE|NO_SUCH|ABSENT|NOT_PRESENT') { return 'hardware' }
        if ($n -match 'CONFLICT|RESOURCE|ARBITRATOR|IRQ|OUT_OF_MEMORY|TRANSLATION') { return 'resource' }
        if ($n -match 'FAILED_INSTALL|NOT_CONFIGURED|NO_DRIVER|REINSTALL|MISSING_DRIVER') { return 'missing-driver' }
        if ($n -match 'FAILED_START|FAILED_ADD|FAILED_LOAD|FAILED_POST_START|FAILED_DRIVER_ENTRY|NOT_LOADED|NOT_READY|HALTED|SERVICE_KEY') { return 'failed-start' }
        return 'unknown'
    }

    # 2) No name: the documented codes that matter, then the state.
    $c = -1
    try { $c = [int]$Code } catch { $c = -1 }
    if ($c -eq 1 -or $c -eq 18 -or $c -eq 28) { return 'missing-driver' }
    if ($c -eq 10 -or $c -eq 31 -or $c -eq 37 -or $c -eq 39 -or $c -eq 41 -or $c -eq 43) { return 'failed-start' }
    if ($c -eq 12 -or $c -eq 16 -or $c -eq 33 -or $c -eq 34 -or $c -eq 35 -or $c -eq 36) { return 'resource' }
    if ($c -eq 14 -or $c -eq 21) { return 'reboot' }
    if ($c -eq 22 -or $c -eq 29) { return 'disabled' }
    if ($c -eq 24 -or $c -eq 45) { return 'hardware' }
    if ($c -eq 48 -or $c -eq 52) { return 'blocked' }

    # 3) Still nothing: the state of the device decides.
    if ($Disabled) { return 'disabled' }
    if (-not $HasDriver) { return 'missing-driver' }
    if ($Status -and $Status -ne 'OK') { return 'unknown' }
    return 'none'
}

function Get-FamilyMeaning {
    param([string]$Family)

    if ($Family -eq 'missing-driver') { return 'Windows has no working driver bound to this device.' }
    if ($Family -eq 'failed-start') { return 'A driver is there but the device did not start with it.' }
    if ($Family -eq 'disabled') { return 'The device is turned off in Windows, so nothing is wrong with the driver itself.' }
    if ($Family -eq 'blocked') { return 'Windows is refusing the driver: signature or a block list, not a missing file.' }
    if ($Family -eq 'reboot') { return 'Windows needs a restart before this device can work.' }
    if ($Family -eq 'resource') { return 'The device cannot get the resources it needs (IRQ, memory, I/O).' }
    if ($Family -eq 'hardware') { return 'Windows cannot see the hardware itself.' }
    if ($Family -eq 'none') { return 'No problem recorded for this device.' }
    return 'Windows reports a problem but the code does not say what kind.'
}

function Get-ProblemName {
    param([object]$Code)

    $c = -1
    try { $c = [int]$Code } catch { $c = -1 }
    if ($c -eq 1) { return 'CM_PROB_NOT_CONFIGURED' }
    if ($c -eq 10) { return 'CM_PROB_FAILED_START' }
    if ($c -eq 12) { return 'CM_PROB_NORMAL_CONFLICT' }
    if ($c -eq 14) { return 'CM_PROB_NEED_RESTART' }
    if ($c -eq 18) { return 'CM_PROB_REINSTALL' }
    if ($c -eq 21) { return 'CM_PROB_WILL_BE_REMOVED' }
    if ($c -eq 22) { return 'CM_PROB_DISABLED' }
    if ($c -eq 24) { return 'CM_PROB_DEVICE_NOT_THERE' }
    if ($c -eq 28) { return 'CM_PROB_FAILED_INSTALL' }
    if ($c -eq 31) { return 'CM_PROB_FAILED_ADD' }
    if ($c -eq 37) { return 'CM_PROB_FAILED_DRIVER_ENTRY' }
    if ($c -eq 39) { return 'CM_PROB_DRIVER_FAILED_LOAD' }
    if ($c -eq 41) { return 'CM_PROB_DRIVER_NOT_LOADED' }
    if ($c -eq 43) { return 'CM_PROB_FAILED_POST_START' }
    if ($c -eq 45) { return 'CM_PROB_PHANTOM' }
    if ($c -eq 48) { return 'CM_PROB_DRIVER_BLOCKED' }
    if ($c -eq 52) { return 'CM_PROB_UNSIGNED_DRIVER' }
    return ''
}

function Get-DeviceState {
    param([string]$InstanceId)

    $st = @{
        InstanceId = $InstanceId
        Name       = ''
        Class      = ''
        Status     = 'unknown'
        Code       = -1
        CodeText   = ''
        ProblemName = ''
        HasDriver  = $false
        Version    = ''
        Date       = ''
        Provider   = ''
        Inf        = ''
        Disabled   = $false
        Present    = $false
    }

    try {
        $d = Get-PnpDevice -InstanceId $InstanceId -ErrorAction Stop
        if ($d) {
            $st['Name'] = [string]$d.FriendlyName
            $st['Class'] = [string]$d.Class
            $st['Status'] = [string]$d.Status
            $st['Present'] = [bool]$d.Present
            $p = 0
            try { $p = [int]$d.Problem } catch { $p = 0 }
            if ($p -gt 0) { $st['Code'] = $p }
        }
    } catch { }

    try {
        $s = Get-CimInstance -ClassName Win32_PnPSignedDriver -ErrorAction Stop |
             Where-Object { ([string]$_.DeviceID) -eq $InstanceId } | Select-Object -First 1
        if ($s) {
            $st['HasDriver'] = $true
            $st['Version'] = [string]$s.DriverVersion
            $st['Date'] = Fmt-Date $s.DriverDate
            $st['Provider'] = [string]$s.DriverProviderName
            $st['Inf'] = [string]$s.InfName
        }
    } catch { }

    if (-not $st['HasDriver']) {
        try {
            $e = Get-CimInstance -ClassName Win32_PnPEntity -ErrorAction Stop |
                 Where-Object { ([string]$_.DeviceID) -eq $InstanceId } | Select-Object -First 1
            if ($e) {
                $st['Name'] = [string]$e.Name
                $st['Class'] = [string]$e.PNPClass
                if ([int]$e.ConfigManagerErrorCode -gt 0) { $st['Code'] = [int]$e.ConfigManagerErrorCode }
            }
        } catch { }
    }

    if ($st['Code'] -ge 0) {
        $st['ProblemName'] = Get-ProblemName $st['Code']
        $st['CodeText'] = 'code ' + [string]$st['Code']
        if ($st['ProblemName']) { $st['CodeText'] = [string]$st['ProblemName'] + ' (code ' + [string]$st['Code'] + ')' }
    }

    # A disabled device reports status Error with code 22 and still has a driver.
    if ($st['Code'] -eq 22 -or $st['Code'] -eq 29) { $st['Disabled'] = $true }
    if ($st['Status'] -eq 'Disabled') { $st['Disabled'] = $true }

    return $st
}

function Convert-VersionToParts {
    param([string]$Text)
    $parts = New-Object System.Collections.ArrayList
    if (-not $Text) { return ,$parts }
    foreach ($p in ([string]$Text -split '[.,]')) {
        $n = 0
        if ([int]::TryParse($p.Trim(), [ref]$n)) { $null = $parts.Add($n) } else { $null = $parts.Add(0) }
    }
    return ,$parts
}

function Compare-DriverVersion {
    param([string]$Left, [string]$Right)
    # returns 1 when Left is newer, -1 when older, 0 when equal
    $a = Convert-VersionToParts $Left
    $b = Convert-VersionToParts $Right
    $n = [math]::Max($a.Count, $b.Count)
    for ($i = 0; $i -lt $n; $i++) {
        $x = 0; $y = 0
        if ($i -lt $a.Count) { $x = $a[$i] }
        if ($i -lt $b.Count) { $y = $b[$i] }
        if ($x -gt $y) { return 1 }
        if ($x -lt $y) { return -1 }
    }
    return 0
}

function Find-StoreDriver {
    param([string]$HardwareId, [string]$CurrentVersion)

    $found = $null
    if (-not $HardwareId) { return $found }

    $ids = @()
    foreach ($x in ($HardwareId -split ';')) {
        $t = ([string]$x).Trim().ToUpperInvariant()
        if ($t) { $ids = $ids + $t }
    }
    if ($ids.Count -eq 0) { return $found }

    $infDir = ''
    try { $infDir = Join-Path $env:SystemRoot 'INF' } catch { $infDir = '' }
    if (-not $infDir -or -not (Test-Path -LiteralPath $infDir)) { return $found }

    $files = @()
    try { $files = @(Get-ChildItem -LiteralPath $infDir -Filter 'oem*.inf' -File -ErrorAction SilentlyContinue) } catch { $files = @() }

    foreach ($f in $files) {
        $text = ''
        try { $text = [System.IO.File]::ReadAllText($f.FullName) } catch { continue }
        if (-not $text) { continue }
        $up = $text.ToUpperInvariant()

        $match = $false
        foreach ($id in $ids) {
            if ($up.Contains($id)) { $match = $true; break }
        }
        if (-not $match) { continue }

        $ver = ''
        try {
            $m = [regex]::Match($text, 'DriverVer\s*=\s*[^,\r\n]+,\s*([0-9][0-9A-Za-z\.\-]*)')
            if ($m.Success) { $ver = [string]$m.Groups[1].Value }
        } catch { }
        if (-not $ver) { continue }

        $better = $true
        if ($CurrentVersion) {
            $better = ((Compare-DriverVersion $ver $CurrentVersion) -gt 0)
        }
        if (-not $better) { continue }

        $provider = ''
        try {
            $pm = [regex]::Match($text, '(?im)^\s*Provider\s*=\s*(.+)$')
            if ($pm.Success) { $provider = ([string]$pm.Groups[1].Value).Trim() }
        } catch { }
        if ($provider -match '^%.+%$') {
            $key = $provider.Trim('%')
            try {
                $sm = [regex]::Match($text, '(?im)^\s*' + [regex]::Escape($key) + '\s*=\s*(.+)$')
                if ($sm.Success) { $provider = ([string]$sm.Groups[1].Value).Trim() }
            } catch { }
        }
        if ($provider -match '^%') { $provider = '' }

        if ($null -eq $found) {
            $found = @{ Inf = $f.Name; Path = $f.FullName; Version = $ver; Provider = $provider }
        } elseif ((Compare-DriverVersion $ver ([string]$found['Version'])) -gt 0) {
            $found = @{ Inf = $f.Name; Path = $f.FullName; Version = $ver; Provider = $provider }
        }
    }

    return $found
}

function Test-RiskyDevice {
    param([string]$Class)

    $c = ''
    if ($Class) { $c = ([string]$Class).ToLowerInvariant() }
    if ($c -eq 'display') { return $true }
    if ($c -eq 'net') { return $true }
    if ($c -eq 'hdc' -or $c -eq 'scsiadapter' -or $c -eq 'volume' -or $c -eq 'diskdrive') { return $true }
    if ($c -eq 'keyboard' -or $c -eq 'mouse') { return $true }
    if ($c -eq 'system') { return $false }
    return $false
}

function Get-FixPlan {
    param($Device, $State, $WuUpdate, $StoreDriver)

    $steps = New-Object System.Collections.ArrayList
    $family = [string]$State['Family']
    $risky = Test-RiskyDevice ([string]$State['Class'])

    $add = {
        param($Action, $Label, $Why)
        $null = $steps.Add(@{ Action = [string]$Action; Label = [string]$Label; Why = [string]$Why; Risky = $risky })
    }

    if ($family -eq 'disabled') {
        $null = $add.Invoke('enable', 'Turn this device back on', 'It is switched off in Windows, so turning it on is the whole fix.')
        $null = $add.Invoke('restart', 'Restart the device', 'If it still reports a problem after being turned on, restarting it reloads the driver.')
    } elseif ($family -eq 'missing-driver') {
        if ($WuUpdate) { $null = $add.Invoke('wuinstall', ('Install the Windows Update driver ' + [string]$WuUpdate.Version), 'Windows Update offers a driver for this exact hardware.') }
        if ($StoreDriver) { $null = $add.Invoke('storeinstall', ('Use the driver already on this PC (' + [string]$StoreDriver['Version'] + ')'), 'A newer matching driver is already in the Windows driver store, so nothing has to be downloaded.') }
        $null = $add.Invoke('restart', 'Restart the device', 'A restart makes Windows pick the driver up again.')
    } elseif ($family -eq 'failed-start') {
        $null = $add.Invoke('restart', 'Restart the device', 'This reloads the driver without touching anything else.')
        if ($StoreDriver) { $null = $add.Invoke('storeinstall', ('Switch to the driver already on this PC (' + [string]$StoreDriver['Version'] + ')'), 'A newer matching driver is already in the Windows driver store.') }
        if ($WuUpdate) { $null = $add.Invoke('wuinstall', ('Install the Windows Update driver ' + [string]$WuUpdate.Version), 'Windows Update offers a driver for this exact hardware.') }
    } elseif ($family -eq 'reboot') {
        $null = $add.Invoke('none', 'Restart the PC', 'Windows has already queued the change; only a restart finishes it.')
    } elseif ($family -eq 'hardware') {
        $null = $add.Invoke('scan', 'Look for the hardware again', 'Windows may just have lost sight of the device.')
    } elseif ($family -eq 'resource' -or $family -eq 'blocked') {
        $null = $add.Invoke('none', 'Read the explanation', 'This one is not a driver install: it needs a BIOS, firmware or signature decision, so the tool explains it instead of guessing.')
    } else {
        $null = $add.Invoke('restart', 'Restart the device', 'For a code the tool cannot place, restarting the device is the safest thing to try once.')
    }

    return ,$steps
}

function Invoke-FixAction {
    param([string]$Action, [string]$InstanceId, [string]$InfPath)

    $rec = @{ ok = $false; action = $Action; detail = ''; command = ''; needsAdmin = $true }

    if (-not $InstanceId) {
        $rec['detail'] = 'The device was not named.'
        return $rec
    }

    $pnputil = ''
    try { $pnputil = Join-Path $env:SystemRoot 'System32\pnputil.exe' } catch { $pnputil = '' }

    if ($Action -eq 'restart') {
        $rec['command'] = 'pnputil /restart-device "' + $InstanceId + '"'
        if ($pnputil -and (Test-Path -LiteralPath $pnputil)) {
            try {
                $out = & $pnputil /restart-device "$InstanceId" 2>&1
                $txt = (@($out) -join ' ').Trim()
                $rec['detail'] = $txt
                $rec['ok'] = ($LASTEXITCODE -eq 0)
            } catch { $rec['detail'] = (Get-OneLine $_.Exception.Message) }
        }
        if (-not $rec['ok']) {
            $rec['command'] = 'Disable-PnpDevice then Enable-PnpDevice'
            try {
                Disable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction Stop
                Enable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction Stop
                $rec['ok'] = $true
                $rec['detail'] = 'restarted with the built-in device cmdlets'
            } catch { if (-not $rec['detail']) { $rec['detail'] = (Get-OneLine $_.Exception.Message) } }
        }
        return $rec
    }

    if ($Action -eq 'enable') {
        $rec['command'] = 'pnputil /enable-device "' + $InstanceId + '"'
        if ($pnputil -and (Test-Path -LiteralPath $pnputil)) {
            try {
                $out = & $pnputil /enable-device "$InstanceId" 2>&1
                $rec['detail'] = (@($out) -join ' ').Trim()
                $rec['ok'] = ($LASTEXITCODE -eq 0)
            } catch { $rec['detail'] = (Get-OneLine $_.Exception.Message) }
        }
        if (-not $rec['ok']) {
            $rec['command'] = 'Enable-PnpDevice'
            try {
                Enable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction Stop
                $rec['ok'] = $true
                $rec['detail'] = 'enabled with the built-in device cmdlets'
            } catch { if (-not $rec['detail']) { $rec['detail'] = (Get-OneLine $_.Exception.Message) } }
        }
        return $rec
    }

    if ($Action -eq 'scan') {
        $rec['command'] = 'pnputil /scan-devices'
        if ($pnputil -and (Test-Path -LiteralPath $pnputil)) {
            try {
                $out = & $pnputil /scan-devices 2>&1
                $rec['detail'] = (@($out) -join ' ').Trim()
                $rec['ok'] = ($LASTEXITCODE -eq 0)
            } catch { $rec['detail'] = (Get-OneLine $_.Exception.Message) }
        }
        return $rec
    }

    if ($Action -eq 'storeinstall') {
        if (-not $InfPath) {
            $rec['detail'] = 'No driver package was named.'
            return $rec
        }
        $rec['command'] = 'pnputil /add-driver "' + $InfPath + '" /install'
        if ($pnputil -and (Test-Path -LiteralPath $pnputil)) {
            try {
                $out = & $pnputil /add-driver "$InfPath" /install 2>&1
                $rec['detail'] = (@($out) -join ' ').Trim()
                $rec['ok'] = ($LASTEXITCODE -eq 0)
            } catch { $rec['detail'] = (Get-OneLine $_.Exception.Message) }
        }
        return $rec
    }

    $rec['detail'] = 'This step is done in the window, not in the background.'
    $rec['needsAdmin'] = $false
    $rec['ok'] = $false
    return $rec
}

function Invoke-WorkerDeviceFix {
    param([string]$PickPath)

    $payload = @{ ok = $false; error = ''; result = $null; results = @() }

    try {
        $raw = [System.IO.File]::ReadAllText($PickPath, [System.Text.Encoding]::UTF8)
        $data = $raw | ConvertFrom-Json
        $list = New-Object System.Collections.ArrayList
        if ($data.items) {
            foreach ($it in @($data.items)) { $null = $list.Add($it) }
        } else {
            $null = $list.Add($data)
        }

        $all = New-Object System.Collections.ArrayList
        $anyFail = $false
        foreach ($item in $list) {
            $action = [string]$item.action
            $instanceId = [string]$item.instanceId
            $infPath = [string]$item.infPath
            Log-Line ('device fix: ' + $action + ' on ' + $instanceId)
            $r = Invoke-FixAction -Action $action -InstanceId $instanceId -InfPath $infPath
            $r['instanceId'] = $instanceId
            $null = $all.Add($r)
            if (-not $r['ok']) { $anyFail = $true }
            Log-Line ('device fix result: ' + $action + ' ok=' + [string]([bool]$r['ok']) + ' ' + [string]$r['detail'])
        }

        $payload['results'] = @($all)
        if ($all.Count -eq 1) { $payload['result'] = $all[0] }
        $payload['ok'] = (-not $anyFail)
        if ($anyFail) { $payload['error'] = 'At least one step reported a problem.' }
    } catch {
        $payload['ok'] = $false
        $payload['error'] = [string]$_.Exception.Message
        Log-Line ('device fix error: ' + $payload['error'])
    }

    $payload['log'] = @($script:LogLines)
    $payload['warn'] = @($script:Warnings)
    return $payload
}

function Invoke-WorkerUpdateCheck {
    $payload = @{
        ok = $false; error = ''; latest = ''; zipName = ''; zipUrl = ''
        sumsUrl = ''; pageUrl = ''; checkedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
    }

    try {
        $headers = @{ 'User-Agent' = 'DriverTool/' + $ScriptVersion }
        $rel = Invoke-RestMethod -Uri 'https://api.github.com/repos/omar3337x/driver-tool/releases/latest' -Headers $headers -TimeoutSec 20 -ErrorAction Stop
        $payload['latest'] = [string]$rel.tag_name
        $payload['pageUrl'] = [string]$rel.html_url
        foreach ($a in @($rel.assets)) {
            $nm = [string]$a.name
            if ($nm -like 'driver-tool-*.zip') {
                $payload['zipName'] = $nm
                $payload['zipUrl'] = [string]$a.browser_download_url
            }
            if ($nm -eq 'checksums.txt') { $payload['sumsUrl'] = [string]$a.browser_download_url }
        }
        if (-not $payload['latest']) {
            $payload['error'] = 'The release has no tag name.'
        } else {
            $payload['ok'] = $true
        }
        Log-Line ('update check: latest release is ' + [string]$payload['latest'])
    } catch {
        $payload['ok'] = $false
        $payload['error'] = (Get-OneLine $_.Exception.Message)
        Log-Line ('update check failed: ' + [string]$payload['error'])
    }

    $payload['log'] = @($script:LogLines)
    $payload['warn'] = @($script:Warnings)
    return $payload
}

function Get-VendorGuidance {
    param($Sys, $Devices)

    $rows = New-Object System.Collections.ArrayList
    $seen = @{}

    $add = {
        param($Hardware, $Current, $Source, $Label, $Url)
        if (-not $Url) { return }
        $key = ([string]$Hardware) + '|' + ([string]$Url)
        if ($seen.ContainsKey($key)) { return }
        $seen[$key] = $true
        $null = $rows.Add([pscustomobject]@{
            Hardware = [string]$Hardware
            Current  = [string]$Current
            Source   = [string]$Source
            Label    = [string]$Label
            Url      = [string]$Url
        })
    }

    # One row for every device that has a vendor page of its own.
    foreach ($d in $Devices) {
        $v = @{ Name = [string]$d.Vendor; Url = [string]$d.VendorUrl }
        if (-not $v['Name']) {
            $v = Get-HardwareVendor -Name ([string]$d.Name) -Ids ([string]$d.HardwareId) -Maker ([string]$d.Maker)
        }
        if (-not $v['Url']) { continue }
        $null = $add.Invoke(
            (([string]$d.Class) + ': ' + [string]$d.Name),
            (([string]$d.Version + '  ' + [string]$d.Date).Trim()),
            ('Vendor (' + [string]$v['Name'] + ')'),
            ([string]$v['Name'] + ' official driver page'),
            [string]$v['Url'])
    }

    # The maker of this exact model covers everything the vendor does not publish.
    $oem = Get-OemSupport $Sys.Maker
    if ($oem) {
        $modelText = (([string]$Sys.Maker + ' ' + [string]$Sys.ModelExact).Trim())
        if ($Sys.Serial) { $modelText = $modelText + '  (service tag ' + [string]$Sys.Serial + ')' }
        $null = $add.Invoke(('BIOS / firmware: ' + $Sys.BIOS), $Sys.BiosDate, ('Vendor (' + $oem.Name + ')'), ($oem.Name + ' support: BIOS and drivers'), $oem.Url)
        $null = $add.Invoke(('Whole machine: ' + $modelText), '', ('Vendor (' + $oem.Name + ')'), ($oem.Name + ' support page for this model'), $oem.Url)
    }

    $catalog = 'https://www.catalog.update.microsoft.com/Search.aspx?q='
    $null = $add.Invoke('Any device in the table below', '', 'Microsoft', 'Search the Microsoft Update Catalog', ($catalog + [uri]::EscapeDataString('driver')))

    return ,$rows
}

function Get-DriverPolicyFacts {
    $facts = New-Object System.Collections.ArrayList

    $v = $null
    try {
        $v = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -Name 'ExcludeWUDriversInQualityUpdate' -ErrorAction Stop).ExcludeWUDriversInQualityUpdate
    } catch { $v = $null }
    if ($null -eq $v) {
        $null = $facts.Add([pscustomobject]@{ Name = 'ExcludeWUDriversInQualityUpdate'; Value = '(not set)'; Meaning = 'No group policy is blocking driver updates from Windows Update.' })
    } elseif ([int]$v -eq 1) {
        $null = $facts.Add([pscustomobject]@{ Name = 'ExcludeWUDriversInQualityUpdate'; Value = '1'; Meaning = 'Group policy BLOCKS driver updates from Windows Update. Windows Update will not offer drivers until this is cleared.' })
    } else {
        $null = $facts.Add([pscustomobject]@{ Name = 'ExcludeWUDriversInQualityUpdate'; Value = [string]$v; Meaning = 'Policy present but not blocking driver updates.' })
    }

    $s = $null
    try {
        $s = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching' -Name 'SearchOrderConfig' -ErrorAction Stop).SearchOrderConfig
    } catch { $s = $null }
    if ($null -eq $s) {
        $null = $facts.Add([pscustomobject]@{ Name = 'DriverSearching\SearchOrderConfig'; Value = '(not set)'; Meaning = 'Default: Windows may install drivers from Windows Update.' })
    } else {
        $sv = -1
        try { $sv = [int]$s } catch { $sv = -1 }
        $meaning = 'value ' + [string]$s
        if ($sv -eq 0) { $meaning = '0 = never install driver software from Windows Update.' }
        if ($sv -eq 1) { $meaning = '1 = always install the best driver from Windows Update.' }
        if ($sv -eq 2) { $meaning = '2 = install from Windows Update only if the driver is not found on the PC.' }
        if ($sv -eq 4) { $meaning = '4 = device installation settings set to No: Windows Update will not offer drivers.' }
        $null = $facts.Add([pscustomobject]@{ Name = 'DriverSearching\SearchOrderConfig'; Value = [string]$s; Meaning = $meaning })
    }

    try {
        $svc = Get-Service -Name 'wuauserv' -ErrorAction Stop
        $null = $facts.Add([pscustomobject]@{ Name = 'Service wuauserv (Windows Update)'; Value = [string]$svc.Status; Meaning = 'Windows Update service state at the time of the run.' })
    } catch {
        $null = $facts.Add([pscustomobject]@{ Name = 'Service wuauserv (Windows Update)'; Value = 'unknown'; Meaning = 'Could not read the service state.' })
    }

    return ,$facts
}

function Add-HtmlTable {
    param($Lines, $Headers, $Rows)

    $null = $Lines.Add('<table>')
    $head = '<thead><tr>'
    foreach ($x in $Headers) { $head = $head + '<th>' + (Html-Text $x) + '</th>' }
    $head = $head + '</tr></thead>'
    $null = $Lines.Add($head)
    $null = $Lines.Add('<tbody>')

    foreach ($r in $Rows) {
        $line = '<tr>'
        foreach ($c in $r) {
            $isRaw = $false
            if ($c -is [hashtable]) {
                if ($c.ContainsKey('Raw')) { $isRaw = $true }
            }
            if ($isRaw) {
                $line = $line + '<td>' + [string]$c['Raw'] + '</td>'
            } else {
                $line = $line + '<td>' + (Html-Text $c) + '</td>'
            }
        }
        $line = $line + '</tr>'
        $null = $Lines.Add($line)
    }

    $null = $Lines.Add('</tbody></table>')
}

function Get-ProblemFamilyAction {
    param([string]$Family)
    if ($Family -eq 'missing-driver') { return 'install a driver (Windows Update, or one already on this PC), then restart the device' }
    if ($Family -eq 'failed-start') { return 'restart the device, then a different driver if that does not help' }
    if ($Family -eq 'disabled') { return 'turn the device back on' }
    if ($Family -eq 'reboot') { return 'a restart of the PC finishes it' }
    if ($Family -eq 'hardware') { return 'look for the hardware again' }
    if ($Family -eq 'resource') { return 'explain it: BIOS, firmware or a conflict, not a driver install' }
    if ($Family -eq 'blocked') { return 'explain it: signature or block list, not a missing file' }
    return 'restart the device once, then the official page'
}

function Get-StatusCell {
    param([string]$Status)
    if (-not $Status) { return @{ Raw = '<span class="dim">unknown</span>' } }
    if ($Status -eq 'OK') { return @{ Raw = '<span class="ok">OK</span>' } }
    return @{ Raw = ('<span class="bad">' + (Html-Text $Status) + '</span>') }
}

function Write-Reports {
    param($State, [string]$OutDir, [string]$Stamp, [switch]$OpenReport)

    $sys = $State['Sys']
    if ($null -eq $sys) {
        $sys = Get-SystemFacts
        $State['Sys'] = $sys
    }
    $devices = $State['Devices']
    $updates = $State['Updates']
    $results = $State['InstallResults']
    $changes = $State['Changes']
    $wuInfo = $State['WuInfo']
    $mode = [string]$State['Mode']
    $bk = $State['Backup']

    if ($null -eq $devices) { $devices = @() }
    if ($null -eq $updates) { $updates = New-Object System.Collections.ArrayList }
    if ($null -eq $results) { $results = New-Object System.Collections.ArrayList }
    if ($null -eq $changes) { $changes = New-Object System.Collections.ArrayList }

    $links = Get-VendorGuidance -Sys $sys -Devices $devices
    $policy = Get-DriverPolicyFacts

    $problems = @($devices | Where-Object { $_.Status -and $_.Status -ne 'OK' })

    $html = New-Object System.Collections.ArrayList

    $css = 'body{font-family:"Segoe UI",Tahoma,Arial,sans-serif;margin:28px;color:#1b1b1b;background:#fff}' +
           'h1{font-size:22px;margin:0 0 2px}' +
           'h2{font-size:16px;margin:26px 0 8px;border-bottom:1px solid #e3e6ea;padding-bottom:5px}' +
           'table{border-collapse:collapse;width:100%;font-size:13px;margin:6px 0 14px}' +
           'th,td{border:1px solid #e3e6ea;padding:5px 8px;text-align:left;vertical-align:top}' +
           'th{background:#f4f6f8;font-weight:600}' +
           'tr:nth-child(even) td{background:#fbfcfd}' +
           'a{color:#1a56db;text-decoration:none}a:hover{text-decoration:underline}' +
           '.ok{color:#0a7b34;font-weight:600}.bad{color:#b3261e;font-weight:600}.dim{color:#777}' +
           '.box{background:#f6f8fa;border:1px solid #e3e6ea;border-radius:6px;padding:12px 16px;margin:12px 0}' +
           '.meta{color:#555;font-size:13px;margin-bottom:6px}' +
           '.rtl{direction:rtl;text-align:right;font-size:14px;line-height:1.8}' +
           '.small{color:#666;font-size:12px}pre{background:#f6f8fa;border:1px solid #e3e6ea;padding:10px;font-size:12px;overflow:auto}'

    $null = $html.Add('<!DOCTYPE html>')
    $null = $html.Add('<html lang="en"><head><meta charset="utf-8">')
    $null = $html.Add('<title>Driver Tool report - ' + (Html-Text $sys.Machine) + '</title>')
    $null = $html.Add('<style>' + $css + '</style></head><body>')

    $null = $html.Add('<h1>Driver Tool report</h1>')
    $null = $html.Add('<div class="meta">' + (Html-Text $sys.Machine) + ' &middot; ' + (Html-Text $sys.UserName) + ' &middot; ' + (Html-Text $Stamp) + ' &middot; run mode: ' + (Html-Text $mode) + '</div>')

    # Arabic summary
    $null = $html.Add('<div class="box rtl">')
    $null = $html.Add('<b>الخلاصة</b><br>')
    $null = $html.Add('التقرير ده بيسرد كل جهاز على الكمبيوتر مع الدرايفر الحالي: الإصدار والتاريخ والشركة والحالة. وبيسأل Windows Update نفسه عن أي درايفر أحدث متاح للجهاز، ولو اخترت حاجة بيثبّتها بعد تأكيد، وبعدها بيوريك إيه اللي اتغيّر فعلاً.<br>')
    $null = $html.Add('اللي مش بيغطيه: BIOS وfirmware بتتعمل من صفحة الشركة المصنّعة، ودرايفرات كارت الشاشة والـchipset الحقيقية بتيجي من NVIDIA أو AMD أو Intel مش من Windows Update. اللينكات الرسمية في آخر التقرير.<br>')
    $null = $html.Add('الأداة دي مش بتجيب أي ملف من أي موقع تاني، ومش بتثبّت أي حاجة من غير اختيارك، ومش بتعمل ريستارت لوحدها.')
    $null = $html.Add('قبل أي تثبيت، الأداة بتنسخ درايفرات الويندوز الحالية في فولدر <code>Driver Backups</code> على الديسكتوب، ولو النسخ ده فشل مش بتثبّت حاجة خالص.<br>')
    $null = $html.Add('كل جهاز في الجدول مكتوب جنبه اسم الشركة اللي بتعمله، ولينك صفحتها الرسمية لو هي بتنزل الدرايفر بنفسها، والموديل بالظبط والسيريال فوق.<br>')
    $null = $html.Add('</div>')

    # What this run did
    $null = $html.Add('<h2>What this run did</h2>')
    $null = $html.Add('<div class="box">')
    if ($mode -eq 'Install') {
        $installedCount = 0
        foreach ($r in $results) { if ([int]$r['code'] -eq 2 -or [int]$r['code'] -eq 3) { $installedCount = $installedCount + 1 } }
        $null = $html.Add('Install run: ' + [string]$results.Count + ' update(s) attempted, ' + [string]$installedCount + ' reported success. See "Install results" below.<br>')
        if ($bk) {
            if ([bool]$bk.ok) { $null = $html.Add('Before anything was installed, the drivers that were on the PC were copied to a backup folder (details below).<br>') }
            else { $null = $html.Add('The backup did not work, so nothing was installed.<br>') }
        }
    } else {
        $null = $html.Add('Read-only run. Nothing was installed and nothing on this PC was changed.<br>')
    }
    $null = $html.Add([string]$devices.Count + ' devices listed, ' + [string]$problems.Count + ' with a problem, ' + [string]$updates.Count + ' driver update(s) offered by Windows Update.')
    $null = $html.Add('</div>')

    # Backup
    if ($bk) {
        $null = $html.Add('<h2>Backup of the current drivers</h2>')
        $bkResult = 'backup complete'
        if (-not [bool]$bk.ok) { $bkResult = 'backup failed - nothing was installed' }
        $bkRows = New-Object System.Collections.ArrayList
        $null = $bkRows.Add(@('Folder', [string]$bk.folder))
        $null = $bkRows.Add(@('Driver packages copied', [string]$bk.files))
        $null = $bkRows.Add(@('Size on disk', (Get-SizeText $bk.size)))
        $null = $bkRows.Add(@('Copied with', [string]$bk.method))
        $null = $bkRows.Add(@('Restore point', [string]$bk.restorePoint))
        $null = $bkRows.Add(@('Result', $bkResult))
        Add-HtmlTable -Lines $html -Headers @('Item', 'Value') -Rows $bkRows
        $null = $html.Add('<div class="box"><b>If a device stops working after a driver update</b><ol>')
        $null = $html.Add('<li>Device Manager &rarr; right-click the device &rarr; Properties &rarr; Driver &rarr; <b>Roll back driver</b>. This works while Windows still keeps the previous driver, which is usually right after the update.</li>')
        $null = $html.Add('<li>If that button is greyed out: Device Manager &rarr; right-click the device &rarr; Update driver &rarr; Browse my computer &rarr; pick the backup folder above (tick Include subfolders) &rarr; Next.</li>')
        $null = $html.Add('<li>Start &rarr; "Create a restore point" &rarr; System Restore &rarr; choose the point named "Driver Tool".</li>')
        $null = $html.Add('<li>If the screen or the network stops working: hold Shift while clicking Restart to get into Safe Mode, then do step 1 or 2 there.</li>')
        $null = $html.Add('</ol></div>')
        $null = $html.Add('<div class="box rtl"><b>لو حصلت مشكلة بعد تثبيت درايفر</b><br>')
        $null = $html.Add('قبل أي تثبيت، الأداة بتنسخ درايفرات الويندوز الحالية في فولدر <code>Driver Backups</code> على الديسكتوب، وجواه ملف <code>how-to-restore.txt</code> فيه نفس الخطوات دي. النسخ بيحصل بـWindows نفسه، ومفيش أي تحميل من النت.<br>')
        $null = $html.Add('أسهل رجوع: من Device Manager، رايت كليك على الجهاز، Properties، تبويب Driver، وبعدين Roll back driver. لو الزرار مش متاح، اختار Update driver وبعدها Browse my computer وحدد فولدر النسخة الاحتياطية. ولو الجهاز نفسه بايظ، استخدم System Restore أو ادخل Safe Mode بـShift + Restart.<br>')
        $null = $html.Add('</div>')
    }

    # System
    $null = $html.Add('<h2>This computer</h2>')
    $sysRows = New-Object System.Collections.ArrayList
    $null = $sysRows.Add(@('Windows', $sys.OS))
    $null = $sysRows.Add(@('Make and model', ($sys.Maker + ' ' + $sys.ModelExact).Trim()))
    if ($sys.Product) { $null = $sysRows.Add(@('Model as Windows reports it', [string]$sys.Model)) }
    if ($sys.Serial) { $null = $sysRows.Add(@('Service tag / serial', [string]$sys.Serial)) }
    if ($sys.Board) { $null = $sysRows.Add(@('Main board', [string]$sys.Board)) }
    $null = $sysRows.Add(@('Processor', $sys.CPU))
    $null = $sysRows.Add(@('Memory', $sys.RAM))
    $null = $sysRows.Add(@('BIOS', ($sys.BIOS + '  ' + $sys.BIOSDate).Trim()))
    $null = $sysRows.Add(@('Graphics', $sys.GPU))
    $null = $sysRows.Add(@('Graphics driver', $sys.GPUDriver))
    Add-HtmlTable -Lines $html -Headers @('Item', 'Value') -Rows $sysRows

    # Updates
    $null = $html.Add('<h2>Driver updates from Windows Update</h2>')
    if ($updates.Count -gt 0) {
        $upRows = New-Object System.Collections.ArrayList
        foreach ($u in $updates) {
            $devName = ''
            if ($u.DeviceName) { $devName = $u.DeviceName }
            $null = $upRows.Add(@(
                [string]$u.Index,
                [string]$u.Title,
                [string]$u.Version,
                [string]$u.SizeText,
                $devName,
                [string]$u.VersionDate
            ))
        }
        Add-HtmlTable -Lines $html -Headers @('#', 'Update', 'Version', 'Size', 'Device on this PC', 'Driver date') -Rows $upRows
    } else {
        $null = $html.Add('<div class="box">Windows Update is not offering a newer driver for this PC right now.')
        if ($wuInfo) {
            if ($wuInfo['error']) { $null = $html.Add('<br>Last search message: ' + (Html-Text $wuInfo['error'])) }
        }
        $null = $html.Add('<br>That is normal. Windows Update only carries drivers that a vendor has published to it, and it never carries BIOS or firmware. For graphics, chipset and BIOS use the official vendor pages at the end of this report.</div>')
    }

    # Install results
    if ($results.Count -gt 0) {
        $null = $html.Add('<h2>Install results</h2>')
        $resRows = New-Object System.Collections.ArrayList
        foreach ($r in $results) {
            $note = [string]$r['note']
            $null = $resRows.Add(@(
                [string]$r['title'],
                [string]$r['download'],
                [string]$r['install'],
                [string]$r['hresult'],
                (([string]$r['reboot']) -replace 'True', 'yes' -replace 'False', 'no'),
                $note
            ))
        }
        Add-HtmlTable -Lines $html -Headers @('Update', 'Download', 'Install', 'Error code', 'Restart needed', 'Note') -Rows $resRows
    }

    # Changes
    if ($changes.Count -gt 0) {
        $null = $html.Add('<h2>What changed on the devices</h2>')
        $chRows = New-Object System.Collections.ArrayList
        foreach ($c in $changes) {
            $null = $chRows.Add(@(
                [string]$c.Name,
                [string]$c.Class,
                (([string]$c.OldVersion) + '  ' + [string]$c.OldDate).Trim(),
                (([string]$c.NewVersion) + '  ' + [string]$c.NewDate).Trim(),
                [string]$c.OldStatus,
                [string]$c.NewStatus
            ))
        }
        Add-HtmlTable -Lines $html -Headers @('Device', 'Class', 'Before', 'After', 'Status before', 'Status after') -Rows $chRows
        $null = $html.Add('<div class="small">A driver version can stay the same until the PC restarts. If nothing changed here and an install reported success, restart and check again.</div>')
    }

    # Problems
    if ($problems.Count -gt 0) {
        $null = $html.Add('<h2>Devices with a problem</h2>')
        $pRows = New-Object System.Collections.ArrayList
        foreach ($p in $problems) {
            $pCode = -1
            try { $pCode = [int]$p.Problem } catch { $pCode = -1 }
            $pName = Get-ProblemName $pCode
            $pDisabled = ([string]$p.Status -eq 'Disabled')
            $pFamily = Get-ProblemFamily -Name $pName -Code $pCode -HasDriver ([bool]$p.Version) -Disabled $pDisabled -Status ([string]$p.Status)
            $codeCell = [string]$p.Problem
            if ($pName) { $codeCell = $pName + ' (' + [string]$pCode + ')' }
            $null = $pRows.Add(@(
                [string]$p.Name,
                [string]$p.Class,
                (Get-StatusCell $p.Status),
                $codeCell,
                $pFamily,
                (Get-ProblemFamilyAction $pFamily),
                [string]$p.Version,
                [string]$p.Provider
            ))
        }
        Add-HtmlTable -Lines $html -Headers @('Device', 'Class', 'Status', 'Problem code', 'Kind of problem', 'What the tool can do', 'Driver version', 'Provider') -Rows $pRows
        $null = $html.Add('<div class="small">The tool classifies the code by its documented name and by the state of the device, so a code it has never seen still lands in the right kind. Right-click a device in the window to fix it, or press Fix all safe.</div>')
    }

    # Fix attempts
    $fixes = $State['FixAttempts']
    if ($null -ne $fixes -and $fixes.Count -gt 0) {
        $null = $html.Add('<h2>What the tool tried on problem devices</h2>')
        $fRows = New-Object System.Collections.ArrayList
        foreach ($fx in $fixes) {
            $null = $fRows.Add(@(
                [string]$fx['device'],
                [string]$fx['class'],
                [string]$fx['before'],
                [string]$fx['action'],
                [string]$fx['result'],
                [string]$fx['after']
            ))
        }
        Add-HtmlTable -Lines $html -Headers @('Device', 'Class', 'Before', 'Step', 'Result', 'After') -Rows $fRows
        $null = $html.Add('<div class="small">Every step here was started by hand and nothing was deleted. A step that did not change anything is listed too, so the next person can see what was already tried.</div>')
    }

    # All devices
    $null = $html.Add('<h2>All devices and current drivers</h2>')
    $dRows = New-Object System.Collections.ArrayList
    foreach ($d in $devices) {
        $pageCell = @{ Raw = '<span class="dim">-</span>' }
        if ($d.VendorUrl) {
            $pageCell = @{ Raw = ('<a href="' + (Html-Text $d.VendorUrl) + '" target="_blank">' + (Html-Text ([string]$d.Vendor)) + '</a>') }
        } elseif ($d.Vendor) {
            $pageCell = [string]$d.Vendor + ' (maker)'
        }
        $null = $dRows.Add(@(
            [string]$d.Name,
            [string]$d.Class,
            (Get-StatusCell $d.Status),
            [string]$d.Version,
            [string]$d.Date,
            [string]$d.Provider,
            [string]$d.Inf,
            $pageCell
        ))
    }
    Add-HtmlTable -Lines $html -Headers @('Device', 'Class', 'Status', 'Driver version', 'Driver date', 'Provider', 'INF', 'Official page') -Rows $dRows
    $null = $html.Add('<div class="small">The last column opens that vendor''s own driver page where the vendor publishes one. Where it says "maker", the driver comes from the PC maker for this exact model, not from the vendor.</div>')

    # Vendor pages
    $null = $html.Add('<h2>Where the real driver comes from</h2>')
    $null = $html.Add('<div class="small">Windows Update is not the source for these. These are the official vendor pages only.</div>')
    $vRows = New-Object System.Collections.ArrayList
    foreach ($l in $links) {
        $cell = @{ Raw = ('<a href="' + (Html-Text $l.Url) + '" target="_blank">' + (Html-Text $l.Label) + '</a>') }
        $null = $vRows.Add(@([string]$l.Hardware, [string]$l.Current, [string]$l.Source, $cell))
    }
    Add-HtmlTable -Lines $html -Headers @('Hardware', 'Current driver', 'Source', 'Official page') -Rows $vRows

    # Diagnostics
    $null = $html.Add('<h2>Diagnostics</h2>')
    $diag = New-Object System.Collections.ArrayList
    foreach ($p in $policy) {
        $null = $diag.Add(@([string]$p.Name, [string]$p.Value, [string]$p.Meaning))
    }
    if ($wuInfo) {
        $null = $diag.Add(@('Windows Update search', [string]$wuInfo['criteria'], 'Query used for the driver search.'))
        if ($wuInfo['error']) { $null = $diag.Add(@('Windows Update message', [string]$wuInfo['error'], 'Last error reported by the search.')) }
    }
    $null = $diag.Add(@('Windows Update items seen', [string]$State['WuRawCount'], 'Everything the last search returned, before filtering to drivers.'))
    $null = $diag.Add(@('Tool version', [string]$ScriptVersion, 'Version of the tool that wrote this report.'))
    $up = $State['UpdateInfo']
    if ($up) {
        $null = $diag.Add(@('Latest release on GitHub', [string]$up['latest'], 'Checked ' + [string]$up['checkedAt'] + ' (at most once a day).'))
    }
    $logPathText = [string]$script:LogPath
    if (-not $logPathText) { $logPathText = '(no log file could be created)' }
    $null = $diag.Add(@('Log file', $logPathText, 'Every run appends its steps, warnings and errors to this file.'))
    Add-HtmlTable -Lines $html -Headers @('Item', 'Value', 'Meaning') -Rows $diag

    if ($script:Warnings.Count -gt 0) {
        $null = $html.Add('<h2>Warnings during this run</h2><ul>')
        foreach ($w in $script:Warnings) { $null = $html.Add('<li>' + (Html-Text $w) + '</li>') }
        $null = $html.Add('</ul>')
    }

    # Limits
    $null = $html.Add('<h2>What this tool does not do</h2>')
    $null = $html.Add('<ul>')
    $null = $html.Add('<li>It does not download drivers from anywhere except Windows Update.</li>')
    $null = $html.Add('<li>It does not update BIOS or firmware. That is done from the maker page linked above.</li>')
    $null = $html.Add('<li>It does not install vendor graphics or chipset packages. Those are the vendor links above.</li>')
    $null = $html.Add('<li>It does not restart the PC. It tells you when a restart is needed.</li>')
    $null = $html.Add('<li>It does not put an old driver back for you. It copies the current drivers out first and the steps above say how to use that copy.</li>')
    $null = $html.Add('<li>It cannot offer a driver that no vendor has published to Windows Update for this device.</li>')
    $null = $html.Add('<li>It needs an internet connection to search Windows Update.</li>')
    $null = $html.Add('</ul>')

    # Log
    $null = $html.Add('<h2>Run log</h2><pre>')
    foreach ($line in $script:LogLines) { $null = $html.Add((Html-Text $line)) }
    $null = $html.Add('</pre>')
    $null = $html.Add('<div class="small">Driver Tool ' + $ScriptVersion + ' &middot; report written ' + (Html-Text ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))) + '</div>')
    $null = $html.Add('</body></html>')

    $htmlPath = Join-Path $OutDir ('driver-report-' + $Stamp + '.html')
    $enc = New-Object System.Text.UTF8Encoding($true)
    try {
        [System.IO.File]::WriteAllText($htmlPath, ($html -join "`r`n"), $enc)
        Ok-Line ('Report written: ' + $htmlPath)
    } catch {
        Warn-Line ('Could not write the HTML report: ' + $_.Exception.Message)
    }

    # plain text log
    $txt = New-Object System.Collections.ArrayList
    $null = $txt.Add('Driver Tool ' + $ScriptVersion + ' - run log')
    $null = $txt.Add('Started : ' + $StartedAt.ToString('yyyy-MM-dd HH:mm:ss'))
    $null = $txt.Add('Machine : ' + $sys.Machine + '  (' + $sys.Maker + ' ' + $sys.ModelExact + ')')
    if ($sys.Serial) { $null = $txt.Add('Serial  : ' + [string]$sys.Serial) }
    $null = $txt.Add('Windows : ' + $sys.OS)
    $null = $txt.Add('Mode    : ' + $mode)
    $null = $txt.Add('Devices : ' + [string]$devices.Count + '   Problems: ' + [string]$problems.Count + '   Updates: ' + [string]$updates.Count)
    if ($bk) {
        $null = $txt.Add('Backup  : ' + [string]$bk.folder + '  (' + [string]$bk.files + ' driver package(s), ' + (Get-SizeText $bk.size) + ')')
        $null = $txt.Add('Restore : ' + [string]$bk.restorePoint)
    }
    $null = $txt.Add('')
    $null = $txt.Add('--- Driver updates offered by Windows Update ---')
    if ($updates.Count -eq 0) { $null = $txt.Add('(none)') }
    foreach ($u in $updates) {
        $null = $txt.Add('[' + [string]$u.Index + '] ' + [string]$u.Title + '  version ' + [string]$u.Version + '  ' + [string]$u.SizeText)
    }
    $null = $txt.Add('')
    $null = $txt.Add('--- Install results ---')
    if ($results.Count -eq 0) { $null = $txt.Add('(nothing was installed in this run)') }
    foreach ($r in $results) {
        $null = $txt.Add([string]$r['title'] + '  ->  ' + [string]$r['install'] + '  ' + [string]$r['hresult'] + '  ' + [string]$r['note'])
    }
    $null = $txt.Add('')
    $null = $txt.Add('--- Device fix attempts ---')
    $fixesTxt = $State['FixAttempts']
    if ($null -eq $fixesTxt -or $fixesTxt.Count -eq 0) { $null = $txt.Add('(no fix was attempted in this run)') }
    if ($null -ne $fixesTxt) {
        foreach ($fx in $fixesTxt) {
            $null = $txt.Add([string]$fx['device'] + '  ' + [string]$fx['before'] + '  ->  ' + [string]$fx['action'] + '  ->  ' + [string]$fx['after'] + '  (' + [string]$fx['result'] + ')')
        }
    }
    $null = $txt.Add('')
    $null = $txt.Add('--- Devices ---')
    foreach ($d in $devices) {
        $null = $txt.Add(([string]$d.Class).PadRight(18) + ([string]$d.Status).PadRight(9) + ([string]$d.Version).PadRight(22) + ([string]$d.Date).PadRight(12) + ([string]$d.Provider).PadRight(24) + [string]$d.Name)
    }
    $null = $txt.Add('')
    $null = $txt.Add('--- Log ---')
    foreach ($line in $script:LogLines) { $null = $txt.Add($line) }

    $txtPath = Join-Path $OutDir ('driver-report-' + $Stamp + '.txt')
    try {
        [System.IO.File]::WriteAllText($txtPath, ($txt -join "`r`n"), $enc)
    } catch { }

    $State['ReportPath'] = $htmlPath

    if ($OpenReport) {
        try { Start-Process -FilePath $htmlPath | Out-Null } catch { }
    }

    return $htmlPath
}

function Invoke-BuildExe {
    $script:BuildExitCode = 1
    $here = ''
    if ($PSCommandPath) { $here = Split-Path -Parent $PSCommandPath } else { $here = (Get-Location).Path }
    $src = Join-Path $here 'DriverTool.ps1'
    $out = Join-Path $here 'DriverTool.exe'

    Write-Host ''
    Write-Host 'Driver Tool - build DriverTool.exe' -ForegroundColor Cyan
    Write-Host ('-' * 70) -ForegroundColor DarkGray
    Write-Host 'Builds DriverTool.exe next to these files. You only need to do this once.'
    Write-Host 'It downloads the ps2exe module from the official Microsoft PowerShell Gallery'
    Write-Host '(powershellgallery.com) and installs it for the current user only.'
    Write-Host 'No administrator rights are needed and nothing else on the PC is changed.'
    Write-Host ''

    if (-not (Test-Path -LiteralPath $src)) {
        Write-Host ('DriverTool.ps1 was not found here: ' + $src) -ForegroundColor Red
        Log-Line ('build: DriverTool.ps1 not found next to the build file: ' + $src)
        return
    }

    Write-Host ('PowerShell : ' + $PSVersionTable.PSVersion.ToString())
    Write-Host ('Source     : ' + $src)
    Write-Host ('Output     : ' + $out)
    Write-Host ''

    try {
        $proto = [Net.ServicePointManager]::SecurityProtocol
        [Net.ServicePointManager]::SecurityProtocol = $proto -bor [Net.SecurityProtocolType]::Tls12
    } catch { }

    Write-Host '[1/4] NuGet package provider...'
    $nugetOk = $false
    try { if (Get-PackageProvider -Name NuGet -ErrorAction Stop) { $nugetOk = $true } } catch { $nugetOk = $false }
    if (-not $nugetOk) {
        Write-Host '      not installed yet, installing it for the current user...'
        try {
            $null = Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser -ErrorAction Stop
            $nugetOk = $true
        } catch {
            try {
                $null = Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -ErrorAction Stop
                $nugetOk = $true
            } catch {
                Write-Host ('      could not install NuGet: ' + $_.Exception.Message) -ForegroundColor Red
                Log-Line ('build: could not install the NuGet provider: ' + $_.Exception.Message)
                Write-Host '      Without it the module cannot be downloaded. Check the internet connection,'
                Write-Host '      a proxy, or a firewall that blocks powershellgallery.com.'
                return
            }
        }
    }
    Write-Host '      ok'

    Write-Host '[2/4] PowerShell Gallery...'
    $repo = $null
    try { $repo = Get-PSRepository -Name PSGallery -ErrorAction Stop } catch { $repo = $null }
    if ($null -eq $repo) {
        try {
            Register-PSRepository -Default -ErrorAction Stop
            $repo = Get-PSRepository -Name PSGallery -ErrorAction Stop
        } catch { $repo = $null }
    }
    if ($null -eq $repo) {
        Write-Host '      PSGallery is not registered on this PC and could not be added.' -ForegroundColor Red
        Log-Line 'build: PSGallery is not registered and could not be added'
        Write-Host '      In PowerShell run: Register-PSRepository -Default'
        return
    }
    try {
        if ([string]$repo.InstallationPolicy -ne 'Trusted') {
            Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction Stop
            Write-Host '      marked PSGallery as trusted for this user, so it does not ask every time'
        }
    } catch { }
    Write-Host '      ok'

    Write-Host '[3/4] ps2exe module...'
    $mod = $null
    try { $mod = Get-Module -ListAvailable -Name ps2exe -ErrorAction SilentlyContinue } catch { $mod = $null }
    if (-not $mod) {
        Write-Host '      not installed yet, downloading it for the current user...'
        try {
            Install-Module -Name ps2exe -Scope CurrentUser -Force -AllowClobber -Confirm:$false -ErrorAction Stop
        } catch {
            Write-Host ('      install failed: ' + $_.Exception.Message) -ForegroundColor Red
            Log-Line ('build: ps2exe install failed: ' + $_.Exception.Message)
            Write-Host '      If it mentions the gallery or the network, powershellgallery.com is blocked here.'
            Write-Host '      If it mentions ExecutionPolicy, open a normal PowerShell window and run:'
            Write-Host '        Install-Module ps2exe -Scope CurrentUser -Force'
            return
        }
    }
    try { Import-Module ps2exe -ErrorAction Stop } catch {
        Write-Host ('      the module is installed but could not be loaded: ' + $_.Exception.Message) -ForegroundColor Red
        Log-Line ('build: ps2exe could not be loaded: ' + $_.Exception.Message)
        return
    }
    $cmd = Get-Command Invoke-PS2EXE -ErrorAction SilentlyContinue
    if (-not $cmd) { $cmd = Get-Command ps2exe -ErrorAction SilentlyContinue }
    if (-not $cmd) {
        Write-Host '      the module loaded but Invoke-PS2EXE is not there.' -ForegroundColor Red
        Log-Line 'build: the ps2exe module has no Invoke-PS2EXE command'
        return
    }
    Write-Host '      ok'

    Write-Host '[4/4] Compiling...'
    $ver4 = Get-FourPartVersion $ScriptVersion

    $icoFile = ''
    $icoTry = Join-Path $here 'DriverTool.ico'
    if (Test-Path -LiteralPath $icoTry) { $icoFile = $icoTry }

    Write-Host ('      version ' + $ver4)

    $built = $false
    try {
        $full = @{ inputFile = $src; outputFile = $out; noConsole = $true; sta = $true; title = 'Driver Tool'; description = 'Devices, drivers and fixes for this Windows PC'; product = 'Driver Tool'; version = $ver4 }
        if ($icoFile) { $full['iconFile'] = $icoFile }
        Invoke-PS2EXE @full
        $built = $true
    } catch {
        Write-Host ('      first attempt failed: ' + $_.Exception.Message)
        Write-Host '      retrying with the minimum options...'
        try {
            $minimal = @{ inputFile = $src; outputFile = $out; noConsole = $true; sta = $true; version = $ver4 }
            if ($icoFile) { $minimal['iconFile'] = $icoFile }
            Invoke-PS2EXE @minimal
            $built = $true
        } catch {
            Write-Host ('      build failed: ' + $_.Exception.Message) -ForegroundColor Red
            Log-Line ('build: compile failed: ' + $_.Exception.Message)
            Write-Host '      The compiler needs .NET Framework 4.x, which is part of Windows 10 and 11.'
            return
        }
    }

    if (-not (Test-Path -LiteralPath $out)) {
        Write-Host '      the compiler reported success but no exe was written.' -ForegroundColor Red
        Log-Line 'build: the compiler reported success but no exe was written'
        return
    }

    $size = 0
    try { $size = (Get-Item -LiteralPath $out).Length } catch { $size = 0 }
    $sizeKb = '?'
    try { $sizeKb = ([math]::Round($size / 1KB, 0)).ToString() } catch { $sizeKb = '?' }

    Write-Host ''
    Write-Host ('Done: ' + $out) -ForegroundColor Green
    Log-Line ('build: ok, exe written to ' + $out)
    Write-Host ('Size: ' + $sizeKb + ' KB')
    Write-Host ''
    Write-Host 'From now on double-click DriverTool.exe.'
    Write-Host 'Keep DriverTool.ps1 in the same folder: the exe uses it for the background'
    Write-Host 'scan and for the install step.'
    Write-Host 'The ps2exe module stays installed for this user. To remove it:'
    Write-Host '  Uninstall-Module ps2exe'
    $script:BuildExitCode = 0
}

# =====================================================================
# Worker mode: background search / install, writes a JSON result file
# =====================================================================
if ($Mode -eq 'Worker') {
    Initialize-Log -Role ('worker-' + ([string]$WorkerTask).ToLowerInvariant())
    Log-Line ('worker start: task ' + [string]$WorkerTask)
    $payload = $null
    try {
        if ($WorkerTask -eq 'Install') {
            $payload = Invoke-WorkerInstall -PicksPath $PickFile
        } elseif ($WorkerTask -eq 'Backup') {
            $payload = Invoke-WorkerBackup
        } elseif ($WorkerTask -eq 'DeviceFix') {
            $payload = Invoke-WorkerDeviceFix -PickPath $PickFile
        } elseif ($WorkerTask -eq 'UpdateCheck') {
            $payload = Invoke-WorkerUpdateCheck
        } else {
            $payload = Invoke-WorkerSearch
        }
    } catch {
        $payload = @{ ok = $false; error = [string]$_.Exception.Message; criteria = ''; rawCount = 0; items = @(); results = @(); rebootRequired = $false }
    }
    try { Write-WorkerFile -Path $OutFile -Payload $payload } catch {
        Log-Line ('worker could not write its result file: ' + $_.Exception.Message)
    }
    Log-Line ('worker done: task ' + [string]$WorkerTask)
    exit 0
}

# =====================================================================
# Launch mode: start the window with no console at all, and still report failure
# =====================================================================
if ($Mode -eq 'Launch') {
    Initialize-Log -Role 'launch'
    Log-Line 'launch: starting the window'
    $crashLog = ''
    try { $crashLog = Join-Path ([Environment]::GetFolderPath('Desktop')) 'driver-tool-error.txt' } catch { $crashLog = '' }
    if ($crashLog) {
        try { if (Test-Path -LiteralPath $crashLog) { Remove-Item -LiteralPath $crashLog -Force -ErrorAction SilentlyContinue } } catch { }
    }

    $selfPath = Get-SelfPath
    $inner = '-NoProfile -ExecutionPolicy Bypass -STA -File "' + $selfPath + '" -Mode Gui'
    $innerExe = ''
    if ($selfPath -and ($selfPath -like '*.exe')) { $innerExe = $selfPath }
    $rc = 1
    $startError = ''
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        if ($innerExe) {
            $psi.FileName = $innerExe
            $psi.Arguments = ''
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            try { $psi.EnvironmentVariables['DRIVERTOOL_MODE'] = 'Gui' } catch { }
        } else {
            $psi.FileName = 'powershell.exe'
            $psi.Arguments = $inner
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
        }
        try { $psi.WorkingDirectory = (Split-Path -Parent $PSCommandPath) } catch { }
        $proc = [System.Diagnostics.Process]::Start($psi)
        if ($proc) {
            $proc.WaitForExit()
            try { $rc = [int]$proc.ExitCode } catch { $rc = 1 }
        }
    } catch {
        $startError = [string]$_.Exception.Message
        $rc = 1
    }

    if ($rc -ne 0) {
        $detail = ''
        $alreadyShown = $false
        if ($crashLog) {
            try { if (Test-Path -LiteralPath $crashLog) { $detail = [System.IO.File]::ReadAllText($crashLog) } } catch { $detail = '' }
        }
        if ($detail -and ($detail -like '*shown-to-user: yes*')) { $alreadyShown = $true }
        if (-not $alreadyShown) {
            if ($detail) {
                $lines = @($detail -split "`r`n")
                if ($lines.Count -gt 6) {
                    $detail = ($lines[0..5] -join "`r`n") + "`r`n" + '(full text in driver-tool-error.txt on the Desktop)'
                }
            } else {
                $detail = 'Driver Tool could not open its window.'
                if ($startError) { $detail = $detail + "`r`n`r`n" + $startError }
                $detail = $detail + "`r`n`r`nTo see the exact message, run this in a PowerShell window:" + "`r`n" + 'powershell -NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -Mode Gui'
            }
            try {
                Add-Type -AssemblyName System.Windows.Forms
                [System.Windows.Forms.MessageBox]::Show($detail, 'Driver Tool', 'OK', 'Error') | Out-Null
            } catch { }
        }
    }
    Log-Line ('launch: window exited with code ' + [string]$rc)
    exit 0
}

# =====================================================================
# Build mode: compile DriverTool.exe once, on this PC
# =====================================================================
if ($Mode -eq 'Build') {
    Initialize-Log -Role 'build'
    Log-Line ('build: started from ' + [string]$PSCommandPath)
    try { Invoke-BuildExe } catch { Log-Line ('build: exception ' + $_.Exception.Message) }
    Log-Line ('build: finished with code ' + [string]$script:BuildExitCode)
    exit $script:BuildExitCode
}

# =====================================================================
# Anything that goes wrong from here on: log it, show it, never fail silently
# =====================================================================
trap {
    $msg = [string]$_.Exception.Message
    Log-Line ('FATAL: ' + $msg + ' | ' + [string]$_.ScriptStackTrace)
    $shown = 'no'
    try {
        [System.Windows.Forms.MessageBox]::Show(('Driver Tool stopped.' + "`r`n`r`n" + $msg), 'Driver Tool', 'OK', 'Error') | Out-Null
        $shown = 'yes'
    } catch { }
    try {
        $logPath = Join-Path ([Environment]::GetFolderPath('Desktop')) 'driver-tool-error.txt'
        [System.IO.File]::WriteAllText($logPath, ('Driver Tool stopped.' + "`r`n" + $msg + "`r`n`r`nshown-to-user: " + $shown + "`r`n" + [string]$_.ScriptStackTrace))
    } catch { }
    exit 1
}

# =====================================================================
# One window at a time. The watchdog and the background workers run the same
# program, so only the window takes this lock.
# =====================================================================
$script:SingleInstance = $null
if ($Mode -eq 'Gui') {
    $gotLock = $true
    try {
        $created = $false
        $m = [System.Threading.Mutex]::new($true, 'Local\DriverTool.OneWindow', [ref]$created)
        $script:SingleInstance = $m
        $gotLock = [bool]$created
    } catch { $gotLock = $true }

    if (-not $gotLock) {
        Log-Line 'another window is already open, bringing it to the front'
        $brought = $false
        try {
            $sig = '[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd); [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);'
            try { Add-Type -Namespace DriverTool -Name Window -MemberDefinition $sig -ErrorAction Stop } catch { }
            $others = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID -and $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -eq 'Driver Tool' })
            foreach ($p in $others) {
                try { [DriverTool.Window]::ShowWindow($p.MainWindowHandle, 9) | Out-Null } catch { }
                try { [DriverTool.Window]::SetForegroundWindow($p.MainWindowHandle) | Out-Null } catch { }
                $brought = $true
                Log-Line ('brought forward the window of pid ' + [string]$p.Id)
                break
            }
        } catch { $brought = $false }

        $msg = 'Driver Tool is already open.'
        if ($brought) { $msg = $msg + "`r`n`r`n" + 'That window has been brought to the front.' }
        else { $msg = $msg + "`r`n`r`n" + 'Look for it on the taskbar.' }
        try {
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.MessageBox]::Show($msg, 'Driver Tool', 'OK', 'Information') | Out-Null
        } catch { }
        exit 0
    }
}

# =====================================================================
# Window
# =====================================================================
$S = @{}
$S['Busy'] = $false
$S['Sys'] = $null
$S['Devices'] = @()
$S['Updates'] = New-Object System.Collections.ArrayList
$S['InstallResults'] = New-Object System.Collections.ArrayList
$S['Changes'] = New-Object System.Collections.ArrayList
$S['WuInfo'] = $null
$S['WuRawCount'] = 0
$S['Mode'] = 'Scan'
$S['ReportPath'] = ''
$S['WorkerOut'] = ''
$S['WorkerKind'] = ''
$S['WorkerStart'] = Get-Date
$S['Timer'] = $null
$S['Before'] = @()
$S['Backup'] = $null
$S['PickPath'] = ''
$S['FixAttempts'] = New-Object System.Collections.ArrayList
$S['WorkerProc'] = $null
$S['UpdateInfo'] = $null
$S['UpdateOut'] = ''
$S['UpdateTimer'] = $null
$S['OutDir'] = Get-OutDir
$S['Stamp'] = $Stamp
$S['Shown'] = 0
$S['ScriptPath'] = Get-WorkerScript

Initialize-Log -Role 'gui' -Rotate
Log-Line ('run start: version ' + $ScriptVersion + '; windows ' + [Environment]::OSVersion.Version.ToString() + '; powershell ' + $PSVersionTable.PSVersion.ToString() + '; admin ' + [string](Test-Admin) + '; pid ' + [string]$PID)
Log-Line ('log file: ' + [string]$script:LogPath)

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
} catch {
    Log-Line ('ERROR loading the Windows interface: ' + $_.Exception.Message)
    try {
        $errPath = Join-Path $S['OutDir'] 'driver-tool-error.txt'
        [System.IO.File]::WriteAllText($errPath, 'Driver Tool could not load the Windows interface.' + "`r`n" + [string]$_.Exception.Message)
    } catch { }
    exit 1
}

[System.Windows.Forms.Application]::EnableVisualStyles()
try { [System.Windows.Forms.Application]::SetCompatibleTextRenderingDefault($false) } catch { }

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Driver Tool'
$form.ClientSize = New-Object System.Drawing.Size(966, 726)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.ShowInTaskbar = $true
$form.WindowState = 'Normal'
$form.BackColor = [System.Drawing.Color]::FromArgb(243, 245, 248)
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

$iconPath = Get-AppIconPath
if ($iconPath) {
    try { $form.Icon = New-Object System.Drawing.Icon($iconPath) } catch { }
} else {
    $selfExe = Get-SelfPath
    if ($selfExe -and ($selfExe -like '*.exe')) {
        try { $form.Icon = [System.Drawing.Icon]::ExtractAssociatedIcon($selfExe) } catch { }
    }
}

$header = New-Object System.Windows.Forms.Panel
$header.Location = New-Object System.Drawing.Point(0, 0)
$header.Size = New-Object System.Drawing.Size(966, 76)
$header.BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
$form.Controls.Add($header)

$accent = New-Object System.Windows.Forms.Panel
$accent.Location = New-Object System.Drawing.Point(0, 76)
$accent.Size = New-Object System.Drawing.Size(966, 3)
$accent.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$form.Controls.Add($accent)

$picLogo = New-Object System.Windows.Forms.PictureBox
$picLogo.Location = New-Object System.Drawing.Point(16, 19)
$picLogo.Size = New-Object System.Drawing.Size(40, 40)
$picLogo.SizeMode = 'Zoom'
$picLogo.BackColor = [System.Drawing.Color]::Transparent
if ($iconPath) {
    try { $picLogo.Image = [System.Drawing.Image]::FromFile($iconPath) } catch { }
} elseif ($form.Icon) {
    try { $picLogo.Image = $form.Icon.ToBitmap() } catch { }
}
$header.Controls.Add($picLogo)

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'Driver Tool'
$lblTitle.ForeColor = [System.Drawing.Color]::White
$lblTitle.Font = New-Object System.Drawing.Font('Segoe UI', 15, [System.Drawing.FontStyle]::Bold)
$lblTitle.Location = New-Object System.Drawing.Point(68, 14)
$lblTitle.AutoSize = $true
$header.Controls.Add($lblTitle)

$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Text = 'Devices, drivers and fixes for this PC   ·   version ' + $ScriptVersion
$lblSub.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$lblSub.Location = New-Object System.Drawing.Point(70, 45)
$lblSub.AutoSize = $true
$header.Controls.Add($lblSub)

$lblMachine = New-Object System.Windows.Forms.Label
$lblMachine.Text = ''
$lblMachine.ForeColor = [System.Drawing.Color]::FromArgb(203, 213, 225)
$lblMachine.TextAlign = 'MiddleRight'
$lblMachine.Location = New-Object System.Drawing.Point(596, 27)
$lblMachine.Size = New-Object System.Drawing.Size(350, 24)
$header.Controls.Add($lblMachine)

$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Text = 'Starting...'
$lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$lblStatus.Location = New-Object System.Drawing.Point(18, 90)
$lblStatus.Size = New-Object System.Drawing.Size(600, 20)
$form.Controls.Add($lblStatus)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Location = New-Object System.Drawing.Point(626, 92)
$bar.Size = New-Object System.Drawing.Size(110, 16)
$bar.Style = 'Marquee'
$bar.MarqueeAnimationSpeed = 25
$bar.Visible = $false
$form.Controls.Add($bar)

$btnScan = New-Object System.Windows.Forms.Button
$btnScan.Text = 'Start scan'
$btnScan.Location = New-Object System.Drawing.Point(748, 88)
$btnScan.Size = New-Object System.Drawing.Size(100, 28)
$btnScan.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$btnScan.ForeColor = [System.Drawing.Color]::White
$btnScan.FlatStyle = 'Flat'
$btnScan.FlatAppearance.BorderSize = 0
$form.Controls.Add($btnScan)

$btnStop = New-Object System.Windows.Forms.Button
$btnStop.Text = 'Stop'
$btnStop.Location = New-Object System.Drawing.Point(858, 88)
$btnStop.Size = New-Object System.Drawing.Size(90, 28)
$btnStop.Enabled = $false
$form.Controls.Add($btnStop)

$grpUpdates = New-Object System.Windows.Forms.GroupBox
$grpUpdates.Text = '  Driver updates available from Windows Update'
$grpUpdates.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$grpUpdates.Location = New-Object System.Drawing.Point(16, 126)
$grpUpdates.Size = New-Object System.Drawing.Size(934, 206)
$form.Controls.Add($grpUpdates)

$lvUpdates = New-Object System.Windows.Forms.ListView
$lvUpdates.Location = New-Object System.Drawing.Point(14, 24)
$lvUpdates.Size = New-Object System.Drawing.Size(906, 128)
$lvUpdates.View = 'Details'
$lvUpdates.CheckBoxes = $true
$lvUpdates.FullRowSelect = $true
$lvUpdates.MultiSelect = $true
$lvUpdates.GridLines = $false
$lvUpdates.HideSelection = $false
$lvUpdates.HeaderStyle = 'Nonclickable'
$null = $lvUpdates.Columns.Add('', 30)
$null = $lvUpdates.Columns.Add('Update', 470)
$null = $lvUpdates.Columns.Add('Version', 90)
$null = $lvUpdates.Columns.Add('Size', 70)
$null = $lvUpdates.Columns.Add('Device on this PC', 236)
$grpUpdates.Controls.Add($lvUpdates)

$btnInstall = New-Object System.Windows.Forms.Button
$btnInstall.Text = 'Install selected'
$btnInstall.Location = New-Object System.Drawing.Point(14, 160)
$btnInstall.Size = New-Object System.Drawing.Size(160, 28)
$btnInstall.Enabled = $false
$btnInstall.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$btnInstall.ForeColor = [System.Drawing.Color]::White
$btnInstall.FlatStyle = 'Flat'
$btnInstall.FlatAppearance.BorderSize = 0
$grpUpdates.Controls.Add($btnInstall)

$btnAll = New-Object System.Windows.Forms.Button
$btnAll.Text = 'Select all'
$btnAll.Location = New-Object System.Drawing.Point(182, 160)
$btnAll.Size = New-Object System.Drawing.Size(100, 28)
$btnAll.Enabled = $false
$grpUpdates.Controls.Add($btnAll)

$lblHint = New-Object System.Windows.Forms.Label
$lblHint.Text = 'Nothing is installed until you tick an update, press Install, and confirm.'
$lblHint.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$lblHint.Location = New-Object System.Drawing.Point(292, 166)
$lblHint.AutoSize = $true
$grpUpdates.Controls.Add($lblHint)

$grpDevices = New-Object System.Windows.Forms.GroupBox
$grpDevices.Text = '  Devices on this computer'
$grpDevices.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$grpDevices.Location = New-Object System.Drawing.Point(16, 342)
$grpDevices.Size = New-Object System.Drawing.Size(934, 300)
$form.Controls.Add($grpDevices)

$lblFilter = New-Object System.Windows.Forms.Label
$lblFilter.Text = 'Show:'
$lblFilter.Location = New-Object System.Drawing.Point(14, 24)
$lblFilter.AutoSize = $true
$grpDevices.Controls.Add($lblFilter)

$cmbFilter = New-Object System.Windows.Forms.ComboBox
$cmbFilter.Location = New-Object System.Drawing.Point(58, 20)
$cmbFilter.Size = New-Object System.Drawing.Size(230, 22)
$cmbFilter.DropDownStyle = 'DropDownList'
$null = $cmbFilter.Items.Add('All devices')
$null = $cmbFilter.Items.Add('Only devices with an update')
$null = $cmbFilter.Items.Add('Only devices with a problem')
$cmbFilter.SelectedIndex = 0
$grpDevices.Controls.Add($cmbFilter)

$lvDevices = New-Object System.Windows.Forms.ListView
$lvDevices.Location = New-Object System.Drawing.Point(14, 50)
$lvDevices.Size = New-Object System.Drawing.Size(906, 236)
$lvDevices.View = 'Details'
$lvDevices.FullRowSelect = $true
$lvDevices.GridLines = $false
$lvDevices.MultiSelect = $false
$lvDevices.HideSelection = $false
$lvDevices.HeaderStyle = 'Nonclickable'
$null = $lvDevices.Columns.Add('Device', 300)
$null = $lvDevices.Columns.Add('Class', 110)
$null = $lvDevices.Columns.Add('Status', 80)
$null = $lvDevices.Columns.Add('Driver version', 110)
$null = $lvDevices.Columns.Add('Date', 90)
$null = $lvDevices.Columns.Add('Provider', 206)
$grpDevices.Controls.Add($lvDevices)

$btnFixAll = New-Object System.Windows.Forms.Button
$btnFixAll.Text = 'Fix all safe'
$btnFixAll.Location = New-Object System.Drawing.Point(300, 17)
$btnFixAll.Size = New-Object System.Drawing.Size(110, 26)
$grpDevices.Controls.Add($btnFixAll)

$lblDevHint = New-Object System.Windows.Forms.Label
$lblDevHint.Text = 'Right-click a device: fix it, or open its driver page'
$lblDevHint.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$lblDevHint.Location = New-Object System.Drawing.Point(422, 22)
$lblDevHint.AutoSize = $true
$grpDevices.Controls.Add($lblDevHint)

$menuDev = New-Object System.Windows.Forms.ContextMenuStrip
$miFix = New-Object System.Windows.Forms.ToolStripMenuItem
$miFix.Text = 'Fix this device...'
$null = $menuDev.Items.Add($miFix)
$miPage = New-Object System.Windows.Forms.ToolStripMenuItem
$miPage.Text = 'Open the official driver page'
$null = $menuDev.Items.Add($miPage)
$miCopy = New-Object System.Windows.Forms.ToolStripMenuItem
$miCopy.Text = 'Copy device name and hardware id'
$null = $menuDev.Items.Add($miCopy)
$lvDevices.ContextMenuStrip = $menuDev

$btnBackup = New-Object System.Windows.Forms.Button
$btnBackup.Text = 'Back up drivers'
$btnBackup.Location = New-Object System.Drawing.Point(738, 17)
$btnBackup.Size = New-Object System.Drawing.Size(158, 26)
$grpDevices.Controls.Add($btnBackup)

$lblSummary = New-Object System.Windows.Forms.Label
$lblSummary.Text = ''
$lblSummary.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$lblSummary.Location = New-Object System.Drawing.Point(18, 658)
$lblSummary.Size = New-Object System.Drawing.Size(582, 20)
$form.Controls.Add($lblSummary)

$btnLog = New-Object System.Windows.Forms.Button
$btnLog.Text = 'View log'
$btnLog.Location = New-Object System.Drawing.Point(608, 652)
$btnLog.Size = New-Object System.Drawing.Size(108, 28)
$form.Controls.Add($btnLog)

$btnReport = New-Object System.Windows.Forms.Button
$btnReport.Text = 'Open report'
$btnReport.Location = New-Object System.Drawing.Point(724, 652)
$btnReport.Size = New-Object System.Drawing.Size(108, 28)
$form.Controls.Add($btnReport)

$btnClose = New-Object System.Windows.Forms.Button
$btnClose.Text = 'Close'
$btnClose.Location = New-Object System.Drawing.Point(840, 652)
$btnClose.Size = New-Object System.Drawing.Size(108, 28)
$form.Controls.Add($btnClose)

$lblUpdate = New-Object System.Windows.Forms.Label
$lblUpdate.Text = ''
$lblUpdate.ForeColor = [System.Drawing.Color]::FromArgb(22, 101, 52)
$lblUpdate.Location = New-Object System.Drawing.Point(18, 694)
$lblUpdate.Size = New-Object System.Drawing.Size(700, 20)
$lblUpdate.Visible = $false
$form.Controls.Add($lblUpdate)

$btnDownload = New-Object System.Windows.Forms.Button
$btnDownload.Text = 'Download update'
$btnDownload.Location = New-Object System.Drawing.Point(758, 688)
$btnDownload.Size = New-Object System.Drawing.Size(190, 28)
$btnDownload.Visible = $false
$form.Controls.Add($btnDownload)

# ------------------------------------------------------------------ ui helpers
function Set-Status {
    param([string]$Text)
    try { $lblStatus.Text = $Text } catch { }
    Log-Line ('UI: ' + $Text)
}

function Set-Working {
    param([string]$Text)
    $S['Busy'] = $true
    Set-Status $Text
    $bar.Visible = $true
    $btnScan.Enabled = $false
    $btnStop.Enabled = $false
    $btnInstall.Enabled = $false
    $btnAll.Enabled = $false
    $btnBackup.Enabled = $false
    $btnFixAll.Enabled = $false
    $cmbFilter.Enabled = $false
    try { $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor } catch { }
    try { [System.Windows.Forms.Application]::DoEvents() } catch { }
}

function Set-Ready {
    param([string]$Text)
    $S['Busy'] = $false
    $bar.Visible = $false
    $btnScan.Enabled = $true
    $btnStop.Enabled = $false
    $btnBackup.Enabled = $true
    $btnFixAll.Enabled = $true
    $cmbFilter.Enabled = $true
    if ($lvUpdates.Items.Count -gt 0) { $btnAll.Enabled = $true } else { $btnAll.Enabled = $false }
    try { $form.Cursor = [System.Windows.Forms.Cursors]::Default } catch { }
    if ($Text) { Set-Status $Text }
    Update-InstallButton
}

function Update-InstallButton {
    $any = $false
    foreach ($it in $lvUpdates.Items) {
        if ($it.Checked) { $any = $true; break }
    }
    if ($S['Busy']) { $any = $false }
    $btnInstall.Enabled = $any
}

function Show-Error {
    param([string]$What, $Err)
    $msg = ''
    if ($Err) {
        try { $msg = [string]$Err.Exception.Message } catch { $msg = [string]$Err }
    }
    Log-Line ('ERROR ' + $What + ': ' + $msg)
    Set-Ready ($What + ' ' + $msg)
    try {
        [System.Windows.Forms.MessageBox]::Show(($What + "`r`n`r`n" + $msg), 'Driver Tool', 'OK', 'Error') | Out-Null
    } catch { }
}

function Find-DeviceForUpdate {
    param($Update)
    $hw = [string]$Update.HardwareId
    if (-not $hw) { return $null }
    $parts = @($hw -split ';')
    foreach ($d in $S['Devices']) {
        $have = [string]$d.HardwareId
        if (-not $have) { continue }
        $haveUp = $have.ToUpperInvariant()
        foreach ($p in $parts) {
            $q = ([string]$p).Trim().ToUpperInvariant()
            if ($q -and $haveUp.Contains($q)) { return $d }
        }
    }
    return $null
}

function Fill-DeviceList {
    if ($null -eq $S['Devices']) { return }

    $mode = 'All devices'
    try { if ($cmbFilter.SelectedItem) { $mode = [string]$cmbFilter.SelectedItem } } catch { }

    $withUpdate = @{}
    foreach ($u in $S['Updates']) {
        if ($u.DeviceName) { $withUpdate[[string]$u.DeviceName] = $true }
    }

    $lvDevices.BeginUpdate()
    $lvDevices.Items.Clear()
    $shown = 0

    foreach ($d in $S['Devices']) {
        $show = $true
        if ($mode -eq 'Only devices with an update') {
            $show = $false
            if ($withUpdate.ContainsKey([string]$d.Name)) { $show = $true }
        }
        if ($mode -eq 'Only devices with a problem') {
            $show = $false
            if ($d.Status -and $d.Status -ne 'OK') { $show = $true }
        }
        if (-not $show) { continue }

        $shown = $shown + 1
        $it = New-Object System.Windows.Forms.ListViewItem([string]$d.Name)
        $null = $it.SubItems.Add([string]$d.Class)
        $null = $it.SubItems.Add([string]$d.Status)
        $null = $it.SubItems.Add([string]$d.Version)
        $null = $it.SubItems.Add([string]$d.Date)
        $null = $it.SubItems.Add([string]$d.Provider)
        if ($d.Status -and $d.Status -ne 'OK') {
            $it.ForeColor = [System.Drawing.Color]::FromArgb(179, 38, 30)
        }
        $it.Tag = $d
        $null = $lvDevices.Items.Add($it)
    }

    $lvDevices.EndUpdate()
    $S['Shown'] = $shown
}

function Start-WorkerProcess {
    param([string]$Task, [string]$OutPath, [string]$PicksPath, [switch]$Elevated)

    $launch = Get-WorkerLaunch -Task $Task -OutPath $OutPath -PicksPath $PicksPath

    if ($Elevated) {
        $S['WorkerProc'] = $null
        try {
            if ($launch.IsExe) {
                Start-Process -FilePath $launch.FileName -ArgumentList ([string]$launch.Arguments) -Verb RunAs -WindowStyle Hidden | Out-Null
            } else {
                Start-Process -FilePath 'powershell.exe' -ArgumentList ('-WindowStyle Hidden ' + [string]$launch.Arguments) -Verb RunAs -WindowStyle Hidden | Out-Null
            }
            Log-Line ('Background task started (elevated): ' + $Task)
            return $true
        } catch {
            $code = 0
            try { $code = [int]$_.Exception.NativeErrorCode } catch { $code = 0 }
            Log-Line ('Elevated start failed, code ' + [string]$code + ': ' + $_.Exception.Message)
            if ($code -eq 1223) {
                Log-Line 'install: the administrator prompt was refused, nothing was installed'
                return $false
            }
            try {
                if ($launch.IsExe) {
                    Start-Process -FilePath $launch.FileName -ArgumentList ([string]$launch.Arguments) -Verb RunAs | Out-Null
                } else {
                    Start-Process -FilePath 'powershell.exe' -ArgumentList ([string]$launch.Arguments) -Verb RunAs | Out-Null
                }
                Log-Line ('Background task started (elevated, visible window): ' + $Task)
                return $true
            } catch {
                Log-Line ('Elevated start failed again: ' + $_.Exception.Message)
                return $false
            }
        }
    }

    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = [string]$launch.FileName
        $psi.Arguments = [string]$launch.Arguments
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        foreach ($k in $launch.Env.Keys) { try { $psi.EnvironmentVariables[[string]$k] = [string]$launch.Env[$k] } catch { } }
        $proc = [System.Diagnostics.Process]::Start($psi)
        $S['WorkerProc'] = $proc
        Log-Line ('Background task started: ' + $Task + ' (pid ' + [string]$proc.Id + ')')
        return $true
    } catch {
        Log-Line ('Background task failed to start: ' + $_.Exception.Message)
        return $false
    }
}

function Start-Timer {
    if ($null -eq $S['Timer']) {
        $t = New-Object System.Windows.Forms.Timer
        $t.Interval = 800
        $t.Add_Tick({ On-Tick })
        $S['Timer'] = $t
    }
    $S['WorkerStart'] = Get-Date
    try { $S['Timer'].Start() } catch { }
}

function On-Tick {
    try {
        $out = [string]$S['WorkerOut']
        if (-not $out) {
            try { $S['Timer'].Stop() } catch { }
            return
        }

        $exists = $false
        try { $exists = Test-Path -LiteralPath $out } catch { $exists = $false }

        if (-not $exists) {
            $secs = 0
            try { $secs = ((Get-Date) - $S['WorkerStart']).TotalSeconds } catch { $secs = 0 }
            $kindNow = [string]$S['WorkerKind']
            $limit = 420
            if ($kindNow -eq 'Backup') { $limit = 900 }
            if ($kindNow -eq 'Install') { $limit = 1800 }
            if ($secs -gt $limit) {
                try { $S['Timer'].Stop() } catch { }
                $S['WorkerOut'] = ''
                Log-Line ('worker timeout: ' + $kindNow + ' after ' + [string][int]$secs + ' seconds')
                if ($kindNow -eq 'Backup') {
                    Set-Ready 'The backup took too long and was stopped. Nothing was installed.'
                } elseif ($kindNow -eq 'Install') {
                    Set-Ready 'The install took too long to answer. Open the report to see how far it got.'
                } else {
                    Set-Ready 'The task took too long and was stopped. Check the internet connection and press Scan again.'
                }
            }
            return
        }

        try { $S['Timer'].Stop() } catch { }

        $data = $null
        try {
            $raw = [System.IO.File]::ReadAllText($out, [System.Text.Encoding]::UTF8)
            $data = $raw | ConvertFrom-Json
        } catch { $data = $null }
        try { Remove-Item -LiteralPath $out -ErrorAction SilentlyContinue } catch { }

        $kind = [string]$S['WorkerKind']
        $S['WorkerOut'] = ''

        if ($null -eq $data) {
            Set-Ready 'The result could not be read.'
            return
        }

        if ($kind -eq 'Install') { Apply-InstallResult $data }
        elseif ($kind -eq 'Backup') { Apply-BackupResult $data }
        else { Apply-SearchResult $data }
    } catch {
        try { $S['Timer'].Stop() } catch { }
        $S['WorkerOut'] = ''
        Set-Ready ('Problem while reading the result: ' + $_.Exception.Message)
    }
}

function Merge-WorkerLog {
    param($Data)
    try {
        if ($Data.log) {
            foreach ($l in @($Data.log)) {
                if ($l) { $null = $script:LogLines.Add([string]$l) }
            }
        }
        if ($Data.warn) {
            foreach ($w in @($Data.warn)) {
                if ($w) { $null = $script:Warnings.Add([string]$w) }
            }
        }
    } catch { }
}

function Apply-SearchResult {
    param($Data)

    Merge-WorkerLog $Data

    $S['Updates'] = New-Object System.Collections.ArrayList
    $lvUpdates.BeginUpdate()
    $lvUpdates.Items.Clear()

    $items = @()
    if ($Data.items) { $items = @($Data.items) }

    $n = 0
    foreach ($u in $items) {
        $n = $n + 1
        $title = ''
        if ($u.title) { $title = [string]$u.title }

        $rec = [pscustomobject]@{
            Index       = $n
            Title       = $title
            Version     = (Get-VersionFromTitle $title)
            Provider    = [string]$u.provider
            Class       = [string]$u.class
            HardwareId  = [string]$u.hwid
            MaxVersion  = [string]$u.maxver
            SupportUrl  = [string]$u.supporturl
            VersionDate = [string]$u.verDate
            SizeText    = (Get-SizeText $u.sizeBytes)
            DeviceName  = ''
            Reboot      = [bool]$u.reboot
        }

        $dev = Find-DeviceForUpdate $rec
        if ($dev) { $rec.DeviceName = [string]$dev.Name }
        $null = $S['Updates'].Add($rec)

        $it = New-Object System.Windows.Forms.ListViewItem('')
        $null = $it.SubItems.Add($title)
        $null = $it.SubItems.Add([string]$rec.Version)
        $null = $it.SubItems.Add([string]$rec.SizeText)
        $null = $it.SubItems.Add([string]$rec.DeviceName)
        $it.Tag = $rec
        $null = $lvUpdates.Items.Add($it)
    }

    $lvUpdates.EndUpdate()

    Log-Line ('search result: ' + [string]$n + ' driver update(s) offered; search ok=' + [string]([bool]$Data.ok))
    if ($Data.error) { Log-Line ('search error: ' + [string]$Data.error) }

    $S['WuInfo'] = @{ criteria = [string]$Data.criteria; error = [string]$Data.error; ok = [bool]$Data.ok }
    $S['WuRawCount'] = 0
    try { $S['WuRawCount'] = [int]$Data.rawCount } catch { $S['WuRawCount'] = 0 }

    Fill-DeviceList

    if ($n -gt 0) {
        $btnAll.Text = 'Select all'
        Set-Ready ([string]$n + ' driver update(s) available. Nothing is installed until you tick one and press Install.')
        $lblSummary.Text = [string]$n + ' update(s) available from Windows Update.'
    } elseif ([bool]$Data.ok) {
        Set-Ready 'Windows Update has no newer driver for this PC right now.'
        $lblSummary.Text = 'No driver updates from Windows Update. Graphics, chipset and BIOS drivers come from the vendor - open the report for the links.'
    } else {
        $msg = 'Windows Update could not be searched.'
        if ($Data.error) { $msg = $msg + ' ' + [string]$Data.error }
        Set-Ready $msg
        $lblSummary.Text = 'Windows Update search failed.'
    }
}

function Apply-InstallResult {
    param($Data)

    Merge-WorkerLog $Data

    $b = $null
    if ($Data.backup) { $b = $Data.backup }
    if ($b) { $S['Backup'] = $b }

    $blocked = ''
    try { $blocked = [string]$Data.blocked } catch { $blocked = '' }

    if ($blocked -eq 'backup') {
        $S['Mode'] = 'Scan'
        $reason = ''
        if ($b) { $reason = [string]$b.error }
        if (-not $reason) { $reason = [string]$Data.error }
        if (-not $reason) { $reason = 'The backup did not finish.' }
        Set-Ready 'Nothing was installed: the driver backup did not work.'
        $ask = 'Nothing was installed. The PC is exactly as it was.' + "`r`n`r`n" + 'The backup did not work: ' + $reason + "`r`n`r`n" + 'Install the selected updates anyway, without a backup?'
        $ans = 'No'
        try { $ans = ([System.Windows.Forms.MessageBox]::Show($ask, 'Backup failed', 'YesNo', 'Warning', 'No')).ToString() } catch { $ans = 'No' }
        if ($ans -ne 'Yes') { return }

        $pickPath = [string]$S['PickPath']
        $titles = @()
        foreach ($it in $lvUpdates.Items) { if ($it.Checked) { $titles = $titles + [string]$it.Tag.Title } }
        if ($titles.Count -eq 0 -or -not $pickPath) {
            Set-Ready 'The selection was lost. Tick the updates again and press Install selected.'
            return
        }
        try {
            $json = @{ titles = $titles; skipBackup = $true } | ConvertTo-Json -Depth 4
            [System.IO.File]::WriteAllText($pickPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        } catch {
            Show-Error 'Could not prepare the install.' $_
            return
        }

        $S['Mode'] = 'Install'
        Set-Working 'Installing without a backup, as you chose.'
        $out = Join-Path $env:TEMP ('drivertool-install-' + [guid]::NewGuid().ToString('N') + '.json')
        $S['WorkerOut'] = $out
        $S['WorkerKind'] = 'Install'
        $needElevation = $true
        if (Test-Admin) { $needElevation = $false }
        Log-Line 'install: retrying without a backup'
        $ok = Start-WorkerProcess -Task 'Install' -OutPath $out -PicksPath $pickPath -Elevated:$needElevation
        if (-not $ok) { Set-Ready 'The install did not start.' } else { Start-Timer }
        return
    }

    $results = New-Object System.Collections.ArrayList
    $items = @()
    if ($Data.results) { $items = @($Data.results) }
    foreach ($r in $items) {
        $code = -1
        try { $code = [int]$r.code } catch { $code = -1 }
        $null = $results.Add(@{
            title    = [string]$r.title
            download = [string]$r.download
            install  = [string]$r.install
            hresult  = [string]$r.hresult
            reboot   = [bool]$r.reboot
            note     = [string]$r.note
            code     = $code
        })
    }
    $S['InstallResults'] = $results

    $S['Devices'] = Get-Inventory
    $S['Changes'] = Compare-Inventory -Before $S['Before'] -After $S['Devices']
    Fill-DeviceList

    $okCount = 0
    $failCount = 0
    $reboot = $false
    try { $reboot = [bool]$Data.rebootRequired } catch { $reboot = $false }
    foreach ($r in $results) {
        if ([int]$r['code'] -eq 2 -or [int]$r['code'] -eq 3) { $okCount = $okCount + 1 } else { $failCount = $failCount + 1 }
    }

    Log-Line ('install result: ' + [string]$okCount + ' succeeded, ' + [string]$failCount + ' not installed, restart needed=' + [string]$reboot)

    $path = ''
    try { $path = Write-Reports -State $S -OutDir $S['OutDir'] -Stamp $S['Stamp'] } catch {
        Warn-Line ('Report failed: ' + $_.Exception.Message)
    }

    foreach ($it in $lvUpdates.Items) { $it.Checked = $false }
    $btnAll.Text = 'Select all'
    Update-InstallButton

    $sum = 'Installed ' + [string]$okCount + ' of ' + [string]$results.Count + '.'
    if ($failCount -gt 0) { $sum = $sum + ' ' + [string]$failCount + ' did not install.' }
    if ($S['Changes'].Count -gt 0) { $sum = $sum + ' ' + [string]$S['Changes'].Count + ' device(s) changed.' }
    if ($reboot) { $sum = $sum + ' Restart the PC to finish.' }
    Set-Ready $sum
    $lblSummary.Text = $sum

    $body = $sum + "`r`n`r`n"
    if ($Data.error) { $body = $body + 'Message: ' + [string]$Data.error + "`r`n`r`n" }
    if ($path) { $body = $body + 'Full report: ' + $path }
    if ($b -and [bool]$b.ok) { $body = $body + "`r`n" + 'Backup of the old drivers: ' + [string]$b.folder }

    try { [System.Windows.Forms.MessageBox]::Show($body, 'Done', 'OK', 'Information') | Out-Null } catch { }
    if ($path) { try { Start-Process -FilePath $path | Out-Null } catch { } }
}

function Apply-BackupResult {
    param($Data)

    Merge-WorkerLog $Data

    $b = $null
    if ($Data.backup) { $b = $Data.backup }
    if ($b) { $S['Backup'] = $b }

    if ($b -and [bool]$b.ok) {
        $files = [string]$b.files
        $size = Get-SizeText $b.size
        $folder = [string]$b.folder
        Set-Ready ('Driver backup: ' + $folder)
        $body = 'Backup done.' + "`r`n`r`n" + $files + ' driver package(s), ' + $size + '.' + "`r`n" + $folder + "`r`n`r`n" + 'Restore point: ' + [string]$b.restorePoint + "`r`n`r`n" + 'Open the folder?'
        $ans = 'No'
        try { $ans = ([System.Windows.Forms.MessageBox]::Show($body, 'Backup', 'YesNo', 'Information', 'Yes')).ToString() } catch { $ans = 'No' }
        if ($ans -eq 'Yes') {
            try { Start-Process -FilePath $folder | Out-Null } catch { }
        }
    } else {
        $reason = 'The backup did not finish.'
        if ($b) { if ($b.error) { $reason = [string]$b.error } }
        if (-not $reason) { $reason = [string]$Data.error }
        if (-not $reason) { $reason = 'No reason was reported.' }
        Set-Ready 'The driver backup did not work.'
        try { [System.Windows.Forms.MessageBox]::Show(('The driver backup did not work.' + "`r`n`r`n" + $reason), 'Backup', 'OK', 'Error') | Out-Null } catch { }
    }
}

function Stop-Scan {
    if (-not $S['Busy']) { return }

    $p = $S['WorkerProc']
    $killed = $false
    if ($null -ne $p) {
        try {
            if (-not $p.HasExited) { $p.Kill(); $killed = $true }
        } catch { }
    }

    try { if ($S['Timer']) { $S['Timer'].Stop() } } catch { }
    $out = [string]$S['WorkerOut']
    if ($out) {
        try { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue } catch { }
    }
    $S['WorkerOut'] = ''
    $S['WorkerProc'] = $null
    $S['WorkerKind'] = ''

    Log-Line ('scan: stopped by the user, process killed=' + [string]$killed)
    if ($killed) {
        Set-Ready 'Stopped. The Windows Update search was cancelled, nothing was changed.'
    } else {
        Set-Ready 'Stopped. Nothing was changed.'
    }
}

function Start-Search {
    if ($S['Busy']) { return }
    if (-not (Test-Path -LiteralPath ([string]$S['ScriptPath']))) {
        Set-Ready 'DriverTool.ps1 is missing next to the program. Keep DriverTool.ps1 in the same folder as DriverTool.exe.'
        return
    }
    Log-Line 'search: asking Windows Update for driver updates'
    Set-Working 'Asking Windows Update for driver updates. This can take up to two minutes.'
    $btnStop.Enabled = $true
    $out = Join-Path $env:TEMP ('drivertool-search-' + [guid]::NewGuid().ToString('N') + '.json')
    $S['WorkerOut'] = $out
    $S['WorkerKind'] = 'Search'
    $ok = Start-WorkerProcess -Task 'Search' -OutPath $out -PicksPath ''
    if (-not $ok) {
        Set-Ready 'The scan could not start.'
        return
    }
    Start-Timer
}

function Start-Install {
    if ($S['Busy']) { return }
    if (-not (Test-Path -LiteralPath ([string]$S['ScriptPath']))) {
        Set-Ready 'DriverTool.ps1 is missing next to the program. Keep DriverTool.ps1 in the same folder as DriverTool.exe.'
        return
    }

    $picked = New-Object System.Collections.ArrayList
    foreach ($it in $lvUpdates.Items) {
        if ($it.Checked) { $null = $picked.Add($it.Tag) }
    }

    if ($picked.Count -eq 0) {
        try { [System.Windows.Forms.MessageBox]::Show('Tick at least one update first.', 'Driver Tool', 'OK', 'Information') | Out-Null } catch { }
        return
    }

    $list = ''
    foreach ($p in $picked) { $list = $list + '   - ' + [string]$p.Title + "`r`n" }

    $msg = 'Install these ' + [string]$picked.Count + ' driver update(s)?' + "`r`n`r`n" + $list + "`r`nFirst the tool copies the drivers that are on this PC now to a folder on the Desktop (Driver Backups). If that copy fails, nothing is installed." + "`r`n`r`nWindows may ask to restart afterwards. Nothing else on the PC is touched." + "`r`n"
    $ans = 'No'
    try { $ans = ([System.Windows.Forms.MessageBox]::Show($msg, 'Confirm install', 'YesNo', 'Question', 'No')).ToString() } catch { $ans = 'No' }
    if ($ans -ne 'Yes') { return }

    $titles = @()
    foreach ($p in $picked) { $titles = $titles + [string]$p.Title }

    $pickPath = Join-Path $env:TEMP ('drivertool-pick-' + [guid]::NewGuid().ToString('N') + '.json')
    try {
        $json = @{ titles = $titles; skipBackup = $false } | ConvertTo-Json -Depth 4
        [System.IO.File]::WriteAllText($pickPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        $S['PickPath'] = $pickPath
    } catch {
        Show-Error 'Could not prepare the install.' $_
        return
    }

    Log-Line ('install: ' + [string]$picked.Count + ' update(s) chosen in the window')
    foreach ($p in $picked) { Log-Line ('install pick: ' + [string]$p.Title) }

    $S['Before'] = $S['Devices']
    $S['InstallResults'] = New-Object System.Collections.ArrayList
    $S['Changes'] = New-Object System.Collections.ArrayList
    $S['Mode'] = 'Install'

    Set-Working ('Copying the current drivers to a backup folder first, then installing ' + [string]$picked.Count + ' update(s). This can take a few minutes.')
    $out = Join-Path $env:TEMP ('drivertool-install-' + [guid]::NewGuid().ToString('N') + '.json')
    $S['WorkerOut'] = $out
    $S['WorkerKind'] = 'Install'

    $needElevation = $true
    if (Test-Admin) { $needElevation = $false }
    if ($needElevation) { Log-Line 'install: asking Windows for administrator rights (UAC)' }
    else { Log-Line 'install: already running as administrator' }

    $ok = Start-WorkerProcess -Task 'Install' -OutPath $out -PicksPath $pickPath -Elevated:$needElevation
    if (-not $ok) {
        Set-Ready 'The install did not start. If Windows asked for permission and it was refused, nothing was installed.'
        return
    }
    Start-Timer
}

function Start-Backup {
    if ($S['Busy']) { return }
    if (-not (Test-Path -LiteralPath ([string]$S['ScriptPath']))) {
        Set-Ready 'DriverTool.ps1 is missing next to the program. Keep DriverTool.ps1 in the same folder as DriverTool.exe.'
        return
    }
    Set-Working 'Copying the drivers that are on this PC now. Windows may ask for permission.'
    Log-Line 'backup: asked for from the window'
    $out = Join-Path $env:TEMP ('drivertool-backup-' + [guid]::NewGuid().ToString('N') + '.json')
    $S['WorkerOut'] = $out
    $S['WorkerKind'] = 'Backup'
    $needElevation = $true
    if (Test-Admin) { $needElevation = $false }
    $ok = Start-WorkerProcess -Task 'Backup' -OutPath $out -PicksPath '' -Elevated:$needElevation
    if (-not $ok) {
        Set-Ready 'The backup did not start.'
        return
    }
    Start-Timer
}

function On-Shown {
    try {
        Set-Working 'Reading devices...'
        $S['Sys'] = Get-SystemFacts
        $machine = ([string]$S['Sys'].Maker + ' ' + [string]$S['Sys'].ModelExact).Trim()
        if (-not $machine) { $machine = [string]$env:COMPUTERNAME }
        $lblMachine.Text = $machine

        $S['Devices'] = Get-Inventory
        Fill-DeviceList
        $bad = 0
        foreach ($d in $S['Devices']) { if ($d.Status -and $d.Status -ne 'OK') { $bad = $bad + 1 } }
        Log-Line ('devices: ' + [string]$S['Devices'].Count + ' listed, ' + [string]$bad + ' with a problem')
        foreach ($d in $S['Devices']) {
            if ($d.Status -and $d.Status -ne 'OK') {
                Log-Line ('device problem: ' + [string]$d.Class + ' | ' + [string]$d.Name + ' | status ' + [string]$d.Status + ' | problem ' + [string]$d.Problem + ' | driver ' + [string]$d.Version)
            }
        }
        $S['Busy'] = $false
        $lblSummary.Text = 'Not scanned yet. Press Start scan to ask Windows Update.'
        Set-Ready ([string]$S['Devices'].Count + ' devices found. Press Start scan when you want the Windows Update check.')
    } catch {
        Show-Error 'Could not read the devices on this PC.' $_
    }
}

function Get-UpdateCachePath {
    $dir = ''
    try { $dir = Join-Path ([string]$env:LOCALAPPDATA) 'DriverTool' } catch { $dir = '' }
    if (-not $dir) { return '' }
    try {
        if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop }
    } catch { return '' }
    return (Join-Path $dir 'update-check.json')
}

function Read-UpdateCache {
    $p = Get-UpdateCachePath
    if (-not $p) { return $null }
    try {
        if (-not (Test-Path -LiteralPath $p)) { return $null }
        $raw = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
        return ($raw | ConvertFrom-Json)
    } catch { return $null }
}

function Save-UpdateCache {
    param($Data)
    $p = Get-UpdateCachePath
    if (-not $p) { return }
    try {
        $json = @{
            ok = [bool]$Data.ok; latest = [string]$Data.latest; zipName = [string]$Data.zipName
            zipUrl = [string]$Data.zipUrl; sumsUrl = [string]$Data.sumsUrl
            pageUrl = [string]$Data.pageUrl; checkedAt = [string]$Data.checkedAt
        } | ConvertTo-Json
        [System.IO.File]::WriteAllText($p, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function Apply-UpdateInfo {
    param($Data)
    if ($null -eq $Data) { return }
    if (-not [bool]$Data.ok) { return }

    $latest = [string]$Data.latest
    if (-not $latest) { return }

    $S['UpdateInfo'] = @{
        latest = $latest; zipName = [string]$Data.zipName; zipUrl = [string]$Data.zipUrl
        sumsUrl = [string]$Data.sumsUrl; pageUrl = [string]$Data.pageUrl; checkedAt = [string]$Data.checkedAt
    }

    $newer = $false
    try {
        $clean = ($latest -replace '^[vV]', '')
        $newer = ((Compare-DriverVersion ([string]$ScriptVersion) $clean) -lt 0)
    } catch { $newer = $false }

    Log-Line ('update: this is ' + $ScriptVersion + ', GitHub has ' + $latest + ', newer=' + [string]$newer)

    if ($newer) {
        $lblUpdate.Text = 'Version ' + $latest + ' is on GitHub. The download is checked against the release checksums.txt.'
        $lblUpdate.Visible = $true
        $btnDownload.Visible = $true
    } else {
        $lblUpdate.Visible = $false
        $btnDownload.Visible = $false
    }
}

function On-UpdateTick {
    try {
        $out = [string]$S['UpdateOut']
        if (-not $out) { try { $S['UpdateTimer'].Stop() } catch { }; return }

        $there = $false
        try { $there = Test-Path -LiteralPath $out } catch { $there = $false }
        if (-not $there) {
            $secs = 0
            try { $secs = ((Get-Date) - $S['UpdateStart']).TotalSeconds } catch { $secs = 0 }
            if ($secs -gt 90) {
                try { $S['UpdateTimer'].Stop() } catch { }
                $S['UpdateOut'] = ''
                Log-Line 'update check: no answer in 90 seconds, giving up quietly'
            }
            return
        }

        try { $S['UpdateTimer'].Stop() } catch { }
        $S['UpdateOut'] = ''

        $data = $null
        try { $data = ([System.IO.File]::ReadAllText($out, [System.Text.Encoding]::UTF8) | ConvertFrom-Json) } catch { $data = $null }
        try { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue } catch { }
        if ($null -eq $data) { return }

        Merge-WorkerLog $data
        if ([bool]$data.ok) { Save-UpdateCache $data }
        Apply-UpdateInfo $data
    } catch { }
}

function Start-UpdateCheck {
    $cache = Read-UpdateCache
    if ($cache) {
        $fresh = $false
        try {
            $when = [datetime]::Parse([string]$cache.checkedAt)
            if (((Get-Date) - $when).TotalHours -lt 24) { $fresh = $true }
        } catch { $fresh = $false }
        if ($fresh) {
            Log-Line 'update check: reusing the result from the last 24 hours'
            Apply-UpdateInfo $cache
            return
        }
    }

    $out = Join-Path $env:TEMP ('drivertool-update-' + [guid]::NewGuid().ToString('N') + '.json')
    $S['UpdateOut'] = $out
    $S['UpdateStart'] = Get-Date
    $launch = Get-WorkerLaunch -Task 'UpdateCheck' -OutPath $out -PicksPath ''

    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = [string]$launch.FileName
        $psi.Arguments = [string]$launch.Arguments
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        foreach ($k in $launch.Env.Keys) { try { $psi.EnvironmentVariables[[string]$k] = [string]$launch.Env[$k] } catch { } }
        $null = [System.Diagnostics.Process]::Start($psi)
    } catch {
        Log-Line ('update check could not start: ' + $_.Exception.Message)
        return
    }

    if ($null -eq $S['UpdateTimer']) {
        $t = New-Object System.Windows.Forms.Timer
        $t.Interval = 1000
        $t.Add_Tick({ On-UpdateTick })
        $S['UpdateTimer'] = $t
    }
    try { $S['UpdateTimer'].Start() } catch { }
}

function Start-UpdateDownload {
    $info = $S['UpdateInfo']
    if ($null -eq $info) { return }

    $zipUrl = [string]$info['zipUrl']
    $sumsUrl = [string]$info['sumsUrl']
    if (-not $zipUrl -or -not $sumsUrl) {
        try { [System.Windows.Forms.MessageBox]::Show('That release does not publish both the zip and checksums.txt, so nothing was downloaded.', 'Driver Tool', 'OK', 'Warning') | Out-Null } catch { }
        return
    }

    $dir = ''
    try { $dir = Join-Path ([string][Environment]::GetFolderPath('UserProfile')) 'Downloads' } catch { $dir = '' }
    if (-not $dir -or -not (Test-Path -LiteralPath $dir)) { $dir = Get-OutDir }

    $name = [string]$info['zipName']
    if (-not $name) { $name = 'driver-tool-update.zip' }
    $zipPath = Join-Path $dir $name
    $sumsPath = Join-Path $dir 'checksums.txt'

    Set-Status 'Downloading the update...'
    try { [System.Windows.Forms.Application]::DoEvents() } catch { }

    try {
        Invoke-WebRequest -Uri $zipUrl -OutFile $zipPath -UseBasicParsing -TimeoutSec 120 -ErrorAction Stop
        Invoke-WebRequest -Uri $sumsUrl -OutFile $sumsPath -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
    } catch {
        Show-Error 'The update could not be downloaded.' $_
        return
    }

    $want = ''
    try { $want = Get-ChecksumForFile -Lines @(Get-Content -LiteralPath $sumsPath -ErrorAction Stop) -Name $name } catch { $want = '' }

    if (-not $want) {
        try { Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue } catch { }
        Log-Line 'update download: checksums.txt has no line for this file, download deleted'
        try { [System.Windows.Forms.MessageBox]::Show('checksums.txt has no line for ' + $name + ', so the download was deleted and nothing is trusted.', 'Driver Tool', 'OK', 'Warning') | Out-Null } catch { }
        Set-Status 'Update not verified, file deleted.'
        return
    }

    $got = ''
    try { $got = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant() } catch { $got = '' }

    if (-not $got -or $got -ne $want) {
        try { Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue } catch { }
        Log-Line ('update download: checksum mismatch (want ' + $want + ', got ' + $got + '), file deleted')
        try { [System.Windows.Forms.MessageBox]::Show('The downloaded file does not match the checksum in the release, so it was deleted. Nothing was run.', 'Driver Tool', 'OK', 'Error') | Out-Null } catch { }
        Set-Status 'Update failed the checksum, file deleted.'
        return
    }

    Log-Line ('update download: verified ' + $name + ' in ' + $dir)
    Set-Status ('Update downloaded and verified: ' + $zipPath)
    $msg = 'Downloaded and checked against the release checksums.txt.' + "`r`n`r`n" + $zipPath + "`r`n`r`n" + 'Unzip it over the folder you run the tool from when you are ready. The tool does not replace itself.' + "`r`n`r`n" + 'Open the folder now?'
    $ans = 'No'
    try { $ans = ([System.Windows.Forms.MessageBox]::Show($msg, 'Update', 'YesNo', 'Information', 'Yes')).ToString() } catch { $ans = 'No' }
    if ($ans -eq 'Yes') { try { Start-Process -FilePath $dir | Out-Null } catch { } }
}

function Get-DeviceFixContext {
    param($Device)

    $id = ''
    try { $id = [string]$Device.InstanceId } catch { }
    $st = Get-DeviceState -InstanceId $id
    if (-not $st['Name']) { $st['Name'] = [string]$Device.Name }
    if (-not $st['Class']) { $st['Class'] = [string]$Device.Class }
    if (-not $st['Status']) { $st['Status'] = [string]$Device.Status }

    $family = Get-ProblemFamily -Name ([string]$st['ProblemName']) -Code $st['Code'] -HasDriver ([bool]$st['HasDriver']) -Disabled ([bool]$st['Disabled']) -Status ([string]$st['Status'])
    $st['Family'] = $family
    $st['Meaning'] = Get-FamilyMeaning $family
    $st['Risky'] = Test-RiskyDevice ([string]$st['Class'])

    $wu = $null
    try {
        foreach ($u in $S['Updates']) {
            if ([string]$u.DeviceName -eq [string]$Device.Name) { $wu = $u; break }
        }
    } catch { }
    if ($null -eq $wu) {
        $hw = ''
        try { $hw = ([string]$Device.HardwareId).ToUpperInvariant() } catch { }
        if ($hw) {
            try {
                foreach ($u in $S['Updates']) {
                    $uhw = [string]$u.HardwareId
                    if (-not $uhw) { continue }
                    foreach ($part in ($uhw -split ';')) {
                        $q = ([string]$part).Trim().ToUpperInvariant()
                        if ($q -and $hw.Contains($q)) { $wu = $u; break }
                    }
                    if ($wu) { break }
                }
            } catch { }
        }
    }

    $store = $null
    if ($family -eq 'missing-driver' -or $family -eq 'failed-start') {
        try { $store = Find-StoreDriver -HardwareId ([string]$Device.HardwareId) -CurrentVersion ([string]$st['Version']) } catch { $store = $null }
    }

    $plan = Get-FixPlan -Device $Device -State $st -WuUpdate $wu -StoreDriver $store

    return @{ State = $st; Wu = $wu; Store = $store; Plan = $plan; Device = $Device }
}

function Invoke-ElevatedFix {
    param($Payload)

    $pick = Join-Path $env:TEMP ('drivertool-fix-' + [guid]::NewGuid().ToString('N') + '.json')
    $out = Join-Path $env:TEMP ('drivertool-fixout-' + [guid]::NewGuid().ToString('N') + '.json')

    try {
        $json = $Payload | ConvertTo-Json -Depth 6
        [System.IO.File]::WriteAllText($pick, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        return @{ ok = $false; detail = 'The step could not be prepared: ' + $_.Exception.Message; results = @() }
    }

    $launch = Get-WorkerLaunch -Task 'DeviceFix' -OutPath $out -PicksPath $pick

    $needElevation = $true
    if (Test-Admin) { $needElevation = $false }

    try {
        if ($launch.IsExe) {
            if ($needElevation) {
                Start-Process -FilePath $launch.FileName -ArgumentList ([string]$launch.Arguments) -Verb RunAs -WindowStyle Hidden | Out-Null
            } else {
                Start-Process -FilePath $launch.FileName -ArgumentList ([string]$launch.Arguments) -WindowStyle Hidden | Out-Null
            }
        } else {
            if ($needElevation) {
                Start-Process -FilePath 'powershell.exe' -ArgumentList ([string]$launch.Arguments) -Verb RunAs -WindowStyle Hidden | Out-Null
            } else {
                Start-Process -FilePath 'powershell.exe' -ArgumentList ([string]$launch.Arguments) -WindowStyle Hidden | Out-Null
            }
        }
    } catch {
        $code = 0
        try { $code = [int]$_.Exception.NativeErrorCode } catch { $code = 0 }
        $why = 'The administrator prompt was refused, so nothing was changed.'
        if ($code -ne 1223) { $why = 'The step could not start: ' + $_.Exception.Message }
        Log-Line ('device fix: ' + $why)
        return @{ ok = $false; detail = $why; results = @() }
    }

    # -Wait is not reliable when Windows shows the permission prompt, so the
    # result file itself is the signal that the step is over.
    $waited = 0
    while ($waited -lt 180) {
        $there = $false
        try { $there = Test-Path -LiteralPath $out } catch { $there = $false }
        if ($there) { break }
        Start-Sleep -Milliseconds 500
        $waited = $waited + 1
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }
    }

    $data = $null
    try {
        if (Test-Path -LiteralPath $out) {
            $raw = [System.IO.File]::ReadAllText($out, [System.Text.Encoding]::UTF8)
            $data = $raw | ConvertFrom-Json
        }
    } catch { $data = $null }
    try { Remove-Item -LiteralPath $out -Force -ErrorAction SilentlyContinue } catch { }
    try { Remove-Item -LiteralPath $pick -Force -ErrorAction SilentlyContinue } catch { }

    if ($null -eq $data) {
        return @{ ok = $false; detail = 'The step finished but wrote no result. Open the log for the detail.'; results = @() }
    }

    Merge-WorkerLog $data
    $res = @()
    if ($data.results) { $res = @($data.results) }
    $ok = [bool]$data.ok
    $detail = ''
    if ($res.Count -gt 0) { $detail = [string]$res[0].detail }
    if (-not $ok -and $data.error) { $detail = [string]$data.error }
    return @{ ok = $ok; detail = $detail; results = $res }
}

function Show-FixPanel {
    param($Device)

    $ctx = Get-DeviceFixContext $Device
    $st = $ctx.State

    $f = New-Object System.Windows.Forms.Form
    $f.Text = 'Fix a device'
    $f.ClientSize = New-Object System.Drawing.Size(640, 430)
    $f.StartPosition = 'CenterParent'
    $f.FormBorderStyle = 'FixedDialog'
    $f.MaximizeBox = $false
    $f.MinimizeBox = $false
    $f.ShowInTaskbar = $false
    $f.Font = New-Object System.Drawing.Font('Segoe UI', 9)
    $f.BackColor = [System.Drawing.Color]::FromArgb(244, 246, 248)

    $lName = New-Object System.Windows.Forms.Label
    $lName.Text = [string]$st['Name']
    $lName.Font = New-Object System.Drawing.Font('Segoe UI', 12, [System.Drawing.FontStyle]::Bold)
    $lName.Location = New-Object System.Drawing.Point(16, 14)
    $lName.Size = New-Object System.Drawing.Size(608, 26)
    $f.Controls.Add($lName)

    $lCode = New-Object System.Windows.Forms.Label
    $codeText = [string]$st['Class'] + '   status ' + [string]$st['Status']
    if ($st['CodeText']) { $codeText = $codeText + '   ' + [string]$st['CodeText'] }
    $lCode.Text = $codeText
    $lCode.Location = New-Object System.Drawing.Point(18, 42)
    $lCode.Size = New-Object System.Drawing.Size(604, 20)
    $lCode.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $f.Controls.Add($lCode)

    $lMeaning = New-Object System.Windows.Forms.Label
    $lMeaning.Text = [string]$st['Meaning']
    $lMeaning.Location = New-Object System.Drawing.Point(18, 66)
    $lMeaning.Size = New-Object System.Drawing.Size(604, 34)
    $f.Controls.Add($lMeaning)

    $box = New-Object System.Windows.Forms.TextBox
    $box.Multiline = $true
    $box.ReadOnly = $true
    $box.ScrollBars = 'Vertical'
    $box.Location = New-Object System.Drawing.Point(18, 104)
    $box.Size = New-Object System.Drawing.Size(604, 120)
    $box.BackColor = [System.Drawing.Color]::White
    $f.Controls.Add($box)

    $lStep = New-Object System.Windows.Forms.Label
    $lStep.Location = New-Object System.Drawing.Point(18, 236)
    $lStep.Size = New-Object System.Drawing.Size(604, 22)
    $lStep.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $f.Controls.Add($lStep)

    $lWhy = New-Object System.Windows.Forms.Label
    $lWhy.Location = New-Object System.Drawing.Point(18, 260)
    $lWhy.Size = New-Object System.Drawing.Size(604, 34)
    $lWhy.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $f.Controls.Add($lWhy)

    $lResult = New-Object System.Windows.Forms.Label
    $lResult.Location = New-Object System.Drawing.Point(18, 298)
    $lResult.Size = New-Object System.Drawing.Size(604, 40)
    $f.Controls.Add($lResult)

    $bStep = New-Object System.Windows.Forms.Button
    $bStep.Location = New-Object System.Drawing.Point(18, 348)
    $bStep.Size = New-Object System.Drawing.Size(260, 30)
    $bStep.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
    $bStep.ForeColor = [System.Drawing.Color]::White
    $bStep.FlatStyle = 'Flat'
    $bStep.FlatAppearance.BorderSize = 0
    $f.Controls.Add($bStep)

    $bSkip = New-Object System.Windows.Forms.Button
    $bSkip.Text = 'Skip this step'
    $bSkip.Location = New-Object System.Drawing.Point(288, 348)
    $bSkip.Size = New-Object System.Drawing.Size(120, 30)
    $f.Controls.Add($bSkip)

    $bPage = New-Object System.Windows.Forms.Button
    $bPage.Text = 'Official page'
    $bPage.Location = New-Object System.Drawing.Point(416, 348)
    $bPage.Size = New-Object System.Drawing.Size(100, 30)
    $f.Controls.Add($bPage)

    $bClose = New-Object System.Windows.Forms.Button
    $bClose.Text = 'Close'
    $bClose.Location = New-Object System.Drawing.Point(524, 348)
    $bClose.Size = New-Object System.Drawing.Size(98, 30)
    $f.Controls.Add($bClose)

    $script:FixCtx = $ctx
    $script:FixStep = 0
    $script:FixTried = New-Object System.Collections.ArrayList

    $renderEvidence = {
        $c = $script:FixCtx
        $s = $c.State
        $lines = New-Object System.Collections.ArrayList
        if ([bool]$s['HasDriver']) {
            $drv = 'Driver bound: ' + [string]$s['Provider'] + ' ' + [string]$s['Version']
            if ($s['Date']) { $drv = $drv + ' (' + [string]$s['Date'] + ')' }
            if ($s['Inf']) { $drv = $drv + ', ' + [string]$s['Inf'] }
            $null = $lines.Add($drv)
        } else {
            $null = $lines.Add('Driver bound: none')
        }
        if ($c.Wu) { $null = $lines.Add('Windows Update offers: ' + [string]$c.Wu.Title + '  version ' + [string]$c.Wu.Version) }
        else { $null = $lines.Add('Windows Update offers: nothing for this device right now') }
        if ($c.Store) { $null = $lines.Add('Already on this PC in the driver store: ' + [string]$c.Store['Version'] + '  (' + [string]$c.Store['Inf'] + ')') }
        if ([bool]$s['Disabled']) { $null = $lines.Add('The device is switched off in Windows') }
        if ([bool]$s['Risky']) { $null = $lines.Add('This is a display, network, storage or input device: it gets an extra confirmation') }
        $box.Text = ($lines -join "`r`n")
    }

    $renderStep = {
        $c = $script:FixCtx
        $plan = $c.Plan
        & $renderEvidence
        if ($script:FixStep -ge $plan.Count) {
            $lStep.Text = 'No safe step left for this device'
            $lWhy.Text = 'The tool has done what it can without deleting a driver or editing the registry. Use the official page for a driver from the maker.'
            $bStep.Enabled = $false
            $bStep.Text = 'Nothing more to try'
            $bSkip.Enabled = $false
            return
        }
        $s = $plan[$script:FixStep]
        $lStep.Text = 'Step ' + [string]($script:FixStep + 1) + ' of ' + [string]$plan.Count + ': ' + [string]$s.Label
        $lWhy.Text = [string]$s.Why
        $bStep.Text = [string]$s.Label
        $bStep.Enabled = $true
        $bSkip.Enabled = ($plan.Count -gt 1)
        if ($s.Action -eq 'none') {
            $bStep.Text = 'Nothing to run for this one'
            $bStep.Enabled = $false
            $bSkip.Enabled = $false
        }
    }

    $runStep = {
        $c = $script:FixCtx
        $plan = $c.Plan
        if ($script:FixStep -ge $plan.Count) { return }
        $s = $plan[$script:FixStep]
        $d = $c.Device
        $before = [string]$c.State['CodeText']

        if ($s.Action -eq 'none') {
            $lResult.Text = 'Nothing to run for this one.'
            $bStep.Enabled = $false
            return
        }

        if ($s.Action -eq 'wuinstall') {
            $target = $c.Wu
            if ($target) {
                foreach ($it in $lvUpdates.Items) {
                    if ([string]$it.Tag.Title -eq [string]$target.Title) {
                        $it.Checked = $true
                        $it.Selected = $true
                        try { $it.EnsureVisible() } catch { }
                    }
                }
                $lResult.Text = 'Ticked in the main window. Close this panel and press Install selected there: it takes the backup first, then installs this driver.'
                Log-Line ('device fix: Windows Update driver chosen for ' + [string]$c.State['Name'])
            } else {
                $lResult.Text = 'That update is not in the list any more.'
            }
            $bStep.Enabled = $false
            return
        }

        if ([bool]$c.State['Risky']) {
            $ask = 'This is a ' + [string]$c.State['Class'] + ' device.' + "`r`n`r`n" + [string]$s.Label + "`r`n`r`n" + 'If it goes wrong the screen, the network or the disk may misbehave until the next restart. Continue?'
            $ans = 'No'
            try { $ans = ([System.Windows.Forms.MessageBox]::Show($ask, 'Risky device', 'YesNo', 'Warning', 'No')).ToString() } catch { $ans = 'No' }
            if ($ans -ne 'Yes') { return }
        }

        $bStep.Enabled = $false
        $bSkip.Enabled = $false
        $lResult.Text = 'Working...'
        try { [System.Windows.Forms.Application]::DoEvents() } catch { }

        $payload = @{ action = [string]$s.Action; instanceId = [string]$d.InstanceId; infPath = '' }
        if ($s.Action -eq 'storeinstall' -and $c.Store) { $payload['infPath'] = [string]$c.Store['Path'] }

        $r = Invoke-ElevatedFix $payload
        $null = $script:FixTried.Add(@{ action = [string]$s.Action; ok = [bool]$r.ok; detail = [string]$r.detail })

        $after = Get-DeviceState -InstanceId ([string]$d.InstanceId)
        $afterText = [string]$after['CodeText']
        if (-not $afterText) { $afterText = 'no problem code' }

        $entry = @{
            device = [string]$c.State['Name']
            class  = [string]$c.State['Class']
            before = $before
            action = [string]$s.Label
            result = $(if ([bool]$r.ok) { 'ran' } else { 'failed: ' + [string]$r.detail })
            after  = $afterText
        }
        try { $null = $S['FixAttempts'].Add($entry) } catch { }

        if ($after['Code'] -le 0 -and ([string]$after['Status'] -eq 'OK' -or [string]$after['Status'] -eq 'Unknown')) {
            $lResult.Text = 'Done. ' + $before + ' -> ' + $afterText + '.'
            $lStep.Text = 'Fixed'
            $lWhy.Text = 'Windows no longer reports a problem for this device.'
            $bStep.Text = 'Close'
            $bStep.Enabled = $true
            $bStep.Tag = 'close'
            Log-Line ('device fix: ' + [string]$c.State['Name'] + ' fixed, ' + $before + ' -> ' + $afterText)
            try { $S['Devices'] = Get-Inventory; Fill-DeviceList } catch { }
            return
        }

        $msg = 'The step ran'
        if (-not [bool]$r.ok) { $msg = 'The step did not finish: ' + [string]$r.detail }
        $lResult.Text = $msg + '. Now: ' + $afterText + '.'
        Log-Line ('device fix: ' + [string]$c.State['Name'] + ' ' + [string]$s.Action + ' -> ' + $afterText)
        $script:FixStep = $script:FixStep + 1
        $script:FixCtx.State = $after
        & $renderStep
        if ($script:FixStep -ge $plan.Count) {
            $lResult.Text = $lResult.Text + ' No safe step left; use the official page.'
        }
    }

    $bStep.Add_Click({
        try {
            if ([string]$bStep.Tag -eq 'close') { $f.Close(); return }
            & $runStep
        } catch { Show-Error 'The step failed.' $_ }
    })

    $bSkip.Add_Click({
        try {
            $script:FixStep = $script:FixStep + 1
            & $renderStep
        } catch { }
    })

    $bPage.Add_Click({
        try { Open-DevicePage -Device $Device } catch { }
    })

    $bClose.Add_Click({ try { $f.Close() } catch { } })

    $f.Add_Shown({
        try { & $renderStep } catch { }
    })

    try { $null = $f.ShowDialog($form) } catch { Show-Error 'The fix panel could not open.' $_ }
    try { $f.Dispose() } catch { }
}

function Fix-SelectedDevice {
    $it = $null
    try { if ($lvDevices.SelectedItems.Count -gt 0) { $it = $lvDevices.SelectedItems[0] } } catch { $it = $null }
    if ($null -eq $it) {
        try { [System.Windows.Forms.MessageBox]::Show('Pick a device in the list first.', 'Driver Tool', 'OK', 'Information') | Out-Null } catch { }
        return
    }
    Show-FixPanel -Device $it.Tag
}

function Start-BulkFix {
    if ($S['Busy']) { return }

    $items = New-Object System.Collections.ArrayList
    $names = New-Object System.Collections.ArrayList
    $skipped = 0

    foreach ($d in $S['Devices']) {
        if (-not $d.Status -or [string]$d.Status -eq 'OK') { continue }
        if (Test-RiskyDevice ([string]$d.Class)) { $skipped = $skipped + 1; continue }
        $ctx = $null
        try { $ctx = Get-DeviceFixContext $d } catch { $ctx = $null }
        if ($null -eq $ctx) { continue }
        $first = $null
        foreach ($s in $ctx.Plan) {
            if ($s.Action -eq 'restart' -or $s.Action -eq 'enable' -or $s.Action -eq 'scan') { $first = $s; break }
        }
        if ($null -eq $first) { continue }
        $null = $items.Add(@{ action = [string]$first.Action; instanceId = [string]$d.InstanceId; infPath = '' })
        $null = $names.Add(([string]$d.Name + '  ->  ' + [string]$first.Label))
    }

    if ($items.Count -eq 0) {
        $m = 'No device here can be helped with a safe automatic step.'
        if ($skipped -gt 0) { $m = $m + "`r`n`r`n" + [string]$skipped + ' problem device(s) are display, network, storage or input devices, so they are left for you to look at one by one.' }
        try { [System.Windows.Forms.MessageBox]::Show($m, 'Fix all', 'OK', 'Information') | Out-Null } catch { }
        return
    }

    $msg = 'One safe step for each of these ' + [string]$items.Count + ' devices:' + "`r`n`r`n" + ($names -join "`r`n") + "`r`n`r`n"
    if ($skipped -gt 0) { $msg = $msg + [string]$skipped + ' problem device(s) skipped: display, network, storage and input devices are never touched in bulk.' + "`r`n`r`n" }
    $msg = $msg + 'No driver is deleted, no registry is changed, and the PC is not restarted.'
    $ans = 'No'
    try { $ans = ([System.Windows.Forms.MessageBox]::Show($msg, 'Fix all safe problems', 'YesNo', 'Question', 'No')).ToString() } catch { $ans = 'No' }
    if ($ans -ne 'Yes') { return }

    Set-Working ('Trying one safe step on ' + [string]$items.Count + ' device(s). Windows may ask for permission.')
    try { [System.Windows.Forms.Application]::DoEvents() } catch { }

    $r = Invoke-ElevatedFix @{ items = @($items) }

    $S['Devices'] = Get-Inventory
    Fill-DeviceList
    Set-Ready 'Done with the bulk step. Check the device list for what changed.'

    $fixed = 0
    $still = 0
    foreach ($d in $S['Devices']) {
        if (-not $d.Status -or [string]$d.Status -eq 'OK') { continue }
        $still = $still + 1
    }
    $before = 0
    foreach ($d in $S['Before']) { if ($d.Status -and $d.Status -ne 'OK') { $before = $before + 1 } }

    $summary = 'Ran ' + [string]$items.Count + ' step(s).'
    if ([bool]$r.ok) { $summary = $summary + ' All reported success.' } else { $summary = $summary + ' Some reported a problem: ' + [string]$r.detail }
    $summary = $summary + ' Devices still showing a problem: ' + [string]$still + '.'
    try { [System.Windows.Forms.MessageBox]::Show($summary, 'Fix all', 'OK', 'Information') | Out-Null } catch { }
}

function Open-DevicePage {
    param($Device = $null)

    $d = $Device
    if ($null -eq $d) {
        $it = $null
        try { if ($lvDevices.SelectedItems.Count -gt 0) { $it = $lvDevices.SelectedItems[0] } } catch { $it = $null }
        if ($null -eq $it) {
            try { [System.Windows.Forms.MessageBox]::Show('Pick a device in the list first.', 'Driver Tool', 'OK', 'Information') | Out-Null } catch { }
            return
        }
        $d = $it.Tag
    }
    $url = ''
    try { $url = [string]$d.VendorUrl } catch { }
    if ($url) {
        Log-Line ('open: vendor page for ' + [string]$d.Name + ' -> ' + $url)
        try { Start-Process -FilePath $url | Out-Null } catch { Show-Error 'Could not open the browser.' $_ }
        return
    }

    $sys = $S['Sys']
    $oem = $null
    if ($sys) { $oem = Get-OemSupport ([string]$sys.Maker) }
    $msg = [string]$d.Name + "`r`n`r`n"
    if ($d.Vendor) { $msg = $msg + 'Vendor: ' + [string]$d.Vendor + "`r`n" }
    $msg = $msg + 'This vendor does not publish this driver itself, so it comes from the maker of the PC, for this exact model.' + "`r`n`r`n"
    if ($sys) {
        $msg = $msg + 'Model: ' + (([string]$sys.Maker + ' ' + [string]$sys.ModelExact).Trim()) + "`r`n"
        if ($sys.Serial) { $msg = $msg + 'Service tag / serial: ' + [string]$sys.Serial + "`r`n" }
    }
    if ($oem) {
        $msg = $msg + "`r`n" + 'Open the ' + $oem.Name + ' support page?'
        $ans = 'No'
        try { $ans = ([System.Windows.Forms.MessageBox]::Show($msg, 'Driver page', 'YesNo', 'Information', 'Yes')).ToString() } catch { $ans = 'No' }
        if ($ans -eq 'Yes') {
            Log-Line ('open: maker page for ' + [string]$d.Name + ' -> ' + $oem.Url)
            try { Start-Process -FilePath $oem.Url | Out-Null } catch { Show-Error 'Could not open the browser.' $_ }
        }
    } else {
        try { [System.Windows.Forms.MessageBox]::Show($msg, 'Driver page', 'OK', 'Information') | Out-Null } catch { }
    }
}

function Show-Log {
    $p = [string]$script:LogPath
    if (-not $p) {
        try { [System.Windows.Forms.MessageBox]::Show('The log file could not be created on this PC. Nothing was written.', 'Driver Tool', 'OK', 'Warning') | Out-Null } catch { }
        return
    }
    if (-not (Test-Path -LiteralPath $p)) { Write-LogFile 'log opened from the window' }
    try {
        Start-Process -FilePath $p | Out-Null
    } catch {
        try { Start-Process -FilePath 'notepad.exe' -ArgumentList ('"' + $p + '"') | Out-Null } catch {
            try { [System.Windows.Forms.MessageBox]::Show(('The log is here:' + "`r`n" + $p), 'Driver Tool', 'OK', 'Information') | Out-Null } catch { }
        }
    }
    Set-Status ('Log file: ' + $p)
}

function On-Report {
    if ($S['Busy']) { return }
    try {
        $path = Write-Reports -State $S -OutDir $S['OutDir'] -Stamp $S['Stamp'] -OpenReport
        if ($path) { Set-Status ('Report: ' + $path) }
    } catch {
        Show-Error 'Could not write the report.' $_
    }
}

# ------------------------------------------------------------------ wiring
$btnStop.Add_Click({
    try { Stop-Scan } catch { Show-Error 'Could not stop the scan.' $_ }
})

$btnDownload.Add_Click({
    try { Start-UpdateDownload } catch { Show-Error 'The update could not be downloaded.' $_ }
})

$btnScan.Add_Click({
    try {
        if ($S['Busy']) { return }
        Start-Search
    } catch { Show-Error 'Scan failed.' $_ }
})

$btnInstall.Add_Click({
    try { Start-Install } catch { Show-Error 'Install failed.' $_ }
})

$btnAll.Add_Click({
    try {
        if ($S['Busy']) { return }
        $anyUnchecked = $false
        foreach ($it in $lvUpdates.Items) {
            if (-not $it.Checked) { $anyUnchecked = $true; break }
        }
        foreach ($it in $lvUpdates.Items) { $it.Checked = $anyUnchecked }
        if ($anyUnchecked) { $btnAll.Text = 'Clear all' } else { $btnAll.Text = 'Select all' }
        Update-InstallButton
    } catch { }
})

$btnLog.Add_Click({
    try { Show-Log } catch { Show-Error 'Could not open the log.' $_ }
})

$btnReport.Add_Click({
    try { On-Report } catch { Show-Error 'Could not open the report.' $_ }
})

$btnBackup.Add_Click({
    try { Start-Backup } catch { Show-Error 'The backup could not start.' $_ }
})

$btnFixAll.Add_Click({
    try { Start-BulkFix } catch { Show-Error 'The bulk fix could not start.' $_ }
})

$btnClose.Add_Click({
    try { $form.Close() } catch { }
})

$cmbFilter.Add_SelectedIndexChanged({
    try { Fill-DeviceList } catch { }
})

$miPage.Add_Click({
    try { Open-DevicePage } catch { Show-Error 'Could not open the vendor page.' $_ }
})

$miFix.Add_Click({
    try { Fix-SelectedDevice } catch { Show-Error 'Could not open the fix panel.' $_ }
})

$miCopy.Add_Click({
    try {
        $it = $null
        if ($lvDevices.SelectedItems.Count -gt 0) { $it = $lvDevices.SelectedItems[0] }
        if ($it) {
            $d = $it.Tag
            $txt = [string]$d.Name
            if ($d.Vendor) { $txt = $txt + ' | vendor ' + [string]$d.Vendor }
            if ($d.InstanceId) { $txt = $txt + ' | ' + [string]$d.InstanceId }
            if ($d.HardwareId) { $txt = $txt + ' | ' + [string]$d.HardwareId }
            [System.Windows.Forms.Clipboard]::SetText($txt)
            Set-Status 'Copied the device details to the clipboard.'
        }
    } catch { }
})

$lvDevices.Add_DoubleClick({
    try { Open-DevicePage } catch { }
})

$menuDev.Add_Opening({
    try {
        $txt = 'Open the official driver page'
        if ($lvDevices.SelectedItems.Count -gt 0) {
            $d = $lvDevices.SelectedItems[0].Tag
            if ($d.Vendor) {
                if ($d.VendorUrl) { $txt = 'Open the ' + [string]$d.Vendor + ' driver page' }
                else { $txt = 'Where does the ' + [string]$d.Vendor + ' driver come from?' }
            }
        }
        $miPage.Text = $txt
    } catch { }
})

$lvUpdates.Add_ItemChecked({
    try { Update-InstallButton } catch { }
})

$form.Add_Shown({
    try { $form.Activate() } catch { }
    try { On-Shown } catch { Show-Error 'Startup failed.' $_ }
    try { Start-UpdateCheck } catch { }
})

$form.Add_FormClosing({
    param($sender, $e)
    try {
        if ($S['Busy']) {
            $e.Cancel = $true
            [System.Windows.Forms.MessageBox]::Show('Still working. Wait for it to finish, then close.', 'Driver Tool', 'OK', 'Information') | Out-Null
        }
    } catch { }
})

try {
    [System.Windows.Forms.Application]::Run($form)
} catch {
    $m = [string]$_.Exception.Message
    Log-Line ('FATAL: ' + $m)
    try {
        $p = Join-Path $S['OutDir'] 'driver-tool-error.txt'
        [System.IO.File]::WriteAllText($p, ('Driver Tool stopped.' + "`r`n" + $m + "`r`n" + [string]$_.ScriptStackTrace))
    } catch { }
    try { [System.Windows.Forms.MessageBox]::Show(('Driver Tool stopped.' + "`r`n`r`n" + $m), 'Driver Tool', 'OK', 'Error') | Out-Null } catch { }
}

Log-Line 'run end: window closed'
try { if ($S['Timer']) { $S['Timer'].Stop() } } catch { }
try { $form.Dispose() } catch { }
exit 0
