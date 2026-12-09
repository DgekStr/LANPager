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

# Агент использует синтаксис PowerShell 5+ ([Type]::new(), ConvertFrom-Json). На Windows 7 нужен WMF 5.1.
if ($PSVersionTable.PSVersion -lt [version]'5.0') {
    Write-Host 'LANPager: требуется Windows PowerShell 5.1 (на Windows 7 — установите WMF 5.1: KB3191566).' -ForegroundColor Red
    exit 1
}
if (-not $TemplatePath) { $TemplatePath = Join-Path $PSScriptRoot 'template.html' }

# ---------- журнал (для диагностики: пишет рядом со скриптом, если папка доступна на запись, иначе в %TEMP%) ----------
$script:appName = 'LANPager'; $script:appVersion = '1.0b6'; $script:logPath = Join-Path $PSScriptRoot 'agent.log'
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

# ---------- окна сообщений (по одному на каждый выбранный монитор) ----------
# Общее состояние окон: хэш-объект (замыкания обработчиков сохраняют ссылку на него)
$script:ui = @{ CanClose = $true; LockLeft = 0; WaitText = ''; CloseText = '' }
$script:pages = New-Object System.Collections.ArrayList
$script:showing = $false

# Тексты кнопки можно переопределять в каждом сообщении:
# wait_text — пока идёт блокировка; {seconds} заменяется на оставшиеся секунды.
# close_text — после окончания блокировки / когда окно можно закрыть.
$script:defaultWaitText  = 'ВРЕМЯ НА ПЕРЕКЛЮЧЕНИЕ ({seconds})'
$script:defaultCloseText = 'Я ПЕРЕКЛЮЧИЛ'
$script:ui.WaitText  = $script:defaultWaitText
$script:ui.CloseText = $script:defaultCloseText
function Format-WaitText([int] $seconds) {
    $text = if ([string]::IsNullOrWhiteSpace([string]$script:ui.WaitText)) { $script:defaultWaitText } else { [string]$script:ui.WaitText }
    return $text.Replace('{seconds}', [string]$seconds).Replace('{n}', [string]$seconds)
}

# На каких мониторах показывать: primary (по умолчанию) | cursor | all | номер
function Get-TargetScreens {
    $screens = [System.Windows.Forms.Screen]::AllScreens
    $mode = if ($Screen) { [string]$Screen } else { 'primary' }
    if ($mode -eq 'all') { return @($screens) }
    $idx = 0
    if ($mode -eq 'cursor') {
        $pt = [System.Windows.Forms.Cursor]::Position
        for ($i = 0; $i -lt $screens.Count; $i++) { if ($screens[$i].Bounds.Contains($pt)) { $idx = $i; break } }
    } elseif ($mode -match '^\d+$') {
        $idx = [int]$mode
        if ($idx -ge $screens.Count) { $idx = 0 }
    } else {
        for ($i = 0; $i -lt $screens.Count; $i++) { if ($screens[$i].Primary) { $idx = $i; break } }
    }
    return @($screens[$idx])
}

