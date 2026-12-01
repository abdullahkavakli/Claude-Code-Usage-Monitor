<#
Claude Monitor - tray icon (Windows PowerShell 5.1, nothing to install).

Shows the Claude 5-hour usage percentage as an icon next to the clock.

Three data sources:
  1. Official limits: the file that statusline.py writes when it is set as the
     Claude Code status line. Re-read every few seconds. The last official value
     stays on screen until its reset time passes.
  2. Local stats and a fallback estimate: `claude-monitor --once --output json`,
     run in the background every -IntervalSeconds.
  3. Model-specific limits (e.g. weekly Fable): fetch_usage.py asks Anthropic's
     usage endpoint, at most every 5 minutes and only after Claude Code activity
     (every 30 minutes otherwise). The status line does not carry these.

Icon colours:  green / amber / red = official percentage
               blue-grey           = local estimate only (unreliable)
               dark grey           = no data

The interface is English. It switches to Turkish on a Turkish Windows, or with
-Language tr.

This file must stay saved as "UTF-8 with BOM" (it contains non-ASCII text).
#>
param(
    [ValidateSet('auto', 'en', 'tr')]
    [string]$Language     = 'auto',
    [int]$IntervalSeconds = 60,
    [string]$DataPath     = (Join-Path $env:USERPROFILE '.claude\projects'),
    [string]$CaptureFile  = (Join-Path $env:USERPROFILE '.claude-monitor\statusline\latest.json'),
    [string]$ApiStateFile = '',   # default: state\usage-api.json next to this script
    [string]$RenderTest   = '',   # test only: write sample icons to this PNG path, then exit
    [string]$RenderOverlay = '',  # test only: write sample mini windows to this PNG path, then exit
    [switch]$SelfTest             # test only: poll once, print what would be shown, then exit
)

$ErrorActionPreference = 'Stop'

$Root        = $PSScriptRoot
$MonitorExe  = Join-Path $Root '.venv\Scripts\claude-monitor.exe'
$PythonExe   = Join-Path $Root '.venv\Scripts\python.exe'
$FetchScript = Join-Path $Root 'fetch_usage.py'
$LogFile     = Join-Path $Root 'tray.log'
if (-not $ApiStateFile) { $ApiStateFile = Join-Path $Root 'state\usage-api.json' }
$env:PYTHONUTF8 = '1'

Add-Type -Namespace ClaudeTray -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
[DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr handle);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr window, IntPtr insertAfter, int x, int y, int width, int height, uint flags);
'@
# Must run before any window exists, so the icon is drawn at the real pixel size.
[void][ClaudeTray.Native]::SetProcessDPIAware()

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$ColGreen    = [System.Drawing.Color]::FromArgb(255, 28, 148, 80)
$ColAmber    = [System.Drawing.Color]::FromArgb(255, 204, 122, 0)
$ColRed      = [System.Drawing.Color]::FromArgb(255, 214, 48, 49)
$ColEstimate = [System.Drawing.Color]::FromArgb(255, 74, 104, 150)
$ColIdle     = [System.Drawing.Color]::FromArgb(255, 85, 85, 85)
# Mini window
$ColPanel    = [System.Drawing.Color]::FromArgb(255, 30, 30, 30)
$ColBorder   = [System.Drawing.Color]::FromArgb(255, 78, 78, 78)
$ColTrack    = [System.Drawing.Color]::FromArgb(255, 64, 64, 64)
$ColText     = [System.Drawing.Color]::FromArgb(255, 232, 232, 232)

$Inv = [System.Globalization.CultureInfo]::InvariantCulture

# ------------------------------------------------------------------ texts ---

# English unless Windows itself is in Turkish, or -Language says otherwise.
if ($Language -eq 'auto') {
    $Language = 'en'
    if ([System.Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName -eq 'tr') { $Language = 'tr' }
}

$Texts = @{
    en = @{
        Culture        = 'en-US'
        Percent        = '{0}%'
        FiveLabel      = '5 hours';  FiveShort  = '5h'
        SevenLabel     = '7 days';   SevenShort = '7d'
        WeeklySuffix   = ' (7 days)'
        SessionSuffix  = ' (5 hours)'
        Resets         = 'resets {0}'
        WindowReset    = 'window has reset'
        ResetShort     = 'reset'
        Estimated      = 'estimated'
        Official       = 'official'
        SourceOfficial = 'Source: official limit'
        SourceEstimate = 'Source: local estimate, no official data'
        SourceLogs     = 'Source: local logs, no official data'
        NoOfficial     = 'no official data'
        NoData         = 'no data'
        NoSession      = 'no active session'
        Local          = 'This session (local): ${0}  ·  {1} tokens'
        LocalIdle      = 'This session (local): no active session'
        JustNow        = 'just now'
        MinutesAgo     = '{0} min ago'
        HoursAgo       = '{0} h ago'
        MenuWindow     = 'Mini window'
        MenuRefresh    = 'Refresh now'
        MenuOpen       = 'Open detailed monitor'
        MenuExit       = 'Exit'
    }
    tr = @{
        Culture        = 'tr-TR'
        Percent        = '%{0}'
        FiveLabel      = '5 saat';   FiveShort  = '5sa'
        SevenLabel     = '7 gün';    SevenShort = '7 gün'
        WeeklySuffix   = ' (7 gün)'
        SessionSuffix  = ' (5 saat)'
        Resets         = 'sıfırlanma {0}'
        WindowReset    = 'pencere sıfırlandı'
        ResetShort     = 'sıfırlandı'
        Estimated      = 'tahmini'
        Official       = 'resmi'
        SourceOfficial = 'Kaynak: resmi limit'
        SourceEstimate = 'Kaynak: yerel tahmin, resmi veri yok'
        SourceLogs     = 'Kaynak: yerel loglar, resmi veri yok'
        NoOfficial     = 'resmi veri yok'
        NoData         = 'veri yok'
        NoSession      = 'aktif oturum yok'
        Local          = 'Bu oturum (yerel): ${0}  ·  {1} token'
        LocalIdle      = 'Bu oturum (yerel): aktif oturum yok'
        JustNow        = 'az önce'
        MinutesAgo     = '{0} dk önce'
        HoursAgo       = '{0} sa önce'
        MenuWindow     = 'Mini pencere'
        MenuRefresh    = 'Şimdi yenile'
        MenuOpen       = 'Ayrıntılı monitörü aç'
        MenuExit       = 'Çıkış'
    }
}
$T = $Texts[$Language]
$DayCulture = [System.Globalization.CultureInfo]::GetCultureInfo($T.Culture)

# ---------------------------------------------------------------- helpers ---

function Write-Log([string]$Message) {
    try {
        if ((Test-Path -LiteralPath $LogFile) -and ((Get-Item -LiteralPath $LogFile).Length -gt 200KB)) {
            Remove-Item -LiteralPath $LogFile -Force
        }
        $line = '{0}  {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Message
        Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8
    } catch { }
}

# Safe nested property lookup on ConvertFrom-Json output: Get-Prop $obj 'a.b.c'
function Get-Prop($Object, [string]$Path) {
    foreach ($name in $Path.Split('.')) {
        if ($null -eq $Object) { return $null }
        $prop = $Object.PSObject.Properties[$name]
        if ($null -eq $prop) { return $null }
        $Object = $prop.Value
    }
    return $Object
}

# Official percentages are 0-100. A much larger number is a known Claude Code bug
# (the reset timestamp leaking into the field), so it is dropped.
function ConvertTo-Percent($Value, [switch]$AllowOver) {
    if ($null -eq $Value -or $Value -is [bool] -or $Value -isnot [ValueType]) { return $null }
    $d = [double]$Value
    if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or $d -lt 0) { return $null }
    if ($d -gt 100 -and -not $AllowOver) {
        if ($d -le 101) { return 100.0 }
        return $null
    }
    return $d
}

