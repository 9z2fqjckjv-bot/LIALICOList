using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Text.Json;
using System.Web;

namespace KMZViewer.Core;

public sealed class KmzLoaderException : Exception
{
    public KmzLoaderException(string message) : base(message) { }
    public KmzLoaderException(string message, Exception innerException) : base(message, innerException) { }
}

public static class KmzLoader
{
    private const string UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) KMZViewer/1.0";

    private static readonly HttpClient SharedHttpClient = CreateHttpClient();

    private static readonly Dictionary<string, string> ImageMimeTypes = new(StringComparer.OrdinalIgnoreCase)
    {
        [".png"] = "image/png",
        [".jpg"] = "image/jpeg",
        [".jpeg"] = "image/jpeg",
        [".gif"] = "image/gif",
        [".bmp"] = "image/bmp",
        [".webp"] = "image/webp",
        [".svg"] = "image/svg+xml",
        [".ico"] = "image/x-icon",
    };

    private static HttpClient CreateHttpClient()
    {
        HttpClient client = new()
        {
            Timeout = TimeSpan.FromSeconds(30),
        };
        client.DefaultRequestHeaders.TryAddWithoutValidation("User-Agent", UserAgent);
        return client;
    }

    public static async Task<KmlDocument> LoadAsync(
        string filePath,
        Action<string>? statusHandler = null,
        CancellationToken cancellationToken = default)
    {
        if (!File.Exists(filePath))
        {
            throw new KmzLoaderException($"ファイルが見つかりません: {filePath}");
        }

        string fileName = Path.GetFileName(filePath);
        statusHandler?.Invoke($"ファイルを読み込み中: {fileName}");
        byte[] data = await File.ReadAllBytesAsync(filePath, cancellationToken).ConfigureAwait(false);
        return await LoadFromDataAsync(data, filePath, depth: 0, statusHandler, cancellationToken).ConfigureAwait(false);
    }

    public static Task<KmlDocument> LoadFromBytesAsync(
        byte[] data,
        string sourcePath,
        Action<string>? statusHandler = null,
        CancellationToken cancellationToken = default)
    {
        return LoadFromDataAsync(data, sourcePath, depth: 0, statusHandler, cancellationToken);
    }

    private static async Task<KmlDocument> LoadFromDataAsync(
        byte[] data,
        string sourcePath,
        int depth,
        Action<string>? statusHandler,
        CancellationToken cancellationToken)
    {
        bool isZip = data.Length >= 4 &&
                     data[0] == 0x50 &&
                     data[1] == 0x4B &&
                     data[2] == 0x03 &&
                     data[3] == 0x04;

        byte[] kmlData;
        Dictionary<string, string> images;

        if (isZip)
        {
            (kmlData, images) = ExtractKmzData(data);
        }
        else
        {
            kmlData = data;
            images = new Dictionary<string, string>(StringComparer.Ordinal);
        }

        KmlXmlParser parser = new(images, sourcePath);
        KmlParseOutput parsed = parser.Parse(kmlData);

        // Follow NetworkLinks if present (up to depth 3)
        if (parsed.NetworkLinks.Count > 0 && depth < 3)
        {
            foreach (Uri linkUrl in parsed.NetworkLinks)
            {
                cancellationToken.ThrowIfCancellationRequested();
                statusHandler?.Invoke($"NetworkLinkを取得中: {linkUrl.Host}");

                byte[] remoteData;
                try
                {
                    using HttpRequestMessage req = new(HttpMethod.Get, linkUrl);
                    using HttpResponseMessage resp = await SharedHttpClient.SendAsync(req, cancellationToken).ConfigureAwait(false);
                    if (!resp.IsSuccessStatusCode)
                    {
                        throw new KmzLoaderException($"NetworkLinkの取得に失敗しました: HTTP {(int)resp.StatusCode}");
                    }
                    remoteData = await resp.Content.ReadAsByteArrayAsync(cancellationToken).ConfigureAwait(false);
                }
                catch (KmzLoaderException)
                {
                    throw;
                }
                catch (Exception ex) when (ex is not OperationCanceledException)
                {
                    throw new KmzLoaderException($"NetworkLinkの取得に失敗しました: {ex.Message}", ex);
                }

                KmlDocument remoteDoc = await LoadFromDataAsync(
                    remoteData,
                    sourcePath,
                    depth + 1,
                    statusHandler,
                    cancellationToken).ConfigureAwait(false);
                remoteDoc.NetworkLinkUrl = linkUrl;

                // Enrich missing coordinates from Google My Maps _pageData if applicable
                if (remoteDoc.GeocodedPlacemarks < remoteDoc.TotalPlacemarks &&
                    ExtractGoogleMyMapsId(linkUrl) is string mid)
                {
                    statusHandler?.Invoke($"Google マイマップから座標データを取得中 ({remoteDoc.TotalPlacemarks}件)...");
                    await EnrichWithGoogleMyMapsCoordinatesAsync(remoteDoc, mid, cancellationToken).ConfigureAwait(false);
                }

                if (parsed.Document.Folders.Count == 0)
                {
                    if (!string.IsNullOrEmpty(parsed.Document.Title) && string.IsNullOrEmpty(remoteDoc.Title))
                    {
                        remoteDoc.Title = parsed.Document.Title;
                    }
                    remoteDoc.SourcePath = sourcePath;
                    return remoteDoc;
                }
                else
                {
                    parsed.Document.Folders.AddRange(remoteDoc.Folders);
                    parsed.Document.NetworkLinkUrl = linkUrl;
                }
            }
        }

        // Geocode small sets of local address-only placemarks if needed
        if (parsed.Document.GeocodedPlacemarks < parsed.Document.TotalPlacemarks)
        {
            int missingCount = parsed.Document.TotalPlacemarks - parsed.Document.GeocodedPlacemarks;
            if (missingCount <= 40)
            {
                statusHandler?.Invoke($"住所から座標を補完中 ({missingCount}件)...");
                await GeocodeMissingAddressesAsync(parsed.Document, cancellationToken).ConfigureAwait(false);
            }
        }

        return parsed.Document;
    }

    internal static (byte[] KmlData, Dictionary<string, string> Images) ExtractKmzData(byte[] zipData)
    {
        try
        {
            using MemoryStream ms = new(zipData);
            using ZipArchive archive = new(ms, ZipArchiveMode.Read);

            ZipArchiveEntry? kmlEntry = null;
            Dictionary<string, string> images = new(StringComparer.Ordinal);

            foreach (ZipArchiveEntry entry in archive.Entries)
            {
                if (string.IsNullOrEmpty(entry.Name))
                {
                    continue;
                }

                string normalizedPath = entry.FullName.Replace('\\', '/');
                string ext = Path.GetExtension(entry.Name);

                if (ext.Equals(".kml", StringComparison.OrdinalIgnoreCase))
                {
                    if (entry.Name.Equals("doc.kml", StringComparison.OrdinalIgnoreCase) || kmlEntry is null)
                    {
                        kmlEntry = entry;
                    }
                }
                else if (ImageMimeTypes.TryGetValue(ext, out string? mime))
                {
                    using Stream imgStream = entry.Open();
                    using MemoryStream imgMs = new();
                    imgStream.CopyTo(imgMs);
                    string dataUri = $"data:{mime};base64,{Convert.ToBase64String(imgMs.ToArray())}";
                    images[normalizedPath] = dataUri;
                    images[entry.Name] = dataUri;
                }
            }

            if (kmlEntry is null)
            {
                throw new KmzLoaderException("アーカイブ内にKMLファイルが見つかりませんでした。");
            }

            using Stream kmlStream = kmlEntry.Open();
            using MemoryStream kmlMs = new();
            kmlStream.CopyTo(kmlMs);
            return (kmlMs.ToArray(), images);
        }
        catch (KmzLoaderException)
        {
            throw;
        }
        catch (Exception ex)
        {
            throw new KmzLoaderException($"KMZアーカイブの展開に失敗しました: {ex.Message}", ex);
        }
    }

    internal static string? ExtractGoogleMyMapsId(Uri url)
    {
        if (!url.Host.Contains("google.", StringComparison.OrdinalIgnoreCase) ||
            !url.AbsolutePath.Contains("/maps/d/", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        var query = HttpUtility.ParseQueryString(url.Query);
        string? mid = query["mid"];
        return string.IsNullOrWhiteSpace(mid) ? null : mid;
    }

    /// <summary>
    /// Parses `_pageData` from Google My Maps viewer HTML to retrieve exact geocoded coordinates.
    /// </summary>
    private static async Task EnrichWithGoogleMyMapsCoordinatesAsync(
        KmlDocument document,
        string mid,
        CancellationToken cancellationToken)
    {
        try
        {
            string viewerUrl = $"https://www.google.com/maps/d/viewer?mid={Uri.EscapeDataString(mid)}";
            using HttpRequestMessage req = new(HttpMethod.Get, viewerUrl);
            using HttpResponseMessage resp = await SharedHttpClient.SendAsync(req, cancellationToken).ConfigureAwait(false);
            if (!resp.IsSuccessStatusCode)
            {
                return;
            }

            string html = await resp.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);
            ApplyGoogleMyMapsPageData(document, html);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch
        {
            // Enrichment is best-effort
        }
    }

    internal static void ApplyGoogleMyMapsPageData(KmlDocument document, string html)
    {
        string? jsonStringLiteral = ExtractJsStringVariable("_pageData", html);
        if (jsonStringLiteral is null)
        {
            return;
        }

        string? unescaped;
        try
        {
            unescaped = JsonSerializer.Deserialize<string>(jsonStringLiteral);
        }
        catch
        {
            return;
        }

        if (string.IsNullOrEmpty(unescaped))
        {
            return;
        }

        using JsonDocument rootDoc = JsonDocument.Parse(unescaped);
        JsonElement root = rootDoc.RootElement;
        if (root.ValueKind != JsonValueKind.Array || root.GetArrayLength() <= 1)
        {
            return;
        }

        JsonElement mapObj = root[1];
        if (mapObj.ValueKind != JsonValueKind.Array || mapObj.GetArrayLength() <= 6)
        {
            return;
        }

        JsonElement layersElem = mapObj[6];
        if (layersElem.ValueKind != JsonValueKind.Array)
        {
            return;
        }

        List<(string LayerName, List<(string? Name, GeoCoordinate? Coord)> Rows)> parsedLayers = [];

        foreach (JsonElement layer in layersElem.EnumerateArray())
        {
            if (layer.ValueKind != JsonValueKind.Array)
            {
                continue;
            }

            string layerName = layer.GetArrayLength() > 2 && layer[2].ValueKind == JsonValueKind.String
                ? layer[2].GetString() ?? string.Empty
                : string.Empty;

            List<(string? Name, GeoCoordinate? Coord)> rowEntries = [];

            if (layer.GetArrayLength() > 12 &&
                layer[12].ValueKind == JsonValueKind.Array &&
                layer[12].GetArrayLength() > 0)
            {
                JsonElement firstTable = layer[12][0];
                if (firstTable.ValueKind == JsonValueKind.Array &&
                    firstTable.GetArrayLength() > 13 &&
                    firstTable[13].ValueKind == JsonValueKind.Array &&
                    firstTable[13].GetArrayLength() > 0)
                {
                    JsonElement rows = firstTable[13][0];
                    if (rows.ValueKind == JsonValueKind.Array)
                    {
                        foreach (JsonElement row in rows.EnumerateArray())
                        {
                            if (row.ValueKind != JsonValueKind.Array)
                            {
                                continue;
                            }

                            GeoCoordinate? coord = null;
                            if (row.GetArrayLength() > 1 &&
                                row[1].ValueKind == JsonValueKind.Array &&
                                row[1].GetArrayLength() > 0 &&
                                row[1][0].ValueKind == JsonValueKind.Array &&
                                row[1][0].GetArrayLength() > 0 &&
                                row[1][0][0].ValueKind == JsonValueKind.Array &&
                                row[1][0][0].GetArrayLength() >= 2 &&
                                row[1][0][0][0].TryGetDouble(out double lat) &&
                                row[1][0][0][1].TryGetDouble(out double lng))
                            {
                                coord = new GeoCoordinate(lat, lng);
                            }

                            string? itemName = null;
                            if (row.GetArrayLength() > 5 &&
                                row[5].ValueKind == JsonValueKind.Array &&
                                row[5].GetArrayLength() > 0 &&
                                row[5][0].ValueKind == JsonValueKind.Array &&
                                row[5][0].GetArrayLength() > 1 &&
                                row[5][0][1].ValueKind == JsonValueKind.Array &&
                                row[5][0][1].GetArrayLength() > 0 &&
                                row[5][0][1][0].ValueKind == JsonValueKind.String)
                            {
                                itemName = row[5][0][1][0].GetString();
                            }

                            rowEntries.Add((itemName, coord));
                        }
                    }
                }
            }

            parsedLayers.Add((layerName, rowEntries));
        }

        // Match layers to folders by index/name, then match placemarks by index or name
        for (int fIdx = 0; fIdx < document.Folders.Count; fIdx++)
        {
            KmlFolder folder = document.Folders[fIdx];
            string folderName = folder.Name.Normalize(NormalizationForm.FormC);

            (string LayerName, List<(string? Name, GeoCoordinate? Coord)> Rows)? matchedLayer = null;
            if (fIdx < parsedLayers.Count &&
                parsedLayers[fIdx].LayerName.Normalize(NormalizationForm.FormC) == folderName)
            {
                matchedLayer = parsedLayers[fIdx];
            }
            else
            {
                foreach (var candidate in parsedLayers)
                {
                    if (candidate.LayerName.Normalize(NormalizationForm.FormC) == folderName)
                    {
                        matchedLayer = candidate;
                        break;
                    }
                }
            }

            if (matchedLayer is null)
            {
                continue;
            }

            var layerRows = matchedLayer.Value.Rows;
            Dictionary<string, Queue<GeoCoordinate>> byName = new(StringComparer.Ordinal);
            foreach (var r in layerRows)
            {
                if (r.Name is not null && r.Coord is GeoCoordinate c)
                {
                    string key = r.Name.Normalize(NormalizationForm.FormC);
                    if (!byName.TryGetValue(key, out Queue<GeoCoordinate>? q))
                    {
                        q = new Queue<GeoCoordinate>();
                        byName[key] = q;
                    }
                    q.Enqueue(c);
                }
            }

            bool exactCountMatch = folder.Placemarks.Count == layerRows.Count;

            for (int pIdx = 0; pIdx < folder.Placemarks.Count; pIdx++)
            {
                KmlPlacemark pm = folder.Placemarks[pIdx];
                if (pm.Coordinate is not null)
                {
                    continue;
                }

                string pmName = pm.Name.Normalize(NormalizationForm.FormC);
                if (exactCountMatch && layerRows[pIdx].Coord is GeoCoordinate exactCoord)
                {
                    pm.Geometries = [KmlGeometry.CreatePoint(exactCoord)];
                }
                else if (byName.TryGetValue(pmName, out Queue<GeoCoordinate>? queue) && queue.Count > 0)
                {
                    pm.Geometries = [KmlGeometry.CreatePoint(queue.Dequeue())];
                }
            }
        }
    }

    internal static string? ExtractJsStringVariable(string varName, string html)
    {
        int pos = html.IndexOf(varName, StringComparison.Ordinal);
        if (pos < 0)
        {
            return null;
        }

        int idx = pos + varName.Length;
        while (idx < html.Length && (char.IsWhiteSpace(html[idx]) || html[idx] == '='))
        {
            idx++;
        }

        if (idx >= html.Length || html[idx] != '"')
        {
            return null;
        }

        int startQuote = idx;
        idx++;
        bool escaped = false;
        while (idx < html.Length)
        {
            char ch = html[idx];
            if (escaped)
            {
                escaped = false;
            }
            else if (ch == '\\')
            {
                escaped = true;
            }
            else if (ch == '"')
            {
                return html[startQuote..(idx + 1)];
            }
            idx++;
        }

        return null;
    }

    private static async Task GeocodeMissingAddressesAsync(KmlDocument document, CancellationToken cancellationToken)
    {
        bool firstRequest = true;
        foreach (KmlFolder folder in document.Folders)
        {
            foreach (KmlPlacemark pm in folder.Placemarks)
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (pm.Coordinate is not null || string.IsNullOrWhiteSpace(pm.Address))
                {
                    continue;
                }

                if (!firstRequest)
                {
                    await Task.Delay(1100, cancellationToken).ConfigureAwait(false);
                }
                firstRequest = false;

                try
                {
                    string url = $"https://nominatim.openstreetmap.org/search?format=json&limit=1&q={Uri.EscapeDataString(pm.Address)}";
                    using HttpRequestMessage req = new(HttpMethod.Get, url);
                    req.Headers.TryAddWithoutValidation("Accept-Language", "ja,en");
                    using HttpResponseMessage resp = await SharedHttpClient.SendAsync(req, cancellationToken).ConfigureAwait(false);
                    if (!resp.IsSuccessStatusCode)
                    {
                        continue;
                    }

                    string body = await resp.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);
                    using JsonDocument doc = JsonDocument.Parse(body);
                    if (doc.RootElement.ValueKind == JsonValueKind.Array && doc.RootElement.GetArrayLength() > 0)
                    {
                        JsonElement first = doc.RootElement[0];
                        if (first.TryGetProperty("lat", out JsonElement latEl) &&
                            first.TryGetProperty("lon", out JsonElement lonEl) &&
                            double.TryParse(latEl.GetString(), NumberStyles.Float, CultureInfo.InvariantCulture, out double lat) &&
                            double.TryParse(lonEl.GetString(), NumberStyles.Float, CultureInfo.InvariantCulture, out double lon))
                        {
                            pm.Geometries = [KmlGeometry.CreatePoint(new GeoCoordinate(lat, lon))];
                        }
                    }
                }
                catch (OperationCanceledException)
                {
                    throw;
                }
                catch
                {
                    // Best-effort geocoding
                }
            }
        }
    }
}
