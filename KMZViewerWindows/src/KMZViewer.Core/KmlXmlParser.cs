using System.Globalization;
using System.Text;
using System.Xml;

namespace KMZViewer.Core;

internal sealed record KmlParseOutput(KmlDocument Document, List<Uri> NetworkLinks);

internal sealed class KmlXmlParser
{
    private readonly IReadOnlyDictionary<string, string> _images;
    private readonly string _sourcePath;

    private readonly List<string> _elementStack = [];
    private readonly StringBuilder _currentText = new();

    private string _docTitle = string.Empty;
    private string? _docDescription;
    private readonly List<Uri> _networkLinks = [];

    // Styles
    private readonly Dictionary<string, KmlStyle> _styles = new(StringComparer.Ordinal);
    private readonly Dictionary<string, string> _styleMaps = new(StringComparer.Ordinal);
    private KmlStyle? _currentStyle;
    private string? _currentStyleMapId;
    private string? _currentPairKey;
    private string? _currentPairStyleUrl;

    // Folders
    private sealed class FolderBuilder
    {
        public Guid Id { get; } = Guid.NewGuid();
        public string Name { get; set; } = string.Empty;
        public List<RawPlacemark> Placemarks { get; } = [];
    }

    private sealed class RawPlacemark
    {
        public string Name { get; set; } = string.Empty;
        public string? Address { get; set; }
        public string? Description { get; set; }
        public string? StyleUrl { get; set; }
        public KmlStyle? InlineStyle { get; set; }
        public List<KmlExtendedField> ExtendedData { get; } = [];
        public List<KmlGeometry> Geometries { get; } = [];
    }

    private readonly Stack<FolderBuilder> _folderStack = new();
    private readonly List<FolderBuilder> _completedFolders = [];
    private readonly List<RawPlacemark> _rootPlacemarks = [];

    // Current Placemark
    private RawPlacemark? _currentPlacemark;
    private string? _currentDataFieldName;

    // Current Geometry
    private bool _inMultiGeometry;
    private List<KmlGeometry> _multiGeometries = [];
    private bool _inOuterBoundary;
    private bool _inInnerBoundary;
    private List<GeoCoordinate> _currentPolygonOuter = [];
    private List<List<GeoCoordinate>> _currentPolygonInners = [];

    // NetworkLink
    private bool _inNetworkLink;

    public KmlXmlParser(IReadOnlyDictionary<string, string> images, string sourcePath)
    {
        _images = images;
        _sourcePath = sourcePath;
    }