# Одно окно сообщения: форма + браузер + панель с кнопкой
function New-Page([System.Windows.Forms.Screen] $screen, [bool] $fs) {
    $page = @{ Screen = $screen; FullScreen = $fs; DocRequested = $false }

    $pform = New-Object System.Windows.Forms.Form
    $pform.AutoScaleMode = 'None'
    $pform.Text          = 'Сообщение'
    $pform.TopMost       = $true
    $pform.ShowInTaskbar = $false
    $pform.BackColor     = [System.Drawing.ColorTranslator]::FromHtml($BgColor)

    $pcover = New-Object System.Windows.Forms.Panel
    $pcover.Dock      = 'Fill'
    $pcover.BackColor = $pform.BackColor
    $pform.Controls.Add($pcover)

    $pwb = New-Object System.Windows.Forms.WebBrowser
    $pwb.Dock = 'Fill'
    $pwb.ScrollBarsEnabled = $false
    $pwb.ScriptErrorsSuppressed = $true
    $pwb.AllowNavigation = $true
    $pwb.AllowWebBrowserDrop = $false
    $pwb.IsWebBrowserContextMenuEnabled = $false
    $pwb.WebBrowserShortcutsEnabled = $false
    $pform.Controls.Add($pwb)

    $pbottom = New-Object System.Windows.Forms.Panel
    $pbottom.Dock      = 'Bottom'
    $pbottom.BackColor = $pform.BackColor
    $pform.Controls.Add($pbottom)

    $pbtn = New-Object System.Windows.Forms.Button
    $pbtn.Text   = $script:ui.CloseText
    $pbtn.Anchor = 'None'
    $pbtn.FlatStyle = 'Flat'
    $pbtn.FlatAppearance.BorderSize = 2
    $pbtn.UseVisualStyleBackColor = $false
    $pbottom.Controls.Add($pbtn)

    $page.Form = $pform; $page.Cover = $pcover; $page.Wb = $pwb; $page.Bottom = $pbottom; $page.Btn = $pbtn

    if ($fs) {
        $pform.FormBorderStyle = 'None'
        $pform.StartPosition   = 'Manual'          # иначе CenterScreen перебивает координаты
        $pform.Bounds          = $screen.Bounds
        $pbottom.Height        = [int](150 * $scale)
        $pbtn.Font             = New-Object System.Drawing.Font('Segoe UI', [single](24 * $scale), [System.Drawing.FontStyle]::Bold)
        $pbtn.Size             = [System.Drawing.Size]::new([int](760 * $scale), [int](100 * $scale))
    } else {
        $pform.FormBorderStyle = 'FixedToolWindow'
        $pform.MaximizeBox     = $false
        $pform.MinimizeBox     = $false
        $pform.ClientSize      = [System.Drawing.Size]::new([int]($Width * $scale), [int]($Height * $scale))
        $pform.StartPosition   = 'CenterScreen'
        $pbottom.Height        = [int](110 * $scale)
        $pbtn.Font             = New-Object System.Drawing.Font('Segoe UI', [single](18 * $scale), [System.Drawing.FontStyle]::Bold)
        $pbtn.Size             = [System.Drawing.Size]::new([int](420 * $scale), [int](70 * $scale))
    }
    $pbtn.Left = [int](($pbottom.Width  - $pbtn.Width)  / 2)
    $pbtn.Top  = [int](($pbottom.Height - $pbtn.Height) / 2)
    $pform.AcceptButton = $pbtn

    $pwb.Add_Navigating({ param($s, $e) if ($e.Url -and $e.Url.AbsoluteUri -ne 'about:blank') { $e.Cancel = $true } })

    $pwb.Add_DocumentCompleted({ param($s, $e) Handle-DocumentCompleted $s $e })

    $pbtn.Add_Click({ Handle-ButtonClick })

    $pform.Add_FormClosing({ param($s, $e) Handle-FormClosing $s $e })

    return $page
}

function Close-AllPages {
    foreach ($pg in $script:pages) { try { $pg.Form.Hide() } catch { } }
    $script:showing = $false
    Write-Log "окна закрыты (всего: $($script:pages.Count))"
}

function Find-PageByBrowser($sender) {
    foreach ($p in $script:pages) { if ([object]::ReferenceEquals($p.Wb, $sender)) { return $p } }
    return $null
}

function Handle-DocumentCompleted($sender, $e) {
    $pg = Find-PageByBrowser $sender
    if (-not $pg) { return }
    $len = -1; try { $len = $pg.Wb.Document.Body.InnerText.Length } catch { }
    Write-Log "документ загружен: url=$($e.Url) ready=$($pg.Wb.ReadyState) симв.=$len"
    if ($pg.DocRequested -and $pg.Wb.ReadyState -eq 'Complete') {
        $pg.DocRequested = $false
        $fit = 'нет данных'
        for ($i = 0; $i -lt 3; $i++) {
            try { $fit = [string]$pg.Wb.Document.InvokeScript('rmFit') } catch { $fit = "ERR $($_.Exception.Message)" }
            if ($fit -match 'zoom 1$') { break }
            Start-Sleep -Milliseconds 120
        }
        Write-Log "вписывание в окно: $fit"
        $pg.Cover.Visible = $false
    }
}