function ConvertTo-Epoch($Value) {
    if ($null -eq $Value -or $Value -is [bool] -or $Value -isnot [ValueType]) { return $null }
    $d = [double]$Value
    if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or $d -le 0) { return $null }
    return [long][Math]::Floor($d)
}

function Format-Clock([long]$Epoch) {
    return [DateTimeOffset]::FromUnixTimeSeconds($Epoch).ToLocalTime().ToString('HH:mm', $Inv)
}

function Format-DayClock([long]$Epoch) {
    return [DateTimeOffset]::FromUnixTimeSeconds($Epoch).ToLocalTime().ToString('ddd HH:mm', $DayCulture)
}

function Format-Age([long]$Seconds) {
    if ($Seconds -lt 90)   { return $T.JustNow }
    if ($Seconds -lt 3600) { return ($T.MinutesAgo -f [int][Math]::Floor($Seconds / 60)) }
    return ($T.HoursAgo -f [int][Math]::Floor($Seconds / 3600))
}

# "52%" in English, "%52" in Turkish.
function Format-Pct($Value) {
    return ($T.Percent -f $Value)
}

# One menu line for a limit window: "<name>: <percent>  ·  resets <time>".
function Format-LimitLine([string]$Name, [int]$Percent, $Window, [string]$ResetTime) {
    if ($Window.Rolled) { return ('{0}: {1}  ·  {2}' -f $Name, (Format-Pct 0), $T.WindowReset) }
    if ($ResetTime)     { return ('{0}: {1}  ·  {2}' -f $Name, (Format-Pct $Percent), ($T.Resets -f $ResetTime)) }
    return ('{0}: {1}' -f $Name, (Format-Pct $Percent))
}

function Format-Tokens($Count) {
    $n = [double]$Count
    if ($n -ge 1000000) { return ($n / 1000000).ToString('0.0', $Inv) + 'M' }
    if ($n -ge 1000)    { return ($n / 1000).ToString('0', $Inv) + 'K' }
    return $n.ToString('0', $Inv)
}

function Get-LevelColor([double]$Percent) {
    if ($Percent -ge 85) { return $ColRed }
    if ($Percent -ge 60) { return $ColAmber }
    return $ColGreen
}

# Reads a small JSON file with a shared open, so a writer can replace it meanwhile.
function Read-JsonShared([string]$Path) {
    $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
        ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
    try {
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
        return ($reader.ReadToEnd() | ConvertFrom-Json)
    } finally {
        $stream.Dispose()
    }
}

# ------------------------------------------------------- official capture ---

$script:lastOfficial = $null
$script:lastApi      = $null

# Limits only the usage endpoint reports (written by fetch_usage.py), e.g. weekly Fable.
function Read-ApiLimits([long]$Now) {
    if (-not (Test-Path -LiteralPath $ApiStateFile)) { return $null }
    try {
        $saved = Read-JsonShared $ApiStateFile
    } catch {
        return $script:lastApi
    }
    $script:lastApi = $null
    $fetched = ConvertTo-Epoch (Get-Prop $saved 'fetched_at_epoch')
    if ($null -eq $fetched -or ($Now - $fetched) -gt 86400) { return $null }
    $scoped = @()
    foreach ($limit in @(Get-Prop $saved 'limits')) {
        $label = Get-Prop $limit 'label'
        $pct   = ConvertTo-Percent (Get-Prop $limit 'percent')
        if (-not $label -or $null -eq $pct) { continue }   # account-wide limits come from the status line
        $reset  = ConvertTo-Epoch (Get-Prop $limit 'resets_at_epoch')
        $rolled = ($null -ne $reset -and $Now -ge $reset)
        if ($rolled) { $pct = 0.0; $reset = $null }
        $scoped += @{ Label = [string]$label; Group = [string](Get-Prop $limit 'group'); Pct = $pct; Reset = $reset; Rolled = $rolled }
    }
    $script:lastApi = @{ Fetched = $fetched; Scoped = $scoped }
    return $script:lastApi
}

function Read-Official {
    if (-not (Test-Path -LiteralPath $CaptureFile)) {
        $script:lastOfficial = $null
        return $null
    }
    try {
        $capture = Read-JsonShared $CaptureFile
    } catch {
        return $script:lastOfficial   # keep the last good read
    }
    $limits   = Get-Prop $capture 'rate_limits'
    $captured = ConvertTo-Epoch (Get-Prop $capture 'captured_at_epoch')
    $now      = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    # The hook writes whenever Claude Code is in use. A capture older than a day means
    # the hook is not running (or nothing was used), so it is not shown as official.
    if ($null -eq $limits -or $null -eq $captured -or ($now - $captured) -gt 86400) {
        $script:lastOfficial = $null
        return $null
    }
    $script:lastOfficial = @{
        Captured = $captured
        Five     = Get-Prop $limits 'five_hour'
        Seven    = Get-Prop $limits 'seven_day'
    }
    return $script:lastOfficial
}