    public KmlParseOutput Parse(byte[] data)
    {
        try
        {
            using MemoryStream ms = new(data);
            XmlReaderSettings settings = new()
            {
                DtdProcessing = DtdProcessing.Ignore,
                IgnoreComments = true,
                IgnoreProcessingInstructions = true,
                CheckCharacters = false,
                NameTable = new NameTable(),
            };

            // Use XmlParserContext or Namespaces=false by stripping prefix via LocalName logic
            using XmlTextReader textReader = new(ms)
            {
                Namespaces = false,
                DtdProcessing = DtdProcessing.Ignore,
            };

            while (textReader.Read())
            {
                switch (textReader.NodeType)
                {
                    case XmlNodeType.Element:
                        {
                            string tag = LocalTagName(textReader.Name);
                            bool isEmpty = textReader.IsEmptyElement;
                            Dictionary<string, string> attrs = new(StringComparer.Ordinal);
                            if (textReader.HasAttributes)
                            {
                                while (textReader.MoveToNextAttribute())
                                {
                                    attrs[textReader.Name] = textReader.Value;
                                }
                                textReader.MoveToElement();
                            }

                            OnStartElement(tag, attrs);
                            if (isEmpty)
                            {
                                OnEndElement(tag);
                            }
                            break;
                        }

                    case XmlNodeType.Text:
                    case XmlNodeType.CDATA:
                    case XmlNodeType.SignificantWhitespace:
                        _currentText.Append(textReader.Value);
                        break;

                    case XmlNodeType.EndElement:
                        OnEndElement(LocalTagName(textReader.Name));
                        break;
                }
            }
        }
        catch (XmlException ex)
        {
            throw new KmzLoaderException($"KMLの解析に失敗しました: {ex.Message}", ex);
        }

        if (_rootPlacemarks.Count > 0)
        {
            FolderBuilder rootFolder = new()
            {
                Name = string.IsNullOrEmpty(_docTitle) ? "プレースマーク" : _docTitle,
            };
            rootFolder.Placemarks.AddRange(_rootPlacemarks);
            _completedFolders.Insert(0, rootFolder);
        }

        List<KmlFolder> builtFolders = [];
        for (int idx = 0; idx < _completedFolders.Count; idx++)
        {
            FolderBuilder fb = _completedFolders[idx];
            KmlColor fallbackColor = KmlColorParser.FallbackPalette[idx % KmlColorParser.FallbackPalette.Length];
            string folderName = string.IsNullOrEmpty(fb.Name) ? $"レイヤー {idx + 1}" : fb.Name;

            List<KmlPlacemark> builtPlacemarks = [];
            foreach (RawPlacemark rpm in fb.Placemarks)
            {
                (KmlColor color, double lineWidth, KmlColor polyColor, string? iconUri) =
                    ResolveStyle(rpm.StyleUrl, rpm.InlineStyle, fallbackColor);

                builtPlacemarks.Add(new KmlPlacemark
                {
                    Id = Guid.NewGuid(),
                    Name = string.IsNullOrEmpty(rpm.Name) ? "名称未設定" : rpm.Name,
                    FolderId = fb.Id,
                    FolderName = folderName,
                    Address = rpm.Address,
                    RawDescription = rpm.Description,
                    ExtendedData = rpm.ExtendedData,
                    StyleUrl = rpm.StyleUrl,
                    ResolvedColor = color,
                    LineWidth = lineWidth,
                    PolyFillColor = polyColor,
                    IconDataUri = iconUri,
                    Geometries = rpm.Geometries,
                });
            }

            KmlColor repColor = builtPlacemarks.FirstOrDefault()?.ResolvedColor ?? fallbackColor;
            string? repIcon = builtPlacemarks.Select(p => p.IconDataUri).FirstOrDefault(u => !string.IsNullOrEmpty(u));

            builtFolders.Add(new KmlFolder
            {
                Id = fb.Id,
                Name = folderName,
                Placemarks = builtPlacemarks,
                RepresentativeColor = repColor,
                RepresentativeIconDataUri = repIcon,
            });
        }

        string finalTitle = string.IsNullOrEmpty(_docTitle)
            ? Path.GetFileNameWithoutExtension(_sourcePath)
            : _docTitle;

        KmlDocument doc = new()
        {
            Title = finalTitle,
            Description = _docDescription,
            SourcePath = _sourcePath,
            NetworkLinkUrl = _networkLinks.FirstOrDefault(),
            Folders = builtFolders,
        };

        return new KmlParseOutput(doc, _networkLinks);
    }

    private (KmlColor Color, double LineWidth, KmlColor PolyColor, string? IconUri) ResolveStyle(
        string? styleUrl,
        KmlStyle? inlineStyle,
        KmlColor fallback)
    {
        KmlStyle? style = inlineStyle;
        string? targetId = styleUrl?.Trim().Replace("#", string.Empty, StringComparison.Ordinal);

        if (targetId is not null && _styleMaps.TryGetValue(targetId, out string? mapped))
        {
            targetId = mapped.Replace("#", string.Empty, StringComparison.Ordinal);
        }

        if (style is null && targetId is not null && _styles.TryGetValue(targetId, out KmlStyle? foundStyle))
        {
            style = foundStyle;
        }

        string? iconUri = null;
        if (!string.IsNullOrWhiteSpace(style?.IconHref))
        {
            string href = style.IconHref.Replace('\\', '/');
            if (_images.TryGetValue(href, out string? local))
            {
                iconUri = local;
            }
            else
            {
                string fileName = Path.GetFileName(href);
                if (!string.IsNullOrEmpty(fileName) && _images.TryGetValue(fileName, out string? byName))
                {
                    iconUri = byName;
                }
            }
        }

        KmlColor color =
            style?.IconColor ??
            style?.LineColor ??
            KmlColorParser.ExtractColorFromStyleId(targetId ?? styleUrl) ??
            fallback;

        double lineWidth = style?.LineWidth ?? 2.5;
        KmlColor polyColor = style?.PolyColor ?? color.WithAlpha(0.28);
        return (color, lineWidth, polyColor, iconUri);
    }

