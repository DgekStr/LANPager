#Requires -Version 5.1
<#
    Отправка сообщения на ПК с агентом RemoteMsg (из командной строки).

        .\send.ps1 -Computer 192.168.0.3 -Text "Сервер будет перезагружен в 18:00"
        .\send.ps1 -Computer 192.168.0.3,192.168.0.4 -Text "Техработы"
        .\send.ps1 -Computer 192.168.0.3 -Title "Внимание" -Autoclose 60 -Html "<h1>Плановые работы</h1><p>С 23:00 до 01:00 🔧</p>"
        .\send.ps1 -Computer 192.168.0.3 -HtmlFile .\message.html
        Get-Content ips.txt | .\send.ps1 -Text "Плановое обслуживание в 23:00"

    -Port и -Secret, если не указаны, берутся из settings.json программы Monitor (лежит рядом).
#>
param(
    [Parameter(Mandatory, Position = 0, ValueFromPipeline = $true)]
    [string[]]$Computer,

    [Parameter(Position = 1)]
    [string]$Text = '',

    [string]$Html = '',            # HTML-текст сообщения
    [string]$HtmlFile = '',        # или путь к .html-файлу
    [string]$Title = '',           # заголовок окна
    [int]$Autoclose = 0,           # закрыть окно автоматически через N секунд (0 — только кнопкой)
    [switch]$FullScreen,           # окно на весь экран
    [int]$Lock = 0,                # блокировать кнопку «Закрыть» N секунд
    [int]$Port = 0,
    [string]$Secret = '',
    [int]$TimeoutMs = 3000
)

begin {
    # настройки по умолчанию — из settings.json программы Monitor (тот же секрет и порт)
    $settingsPath = Join-Path $PSScriptRoot 'settings.json'
    if (Test-Path -LiteralPath $settingsPath) {
        try {
            $s = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($Port -eq 0) { $Port = [int]$s.port }
            if (-not $Secret) { $Secret = [string]$s.secret }
        } catch { }
    }
    if ($Port -eq 0) { $Port = 8765 }
    if (-not $Secret) { $Secret = 'CHANGE-ME-9f4c2e' }
    if ($HtmlFile) { $Html = Get-Content -LiteralPath $HtmlFile -Raw -Encoding UTF8 }
    $payload = if ($Html) {
        # text — простой текст без тегов: нужен старым версиям агента, которые умеют только text
        $plain = [System.Net.WebUtility]::HtmlDecode(($Html -replace '<(br|/p|/div|/h\d|/li)\b[^>]*>', "`n" -replace '<[^>]+>', '')) -replace '(\s*\n\s*)+', "`n"
        $plain = $plain.Trim()
        [ordered]@{ secret = $Secret; title = $Title; html = $Html; text = $plain; autoclose = $Autoclose; fullscreen = [bool]$FullScreen; lock = $Lock } | ConvertTo-Json -Compress
    } else {
        [ordered]@{ secret = $Secret; title = $Title; text = $Text; autoclose = $Autoclose; fullscreen = [bool]$FullScreen; lock = $Lock } | ConvertTo-Json -Compress
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($payload + "`n")
}

process {
    foreach ($c in $Computer) {
        $tcp = $null
        try {
            $tcp = [System.Net.Sockets.TcpClient]::new()
            $task = $tcp.BeginConnect($c, $Port, $null, $null)
            if (-not $task.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) { throw "таймаут подключения ($TimeoutMs мс)" }
            $tcp.EndConnect($task)
            $tcp.ReceiveTimeout = $TimeoutMs

            $stream = $tcp.GetStream()
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush()

            # ответ агента: OK — принято в очередь, ERR — неверный секрет / битый JSON
            $buf = [byte[]]::new(256)
            $sb = [System.Text.StringBuilder]::new()
            do {
                $n = $stream.Read($buf, 0, $buf.Length)
                if ($n -gt 0) { [void]$sb.Append([System.Text.Encoding]::UTF8.GetString($buf, 0, $n)) }
            } while ($n -gt 0 -and -not $sb.ToString().Contains("`n"))
            $resp = $sb.ToString().Trim()

            if ($resp -eq 'OK') { Write-Host "OK    $c" }
            elseif ($resp -eq 'ERR') { Write-Warning "ОТКАЗ $c : агент ответил ERR (неверный секрет?)" }
            elseif (-not $resp) { Write-Host "OK?   $c (агент не подтвердил приём — старая версия агента)" }
            else { Write-Warning "ОШИБКА $c : $resp" }
        } catch {
            Write-Warning "Ошибка $c : $($_.Exception.Message)"
        } finally {
            if ($tcp) { $tcp.Close() }
        }
    }
}