function Handle-ButtonClick {
    if (-not $script:ui.CanClose) { Write-Log 'нажатие кнопки до конца отсчёта — проигнорировано'; return }
    Write-Log "нажата кнопка «$($script:ui.CloseText)»"
    Close-AllPages
}

function Handle-FormClosing($sender, $e) {
    $e.Cancel = $true
    if (-not $script:ui.CanClose) { Write-Log "попытка закрыть окно до конца отсчёта — заблокировано ($($script:ui.LockLeft) с)"; return }
    Close-AllPages
}
function Dispose-Pages {
    foreach ($pg in $script:pages) { try { $pg.Form.Hide(); $pg.Form.Dispose() } catch { } }
    $script:pages.Clear()
}

# Оформление кнопок: пока идёт отсчёт — тёмные и «неактивные», после — зелёные.
function Set-ButtonStyle([bool] $locked) {
    foreach ($pg in $script:pages) {
        $b = $pg.Btn
        if ($locked) {
            $b.BackColor = [System.Drawing.Color]::FromArgb(40, 50, 72)
            $b.ForeColor = [System.Drawing.Color]::FromArgb(168, 178, 200)
            $b.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(90, 105, 140)
            $b.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(40, 50, 72)
        } else {
            $b.BackColor = [System.Drawing.Color]::FromArgb(31, 157, 85)
            $b.ForeColor = [System.Drawing.Color]::White
            $b.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(80, 220, 130)
            $b.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(38, 180, 98)
        }
    }
}

# Текст кнопок + ширина под текст (чтобы длинная надпись не обрезалась)
function Set-ButtonText([string] $t) {
    foreach ($pg in $script:pages) {
        $b = $pg.Btn
        $b.Text = $t
        try {
            $need = [System.Windows.Forms.TextRenderer]::MeasureText($t, $b.Font).Width + [int](70 * $scale)
            $max  = $pg.Bottom.Width - [int](40 * $scale)
            $b.Width = [Math]::Min([Math]::Max([int](200 * $scale), $need), $max)
        } catch { }
        $b.Left = [int](($pg.Bottom.Width  - $b.Width)  / 2)
        $b.Top  = [int](($pg.Bottom.Height - $b.Height) / 2)
    }
}

