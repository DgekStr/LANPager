#Requires -Version 2.0
<#
    LANPager — агент для Windows 7 (Windows PowerShell 2.0, IE8+).
    Отдельная версия: основной agent.ps1 требует PowerShell 5.1 и IE11.

    Возможности: окно (полный экран или обычное) с HTML-содержимым, крупная кнопка с обратным
    отсчётом «ВРЕМЯ НА ПЕРЕКЛЮЧЕНИЕ (N)» → «Я ПЕРЕКЛЮЧИЛ», блокировка закрытия до конца отсчёта,
    очередь сообщений, подтверждение приёма OK/ERR, журнал agent-win7.log, вписывание по размеру окна.

    Запуск:
        powershell -NoProfile -ExecutionPolicy Bypass -STA -File agent-win7.ps1 -Port 8765 -Secret "..."
#>
param(
    [int]    $Port         = 8765,
    [string] $Secret       = 'CHANGE-ME-9f4c2e',
    [string] $TemplatePath = '',
    [int]    $Width        = 1000,
    [int]    $Height       = 600,
    [int]    $FontSize     = 24,
    [string] $BgColor      = '#142850',
    [switch] $FullScreen,
    [int]    $LockSeconds  = 30,
    [string] $WaitText     = 'ВРЕМЯ НА ПЕРЕКЛЮЧЕНИЕ ({seconds})',
    [string] $CloseText    = 'Я ПЕРЕКЛЮЧИЛ'
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Definition
$script:logPath = Join-Path $here 'agent-win7.log'
function Write-Log([string] $m) {
    try { [IO.File]::AppendAllText($script:logPath, ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m + "`r`n"), [Text.Encoding]::UTF8) } catch { }
}
Write-Log "старт: Windows $([Environment]::OSVersion.Version) PowerShell $($PSVersionTable.PSVersion), порт $Port"

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    Add-Type -AssemblyName System.Web.Extensions     # JavaScriptSerializer (.NET 3.5) — разбор JSON без PowerShell 5
} catch {
    Write-Log "ОШИБКА загрузки сборок: $($_.Exception.Message)"
    exit 1
}
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------- один экземпляр на порт ----------
$mutex = New-Object System.Threading.Mutex($false, ('Local\LANPagerWin7-' + $Port))
if (-not $mutex.WaitOne(0)) { Write-Log 'уже запущен другой экземпляр агента'; exit }

# ---------- шаблон окна ----------
if (-not $TemplatePath) { $TemplatePath = Join-Path $here 'template.html' }
$template = $null
if (Test-Path -LiteralPath $TemplatePath) {
    try { $template = [IO.File]::ReadAllText($TemplatePath, [Text.Encoding]::UTF8) } catch { $template = $null }
}
if (-not $template -or $template.IndexOf('__BODY__') -lt 0) {
    $template = '<!DOCTYPE html><html><head><meta http-equiv="X-UA-Compatible" content="IE=edge"><meta http-equiv="Content-Type" content="text/html; charset=utf-8">' +
                '<style>html,body{margin:0;padding:0}body{background:__BG__;color:__FG__;font-family:"Segoe UI",Arial,sans-serif;font-size:__FONT_SIZE__;line-height:1.35;overflow:hidden}' +
                '#msg{padding:__PADDING__;text-align:__ALIGN__}p{margin:0 0 .6em 0}h1{font-size:2em}h2{font-size:1.5em}ul{text-align:left;display:inline-block;margin:.2em 0 .6em 0;padding-left:1.3em}' +
                'img{max-width:100%;border:0}</style></head><body><div id="msg">__BODY__</div></body></html>'
}
$script:tpl = $template.Replace('__BG__', $BgColor).Replace('__FG__', '#ffffff').Replace('__FONT_SIZE__', ($FontSize.ToString() + 'pt')).Replace('__ALIGN__', 'center').Replace('__PADDING__', '30px 40px')