    private static string LocalTagName(string raw)
    {
        int colon = raw.LastIndexOf(':');
        return colon >= 0 && colon + 1 < raw.Length ? raw[(colon + 1)..] : raw;
    }

    private void OnStartElement(string tag, Dictionary<string, string> attrs)
    {
        _elementStack.Add(tag);
        _currentText.Clear();

        switch (tag)
        {
            case "Folder":
                _folderStack.Push(new FolderBuilder());
                break;
            case "Placemark":
                _currentPlacemark = new RawPlacemark();
                break;
            case "NetworkLink":
                _inNetworkLink = true;
                break;
            case "Style":
                string sid = attrs.TryGetValue("id", out string? idVal) ? idVal : Guid.NewGuid().ToString();
                _currentStyle = new KmlStyle { Id = sid };
                break;
            case "StyleMap":
                _currentStyleMapId = attrs.TryGetValue("id", out string? mapId) ? mapId : null;
                break;
            case "Pair":
                _currentPairKey = null;
                _currentPairStyleUrl = null;
                break;
            case "Data":
            case "SimpleData":
                _currentDataFieldName = attrs.TryGetValue("name", out string? fieldName) ? fieldName : null;
                break;
            case "MultiGeometry":
                _inMultiGeometry = true;
                _multiGeometries = [];
                break;
            case "Polygon":
                _currentPolygonOuter = [];
                _currentPolygonInners = [];
                break;
            case "outerBoundaryIs":
                _inOuterBoundary = true;
                break;
            case "innerBoundaryIs":
                _inInnerBoundary = true;
                break;
        }
    }

