#Requires -Version 5.1
<#
    Полное удаление агента LANPager с этого ПК (от имени администратора).

        .\uninstall.cmd               # проще всего: двойной щелчок, права запросит сам
        .\uninstall.ps1 -Force        # без запроса подтверждения
        .\uninstall.ps1 -KeepFiles    # оставить C:\ProgramData\RemoteMsg
#>
param([switch] $KeepFiles, [switch] $Force)

$ErrorActionPreference = 'Stop'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw 'Запустите сценарий от имени администратора.' }

$dir = Join-Path $env:ProgramData 'RemoteMsg'
if (-not $Force) {
    Write-Host "Агент LANPager будет удалён с этого ПК:" -ForegroundColor Yellow
    Write-Host "  - остановится процесс агента;"
    Write-Host "  - удалится ярлык автозагрузки и правило фаервола;"
    if (-not $KeepFiles) { Write-Host "  - удалится папка $dir (журнал агента тоже)." }
    $answer = Read-Host "Продолжить? (y/n)"
    if ($answer -notmatch '^(y|Y|д|Д)') { Write-Host "Отменено."; exit 0 }
}

Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match '(?i)(remote-?msg|lanpager)\\.*agent\.ps1' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; Write-Host "Остановлен агент (PID $($_.ProcessId))" }

$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'RemoteMsg.lnk'
if (Test-Path $lnk) { Remove-Item $lnk -Force; Write-Host "Удалён ярлык автозагрузки" }

Get-NetFirewallRule -DisplayName 'RemoteMsg TCP *' -ErrorAction SilentlyContinue | ForEach-Object { Remove-NetFirewallRule -Name $_.Name; Write-Host "Удалено правило фаервола '$($_.DisplayName)'" }

if (-not $KeepFiles -and (Test-Path $dir)) { Remove-Item $dir -Recurse -Force; Write-Host "Удалена папка $dir" }
Write-Host "Агент LANPager удалён. Готово." -ForegroundColor Green