# Скрипт вписывания/совместимости: zoom подгоняет содержимое под окно, прозрачный текст делаем видимым
$script:fitScript = '<script>' +
 'window.rmFit=function(){try{var d=document.documentElement,b=document.body;b.style.zoom=1;d.style.overflow="hidden";b.style.overflow="hidden";' +
 'var cw=d.clientWidth,ch=d.clientHeight,z=1,i,sw,sh,k;for(i=0;i<5;i++){sw=Math.max(b.scrollWidth,d.scrollWidth);sh=Math.max(b.scrollHeight,d.scrollHeight);' +
 'if(sw*z<=cw-32+1&&sh*z<=ch-32+1){break;}k=Math.min((cw-32)/(sw*z),(ch-32)/(sh*z));if(!(k>0&&k<1)){break;}z=z*k;b.style.zoom=z;}' +
 'b.style.width=Math.ceil(cw/z)+"px";b.style.minHeight=Math.ceil(ch/z)+"px";' +
 'var all=document.getElementsByTagName("*");for(i=0;i<all.length;i++){try{var cs=window.getComputedStyle(all[i],null);' +
 'if(cs.color=="transparent"||cs.color=="rgba(0, 0, 0, 0)"){all[i].style.color="#f2f2ff";}}catch(e){}}' +
 'return "zoom "+Math.round(z*1000)/1000+" окно "+cw+"x"+ch;}catch(e){return "ERR "+e.message;}};' +
 'if(document.readyState=="complete"){rmFit();}else if(window.attachEvent){window.attachEvent("onload",rmFit);}else{window.addEventListener("load",rmFit,false);}' +
 '</script>'

# ---------- окно ----------
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Сообщение'
$form.TopMost = $true
$form.BackColor = [System.Drawing.ColorTranslator]::FromHtml($BgColor)
$form.ShowInTaskbar = $false

$cover = New-Object System.Windows.Forms.Panel
$cover.Dock = 'Fill'
$cover.BackColor = $form.BackColor
$form.Controls.Add($cover)

$wb = New-Object System.Windows.Forms.WebBrowser
$wb.Dock = 'Fill'
$wb.ScriptErrorsSuppressed = $true
$wb.AllowWebBrowserDrop = $false
$wb.IsWebBrowserContextMenuEnabled = $false
$wb.WebBrowserShortcutsEnabled = $false
$wb.ScrollBarsEnabled = $false
$form.Controls.Add($wb)

$bottom = New-Object System.Windows.Forms.Panel
$bottom.Dock = 'Bottom'
$bottom.Height = 120
$bottom.BackColor = $form.BackColor
$form.Controls.Add($bottom)

$btn = New-Object System.Windows.Forms.Button
$btn.FlatStyle = 'Flat'
$btn.FlatAppearance.BorderSize = 2
$btn.UseVisualStyleBackColor = $false
$btn.Anchor = 'None'
$bottom.Controls.Add($btn)

$script:canClose = $true
$script:lockLeft = 0
$script:queue = New-Object System.Collections.Queue
$script:pendingHtml = $null
$script:docRequested = $false
function Set-Mode {
    $form.StartPosition = 'Manual'
    $form.WindowState = 'Normal'
    if ($FullScreen) {
        $form.FormBorderStyle = 'None'
        $form.Bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $bottom.Height = 140
        $btn.Font = New-Object System.Drawing.Font('Segoe UI', [single]22, [System.Drawing.FontStyle]::Bold)
        $btn.Size = New-Object System.Drawing.Size(700, 90)
    } else {
        $form.FormBorderStyle = 'FixedToolWindow'
        $form.MaximizeBox = $false
        $form.MinimizeBox = $false
        $form.ClientSize = New-Object System.Drawing.Size($Width, $Height)
        $form.StartPosition = 'CenterScreen'
        $bottom.Height = 110
        $btn.Font = New-Object System.Drawing.Font('Segoe UI', [single]16, [System.Drawing.FontStyle]::Bold)
        $btn.Size = New-Object System.Drawing.Size(380, 64)
    }
    $btn.Left = [int](($bottom.Width - $btn.Width) / 2)
    $btn.Top = [int](($bottom.Height - $btn.Height) / 2)
    $form.AcceptButton = $btn
}

function Set-ButtonText([string] $t) {
    $btn.Text = $t
    try {
        $need = [System.Windows.Forms.TextRenderer]::MeasureText($t, $btn.Font).Width + 60
        $max = $bottom.Width - 40
        $btn.Width = [Math]::Min([Math]::Max(200, $need), $max)
    } catch { }
    $btn.Left = [int](($bottom.Width - $btn.Width) / 2)
    $btn.Top = [int](($bottom.Height - $btn.Height) / 2)
}