# ---------- обратный отсчёт на кнопках ----------
$script:ui.CanClose = $true
$script:ui.LockLeft = 0
$lockTimer = New-Object System.Windows.Forms.Timer
$lockTimer.Interval = 1000
$lockTimer.Add_Tick({
    if ($script:ui.LockLeft -gt 0) { $script:ui.LockLeft-- }
    if ($script:ui.LockLeft -le 0) {
        $lockTimer.Stop(); $script:ui.CanClose = $true
        foreach ($pg in $script:pages) { $pg.Btn.Enabled = $true }
        Set-ButtonText $script:ui.CloseText; Set-ButtonStyle $false
        Write-Log 'отсчёт завершён: окно можно закрыть'
    } else { Set-ButtonText (Format-WaitText $script:ui.LockLeft) }
})
function Start-Countdown([int] $sec) {
    $lockTimer.Stop()
    $script:ui.LockLeft = $sec
    if ($sec -gt 0) {
        $script:ui.CanClose = $false
        foreach ($pg in $script:pages) { $pg.Btn.Enabled = $false }
        Set-ButtonText (Format-WaitText $sec)
        Set-ButtonStyle $true
        $lockTimer.Start()
    } else {
        $script:ui.CanClose = $true
        foreach ($pg in $script:pages) { $pg.Btn.Enabled = $true }
        Set-ButtonText $script:ui.CloseText
        Set-ButtonStyle $false
    }
}
# ---------- сетевая часть ----------
$queue    = [System.Collections.Queue]::new()
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Any, $Port)
try { $listener.Start() }
catch {
    Write-Log "ОШИБКА: не удалось открыть порт $Port :: $($_.Exception.Message)"
        $already = $false
        try { $already = ($_.Exception.InnerException -is [System.Net.Sockets.SocketException]) -and ($_.Exception.InnerException.SocketErrorCode -eq 'AddressAlreadyInUse') } catch { }
        if ($already) { Write-Log 'порт уже занят (другой сеанс/экземпляр) — выходим без окна'; exit 0 }
        [void][System.Windows.Forms.MessageBox]::Show("LANPager: не удалось открыть порт $Port.`n$($_.Exception.Message)", 'LANPager', 'OK', 'Error')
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
    b.style.position = ''; b.style.top = '0px'; b.style.width = ''; b.style.minHeight = '';
    var _flush = b.offsetHeight;   // заставить IE пересчитать раскладку после сброса
    d.style.overflow = 'hidden'; b.style.overflow = 'hidden';
    // Полноэкранные HTML-шаблоны часто задают body display:flex + align-items:flex-start.
    // Для одного корневого блока делаем body полноэкранным flex-контейнером и центрируем его.
    var visibleChildren = [];
    try {
      for (var vi = 0; vi < b.children.length; vi++) {
        var chEl = b.children[vi];
        var tag = (chEl.tagName || '').toUpperCase();
        if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'LINK' || tag === 'META') continue;
        var vr = chEl.getBoundingClientRect();
        if (vr.width <= 0 && vr.height <= 0) continue;
        visibleChildren.push(chEl);
      }
    } catch (eVis) { }
    try {
      var bcs = window.getComputedStyle(b, null);
      var display = (bcs && bcs.display) ? bcs.display : '';
      if (visibleChildren.length === 1) {
        var only = visibleChildren[0];
        var ocs = window.getComputedStyle(only, null);
        var opos = (ocs && ocs.position) ? ocs.position : '';
        var onlyId = (only.id || '').toLowerCase();
        if (opos !== 'fixed' && opos !== 'absolute' && (display.indexOf('flex') >= 0 || onlyId === 'msg')) {
          b.style.display = 'flex';
          b.style.flexDirection = 'column';
          b.style.alignItems = 'center';
          b.style.justifyContent = 'center';
          display = 'flex';
        }
      }
      if (display.indexOf('flex') >= 0) {
        b.style.justifyContent = 'center';
        b.style.alignItems = 'center';
      }
    } catch (e0) { }
    d.style.height = '100%';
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
    try {
      // при zoom<1 IE оставляет body шириной исходного вьюпорта — растягиваем на весь экран в единицах zoom
      b.style.width = Math.ceil(cw / z) + 'px';
      b.style.minHeight = Math.ceil(ch / z) + 'px';
      b.style.height = Math.ceil(ch / z) + 'px';
      var minTop = ch, maxBottom = 0;
      for (var ci = 0; ci < visibleChildren.length; ci++) {
        var rc = visibleChildren[ci].getBoundingClientRect();
        if (rc.top < minTop) { minTop = rc.top; }
        if (rc.bottom > maxBottom) { maxBottom = rc.bottom; }
      }
      if (visibleChildren.length === 0) { minTop = 0; maxBottom = 0; }
      var span = maxBottom - minTop;
      var free = Math.round(ch - span);
      if (free > 2) {
        b.style.position = 'relative';
        b.style.top = Math.round((free / 2 - minTop) / z) + 'px';
        // коррекция по фактическому результату (IE считает сдвиг в единицах zoom)
        try {
          var r2 = (visibleChildren[0] || b).getBoundingClientRect();
          var diff = Math.round((r2.top - (ch - r2.bottom)) / 2);
          if (Math.abs(diff) > 1) { b.style.top = (parseFloat(b.style.top || '0') - diff / z) + 'px'; }
        } catch (e2) { }
      }
    } catch (e) { }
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
$autoTimer.Add_Tick({ $autoTimer.Stop(); if (-not $script:ui.CanClose) { Write-Log "автозакрытие до конца отсчёта — отложено"; return }; Write-Log "окно закрыто автоматически (таймер)"; $form.Hide() })

