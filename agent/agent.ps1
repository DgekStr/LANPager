#Requires -Version 5.1
<#
    RemoteMsg — агент "окна-сообщения" (Windows 10/11, Windows PowerShell 5.1, без зависимостей)

    Работает в сессии пользователя (автозагрузка), слушает TCP-порт и показывает большое
    модальное окно поверх всех окон. Текст сообщения — HTML (эмодзи, картинки data:URI, списки,
    цвета и т.д.), рендерится встроенным в Windows движком IE11 (WebBrowser).

    Формат входящего сообщения (одна строка UTF-8, JSON, завершается \n):
        {"secret":"...","html":"<b>Текст</b>","title":"Заголовок окна","autoclose":0}
        {"secret":"...","text":"Текст","wait_text":"ОЖИДАНИЕ ({seconds})","close_text":"ПРОДОЛЖИТЬ"}
        {"secret":"...","text":"Простой текст (многострочный)"}      # для обратной совместимости
    Ответ агента: "OK" (сообщение принято в очередь) или "ERR" (неверный секрет / битый JSON).

    Запуск:
        .\agent.ps1 -Port 8765 -Secret 'МойСекрет123'
#>
param(
    [int]    $Port         = 8765,                # порт прослушивания
    [string] $Secret       = 'CHANGE-ME-9f4c2e',  # общий секрет (должен совпадать у отправителя)
    [string] $TemplatePath = '',                  # шаблон окна (по умолчанию template.html рядом со скриптом)
    [int]    $Width        = 1100,                # размер окна (логические пиксели 96 dpi)
    [int]    $Height        = 620,
    [int]    $FontSize     = 26,                  # базовый размер шрифта сообщения, pt
    [string] $BgColor       = '#142850',          # фон окна
    [switch] $FullScreen,                         # окно на весь экран (по умолчанию; сообщение может переопределить)
    [string] $Screen       = 'primary',           # монитор для полного экрана: primary | cursor | номер (0,1,2…)
    [int]    $LockSeconds  = 0                    # блокировать закрытие N секунд, 0 — можно закрыть сразу
)

$ErrorActionPreference = 'Stop'
if (-not $TemplatePath) { $TemplatePath = Join-Path $PSScriptRoot 'template.html' }