function Set-ButtonStyle([bool] $locked) {
    if ($locked) {
        $btn.BackColor = [System.Drawing.Color]::FromArgb(40, 50, 72)
        $btn.ForeColor = [System.Drawing.Color]::FromArgb(168, 178, 200)
        $btn.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(90, 105, 140)
    } else {
        $btn.BackColor = [System.Drawing.Color]::FromArgb(31, 157, 85)
        $btn.ForeColor = [System.Drawing.Color]::White
        $btn.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(80, 220, 130)
    }
}

$lockTimer = New-Object System.Windows.Forms.Timer
$lockTimer.Interval = 1000
$lockTimer.Add_Tick({
    if ($script:lockLeft -gt 0) { $script:lockLeft = $script:lockLeft - 1 }
    if ($script:lockLeft -le 0) {
        $lockTimer.Stop()
        $script:canClose = $true
        $btn.Enabled = $true
        Set-ButtonText $CloseText
        Set-ButtonStyle $false
        Write-Log 'отсчёт завершён: окно можно закрыть'
    } else {
        Set-ButtonText $WaitText.Replace('{seconds}', [string]$script:lockLeft).Replace('{n}', [string]$script:lockLeft)
    }
})

function Start-Countdown([int] $sec) {
    $lockTimer.Stop()
    $script:lockLeft = $sec
    if ($sec -gt 0) {
        $script:canClose = $false
        $btn.Enabled = $false
        Set-ButtonText $WaitText.Replace('{seconds}', [string]$sec).Replace('{n}', [string]$sec)
        Set-ButtonStyle $true
        $lockTimer.Start()
    } else {
        $script:canClose = $true
        $btn.Enabled = $true
        Set-ButtonText $CloseText
        Set-ButtonStyle $false
    }
}

function Close-Window {
    try { $form.Hide() } catch { }
}

function On-DocumentCompleted($sender, $e) {
    $len = -1
    try { $len = $wb.Document.Body.InnerText.Length } catch { }
    Write-Log ("документ загружен: симв.=" + $len)
    if ($script:docRequested -and $wb.ReadyState -eq 'Complete') {
        $script:docRequested = $false
        $fit = 'нет данных'
        try { $fit = [string]$wb.Document.InvokeScript('rmFit') } catch { $fit = 'ERR ' + $_.Exception.Message }
        Write-Log ('вписывание: ' + $fit)
        $cover.Visible = $false
    }
}

function On-ButtonClick {
    if (-not $script:canClose) { Write-Log 'нажатие до конца отсчёта — проигнорировано'; return }
    Write-Log ('нажата кнопка «' + $CloseText + '»')
    Close-Window
}

function On-FormClosing($sender, $e) {
    $e.Cancel = $true
    if (-not $script:canClose) { Write-Log ('попытка закрыть до конца отсчёта — заблокировано (' + $script:lockLeft + ' с)'); return }
    Close-Window
}

$wb.Add_DocumentCompleted({ param($s, $e) On-DocumentCompleted $s $e })
$btn.Add_Click({ On-ButtonClick })
$form.Add_FormClosing({ param($s, $e) On-FormClosing $s $e })
$form.Add_Shown({ if ($script:pendingHtml) { $script:docRequested = $true; $wb.DocumentText = $script:pendingHtml; $script:pendingHtml = $null } })

$autoTimer = New-Object System.Windows.Forms.Timer
$script:autoClose = 0
$autoTimer.Add_Tick({ $autoTimer.Stop(); if (-not $script:canClose) { return }; Write-Log 'автозакрытие'; Close-Window })

# ---------- сеть ----------
$listener = New-Object System.Net.Sockets.TcpListener -ArgumentList ([System.Net.IPAddress]::Any), $Port
try {
    $listener.Start()
} catch {
    Write-Log ('ОШИБКА: не удалось открыть порт ' + $Port + ' :: ' + $_.Exception.Message)
        $already = $false
        try { $already = ($_.Exception.InnerException -is [System.Net.Sockets.SocketException]) -and ($_.Exception.InnerException.SocketErrorCode -eq 'AddressAlreadyInUse') } catch { }
        if ($already) { Write-Log 'порт уже занят (другой сеанс/экземпляр) — выходим без окна'; exit 0 }
        [void][System.Windows.Forms.MessageBox]::Show(('LANPager: не удалось открыть порт ' + $Port + "`n" + $_.Exception.Message), 'LANPager', 'OK', 'Error')
    exit 1
}