# One official window -> @{ Pct; Reset; Rolled } or $null when unusable.
function Get-WindowState($Window, $Captured, [long]$Now, [long]$WindowSeconds) {
    if ($null -eq $Window) { return $null }
    $pct   = ConvertTo-Percent (Get-Prop $Window 'used_percentage')
    $reset = ConvertTo-Epoch (Get-Prop $Window 'resets_at')
    if ($null -ne $reset -and $Now -ge $reset) {
        # The window ended after the last capture, so usage is back to zero.
        return @{ Pct = 0.0; Reset = $null; Rolled = $true }
    }
    if ($null -eq $pct) { return $null }
    if ($null -eq $reset -and $null -ne $Captured -and ($Now - $Captured) -gt $WindowSeconds) { return $null }
    return @{ Pct = $pct; Reset = $reset; Rolled = $false }
}

# ---------------------------------------------------------- display state ---

function Get-DisplayState($Official, $Snapshot, [long]$Now, $Api = $null) {
    $state = @{
        IconText = '–'; Color = $ColIdle
        Five = ''; Seven = ''; Scoped = @(); Source = ''; Local = ''
        Tooltip = "Claude Monitor`n$($T.NoData)"
    }

    $five = $null; $seven = $null
    if ($Official) {
        $five  = Get-WindowState $Official.Five  $Official.Captured $Now 18000
        $seven = Get-WindowState $Official.Seven $Official.Captured $Now 604800
    }

    $age = ''
    if ($Official -and $null -ne $Official.Captured) { $age = Format-Age ($Now - $Official.Captured) }

    # Second tooltip line: the 7-day limit, then model-specific limits.
    $weekTip = ''
    $p7 = 0
    if ($seven) {
        $p7 = [int][Math]::Round($seven.Pct)
        $resetTime = ''
        if ($seven.Reset) { $resetTime = Format-DayClock $seven.Reset }
        $state.Seven = Format-LimitLine $T.SevenLabel $p7 $seven $resetTime
        $weekTip = "`n$($T.SevenShort) $(Format-Pct $p7)"
    }

    # Model-specific limits from the usage endpoint, e.g. "Fable (7 days): 39%".
    $scopedRows = @()
    if ($Api) {
        $apiAge = $Now - $Api.Fetched
        foreach ($limit in $Api.Scoped) {
            $ps = [int][Math]::Round($limit.Pct)
            $name = $limit.Label
            if ($limit.Group -eq 'weekly')      { $name += $T.WeeklySuffix }
            elseif ($limit.Group -eq 'session') { $name += $T.SessionSuffix }
            $resetTime = ''
            if ($limit.Reset) { $resetTime = Format-DayClock $limit.Reset }
            $line = Format-LimitLine $name $ps $limit $resetTime
            if ($apiAge -gt 900) { $line += '  ({0})' -f (Format-Age $apiAge) }
            $state.Scoped += $line
            $scopedRows += @{ Label = $limit.Label; Pct = $limit.Pct; Text = (Format-Pct $ps); Color = (Get-LevelColor $limit.Pct) }
            $part = '{0} {1}' -f $limit.Label, (Format-Pct $ps)
            if ($weekTip) { $weekTip += " · $part" } else { $weekTip = "`n$part" }
        }
    }

    $isEstimate = $false
    if ($five) {
        $p5 = [int][Math]::Round($five.Pct)
        $state.IconText = "$p5"
        $state.Color    = Get-LevelColor $five.Pct
        $state.Source   = '{0} ({1})' -f $T.SourceOfficial, $age
        $clock = ''
        if ($five.Reset) { $clock = Format-Clock $five.Reset }
        $state.Five = Format-LimitLine $T.FiveLabel $p5 $five $clock
        $head = 'Claude {0} {1}' -f $T.FiveShort, (Format-Pct $p5)
        if ($five.Rolled) { $head += ' ({0})' -f $T.ResetShort }
        elseif ($clock)   { $head += " → $clock" }
        $state.Tooltip = "$head$weekTip`n$($T.Official) · $age"
    } else {
        $estimate   = ConvertTo-Percent (Get-Prop $Snapshot 'limits.five_hour.used_percentage') -AllowOver
        $confidence = Get-Prop $Snapshot 'limits.five_hour.confidence'
        if ($null -ne $estimate) {
            $pe = [int][Math]::Round([Math]::Min($estimate, 100.0))
            $state.IconText = "$pe"
            $resetText = ''
            $reset = ConvertTo-Epoch (Get-Prop $Snapshot 'limits.five_hour.resets_at_epoch')
            if ($null -ne $reset -and $reset -gt $Now) { $resetText = '  ·  ' + ($T.Resets -f (Format-Clock $reset)) }
            if ($confidence -eq 'official') {
                $state.Color   = Get-LevelColor $estimate
                $state.Five    = ('{0}: {1}' -f $T.FiveLabel, (Format-Pct $pe)) + $resetText
                $state.Source  = $T.SourceOfficial
                $state.Tooltip = "Claude $($T.FiveShort) $(Format-Pct $pe)$weekTip`n$($T.Official)"
            } else {
                $isEstimate    = $true
                $state.Color   = $ColEstimate
                $state.Five    = ('{0}: ~{1} ({2})' -f $T.FiveLabel, (Format-Pct $pe), $T.Estimated) + $resetText
                $state.Source  = $T.SourceEstimate
                $state.Tooltip = "Claude $($T.FiveShort) ~$(Format-Pct $pe) ($($T.Estimated))$weekTip`n$($T.NoOfficial)"
            }
        } elseif ($Snapshot) {
            $state.Five    = '{0}: {1}' -f $T.FiveLabel, $T.NoSession
            $state.Source  = $T.SourceLogs
            $state.Tooltip = "Claude Monitor`n$($T.NoSession)$weekTip"
        }
    }

    if ($Snapshot) {
        $cost   = Get-Prop $Snapshot 'local.cost_usd'
        $tokens = Get-Prop $Snapshot 'local.tokens.total_tokens'
        if ((Get-Prop $Snapshot 'local.is_active') -and $null -ne $cost -and $null -ne $tokens) {
            $state.Local = $T.Local -f ([double]$cost).ToString('0.00', $Inv), (Format-Tokens $tokens)
        } else {
            $state.Local = $T.LocalIdle
        }
    }

    # Rows for the mini window: 5 hours, 7 days, then model-specific limits.
    $rows = @()
    if ($state.IconText -eq '–') {
        $rows += @{ Label = $T.FiveLabel; Pct = $null; Text = '–'; Color = $ColIdle }
    } else {
        $text = Format-Pct $state.IconText
        if ($isEstimate) { $text = "~$text" }
        $rows += @{ Label = $T.FiveLabel; Pct = [double]$state.IconText; Text = $text; Color = $state.Color }
    }
    if ($seven) { $rows += @{ Label = $T.SevenLabel; Pct = $seven.Pct; Text = (Format-Pct $p7); Color = (Get-LevelColor $seven.Pct) } }
    else        { $rows += @{ Label = $T.SevenLabel; Pct = $null; Text = '–'; Color = $ColIdle } }
    $state.Rows = $rows + $scopedRows

    # NotifyIcon throws if the tooltip is 64 characters or longer. Shorten in steps:
    # drop the "Claude " prefix, then the last line, then cut.
    if ($state.Tooltip.Length -gt 63 -and $state.Tooltip.StartsWith('Claude ' + $T.FiveShort)) {
        $state.Tooltip = $state.Tooltip.Substring(7)
    }
    if ($state.Tooltip.Length -gt 63) {
        $lastBreak = $state.Tooltip.LastIndexOf("`n")
        if ($lastBreak -gt 0) { $state.Tooltip = $state.Tooltip.Substring(0, $lastBreak) }
    }
    if ($state.Tooltip.Length -gt 63) { $state.Tooltip = $state.Tooltip.Substring(0, 63) }
    return $state
}

