#Requires -Version 5.1
<#
    Тест сообщения RemoteMsg на ПК 192.168.0.3 (двойной клик по .bat или напрямую).

        .\test-to-192.168.0.3.ps1                       # простой текст
        .\test-to-192.168.0.3.ps1 "Свой текст"
        .\test-to-192.168.0.3.ps1 -Html "<h1>Проверка</h1><p>Список: <b>важно</b> ✅</p>" -Title "Тест" -Autoclose 30
        .\test-to-192.168.0.3.ps1 -Computer 127.0.0.1 -Port 8791
#>
param(
    [Parameter(Position = 0)][string]$Text = '',
    [string]$Html = '',
    [string]$HtmlFile = '',
    [string]$Title = '',
    [int]$Autoclose = 0,
    [switch]$FullScreen,
    [int]$Lock = 0,
    [string]$Computer = '192.168.0.3',
    [int]$Port = 0,
    [string]$Secret = ''
)

if (-not $Text -and -not $Html -and -not $HtmlFile) {
    $stamp = Get-Date -Format 'dd.MM.yyyy HH:mm:ss'
    $Text  = "ТЕСТ: тестовое сообщение от RemoteMsg ($stamp)"
}

& (Join-Path $PSScriptRoot 'send.ps1') -Computer $Computer -Text $Text -Html $Html -HtmlFile $HtmlFile -Title $Title -Autoclose $Autoclose -FullScreen:$FullScreen -Lock $Lock -Port $Port -Secret $Secret
