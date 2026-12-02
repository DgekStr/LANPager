// ======================================================================
//  LANPager — планировщик сообщений + HTML-редактор + отправка (v1.0b2)
//  Windows 10/11, .NET Framework 4.x (встроен в Windows). Сборка: build.ps1
//  Исходник намеренно в синтаксисе C# 5 (компилируется штатным csc.exe).
// ======================================================================
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web;
using System.Web.Script.Serialization;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: System.Reflection.AssemblyTitle("LANPager")]
[assembly: System.Reflection.AssemblyDescription("LANPager — сообщения на экраны ПК по расписанию (агент + планировщик)")]
[assembly: System.Reflection.AssemblyProduct("LANPager")]
[assembly: System.Reflection.AssemblyCompany("DgekStr")]
[assembly: System.Reflection.AssemblyCopyright("© 2026 DgekStr")]
[assembly: System.Reflection.AssemblyVersion("1.0.0.2")]
[assembly: System.Reflection.AssemblyFileVersion("1.0.0.2")]
[assembly: System.Reflection.AssemblyInformationalVersion("1.0b2")]

namespace LANPager
{
    static class Program
    {
        public const string AppName = "LANPager";
        public const string Version = "1.0b2";

        [STAThread]
        static void Main(string[] args)
        {
            if (args.Length > 0 && args[0] == "--selftest") { Environment.ExitCode = SelfTest.Run() ? 0 : 1; return; }

            bool created;
            using (Mutex mutex = new Mutex(true, "Local\\LANPager", out created))
            {
                if (!created)
                {
                    MessageBox.Show("LANPager уже запущен — найдите значок в системном трее.", Program.AppName,
                        MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                try { Application.Run(new MainForm(args.Length > 0 && args[0] == "--settings")); }
                catch (Exception ex)
                {
                    Log.Error("Критическая ошибка: " + ex.GetType().Name + ": " + ex.Message + " | " + ex.StackTrace.Replace("\r", "").Replace("\n", " <- "), null);
                    MessageBox.Show("Критическая ошибка:\n" + ex.Message, Program.AppName, MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
            }
        }
    }

    static class AppPaths
    {
        public static readonly string Dir = AppDomain.CurrentDomain.BaseDirectory;
        public static string SettingsPath { get { return Path.Combine(Dir, "settings.json"); } }
        public static string SchedulePath { get { return Path.Combine(Dir, "schedule.json"); } }
        public static string LogPath { get { return Path.Combine(Dir, "monitor.log"); } }
        // общий шаблон окна: agent\template.html (тот же файл, что использует агент)
        public static string TemplatePath { get { return Path.GetFullPath(Path.Combine(Dir, "..", "agent", "template.html")); } }
        public static string ExePath { get { return Application.ExecutablePath; } }
    }

    static class Log
    {
        static readonly object _lock = new object();

        public static void Info(string msg) { Write("INFO ", msg); }
        public static void Error(string msg, Exception ex) { Write("ERROR", msg + (ex == null ? "" : " :: " + ex.Message)); }

        static void Write(string level, string msg)
        {
            lock (_lock)
            {
                try
                {
                    string p = AppPaths.LogPath;
                    var fi = new FileInfo(p);
                    if (fi.Exists && fi.Length > 1048576)
                    {
                        string old = p + ".1";
                        if (File.Exists(old)) File.Delete(old);
                        fi.MoveTo(old);
                    }
                    File.AppendAllText(p, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + level + "  " + msg + Environment.NewLine, Encoding.UTF8);
                }
                catch { }
            }
        }
    }

    static class Json
    {
        public static string Serialize(object o)
        {
            var s = new JavaScriptSerializer();
            s.MaxJsonLength = int.MaxValue;
            return s.Serialize(o);
        }
        public static Dictionary<string, object> Deserialize(string json)
        {
            var s = new JavaScriptSerializer();
            s.MaxJsonLength = int.MaxValue;
            return s.Deserialize<Dictionary<string, object>>(json);
        }
    }

    // чтение полей из словаря, полученного из JSON (с типами по умолчанию)
    static class Dict
    {
        public static string Str(Dictionary<string, object> d, string key, string def)
        {
            object v;
            if (d.TryGetValue(key, out v) && v != null) return Convert.ToString(v, CultureInfo.InvariantCulture);
            return def;
        }
        public static int Int(Dictionary<string, object> d, string key, int def)
        {
            object v; int r;
            if (d.TryGetValue(key, out v) && v != null && int.TryParse(Convert.ToString(v, CultureInfo.InvariantCulture), NumberStyles.Integer, CultureInfo.InvariantCulture, out r)) return r;
            return def;
        }
        public static bool Bool(Dictionary<string, object> d, string key, bool def)
        {
            object v;
            if (d.TryGetValue(key, out v) && v != null && v is bool) return (bool)v;
            return def;
        }
        public static DateTime? Date(Dictionary<string, object> d, string key)
        {
            object v; DateTime r;
            if (d.TryGetValue(key, out v) && v != null && DateTime.TryParseExact(Convert.ToString(v, CultureInfo.InvariantCulture),
                new string[] { "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm" }, CultureInfo.InvariantCulture, DateTimeStyles.None, out r)) return r;
            return null;
        }
        public static string DateStr(DateTime? v)
        {
            return v.HasValue ? v.Value.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture) : null;
        }
        // массив из JSON (object[] или ArrayList — зависит от способа десериализации)
        public static List<object> AsEnumerable(Dictionary<string, object> d, string key)
        {
            var r = new List<object>();
            object v;
            var en = (d.TryGetValue(key, out v) && !(v is string)) ? v as System.Collections.IEnumerable : null;
            if (en != null) foreach (object x in en) r.Add(x);
            return r;
        }
        public static List<string> StrList(Dictionary<string, object> d, string key)
        {
            var r = new List<string>();
            foreach (object x in AsEnumerable(d, key)) if (x != null) r.Add(Convert.ToString(x, CultureInfo.InvariantCulture));
            return r;
        }
        public static List<int> IntList(Dictionary<string, object> d, string key)
        {
            var r = new List<int>();
            foreach (object x in AsEnumerable(d, key)) { int i; if (x != null && int.TryParse(Convert.ToString(x, CultureInfo.InvariantCulture), out i) && i >= 0 && i < 7) r.Add(i); }
            return r;
        }
    }

    class Settings
    {
        public int Port = 8765;
        public string Secret = "CHANGE-ME-9f4c2e";
        public int CheckIntervalSeconds = 10;
        public bool CloseToTray = true;     // крестик сворачивает в трей (программа продолжает работать)
        public bool AutoStart = false;      // запуск при входе в Windows
        // значения по умолчанию для новых записей расписания
        public bool DefaultFullScreen = true;   // окно на весь экран
        public int DefaultLockSeconds = 30;     // блокировка кнопки «Закрыть», сек

        public Settings Copy() { return (Settings)MemberwiseClone(); }

        public static Settings Load()
        {
            var s = new Settings();
            try
            {
                if (File.Exists(AppPaths.SettingsPath))
                {
                    var d = Json.Deserialize(File.ReadAllText(AppPaths.SettingsPath, Encoding.UTF8));
                    s.Port = Math.Max(1, Math.Min(65535, Dict.Int(d, "port", s.Port)));
                    s.Secret = Dict.Str(d, "secret", s.Secret);
                    s.CheckIntervalSeconds = Math.Max(5, Dict.Int(d, "checkIntervalSeconds", s.CheckIntervalSeconds));
                    s.CloseToTray = Dict.Bool(d, "closeToTray", s.CloseToTray);
                    s.AutoStart = Dict.Bool(d, "autoStart", s.AutoStart);
                    s.DefaultFullScreen = Dict.Bool(d, "defaultFullScreen", s.DefaultFullScreen);
                    s.DefaultLockSeconds = Math.Max(0, Dict.Int(d, "defaultLockSeconds", s.DefaultLockSeconds));
                }
            }
            catch (Exception ex) { Log.Error("Не удалось прочитать settings.json: " + ex.Message, null); }
            return s;
        }

        public void Save()
        {
            var d = new Dictionary<string, object>();
            d["port"] = Port; d["secret"] = Secret; d["checkIntervalSeconds"] = CheckIntervalSeconds;
            d["closeToTray"] = CloseToTray; d["autoStart"] = AutoStart;
            d["defaultFullScreen"] = DefaultFullScreen; d["defaultLockSeconds"] = DefaultLockSeconds;
            WriteJson(AppPaths.SettingsPath, d);
        }

        public void ApplyAutoStart()
        {
            try
            {
                using (RegistryKey key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run", true))
                {
                    if (key == null) return;
                    if (AutoStart) { key.DeleteValue("RemoteMsgMonitor", false); key.SetValue("LANPager", "\"" + AppPaths.ExePath + "\""); }
                    else { key.DeleteValue("LANPager", false); key.DeleteValue("RemoteMsgMonitor", false); }
                }
            }
            catch (Exception ex) { Log.Error("Автозапуск: " + ex.Message, null); }
        }

        public static void WriteJson(string path, Dictionary<string, object> data)
        {
            try
            {
                string tmp = path + ".tmp";
                File.WriteAllText(tmp, Json.Serialize(data), new UTF8Encoding(true));
                if (File.Exists(path)) File.Delete(path);
                File.Move(tmp, path);
            }
            catch (Exception ex) { Log.Error("Запись " + path + ": " + ex.Message, null); }
        }
    }
    // ------------------------------------------------------------------
    //  HTML: шаблон окна, сборка документа, утилиты
    // ------------------------------------------------------------------
    static class Html
    {
        const string DefaultTemplate = @"<!DOCTYPE html>
<html>
<head>
<meta http-equiv=""X-UA-Compatible"" content=""IE=edge"">
<meta http-equiv=""Content-Type"" content=""text/html; charset=utf-8"">
<style>
html,body{margin:0;padding:0}
body{background:__BG__;color:__FG__;font-family:'Segoe UI','Segoe UI Emoji','Trebuchet MS',Arial,sans-serif;font-size:__FONT_SIZE__;line-height:1.35;overflow:hidden}
#msg{padding:__PADDING__;text-align:__ALIGN__}
p{margin:0 0 .6em 0}
h1,h2,h3{margin:0 0 .5em 0;line-height:1.2;font-weight:600}
h1{font-size:2em}
h2{font-size:1.5em}
h3{font-size:1.2em}
ul,ol{text-align:left;display:inline-block;margin:.2em 0 .6em 0;padding-left:1.3em;vertical-align:top}
li{margin:.15em 0}
img{max-width:100%;height:auto;vertical-align:middle;border:0}
a{color:#ffd54f}
font[size=""1""]{font-size:.7em}
font[size=""2""]{font-size:.85em}
font[size=""4""]{font-size:1.15em}
font[size=""5""]{font-size:1.4em}
font[size=""6""]{font-size:1.8em}
font[size=""7""]{font-size:2.4em}
</style>
</head>
<body><div id=""msg"">__BODY__</div></body>
</html>";

        static string _template;

        public static string Template
        {
            get
            {
                if (_template != null) return _template;
                string t = null;
                try { if (File.Exists(AppPaths.TemplatePath)) t = File.ReadAllText(AppPaths.TemplatePath, Encoding.UTF8); } catch { }
                if (string.IsNullOrEmpty(t) || !t.Contains("__BODY__")) t = DefaultTemplate;
                _template = t;
                return t;
            }
        }

        // Целый HTML-документ (свои <html>/<head>/<style>/<title>/<meta>) вместо фрагмента:
        // IE при записи документа не распознаёт <style>/<title>/<meta> внутри <div>, поэтому
        // такой текст показывается как самостоятельная страница (то же самое делает агент).
        public static bool IsDocument(string html)
        {
            return Regex.IsMatch(html ?? "", @"<html[\s>]|<head[\s>]|<body[\s>]|<title[\s>]|<style[\s>]|<meta[\s>]", RegexOptions.IgnoreCase);
        }

        public static string EnsureEdgeMeta(string html)
        {
            // без <!DOCTYPE html> IE открывает документ в режиме совместимости (quirks): нет flexbox, getComputedStyle и т.п.
            if (!Regex.IsMatch(html, @"<!DOCTYPE", RegexOptions.IgnoreCase)) html = "<!DOCTYPE html>" + html;
            if (Regex.IsMatch(html, @"<meta[^>]+X-UA-Compatible", RegexOptions.IgnoreCase)) return html;
            const string meta = "<meta http-equiv=\"X-UA-Compatible\" content=\"IE=edge\">";
            Match m = Regex.Match(html, @"<head[^>]*>", RegexOptions.IgnoreCase);
            if (m.Success) return html.Insert(m.Index + m.Length, meta);
            m = Regex.Match(html, @"<body[^>]*>", RegexOptions.IgnoreCase);
            if (m.Success) return html.Insert(m.Index, "<head>" + meta + "</head>");
            return meta + html;
        }

        // Совместимость с IE11 для HTML-документов (то же встраивает агент):
        // прозрачный текст (градиентный) делаем видимым, элементам с эмодзи даём шрифт Segoe UI Emoji.
        public const string CompatSnippet = @"<style>/* RemoteMsg: совместимость с IE11 */</style>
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
          el.style.fontFamily = ""'Segoe UI', 'Segoe UI Emoji', 'Segoe UI Symbol', Arial, sans-serif"";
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
// вписывание сообщения в окно: масштаб подбирается так, чтобы не было прокрутки (то же делает агент)
window.rmFit = function () {
  try {
    var d = document.documentElement, b = document.body;
    if (!b) return 'нет body';
    b.style.transform = ''; b.style.msTransform = '';
    b.style.transformOrigin = '0 0'; b.style.msTransformOrigin = '0 0';
    d.style.overflow = 'hidden'; b.style.overflow = 'hidden';
    var pad = 16;
    try {
      var bg = window.getComputedStyle(b, null).backgroundColor;
      if (bg && bg !== 'transparent' && bg !== 'rgba(0, 0, 0, 0)') { d.style.backgroundColor = bg; }
    } catch (e) { }
    var cw = d.clientWidth, ch = d.clientHeight;
    var sw = Math.max(b.scrollWidth, d.scrollWidth), sh = Math.max(b.scrollHeight, d.scrollHeight);
    var k = Math.min((cw - 2 * pad) / sw, (ch - 2 * pad) / sh);
    if (k > 1) { k = 1; }
    var ox = Math.round((cw - sw * k) / 2), oy = Math.round((ch - sh * k) / 2);
    if (ox < pad) { ox = pad; }
    if (oy < pad) { oy = pad; }
    var tf = 'translate(' + ox + 'px,' + oy + 'px) scale(' + k + ')';
    b.style.transform = tf; b.style.msTransform = tf;
    return 'окно ' + cw + 'x' + ch + ', содержимое ' + sw + 'x' + sh + ', масштаб ' + Math.round(k * 1000) / 1000 + ', отступы ' + ox + '/' + oy;
  } catch (e) { return 'ERR ' + e.message; }
};
if (document.readyState === 'complete') { rmFit(); }
else if (window.addEventListener) { window.addEventListener('load', rmFit); }
else if (window.attachEvent) { window.attachEvent('onload', rmFit); }
</script>";
        // сниппет совместимости должен оказаться внутри документа: IE игнорирует разметку после </html>
        public static string InjectCompat(string html)
        {
            Match m = Regex.Match(html, @"</body\s*>", RegexOptions.IgnoreCase);
            if (m.Success) return html.Insert(m.Index, CompatSnippet);
            m = Regex.Match(html, @"</html\s*>", RegexOptions.IgnoreCase);
            if (m.Success) return html.Insert(m.Index, CompatSnippet);
            return html + CompatSnippet;
        }

        // документ окна агента (тот же шаблон и тема, что у агента — просмотр 1:1)
        public static string BuildDoc(string body) { return BuildDoc(body, "#142850", "#ffffff", "26pt", "center", "36px 48px", false); }

        public static string BuildDoc(string body, string bg, string fg, string fontSize, string align, string padding, bool editable)
        {
            string doc = IsDocument(body)
                ? EnsureEdgeMeta(body ?? "")
                : Template.Replace("__BG__", bg).Replace("__FG__", fg).Replace("__FONT_SIZE__", fontSize)
                          .Replace("__ALIGN__", align).Replace("__PADDING__", padding).Replace("__BODY__", body ?? "");
            if (!editable)
                doc = InjectCompat(doc);     // совместимость с IE11 + вписывание содержимого в окно
            else
            {
                doc = doc.Replace("overflow:hidden}", "overflow:auto}");   // в редакторе прокрутка нужна
                doc = doc.Replace("<div id=\"msg\">", "<div id=\"msg\" contenteditable=\"true\" spellcheck=\"false\" style=\"outline:none;min-height:95%\">");
            }
            return doc + "\n<!--" + Guid.NewGuid().ToString("N") + "-->";   // уникальный документ — WebBrowser всегда перезагружает
        }

        public static string Escape(string s) { return WebUtility.HtmlEncode(s ?? ""); }

        public static string StripTags(string html)
        {
            if (html == null) return "";
            string s = Regex.Replace(html, @"<(script|style|title)\b[^>]*>.*?</\1\s*>", "", RegexOptions.IgnoreCase | RegexOptions.Singleline);
            s = Regex.Replace(s, @"<(br|/p|/div|/h\d|/li)\b[^>]*>", "\n", RegexOptions.IgnoreCase);
            s = Regex.Replace(s, @"<[^>]+>", "");
            s = WebUtility.HtmlDecode(s).Replace('\u00A0', ' ');
            s = Regex.Replace(s, @"[ \t]+", " ");
            s = Regex.Replace(s, @"(\s*\n\s*)+", "\n").Trim();
            return s;
        }

        // HTML-код в читаемом виде: блочные теги с новой строки
        public static string Pretty(string html)
        {
            return Regex.Replace(html ?? "", @"(?i)(<(?:br|/p|/h\d|/li|/div|/tr)\b[^>]*>)", "$1\r\n").Trim();
        }

        // картинка -> data:URI (встроена в HTML, чтобы сообщение было самодостаточным)
        public static string ImageToDataUri(string path, int maxWidth)
        {
            byte[] raw = File.ReadAllBytes(path);
            string ext = (Path.GetExtension(path) ?? "").ToLowerInvariant();
            bool isJpeg = ext == ".jpg" || ext == ".jpeg";
            using (MemoryStream ms = new MemoryStream(raw))
            using (Image img = Image.FromStream(ms))
            {
                int w = img.Width, h = img.Height;
                double k = w > maxWidth ? (double)maxWidth / w : 1.0;
                int nw = Math.Max(1, (int)Math.Round(w * k)), nh = Math.Max(1, (int)Math.Round(h * k));
                bool asIs = k == 1.0 && (ext == ".gif" || ext == ".png" || ext == ".bmp");
                if (asIs) return "data:image/" + (ext == ".gif" ? "gif" : ext == ".png" ? "png" : "bmp") + ";base64," + Convert.ToBase64String(raw);

                using (Bitmap bmp = new Bitmap(nw, nh, PixelFormat.Format24bppRgb))
                {
                    using (Graphics g = Graphics.FromImage(bmp))
                    {
                        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        g.SmoothingMode = SmoothingMode.HighQuality;
                        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                        g.Clear(Color.White);
                        g.DrawImage(img, 0, 0, nw, nh);
                    }
                    var outMs = new MemoryStream();
                    if (isJpeg)
                    {
                        ImageCodecInfo codec = ImageCodecInfo.GetImageEncoders().FirstOrDefault(c => c.FormatID == ImageFormat.Jpeg.Guid);
                        if (codec != null)
                        {
                            var ep = new EncoderParameters(1);
                            ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 85L);
                            bmp.Save(outMs, codec, ep);
                        }
                        else bmp.Save(outMs, ImageFormat.Jpeg);
                        return "data:image/jpeg;base64," + Convert.ToBase64String(outMs.ToArray());
                    }
                    bmp.Save(outMs, ImageFormat.Png);
                    return "data:image/png;base64," + Convert.ToBase64String(outMs.ToArray());
                }
            }
        }
    }

    class SendResult
    {
        public bool Ok;
        public string Message = "";
        public static SendResult Fail(string m) { return new SendResult { Ok = false, Message = m }; }
        public static SendResult Success() { return new SendResult { Ok = true }; }
    }

    static class Sender
    {
        // строка JSON для агента: html — основное, text — запасной простой текст для старых агентов
        public static string BuildPayload(string secret, string title, string html, int autoclose, bool fullScreen, int lockSeconds)
        {
            var d = new Dictionary<string, object>();
            d["secret"] = secret ?? "";
            d["title"] = title ?? "";
            d["html"] = html ?? "";
            d["text"] = Html.StripTags(html);
            d["autoclose"] = autoclose;
            d["fullscreen"] = fullScreen;
            d["lock"] = lockSeconds;
            return Json.Serialize(d);
        }

        public static SendResult Send(string host, int port, string payloadLine, int timeoutMs)
        {
            TcpClient tcp = new TcpClient();
            try
            {
                IAsyncResult ar = tcp.BeginConnect(host.Trim(), port, null, null);
                if (!ar.AsyncWaitHandle.WaitOne(timeoutMs, false)) return SendResult.Fail("таймаут подключения");
                tcp.EndConnect(ar);
                tcp.ReceiveTimeout = timeoutMs;

                NetworkStream stream = tcp.GetStream();
                byte[] bytes = Encoding.UTF8.GetBytes(payloadLine + "\n");
                stream.Write(bytes, 0, bytes.Length);
                stream.Flush();

                var sb = new StringBuilder();
                byte[] buf = new byte[256];
                while (sb.Length < 1024)
                {
                    int n = stream.Read(buf, 0, buf.Length);
                    if (n <= 0) break;
                    sb.Append(Encoding.UTF8.GetString(buf, 0, n));
                    if (sb.ToString().Contains("\n")) break;
                }
                string resp = sb.ToString().Trim();
                if (resp.StartsWith("OK")) return SendResult.Success();
                if (resp.Length == 0) return SendResult.Fail("нет подтверждения от агента (старая версия агента?)");
                return SendResult.Fail("агент ответил: " + resp);
            }
            catch (SocketException ex)
            {
                string what;
                switch (ex.SocketErrorCode)
                {
                    case SocketError.ConnectionRefused: what = "агент не запущен на ПК (порт " + port + " закрыт)"; break;
                    case SocketError.TimedOut: what = "таймаут подключения (ПК выключен или порт " + port + " закрыт фаерволом)"; break;
                    case SocketError.HostNotFound:
                    case SocketError.TryAgain: what = "имя ПК не разрешается в IP-адрес"; break;
                    default: what = ex.Message; break;
                }
                return SendResult.Fail(what);
            }
            catch (Exception ex) { return SendResult.Fail(ex.Message); }
            finally { try { tcp.Close(); } catch { } }
        }
    }

    enum ScheduleKind { Once, Daily, Weekly }

    class ScheduleItem
    {
        public string Id = Guid.NewGuid().ToString("N");
        public string Title = "Новое сообщение";
        public bool Enabled = true;
        public ScheduleKind Kind = ScheduleKind.Daily;
        public DateTime RunAt = DateTime.Now.AddHours(1).Date.AddHours(DateTime.Now.AddHours(1).Hour);   // для «Один раз»
        public string Time = "09:00";                       // для «Ежедневно»/«Еженедельно», HH:mm
        public List<int> Days = new List<int> { 0, 1, 2, 3, 4, 5, 6 };   // 0 = понедельник
        public List<string> Computers = new List<string>();
        public string Html = "<p>Текст сообщения</p>";
        public int Autoclose = 0;                           // сек, 0 = закрывать только кнопкой
        public bool FullScreen = true;                      // окно на весь экран (по умолчанию)
        public int LockSeconds = 30;                        // блокировка кнопки «Я ПЕРЕКЛЮЧИЛ», сек (0 = можно сразу)
        public DateTime? LastRun = null;
        public DateTime? NextRun = null;
        public int RunCount = 0;

        public static readonly string[] DayNames = { "Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс" };
        public static readonly string[] KindNames = { "Один раз", "Ежедневно", "Еженедельно" };

        public static int WeekdayIndex(DayOfWeek d) { return ((int)d + 6) % 7; }

        public ScheduleItem Clone()
        {
            var c = new ScheduleItem();
            c.Title = Title + " (копия)"; c.Enabled = Enabled; c.Kind = Kind; c.RunAt = RunAt; c.Time = Time;
            c.Days = new List<int>(Days); c.Computers = new List<string>(Computers); c.Html = Html; c.Autoclose = Autoclose; c.FullScreen = FullScreen; c.LockSeconds = LockSeconds;
            return c;
        }

        public DateTime? ComputeNextRun(DateTime now)
        {
            if (Kind == ScheduleKind.Once) return RunAt > now ? RunAt : (DateTime?)null;
            TimeSpan tod;
            try { tod = TimeSpan.Parse(Time, CultureInfo.InvariantCulture); } catch { tod = new TimeSpan(9, 0, 0); }
            for (int d = 0; d < 8; d++)
            {
                DateTime day = now.Date.AddDays(d);
                if (Kind == ScheduleKind.Weekly && (Days == null || Days.Count == 0 || !Days.Contains(WeekdayIndex(day.DayOfWeek)))) continue;
                DateTime t = day.Add(tod);
                if (t > now) return t;
            }
            return null;
        }

        public string DescribeSchedule()
        {
            if (Kind == ScheduleKind.Once) return "Один раз: " + RunAt.ToString("dd.MM.yyyy HH:mm");
            if (Kind == ScheduleKind.Daily || Days == null || Days.Count == 0 || Days.Count == 7) return "Ежедневно в " + Time;
            var parts = Days.OrderBy(x => x).Select(x => x >= 0 && x < 7 ? DayNames[x] : "?").ToArray();
            return "Еженедельно, " + string.Join(", ", parts) + " в " + Time;
        }

        public Dictionary<string, object> ToDict()
        {
            var d = new Dictionary<string, object>();
            d["id"] = Id; d["title"] = Title; d["enabled"] = Enabled; d["kind"] = Kind.ToString();
            d["runAt"] = Dict.DateStr(RunAt); d["time"] = Time; d["days"] = Days;
            d["computers"] = Computers; d["html"] = Html; d["autoclose"] = Autoclose; d["fullscreen"] = FullScreen; d["lock"] = LockSeconds;
            d["lastRun"] = Dict.DateStr(LastRun); d["runCount"] = RunCount;
            return d;
        }

        public static ScheduleItem FromDict(Dictionary<string, object> d)
        {
            var it = new ScheduleItem();
            it.Id = Dict.Str(d, "id", it.Id); it.Title = Dict.Str(d, "title", it.Title); it.Enabled = Dict.Bool(d, "enabled", true);
            string kind = Dict.Str(d, "kind", "Daily");
            if (kind == "Once") it.Kind = ScheduleKind.Once; else if (kind == "Weekly") it.Kind = ScheduleKind.Weekly; else it.Kind = ScheduleKind.Daily;
            DateTime? runAt = Dict.Date(d, "runAt");
            it.RunAt = runAt.HasValue ? runAt.Value : it.RunAt;
            it.Time = Dict.Str(d, "time", it.Time);
            it.Days = Dict.IntList(d, "days"); if (it.Days.Count == 0) it.Days = new List<int> { 0, 1, 2, 3, 4, 5, 6 };
            it.Computers = Dict.StrList(d, "computers");
            it.Html = Dict.Str(d, "html", it.Html);
            it.Autoclose = Dict.Int(d, "autoclose", 0);
            it.FullScreen = Dict.Bool(d, "fullscreen", false);
            it.LockSeconds = Dict.Int(d, "lock", 0);
            it.LastRun = Dict.Date(d, "lastRun");
            it.RunCount = Dict.Int(d, "runCount", 0);
            return it;
        }
    }

    class Schedule
    {
        public List<ScheduleItem> Items = new List<ScheduleItem>();

        public static Schedule Load()
        {
            var s = new Schedule();
            try
            {
                if (File.Exists(AppPaths.SchedulePath))
                {
                    var root = Json.Deserialize(File.ReadAllText(AppPaths.SchedulePath, Encoding.UTF8));
                    foreach (object o in Dict.AsEnumerable(root, "items")) if (o is Dictionary<string, object>) s.Items.Add(ScheduleItem.FromDict((Dictionary<string, object>)o));
                }
            }
            catch (Exception ex) { Log.Error("Не удалось прочитать schedule.json: " + ex.Message, null); }
            DateTime now = DateTime.Now;
            foreach (ScheduleItem it in s.Items) it.NextRun = it.Enabled ? it.ComputeNextRun(now) : null;
            return s;
        }

        public void Save()
        {
            var root = new Dictionary<string, object>();
            root["version"] = 1;
            root["items"] = Items.Select(it => (object)it.ToDict()).ToList();
            Settings.WriteJson(AppPaths.SchedulePath, root);
        }

        public ScheduleItem GetById(string id) { return Items.FirstOrDefault(it => it.Id == id); }
    }
    // ------------------------------------------------------------------
    //  Иконка (рисуется кодом — тёмно-синий квадрат с «!»)
    // ------------------------------------------------------------------
    static class Icons
    {
        static Icon _app;
        public static Icon App
        {
            get
            {
                if (_app != null) return _app;
                using (var bmp = new Bitmap(32, 32))
                {
                    using (Graphics g = Graphics.FromImage(bmp))
                    {
                        g.SmoothingMode = SmoothingMode.AntiAlias;
                        g.Clear(Color.Transparent);
                        using (var bg = new SolidBrush(Color.FromArgb(20, 40, 80))) g.FillRectangle(bg, 0, 0, 32, 32);
                        using (var fn = new Font("Segoe UI", 23f, FontStyle.Bold, GraphicsUnit.Pixel))
                        using (var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
                            g.DrawString("!", fn, Brushes.White, new RectangleF(0, 0, 32, 32), sf);
                    }
                    using (Icon i = Icon.FromHandle(bmp.GetHicon())) _app = (Icon)i.Clone();
                }
                return _app;
            }
        }
    }

    // ------------------------------------------------------------------
    //  Самопроверка: LANPager.exe --selftest -> selftest.txt
    // ------------------------------------------------------------------
    static class SelfTest
    {
        static List<string> _lines = new List<string>();
        static int _failed = 0;
        static void Check(string name, bool ok, string detail) { _lines.Add((ok ? "OK   " : "FAIL ") + name + (ok ? "" : "  -> " + detail)); if (!ok) _failed++; }

        public static bool Run()
        {
            var now = new DateTime(2026, 12, 2, 15, 0, 0);   // среда
            var it = new ScheduleItem { Kind = ScheduleKind.Daily, Time = "18:00" };
            Check("daily future today", it.ComputeNextRun(now) == new DateTime(2026, 12, 2, 18, 0, 0), it.ComputeNextRun(now).ToString());
            it.Time = "10:00";
            Check("daily past -> tomorrow", it.ComputeNextRun(now) == new DateTime(2026, 12, 3, 10, 0, 0), it.ComputeNextRun(now).ToString());
            it.Kind = ScheduleKind.Weekly; it.Days = new List<int> { 0, 2 }; it.Time = "18:00";
            Check("weekly today is allowed", it.ComputeNextRun(now) == new DateTime(2026, 12, 2, 18, 0, 0), it.ComputeNextRun(now).ToString());
            it.Time = "10:00";
            Check("weekly past -> next allowed day (Mon)", it.ComputeNextRun(now) == new DateTime(2026, 12, 7, 10, 0, 0), it.ComputeNextRun(now).ToString());
            it.Days = new List<int>();
            Check("weekly without days -> none", it.ComputeNextRun(now) == null, "");
            it.Kind = ScheduleKind.Once; it.RunAt = now.AddMinutes(5);
            Check("once future", it.ComputeNextRun(now) == it.RunAt, "");
            it.RunAt = now.AddMinutes(-5);
            Check("once past -> none", it.ComputeNextRun(now) == null, "");

            var a = new ScheduleItem { Title = "Проверка «тест» 😀", Kind = ScheduleKind.Weekly, Days = new List<int> { 1, 5 }, Time = "23:15",
                Computers = new List<string> { "192.168.0.3", "pc-name" }, Html = "<p>Привет <b>мир</b></p>", Autoclose = 30, RunCount = 3 };
            var d = ScheduleItem.FromDict(Json.Deserialize(Json.Serialize(a.ToDict())));
            Check("json round-trip", d.Title == a.Title && d.Kind == a.Kind && d.Days.SequenceEqual(a.Days) && d.Time == a.Time
                && d.Computers.SequenceEqual(a.Computers) && d.Html == a.Html && d.Autoclose == 30 && d.RunCount == 3 && d.Id == a.Id, string.Join("|", new string[] { "title=" + (d.Title == a.Title), "kind=" + d.Kind, "days=" + string.Join(",", d.Days.ConvertAll(x => x.ToString()).ToArray()), "time=" + d.Time, "pcs=" + string.Join(",", d.Computers.ToArray()), "html=" + d.Html, "auto=" + d.Autoclose, "cnt=" + d.RunCount, "id=" + (d.Id == a.Id) }));

            var sd = Json.Deserialize("{\"defaultFullScreen\":false,\"defaultLockSeconds\":45}");
            Check("settings defaults parse", !Dict.Bool(sd, "defaultFullScreen", true) && Dict.Int(sd, "defaultLockSeconds", 0) == 45, "");
            try
            {
                using (SettingsForm sf = new SettingsForm(new Settings { DefaultFullScreen = true, DefaultLockSeconds = 30 }))
                    Check("settings form builds", sf.Controls.Count > 0, "");
            }
            catch (Exception ex) { Check("settings form builds", false, ex.Message); }
            Check("escape", Html.Escape("<a>&\"x\"") == "&lt;a&gt;&amp;&quot;x&quot;", Html.Escape("<a>&\"x\""));
            Check("strip tags drops style/title", Html.StripTags("<title>T</title><style>p{color:red}</style><p>Текст</p>") == "Текст", Html.StripTags("<title>T</title><style>p{color:red}</style><p>Текст</p>"));
            Check("strip tags", Html.StripTags("<h1>Заголовок</h1><p>Строка 1<br>строка &amp; 2</p><ul><li>один</li></ul>") == "Заголовок\nСтрока 1\nстрока & 2\nодин", Html.StripTags("<h1>Заголовок</h1><p>Строка 1<br>строка &amp; 2</p><ul><li>один</li></ul>"));
            string userDoc = "<meta name=\"viewport\" content=\"width=device-width\"><title>Модальное окно</title><style>p{color:red}</style><div class=\"modal\">Привет</div>";
            Check("is document", Html.IsDocument(userDoc) && !Html.IsDocument("<p>тест</p> <b>x</b>") && Html.IsDocument("<!DOCTYPE html><html><head></head><body>hi</body></html>"), "");
            string standalone = Html.BuildDoc(userDoc);
            Check("standalone doc not wrapped + edge meta", !standalone.Contains("__BODY__") && !standalone.Contains("id=\"msg\"") && standalone.IndexOf("IE=edge", StringComparison.Ordinal) >= 0 && standalone.Contains("class=\"modal\""), "");
            Check("edge meta inserted into head", Html.EnsureEdgeMeta("<html><head><title>t</title></head><body></body></html>").Contains("<head><meta http-equiv=\"X-UA-Compatible\" content=\"IE=edge\"><title>"), "");
            string doc = Html.BuildDoc("<b>текст</b>");
            Check("build doc placeholders", !doc.Contains("__BODY__") && !doc.Contains("__BG__") && !doc.Contains("__FONT_SIZE__") && doc.Contains("IE=edge") && doc.Contains("<b>текст</b>"), "");
            string payload = Sender.BuildPayload("sec", "Заголовок", "<p>Привет 😀</p>", 0, true, 30);
            var pd = Json.Deserialize(payload);
            Check("payload", Dict.Str(pd, "secret", "") == "sec" && Dict.Str(pd, "text", "") == "Привет 😀" && Dict.Str(pd, "html", "") == "<p>Привет 😀</p>", payload);
            string file = Path.Combine(AppPaths.Dir, "selftest-image.png");
            using (var bmp = new Bitmap(1200, 300)) { using (var g = Graphics.FromImage(bmp)) { g.Clear(Color.Red); g.FillEllipse(Brushes.Blue, 0, 0, 300, 300); } bmp.Save(file, ImageFormat.Png); }
            string uri = Html.ImageToDataUri(file, 900);
            Check("image data uri (resized)", uri.StartsWith("data:image/png;base64,") && uri.Length > 1000, uri.Substring(0, Math.Min(60, uri.Length)));
            try { File.Delete(file); } catch { }
            _lines.Add("RESULT: " + (_failed == 0 ? "ALL PASSED" : _failed + " FAILED"));
            try { File.WriteAllLines(Path.Combine(AppPaths.Dir, "selftest.txt"), _lines.ToArray(), Encoding.UTF8); } catch { }
            return _failed == 0;
        }
    }
    // ------------------------------------------------------------------
    //  Пикер эмодзи: HTML-страница в WebBrowser (цветные эмодзи, тот же движок, что в окне агента)
    // ------------------------------------------------------------------
    [ComVisible(true)]
    public class EmojiScriptHost
    {
        readonly EmojiForm _form;
        public EmojiScriptHost(EmojiForm f) { _form = f; }
        public void Pick(string emoji) { _form.OnPick(emoji); }
    }

    public class EmojiForm : Form
    {
        public string Selected;
        public const string EmojiList = "😀 😃 😄 😁 😆 😅 🤣 😊 🙂 😉 😍 😘 😋 😎 🤩 🤗 😮 😲 😯 🤔 🤨 😐 😬 🙃 😕 🙁 ☹️ 😞 😔 😟 😢 😭 😡 😠 🤬 😱 🤯 😳 🤢 🤒 🥱 😴 🤭 🤫 🤥 😏 😒|" +
            "👍 👎 👌 ✌️ 🤞 🤝 🙌 👏 🙏 💪 👋 🤚 ✍️ 👁️ 👂 👁️‍🗨️ 🧑 👨 👩 👮 👷 🧑‍💻 👨‍💼 👩‍💼 🧑‍🔧|" +
            "✅ ❌ ⚠️ ❗ ❓ ‼️ ⁉️ 💥 💡 🔔 🔕 🔕 🔒 🔓 ⛔ 🚫 ♻️ ✔️ ➕ ➖ ✖️ 🔀 🔁 🔃 ⭐ 🌟 💫 🔥 💯 💤 🔇 📢 📣 🆗 🆕 🆘 🚀|" +
            "⏰ ⏳ ⌛ 🕐 🕑 🕒 🕓 🕔 🕕 🕖 🕗 🕘 🕙 🕚 🕛 📅 🗓️ 📆 🗒️|" +
            "🖥️ 💻 ⌨️ 🖱️ 💾 💿 📶 🔌 🔋 🌐 🛜 📧 ✉️ 📨 📎 📝 📄 📋 📁 📂 🗂️ 📌 📍 🗑️ 🔧 🛠️ 🔨 ⚙️ 🧰 🖨️ 📠 📞 ☎️ 📱 🔑|" +
            "🚗 🚕 🚙 🚌 🚎 🚑 🚒 🚓 🚚 🚛 🚲 ⛽ 🚦 🏁 🚧|" +
            "☀️ ⛅ ☁️ 🌧️ ⛈️ ❄️ 🌡️ 🌊 🌳 🌷 🌹 🍎 🍞 🍽️ ☕ 🍵 🥤 🎂 🍕 🍔 🍷 🥂 🍾|" +
            "🎉 🎊 🎁 🎈 🏆 🥇 🥈 🥉 🏅 🎯 💼 📈 📉 📊 🧮 🎬 🎵 🎶 🏠 🏢 🏥 🏫 🏪 🏦 🏨 🏭 🗺️ 🧭|" +
            "🔴 🟠 🟡 🟢 🔵 🟣 ⚪ ⚫ 🔲 🔳 🔻 🔺 🔸 🔹 ◆ ◇ ■ □ ● ○ ★ ☆";

        public EmojiForm()
        {
            Text = "Вставка эмодзи (щёлкните по значку)";
            Icon = Icons.App;
            StartPosition = FormStartPosition.CenterParent;
            ClientSize = new Size(620, 440);
            MinimumSize = new Size(360, 240);
            ShowInTaskbar = false;
            var wb = new WebBrowser { Dock = DockStyle.Fill, ScriptErrorsSuppressed = true,
                IsWebBrowserContextMenuEnabled = false, ScrollBarsEnabled = true, WebBrowserShortcutsEnabled = false };
            wb.ObjectForScripting = new EmojiScriptHost(this);
            Controls.Add(wb);
            var sb = new StringBuilder();
            sb.Append("<!DOCTYPE html><html><head><meta http-equiv=\"X-UA-Compatible\" content=\"IE=edge\"><meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\">");
            sb.Append("<style>body{margin:0;padding:6px 10px;font-family:'Segoe UI Emoji','Segoe UI Symbol';font-size:26px;background:#fff}");
            sb.Append("span{display:inline-block;width:42px;height:42px;line-height:42px;text-align:center;cursor:pointer;border-radius:6px}span:hover{background:#cfe3ff}");
            sb.Append("div.g{border-bottom:1px solid #e3e3e3;padding:3px 0}</style></head><body>");
            foreach (string group in EmojiList.Split('|'))
            {
                sb.Append("<div class=\"g\">");
                foreach (string e in group.Split(' '))
                {
                    if (e.Trim().Length == 0) continue;
                    sb.Append("<span onclick=\"window.external.Pick(this.textContent)\">").Append(e).Append("</span>");
                }
                sb.Append("</div>");
            }
            sb.Append("</body></html>");
            wb.DocumentText = sb.ToString();
        }

        public void OnPick(string emoji)
        {
            Selected = emoji;
            DialogResult = DialogResult.OK;
            Close();
        }

        public static string Pick(IWin32Window owner)
        {
            using (var f = new EmojiForm())
            {
                return f.ShowDialog(owner) == DialogResult.OK ? f.Selected : null;
            }
        }
    }

    // ------------------------------------------------------------------
    //  Настройки
    // ------------------------------------------------------------------
    class SettingsForm : Form
    {
        NumericUpDown _numPort, _numInterval;
        TextBox _txtSecret;
        CheckBox _chkTray, _chkAuto, _chkDefFull;
        NumericUpDown _numDefLock;
        public Settings Result;

        public SettingsForm(Settings s)
        {
            Text = "Настройки";
            Icon = Icons.App;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false; MinimizeBox = false; ShowInTaskbar = false;
            StartPosition = FormStartPosition.CenterParent;
            ClientSize = new Size(640, 400);
            Font = new Font("Segoe UI", 9.5f);

            var tlp = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(12), ColumnCount = 2, RowCount = 7 };
            tlp.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            tlp.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            for (int i = 0; i < 7; i++) tlp.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            AddRow(tlp, 0, "Порт агента (TCP):", _numPort = new NumericUpDown { Minimum = 1, Maximum = 65535, Value = s.Port, Width = 100 });
            AddRow(tlp, 1, "Общий секрет:", _txtSecret = new TextBox { Text = s.Secret, Width = 400 });
            AddRow(tlp, 2, "Проверка расписания, сек:", _numInterval = new NumericUpDown { Minimum = 5, Maximum = 3600, Value = s.CheckIntervalSeconds, Width = 100 });
            _chkTray = new CheckBox { Text = "Сворачивать в трей при закрытии окна (отправка по расписанию продолжается)", Checked = s.CloseToTray, AutoSize = true, Margin = new Padding(3, 12, 3, 3) };
            tlp.Controls.Add(_chkTray, 0, 3); tlp.SetColumnSpan(_chkTray, 2);
            _chkAuto = new CheckBox { Text = "Запускать программу при входе в Windows", Checked = s.AutoStart, AutoSize = true, Margin = new Padding(3, 4, 3, 3) };
            tlp.Controls.Add(_chkAuto, 0, 4); tlp.SetColumnSpan(_chkAuto, 2);

            // значения по умолчанию для новых записей расписания
            var lblDef = new Label { Text = "Новые записи расписания:", AutoSize = true, Font = new Font("Segoe UI", 9.5f, FontStyle.Bold), Margin = new Padding(3, 12, 3, 2) };
            tlp.Controls.Add(lblDef, 0, 5); tlp.SetColumnSpan(lblDef, 2);
            var flowDef = new FlowLayoutPanel { AutoSize = true, WrapContents = true, Margin = new Padding(3, 2, 3, 2) };
            _chkDefFull = new CheckBox { Text = "окно во весь экран;", Checked = s.DefaultFullScreen, AutoSize = true, Margin = new Padding(3, 6, 10, 3) };
            flowDef.Controls.Add(_chkDefFull);
            flowDef.Controls.Add(new Label { Text = "блокировка кнопки «Я ПЕРЕКЛЮЧИЛ», сек:", AutoSize = true, Padding = new Padding(0, 8, 4, 0) });
            _numDefLock = new NumericUpDown { Minimum = 0, Maximum = 3600, Value = Math.Min(3600, Math.Max(0, s.DefaultLockSeconds)), Width = 80, Margin = new Padding(3, 4, 3, 3) };
            flowDef.Controls.Add(_numDefLock);
            tlp.Controls.Add(flowDef, 0, 6); tlp.SetColumnSpan(flowDef, 2);

            var flow = new FlowLayoutPanel { Dock = DockStyle.Bottom, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(0, 0, 12, 12), WrapContents = false };
            var ok = new Button { Text = "OK", DialogResult = DialogResult.OK, Width = 90 };
            var cancel = new Button { Text = "Отмена", DialogResult = DialogResult.Cancel, Width = 90 };
            flow.Controls.Add(ok); flow.Controls.Add(cancel);
            Controls.Add(tlp); Controls.Add(flow);
            AcceptButton = ok; CancelButton = cancel;
            ok.Click += delegate
            {
                if (_txtSecret.Text.Trim().Length == 0)
                {
                    MessageBox.Show(this, "Секрет не может быть пустым: он должен совпадать с секретом агентов.", "Настройки", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    DialogResult = System.Windows.Forms.DialogResult.None;
                    return;
                }
                Result = s.Copy();
                Result.Port = (int)_numPort.Value;
                Result.Secret = _txtSecret.Text.Trim();
                Result.CheckIntervalSeconds = (int)_numInterval.Value;
                Result.CloseToTray = _chkTray.Checked;
                Result.AutoStart = _chkAuto.Checked;
                Result.DefaultFullScreen = _chkDefFull.Checked;
                Result.DefaultLockSeconds = (int)_numDefLock.Value;
            };
        }

        static void AddRow(TableLayoutPanel t, int row, string labelText, Control c)
        {
            var l = new Label { Text = labelText, AutoSize = true, Anchor = AnchorStyles.Left, Padding = new Padding(0, 8, 12, 0) };
            t.Controls.Add(l, 0, row);
            c.Anchor = AnchorStyles.Left;
            t.Controls.Add(c, 1, row);
        }
    }
    // ==================================================================
    //  Главное окно
    // ==================================================================
    class MainForm : Form
    {
        Settings _settings;
        Schedule _schedule;
        NotifyIcon _tray;
        System.Windows.Forms.Timer _timer;
        bool _exiting, _loadingList, _selecting, _dirty, _suspend, _balloonShown, _editorReady;
        bool _editorNeedsApply = true;
        int _sentOk, _sentFail, _prevTab = 0;
        ScheduleItem _current;
        string _bodyHtml = "";

        ListView _lv;
        Label _lblCount, _lblSaved;
        Panel _right;
        TextBox _txtTitle, _txtComputers, _code;
        ComboBox _cmbKind;
        DateTimePicker _dtpOnce, _dtpTime;
        CheckBox[] _dayBoxes;
        FlowLayoutPanel _daysPanel;
        NumericUpDown _numAutoclose, _numLock;
        CheckBox _chkFullScreen;
        Label _lblPrevHint, _lblLockTitle;
        TabControl _tabs;
        WebBrowser _editor, _preview;
        ToolStripStatusLabel _slNext, _slPort, _slSent;

        bool _openSettingsOnStart;

        public MainForm() : this(false) { }

        public MainForm(bool openSettings)
        {
            _openSettingsOnStart = openSettings;
            _settings = Settings.Load();
            _schedule = Schedule.Load();
            Text = Program.AppName + " " + Program.Version;
            Icon = Icons.App;
            StartPosition = FormStartPosition.CenterScreen;
            MinimumSize = new Size(1150, 720);
            Size = new Size(1320, 860);
            Font = new Font("Segoe UI", 9.5f);
            BuildUi();
            AutoScaleDimensions = new SizeF(96f, 96f);
            AutoScaleMode = AutoScaleMode.Dpi;
            PerformAutoScale();

            _tray = MakeTray();
            RefreshList();
            UpdateNextRunStatus();
            _slPort.Text = "Порт: " + _settings.Port;
            _timer = new System.Windows.Forms.Timer();
            _timer.Interval = Math.Max(5, _settings.CheckIntervalSeconds) * 1000;
            _timer.Tick += delegate { SchedulerTick(); };
            _timer.Start();

            Load += delegate { if (_schedule.Items.Count > 0) SelectItem(_schedule.Items[0], true); if (_openSettingsOnStart) BeginInvoke((MethodInvoker)delegate { ShowSettings(); }); };
            FormClosing += OnFormClosing;
            FormClosed += delegate { _tray.Dispose(); };
            Resize += OnResize;
            Log.Info("Программа запущена (порт " + _settings.Port + ", проверка расписания каждые " + _settings.CheckIntervalSeconds + " с)");
        }

        static Label L(string text) { return new Label { Text = text, AutoSize = true, Padding = new Padding(0, 7, 4, 0) }; }
        static ToolStripLabel Lbl(string text) { return new ToolStripLabel(text) { Margin = new Padding(8, 0, 4, 0) }; }
        static ToolStripButton T(string text, string tip, EventHandler onClick) { return new ToolStripButton(text, null, onClick) { DisplayStyle = ToolStripItemDisplayStyle.Text, ToolTipText = tip }; }
        static ToolStripMenuItem MI(string text, Keys keys, EventHandler onClick) { var mi = new ToolStripMenuItem(text, null, onClick); mi.ShortcutKeys = keys; return mi; }

        void BuildUi()
        {
            _suspend = true;

            // ===== правая часть: редактор записи =====
            _right = new Panel { Dock = DockStyle.Fill, Padding = new Padding(8, 2, 8, 4) };
            var tlp = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 5 };
            tlp.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            tlp.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            tlp.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            tlp.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            tlp.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            tlp.RowStyles.Add(new RowStyle(SizeType.AutoSize));

            // --- строка 0: название ---
            var rowTitle = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = false, Padding = new Padding(0, 2, 0, 0) };
            rowTitle.Controls.Add(L("Название записи:"));
            _txtTitle = new TextBox { Width = 420 };
            _txtTitle.TextChanged += delegate { MarkDirty(); };
            rowTitle.Controls.Add(_txtTitle);
            tlp.Controls.Add(rowTitle, 0, 0);

            // --- строка 1: когда показывать ---
            var grpSched = new GroupBox { Text = "Когда показывать", AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Dock = DockStyle.Top, Padding = new Padding(8, 4, 8, 8), Margin = new Padding(3, 6, 3, 3) };
            var flowSched = new FlowLayoutPanel { AutoSize = true, Dock = DockStyle.Top, WrapContents = true };
            flowSched.Controls.Add(L("Тип:"));
            _cmbKind = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 130, Margin = new Padding(3, 4, 3, 3) };
            _cmbKind.Items.AddRange(ScheduleItem.KindNames);
            _cmbKind.SelectedIndex = 1;
            _cmbKind.SelectedIndexChanged += delegate { UpdateKindVisibility(); MarkDirty(); };
            flowSched.Controls.Add(_cmbKind);
            _dtpOnce = new DateTimePicker { Format = DateTimePickerFormat.Custom, CustomFormat = "dd.MM.yyyy HH:mm", Width = 150, Margin = new Padding(3, 4, 3, 3) };
            _dtpOnce.ValueChanged += delegate { MarkDirty(); };
            flowSched.Controls.Add(_dtpOnce);
            _dtpTime = new DateTimePicker { Format = DateTimePickerFormat.Custom, CustomFormat = "HH:mm", ShowUpDown = true, Width = 78, Margin = new Padding(3, 4, 3, 3) };
            _dtpTime.Value = DateTime.Today.AddHours(9);
            _dtpTime.ValueChanged += delegate { MarkDirty(); };
            flowSched.Controls.Add(_dtpTime);
            _daysPanel = new FlowLayoutPanel { AutoSize = true, WrapContents = false };
            _dayBoxes = new CheckBox[7];
            for (int i = 0; i < 7; i++)
            {
                CheckBox cb = new CheckBox { Text = ScheduleItem.DayNames[i], AutoSize = true, Margin = new Padding(3, 8, 3, 3), Tag = i };
                cb.CheckedChanged += delegate { MarkDirty(); };
                _dayBoxes[i] = cb;
                _daysPanel.Controls.Add(cb);
            }
            flowSched.Controls.Add(_daysPanel);
            flowSched.SetFlowBreak(_daysPanel, true);
            flowSched.Controls.Add(L("Автозакрытие окна через, сек (0 — только кнопкой):"));
            _numAutoclose = new NumericUpDown { Minimum = 0, Maximum = 86400, Width = 80, Margin = new Padding(3, 4, 3, 3) };
            _numAutoclose.ValueChanged += delegate { MarkDirty(); };
            flowSched.Controls.Add(_numAutoclose);
            flowSched.Controls.Add(L("Окно во весь экран:"));
            _chkFullScreen = new CheckBox { Text = "да", AutoSize = true, Margin = new Padding(3, 8, 12, 3) };
            _chkFullScreen.CheckedChanged += delegate { MarkDirty(); UpdatePreviewHint(); };
            flowSched.Controls.Add(_chkFullScreen);
            _lblLockTitle = L("Блокировать кнопку «Я ПЕРЕКЛЮЧИЛ», сек (0 — можно нажать сразу; по умолчанию " + _settings.DefaultLockSeconds + "):");
            flowSched.Controls.Add(_lblLockTitle);
            _numLock = new NumericUpDown { Minimum = 0, Maximum = 3600, Width = 80, Margin = new Padding(3, 4, 3, 3) };
            _numLock.ValueChanged += delegate { MarkDirty(); UpdatePreviewHint(); };
            flowSched.Controls.Add(_numLock);
            grpSched.Controls.Add(flowSched);
            tlp.Controls.Add(grpSched, 0, 1);

            // --- строка 2: получатели ---
            var grpPcs = new GroupBox { Text = "Где показывать: ПК с установленным агентом (IP или имя, по одному в строке)", AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Dock = DockStyle.Top, Padding = new Padding(8, 4, 8, 8), Margin = new Padding(3, 6, 3, 3) };
            _txtComputers = new TextBox { Multiline = true, ScrollBars = ScrollBars.Vertical, Height = 50, Width = 680, Location = new Point(8, 20) };
            _txtComputers.TextChanged += delegate { MarkDirty(); };
            grpPcs.Controls.Add(_txtComputers);
            tlp.Controls.Add(grpPcs, 0, 2);

            // --- строка 3: сообщение ---
            var grpMsg = new GroupBox { Text = "Сообщение (HTML): редактор, код и предпросмотр", Dock = DockStyle.Fill, Padding = new Padding(8, 4, 8, 6), Margin = new Padding(3, 6, 3, 3) };
            _tabs = new TabControl { Dock = DockStyle.Fill };
            TabPage tpEdit = new TabPage("Визуальный редактор"), tpCode = new TabPage("HTML-код"), tpPrev = new TabPage("Просмотр");
            _editor = new WebBrowser { Dock = DockStyle.Fill, ScriptErrorsSuppressed = true, AllowWebBrowserDrop = false, IsWebBrowserContextMenuEnabled = false, WebBrowserShortcutsEnabled = false };
            _editor.DocumentCompleted += OnEditorDocumentCompleted;
            // AllowNavigation=false блокировал бы КАЖДОЕ следующее обновление документа (предпросмотр показывал старый текст);
            // вместо этого переход по ссылкам блокируем выборочно:
            _editor.Navigating += BlockLinks;
            tpEdit.Controls.Add(_editor);
            _code = new TextBox { Dock = DockStyle.Fill, Multiline = true, ScrollBars = ScrollBars.Both, WordWrap = false, Font = new Font("Consolas", 10f) };
            _code.TextChanged += delegate { MarkDirty(); };
            tpCode.Controls.Add(_code);
            _preview = new WebBrowser { Dock = DockStyle.Fill, ScriptErrorsSuppressed = true, AllowWebBrowserDrop = false, IsWebBrowserContextMenuEnabled = false, ScrollBarsEnabled = true, WebBrowserShortcutsEnabled = false };
            _preview.Navigating += BlockLinks;
            tpPrev.Controls.Add(_preview);
            _lblPrevHint = new Label { Dock = DockStyle.Top, Height = 22, Text = "  Так сообщение будет выглядеть на экране получателя:", BackColor = Color.FromArgb(235, 235, 235) };
            tpPrev.Controls.Add(_lblPrevHint);
            _tabs.TabPages.AddRange(new TabPage[] { tpEdit, tpCode, tpPrev });
            _tabs.SelectedIndexChanged += OnTabChanged;
            grpMsg.Controls.Add(_tabs);
            grpMsg.Controls.Add(BuildToolbar());
            tlp.Controls.Add(grpMsg, 0, 3);

            // --- строка 4: кнопки ---
            var rowBtn = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = false, Padding = new Padding(0, 8, 0, 0) };
            var btnSave = new Button { Text = "Сохранить  (Ctrl+S)", AutoSize = true, Padding = new Padding(6, 2, 6, 2) };
            btnSave.Click += delegate { SaveCurrent(true); };
            var btnSend = new Button { Text = "Отправить сейчас  (F5)", AutoSize = true, Padding = new Padding(6, 2, 6, 2) };
            btnSend.Click += delegate { SendNow(false); };
            var btnLocal = new Button { Text = "Показать на этом ПК  (F6)", AutoSize = true, Padding = new Padding(6, 2, 6, 2) };
            btnLocal.Click += delegate { SendNow(true); };
            _lblSaved = new Label { Text = "", AutoSize = true, ForeColor = Color.DimGray, Padding = new Padding(12, 8, 0, 0) };
            rowBtn.Controls.Add(btnSave); rowBtn.Controls.Add(btnSend); rowBtn.Controls.Add(btnLocal); rowBtn.Controls.Add(_lblSaved);
            tlp.Controls.Add(rowBtn, 0, 4);
            _right.Controls.Add(tlp);

            // ===== левая часть: список записей =====
            var left = new Panel { Dock = DockStyle.Left, Width = 600, Padding = new Padding(6, 2, 4, 4) };
            _lv = new ListView { Dock = DockStyle.Fill, View = View.Details, CheckBoxes = true, FullRowSelect = true, HideSelection = false, MultiSelect = false, BorderStyle = BorderStyle.FixedSingle, ShowItemToolTips = true };
            _lv.Columns.Add("", 32); _lv.Columns.Add("Название", 150); _lv.Columns.Add("Расписание", 170); _lv.Columns.Add("ПК", 110); _lv.Columns.Add("След. запуск", 100);
            _lv.ItemChecked += OnItemChecked;
            _lv.SelectedIndexChanged += OnSelectedChanged;
            _lblCount = new Label { Dock = DockStyle.Bottom, Height = 22, Text = "", Padding = new Padding(2, 4, 0, 0), ForeColor = Color.DimGray };
            left.Controls.Add(_lv);
            left.Controls.Add(_lblCount);
            left.Controls.Add(new Label { Dock = DockStyle.Top, Height = 22, Text = "Записи расписания (галочка слева = запись включена):", Padding = new Padding(2, 4, 0, 0) });

            // ===== меню и строка состояния =====
            var menu = new MenuStrip();
            var mMsg = new ToolStripMenuItem("Сообщение");
            mMsg.DropDownItems.Add(MI("Добавить запись", Keys.Insert, delegate { AddItem(); }));
            mMsg.DropDownItems.Add(MI("Дублировать запись", Keys.Control | Keys.D, delegate { DuplicateItem(); }));
            mMsg.DropDownItems.Add(MI("Удалить запись", Keys.Delete, delegate { DeleteItem(); }));
            mMsg.DropDownItems.Add(new ToolStripSeparator());
            mMsg.DropDownItems.Add(MI("Сохранить", Keys.Control | Keys.S, delegate { SaveCurrent(true); }));
            mMsg.DropDownItems.Add(MI("Отправить сейчас", Keys.F5, delegate { SendNow(false); }));
            mMsg.DropDownItems.Add(MI("Показать на этом ПК", Keys.F6, delegate { SendNow(true); }));
            var mSvc = new ToolStripMenuItem("Сервис");
            mSvc.DropDownItems.Add(MI("Настройки…", Keys.None, delegate { ShowSettings(); }));
            mSvc.DropDownItems.Add(MI("Журнал", Keys.None, delegate { OpenLog(); }));
            mSvc.DropDownItems.Add(new ToolStripSeparator());
            mSvc.DropDownItems.Add(MI("Свернуть в трей", Keys.None, delegate { HideToTray(true); }));
            var mHelp = new ToolStripMenuItem("?");
            mHelp.DropDownItems.Add(MI("О программе", Keys.None, delegate { ShowAbout(); }));
            menu.Items.AddRange(new ToolStripItem[] { mMsg, mSvc, mHelp });
            MainMenuStrip = menu;

            var status = new StatusStrip();
            _slNext = new ToolStripStatusLabel("След. запуск: —") { Spring = true, TextAlign = ContentAlignment.MiddleLeft };
            _slSent = new ToolStripStatusLabel("Отправлено: 0 (ошибок: 0)");
            _slPort = new ToolStripStatusLabel("Порт: 8765");
            status.Items.AddRange(new ToolStripItem[] { _slNext, _slSent, _slPort });

            // порядок добавления важен: докинг идёт с конца списка
            Controls.Add(_right);   // Fill
            Controls.Add(left);      // Left
            Controls.Add(status);    // Bottom
            Controls.Add(menu);      // Top

            _suspend = false;
        }
        ToolStrip BuildToolbar()
        {
            var ts = new ToolStrip { GripStyle = ToolStripGripStyle.Hidden, RenderMode = ToolStripRenderMode.System, Dock = DockStyle.Top, ImageScalingSize = new Size(18, 18), ShowItemToolTips = true };
            ts.Items.Add(T("Ж", "Жирный", delegate { Cmd("bold", null); }));
            ts.Items.Add(T("К", "Курсив", delegate { Cmd("italic", null); }));
            ts.Items.Add(T("П", "Подчёркнутый", delegate { Cmd("underline", null); }));
            ts.Items.Add(T("З", "Зачёркнутый", delegate { Cmd("strikeThrough", null); }));
            ts.Items.Add(new ToolStripSeparator());
            ts.Items.Add(Lbl("Стиль:"));
            ToolStripComboBox cmbStyle = new ToolStripComboBox { DropDownStyle = ComboBoxStyle.DropDownList, AutoSize = true };
            cmbStyle.Items.AddRange(new object[] { "Абзац", "Заголовок", "Подзаголовок" });
            cmbStyle.SelectedIndex = 0;
            cmbStyle.SelectedIndexChanged += delegate
            {
                if (_suspend || cmbStyle.SelectedIndex < 0) return;
                Cmd("formatBlock", new string[] { "<p>", "<h1>", "<h2>" }[cmbStyle.SelectedIndex]);
            };
            ts.Items.Add(cmbStyle);
            ts.Items.Add(Lbl("Размер:"));
            ToolStripComboBox cmbSize = new ToolStripComboBox { DropDownStyle = ComboBoxStyle.DropDownList, AutoSize = true };
            cmbSize.Items.AddRange(new object[] { "Мелкий", "Обычный", "Крупный", "Большой", "Очень большой", "Огромный" });
            cmbSize.SelectedIndex = 1;
            cmbSize.SelectedIndexChanged += delegate
            {
                if (_suspend || cmbSize.SelectedIndex < 0) return;
                Cmd("fontSize", new int[] { 2, 3, 4, 5, 6, 7 }[cmbSize.SelectedIndex].ToString(CultureInfo.InvariantCulture));
            };
            ts.Items.Add(cmbSize);
            ts.Items.Add(new ToolStripSeparator());
            ts.Items.Add(T("Цвет текста…", "Цвет выделенного текста", delegate { ApplyColor("foreColor"); }));
            ts.Items.Add(T("Выделение…", "Выделение текста цветом (фон)", delegate { ApplyColor("backColor"); }));
            ts.Items.Add(new ToolStripSeparator());
            ts.Items.Add(T("Влево", "Выравнивание по левому краю", delegate { Cmd("justifyLeft", null); }));
            ts.Items.Add(T("По центру", "Выравнивание по центру", delegate { Cmd("justifyCenter", null); }));
            ts.Items.Add(T("Вправо", "Выравнивание по правому краю", delegate { Cmd("justifyRight", null); }));
            ts.Items.Add(new ToolStripSeparator());
            ts.Items.Add(T("• Список", "Маркированный список", delegate { Cmd("insertUnorderedList", null); }));
            ts.Items.Add(T("1. Список", "Нумерованный список", delegate { Cmd("insertOrderedList", null); }));
            ts.Items.Add(new ToolStripSeparator());
            ts.Items.Add(T("Эмодзи…", "Вставить эмодзи", delegate { InsertEmoji(); }));
            ts.Items.Add(T("Картинка…", "Вставить картинку из файла (встраивается в сообщение)", delegate { InsertImage(); }));
            ts.Items.Add(T("Из файла…", "Загрузить текст сообщения из HTML-файла (целый документ или фрагмент)", delegate { LoadFromHtmlFile(); }));;
            ts.Items.Add(T("Очистить формат", "Убрать оформление с выделенного текста", delegate { Cmd("removeFormat", null); }));
            ts.Items.Add(new ToolStripSeparator());
            ts.Items.Add(T("Отменить", "Отменить действие", delegate { Cmd("undo", null); }));
            ts.Items.Add(T("Вернуть", "Вернуть отменённое", delegate { Cmd("redo", null); }));
            return ts;
        }

        static void BlockLinks(object sender, WebBrowserNavigatingEventArgs e)
        {
            if (e.Url == null || e.Url.AbsoluteUri != "about:blank") e.Cancel = true;
        }

        // ---------- HTML-редактор ----------
        void OnEditorDocumentCompleted(object sender, WebBrowserDocumentCompletedEventArgs e)
        {
            if (_editor.ReadyState != WebBrowserReadyState.Complete) return;
            _editorReady = true;
            if (_editorNeedsApply) ApplyToEditor();
        }

        void ApplyToEditor()
        {
            _editorNeedsApply = false;
            if (!_editorReady)
            {
                _editor.CreateControl();
                _editor.DocumentText = Html.BuildDoc(_bodyHtml, "#ffffff", "#111111", "20px", "left", "14px", true);
                return;
            }
            try { HtmlElement el = _editor.Document.GetElementById("msg"); if (el != null) el.InnerHtml = _bodyHtml; } catch { }
            _editor.Focus();
        }

        void PullFromEditor()
        {
            if (!_editorReady) return;
            try { HtmlElement el = _editor.Document.GetElementById("msg"); if (el != null) _bodyHtml = el.InnerHtml; } catch { }
        }

        void OnTabChanged(object sender, EventArgs e)
        {
            int from = _prevTab, to = _tabs.SelectedIndex;
            if (from == to) return;
            _prevTab = to;
            if (!_suspend) { if (from == 0) PullFromEditor(); else if (from == 1) _bodyHtml = _code.Text; }   // при программном переключении (загрузка записи) содержимое не перезаписывается
            _suspend = true;
            if (to == 0) ApplyToEditor();
            else if (to == 1) { _code.Text = Html.Pretty(_bodyHtml); _code.Select(0, 0); }
            else if (to == 2) { UpdatePreviewHint(); _preview.CreateControl(); _preview.DocumentText = Html.BuildDoc(_bodyHtml); }
            _suspend = false;
        }

        void Cmd(string cmd, object value)
        {
            if (_tabs.SelectedIndex != 0) _tabs.SelectedIndex = 0;
            if (!_editorReady) return;
            _editor.Focus();
            try { _editor.Document.ExecCommand(cmd, false, value); }
            catch (Exception)
            {
                string s = value as string;
                if (cmd == "formatBlock" && s != null && s.StartsWith("<")) _editor.Document.ExecCommand(cmd, false, s.Trim('<', '>'));
            }
            MarkDirty();
        }

        void ApplyColor(string cmd)
        {
            using (ColorDialog dlg = new ColorDialog { FullOpen = true, AnyColor = true, SolidColorOnly = true, Color = Color.Gold })
            {
                if (dlg.ShowDialog(this) != DialogResult.OK) return;
                Cmd(cmd, string.Format("#{0:X2}{1:X2}{2:X2}", dlg.Color.R, dlg.Color.G, dlg.Color.B));
            }
        }

        void InsertEmoji()
        {
            string e = EmojiForm.Pick(this);
            if (e != null) Cmd("insertHTML", Html.Escape(e));
        }

        void InsertImage()
        {
            using (OpenFileDialog dlg = new OpenFileDialog { Title = "Вставить картинку", Filter = "Картинки|*.png;*.jpg;*.jpeg;*.bmp;*.gif|Все файлы|*.*" })
            {
                if (dlg.ShowDialog(this) != DialogResult.OK) return;
                try
                {
                    string uri = Html.ImageToDataUri(dlg.FileName, 900);
                    if (uri.Length > 4000000)
                    {
                        MessageBox.Show(this, "Картинка слишком большая (" + (uri.Length / 1024) + " КБ после сжатия). Выберите файл меньше.", "Картинка", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        return;
                    }
                    Cmd("insertHTML", "<img src=\"" + uri + "\">");
                }
                catch (Exception ex) { MessageBox.Show(this, "Не удалось вставить картинку: " + ex.Message, "Картинка", MessageBoxButtons.OK, MessageBoxIcon.Error); }
            }
        }

        // сообщение из HTML-файла: целый документ показывается агентом как самостоятельная страница
        void LoadFromHtmlFile()
        {
            if (_current == null) return;
            using (OpenFileDialog dlg = new OpenFileDialog { Title = "Загрузить текст сообщения из HTML-файла", Filter = "HTML и текст|*.html;*.htm;*.txt|Все файлы|*.*" })
            {
                if (dlg.ShowDialog(this) != DialogResult.OK) return;
                try
                {
                    byte[] bytes = File.ReadAllBytes(dlg.FileName);
                    string text;
                    try { text = new UTF8Encoding(false, true).GetString(bytes); }
                    catch (DecoderFallbackException) { text = Encoding.GetEncoding(1251).GetString(bytes); }   // файл в Windows-1251
                    if (text.Trim().Length == 0) { MessageBox.Show(this, "Файл пуст.", "Загрузка из файла", MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
                    if (text.Length > 5000000) { MessageBox.Show(this, "Файл слишком большой (" + (text.Length / 1024) + " КБ).", "Загрузка из файла", MessageBoxButtons.OK, MessageBoxIcon.Warning); return; }
                    _suspend = true;
                    _bodyHtml = text.Trim();
                    _editorNeedsApply = true;
                    if (Html.IsDocument(_bodyHtml) && _tabs.SelectedIndex != 1) _tabs.SelectedIndex = 1;
                    if (_tabs.SelectedIndex == 1) _code.Text = Html.Pretty(_bodyHtml);
                    else if (_tabs.SelectedIndex == 0) ApplyToEditor(); else { _preview.CreateControl(); _preview.DocumentText = Html.BuildDoc(_bodyHtml); }
                    _suspend = false;
                    MarkDirty();
                    _lblSaved.Text = "загружено из файла: " + Path.GetFileName(dlg.FileName) + " • не забудьте сохранить";
                    Log.Info("Текст сообщения загружен из файла " + dlg.FileName);
                }
                catch (Exception ex) { MessageBox.Show(this, "Не удалось прочитать файл: " + ex.Message, "Загрузка из файла", MessageBoxButtons.OK, MessageBoxIcon.Error); }
            }
        }

        // подпись над предпросмотром: как поведёт себя окно у получателя
        void UpdatePreviewHint()
        {
            if (_lblPrevHint == null || _chkFullScreen == null || _numLock == null || _numAutoclose == null) return;
            string mode = _chkFullScreen.Checked ? "во весь экран" : "обычное окно";
            string lockText = _numLock.Value > 0 ? "кнопка «Я ПЕРЕКЛЮЧИЛ» станет активной через " + (int)_numLock.Value + " с" : "кнопка «Я ПЕРЕКЛЮЧИЛ» активна сразу";
            string auto = _numAutoclose.Value > 0 ? ", автозакрытие через " + (int)_numAutoclose.Value + " с" : "";
            _lblPrevHint.Text = "  Окно: " + mode + " • " + lockText + auto + " • так сообщение будет выглядеть на экране получателя:";
        }

        void MarkDirty() { if (_suspend) return; if (!_dirty) { _dirty = true; UpdateSavedLabel(); } }

        void UpdateSavedLabel()
        {
            _lblSaved.Text = _dirty ? "• есть несохранённые изменения" : "все изменения сохранены";
            _lblSaved.ForeColor = _dirty ? Color.Firebrick : Color.DimGray;
            Text = Program.AppName + " " + Program.Version + (_current == null ? "" : " — " + _current.Title) + (_dirty ? " *" : "");
        }
        // ---------- список записей ----------
        void RefreshList()
        {
            if (!_lv.IsHandleCreated) { IntPtr force = _lv.Handle; }   // иначе события ItemChecked срабатывают позже заполнения
            _loadingList = true;
            _lv.BeginUpdate();
            _lv.Items.Clear();
            foreach (ScheduleItem it in _schedule.Items)
            {
                string pcs = string.Join(", ", it.Computers.ToArray());
                string next = it.NextRun.HasValue ? it.NextRun.Value.ToString("dd.MM HH:mm") : "—";
                ListViewItem lvi = new ListViewItem(new string[] { "", it.Title, it.DescribeSchedule(), pcs, next });
                lvi.Tag = it;
                lvi.Checked = it.Enabled;
                lvi.ToolTipText = it.Title + "\n" + it.DescribeSchedule() + "\nПК: " + pcs + (it.Autoclose > 0 ? "\nАвтозакрытие: " + it.Autoclose + " с" : "") + (it.LastRun.HasValue ? "\nПоследняя отправка: " + it.LastRun.Value.ToString("dd.MM.yyyy HH:mm") : "");
                _lv.Items.Add(lvi);
            }
            _lv.EndUpdate();
            _loadingList = false;
            int on = 0;
            foreach (ScheduleItem it in _schedule.Items) if (it.Enabled) on++;
            _lblCount.Text = "Записей: " + _schedule.Items.Count + "   Включено: " + on;
            if (_current != null)
                foreach (ListViewItem lvi in _lv.Items) if (ReferenceEquals(lvi.Tag, _current)) { lvi.Selected = true; lvi.Focused = true; }
        }

        void OnSelectedChanged(object sender, EventArgs e)
        {
            if (_loadingList || _selecting) return;
            ScheduleItem it = _lv.SelectedItems.Count > 0 ? _lv.SelectedItems[0].Tag as ScheduleItem : null;
            if (it == _current) return;
            if (it == null) return;
            if (_dirty && !ConfirmDiscard()) { ReselectCurrent(); return; }
            LoadItem(it);
        }

        void ReselectCurrent()
        {
            _selecting = true;
            foreach (ListViewItem lvi in _lv.Items) lvi.Selected = ReferenceEquals(lvi.Tag, _current);
            _selecting = false;
        }

        void SelectItem(ScheduleItem it, bool focus)
        {
            _selecting = true;
            foreach (ListViewItem lvi in _lv.Items) lvi.Selected = ReferenceEquals(lvi.Tag, it);
            _selecting = false;
            LoadItem(it);
            if (focus) _lv.Focus();
        }

        void OnItemChecked(object sender, ItemCheckedEventArgs e)
        {
            if (_loadingList) return;
            ScheduleItem it = e.Item.Tag as ScheduleItem;
            if (it == null) return;
            if (it.Enabled == e.Item.Checked) return;   // событие при начальном заполнении списка
            it.Enabled = e.Item.Checked;
            it.NextRun = it.Enabled ? it.ComputeNextRun(DateTime.Now) : null;
            _schedule.Save();
            Log.Info("Запись '" + it.Title + "' " + (it.Enabled ? "включена" : "выключена"));
            RefreshList();
            UpdateNextRunStatus();
        }

        // ---------- редактирование записи ----------
        void UpdateKindVisibility()
        {
            int k = _cmbKind.SelectedIndex;
            _dtpOnce.Visible = (k == 0);
            _dtpTime.Visible = (k != 0);
            _daysPanel.Visible = (k == 2);
        }

        void LoadItem(ScheduleItem it)
        {
            _current = it;
            _right.Enabled = true;
            _suspend = true;
            _txtTitle.Text = it.Title;
            _cmbKind.SelectedIndex = (int)it.Kind;
            _dtpOnce.Value = it.RunAt;
            DateTime t;
            if (!DateTime.TryParseExact(it.Time, new string[] { "H:mm", "HH:mm" }, CultureInfo.InvariantCulture, DateTimeStyles.None, out t)) t = DateTime.Today.AddHours(9);
            _dtpTime.Value = DateTime.Today.Add(t.TimeOfDay);
            for (int i = 0; i < 7; i++) _dayBoxes[i].Checked = it.Days.Contains(i);
            _txtComputers.Text = string.Join(Environment.NewLine, it.Computers.ToArray());
            _numAutoclose.Value = Math.Min(_numAutoclose.Maximum, Math.Max(0, it.Autoclose));
            _chkFullScreen.Checked = it.FullScreen;
            _numLock.Value = Math.Min(_numLock.Maximum, Math.Max(0, it.LockSeconds));
            _bodyHtml = it.Html;
            _editorNeedsApply = true;
            if (Html.IsDocument(_bodyHtml) && _tabs.SelectedIndex == 0) _tabs.SelectedIndex = 1;   // документ с собственными стилями правится на вкладке «HTML-код»
            if (_tabs.SelectedIndex == 0) ApplyToEditor();
            else if (_tabs.SelectedIndex == 1) { _code.Text = Html.Pretty(_bodyHtml); _code.Select(0, 0); }
            else if (_tabs.SelectedIndex == 2) { _preview.CreateControl(); _preview.DocumentText = Html.BuildDoc(_bodyHtml); }
            UpdateKindVisibility();
            UpdatePreviewHint();
            _suspend = false;
            _dirty = false;
            UpdateSavedLabel();
        }

        void ClearEditor()
        {
            _current = null;
            _right.Enabled = false;
            _suspend = true;
            _txtTitle.Text = ""; _txtComputers.Text = ""; _bodyHtml = ""; _code.Text = "";
            _editorNeedsApply = true;
            if (_tabs.SelectedIndex == 0) ApplyToEditor(); else if (_tabs.SelectedIndex == 2) { _preview.CreateControl(); _preview.DocumentText = Html.BuildDoc(""); }
            _suspend = false;
            _dirty = false;
            UpdateSavedLabel();
        }

        static List<string> ParseComputers(string text)
        {
            var r = new List<string>();
            foreach (string part in (text ?? "").Split(new char[] { '\r', '\n', ';', ',' }, StringSplitOptions.RemoveEmptyEntries))
            {
                string s = part.Trim();
                if (s.Length > 0 && !r.Contains(s)) r.Add(s);
            }
            return r;
        }

        bool SaveCurrent(bool notify)
        {
            if (_current == null) return false;
            string title = _txtTitle.Text.Trim();
            if (title.Length == 0) { MessageBox.Show(this, "Введите название записи.", "Сохранение", MessageBoxButtons.OK, MessageBoxIcon.Warning); _txtTitle.Focus(); return false; }
            List<string> pcs = ParseComputers(_txtComputers.Text);
            if (pcs.Count == 0) { MessageBox.Show(this, "Укажите хотя бы один ПК-получатель (IP-адрес или имя).", "Сохранение", MessageBoxButtons.OK, MessageBoxIcon.Warning); _txtComputers.Focus(); return false; }
            bool weekly = _cmbKind.SelectedIndex == 2;
            if (weekly && Array.FindIndex(_dayBoxes, delegate(CheckBox c) { return c.Checked; }) < 0)
            {
                MessageBox.Show(this, "Для еженедельного расписания выберите хотя бы один день недели.", "Сохранение", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return false;
            }
            if (_cmbKind.SelectedIndex == 0 && _dtpOnce.Value <= DateTime.Now)
            {
                DialogResult r = MessageBox.Show(this, "Указанное время уже прошло — запись не сработает, пока не поменять время.\nВсё равно сохранить?", "Сохранение", MessageBoxButtons.YesNo, MessageBoxIcon.Warning);
                if (r == DialogResult.No) return false;
            }
            if (_tabs.SelectedIndex == 0) PullFromEditor(); else if (_tabs.SelectedIndex == 1) _bodyHtml = _code.Text;
            _bodyHtml = (_bodyHtml ?? "").Trim();
            if (_bodyHtml.Length == 0) { MessageBox.Show(this, "Текст сообщения пуст.", "Сохранение", MessageBoxButtons.OK, MessageBoxIcon.Warning); return false; }
            if (_bodyHtml.Length > 5000000) { MessageBox.Show(this, "Сообщение слишком большое (" + (_bodyHtml.Length / 1024) + " КБ) — уменьшите или уберите картинки.", "Сохранение", MessageBoxButtons.OK, MessageBoxIcon.Warning); return false; }
            _suspend = true;
            _current.Title = title;
            _current.Kind = (ScheduleKind)_cmbKind.SelectedIndex;
            _current.RunAt = _dtpOnce.Value;   // секунды сохраняются (в пикере отображаются только часы и минуты)
            _current.Time = _dtpTime.Value.ToString("HH:mm");
            _current.Days = new List<int>();
            for (int i = 0; i < 7; i++) if (_dayBoxes[i].Checked) _current.Days.Add(i);
            _current.Computers = pcs;
            _current.Html = _bodyHtml;
            _current.Autoclose = (int)_numAutoclose.Value;
            _current.FullScreen = _chkFullScreen.Checked;
            _current.LockSeconds = (int)_numLock.Value;
            _current.NextRun = _current.Enabled ? _current.ComputeNextRun(DateTime.Now) : null;
            _suspend = false;
            _schedule.Save();
            _dirty = false;
            RefreshList();
            UpdateNextRunStatus();
            UpdateSavedLabel();
            Log.Info("Сохранена запись '" + title + "' (" + _current.DescribeSchedule() + ", ПК: " + string.Join(", ", pcs.ToArray()) + ")");
            if (notify) _lblSaved.Text = "сохранено в " + DateTime.Now.ToString("HH:mm:ss");
            return true;
        }
        bool ConfirmDiscard()
        {
            DialogResult r = MessageBox.Show(this, "В записи «" + (_current == null ? "" : _current.Title) + "» есть несохранённые изменения.\nСохранить их?", Program.AppName, MessageBoxButtons.YesNoCancel, MessageBoxIcon.Question);
            if (r == DialogResult.Yes) return SaveCurrent(false);
            return r == DialogResult.No;
        }

        void AddItem()
        {
            if (_dirty && !ConfirmDiscard()) return;
            ScheduleItem it = new ScheduleItem();
            it.FullScreen = _settings.DefaultFullScreen;
            it.LockSeconds = _settings.DefaultLockSeconds;
            DateTime nextHour = DateTime.Now.Date.AddHours(DateTime.Now.Hour + 1);
            it.RunAt = nextHour;
            it.Time = nextHour.ToString("HH:mm");
            _schedule.Items.Add(it);
            _schedule.Save();
            _current = it;
            RefreshList();
            LoadItem(it);
            UpdateNextRunStatus();
            Log.Info("Добавлена запись '" + it.Title + "'");
            _txtTitle.Focus(); _txtTitle.SelectAll();
        }

        void DuplicateItem()
        {
            if (_current == null) return;
            if (_dirty && !ConfirmDiscard()) return;
            ScheduleItem c = _current.Clone();
            _schedule.Items.Add(c);
            _schedule.Save();
            _current = c;
            RefreshList();
            LoadItem(c);
            UpdateNextRunStatus();
            Log.Info("Создана копия записи: '" + c.Title + "'");
            _txtTitle.Focus(); _txtTitle.SelectAll();
        }

        void DeleteItem()
        {
            if (_current == null) return;
            if (MessageBox.Show(this, "Удалить запись «" + _current.Title + "»?", "Удаление записи", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            string t = _current.Title;
            _schedule.Items.Remove(_current);
            _dirty = false;
            _schedule.Save();
            RefreshList();
            UpdateNextRunStatus();
            if (_schedule.Items.Count > 0) SelectItem(_schedule.Items[0], true); else ClearEditor();
            Log.Info("Удалена запись '" + t + "'");
        }

        // ---------- отправка ----------
        void SendNow(bool localOnly)
        {
            if (_current == null) return;
            if (!SaveCurrent(false)) return;
            List<string> hosts = localOnly ? new List<string> { "127.0.0.1" } : _current.Computers.ToList();
            RunItem(_current, hosts, localOnly ? "локальный показ" : "вручную", true);
        }

        void RunItem(ScheduleItem it, List<string> hosts, string mode, bool showDialog)
        {
            string payload = Sender.BuildPayload(_settings.Secret, it.Title, it.Html, it.Autoclose, it.FullScreen, it.LockSeconds);
            int port = _settings.Port;
            Stopwatch sw = Stopwatch.StartNew();
            Cursor = Cursors.WaitCursor;
            Task.Factory.StartNew(() =>
            {
                var lines = new List<string>();
                int ok = 0;
                foreach (string h in hosts)
                {
                    SendResult r = Sender.Send(h, port, payload, 3000);
                    if (r.Ok) { ok++; Interlocked.Increment(ref _sentOk); } else Interlocked.Increment(ref _sentFail);
                    lines.Add(h + ": " + (r.Ok ? "отправлено" : "ОШИБКА — " + r.Message));
                    Log.Info("ОТПРАВЛЕНО (" + mode + ") '" + it.Title + "' -> " + h + ": " + (r.Ok ? "OK" : r.Message));
                }
                sw.Stop();
                string summary = "«" + it.Title + "»\n" + string.Join("\n", lines.ToArray()) + "\n(" + sw.ElapsedMilliseconds + " мс)";
                try
                {
                    BeginInvoke((MethodInvoker)delegate
                    {
                        Cursor = Cursors.Default;
                        _slSent.Text = "Отправлено: " + _sentOk + " (ошибок: " + _sentFail + ")";
                        if (showDialog) MessageBox.Show(this, summary, "Отправка сообщения", MessageBoxButtons.OK, ok == hosts.Count ? MessageBoxIcon.Information : MessageBoxIcon.Warning);
                    });
                }
                catch { }
            });
        }

        // ---------- планировщик ----------
        void UpdateNextRunStatus()
        {
            DateTime? min = null;
            ScheduleItem next = null;
            foreach (ScheduleItem it in _schedule.Items)
                if (it.Enabled && it.NextRun.HasValue && (min == null || it.NextRun < min)) { min = it.NextRun; next = it; }
            _slNext.Text = next == null ? "След. запуск: — (нет активных записей)" : "След. запуск: " + min.Value.ToString("dd.MM.yyyy HH:mm") + "   «" + next.Title + "»";
        }

        void SchedulerTick()
        {
            bool changed = false;
            DateTime now = DateTime.Now;
            foreach (ScheduleItem it in _schedule.Items)
            {
                if (!it.Enabled) { if (it.NextRun != null) { it.NextRun = null; changed = true; } continue; }
                if (it.NextRun == null)
                {
                    DateTime? n = it.ComputeNextRun(now);
                    if (n != null) { it.NextRun = n; changed = true; }
                    continue;
                }
                if (it.NextRun.Value > now) continue;
                DateTime due = it.NextRun.Value;
                bool missed = (now - due).TotalMinutes > 2;   // программа не работала в назначенное время — не показываем устаревшее
                it.LastRun = now;
                if (missed) Log.Info("ПРОПУЩЕНО '" + it.Title + "' (время " + due.ToString("dd.MM.yyyy HH:mm") + ", программа не была запущена)");
                else { it.RunCount++; RunItem(it, it.Computers.ToList(), "по расписанию", false); }
                if (it.Kind == ScheduleKind.Once) { it.NextRun = null; if (!missed) it.Enabled = false; }
                else it.NextRun = it.ComputeNextRun(now);
                changed = true;
            }
            if (changed) { _schedule.Save(); RefreshList(); UpdateNextRunStatus(); }
        }
        // ---------- трей, настройки, журнал ----------
        NotifyIcon MakeTray()
        {
            ContextMenuStrip menu = new ContextMenuStrip();
            menu.Items.Add("Открыть " + Program.AppName, null, delegate { ShowFromTray(); });
            menu.Items.Add("Настройки…", null, delegate { ShowFromTray(); ShowSettings(); });
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("Выход", null, delegate { ExitApp(); });
            NotifyIcon t = new NotifyIcon { Icon = Icons.App, Text = Program.AppName, ContextMenuStrip = menu, Visible = true };
            t.DoubleClick += delegate { ShowFromTray(); };
            return t;
        }

        void ShowFromTray()
        {
            Show();
            if (WindowState == FormWindowState.Minimized) WindowState = FormWindowState.Normal;
            Activate();
        }

        void HideToTray(bool balloon)
        {
            Hide();
            if (balloon && !_balloonShown)
            {
                _balloonShown = true;
                _tray.BalloonTipTitle = Program.AppName + " " + Program.Version;
                _tray.BalloonTipText = "Программа свернута в трей и продолжает отправлять сообщения по расписанию.\nДвойной щелчок по значку — открыть окно.";
                _tray.ShowBalloonTip(5000);
            }
        }

        void ExitApp()
        {
            if (_dirty && !ConfirmDiscard()) return;
            _exiting = true;
            Close();
        }

        void OnFormClosing(object sender, FormClosingEventArgs e)
        {
            if (_exiting) { _timer.Stop(); _tray.Visible = false; Log.Info("Программа закрыта"); return; }
            if (e.CloseReason != CloseReason.UserClosing) { _timer.Stop(); _tray.Visible = false; Log.Info("Программа закрыта (" + e.CloseReason + ")"); return; }
            if (_settings.CloseToTray) { e.Cancel = true; HideToTray(true); return; }
            if (_dirty && !ConfirmDiscard()) { e.Cancel = true; return; }
            _timer.Stop();
            _tray.Visible = false;
            Log.Info("Программа закрыта");
        }

        void OnResize(object sender, EventArgs e)
        {
            if (WindowState == FormWindowState.Minimized) HideToTray(true);
        }

        void ShowSettings()
        {
            using (SettingsForm f = new SettingsForm(_settings))
            {
                if (f.ShowDialog(this) != DialogResult.OK) return;
                int oldLock = _settings.DefaultLockSeconds;
                bool oldFull = _settings.DefaultFullScreen;
                _settings = f.Result;
                _settings.Save();
                _settings.ApplyAutoStart();
                _timer.Interval = Math.Max(5, _settings.CheckIntervalSeconds) * 1000;
                _slPort.Text = "Порт: " + _settings.Port;
                if (_lblLockTitle != null) _lblLockTitle.Text = "Блокировать кнопку «Я ПЕРЕКЛЮЧИЛ», сек (0 — можно нажать сразу; по умолчанию " + _settings.DefaultLockSeconds + "):";
                Log.Info("Настройки сохранены: порт " + _settings.Port + ", проверка каждые " + _settings.CheckIntervalSeconds + " с, автозапуск: " + _settings.AutoStart);

                // значения по умолчанию для новых записей — по желанию применяем и к существующим
                bool defaultsChanged = oldFull != _settings.DefaultFullScreen || oldLock != _settings.DefaultLockSeconds;
                if (defaultsChanged && _schedule.Items.Count > 0)
                {
                    string what = "окно: " + (_settings.DefaultFullScreen ? "во весь экран" : "обычное") + ", блокировка кнопки «Я ПЕРЕКЛЮЧИЛ»: " + _settings.DefaultLockSeconds + " с";
                    DialogResult dr = MessageBox.Show(this,
                        "Новые значения по умолчанию (" + what + ")\nприменить ко всем существующим записям (" + _schedule.Items.Count + ")?\n\nДа — все записи будут изменены.\nНет — значения будут использоваться только для новых записей.",
                        "Настройки", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                    if (dr == DialogResult.Yes && (!_dirty || ConfirmDiscard()))
                    {
                        foreach (ScheduleItem it in _schedule.Items) { it.FullScreen = _settings.DefaultFullScreen; it.LockSeconds = _settings.DefaultLockSeconds; }
                        _schedule.Save();
                        if (_current != null) LoadItem(_current);
                        RefreshList();
                        Log.Info("Значения по умолчанию применены ко всем записям: " + what);
                    }
                }
            }
        }

        void OpenLog()
        {
            try
            {
                if (!File.Exists(AppPaths.LogPath)) File.WriteAllText(AppPaths.LogPath, "", Encoding.UTF8);
                Process.Start("notepad.exe", "\"" + AppPaths.LogPath + "\"");
            }
            catch (Exception ex) { MessageBox.Show(this, "Не удалось открыть журнал: " + ex.Message, "Журнал", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }

        void ShowAbout()
        {
            MessageBox.Show(this,
                Program.AppName + " " + Program.Version + "\n\n" +
                "Планировщик сообщений и HTML-редактор для агента RemoteMsg (Windows 10/11).\n\n" +
                "Расписание: schedule.json\nНастройки: settings.json\nЖурнал: monitor.log",
                "О программе", MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }
}