#Requires -Version 5.1
<#
    Установка агента LANPager 1.0b6 на целевой ПК (однократно, от имени администратора).

        install.cmd                                  # проще всего: двойной щелчок (UAC запросит сам)
        .\install.ps1 -Secret 'МойСекрет123'
        .\install.ps1 -Secret 'МойСекрет123' -RemoteAddress 192.168.1.0/24

    Что делает: копирует agent.ps1 и template.html в %ProgramData%\RemoteMsg, создаёт правило
    фаервола для входящего порта, ярлык в автозагрузку текущего пользователя, запускает агента
    и отправляет тестовое сообщение. Журнал: %TEMP%\LANPager-install.log
#>
param(
    [int]      $Port          = 8765,
    [string]   $Secret        = 'CHANGE-ME-9f4c2e',
    [string[]] $RemoteAddress = @(),
    [switch]   $NoFirewall,
    [switch]   $NoStart,
    [switch]   $NoTest,
    [string]   $Screen        = 'all',
    [switch]   $AllUsers,
    [string]   $StartupDir = ''
)

$ErrorActionPreference = 'Stop'
$script:logFile = Join-Path $env:TEMP 'LANPager-install.log'
function Write-Step([string] $msg) {
    Write-Host $msg
    try { [IO.File]::AppendAllText($script:logFile, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg`r`n", [Text.Encoding]::UTF8) } catch { }
}
# Процессы агента: CIM, а на старых системах — WMI
function Get-AgentProcess {
    if (Get-Command Get-CimInstance -ErrorAction SilentlyContinue) {
        Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match '(?i)(remote-?msg|lanpager).*[\\\\/]agent(-win7)?\.ps1' }
    } else {
        Get-WmiObject Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match '(?i)(remote-?msg|lanpager).*[\\\\/]agent(-win7)?\.ps1' }
    }
}

# Правило фаервола: проверка через netsh (работает и на Windows 7)
function Test-FirewallRule([string] $name) {
    & netsh advfirewall firewall show rule name="$name" | Out-Null
    return ($LASTEXITCODE -eq 0)
}

# Порт слушается? (без Get-NetTCPConnection — его нет на Windows 7)
function Test-PortListening([int] $p) {
    $c = New-Object System.Net.Sockets.TcpClient
    try { $c.Connect('127.0.0.1', $p); return $true } catch { return $false } finally { $c.Close() }
}

# При обновлении у клиента: если -Port/-Secret/-Screen не заданы явно, берём их из уже установленного ярлыка,
# чтобы повторный запуск установщика не сбросил секрет на значение по умолчанию.
if (-not $PSBoundParameters.ContainsKey('Secret') -or -not $PSBoundParameters.ContainsKey('Port')) {
$existingLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'RemoteMsg.lnk'
    if (-not (Test-Path -LiteralPath $existingLnk)) { $existingLnk = Join-Path ([Environment]::GetFolderPath('CommonStartup')) 'RemoteMsg.lnk' }
    if (Test-Path -LiteralPath $existingLnk) {
        try {
            $shX = New-Object -ComObject WScript.Shell
            $argsX = [string]$shX.CreateShortcut($existingLnk).Arguments
            if (-not $PSBoundParameters.ContainsKey('Secret')) {
                $m = [regex]::Match($argsX, '-Secret\s+"([^"]*)"')
                if (-not $m.Success) { $m = [regex]::Match($argsX, '-Secret\s+(\S+)') }
                if ($m.Success -and $m.Groups[1].Value) { $Secret = $m.Groups[1].Value; Write-Step 'Секрет взят из установленного агента (обновление)' }
            }
            if (-not $PSBoundParameters.ContainsKey('Port')) {
                $m = [regex]::Match($argsX, '-Port\s+(\d+)')
                if ($m.Success) { $Port = [int]$m.Groups[1].Value }
            }
            if (-not $PSBoundParameters.ContainsKey('Screen')) {
                $m = [regex]::Match($argsX, '-Screen\s+"?([A-Za-z0-9]+)"?')
                if ($m.Success) { $Screen = $m.Groups[1].Value }
            }
        } catch { }
    }
}

Write-Step "=== LANPager: установка агента (порт $Port) ==="