# ---------- журнал (для диагностики: пишет рядом со скриптом, если папка доступна на запись, иначе в %TEMP%) ----------
$script:appName = 'LANPager'; $script:appVersion = '1.0b3'; $script:logPath = Join-Path $PSScriptRoot 'agent.log'
try { [IO.File]::AppendAllText($script:logPath, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $script:appName $script:appVersion — агент запущен (pid $PID, порт $Port, шаблон $TemplatePath)`r`n", [Text.Encoding]::UTF8) }
catch { $script:logPath = Join-Path $env:TEMP 'RemoteMsg-agent.log'; try { [IO.File]::AppendAllText($script:logPath, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $script:appName $script:appVersion — агент запущен (pid $PID, порт $Port, шаблон $TemplatePath)`r`n", [Text.Encoding]::UTF8) } catch { } }
function Write-Log([string] $msg) { try { [IO.File]::AppendAllText($script:logPath, "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg`r`n", [Text.Encoding]::UTF8) } catch { } }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------- один экземпляр ----------
$mutex = New-Object System.Threading.Mutex($false, "Local\RemoteMsgAgent-$Port")   # один агент на порт
if (-not $mutex.WaitOne(0)) { Write-Log "уже запущен другой экземпляр агента (мьютекс занят) — этот экземпляр завершается"; exit }

# ---------- DPI: окно и шрифты масштабируются так же, как сам HTML ----------
try {
    Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class RmDpi { [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v); [DllImport("user32.dll")] public static extern bool SetProcessDPIAware(); }'
    try { [void][RmDpi]::SetProcessDpiAwareness(1) } catch { [void][RmDpi]::SetProcessDPIAware() }
} catch { }
$scale = 1.0
try { $g = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero); $scale = [Math]::Round($g.DpiX / 96.0, 2); $g.Dispose() } catch { }

# ---------- шаблон окна ----------
$defaultTemplate = (@(
    '<!DOCTYPE html><html><head><meta http-equiv="X-UA-Compatible" content="IE=edge"><meta http-equiv="Content-Type" content="text/html; charset=utf-8">',
    '<style>html,body{margin:0;padding:0}body{background:__BG__;color:__FG__;font-family:"Segoe UI","Segoe UI Emoji","Trebuchet MS",Arial,sans-serif;font-size:__FONT_SIZE__;line-height:1.35;overflow:hidden}',
    '#msg{padding:__PADDING__;text-align:__ALIGN__}p{margin:0 0 .6em 0}h1,h2,h3{margin:0 0 .5em 0;line-height:1.2}h1{font-size:2em}h2{font-size:1.5em}h3{font-size:1.2em}',
    'ul,ol{text-align:left;display:inline-block;margin:.2em 0 .6em 0;padding-left:1.3em;vertical-align:top}img{max-width:100%;height:auto;vertical-align:middle;border:0}',
    'font[size="1"]{font-size:.7em}font[size="2"]{font-size:.85em}font[size="4"]{font-size:1.15em}font[size="5"]{font-size:1.4em}font[size="6"]{font-size:1.8em}font[size="7"]{font-size:2.4em}</style>',
    '</head><body><div id="msg">__BODY__</div></body></html>'
) -join "`n")
$template = $null
if (Test-Path -LiteralPath $TemplatePath) { try { $template = [IO.File]::ReadAllText($TemplatePath, [Text.Encoding]::UTF8) } catch { $template = $null } }
if (-not ($template -and $template.Contains('__BODY__'))) { $template = $defaultTemplate }
$script:tpl = $template.Replace('__BG__', $BgColor).Replace('__FG__', '#ffffff').Replace('__FONT_SIZE__', "$($FontSize)pt").Replace('__ALIGN__', 'center').Replace('__PADDING__', '36px 48px')

# ---------- окно ----------
$form = New-Object System.Windows.Forms.Form
$form.AutoScaleMode    = 'None'
$form.Text             = 'Сообщение'
$form.TopMost          = $true
$form.StartPosition    = 'CenterScreen'
$form.FormBorderStyle  = 'FixedToolWindow'     # без свёртки/развёртка, есть крестик
$form.MaximizeBox      = $false
$form.MinimizeBox      = $false
$form.ClientSize       = [System.Drawing.Size]::new($Width, $Height)
$form.BackColor        = [System.Drawing.ColorTranslator]::FromHtml($BgColor)

# Тёмная панель поверх браузера закрывает его на время загрузки документа (иначе белая вспышка).
# ВАЖНО: сам браузер нельзя делать невидимым — IE не загружает документы в скрытый элемент управления
# (первое сообщение после запуска ещё показалось бы, последующие — нет).
$cover = New-Object System.Windows.Forms.Panel
$cover.Dock     = 'Fill'
$cover.BackColor = $form.BackColor
$form.Controls.Add($cover)                  # добавлен первым (index 0) => всегда поверх браузера

$wb = New-Object System.Windows.Forms.WebBrowser
$wb.Dock                      = 'Fill'
$wb.ScrollBarsEnabled          = $false          # прокрутка не нужна: содержимое вписывается в окно
$wb.ScriptErrorsSuppressed     = $true
# AllowNavigation нельзя ставить в $false: тогда загружается только ПЕРВЫЙ документ, а каждое следующее
# сообщение (новый DocumentText) молча отменяется. Переход по ссылкам блокируем выборочно в Navigating.
$wb.AllowNavigation           = $true
$wb.AllowWebBrowserDrop       = $false
$wb.IsWebBrowserContextMenuEnabled = $false
$wb.WebBrowserShortcutsEnabled = $false
$form.Controls.Add($wb)
$wb.Add_Navigating({ param($sender, $e) if ($e.Url -and $e.Url.AbsoluteUri -ne 'about:blank') { $e.Cancel = $true } })   # ссылки в окне не открываются

$bottom = New-Object System.Windows.Forms.Panel
$bottom.Dock   = 'Bottom'
$bottom.Height = 110
$bottom.BackColor = $form.BackColor
$form.Controls.Add($bottom)                  # добавлен после Fill-контрола → занимает низ экрана

$btn = New-Object System.Windows.Forms.Button
$btn.Text   = 'Я ПЕРЕКЛЮЧИЛ'
$btn.Font   = New-Object System.Drawing.Font('Segoe UI', 18, [System.Drawing.FontStyle]::Bold)
$btn.Size   = [System.Drawing.Size]::new(260, 70)
$btn.Anchor = 'None'
$btn.FlatStyle = 'Flat'
$btn.FlatAppearance.BorderSize = 2
$btn.UseVisualStyleBackColor = $false
$bottom.Controls.Add($btn)
$btn.Left = [int](($bottom.Width  - $btn.Width)  / 2)
$btn.Top  = [int](($bottom.Height - $btn.Height) / 2)
$form.AcceptButton = $btn                    # Enter = закрыть

# Тексты кнопки можно переопределять в каждом сообщении:
# wait_text — пока идёт блокировка; {seconds} заменяется на оставшиеся секунды.
# close_text — после окончания блокировки / когда окно можно закрыть.
$script:defaultWaitText  = 'ВРЕМЯ НА ПЕРЕКЛЮЧЕНИЕ ({seconds})'
$script:defaultCloseText = 'Я ПЕРЕКЛЮЧИЛ'
$script:waitText  = $script:defaultWaitText
$script:closeText = $script:defaultCloseText
function Format-WaitText([int] $seconds) {
    $text = if ([string]::IsNullOrWhiteSpace([string]$script:waitText)) { $script:defaultWaitText } else { [string]$script:waitText }
    return $text.Replace('{seconds}', [string]$seconds).Replace('{n}', [string]$seconds)
}

# Размеры окна, панели и кнопки выставляет Set-WindowMode (полный экран или обычное окно) с учётом $scale.
function Set-WindowMode([bool] $fs) {
    $form.WindowState = 'Normal'
    if ($fs) {
        $form.FormBorderStyle = 'None'
        $form.StartPosition  = 'Manual'      # иначе CenterScreen перебивает координаты и окно уезжает на основной монитор
        $screens = [System.Windows.Forms.Screen]::AllScreens
        $idx = 0
        if (-not $Screen) { $Screen = 'primary' }
        if ($Screen -eq 'cursor') {
            $pt = [System.Windows.Forms.Cursor]::Position
            for ($si = 0; $si -lt $screens.Count; $si++) { if ($screens[$si].Bounds.Contains($pt)) { $idx = $si; break } }
        } elseif ($Screen -match '^\d+$') {
            $idx = [int]$Screen
            if ($idx -ge $screens.Count) { $idx = 0 }
        } else {
            for ($si = 0; $si -lt $screens.Count; $si++) { if ($screens[$si].Primary) { $idx = $si; break } }
        }
        $form.Bounds = $screens[$idx].Bounds
        $bottom.Height        = [int](150 * $scale)
        $btn.Font             = New-Object System.Drawing.Font('Segoe UI', [single](24 * $scale), [System.Drawing.FontStyle]::Bold)
        $btn.Size             = [System.Drawing.Size]::new([int](760 * $scale), [int](100 * $scale))
    } else {
        $form.FormBorderStyle = 'FixedToolWindow'
        $form.ClientSize      = [System.Drawing.Size]::new([int]($Width * $scale), [int]($Height * $scale))
        $form.StartPosition   = 'CenterScreen'
        $bottom.Height        = [int](110 * $scale)
        $btn.Font             = New-Object System.Drawing.Font('Segoe UI', [single](18 * $scale), [System.Drawing.FontStyle]::Bold)
        $btn.Size             = [System.Drawing.Size]::new([int](420 * $scale), [int](70 * $scale))
    }
    if ($script:canClose) { Set-ButtonText $script:closeText } else { Set-ButtonText (Format-WaitText $script:lockLeft) }
}

# Оформление кнопки: пока идёт отсчёт — тёмная и «неактивная», после — зелёная.
function Set-ButtonStyle([bool] $locked) {
    if ($locked) {
        $btn.BackColor = [System.Drawing.Color]::FromArgb(40, 50, 72)
        $btn.ForeColor = [System.Drawing.Color]::FromArgb(168, 178, 200)
        $btn.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(90, 105, 140)
        $btn.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(40, 50, 72)
    } else {
        $btn.BackColor = [System.Drawing.Color]::FromArgb(31, 157, 85)      # зелёный
        $btn.ForeColor = [System.Drawing.Color]::White
        $btn.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(80, 220, 130)
        $btn.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(38, 180, 98)
    }
}

# Текст кнопки + ширина под текст (чтобы длинная надпись не обрезалась)
function Set-ButtonText([string] $t) {
    $btn.Text = $t
    try {
        $need = [System.Windows.Forms.TextRenderer]::MeasureText($t, $btn.Font).Width + [int](70 * $scale)
        $max  = $bottom.Width - [int](40 * $scale)
        $btn.Width = [Math]::Min([Math]::Max([int](200 * $scale), $need), $max)
    } catch { }
    $btn.Left = [int](($bottom.Width  - $btn.Width)  / 2)
    $btn.Top  = [int](($bottom.Height - $btn.Height) / 2)
}

# ---------- обратный отсчёт на кнопке «Закрыть» ----------
$script:canClose = $true
$script:lockLeft = 0
$lockTimer = New-Object System.Windows.Forms.Timer
$lockTimer.Interval = 1000
$lockTimer.Add_Tick({
    if ($script:lockLeft -gt 0) { $script:lockLeft-- }
    if ($script:lockLeft -le 0) {
        $lockTimer.Stop(); $script:canClose = $true; $btn.Enabled = $true; Set-ButtonText $script:closeText; Set-ButtonStyle $false
        Write-Log 'отсчёт завершён: окно можно закрыть'
    } else { Set-ButtonText (Format-WaitText $script:lockLeft) }
})
function Start-Countdown([int] $sec) {
    $lockTimer.Stop()
    $script:lockLeft = $sec
    if ($sec -gt 0) {
        $script:canClose = $false
        $btn.Enabled = $false
        Set-ButtonText (Format-WaitText $sec)
        Set-ButtonStyle $true
        $lockTimer.Start()
    } else {
        $script:canClose = $true
        $btn.Enabled = $true
        Set-ButtonText $script:closeText
        Set-ButtonStyle $false
    }
}

# ---------- сетевая часть ----------
$queue    = [System.Collections.Queue]::new()
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $Port)
try { $listener.Start() }
catch {
    Write-Log "ОШИБКА: не удалось открыть порт $Port :: $($_.Exception.Message)"
    [void][System.Windows.Forms.MessageBox]::Show("RemoteMsg: не удалось открыть порт $Port.`n$($_.Exception.Message)", 'RemoteMsg', 'OK', 'Error')
    exit 1
}

# ---------- служебные функции ----------
function ConvertTo-HtmlBody($msg) {
    if ($msg.html) { return [string]$msg.html }
    $t = if ($msg.text) { [string]$msg.text } else { '' }
    $enc = [System.Net.WebUtility]::HtmlEncode($t)
    return '<div>' + ($enc -replace "`r?`n", '<br>') + '</div>'
}

# Встраивается в отображаемые HTML-документы: то, что IE11 не умеет, но без чего вёрстка выглядит сломанной.
# 1) color: transparent (градиентный текст) -> видимый цвет, градиентная заливка убирается;
# 2) текст с эмодзи получает шрифт Segoe UI Emoji -> эмодзи цветные, а не чёрно-белые.
$script:compatSnippet = @"
<style>/* RemoteMsg: совместимость с IE11 */</style>
<script>
(function () {
  function fix() {
    var all = document.getElementsByTagName('*'), i, el, cs, c;
    for (i = 0; i < all.length; i++) {
      el = all[i];
      try { cs = window.getComputedStyle(el, null); } catch (e) { continue; }
      if (!cs) continue;
      c = cs.color;
      if (c === 'transparent' || c === 'rgba(0, 0, 0, 0)') {
        el.style.color = '#f2f2ff';
        if ((cs.backgroundImage || 'none') !== 'none') el.style.backgroundImage = 'none';
      }
    }
    var rx = /[\u2190-\u21FF\u2300-\u23FF\u2460-\u27BF\u2B00-\u2BFF]|[\uD83C-\uD83E][\uDC00-\uDFFF]/;
    for (i = 0; i < all.length; i++) {
      el = all[i];
      for (var j = 0; j < el.childNodes.length; j++) {
        var n = el.childNodes[j];
        if (n.nodeType === 3 && rx.test(n.nodeValue)) {
          el.style.fontFamily = "'Segoe UI', 'Segoe UI Emoji', 'Segoe UI Symbol', Arial, sans-serif";
          break;
        }
      }
    }
  }
  if (document.readyState === 'complete') { fix(); }
  else if (window.addEventListener) { window.addEventListener('load', fix); }
  else if (window.attachEvent) { window.attachEvent('onload', fix); }
})();
</script>
<script>
// Вписывание сообщения в окно любого размера: масштабируем содержимое так, чтобы не было прокрутки.
window.rmFit = function () {
  try {
    var d = document.documentElement, b = document.body;
    if (!b) return 'нет body';
    b.style.transform = ''; b.style.msTransform = '';
    d.style.overflow = 'hidden'; b.style.overflow = 'hidden';
    var pad = 16;
    try {                                           // фон страницы — и на весь экран
      var bg = window.getComputedStyle(b, null).backgroundColor;
      if (bg && bg !== 'transparent' && bg !== 'rgba(0, 0, 0, 0)') { d.style.backgroundColor = bg; }
    } catch (e) { }
    var cw = d.clientWidth, ch = d.clientHeight;
    var z = 1, i, sw, sh, k;
    b.style.zoom = 1;
    // zoom (в отличие от transform) перерисовывает текст и картинки в нужном масштабе — без размытия
    for (i = 0; i < 5; i++) {
      sw = Math.max(b.scrollWidth, d.scrollWidth);
      sh = Math.max(b.scrollHeight, d.scrollHeight);
      if (sw * z <= cw - 2 * pad + 1 && sh * z <= ch - 2 * pad + 1) { break; }
      k = Math.min((cw - 2 * pad) / (sw * z), (ch - 2 * pad) / (sh * z));
      if (!(k > 0 && k < 1)) { break; }
      z = z * k;
      b.style.zoom = z;
    }
    return 'окно ' + cw + 'x' + ch + ', содержимое ' + sw + 'x' + sh + ', zoom ' + Math.round(z * 1000) / 1000;
  } catch (e) { return 'ERR ' + e.message; }
};
if (document.readyState === 'complete') { rmFit(); }
else if (window.addEventListener) { window.addEventListener('load', rmFit); }
else if (window.attachEvent) { window.attachEvent('onload', rmFit); }
</script>
"@
# Фрагмент HTML заворачивается в шаблон окна; целый документ (со своими <html>/<head>/<style>/<title>/<meta>)
# показывается как самостоятельная страница — иначе IE выводит текст таблицы стилей на экран.
function Add-CompatSnippet([string] $Html) {
    # Скрипт совместимости должен оказаться внутри документа: IE игнорирует разметку после </html>.
    $m = [regex]::Match($Html, '(?i)</body\s*>')
    if ($m.Success) { return $Html.Insert($m.Index, $script:compatSnippet) }
    $m = [regex]::Match($Html, '(?i)</html\s*>')
    if ($m.Success) { return $Html.Insert($m.Index, $script:compatSnippet) }
    return $Html + $script:compatSnippet
}

function ConvertTo-WindowHtml([string] $Body) {
    if ($Body -match '(?i)<html[\s>]|<head[\s>]|<body[\s>]|<title[\s>]|<style[\s>]|<meta[\s>]') {
        $html = Add-CompatSnippet $Body          # совместимость с IE11: видимый текст вместо прозрачного, цветные эмодзи
        # Без <!DOCTYPE html> IE открывает документ в режиме совместимости (quirks), где нет flexbox,
        # getComputedStyle и части CSS — вёрстка страницы при этом разваливается.
        if ($html -notmatch '(?i)<!DOCTYPE') { $html = '<!DOCTYPE html>' + $html }
        if ($html -notmatch '(?i)<meta[^>]+X-UA-Compatible') {
            $meta = '<meta http-equiv="X-UA-Compatible" content="IE=edge">'
            $m = [regex]::Match($html, '(?i)<head[^>]*>')
            if ($m.Success) { $html = $html.Insert($m.Index + $m.Length, $meta) }
            elseif ($html -match '(?i)<body[^>]*>') { $html = $html.Insert([regex]::Match($html, '(?i)<body[^>]*>').Index, '<head>' + $meta + '</head>') }
            else { $html = $meta + $html }
        }
        return $html
    }
    return Add-CompatSnippet ($script:tpl.Replace('__BODY__', $Body))   # фрагмент: шаблон окна + совместимость и вписывание
}

$script:pendingHtml = $null
$script:docRequested = $false
$showFallback = New-Object System.Windows.Forms.Timer
$showFallback.Interval = 3000
$showFallback.Add_Tick({ $showFallback.Stop(); if ($form.Visible -and $cover.Visible) { Write-Log 'запасной таймер: панель убрана без подтверждения завершения документа'; $cover.Visible = $false } })
$autoTimer = New-Object System.Windows.Forms.Timer
$autoTimer.Add_Tick({ $autoTimer.Stop(); if (-not $script:canClose) { Write-Log "автозакрытие до конца отсчёта — отложено"; return }; Write-Log "окно закрыто автоматически (таймер)"; $form.Hide() })

function Show-NextMessage {
    $item  = $queue.Dequeue()
    $script:waitText  = if ([string]::IsNullOrWhiteSpace([string]$item.WaitText)) { $script:defaultWaitText } else { [string]$item.WaitText }
    $script:closeText = if ([string]::IsNullOrWhiteSpace([string]$item.CloseText)) { $script:defaultCloseText } else { [string]$item.CloseText }
    $form.Text = if ($item.Title) { $item.Title } else { 'Сообщение' }
    # уникальный комментарий в конце — иначе WebBrowser не перезагрузит документ при повторе того же текста
    $script:pendingHtml = (ConvertTo-WindowHtml $item.Body) + "<!--$([guid]::NewGuid().ToString('N'))-->"
    $script:docRequested = $false
    $cover.Visible = $true          # закрыть браузер до готовности документа
    $autoTimer.Stop()
    $showFallback.Start()

    # окно: полноэкранное (по умолчанию — параметр агента, сообщение может переопределить)
    $fs = if ($null -ne $item.FullScreen) { [bool]$item.FullScreen } else { [bool]$FullScreen }
    Set-WindowMode $fs
    # закрытие блокируется до конца отсчёта (автозакрытие не может наступить раньше)
    $lock = [Math]::Max([int]$item.Lock, [int]$LockSeconds)
    Start-Countdown $lock
    if ($item.Autoclose -gt 0) { $autoTimer.Interval = [Math]::Max([int]$item.Autoclose, $lock) * 1000; $autoTimer.Start() }
    Write-Log ("показ окна: '" + $item.Title + "', режим=" + $(if ($fs) { 'во весь экран' } else { 'окно' }) + ", блокировка закрытия=$lock с" + $(if ($item.Autoclose -gt 0) { ", автозакрытие=$($item.Autoclose) с" } else { '' }))

    $form.ShowDialog() | Out-Null        # модально: закрыть можно только когда отсчёт закончился
    $autoTimer.Stop()
    $showFallback.Stop()
    $lockTimer.Stop()
    Write-Log "окно закрыто: '$($item.Title)'"
}

# Документ загружается, когда окно уже видимо: событие Shown срабатывает при каждом показе формы.
$form.Add_Shown({ if ($script:pendingHtml) { $script:docRequested = $true; $wb.DocumentText = $script:pendingHtml; $script:pendingHtml = $null } })
$wb.Add_DocumentCompleted({
    param($sender, $e)
    $len = -1; try { $len = $wb.Document.Body.InnerText.Length } catch { }
    Write-Log "документ загружен: url=$($e.Url) ready=$($wb.ReadyState) симв.=$len"
    if ($script:docRequested -and $wb.ReadyState -eq 'Complete') {
        $script:docRequested = $false
        $fit = 'нет данных'
        for ($i = 0; $i -lt 3; $i++) {          # пара попыток: после подгрузки картинок размер может измениться
            try { $fit = [string]$wb.Document.InvokeScript('rmFit') } catch { $fit = "ERR $($_.Exception.Message)" }
            if ($fit -match 'масштаб 1$') { break }
            Start-Sleep -Milliseconds 150
        }
        Write-Log "вписывание в окно: $fit"
        $cover.Visible = $false
    }
})
$btn.Add_Click({ if (-not $script:canClose) { Write-Log "нажатие кнопки до конца отсчёта — проигнорировано"; return }; Write-Log "нажата кнопка «$($script:closeText)»"; $form.Hide() })
# крестик / Alt+F4 — только скрыть окно, агент продолжает работать
$form.Add_FormClosing({
    param($sender, $e)
    $e.Cancel = $true                                   # форма только скрывается (её нельзя переиспользовать после Close)
    if (-not $script:canClose) {
        Write-Log "попытка закрыть окно до конца отсчёта — заблокировано ($($script:lockLeft) с)"
        return
    }
    $sender.Hide()
})

# Таймер принимает подключения и показывает окно в потоке UI (без проблем с потоками).
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 250
$timer.Add_Tick({
    try {
    # 1) принять всё, что уже пришло
    while ($listener.Pending()) {
        $client = $null
        $reply = 'ERR'
        try {
            $client = $listener.AcceptTcpClient()
            $client.ReceiveTimeout = 5000
            $stream = $client.GetStream()
            $dec    = [System.Text.Encoding]::UTF8.GetDecoder()      # корректно склеивает многобайтовые символы между порциями
            $buf    = [byte[]]::new(65536)
            $chars  = [char[]]::new(65536)
            $sb     = [System.Text.StringBuilder]::new()
            while ($sb.Length -lt 30000000) {                        # до ~30 МБ (картинки в base64)
                $n = $stream.Read($buf, 0, $buf.Length)
                if ($n -le 0) { break }
                $c = $dec.GetChars($buf, 0, $n, $chars, $false)
                $chunk = [string]::new($chars, 0, $c)
                [void]$sb.Append($chunk)
                if ($chunk.Contains("`n")) { break }
            }
            $line = ($sb.ToString() -split "`n", 2)[0].Trim()
            if ($line) {
                try {
                    $msg = $line | ConvertFrom-Json
                    if ($msg.secret -eq $Secret -and ($msg.text -or $msg.html)) {
                        $queue.Enqueue([pscustomobject]@{
                            Title      = [string]$msg.title
                            Body       = ConvertTo-HtmlBody $msg
                            Autoclose  = [int]$msg.autoclose
                            FullScreen = $msg.fullscreen          # $null = взять значение агента
                            Lock       = [int]$msg.lock
                            WaitText   = [string]$msg.wait_text
                            CloseText  = [string]$msg.close_text
                        })
                        $reply = 'OK'
                        Write-Log "принято сообщение: заголовок='$($msg.title)', html=$(([string]$msg.html).Length) симв., text=$(([string]$msg.text).Length) симв., автозакрытие=$([int]$msg.autoclose) с, wait_text='$([string]$msg.wait_text)', close_text='$([string]$msg.close_text)'"
                    }
                } catch { $reply = 'ERR' }
            }
        } catch {
            # некорректное подключение — молча игнорируем
        } finally {
            if ($client) {
                try {
                    $rb = [System.Text.Encoding]::ASCII.GetBytes($reply + "`n")
                    $stream.Write($rb, 0, $rb.Length); $stream.Flush()
                } catch { }
                $client.Close()
            }
        }
    }

    # 2) показать следующее сообщение очереди (модально, пока не закроют)
    if (-not $form.Visible -and $queue.Count -gt 0) { Show-NextMessage }
    } catch {
        Write-Log "ОШИБКА в обработчике: $($_.Exception.Message)"
    }
})
$timer.Start()

# ---------- главный цикл (форма скрыта, пока не придёт сообщение) ----------
$ctx = [System.Windows.Forms.ApplicationContext]::new()
[System.Windows.Forms.Application]::Run($ctx)