# ------------------------------------------------------------ icon drawing ---

function New-UsageBitmap([int]$Size, [string]$Text, [System.Drawing.Color]$Back) {
    $bitmap = New-Object System.Drawing.Bitmap($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bitmap)
    $font = $null
    try {
        $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
        $g.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $g.Clear([System.Drawing.Color]::Transparent)

        [float]$s = $Size
        [float]$d = 2 * [Math]::Max(2.0, $Size / 5.0)
        $shape = New-Object System.Drawing.Drawing2D.GraphicsPath
        $shape.AddArc([float]0, [float]0, $d, $d, [float]180, [float]90)
        $shape.AddArc([float]($s - $d), [float]0, $d, $d, [float]270, [float]90)
        $shape.AddArc([float]($s - $d), [float]($s - $d), $d, $d, [float]0, [float]90)
        $shape.AddArc([float]0, [float]($s - $d), $d, $d, [float]90, [float]90)
        $shape.CloseFigure()
        $brush = New-Object System.Drawing.SolidBrush($Back)
        $g.FillPath($brush, $shape)
        $brush.Dispose(); $shape.Dispose()

        $format = [System.Drawing.StringFormat][System.Drawing.StringFormat]::GenericTypographic.Clone()
        $format.Alignment     = [System.Drawing.StringAlignment]::Center
        $format.LineAlignment = [System.Drawing.StringAlignment]::Center
        $format.FormatFlags   = $format.FormatFlags -bor [System.Drawing.StringFormatFlags]::NoClip

        # Largest bold size whose text still fits inside the square.
        [float]$px = $s * 0.80
        while ($true) {
            $font = New-Object System.Drawing.Font('Segoe UI', $px, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
            $width = $g.MeasureString($Text, $font, 1000, $format).Width
            if ($width -le ($s - 1.5) -or $px -le 5) { break }
            $font.Dispose()
            $px -= 0.5
        }
        # Digits sit low in their line box; nudge them up so they look centred.
        $area = New-Object System.Drawing.RectangleF([float]0, [float](-0.05 * $s), $s, $s)
        $g.DrawString($Text, $font, [System.Drawing.Brushes]::White, $area, $format)
        $format.Dispose()
    } finally {
        if ($font) { $font.Dispose() }
        $g.Dispose()
    }
    return $bitmap
}

if ($RenderTest) {
    $samples = @(
        @('7', $ColGreen), @('42', $ColGreen), @('68', $ColAmber), @('93', $ColRed), @('100', $ColRed),
        @('0', $ColGreen), @('37', $ColEstimate), @('100', $ColEstimate), @('–', $ColIdle)
    )
    $sizes = @(16, 20, 24, 32)
    $zoom = 5; $pad = 12
    $sheetW = $pad + $samples.Count * (32 * $zoom + $pad)
    $rowH   = 32 * $zoom + $pad
    $sheet  = New-Object System.Drawing.Bitmap($sheetW, ($pad + $sizes.Count * $rowH + 60))
    $sg = [System.Drawing.Graphics]::FromImage($sheet)
    $sg.Clear([System.Drawing.Color]::FromArgb(255, 32, 32, 32))
    $sg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
    $sg.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
    for ($r = 0; $r -lt $sizes.Count; $r++) {
        for ($c = 0; $c -lt $samples.Count; $c++) {
            $bmp = New-UsageBitmap $sizes[$r] $samples[$c][0] $samples[$c][1]
            $sg.DrawImage($bmp, ($pad + $c * (32 * $zoom + $pad)), ($pad + $r * $rowH), ($sizes[$r] * $zoom), ($sizes[$r] * $zoom))
            $bmp.Dispose()
        }
    }
    # Bottom strip: the same icons at their real size, as they appear on the taskbar.
    $x = $pad
    foreach ($size in $sizes) {
        foreach ($sample in $samples) {
            $bmp = New-UsageBitmap $size $sample[0] $sample[1]
            $sg.DrawImageUnscaled($bmp, $x, ($pad + $sizes.Count * $rowH + 10))
            $bmp.Dispose()
            $x += $size + 6
        }
        $x += 14
    }
    $sg.Dispose()
    $sheet.Save($RenderTest, [System.Drawing.Imaging.ImageFormat]::Png)
    $sheet.Dispose()
    return
}

# ----------------------------------------------------- mini window drawing ---

# Sizes for the mini window at a DPI scale. The label column fits the longest label.
function Get-OverlayLayout($Graphics, $Rows, [double]$Scale) {
    $layout = @{
        Scale    = $Scale
        Pad      = [int][Math]::Round(8 * $Scale)
        RowH     = [int][Math]::Round(20 * $Scale)
        Gap      = [int][Math]::Round(8 * $Scale)
        BarW     = [int][Math]::Round(64 * $Scale)
        BarH     = [int][Math]::Round(6 * $Scale)
        Font     = New-Object System.Drawing.Font('Segoe UI', [float](12 * $Scale), [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
        FontBold = New-Object System.Drawing.Font('Segoe UI', [float](12 * $Scale), [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
    }
    $labelWidth = 0.0
    foreach ($row in $Rows) {
        $labelWidth = [Math]::Max($labelWidth, [double]$Graphics.MeasureString($row.Label, $layout.Font).Width)
    }
    $layout.LabelW = [int][Math]::Ceiling($labelWidth)
    $layout.PctW   = [int][Math]::Ceiling($Graphics.MeasureString(('~' + (Format-Pct 100)), $layout.FontBold).Width)
    $layout.Width  = 2 * $layout.Pad + $layout.LabelW + $layout.Gap + $layout.BarW + $layout.Gap + $layout.PctW
    $layout.Height = 2 * $layout.Pad + @($Rows).Count * $layout.RowH
    return $layout
}

# One line per limit:  label | bar | percent
function Draw-Overlay($Graphics, $Rows, $Layout) {
    $Graphics.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::None
    $Graphics.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::ClearTypeGridFit
    $Graphics.Clear($ColPanel)

    $pen        = New-Object System.Drawing.Pen($ColBorder)
    $textBrush  = New-Object System.Drawing.SolidBrush($ColText)
    $trackBrush = New-Object System.Drawing.SolidBrush($ColTrack)
    $left  = New-Object System.Drawing.StringFormat
    $right = New-Object System.Drawing.StringFormat
    try {
        $Graphics.DrawRectangle($pen, 0, 0, ($Layout.Width - 1), ($Layout.Height - 1))
        $left.LineAlignment  = [System.Drawing.StringAlignment]::Center
        $left.FormatFlags    = [System.Drawing.StringFormatFlags]::NoWrap
        $right.LineAlignment = [System.Drawing.StringAlignment]::Center
        $right.Alignment     = [System.Drawing.StringAlignment]::Far
        $right.FormatFlags   = [System.Drawing.StringFormatFlags]::NoWrap

        $y = $Layout.Pad
        foreach ($row in $Rows) {
            $x = $Layout.Pad
            $labelArea = New-Object System.Drawing.RectangleF([float]$x, [float]$y, [float]($Layout.LabelW + 4), [float]$Layout.RowH)
            $Graphics.DrawString($row.Label, $Layout.Font, $textBrush, $labelArea, $left)

            $x += $Layout.LabelW + $Layout.Gap
            $barY = $y + [int][Math]::Floor(($Layout.RowH - $Layout.BarH) / 2)
            $Graphics.FillRectangle($trackBrush, $x, $barY, $Layout.BarW, $Layout.BarH)
            if ($null -ne $row.Pct) {
                $share = [Math]::Min([Math]::Max([double]$row.Pct, 0.0), 100.0) / 100.0
                $fill  = [int][Math]::Round($Layout.BarW * $share)
                if ($share -gt 0 -and $fill -lt 2) { $fill = 2 }   # keep a small value visible
                if ($fill -gt 0) {
                    $fillBrush = New-Object System.Drawing.SolidBrush($row.Color)
                    $Graphics.FillRectangle($fillBrush, $x, $barY, $fill, $Layout.BarH)
                    $fillBrush.Dispose()
                }
            }

            $x += $Layout.BarW + $Layout.Gap
            $pctArea = New-Object System.Drawing.RectangleF([float]$x, [float]$y, [float]$Layout.PctW, [float]$Layout.RowH)
            $Graphics.DrawString($row.Text, $Layout.FontBold, $textBrush, $pctArea, $right)
            $y += $Layout.RowH
        }
    } finally {
        $pen.Dispose(); $textBrush.Dispose(); $trackBrush.Dispose(); $left.Dispose(); $right.Dispose()
    }
}

if ($RenderOverlay) {
    $sampleSets = @(
        @( @{ Label = $T.FiveLabel;  Pct = 52.0; Text = (Format-Pct 52); Color = $ColGreen },
           @{ Label = $T.SevenLabel; Pct = 26.0; Text = (Format-Pct 26); Color = $ColGreen },
           @{ Label = 'Fable';       Pct = 40.0; Text = (Format-Pct 40); Color = $ColGreen } ),
        @( @{ Label = $T.FiveLabel;  Pct = 91.0;  Text = (Format-Pct 91);  Color = $ColRed },
           @{ Label = $T.SevenLabel; Pct = 68.0;  Text = (Format-Pct 68);  Color = $ColAmber },
           @{ Label = 'Fable';       Pct = 100.0; Text = (Format-Pct 100); Color = $ColRed } ),
        @( @{ Label = $T.FiveLabel;  Pct = 100.0; Text = ('~' + (Format-Pct 100)); Color = $ColEstimate },
           @{ Label = $T.SevenLabel; Pct = $null; Text = '–';                     Color = $ColIdle } )
    )
    $sheet = New-Object System.Drawing.Bitmap(1000, 330)
    $sg = [System.Drawing.Graphics]::FromImage($sheet)
    $sg.Clear([System.Drawing.Color]::FromArgb(255, 0, 99, 140))
    $y = 16
    foreach ($scale in @(1.0, 1.25, 1.5)) {
        $x = 16
        foreach ($rows in $sampleSets) {
            $layout = Get-OverlayLayout $sg $rows $scale
            $panel  = New-Object System.Drawing.Bitmap($layout.Width, $layout.Height)
            $pg = [System.Drawing.Graphics]::FromImage($panel)
            Draw-Overlay $pg $rows $layout
            $pg.Dispose()
            $sg.DrawImageUnscaled($panel, $x, $y)
            $x += $layout.Width + 24
            $panel.Dispose(); $layout.Font.Dispose(); $layout.FontBold.Dispose()
        }
        $y += [int](76 * $scale) + 20
    }
    $sg.Dispose()
    $sheet.Save($RenderOverlay, [System.Drawing.Imaging.ImageFormat]::Png)
    $sheet.Dispose()
    return
}

# ------------------------------------------------------------- snapshots ---

$script:snapshot = $null
$script:poll     = $null
$script:nextPoll = Get-Date

function New-PollStartInfo {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName               = $MonitorExe
    $info.Arguments              = '--once --output json --data-paths "{0}"' -f $DataPath.TrimEnd('\')
    $info.WorkingDirectory       = $Root
    $info.UseShellExecute        = $false
    $info.CreateNoWindow         = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError  = $true
    $info.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $info.StandardErrorEncoding  = [System.Text.Encoding]::UTF8
    return $info
}

function Start-Poll {
    $process = [System.Diagnostics.Process]::Start((New-PollStartInfo))
    $script:poll = @{
        Process = $process
        Out     = $process.StandardOutput.ReadToEndAsync()
        Err     = $process.StandardError.ReadToEndAsync()
        Started = Get-Date
    }
}

function Complete-Poll {
    $poll = $script:poll
    $script:poll = $null
    $script:nextPoll = (Get-Date).AddSeconds($IntervalSeconds)
    $out = $poll.Out.Result
    $err = $poll.Err.Result
    $code = $poll.Process.ExitCode
    $poll.Process.Dispose()
    try {
        $script:snapshot = $out | ConvertFrom-Json
    } catch {
        $detail = ($err + ' ' + $out).Trim()
        if ($detail.Length -gt 300) { $detail = $detail.Substring(0, 300) }
        Write-Log ("claude-monitor exit {0}, output was not JSON: {1}" -f $code, $detail)
    }
}

# ---------------------------------------------- usage endpoint (Fable etc.) ---

$script:fetch          = $null
$script:lastFetchStart = [long]0
$script:lastFetchCode  = 0

function Test-FetchDue([long]$Now) {
    if (-not (Test-Path -LiteralPath $FetchScript)) { return $false }
    $sinceLast = $Now - $script:lastFetchStart
    if ($sinceLast -lt 300)  { return $false }
    if ($sinceLast -ge 1800) { return $true }
    # Between 5 and 30 minutes: only if Claude Code was used since the last fetch.
    $official = $script:lastOfficial
    return [bool]($official -and $null -ne $official.Captured -and $official.Captured -gt $script:lastFetchStart)
}

function Start-Fetch {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName         = $PythonExe
    $info.Arguments        = '-I -X utf8 "{0}"' -f $FetchScript
    $info.WorkingDirectory = $Root
    $info.UseShellExecute  = $false
    $info.CreateNoWindow   = $true
    $script:lastFetchStart = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $script:fetch = @{ Process = [System.Diagnostics.Process]::Start($info); Started = Get-Date }
}

function Complete-Fetch {
    $code = $script:fetch.Process.ExitCode
    $script:fetch.Process.Dispose()
    $script:fetch = $null
    # Log a failure once, not on every retry. 2 = HTTP error, 3 = network error.
    if ($code -ne 0 -and $code -ne $script:lastFetchCode) { Write-Log "usage fetch failed, exit code $code" }
    $script:lastFetchCode = $code
}

if ($SelfTest) {
    Start-Poll
    $script:poll.Process.WaitForExit()
    Complete-Poll
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    # Reads the saved usage-endpoint file only; the self-test never calls the endpoint.
    $state = Get-DisplayState (Read-Official) $script:snapshot $now (Read-ApiLimits $now)
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    'ICON    : [{0}]  colour {1}' -f $state.IconText, $state.Color.Name
    'TOOLTIP : ({0} chars) ' -f $state.Tooltip.Length + ($state.Tooltip -replace "`n", ' | ')
    'MENU    : ' + $state.Five
    'MENU    : ' + $state.Seven
    foreach ($line in $state.Scoped) { 'MENU    : ' + $line }
    'WINDOW  : ' + (@($state.Rows | ForEach-Object { '{0} {1}' -f $_.Label, $_.Text }) -join '  |  ')
    'MENU    : ' + $state.Source
    'MENU    : ' + $state.Local
    return
}

# -------------------------------------------------------------- tray icon ---

$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\ClaudeMonitorTray', [ref]$createdNew)
if (-not $createdNew) { return }   # already running

[System.Windows.Forms.Application]::EnableVisualStyles()

$notify = New-Object System.Windows.Forms.NotifyIcon
$menu   = New-Object System.Windows.Forms.ContextMenuStrip

$lblFive   = New-Object System.Windows.Forms.ToolStripLabel
$lblSeven  = New-Object System.Windows.Forms.ToolStripLabel
$lblSource = New-Object System.Windows.Forms.ToolStripLabel
$lblLocal  = New-Object System.Windows.Forms.ToolStripLabel
# Up to three model-specific limit lines (e.g. Fable); hidden when unused.
$lblScoped = @(1..3 | ForEach-Object { New-Object System.Windows.Forms.ToolStripLabel })
$itemOverlay = New-Object System.Windows.Forms.ToolStripMenuItem($T.MenuWindow)
$itemOverlay.CheckOnClick = $true
$itemRefresh = New-Object System.Windows.Forms.ToolStripMenuItem($T.MenuRefresh)
$itemOpen    = New-Object System.Windows.Forms.ToolStripMenuItem($T.MenuOpen)
$itemExit    = New-Object System.Windows.Forms.ToolStripMenuItem($T.MenuExit)

[void]$menu.Items.Add($lblFive)
[void]$menu.Items.Add($lblSeven)
foreach ($label in $lblScoped) { [void]$menu.Items.Add($label) }
[void]$menu.Items.Add($lblSource)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$menu.Items.Add($lblLocal)
[void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$menu.Items.Add($itemOverlay)
[void]$menu.Items.Add($itemRefresh)
[void]$menu.Items.Add($itemOpen)
[void]$menu.Items.Add($itemExit)
$notify.ContextMenuStrip = $menu

# ------------------------------------------------------------ mini window ---

Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Windows.Forms;
namespace ClaudeTray {
    // Borderless, always on top, never takes keyboard focus, hidden from Alt+Tab.
    public class OverlayForm : Form {
        public OverlayForm() {
            FormBorderStyle = FormBorderStyle.None;
            ShowInTaskbar = false;
            StartPosition = FormStartPosition.Manual;
            TopMost = true;
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint | ControlStyles.OptimizedDoubleBuffer, true);
        }
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams {
            get {
                CreateParams p = base.CreateParams;
                p.ExStyle |= 0x00000080 | 0x08000000 | 0x00000008;   // TOOLWINDOW | NOACTIVATE | TOPMOST
                return p;
            }
        }
    }
}
'@

$WindowFile = Join-Path $Root 'state\window.json'
$overlay = New-Object ClaudeTray.OverlayForm
$overlay.Opacity = 0.95
$script:overlayRows     = @()
$script:overlayLayout   = $null
$script:overlayLabelKey = ''
$script:overlayMoved    = $false
$script:drag            = $null

function Show-TrayMenu {
    # NotifyIcon's own routine: it brings the menu to the foreground so it closes properly.
    $show = [System.Windows.Forms.NotifyIcon].GetMethod('ShowContextMenu', [System.Reflection.BindingFlags]'Instance,NonPublic')
    if ($show) { [void]$show.Invoke($notify, $null) }
}

function Save-WindowSettings {
    try {
        $folder = Split-Path -Parent $WindowFile
        if (-not (Test-Path -LiteralPath $folder)) { [void](New-Item -ItemType Directory -Path $folder -Force) }
        $settings = @{ visible = [bool]$itemOverlay.Checked; moved = [bool]$script:overlayMoved; x = $overlay.Left; y = $overlay.Top }
        [System.IO.File]::WriteAllText($WindowFile, ($settings | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
    } catch { Write-Log ('window settings: ' + $_.Exception.Message) }
}

# Default spot: bottom-right corner above the taskbar. A spot chosen by dragging is
# kept (it may sit on the taskbar) and only pulled back if it would be off screen.
function Set-OverlayPlacement {
    $size = $overlay.Size
    if ($script:overlayMoved) {
        $bounds = [System.Windows.Forms.Screen]::FromRectangle($overlay.Bounds).Bounds
        $x = [Math]::Min([Math]::Max($overlay.Left, $bounds.Left), $bounds.Right - $size.Width)
        $y = [Math]::Min([Math]::Max($overlay.Top, $bounds.Top), $bounds.Bottom - $size.Height)
    } else {
        $area   = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
        $margin = [int](12 * $script:overlayLayout.Scale)
        $x = $area.Right - $size.Width - $margin
        $y = $area.Bottom - $size.Height - $margin
    }
    $overlay.Location = New-Object System.Drawing.Point([int]$x, [int]$y)
}

function Update-Overlay($Rows) {
    $script:overlayRows = @($Rows)
    $labelKey = (@($script:overlayRows | ForEach-Object { $_.Label }) -join '|')
    if ($labelKey -ne $script:overlayLabelKey) {
        # The set of lines changed: measure again and resize the window.
        $graphics = $overlay.CreateGraphics()
        try {
            $previous = $script:overlayLayout
            $script:overlayLayout = Get-OverlayLayout $graphics $script:overlayRows ($graphics.DpiX / 96.0)
            if ($previous) { $previous.Font.Dispose(); $previous.FontBold.Dispose() }
        } finally {
            $graphics.Dispose()
        }
        $script:overlayLabelKey = $labelKey
        $overlay.Size = New-Object System.Drawing.Size($script:overlayLayout.Width, $script:overlayLayout.Height)
        Set-OverlayPlacement
    }
    $overlay.Invalidate()
}

$overlay.Add_Paint({
    param($sender, $e)
    try {
        if ($script:overlayLayout) { Draw-Overlay $e.Graphics $script:overlayRows $script:overlayLayout }
    } catch { Write-Log ('paint: ' + $_.Exception.Message) }
})

$overlay.Add_MouseDown({
    param($sender, $e)
    if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) {
        $script:drag = @{ Cursor = [System.Windows.Forms.Cursor]::Position; Origin = $overlay.Location; Moved = $false }
    }
})

$overlay.Add_MouseMove({
    param($sender, $e)
    if (-not $script:drag) { return }
    $cursor = [System.Windows.Forms.Cursor]::Position
    $dx = $cursor.X - $script:drag.Cursor.X
    $dy = $cursor.Y - $script:drag.Cursor.Y
    if (-not $script:drag.Moved -and ([Math]::Abs($dx) + [Math]::Abs($dy)) -lt 4) { return }   # a shaky click is not a drag
    $script:drag.Moved = $true
    $overlay.Location = New-Object System.Drawing.Point(($script:drag.Origin.X + $dx), ($script:drag.Origin.Y + $dy))
})

$overlay.Add_MouseUp({
    param($sender, $e)
    try {
        $wasDrag = [bool]($script:drag -and $script:drag.Moved)
        $script:drag = $null
        if ($wasDrag) {
            $script:overlayMoved = $true
            Set-OverlayPlacement
            Save-WindowSettings
        } else {
            Show-TrayMenu   # a plain left or right click opens the menu
        }
    } catch { Write-Log ('window click: ' + $_.Exception.Message) }
})

# Restore the saved visibility and position; shown by default.
$itemOverlay.Checked = $true
if (Test-Path -LiteralPath $WindowFile) {
    try {
        $saved = Read-JsonShared $WindowFile
        if ($null -ne (Get-Prop $saved 'visible')) { $itemOverlay.Checked = [bool](Get-Prop $saved 'visible') }
        if ((Get-Prop $saved 'moved') -and $null -ne (Get-Prop $saved 'x') -and $null -ne (Get-Prop $saved 'y')) {
            $script:overlayMoved = $true
            $overlay.Location = New-Object System.Drawing.Point([int](Get-Prop $saved 'x'), [int](Get-Prop $saved 'y'))
        }
    } catch { Write-Log ('window settings read: ' + $_.Exception.Message) }
}

$itemOverlay.Add_CheckedChanged({
    try {
        if ($itemOverlay.Checked) { $overlay.Show() } else { $overlay.Hide() }
        Save-WindowSettings
    } catch { Write-Log ('window toggle: ' + $_.Exception.Message) }
})

$script:iconKey    = ''
$script:iconHandle = [IntPtr]::Zero

function Set-TrayIcon([string]$Text, [System.Drawing.Color]$Back) {
    $key = '{0}|{1}' -f $Text, $Back.ToArgb()
    if ($key -eq $script:iconKey) { return }
    $size   = [System.Windows.Forms.SystemInformation]::SmallIconSize.Width
    $bitmap = New-UsageBitmap $size $Text $Back
    $handle = $bitmap.GetHicon()
    $bitmap.Dispose()
    $oldIcon   = $notify.Icon
    $oldHandle = $script:iconHandle
    $notify.Icon = [System.Drawing.Icon]::FromHandle($handle)
    $script:iconHandle = $handle
    $script:iconKey    = $key
    if ($oldIcon) { $oldIcon.Dispose() }
    if ($oldHandle -ne [IntPtr]::Zero) { [void][ClaudeTray.Native]::DestroyIcon($oldHandle) }
}

function Update-Display {
    $now   = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $state = Get-DisplayState (Read-Official) $script:snapshot $now (Read-ApiLimits $now)
    Set-TrayIcon $state.IconText $state.Color
    $notify.Text = $state.Tooltip
    $lblFive.Text   = $state.Five;   $lblFive.Visible   = [bool]$state.Five
    $lblSeven.Text  = $state.Seven;  $lblSeven.Visible  = [bool]$state.Seven
    for ($i = 0; $i -lt $lblScoped.Count; $i++) {
        $text = ''
        if ($i -lt $state.Scoped.Count) { $text = $state.Scoped[$i] }
        $lblScoped[$i].Text = $text; $lblScoped[$i].Visible = [bool]$text
    }
    $lblSource.Text = $state.Source; $lblSource.Visible = [bool]$state.Source
    $lblLocal.Text  = $state.Local;  $lblLocal.Visible  = [bool]$state.Local
    Update-Overlay $state.Rows
}

$context = New-Object System.Windows.Forms.ApplicationContext
$timer   = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$script:tick = 0

$timer.Add_Tick({
    try {
        $script:tick++
        if ($script:poll) {
            if ($script:poll.Process.HasExited -and $script:poll.Out.IsCompleted -and $script:poll.Err.IsCompleted) {
                Complete-Poll
                Update-Display
            } elseif (((Get-Date) - $script:poll.Started).TotalSeconds -gt 90) {
                Write-Log 'claude-monitor took over 90 s, stopping it'
                try { $script:poll.Process.Kill() } catch { }
                $script:poll = $null
                $script:nextPoll = (Get-Date).AddSeconds($IntervalSeconds)
            }
        } elseif ((Get-Date) -ge $script:nextPoll) {
            Start-Poll
        }

        if ($script:fetch) {
            if ($script:fetch.Process.HasExited) {
                Complete-Fetch
                Update-Display
            } elseif (((Get-Date) - $script:fetch.Started).TotalSeconds -gt 60) {
                try { $script:fetch.Process.Kill() } catch { }
                $script:fetch = $null
            }
        } elseif (Test-FetchDue ([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())) {
            Start-Fetch
        }

        # The official file is cheap to read, so the icon follows it closely.
        if ($script:tick % 5 -eq 0) {
            Update-Display
            if ($overlay.Visible) {
                # Stay above other always-on-top windows, without taking focus:
                # HWND_TOPMOST with NOSIZE | NOMOVE | NOACTIVATE.
                [void][ClaudeTray.Native]::SetWindowPos($overlay.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x0013)
            }
        }
    } catch {
        Write-Log ('tick: ' + $_.Exception.Message)
        $script:poll = $null
        $script:fetch = $null
        $script:nextPoll = (Get-Date).AddSeconds($IntervalSeconds)
    }
})

$itemRefresh.Add_Click({
    try {
        $script:nextPoll = Get-Date
        $script:lastFetchStart = [long]0   # fetch_usage.py itself refuses to ask more than once a minute
        Update-Display
    } catch { Write-Log ('refresh: ' + $_.Exception.Message) }
})

$itemOpen.Add_Click({
    try {
        $command = '/k "chcp 65001>nul & "{0}" --data-paths "{1}""' -f $MonitorExe, $DataPath.TrimEnd('\')
        Start-Process -FilePath $env:ComSpec -ArgumentList $command -WorkingDirectory $Root
    } catch { Write-Log ('open: ' + $_.Exception.Message) }
})

$itemExit.Add_Click({
    $timer.Stop()
    $notify.Visible = $false
    $context.ExitThread()
})

# Left click opens the same menu as right click.
$notify.Add_MouseUp({
    param($sender, $e)
    try {
        if ($e.Button -eq [System.Windows.Forms.MouseButtons]::Left) { Show-TrayMenu }
    } catch { Write-Log ('click: ' + $_.Exception.Message) }
})

try {
    Update-Display
    $notify.Visible = $true
    if ($itemOverlay.Checked) { $overlay.Show() }
    $timer.Start()
    Write-Log ('tray started; mini window visible={0} at {1},{2} size {3}x{4}' -f $overlay.Visible, $overlay.Left, $overlay.Top, $overlay.Width, $overlay.Height)
    [System.Windows.Forms.Application]::Run($context)
} catch {
    Write-Log ('fatal: ' + $_.Exception.Message)
} finally {
    $timer.Dispose()
    $overlay.Dispose()
    if ($script:overlayLayout) { $script:overlayLayout.Font.Dispose(); $script:overlayLayout.FontBold.Dispose() }
    $notify.Visible = $false
    $notify.Dispose()
    if ($script:iconHandle -ne [IntPtr]::Zero) { [void][ClaudeTray.Native]::DestroyIcon($script:iconHandle) }
    if ($script:poll)  { try { $script:poll.Process.Kill() } catch { } }
    if ($script:fetch) { try { $script:fetch.Process.Kill() } catch { } }
    $mutex.ReleaseMutex()
    $mutex.Dispose()
    Write-Log 'tray stopped'
}