# ---------- права администратора (при необходимости — запрос UAC) ----------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Step "Нужны права администратора — запрашиваю UAC..."
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', "`"$PSCommandPath`"",
                 '-Port', "$Port", '-Secret', "`"$Secret`"", '-Screen', "`"$Screen`"")
    if ($RemoteAddress.Count -gt 0) { $argList += @('-RemoteAddress', "`"$($RemoteAddress -join ',')`"") }
    if ($NoFirewall) { $argList += '-NoFirewall' }
    if ($NoStart) { $argList += '-NoStart' }
    if ($NoTest) { $argList += '-NoTest' }
    if ($AllUsers) { $argList += '-AllUsers' }
    if ($StartupDir) { $argList += @('-StartupDir', ('"' + $StartupDir + '"')) }
    try {
        $proc = Start-Process -FilePath 'powershell.exe' -Verb RunAs -PassThru -ArgumentList $argList
        $proc.WaitForExit()
        exit $proc.ExitCode
    } catch {
        Write-Step "ОШИБКА: не удалось получить права администратора (UAC отменён?). Агент НЕ установлен."
        Write-Host "Запустите install.cmd от имени администратора (правой кнопкой → «Запуск от имени администратора»)." -ForegroundColor Yellow
        exit 1
    }
}

$dir = Join-Path $env:ProgramData 'RemoteMsg'

# ---------- 1. остановить работающий агент ----------
$stopped = 0
Get-AgentProcess |
    ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop; $stopped++; Write-Step "Остановлен старый агент (PID $($_.ProcessId))" } catch { Write-Step "Не удалось остановить PID $($_.ProcessId): $($_.Exception.Message)" } }
if ($stopped -eq 0) { Write-Step "Работающий агент не найден" }
Start-Sleep -Milliseconds 500

# ---------- 2. файлы агента ----------
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Copy-Item -Path (Join-Path $PSScriptRoot 'agent.ps1')     -Destination $dir -Force
Copy-Item -Path (Join-Path $PSScriptRoot 'template.html') -Destination $dir -Force
Write-Step "Файлы: $dir (agent.ps1, template.html)"

# ---------- 3. правило фаервола (netsh — работает и на Windows 7) ----------
$ruleName = "RemoteMsg TCP $Port"
if ($NoFirewall) {
    Write-Step "Фаервол: пропущено (-NoFirewall)"
} else {
    $exists = Test-FirewallRule $ruleName
    if ($exists -and $RemoteAddress) {
        & netsh advfirewall firewall delete rule name="$ruleName" | Out-Null
        $exists = $false
    }
    if ($exists) {
        Write-Step "Фаервол: правило '$ruleName' уже есть"
    } else {
        $fwArgs = @("advfirewall", "firewall", "add", "rule", "name=$ruleName", "dir=in", "action=allow", "protocol=TCP", "localport=$Port", "profile=any")
        if ($RemoteAddress) { $fwArgs += "remoteip=$($RemoteAddress -join ',')" }
        & netsh @fwArgs | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Step "Фаервол: добавлено правило '$ruleName'" } else { Write-Step "ОШИБКА: netsh не смог создать правило (код $LASTEXITCODE)" }
    }
}

# ---------- 4. автозагрузка ----------
if ($StartupDir) { $startup = $StartupDir } elseif ($AllUsers) { $startup = [Environment]::GetFolderPath('CommonStartup') } else { $startup = [Environment]::GetFolderPath('Startup') }
$lnkPath = Join-Path $startup 'RemoteMsg.lnk'
$psExe   = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$psArgs  = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$dir\agent.ps1`" -Port $Port -Secret `"$Secret`" -Screen `"$Screen`""
$shell = New-Object -ComObject WScript.Shell
$lnk = $shell.CreateShortcut($lnkPath)
$lnk.TargetPath = $psExe
$lnk.Arguments  = $psArgs
$lnk.WindowStyle = 7
$lnk.Description = 'LANPager agent 1.0b6'
$lnk.WorkingDirectory = $dir
$lnk.Save()
Write-Step "Автозагрузка: $lnkPath"

# ---------- 5. запуск и ожидание порта ----------
$listening = $false
if ($NoStart) {
    Write-Step "Агент не запущен (-NoStart). Запуск вручную: powershell $psArgs"
} else {
    Start-Process -FilePath $psExe -ArgumentList $psArgs
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Milliseconds 500
        if (Test-PortListening $Port) { $listening = $true; break }
    }
    if ($listening) { Write-Step "Агент запущен и слушает порт $Port" }
    else { Write-Step "ОШИБКА: агент не открыл порт $Port за 15 с. Смотрите журнал $dir\agent.log" }
}

# ---------- 6. тестовое сообщение ----------
if (-not $NoStart -and -not $NoTest -and $listening) {
    $payload = [ordered]@{
        secret    = $Secret
        title     = 'LANPager установлен'
        html      = '<h1>LANPager установлен ✅</h1><p>Это тестовое сообщение: агент работает и будет показывать сообщения по расписанию.</p><p>Закройте окно кнопкой «Я ПЕРЕКЛЮЧИЛ».</p>'
        autoclose = 0
        wait_text  = 'ВРЕМЯ НА ПЕРЕКЛЮЧЕНИЕ ({seconds})'
        close_text = 'Я ПЕРЕКЛЮЧИЛ'
    } | ConvertTo-Json -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload + "`n")
    $tcp = [System.Net.Sockets.TcpClient]::new()
    try {
        $tcp.Connect('127.0.0.1', $Port)
        $stream = $tcp.GetStream()
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
        $buf = [byte[]]::new(64)
        $n = $stream.Read($buf, 0, $buf.Length)
        $resp = [System.Text.Encoding]::UTF8.GetString($buf, 0, [Math]::Max(0, $n)).Trim()
        if ($resp -eq 'OK') { Write-Step "Тестовое сообщение отправлено — закройте его кнопкой «Я ПЕРЕКЛЮЧИЛ»" }
        else { Write-Step "Агент ответил '$resp' на тестовое сообщение" }
    } catch {
        Write-Step "Не удалось отправить тестовое сообщение: $($_.Exception.Message)"
    } finally {
        $tcp.Close()
    }
}

Write-Step "=== Готово: агент LANPager установлен (порт $Port) ==="
Write-Host ""
Write-Host "Готово. Агент LANPager установлен." -ForegroundColor Green
Write-Host "Журнал установки: $script:logFile"
Write-Host "Журнал агента:    $dir\agent.log"
exit 0
