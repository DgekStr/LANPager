#Requires -Version 5.1
<#
    Полное удаление агента RemoteMsg с этого ПК (от имени администратора).
        .\uninstall.ps1
#>
param([switch] $KeepFiles)

$ErrorActionPreference = 'Stop'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw 'Запустите сценарий от имени администратора.' }

Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match '(?i)remote-?msg\\.*agent\.ps1' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; Write-Host "Остановлен агент (PID $($_.ProcessId))" }

$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'RemoteMsg.lnk'
if (Test-Path $lnk) { Remove-Item $lnk -Force; Write-Host "Удалён ярлык автозагрузки" }

Get-NetFirewallRule -DisplayName 'RemoteMsg TCP *' -ErrorAction SilentlyContinue | ForEach-Object { Remove-NetFirewallRule -Name $_.Name; Write-Host "Удалено правило фаервола '$($_.DisplayName)'" }

$dir = Join-Path $env:ProgramData 'RemoteMsg'
if (-not $KeepFiles -and (Test-Path $dir)) { Remove-Item $dir -Recurse -Force; Write-Host "Удалена папка $dir" }
Write-Host "Готово." -ForegroundColor Green