# ---------- показ сообщения ----------
function Show-NextMessage {
    $item = $queue.Dequeue()
    $script:ui.WaitText  = if ([string]::IsNullOrWhiteSpace([string]$item.WaitText)) { $script:defaultWaitText } else { [string]$item.WaitText }
    $script:ui.CloseText = if ([string]::IsNullOrWhiteSpace([string]$item.CloseText)) { $script:defaultCloseText } else { [string]$item.CloseText }

    $fs   = if ($null -ne $item.FullScreen) { [bool]$item.FullScreen } else { [bool]$FullScreen }
    $lock = [Math]::Max([int]$item.Lock, [int]$LockSeconds)

    # окна: по одному на каждый выбранный монитор (all — на все)
    Dispose-Pages
    $targets = Get-TargetScreens
    foreach ($scr in $targets) { [void]$script:pages.Add((New-Page $scr $fs)) }
    $script:showing = $true

    $html = (ConvertTo-WindowHtml $item.Body) + "<!--$([guid]::NewGuid().ToString('N'))-->"
    $title = if ($item.Title) { $item.Title } else { 'Сообщение' }

    Start-Countdown $lock
    $autoTimer.Stop()
    $showFallback.Start()

    foreach ($pg in $script:pages) {
        $pg.Form.Text = $title
        $pg.Cover.Visible = $true
        $pg.DocRequested = $true
        try { $pg.Form.Show() } catch { Write-Log "ошибка показа окна: $($_.Exception.Message)" }
        try { $pg.Wb.DocumentText = $html } catch { Write-Log "ошибка загрузки документа: $($_.Exception.Message)" }
    }

    if ($item.Autoclose -gt 0) { $autoTimer.Interval = [Math]::Max([int]$item.Autoclose, $lock) * 1000; $autoTimer.Start() }
    Write-Log ("показ окна: '" + $title + "', режим=" + $(if ($fs) { 'во весь экран' } else { 'окно' }) + ", экранов=" + $script:pages.Count + ", блокировка закрытия=$lock с" + $(if ($item.Autoclose -gt 0) { ", автозакрытие=$($item.Autoclose) с" } else { '' }))
}

# запасной таймер: убрать тёмные панели, если по какой-то причине не пришло завершение загрузки
$showFallback = New-Object System.Windows.Forms.Timer
$showFallback.Interval = 3000
$showFallback.Add_Tick({
    $showFallback.Stop()
    foreach ($pg in $script:pages) { if ($pg.Cover.Visible) { $pg.Cover.Visible = $false; Write-Log 'запасной таймер: панель убрана без подтверждения завершения документа' } }
})
# автозакрытие (не раньше конца блокировки)
$autoTimer = New-Object System.Windows.Forms.Timer
$autoTimer.Add_Tick({
    $autoTimer.Stop()
    if (-not $script:ui.CanClose) { Write-Log 'автозакрытие до конца отсчёта — отложено'; return }
    Write-Log 'окно закрыто автоматически (таймер)'
    Close-AllPages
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
            $dec    = [System.Text.Encoding]::UTF8.GetDecoder()
            $buf    = [byte[]]::new(65536)
            $chars  = [char[]]::new(65536)
            $sb     = [System.Text.StringBuilder]::new()
            while ($sb.Length -lt 30000000) {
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
                            FullScreen = $msg.fullscreen
                            Lock       = [int]$msg.lock
                            WaitText   = [string]$msg.wait_text
                            CloseText  = [string]$msg.close_text
                        })
                        $reply = 'OK'
                        Write-Log "принято сообщение: заголовок='$($msg.title)', html=$(([string]$msg.html).Length) симв., text=$(([string]$msg.text).Length) симв., автозакрытие=$([int]$msg.autoclose) с"
                    }
                } catch { $reply = 'ERR' }
            }
        } catch {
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

    # 2) показать следующее сообщение очереди, когда предыдущее закрыто
    if (-not $script:showing -and $queue.Count -gt 0) { Show-NextMessage }
    } catch {
        Write-Log "ОШИБКА в обработчике: $($_.Exception.Message)"
    }
})
$timer.Start()

# ---------- главный цикл ----------
$ctx = [System.Windows.Forms.ApplicationContext]::new()
[System.Windows.Forms.Application]::Run($ctx)