function ConvertTo-Body($msg) {
    $html = [string]$msg['html']
    if ($html) { return $html }
    $text = [string]$msg['text']
    if (-not $text) { return '' }
    $text = $text.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;')
    $text = $text -replace "`r?`n", '<br>'
    return ('<div>' + $text + '</div>')
}

$script:serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$script:serializer.MaxJsonLength = [int]::MaxValue

function Show-Next {
    $item = $script:queue.Dequeue()
    $title = [string]$item['title']
    if (-not $title) { $title = 'Сообщение' }
    $form.Text = $title
    $body = $item['body']
    if ($body -notmatch '<!DOCTYPE') { $body = '<!DOCTYPE html>' + $body }
    if ($body -notmatch 'X-UA-Compatible') {
        $body = $body.Replace('<head>', '<head><meta http-equiv="X-UA-Compatible" content="IE=edge">')
        if ($body -notmatch 'X-UA-Compatible') { $body = '<meta http-equiv="X-UA-Compatible" content="IE=edge">' + $body }
    }
    $script:pendingHtml = $body + $script:fitScript + '<!--' + [guid]::NewGuid().ToString('N') + '-->'
    $script:docRequested = $false
    $cover.Visible = $true
    Set-Mode
    $lock = [int]$item['lock']
    Start-Countdown $lock
    $ac = [int]$item['autoclose']
    if ($ac -gt 0) { $autoTimer.Interval = [Math]::Max($ac, $lock) * 1000; $autoTimer.Start() }
    Write-Log ('показ: ' + $title + ', полный экран=' + $FullScreen + ', блокировка=' + $lock + ' с')
    $form.ShowDialog() | Out-Null
    $autoTimer.Stop()
    $lockTimer.Stop()
    Write-Log ('окно закрыто: ' + $title)
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 250
$timer.Add_Tick({
    try {
        while ($listener.Pending()) {
            $client = $null
            $reply = 'ERR'
            try {
                $client = $listener.AcceptTcpClient()
                $client.ReceiveTimeout = 5000
                $stream = $client.GetStream()
                $buf = New-Object byte[] 65536
                $ms = New-Object System.IO.MemoryStream
                $found = $false
                while ($ms.Length -lt 20000000) {
                    $n = $stream.Read($buf, 0, $buf.Length)
                    if ($n -le 0) { break }
                    $ms.Write($buf, 0, $n)
                    for ($i = 0; $i -lt $n; $i++) { if ($buf[$i] -eq 10) { $found = $true; break } }
                    if ($found) { break }
                }
                $all = $ms.ToArray()
                $nl = -1
                for ($i = 0; $i -lt $all.Length; $i++) { if ($all[$i] -eq 10) { $nl = $i; break } }
                if ($nl -ge 0) { $lineBytes = New-Object byte[] $nl; [Array]::Copy($all, $lineBytes, $nl) } else { $lineBytes = $all }
                $line = [System.Text.Encoding]::UTF8.GetString($lineBytes).Trim()
                if ($line) {
                    try {
                        $msg = $script:serializer.DeserializeObject($line)
                        if ($msg['secret'] -eq $Secret -and ($msg['text'] -or $msg['html'])) {
                            $script:queue.Enqueue(@{
                                title     = [string]$msg['title']
                                body      = ConvertTo-Body $msg
                                lock      = [int]$msg['lock']
                                autoclose = [int]$msg['autoclose']
                            })
                            $reply = 'OK'
                            Write-Log ('принято: ' + $msg['title'] + ', html ' + ([string]$msg['html']).Length + ' симв.')
                        }
                    } catch { $reply = 'ERR' }
                }
            } catch {
            } finally {
                if ($client) {
                    try { $rb = [System.Text.Encoding]::ASCII.GetBytes($reply + "`n"); $stream.Write($rb, 0, $rb.Length); $stream.Flush() } catch { }
                    $client.Close()
                }
            }
        }
        if (-not $form.Visible -and $script:queue.Count -gt 0) { Show-Next }
    } catch {
        Write-Log ('ОШИБКА в обработчике: ' + $_.Exception.Message)
    }
})
$timer.Start()

Write-Log 'агент готов, ждём сообщения'
$ctx = New-Object System.Windows.Forms.ApplicationContext
[System.Windows.Forms.Application]::Run($ctx)
