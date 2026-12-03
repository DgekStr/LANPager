#Requires -Version 2.0
<#
    Установка агента LANPager для Windows 7 (PowerShell 2.0, IE8+).
        .\install-win7.ps1                 # установить
        .\install-win7.ps1 -Secret "..."   # свой секрет
        .\install-win7.ps1 -Uninstall      # удалить
    Ставит agent-win7.ps1 и template.html в %ProgramData%\RemoteMsg, правило фаервола (netsh),
    ярлык в автозагрузку, запускает агента и отправляет тестовое сообщение.
#>
param(
    [int]    $Port     = 8765,
    [string] $Secret   = 'CHANGE-ME-9f4c2e',
    [switch] $FullScreen,
    [int]    $Lock     = 30,
    [switch] $Uninstall,
    [switch] $NoStart,
    [switch] $NoFirewall
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Definition
$logFile = Join-Path $env:TEMP 'LANPager-install-win7.log'
function Write-Step([string] $m) {
    Write-Host $m
    try { [IO.File]::AppendAllText($logFile, ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m + "`r`n"), [Text.Encoding]::UTF8) } catch { }
}
function Test-Admin {
    $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $pr = New-Object System.Security.Principal.WindowsPrincipal($id)
    return $pr.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Get-AgentProcess {
    Get-WmiObject Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match '(?i)remote-msg\\.*agent.*\.ps1' }
}
function Test-Port([int] $p) {
    $c = New-Object System.Net.Sockets.TcpClient
    try { $c.Connect('127.0.0.1', $p); return $true } catch { return $false } finally { $c.Close() }
}

Write-Step '=== LANPager: установка агента для Windows 7 ==='
Write-Step ("ОС: " + [Environment]::OSVersion.Version + ", PowerShell " + $PSVersionTable.PSVersion)

if (-not (Test-Admin)) {
    Write-Step 'Нужны права администратора — запрашиваю UAC...'
    $args2 = '-NoProfile -ExecutionPolicy Bypass -NoExit -File "' + $MyInvocation.MyCommand.Definition + '" -Port ' + $Port + ' -Secret "' + $Secret + '" -Lock ' + $Lock
    if ($FullScreen) { $args2 = $args2 + ' -FullScreen' }
    if ($Uninstall) { $args2 = $args2 + ' -Uninstall' }
    if ($NoStart) { $args2 = $args2 + ' -NoStart' }
    if ($NoFirewall) { $args2 = $args2 + ' -NoFirewall' }
    try {
        $p = Start-Process -FilePath 'powershell.exe' -Verb RunAs -PassThru -ArgumentList $args2
        $p.WaitForExit()
        exit $p.ExitCode
    } catch {
        Write-Step 'ОШИБКА: не удалось получить права администратора (UAC отменён?).'
        exit 1
    }
}

$dir = Join-Path $env:ProgramData 'RemoteMsg'
$ruleName = 'RemoteMsg TCP ' + $Port
$lnkPath = Join-Path ([Environment]::GetFolderPath('Startup')) 'RemoteMsg.lnk'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

# ---------- удаление ----------
if ($Uninstall) {
    Get-AgentProcess | ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force; Write-Step ('Остановлен агент (PID ' + $_.ProcessId + ')') } catch { } }
    Start-Sleep -Milliseconds 500
    if (Test-Path $lnkPath) { Remove-Item $lnkPath -Force; Write-Step 'Удалён ярлык автозагрузки' }
    $names = @()
    foreach ($line in (& netsh advfirewall firewall show rule name=all 2>$null)) {
        $m = [regex]::Match([string]$line, 'RemoteMsg TCP \d+'); if ($m.Success) { $names = $names + $m.Value }
    }
    foreach ($n in ($names | Select-Object -Unique)) {
        & netsh advfirewall firewall delete rule name="$n" | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Step ('Удалено правило фаервола: ' + $n) }
    }
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force; Write-Step ('Удалена папка ' + $dir) }
    Write-Step '=== Готово: агент удалён ==='
    exit 0
}

# ---------- установка ----------
Get-AgentProcess | ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force; Write-Step ('Остановлен старый агент (PID ' + $_.ProcessId + ')') } catch { } }
Start-Sleep -Milliseconds 500

if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
Copy-Item -Path (Join-Path $here 'agent-win7.ps1') -Destination $dir -Force
if (Test-Path (Join-Path $here 'template.html')) { Copy-Item -Path (Join-Path $here 'template.html') -Destination $dir -Force }
Write-Step ('Файлы: ' + $dir + ' (agent-win7.ps1, template.html)')

if ($NoFirewall) {
    Write-Step 'Фаервол: пропущено (-NoFirewall)'
} else {
    & netsh advfirewall firewall show rule name="$ruleName" | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-Step ('Фаервол: правило уже есть (' + $ruleName + ')')
    } else {
        & netsh advfirewall firewall add rule name="$ruleName" dir=in action=allow protocol=TCP localport=$Port profile=any | Out-Null
        if ($LASTEXITCODE -eq 0) { Write-Step ('Фаервол: добавлено правило ' + $ruleName) } else { Write-Step ('ОШИБКА: netsh не смог создать правило (код ' + $LASTEXITCODE + ')') }
    }
}

$psArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File "' + $dir + '\agent-win7.ps1" -Port ' + $Port + ' -Secret "' + $Secret + '" -LockSeconds ' + $Lock
if ($FullScreen) { $psArgs = $psArgs + ' -FullScreen' }
$shell = New-Object -ComObject WScript.Shell
$lnk = $shell.CreateShortcut($lnkPath)
$lnk.TargetPath = $psExe
$lnk.Arguments = $psArgs
$lnk.WindowStyle = 7
$lnk.Description = 'LANPager agent (Windows 7)'
$lnk.WorkingDirectory = $dir
$lnk.Save()
Write-Step ('Автозагрузка: ' + $lnkPath)

if ($NoStart) {
    Write-Step ('Агент не запущен (-NoStart). Запуск: powershell ' + $psArgs)
} else {
    Start-Process -FilePath $psExe -ArgumentList $psArgs
    $listening = $false
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Milliseconds 500
        if (Test-Port $Port) { $listening = $true; break }
    }
    if ($listening) {
        Write-Step ('Агент запущен и слушает порт ' + $Port)
        $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
        $payload = $ser.Serialize(@{
            secret    = $Secret
            title     = 'LANPager установлен (Windows 7)'
            html      = '<h1>LANPager установлен</h1><p>Агент для Windows 7 работает. Закройте окно кнопкой ниже.</p>'
            lock      = 0
            autoclose = 0
        })
        $tcp = New-Object System.Net.Sockets.TcpClient
        try {
            $tcp.Connect('127.0.0.1', $Port)
            $st = $tcp.GetStream()
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload + "`n")
            $st.Write($bytes, 0, $bytes.Length); $st.Flush()
            $buf = New-Object byte[] 64
            $n = $st.Read($buf, 0, $buf.Length)
            Write-Step ('Тестовое сообщение отправлено (ответ: ' + [System.Text.Encoding]::ASCII.GetString($buf, 0, $n).Trim() + ')')
        } catch {
            Write-Step ('Не удалось отправить тестовое сообщение: ' + $_.Exception.Message)
        } finally { $tcp.Close() }
    } else {
        Write-Step ('ОШИБКА: агент не открыл порт ' + $Port + ' за 15 с — смотрите ' + $dir + '\agent-win7.log')
    }
}
Write-Step '=== Готово ==='
exit 0