    private void OnEndElement(string tag)
    {
        string text = _currentText.ToString().Trim();
        string? parent = _elementStack.Count >= 2 ? _elementStack[^2] : null;

        switch (tag)
        {
            case "name":
                if (_currentPlacemark is not null && parent == "Placemark")
                {
                    _currentPlacemark.Name = text;
                }
                else if (_folderStack.Count > 0 && parent == "Folder")
                {
                    _folderStack.Peek().Name = text;
                }
                else if (parent == "Document" && string.IsNullOrEmpty(_docTitle))
                {
                    _docTitle = text;
                }
                break;

            case "address":
                if (_currentPlacemark is not null)
                {
                    _currentPlacemark.Address = text;
                }
                break;

            case "description":
                if (_currentPlacemark is not null && parent == "Placemark")
                {
                    _currentPlacemark.Description = text;
                }
                else if (parent == "Document")
                {
                    _docDescription = text;
                }
                break;

            case "styleUrl":
                if (_currentStyleMapId is not null && _elementStack.Contains("Pair"))
                {
                    _currentPairStyleUrl = text;
                }
                else if (_currentPlacemark is not null)
                {
                    _currentPlacemark.StyleUrl = text;
                }
                break;

            case "key":
                if (_currentStyleMapId is not null && parent == "Pair")
                {
                    _currentPairKey = text;
                }
                break;

            case "Pair":
                if (_currentStyleMapId is not null &&
                    _currentPairKey == "normal" &&
                    !string.IsNullOrEmpty(_currentPairStyleUrl))
                {
                    _styleMaps[_currentStyleMapId] = _currentPairStyleUrl;
                }
                _currentPairKey = null;
                _currentPairStyleUrl = null;
                break;

            case "StyleMap":
                _currentStyleMapId = null;
                break;

            case "href":
                if (_inNetworkLink && parent is "Link" or "Url")
                {
                    if (Uri.TryCreate(text, UriKind.Absolute, out Uri? url))
                    {
                        _networkLinks.Add(url);
                    }
                }
                else if (_currentStyle is not null && parent == "Icon")
                {
                    _currentStyle.IconHref = text;
                }
                break;

            case "color":
                if (_currentStyle is not null && KmlColorParser.ParseKmlHex(text) is KmlColor parsedColor)
                {
                    if (_elementStack.Contains("IconStyle"))
                    {
                        _currentStyle.IconColor = parsedColor;
                    }
                    else if (_elementStack.Contains("LineStyle"))
                    {
                        _currentStyle.LineColor = parsedColor;
                    }
                    else if (_elementStack.Contains("PolyStyle"))
                    {
                        _currentStyle.PolyColor = parsedColor;
                    }
                }
                break;

            case "width":
                if (_currentStyle is not null &&
                    _elementStack.Contains("LineStyle") &&
                    double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out double w))
                {
                    _currentStyle.LineWidth = w;
                }
                break;

            case "Style":
                if (_currentStyle is not null)
                {
                    if (_currentPlacemark is not null)
                    {
                        _currentPlacemark.InlineStyle = _currentStyle;
                    }
                    else
                    {
                        _styles[_currentStyle.Id] = _currentStyle;
                    }
                }
                _currentStyle = null;
                break;

            case "value":
                if (_currentDataFieldName is not null && _currentPlacemark is not null)
                {
                    _currentPlacemark.ExtendedData.Add(new KmlExtendedField(_currentDataFieldName, text));
                }
                break;

            case "SimpleData":
                if (_currentDataFieldName is not null && _currentPlacemark is not null)
                {
                    _currentPlacemark.ExtendedData.Add(new KmlExtendedField(_currentDataFieldName, text));
                    _currentDataFieldName = null;
                }
                break;

            case "Data":
                _currentDataFieldName = null;
                break;

            case "coordinates":
                List<GeoCoordinate> coords = ParseCoordinates(text);
                if (_elementStack.Contains("Point") && coords.Count > 0)
                {
                    AppendGeometry(KmlGeometry.CreatePoint(coords[0]));
                }
                else if (_elementStack.Contains("LineString") && coords.Count > 0)
                {
                    AppendGeometry(KmlGeometry.CreateLineString(coords));
                }
                else if (_elementStack.Contains("Polygon"))
                {
                    if (_inOuterBoundary)
                    {
                        _currentPolygonOuter = coords;
                    }
                    else if (_inInnerBoundary && coords.Count > 0)
                    {
                        _currentPolygonInners.Add(coords);
                    }
                }
                break;

            case "outerBoundaryIs":
                _inOuterBoundary = false;
                break;

            case "innerBoundaryIs":
                _inInnerBoundary = false;
                break;

            case "Polygon":
                if (_currentPolygonOuter.Count > 0)
                {
                    AppendGeometry(KmlGeometry.CreatePolygon(_currentPolygonOuter, _currentPolygonInners));
                }
                _currentPolygonOuter = [];
                _currentPolygonInners = [];
                break;

            case "MultiGeometry":
                _inMultiGeometry = false;
                if (_multiGeometries.Count > 0)
                {
                    _currentPlacemark?.Geometries.Add(KmlGeometry.CreateMulti(_multiGeometries));
                }
                _multiGeometries = [];
                break;

            case "Placemark":
                if (_currentPlacemark is not null)
                {
                    if (_folderStack.Count > 0)
                    {
                        _folderStack.Peek().Placemarks.Add(_currentPlacemark);
                    }
                    else
                    {
                        _rootPlacemarks.Add(_currentPlacemark);
                    }
                }
                _currentPlacemark = null;
                break;

            case "Folder":
                if (_folderStack.Count > 0)
                {
                    FolderBuilder finished = _folderStack.Pop();
                    if (finished.Placemarks.Count > 0)
                    {
                        _completedFolders.Add(finished);
                    }
                }
                break;

            case "NetworkLink":
                _inNetworkLink = false;
                break;
        }

        if (_elementStack.Count > 0)
        {
            _elementStack.RemoveAt(_elementStack.Count - 1);
        }
        _currentText.Clear();
    }

    private void AppendGeometry(KmlGeometry geom)
    {
        if (_inMultiGeometry)
        {
            _multiGeometries.Add(geom);
        }
        else
        {
            _currentPlacemark?.Geometries.Add(geom);
        }
    }

    public static List<GeoCoordinate> ParseCoordinates(string raw)
    {
        List<GeoCoordinate> result = [];
        string[] tuples = raw.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        foreach (string tuple in tuples)
        {
            string[] nums = tuple.Split(',');
            if (nums.Length >= 2 &&
                double.TryParse(nums[0], NumberStyles.Float, CultureInfo.InvariantCulture, out double lng) &&
                double.TryParse(nums[1], NumberStyles.Float, CultureInfo.InvariantCulture, out double lat) &&
                lat is >= -90.0 and <= 90.0 &&
                lng is >= -180.0 and <= 180.0)
            {
                result.Add(new GeoCoordinate(lat, lng));
            }
        }
        return result;
    }
}
