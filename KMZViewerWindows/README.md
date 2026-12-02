# KMZ Viewer for Windows

macOS 向けネイティブアプリ `KMZViewer` を Windows 10 / 11 用に移植したデスクトップアプリケーションです（C# / .NET 8 WinForms + Microsoft Edge WebView2 + Leaflet）。

## 主な機能

- **KMZ / KML 読み込み**: ZIP圧縮された KMZ（内蔵アイコン画像含む）および KML ファイルを直接読み込み
- **NetworkLink 対応**: Google マイマップ等の `NetworkLink` を自動追跡（最大深さ 3）
- **Google マイマップ座標補完**: 座標が省略された Google マイマップ KML に対し、ビューワーの `_pageData` から正確な緯度経度を自動取得
- **住所ジオコーディング補完**: 座標のない住所付き地点（40件以下）を OpenStreetMap Nominatim で自動補完
- **地図表示**:
  - 地図スタイル切替（標準 / ハイブリッド / 航空写真）
  - 近接ピンのクラスタリング表示 ON / OFF
  - KMZ 内蔵アイコン / 標準カラーピンの切替
  - Point / LineString / Polygon / MultiGeometry 描画
  - 表示中すべての地点への自動ズーム（`Ctrl+Shift+F`）
- **サイドバー & 検索**:
  - 施設名・住所・種別・詳細データ・説明のリアルタイム検索
  - レイヤー単位の表示 / 非表示（すべて表示・すべて非表示対応）
  - レイヤー折りたたみ・展開、サイドバー幅のリサイズ
- **詳細インスペクタ**:
  - 住所コピー、緯度経度表示、拡張データ（`ExtendedData` / `SimpleData`）一覧
  - Google マップ / Windows マップ / Bing マップで開く
- **ドラッグ＆ドロップ & ファイル関連付け**:
  - ウィンドウへのドラッグ＆ドロップ、`KMZViewer.exe <ファイルパス>` での起動に対応
- **ヘッドレス検証モード**:
  - `KMZViewer.exe --verify <path.kmz>` で読み込み結果を標準出力に検証出力

## 実行方法（ビルド済みアプリ）

リポジトリ直下の `KMZViewer-win-x64/KMZViewer.exe` を起動してください。

### 動作要件

- Windows 10 / 11 (64-bit)
- [.NET 8 Desktop Runtime (x64)](https://dotnet.microsoft.com/ja-jp/download/dotnet/8.0)
- Microsoft Edge WebView2 ランタイム（Windows 11 には標準搭載）

> **Note**: .NET 8 ランタイム不要のスタンドアロン単一 `.exe` が必要な場合は、下記ビルド手順の `-SelfContained` オプションまたは GitHub Actions の `KMZViewer-win-x64-standalone` アーティファクトを利用してください。

## ビルド方法

### Windows (PowerShell)

```powershell
# フレームワーク依存（軽量版）を ../KMZViewer-win-x64 に出力
.\KMZViewerWindows\build_windows.ps1

# ランタイム同梱の単一 .exe を出力
.\KMZViewerWindows\build_windows.ps1 -SelfContained
```

### Linux / macOS (クロスビルド)

```bash
chmod +x KMZViewerWindows/build_windows.sh
./KMZViewerWindows/build_windows.sh

# ランタイム同梱版を出力する場合
SELF_CONTAINED=true ./KMZViewerWindows/build_windows.sh
```

## テスト実行

```bash
dotnet test KMZViewerWindows/tests/KMZViewer.Core.Tests/KMZViewer.Core.Tests.csproj -c Release
```

## プロジェクト構成

- `src/KMZViewer.Core/` — クロスプラットフォームの KMZ/KML パーサー、NetworkLink 取得、Google マイマップ座標補完、ジオコーディング
- `src/KMZViewer.App/` — Windows デスクトップアプリ本体（WinForms + WebView2 + `wwwroot/` UI アセット）
- `tests/KMZViewer.Core.Tests/` — xUnit 単体テスト
- `generate_icon.py` — macOS 版と同一デザインの Windows 用 `.ico` アイコン生成スクリプト
