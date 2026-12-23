using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace CFYouXuan;

// CF优选 Windows 版：XIU2/CloudflareSpeedTest 的原生图形壳子，不修改测速核心。

public record Params(int Concurrency, int Tries, int LatencyMax, double LossMax,
                     double SpeedMin, int Count, int Duration)
{
    public string Args => string.Create(CultureInfo.InvariantCulture,
        $"-n {Concurrency} -t {Tries} -tl {LatencyMax} -tll 5 -tlr {LossMax:F2} -sl {SpeedMin:F2} -dn {Count} -dt {Duration} -p 0");
}

public record Preset(string Id, string Name, string Desc, Params P);

public record Source(string Id, string Name, string Desc, string? Url);

public class Row
{
    public string Ip { get; set; } = "";
    public int Sent { get; set; }
    public int Recv { get; set; }
    public double Loss { get; set; }
    public double Latency { get; set; }
    public double Speed { get; set; }
    public string Colo { get; set; } = "";
    public string LatencyText => $"{Latency:F1} ms";
    public string LossText => $"{Loss * 100:F0}%";
    public string SpeedText => $"{Speed:F2} MB/s";
    public string CopyLine => $"{Ip}:443#{Colo}-{Speed:F1}MBs";
}

public class HistoryEntry
{
    public string Id { get; set; } = "";
    public DateTime Time { get; set; }
    public string Preset { get; set; } = "";
    public List<Row> Results { get; set; } = new();
    public bool ProxyWarn { get; set; }
    public override string ToString() =>
        $"{Time:yyyy-MM-dd HH:mm} · {Preset}{(ProxyWarn ? " · ⚠️疑似走代理" : "")} · {Results.Count} 个 · 最快 {Results.FirstOrDefault()?.Ip} {Results.FirstOrDefault()?.Speed:F1}MB/s";
}

public partial class MainWindow : Window
{
    private static readonly Preset[] Presets =
    {
        new("fast", "快速", "先拿到一批可用 IP，日常随手测", new Params(200, 4, 200, 0.20, 0, 10, 8)),
        new("strict", "严选", "延迟≤100ms、零丢包、速度≥5MB/s；全国通用，按你本地网络实测，可能较慢或无结果",
            new Params(500, 10, 100, 0, 5, 20, 10)),
        new("deep", "深度", "更多候选、更长下载测速，重要节点细筛", new Params(500, 10, 150, 0, 3, 30, 15)),
    };

    private static readonly Source[] Sources =
    {
        new("official", "Cloudflare 官方网段（内置）", "官方 IPv4 地址段抽样，最稳，默认", null),
        new("ipdb", "IPDB 最佳 CF", "ymyuuu/IPDB", "https://raw.githubusercontent.com/ymyuuu/IPDB/main/bestcf.txt"),
        new("svip", "SVIP-S 高速优选", "svip-s/cloudflare_ip · 陕西移动环境测", "https://raw.githubusercontent.com/svip-s/cloudflare_ip/main/best_ips.txt"),
        new("lancelot", "LancelotRar 电信前100", "LancelotRar/best-cf-ips · 电信线路扫描", "https://raw.githubusercontent.com/LancelotRar/best-cf-ips/main/best-cf-ip-scanned-top100.txt"),
        new("cleanip", "CleanIP 三网聚合", "cleanip.io · 电信/联通/移动", "https://cleanip.io/api/cf-best-ip?format=txt"),
        new("hubbylei", "Hubbylei 精选", "hubbylei/bestcf", "https://raw.githubusercontent.com/hubbylei/bestcf/main/bestcf.txt"),
        new("ahang", "阿杭优选", "ahang39/router", "https://raw.githubusercontent.com/ahang39/router/main/all.txt"),
        new("cfnew", "CFnew ProxyIP 实测库", "byJoey/cfnew-ipdb · 量大自动抽样", "https://raw.githubusercontent.com/byJoey/cfnew-ipdb/main/all.txt"),
    };

