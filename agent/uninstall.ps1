#Requires -Version 5.1
<#
    Полное удаление агента LANPager с этого ПК (требуются права администратора).

        uninstall.cmd            # проще всего: двойной щелчок
        .\uninstall.ps1 -Force   # без подтверждения (для скриптов)
        .\uninstall.ps1 -KeepFiles
#>
param([switch] $KeepFiles, [switch] $Force)

$ErrorActionPreference = 'Stop'
$script:logFile = Join-Path $env:TEMP 'LANPager-uninstall.log'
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

Write-Step "=== LANPager: удаление агента ==="

# ---------- права администратора (при необходимости — запрос UAC) ----------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Step "Нужны права администратора — запрашиваю UAC..."
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-File', "`"$PSCommandPath`"")
    if ($KeepFiles) { $argList += '-KeepFiles' }
    if ($Force) { $argList += '-Force' }
    try {
        $proc = Start-Process -FilePath 'powershell.exe' -Verb RunAs -PassThru -ArgumentList $argList
        $proc.WaitForExit()
        exit $proc.ExitCode
    } catch {
        Write-Step "ОШИБКА: не удалось получить права администратора (UAC отменён?). Агент НЕ удалён."
        Write-Host "Запустите uninstall.cmd от имени администратора (правой кнопкой → «Запуск от имени администратора»)." -ForegroundColor Yellow
        exit 1
    }
}

$dir = Join-Path $env:ProgramData 'RemoteMsg'

# ---------- подтверждение ----------
if (-not $Force) {
    Add-Type -AssemblyName System.Windows.Forms
    $text = "Удалить агент LANPager с этого ПК?`n`nБудет сделано:`n  - остановлен процесс агента;`n  - удалён ярлык автозагрузки;`n  - удалено правило фаервола;" +
            $(if ($KeepFiles) { "`n  - файлы в $dir останутся." } else { "`n  - удалена папка $dir (журнал агента тоже)." })
    $r = [System.Windows.Forms.MessageBox]::Show(
            $text,
            'LANPager — удаление',
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question,
            [System.Windows.Forms.MessageBoxDefaultButton]::Button2)   # по умолчанию — «Нет»
    if ($r -ne 'Yes') {
        Write-Step "ОТМЕНЕНО пользователем — агент НЕ удалён, изменения не внесены."
        Write-Host "Агент не удалён." -ForegroundColor Yellow
        exit 3
    }
}

# ---------- остановка агента ----------
$stopped = 0
Get-AgentProcess |
    ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop; $stopped++; Write-Step "Остановлен агент (PID $($_.ProcessId))" } catch { Write-Step "Не удалось остановить PID $($_.ProcessId): $($_.Exception.Message)" } }
if ($stopped -eq 0) { Write-Step "Работающий агент не найден" }
Start-Sleep -Milliseconds 500

# ---------- ярлык автозагрузки ----------
$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'RemoteMsg.lnk'
if (Test-Path $lnk) { Remove-Item $lnk -Force; Write-Step "Удалён ярлык автозагрузки: $lnk" } else { Write-Step "Ярлык автозагрузки не найден" }

# ---------- правило фаервола (netsh — работает и на Windows 7) ----------
$removed = 0
if (Get-Command Get-NetFirewallRule -ErrorAction SilentlyContinue) {
    $rules = @(Get-NetFirewallRule -DisplayName 'RemoteMsg TCP *' -ErrorAction SilentlyContinue)
    foreach ($rule in $rules) { Remove-NetFirewallRule -Name $rule.Name; $removed++; Write-Step "Удалено правило фаервола: $($rule.DisplayName)" }
} else {
    $names = @()
    foreach ($line in (& netsh advfirewall firewall show rule name=all 2>$null)) {
        $m = [regex]::Match([string]$line, 'RemoteMsg TCP \d+'); if ($m.Success) { $names += $m.Value }
    }
    foreach ($n in ($names | Select-Object -Unique)) {
        & netsh advfirewall firewall delete rule name="$n" | Out-Null
        if ($LASTEXITCODE -eq 0) { $removed++; Write-Step "Удалено правило фаервола: $n" }
    }
}
if ($removed -eq 0) { Write-Step "Правил фаервола не найдено" }

# ---------- файлы ----------
if ($KeepFiles) {
    Write-Step "Файлы оставлены (-KeepFiles): $dir"
} elseif (Test-Path $dir) {
    try { Remove-Item $dir -Recurse -Force; Write-Step "Удалена папка: $dir" }
    catch { Write-Step "ОШИБКА при удалении ${dir}: $($_.Exception.Message)" }
} else { Write-Step "Папка $dir уже отсутствует" }

Write-Step "=== Готово: агент LANPager удалён ==="
Write-Host ""
Write-Host "Готово. Агент LANPager удалён." -ForegroundColor Green
Write-Host "Журнал удаления: $script:logFile"
exit 0
