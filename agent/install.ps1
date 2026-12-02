#Requires -Version 5.1
<#
    Установка агента LANPager 1.0b2 на целевой ПК (однократно, от имени администратора).

        .\install.cmd                      # проще всего: двойной щелчок, права запросит сам
        .\install.ps1 -Secret 'МойСекрет123'
        .\install.cmd                      # проще всего: двойной щелчок, права запросит сам
        .\install.ps1 -Secret 'МойСекрет123' -RemoteAddress 192.168.1.0/24   # пускать только из своей сети

    Что делает: копирует agent.ps1 и template.html в %ProgramData%\RemoteMsg,
    создаёт правило фаервола для входящего порта, ярлык в автозагрузку текущего
    пользователя и сразу запускает агента (повторный запуск не нужен).
    Запускайте под той учётной записью, которая работает за этим ПК.
#>
param(
    [int]      $Port          = 8765,
    [string]   $Secret        = 'CHANGE-ME-9f4c2e',
    [string[]] $RemoteAddress = @(),     # ограничение правила фаервола по источнику (напр. '192.168.1.0/24')
    [switch]   $NoFirewall,
    [switch]   $NoStart,
    [switch]   $NoTest                    # не отправлять тестовое сообщение после запуска
)

$ErrorActionPreference = 'Stop'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw 'Запустите сценарий от имени администратора (нужны права на фаервол и %ProgramData%).' }

$dir = Join-Path $env:ProgramData 'RemoteMsg'

# ---------- 1. остановить работающий агент (иначе новый не запустится: мьютекс) ----------
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match '(?i)(remote-?msg|lanpager)\\.*agent\.ps1' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; Write-Host "Остановлен старый агент (PID $($_.ProcessId))" }
Start-Sleep -Milliseconds 500

# ---------- 2. файлы агента ----------
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Copy-Item -Path (Join-Path $PSScriptRoot 'agent.ps1')    -Destination $dir -Force
Copy-Item -Path (Join-Path $PSScriptRoot 'template.html') -Destination $dir -Force
Write-Host "Файлы: $dir"

# ---------- 3. правило фаервола (входящий порт) ----------
$ruleName = "RemoteMsg TCP $Port"
if ($NoFirewall) {
    Write-Host "Фаервол: пропущено (-NoFirewall)"
} elseif (Get-NetFirewallRule -DisplayName $ruleName -ErrorAction SilentlyContinue) {
    if ($RemoteAddress) { Set-NetFirewallRule -DisplayName $ruleName -RemoteAddress $RemoteAddress | Out-Null }
    Write-Host "Фаервол: правило '$ruleName' уже есть"
} else {
    $params = @{ DisplayName = $ruleName; Direction = 'Inbound'; Action = 'Allow'; Protocol = 'TCP'; LocalPort = $Port; Profile = 'Any' }
    if ($RemoteAddress) { $params.RemoteAddress = $RemoteAddress }
    New-NetFirewallRule @params | Out-Null
    Write-Host "Фаервол: добавлено правило '$ruleName'"
}

# ---------- 4. автозагрузка при входе пользователя ----------
$startup = [Environment]::GetFolderPath('Startup')
$lnkPath = Join-Path $startup 'RemoteMsg.lnk'
$psExe   = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$psArgs  = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA " +
           "-File `"$dir\agent.ps1`" -Port $Port -Secret `"$Secret`""
$shell = New-Object -ComObject WScript.Shell
$lnk = $shell.CreateShortcut($lnkPath)
$lnk.TargetPath   = $psExe
$lnk.Arguments    = $psArgs
$lnk.WindowStyle  = 7                 # скрытая консоль
$lnk.Description  = 'LANPager agent 1.0b2'
$lnk.WorkingDirectory = $dir
$lnk.Save()
Write-Host "Автозагрузка: $lnkPath"

# ---------- 5. запустить сразу и дождаться, пока агент откроет порт ----------
if ($NoStart) {
    Write-Host "Агент не запущен (-NoStart). Запуск вручную: powershell $psArgs"
} else {
    Start-Process -FilePath $psExe -ArgumentList $psArgs
    $listening = $false
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Milliseconds 500
        if (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) { $listening = $true; break }
    }
    Write-Host ""
    if ($listening) { Write-Host "Готово. Агент LANPager запущен и слушает порт $Port." -ForegroundColor Green }
    else { Write-Warning "Агент не открыл порт $Port за 15 с. Посмотрите журнал: $dir\agent.log" }
    Write-Host "Проверка с этого же ПК:"
    Write-Host "  ..\monitor\send.ps1 -Computer 127.0.0.1 -Text 'Тест' -Secret '$Secret'"
    Write-Host "Журнал агента: $dir\agent.log"
}

# ---------- 6. тестовое сообщение (проверка, что окно действительно показывается) ----------
if (-not $NoStart -and -not $NoTest -and $listening) {
    $payload = [ordered]@{
        secret    = $Secret
        title     = 'LANPager установлен'
        html      = '<h1>LANPager установлен ✅</h1><p>Это тестовое сообщение: агент работает и будет показывать сообщения по расписанию.</p><p>Закройте окно кнопкой «Я ПЕРЕКЛЮЧИЛ».</p>'
        autoclose = 0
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
        if ($resp -eq 'OK') { Write-Host "Тестовое сообщение отправлено — закройте его кнопкой «ОК, понял»." -ForegroundColor Green }
        else { Write-Warning "Агент ответил '$resp' на тестовое сообщение" }
    } catch {
        Write-Warning "Не удалось отправить тестовое сообщение: $($_.Exception.Message)"
    } finally {
        $tcp.Close()
    }
}