    private Preset _preset = Presets[1];
    private readonly Dictionary<string, TextBox> _paramBoxes = new();
    private readonly Dictionary<string, CheckBox> _sourceBoxes = new();
    private List<Row> _results = new();
    private List<HistoryEntry> _history = new();
    private Process? _proc;
    private bool _cancelled;
    private DateTime _started;

    private static string DataDir
    {
        get
        {
            var d = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "CF优选");
            Directory.CreateDirectory(d);
            return d;
        }
    }

    public MainWindow()
    {
        InitializeComponent();
        BuildPresets();
        BuildSources();
        BuildParams();
        ProxyOff.Checked += (_, _) => RefreshStart();
        ProxyOff.Unchecked += (_, _) => RefreshStart();
        LoadHistory();
    }

    private void RefreshStart()
    {
        StartBtn.IsEnabled = ProxyOff.IsChecked == true && _proc == null;
        StartBtn.Content = ProxyOff.IsChecked == true ? "开始优选" : "勾选上面确认后开始优选";
    }

    private void BuildPresets()
    {
        foreach (var p in Presets)
        {
            var rb = new RadioButton
            {
                GroupName = "preset",
                Margin = new Thickness(0, 0, 10, 0),
                Padding = new Thickness(12),
                Background = System.Windows.Media.Brushes.White,
                IsChecked = p.Id == _preset.Id,
                Content = new TextBlock
                {
                    TextWrapping = TextWrapping.Wrap,
                    Text = $"{p.Name}\n{p.Desc}",
                },
            };
            rb.Checked += (_, _) => { _preset = p; FillParams(p.P); };
            PresetGrid.Children.Add(rb);
        }
    }

    private void BuildSources()
    {
        var savedFile = Path.Combine(DataDir, "sources.txt");
        var saved = (File.Exists(savedFile) ? File.ReadAllText(savedFile) : "official").Split(',');
        foreach (var s in Sources)
        {
            var cb = new CheckBox
            {
                IsChecked = saved.Contains(s.Id),
                Margin = new Thickness(0, 4, 0, 4),
                Content = $"{s.Name} — {s.Desc}",
            };
            cb.Checked += (_, _) => SaveSources();
            cb.Unchecked += (_, _) => SaveSources();
            _sourceBoxes[s.Id] = cb;
            SourcePanel.Children.Add(cb);
        }
        SourcePanel.Children.Add(new TextBlock
        {
            Margin = new Thickness(0, 8, 0, 0),
            Foreground = System.Windows.Media.Brushes.Gray,
            TextWrapping = TextWrapping.Wrap,
            Text = "第三方列表的测试地区、运营商、排名可能失效，只作候选池；最终以你本地实测为准。拉库需要能连外网，测速前仍要关代理。",
        });
    }

    private void SaveSources()
    {
        var ids = _sourceBoxes.Where(kv => kv.Value.IsChecked == true).Select(kv => kv.Key).ToList();
        if (ids.Count == 0) { _sourceBoxes["official"].IsChecked = true; return; }
File.WriteAllText(Path.Combine(DataDir, "sources.txt"), string.Join(",", ids));
    }

    private void BuildParams()
    {
        (string Key, string Label)[] fields =
        {
            ("n", "并发"), ("t", "延迟探测次数"), ("tl", "延迟上限ms"),
            ("tlr", "丢包上限(0-1)"), ("sl", "速度下限MB/s"), ("dn", "下载测速个数"), ("dt", "单个测速秒"),
        };
        foreach (var (key, label) in fields)
        {
            var sp = new StackPanel { Margin = new Thickness(0, 4, 18, 4) };
            sp.Children.Add(new TextBlock { Text = label, Foreground = System.Windows.Media.Brushes.Gray });
            var tb = new TextBox { Width = 90, Padding = new Thickness(6) };
            _paramBoxes[key] = tb;
            sp.Children.Add(tb);
            ParamPanel.Children.Add(sp);
        }
        FillParams(_preset.P);
    }

    private void FillParams(Params p)
    {
        _paramBoxes["n"].Text = p.Concurrency.ToString();
        _paramBoxes["t"].Text = p.Tries.ToString();
        _paramBoxes["tl"].Text = p.LatencyMax.ToString();
        _paramBoxes["tlr"].Text = p.LossMax.ToString(CultureInfo.InvariantCulture);
        _paramBoxes["sl"].Text = p.SpeedMin.ToString(CultureInfo.InvariantCulture);
        _paramBoxes["dn"].Text = p.Count.ToString();
        _paramBoxes["dt"].Text = p.Duration.ToString();
    }

    private Params ReadParams()
    {
        int I(string k, int d, int lo, int hi) =>
            int.TryParse(_paramBoxes[k].Text, out var v) ? Math.Clamp(v, lo, hi) : d;
        double D(string k, double d, double lo, double hi) =>
            double.TryParse(_paramBoxes[k].Text, NumberStyles.Any, CultureInfo.InvariantCulture, out var v)
                ? Math.Clamp(v, lo, hi) : d;
        var d = _preset.P;
        return new Params(I("n", d.Concurrency, 10, 1000), I("t", d.Tries, 1, 20),
            I("tl", d.LatencyMax, 20, 1000), D("tlr", d.LossMax, 0, 1),
            D("sl", d.SpeedMin, 0, 50), I("dn", d.Count, 1, 100), I("dt", d.Duration, 1, 30));
    }

    private async void OnStart(object sender, RoutedEventArgs e)
    {
        if (_proc != null) return;
        _cancelled = false;
        StartBtn.IsEnabled = false;
        StopBtn.Visibility = Visibility.Visible;
        WarnBox.Visibility = Visibility.Collapsed;
        StageText.Text = "拉取候选 IP 库";
        MsgText.Text = "正在拉取所选 IP 库…";
        Bar.Visibility = Visibility.Visible;
        Bar.IsIndeterminate = true;

        var picked = Sources.Where(s => _sourceBoxes[s.Id].IsChecked == true).ToList();
        var (file, note) = await BuildCandidates(picked);
        if (_cancelled) { ResetUi("已取消"); return; }
        if (file == null) { ResetUi(note); return; }
        MsgText.Text = note;
        Launch(file);
    }

    private async Task<(string?, string)> BuildCandidates(List<Source> picked)
    {
        var lines = new List<string>();
        var seen = new HashSet<string>();
        var notes = new List<string>();
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(25) };
        foreach (var s in picked)
        {
            if (s.Url == null)
            {
                var ipTxt = Path.Combine(AppContext.BaseDirectory, "ip.txt");
                if (File.Exists(ipTxt))
                    foreach (var l in File.ReadAllLines(ipTxt))
                        if (l.Length > 0 && seen.Add(l)) lines.Add(l);
                continue;
            }
            try
            {
                var text = await http.GetStringAsync(s.Url);
                var added = 0;
                foreach (Match m in Regex.Matches(text, @"\b(?:\d{1,3}\.){3}\d{1,3}\b"))
                {
                    var ip = m.Value;
                    if (ip.Split('.').All(o => int.Parse(o) <= 255) && seen.Add(ip))
                    { lines.Add(ip); added++; }
                }
                notes.Add($"{s.Name} +{added}");
            }
            catch { notes.Add($"{s.Name} 拉取失败已跳过"); }
        }
        if (lines.Count == 0)
            return (null, "所选 IP 库全部拉取失败，检查网络后重试（测速前关代理，但拉库需要能连外网）");
        const int cap = 20000;
        if (lines.Count > cap)
        {
            var stride = (double)lines.Count / cap;
            lines = Enumerable.Range(0, cap).Select(i => lines[(int)(i * stride)]).ToList();
            notes.Add($"候选过多已抽样 {cap}");
        }
        var outPath = Path.Combine(DataDir, "candidates.txt");
        await File.WriteAllLinesAsync(outPath, lines);
        return (outPath, "候选池：" + string.Join(" · ", notes));
    }

    private void Launch(string ipFile)
    {
        var runId = DateTime.Now.ToString("yyyyMMdd-HHmmss");
        var runDir = Path.Combine(DataDir, "runs", runId);
        Directory.CreateDirectory(runDir);
        var resultPath = Path.Combine(runDir, "result.csv");
        var psi = new ProcessStartInfo
        {
            FileName = Path.Combine(AppContext.BaseDirectory, "cfst.exe"),
            Arguments = $"{ReadParams().Args} -f \"{ipFile}\" -o \"{resultPath}\"",
            WorkingDirectory = runDir,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
            StandardOutputEncoding = Encoding.UTF8,
        };
        foreach (var k in new[] { "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy" })
            psi.Environment.Remove(k);

        _proc = new Process { StartInfo = psi, EnableRaisingEvents = true };
        _proc.OutputDataReceived += (_, ev) => OnLine(ev.Data);
        _proc.ErrorDataReceived += (_, ev) => OnLine(ev.Data);
        _proc.Exited += (_, _) => Dispatcher.Invoke(() => Finish(runId, resultPath));
        try { _proc.Start(); }
        catch (Exception ex) { _proc = null; ResetUi($"启动测速核心失败：{ex.Message}"); return; }
        _proc.BeginOutputReadLine();
        _proc.BeginErrorReadLine();
        _started = DateTime.Now;
        StageText.Text = "① 测延迟";
    }

    private void OnLine(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return;
        var line = Regex.Replace(raw, "\u001B\\[[0-9;]*[A-Za-z]", "").Trim();
        Dispatcher.Invoke(() =>
        {
            if (line.Contains("开始延迟测速")) StageText.Text = "① 测延迟";
            if (line.Contains("开始下载测速")) StageText.Text = "② 测下载速度";
            var m = Regex.Match(line, @"(\d+)\s*/\s*(\d+)");
            if (m.Success)
            {
                Bar.IsIndeterminate = false;
                Bar.Maximum = Math.Max(int.Parse(m.Groups[2].Value), 1);
                Bar.Value = int.Parse(m.Groups[1].Value);
                var avail = Regex.Match(line, @"可用[:：]\s*(\d+)");
                MsgText.Text = $"{m.Groups[1].Value} / {m.Groups[2].Value}" +
                               (avail.Success ? $" · 可用 {avail.Groups[1].Value}" : "") +
                               $" · 已用 {(int)(DateTime.Now - _started).TotalSeconds} 秒";
            }
        });
    }

    private void Finish(string runId, string resultPath)
    {
        _proc = null;
        if (_cancelled) { ResetUi("已取消，本次结果不计入历史"); return; }
        _results = ParseCsv(resultPath);
        if (_results.Count == 0)
        { ResetUi("测完了，但没有 IP 达到这一档条件，换快速档或放宽条件再测"); return; }
        var warn = _results.Count(r => r.Latency < 5) * 2 >= _results.Count;
        WarnBox.Visibility = warn ? Visibility.Visible : Visibility.Collapsed;
        _history.Insert(0, new HistoryEntry
        {
            Id = runId, Time = DateTime.Now, Preset = _preset.Name,
            Results = _results, ProxyWarn = warn,
        });
        _history = _history.Take(50).ToList();
        SaveHistory();
        ShowResults();
        ResetUi($"测完，共 {_results.Count} 个达标 IP");
    }

    private static List<Row> ParseCsv(string path)
    {
        var outRows = new List<Row>();
        if (!File.Exists(path)) return outRows;
        foreach (var (line, i) in File.ReadAllLines(path).Select((l, i) => (l, i)))
        {
            if (i == 0 || line.Length == 0) continue;
            var c = line.Split(',').Select(x => x.Trim()).ToArray();
            if (c.Length < 7 || c[0].Length == 0) continue;
            outRows.Add(new Row
            {
                Ip = c[0],
                Sent = int.TryParse(c[1], out var a) ? a : 0,
                Recv = int.TryParse(c[2], out var b) ? b : 0,
                Loss = double.TryParse(c[3], NumberStyles.Any, CultureInfo.InvariantCulture, out var l) ? l : 0,
                Latency = double.TryParse(c[4], NumberStyles.Any, CultureInfo.InvariantCulture, out var t) ? t : 0,
                Speed = double.TryParse(c[5], NumberStyles.Any, CultureInfo.InvariantCulture, out var s) ? s : 0,
                Colo = c[6],
            });
        }
        return outRows;
    }

    private List<Row> Sorted => SortBox.SelectedIndex switch
    {
        1 => _results.OrderBy(r => r.Latency).ToList(),
        2 => _results.OrderBy(r => r.Loss).ToList(),
        _ => _results.OrderByDescending(r => r.Speed).ToList(),
    };

    private void ShowResults() => Grid.ItemsSource = Sorted;
    private void OnSort(object sender, SelectionChangedEventArgs e) { if (_results.Count > 0) ShowResults(); }

    private void ResetUi(string msg)
    {
        MsgText.Text = msg;
        Bar.Visibility = Visibility.Collapsed;
        StopBtn.Visibility = Visibility.Collapsed;
        RefreshStart();
    }

    private void OnStop(object sender, RoutedEventArgs e)
    {
        _cancelled = true;
        try { _proc?.Kill(entireProcessTree: true); } catch { /* 已退出 */ }
        if (_proc == null) ResetUi("已取消");
    }

    private void CopyTop(int n)
    {
        if (_results.Count == 0) return;
        Clipboard.SetText(string.Join("\n", Sorted.Take(n).Select(r => r.CopyLine)));
        MsgText.Text = "已复制";
    }
    private void Copy5(object sender, RoutedEventArgs e) => CopyTop(5);
    private void Copy10(object sender, RoutedEventArgs e) => CopyTop(10);
    private void CopyAll(object sender, RoutedEventArgs e) => CopyTop(999);

    private void Export(bool csv)
    {
        if (_results.Count == 0) return;
        var dlg = new SaveFileDialog { FileName = csv ? "cf优选结果.csv" : "cf优选结果.txt" };
        if (dlg.ShowDialog() != true) return;
        var content = csv
            ? "IP,已发送,已接收,丢包率,平均延迟,下载速度(MB/s),地区码\n" + string.Join("\n",
                Sorted.Select(r => $"{r.Ip},{r.Sent},{r.Recv},{r.Loss},{r.Latency},{r.Speed},{r.Colo}"))
            : string.Join("\n", Sorted.Select(r => r.CopyLine));
        File.WriteAllText(dlg.FileName, "\uFEFF" + content, Encoding.UTF8);
        MsgText.Text = "已导出";
    }
    private void ExportTxt(object sender, RoutedEventArgs e) => Export(false);
    private void ExportCsv(object sender, RoutedEventArgs e) => Export(true);

    private string HistoryPath => Path.Combine(DataDir, "history.json");

    private void LoadHistory()
    {
        try
        {
            if (File.Exists(HistoryPath))
                _history = JsonSerializer.Deserialize<List<HistoryEntry>>(File.ReadAllText(HistoryPath)) ?? new();
        }
        catch { _history = new(); }
        HistoryList.ItemsSource = _history.Take(10).ToList();
    }

    private void SaveHistory()
    {
        File.WriteAllText(HistoryPath, JsonSerializer.Serialize(_history));
        HistoryList.ItemsSource = _history.Take(10).ToList();
    }

    private void ClearHistory(object sender, RoutedEventArgs e)
    {
        _history = new();
        if (File.Exists(HistoryPath)) File.Delete(HistoryPath);
        HistoryList.ItemsSource = null;
    }

    private void OnHistoryPick(object sender, SelectionChangedEventArgs e)
    {
        if (HistoryList.SelectedItem is HistoryEntry h)
        {
            _results = h.Results;
            WarnBox.Visibility = h.ProxyWarn ? Visibility.Visible : Visibility.Collapsed;
            ShowResults();
            MsgText.Text = $"已载入历史结果（{h.Results.Count} 个）";
        }
    }
}
