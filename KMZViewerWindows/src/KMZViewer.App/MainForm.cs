using System.Diagnostics;
using System.Text.Json;
using KMZViewer.Core;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace KMZViewer.App;

public sealed class MainForm : Form
{
    private const string VirtualHostName = "appassets.kmzviewer.local";

    private readonly string? _initialFilePath;
    private readonly WebView2 _webView;
    private readonly MenuStrip _menuStrip;

    // Menu items synced with UI state
    private readonly ToolStripMenuItem _reloadMenuItem;
    private readonly ToolStripMenuItem _fitAllMenuItem;
    private readonly ToolStripMenuItem _clusteringMenuItem;
    private readonly ToolStripMenuItem _kmzIconsMenuItem;
    private readonly ToolStripMenuItem _styleStandardItem;
    private readonly ToolStripMenuItem _styleHybridItem;
    private readonly ToolStripMenuItem _styleSatelliteItem;

    private CancellationTokenSource? _loadCts;
    private string? _currentFilePath;
    private byte[]? _currentFileBytes;
    private bool _webViewReady;

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
    };

    public MainForm(string? initialFilePath = null)
    {
        _initialFilePath = initialFilePath;

        Text = "KMZ Viewer";
        Width = 1280;
        Height = 820;
        MinimumSize = new Size(920, 620);
        StartPosition = FormStartPosition.CenterScreen;
        AllowDrop = true;

        TryLoadWindowIcon();

        // Build native menu bar matching macOS CommandGroup / CommandMenu
        _menuStrip = new MenuStrip();

        ToolStripMenuItem fileMenu = new("ファイル(&F)");
        ToolStripMenuItem openItem = new("KMZ / KML ファイルを開く(&O)...", null, (_, _) => OpenFileDialog())
        {
            ShortcutKeys = Keys.Control | Keys.O,
        };
        _reloadMenuItem = new ToolStripMenuItem("再読み込み(&R)", null, (_, _) => ReloadCurrentFile())
        {
            ShortcutKeys = Keys.Control | Keys.R,
            Enabled = false,
        };
        ToolStripMenuItem exitItem = new("終了(&X)", null, (_, _) => Close())
        {
            ShortcutKeys = Keys.Alt | Keys.F4,
        };
        fileMenu.DropDownItems.Add(openItem);
        fileMenu.DropDownItems.Add(_reloadMenuItem);
        fileMenu.DropDownItems.Add(new ToolStripSeparator());
        fileMenu.DropDownItems.Add(exitItem);

        ToolStripMenuItem viewMenu = new("表示(&V)");
        _fitAllMenuItem = new ToolStripMenuItem("すべての地点を表示(&F)", null, (_, _) => SendCommand("fitAll"))
        {
            ShortcutKeys = Keys.Control | Keys.Shift | Keys.F,
            Enabled = false,
        };
        _clusteringMenuItem = new ToolStripMenuItem("ピンのクラスタリング(&C)")
        {
            Checked = true,
        };
        _clusteringMenuItem.Click += (_, _) =>
        {
            _clusteringMenuItem.Checked = !_clusteringMenuItem.Checked;
            SendCommand("setClustering", _clusteringMenuItem.Checked);
        };
        _kmzIconsMenuItem = new ToolStripMenuItem("KMZ内蔵アイコンを使用(&I)")
        {
            Checked = false,
        };
        _kmzIconsMenuItem.Click += (_, _) =>
        {
            _kmzIconsMenuItem.Checked = !_kmzIconsMenuItem.Checked;
            SendCommand("setUseKmzIcons", _kmzIconsMenuItem.Checked);
        };

        ToolStripMenuItem mapStyleMenu = new("地図スタイル(&M)");
        _styleStandardItem = new ToolStripMenuItem("標準", null, (_, _) => SendCommand("setMapStyle", "standard")) { Checked = true };
        _styleHybridItem = new ToolStripMenuItem("ハイブリッド", null, (_, _) => SendCommand("setMapStyle", "hybrid"));
        _styleSatelliteItem = new ToolStripMenuItem("航空写真", null, (_, _) => SendCommand("setMapStyle", "satellite"));
        mapStyleMenu.DropDownItems.Add(_styleStandardItem);
        mapStyleMenu.DropDownItems.Add(_styleHybridItem);
        mapStyleMenu.DropDownItems.Add(_styleSatelliteItem);

        viewMenu.DropDownItems.Add(_fitAllMenuItem);
        viewMenu.DropDownItems.Add(new ToolStripSeparator());
        viewMenu.DropDownItems.Add(_clusteringMenuItem);
        viewMenu.DropDownItems.Add(_kmzIconsMenuItem);
        viewMenu.DropDownItems.Add(new ToolStripSeparator());
        viewMenu.DropDownItems.Add(mapStyleMenu);

        ToolStripMenuItem helpMenu = new("ヘルプ(&H)");
        ToolStripMenuItem aboutItem = new("KMZ Viewer について(&A)...", null, (_, _) => ShowAboutDialog());
        helpMenu.DropDownItems.Add(aboutItem);

        _menuStrip.Items.Add(fileMenu);
        _menuStrip.Items.Add(viewMenu);
        _menuStrip.Items.Add(helpMenu);

        _webView = new WebView2
        {
            Dock = DockStyle.Fill,
        };

        Controls.Add(_webView);
        Controls.Add(_menuStrip);
        MainMenuStrip = _menuStrip;

        DragEnter += MainForm_DragEnter;
        DragDrop += MainForm_DragDrop;
        Shown += MainForm_Shown;
        FormClosed += (_, _) => _loadCts?.Cancel();
    }

    private void TryLoadWindowIcon()
    {
        try
        {
            string iconPath = Path.Combine(AppContext.BaseDirectory, "Assets", "AppIcon.ico");
            if (File.Exists(iconPath))
            {
                Icon = new Icon(iconPath);
            }
            else if (Environment.ProcessPath is string exePath && File.Exists(exePath))
            {
                Icon = Icon.ExtractAssociatedIcon(exePath);
            }
        }
        catch
        {
            // Ignore icon load failures
        }
    }

    private async void MainForm_Shown(object? sender, EventArgs e)
    {
        await InitializeWebViewAsync();
    }

    private async Task InitializeWebViewAsync()
    {
        try
        {
            string userDataFolder = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "KMZViewer",
                "WebView2");
            Directory.CreateDirectory(userDataFolder);

            CoreWebView2Environment env = await CoreWebView2Environment.CreateAsync(
                browserExecutableFolder: null,
                userDataFolder: userDataFolder);

            await _webView.EnsureCoreWebView2Async(env);

            CoreWebView2 core = _webView.CoreWebView2;
            core.Settings.IsStatusBarEnabled = false;
            core.Settings.AreDefaultContextMenusEnabled = false;
            core.Settings.AreBrowserAcceleratorKeysEnabled = false;
            core.Settings.IsZoomControlEnabled = false;

            string wwwroot = Path.Combine(AppContext.BaseDirectory, "wwwroot");
            if (!Directory.Exists(wwwroot))
            {
                MessageBox.Show(
                    this,
                    $"UIアセットフォルダが見つかりません:\n{wwwroot}",
                    "KMZ Viewer エラー",
                    MessageBoxButtons.OK,
                    MessageBoxIcon.Error);
                return;
            }

            core.SetVirtualHostNameToFolderMapping(
                VirtualHostName,
                wwwroot,
                CoreWebView2HostResourceAccessKind.Allow);

            core.WebMessageReceived += Core_WebMessageReceived;
            core.NewWindowRequested += (_, args) =>
            {
                args.Handled = true;
                if (!string.IsNullOrEmpty(args.Uri))
                {
                    OpenExternalUrlSafe(args.Uri);
                }
            };

            core.Navigate($"https://{VirtualHostName}/index.html");
        }
        catch (WebView2RuntimeNotFoundException)
        {
            DialogResult res = MessageBox.Show(
                this,
                "Microsoft Edge WebView2 ランタイムがインストールされていません。\n" +
                "ダウンロードページを開きますか？",
                "KMZ Viewer",
                MessageBoxButtons.YesNo,
                MessageBoxIcon.Warning);

            if (res == DialogResult.Yes)
            {
                OpenExternalUrlSafe("https://developer.microsoft.com/ja-jp/microsoft-edge/webview2/");
            }
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                this,
                $"WebView2 の初期化に失敗しました:\n{ex.Message}",
                "KMZ Viewer エラー",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
        }
    }

    private void Core_WebMessageReceived(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        try
        {
            using JsonDocument doc = JsonDocument.Parse(e.WebMessageAsJson);
            if (!doc.RootElement.TryGetProperty("type", out JsonElement typeEl))
            {
                return;
            }

            string? msgType = typeEl.GetString();
            switch (msgType)
            {
                case "ready":
                    _webViewReady = true;
                    if (!string.IsNullOrEmpty(_initialFilePath))
                    {
                        _ = OpenFileAsync(_initialFilePath);
                    }
                    break;

                case "openFileDialog":
                    OpenFileDialog();
                    break;

                case "reloadFile":
                    ReloadCurrentFile();
                    break;

                case "dropFiles":
                    HandleDroppedAdditionalObjects(e.AdditionalObjects);
                    break;

                case "dropFileBase64":
                    if (doc.RootElement.TryGetProperty("fileName", out JsonElement fnEl) &&
                        doc.RootElement.TryGetProperty("base64", out JsonElement b64El))
                    {
                        string fileName = fnEl.GetString() ?? "dropped.kmz";
                        string b64 = b64El.GetString() ?? string.Empty;
                        byte[] bytes = Convert.FromBase64String(b64);
                        _ = OpenBytesAsync(bytes, fileName);
                    }
                    break;

                case "copyText":
                    if (doc.RootElement.TryGetProperty("text", out JsonElement textEl))
                    {
                        string? text = textEl.GetString();
                        if (!string.IsNullOrEmpty(text))
                        {
                            Clipboard.SetText(text);
                        }
                    }
                    break;

                case "openExternalUrl":
                    if (doc.RootElement.TryGetProperty("url", out JsonElement urlEl))
                    {
                        string? url = urlEl.GetString();
                        if (!string.IsNullOrEmpty(url))
                        {
                            OpenExternalUrlSafe(url);
                        }
                    }
                    break;

                case "stateSync":
                    SyncMenuFromUi(doc.RootElement);
                    break;
            }
        }
        catch
        {
            // Ignore malformed messages
        }
    }

    private void HandleDroppedAdditionalObjects(IReadOnlyList<object>? additionalObjects)
    {
        if (additionalObjects is null)
        {
            return;
        }

        foreach (object obj in additionalObjects)
        {
            if (obj is CoreWebView2File file && !string.IsNullOrEmpty(file.Path))
            {
                string ext = Path.GetExtension(file.Path).ToLowerInvariant();
                if ((ext == ".kmz" || ext == ".kml") && File.Exists(file.Path))
                {
                    _ = OpenFileAsync(file.Path);
                    return;
                }
            }
        }
    }

    private void SyncMenuFromUi(JsonElement root)
    {
        if (root.TryGetProperty("enableClustering", out JsonElement cl) && cl.ValueKind is JsonValueKind.True or JsonValueKind.False)
        {
            _clusteringMenuItem.Checked = cl.GetBoolean();
        }
        if (root.TryGetProperty("useKmzIcons", out JsonElement ki) && ki.ValueKind is JsonValueKind.True or JsonValueKind.False)
        {
            _kmzIconsMenuItem.Checked = ki.GetBoolean();
        }
        if (root.TryGetProperty("hasDocument", out JsonElement hd) && hd.ValueKind is JsonValueKind.True or JsonValueKind.False)
        {
            _reloadMenuItem.Enabled = hd.GetBoolean();
        }
        if (root.TryGetProperty("hasVisiblePlacemarks", out JsonElement hv) && hv.ValueKind is JsonValueKind.True or JsonValueKind.False)
        {
            _fitAllMenuItem.Enabled = hv.GetBoolean();
        }
        if (root.TryGetProperty("mapStyle", out JsonElement ms) && ms.ValueKind == JsonValueKind.String)
        {
            string style = ms.GetString() ?? "standard";
            _styleStandardItem.Checked = style == "standard";
            _styleHybridItem.Checked = style == "hybrid";
            _styleSatelliteItem.Checked = style == "satellite";
        }
    }

    private void MainForm_DragEnter(object? sender, DragEventArgs e)
    {
        if (e.Data?.GetDataPresent(DataFormats.FileDrop) == true)
        {
            e.Effect = DragDropEffects.Copy;
        }
    }

    private void MainForm_DragDrop(object? sender, DragEventArgs e)
    {
        if (e.Data?.GetData(DataFormats.FileDrop) is string[] files)
        {
            foreach (string file in files)
            {
                string ext = Path.GetExtension(file).ToLowerInvariant();
                if ((ext == ".kmz" || ext == ".kml") && File.Exists(file))
                {
                    _ = OpenFileAsync(file);
                    break;
                }
            }
        }
    }

    public void OpenFileDialog()
    {
        using OpenFileDialog dlg = new()
        {
            Title = "KMZ / KML ファイルを開く",
            Filter = "KMZ / KML ファイル (*.kmz;*.kml)|*.kmz;*.kml|KMZ アーカイブ (*.kmz)|*.kmz|KML ドキュメント (*.kml)|*.kml|すべてのファイル (*.*)|*.*",
            Multiselect = false,
            CheckFileExists = true,
        };

        if (dlg.ShowDialog(this) == DialogResult.OK && !string.IsNullOrEmpty(dlg.FileName))
        {
            _ = OpenFileAsync(dlg.FileName);
        }
    }

    public void ReloadCurrentFile()
    {
        if (!string.IsNullOrEmpty(_currentFilePath) && File.Exists(_currentFilePath))
        {
            _ = OpenFileAsync(_currentFilePath);
        }
        else if (_currentFileBytes is not null && !string.IsNullOrEmpty(_currentFilePath))
        {
            _ = OpenBytesAsync(_currentFileBytes, _currentFilePath);
        }
    }

    private async Task OpenFileAsync(string filePath)
    {
        _loadCts?.Cancel();
        _loadCts?.Dispose();
        CancellationTokenSource cts = new();
        _loadCts = cts;

        _currentFilePath = filePath;
        _currentFileBytes = null;

        string fileName = Path.GetFileName(filePath);
        PostMessage(new { type = "loading", message = $"読み込み中: {fileName}" });

        try
        {
            KmlDocument loadedDoc = await KmzLoader.LoadAsync(
                filePath,
                msg => BeginInvoke(() => PostMessage(new { type = "status", message = msg })),
                cts.Token);

            if (cts.IsCancellationRequested)
            {
                return;
            }

            OnDocumentLoaded(loadedDoc);
        }
        catch (OperationCanceledException)
        {
            // Cancelled by a newer load
        }
        catch (Exception ex)
        {
            if (!cts.IsCancellationRequested)
            {
                PostMessage(new { type = "error", message = ex.Message });
            }
        }
    }

    private async Task OpenBytesAsync(byte[] data, string fileName)
    {
        _loadCts?.Cancel();
        _loadCts?.Dispose();
        CancellationTokenSource cts = new();
        _loadCts = cts;

        _currentFilePath = fileName;
        _currentFileBytes = data;

        PostMessage(new { type = "loading", message = $"読み込み中: {Path.GetFileName(fileName)}" });

        try
        {
            KmlDocument loadedDoc = await KmzLoader.LoadFromBytesAsync(
                data,
                fileName,
                msg => BeginInvoke(() => PostMessage(new { type = "status", message = msg })),
                cts.Token);

            if (cts.IsCancellationRequested)
            {
                return;
            }

            OnDocumentLoaded(loadedDoc);
        }
        catch (OperationCanceledException)
        {
            // Cancelled by a newer load
        }
        catch (Exception ex)
        {
            if (!cts.IsCancellationRequested)
            {
                PostMessage(new { type = "error", message = ex.Message });
            }
        }
    }

    private void OnDocumentLoaded(KmlDocument loadedDoc)
    {
        Text = $"{loadedDoc.Title} — KMZ Viewer";
        _reloadMenuItem.Enabled = true;
        _fitAllMenuItem.Enabled = loadedDoc.TotalPlacemarks > 0;

        string statusMsg = $"{loadedDoc.Folders.Count} レイヤー・{loadedDoc.GeocodedPlacemarks}/{loadedDoc.TotalPlacemarks} 件の地点を読み込みました";
        DocumentDto dto = DocumentDto.FromModel(loadedDoc);
        PostMessage(new
        {
            type = "documentLoaded",
            document = dto,
            statusMessage = statusMsg,
        });
    }

    private void SendCommand(string command, object? value = null)
    {
        PostMessage(new { type = "command", command, value });
    }

    private void PostMessage(object payload)
    {
        if (!_webViewReady || _webView.CoreWebView2 is null)
        {
            return;
        }
        string json = JsonSerializer.Serialize(payload, JsonOptions);
        _webView.CoreWebView2.PostWebMessageAsJson(json);
    }

    private static void OpenExternalUrlSafe(string url)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out Uri? uri))
        {
            return;
        }
        if (uri.Scheme is not ("https" or "http" or "bingmaps"))
        {
            return;
        }
        try
        {
            Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });
        }
        catch
        {
            // Ignore shell launch errors
        }
    }

    private void ShowAboutDialog()
    {
        MessageBox.Show(
            this,
            "KMZ Viewer for Windows (v1.0.0)\n\n" +
            "Google Earth / Google マイマップの KMZ (NetworkLink 対応) および KML ファイルを表示できる Windows 向けデスクトップビューワーです。\n\n" +
            "ショートカット:\n" +
            "  Ctrl+O : ファイルを開く\n" +
            "  Ctrl+R : 再読み込み\n" +
            "  Ctrl+Shift+F : すべての地点を表示",
            "KMZ Viewer について",
            MessageBoxButtons.OK,
            MessageBoxIcon.Information);
    }
}
