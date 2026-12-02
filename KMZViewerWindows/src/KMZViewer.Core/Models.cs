using System.Globalization;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;

namespace KMZViewer.Core;

public readonly record struct KmlColor(byte R, byte G, byte B, byte A = 255)
{
    public string ToHexRgb() => $"#{R:X2}{G:X2}{B:X2}";

    public string ToCssRgba()
    {
        if (A == 255)
        {
            return ToHexRgb();
        }
        double alpha = Math.Round(A / 255.0, 3);
        return string.Create(CultureInfo.InvariantCulture, $"rgba({R},{G},{B},{alpha})");
    }

    public KmlColor WithAlpha(double alpha)
    {
        byte a = (byte)Math.Clamp((int)Math.Round(alpha * 255.0), 0, 255);
        return new KmlColor(R, G, B, a);
    }
}

public static class KmlColorParser
{
    /// <summary>
    /// Parses KML color format AABBGGRR (8 hex chars) or standard RRGGBB (6 hex chars).
    /// </summary>
    public static KmlColor? ParseKmlHex(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw))
        {
            return null;
        }

        string cleaned = raw.Trim().Replace("#", string.Empty, StringComparison.Ordinal);
        if (cleaned.Length == 8 && ulong.TryParse(cleaned, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out ulong val8))
        {
            byte a = (byte)((val8 >> 24) & 0xFF);
            byte b = (byte)((val8 >> 16) & 0xFF);
            byte g = (byte)((val8 >> 8) & 0xFF);
            byte r = (byte)(val8 & 0xFF);
            return new KmlColor(r, g, b, a > 0 ? a : (byte)255);
        }

        if (cleaned.Length == 6 && ulong.TryParse(cleaned, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out ulong val6))
        {
            byte r = (byte)((val6 >> 16) & 0xFF);
            byte g = (byte)((val6 >> 8) & 0xFF);
            byte b = (byte)(val6 & 0xFF);
            return new KmlColor(r, g, b, 255);
        }

        return null;
    }

    /// <summary>
    /// Extracts embedded RRGGBB from Google My Maps style IDs such as "#icon-1899-0288D1-normal".
    /// </summary>
    public static KmlColor? ExtractColorFromStyleId(string? styleId)
    {
        if (string.IsNullOrWhiteSpace(styleId))
        {
            return null;
        }

        string[] parts = styleId.Replace("#", string.Empty, StringComparison.Ordinal).Split('-', StringSplitOptions.RemoveEmptyEntries);
        foreach (string part in parts)
        {
            if (part.Length == 6 && part.All(Uri.IsHexDigit))
            {
                return ParseKmlHex(part);
            }
        }
        return null;
    }

    public static readonly KmlColor[] FallbackPalette =
    [
        new(230, 56, 54),   // Red
        new(3, 135, 209),   // Blue
        new(125, 179, 66),  // Green
        new(230, 82, 0),    // Orange
        new(156, 38, 176),  // Purple
        new(245, 194, 13),  // Yellow
        new(120, 84, 71),   // Brown
    ];
}

public sealed class KmlStyle
{
    public string Id { get; set; } = string.Empty;
    public string? IconHref { get; set; }
    public KmlColor? IconColor { get; set; }
    public KmlColor? LineColor { get; set; }
    public double LineWidth { get; set; } = 2.0;
    public KmlColor? PolyColor { get; set; }
    public bool PolyFill { get; set; } = true;
}

public sealed record KmlExtendedField(string Name, string Value);

public readonly record struct GeoCoordinate(double Latitude, double Longitude);

public enum KmlGeometryKind
{
    Point,
    LineString,
    Polygon,
    MultiGeometry,
}

public sealed class KmlGeometry
{
    public KmlGeometryKind Kind { get; init; }
    public GeoCoordinate? Point { get; init; }
    public List<GeoCoordinate> Coordinates { get; init; } = [];
    public List<List<GeoCoordinate>> InnerRings { get; init; } = [];
    public List<KmlGeometry> Children { get; init; } = [];

    public static KmlGeometry CreatePoint(GeoCoordinate coord) => new()
    {
        Kind = KmlGeometryKind.Point,
        Point = coord,
    };

    public static KmlGeometry CreateLineString(List<GeoCoordinate> coords) => new()
    {
        Kind = KmlGeometryKind.LineString,
        Coordinates = coords,
    };

    public static KmlGeometry CreatePolygon(List<GeoCoordinate> outer, List<List<GeoCoordinate>> inners) => new()
    {
        Kind = KmlGeometryKind.Polygon,
        Coordinates = outer,
        InnerRings = inners,
    };

    public static KmlGeometry CreateMulti(List<KmlGeometry> children) => new()
    {
        Kind = KmlGeometryKind.MultiGeometry,
        Children = children,
    };

    public GeoCoordinate? PrimaryCoordinate
    {
        get
        {
            switch (Kind)
            {
                case KmlGeometryKind.Point:
                    return Point;
                case KmlGeometryKind.LineString:
                    return Coordinates.Count == 0 ? null : Coordinates[Coordinates.Count / 2];
                case KmlGeometryKind.Polygon:
                    if (Coordinates.Count == 0)
                    {
                        return null;
                    }
                    double lat = Coordinates.Average(c => c.Latitude);
                    double lng = Coordinates.Average(c => c.Longitude);
                    return new GeoCoordinate(lat, lng);
                case KmlGeometryKind.MultiGeometry:
                    foreach (KmlGeometry child in Children)
                    {
                        if (child.PrimaryCoordinate is GeoCoordinate c)
                        {
                            return c;
                        }
                    }
                    return null;
                default:
                    return null;
            }
        }
    }

    public IEnumerable<GeoCoordinate> AllCoordinates
    {
        get
        {
            switch (Kind)
            {
                case KmlGeometryKind.Point:
                    if (Point is GeoCoordinate pt)
                    {
                        yield return pt;
                    }
                    break;
                case KmlGeometryKind.LineString:
                    foreach (GeoCoordinate c in Coordinates)
                    {
                        yield return c;
                    }
                    break;
                case KmlGeometryKind.Polygon:
                    foreach (GeoCoordinate c in Coordinates)
                    {
                        yield return c;
                    }
                    foreach (List<GeoCoordinate> inner in InnerRings)
                    {
                        foreach (GeoCoordinate c in inner)
                        {
                            yield return c;
                        }
                    }
                    break;
                case KmlGeometryKind.MultiGeometry:
                    foreach (KmlGeometry child in Children)
                    {
                        foreach (GeoCoordinate c in child.AllCoordinates)
                        {
                            yield return c;
                        }
                    }
                    break;
            }
        }
    }
}

public sealed partial class KmlPlacemark
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public string Name { get; set; } = string.Empty;
    public Guid FolderId { get; set; }
    public string FolderName { get; set; } = string.Empty;
    public string? Address { get; set; }
    public string? RawDescription { get; set; }
    public List<KmlExtendedField> ExtendedData { get; set; } = [];
    public string? StyleUrl { get; set; }
    public KmlColor ResolvedColor { get; set; }
    public double LineWidth { get; set; } = 2.5;
    public KmlColor? PolyFillColor { get; set; }
    public string? IconDataUri { get; set; }
    public List<KmlGeometry> Geometries { get; set; } = [];

    public GeoCoordinate? Coordinate
    {
        get
        {
            foreach (KmlGeometry g in Geometries)
            {
                if (g.PrimaryCoordinate is GeoCoordinate c)
                {
                    return c;
                }
            }
            return null;
        }
    }

    public string? CleanedDescription
    {
        get
        {
            if (string.IsNullOrWhiteSpace(RawDescription))
            {
                return null;
            }
            string withBreaks = BreakTagRegex().Replace(RawDescription.Trim(), "\n");
            string stripped = HtmlTagRegex().Replace(withBreaks, string.Empty);
            string decoded = System.Net.WebUtility.HtmlDecode(stripped).Trim();
            return string.IsNullOrEmpty(decoded) ? null : decoded;
        }
    }

    public List<KmlExtendedField> NonEmptyExtendedData =>
        ExtendedData.Where(f => !string.IsNullOrWhiteSpace(f.Value)).ToList();

    public string SubtitleSummary
    {
        get
        {
            if (!string.IsNullOrWhiteSpace(Address))
            {
                return Address;
            }
            string? loc = ExtendedData.FirstOrDefault(f => f.Name is "所在地" or "住所")?.Value;
            if (!string.IsNullOrWhiteSpace(loc))
            {
                return loc;
            }
            string? pref = ExtendedData.FirstOrDefault(f => f.Name == "都道府県")?.Value;
            if (!string.IsNullOrWhiteSpace(pref))
            {
                string city = ExtendedData.FirstOrDefault(f => f.Name == "市区町村")?.Value ?? string.Empty;
                return pref + city;
            }
            return FolderName;
        }
    }

    public string SearchableText
    {
        get
        {
            List<string> parts = [Name, FolderName];
            if (!string.IsNullOrWhiteSpace(Address))
            {
                parts.Add(Address);
            }
            foreach (KmlExtendedField f in ExtendedData)
            {
                if (!string.IsNullOrWhiteSpace(f.Value))
                {
                    parts.Add(f.Value);
                }
            }
            if (CleanedDescription is string desc)
            {
                parts.Add(desc);
            }
            return string.Join(" ", parts).ToLowerInvariant();
        }
    }

    [GeneratedRegex(@"<br\s*/?>|</p>", RegexOptions.IgnoreCase)]
    private static partial Regex BreakTagRegex();

    [GeneratedRegex(@"<[^>]+>")]
    private static partial Regex HtmlTagRegex();
}

public sealed class KmlFolder
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public string Name { get; set; } = string.Empty;
    public List<KmlPlacemark> Placemarks { get; set; } = [];
    public KmlColor RepresentativeColor { get; set; }
    public string? RepresentativeIconDataUri { get; set; }
}

public sealed class KmlDocument
{
    public string Title { get; set; } = string.Empty;
    public string? Description { get; set; }
    public string SourcePath { get; set; } = string.Empty;
    public string SourceFileName => Path.GetFileName(SourcePath);
    public Uri? NetworkLinkUrl { get; set; }
    public List<KmlFolder> Folders { get; set; } = [];

    public int TotalPlacemarks => Folders.Sum(f => f.Placemarks.Count);
    public int GeocodedPlacemarks => Folders.Sum(f => f.Placemarks.Count(p => p.Coordinate is not null));
}

// MARK: - Serializable DTOs for WebView2 bridge

public sealed class DocumentDto
{
    [JsonPropertyName("title")] public string Title { get; init; } = string.Empty;
    [JsonPropertyName("description")] public string? Description { get; init; }
    [JsonPropertyName("sourcePath")] public string SourcePath { get; init; } = string.Empty;
    [JsonPropertyName("sourceFileName")] public string SourceFileName { get; init; } = string.Empty;
    [JsonPropertyName("networkLinkUrl")] public string? NetworkLinkUrl { get; init; }
    [JsonPropertyName("totalPlacemarks")] public int TotalPlacemarks { get; init; }
    [JsonPropertyName("geocodedPlacemarks")] public int GeocodedPlacemarks { get; init; }
    [JsonPropertyName("folders")] public List<FolderDto> Folders { get; init; } = [];

    public static DocumentDto FromModel(KmlDocument doc) => new()
    {
        Title = doc.Title,
        Description = doc.Description,
        SourcePath = doc.SourcePath,
        SourceFileName = doc.SourceFileName,
        NetworkLinkUrl = doc.NetworkLinkUrl?.ToString(),
        TotalPlacemarks = doc.TotalPlacemarks,
        GeocodedPlacemarks = doc.GeocodedPlacemarks,
        Folders = doc.Folders.Select(FolderDto.FromModel).ToList(),
    };
}

public sealed class FolderDto
{
    [JsonPropertyName("id")] public string Id { get; init; } = string.Empty;
    [JsonPropertyName("name")] public string Name { get; init; } = string.Empty;
    [JsonPropertyName("color")] public string Color { get; init; } = "#0288D1";
    [JsonPropertyName("iconDataUri")] public string? IconDataUri { get; init; }
    [JsonPropertyName("placemarks")] public List<PlacemarkDto> Placemarks { get; init; } = [];

    public static FolderDto FromModel(KmlFolder folder) => new()
    {
        Id = folder.Id.ToString(),
        Name = folder.Name,
        Color = folder.RepresentativeColor.ToHexRgb(),
        IconDataUri = folder.RepresentativeIconDataUri,
        Placemarks = folder.Placemarks.Select(PlacemarkDto.FromModel).ToList(),
    };
}

public sealed class PlacemarkDto
{
    [JsonPropertyName("id")] public string Id { get; init; } = string.Empty;
    [JsonPropertyName("folderId")] public string FolderId { get; init; } = string.Empty;
    [JsonPropertyName("folderName")] public string FolderName { get; init; } = string.Empty;
    [JsonPropertyName("name")] public string Name { get; init; } = string.Empty;
    [JsonPropertyName("address")] public string? Address { get; init; }
    [JsonPropertyName("subtitleSummary")] public string SubtitleSummary { get; init; } = string.Empty;
    [JsonPropertyName("cleanedDescription")] public string? CleanedDescription { get; init; }
    [JsonPropertyName("searchableText")] public string SearchableText { get; init; } = string.Empty;
    [JsonPropertyName("color")] public string Color { get; init; } = "#0288D1";
    [JsonPropertyName("lineWidth")] public double LineWidth { get; init; } = 2.5;
    [JsonPropertyName("polyFillColor")] public string PolyFillColor { get; init; } = "rgba(2,136,209,0.28)";
    [JsonPropertyName("iconDataUri")] public string? IconDataUri { get; init; }
    [JsonPropertyName("coordinate")] public double[]? Coordinate { get; init; }
    [JsonPropertyName("extendedData")] public List<ExtendedFieldDto> ExtendedData { get; init; } = [];
    [JsonPropertyName("geometries")] public List<GeometryDto> Geometries { get; init; } = [];

    public static PlacemarkDto FromModel(KmlPlacemark pm) => new()
    {
        Id = pm.Id.ToString(),
        FolderId = pm.FolderId.ToString(),
        FolderName = pm.FolderName,
        Name = pm.Name,
        Address = pm.Address,
        SubtitleSummary = pm.SubtitleSummary,
        CleanedDescription = pm.CleanedDescription,
        SearchableText = pm.SearchableText,
        Color = pm.ResolvedColor.ToHexRgb(),
        LineWidth = pm.LineWidth,
        PolyFillColor = (pm.PolyFillColor ?? pm.ResolvedColor.WithAlpha(0.28)).ToCssRgba(),
        IconDataUri = pm.IconDataUri,
        Coordinate = pm.Coordinate is GeoCoordinate c ? [c.Latitude, c.Longitude] : null,
        ExtendedData = pm.NonEmptyExtendedData.Select(f => new ExtendedFieldDto(f.Name, f.Value)).ToList(),
        Geometries = pm.Geometries.Select(GeometryDto.FromModel).ToList(),
    };
}

public sealed record ExtendedFieldDto(
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("value")] string Value);

public sealed class GeometryDto
{
    [JsonPropertyName("kind")] public string Kind { get; init; } = "point";
    [JsonPropertyName("point")] public double[]? Point { get; init; }
    [JsonPropertyName("coordinates")] public List<double[]>? Coordinates { get; init; }
    [JsonPropertyName("innerRings")] public List<List<double[]>>? InnerRings { get; init; }
    [JsonPropertyName("primary")] public double[]? Primary { get; init; }
    [JsonPropertyName("children")] public List<GeometryDto>? Children { get; init; }

    public static GeometryDto FromModel(KmlGeometry g) => g.Kind switch
    {
        KmlGeometryKind.Point => new GeometryDto
        {
            Kind = "point",
            Point = g.Point is GeoCoordinate p ? [p.Latitude, p.Longitude] : null,
            Primary = g.PrimaryCoordinate is GeoCoordinate pr ? [pr.Latitude, pr.Longitude] : null,
        },
        KmlGeometryKind.LineString => new GeometryDto
        {
            Kind = "lineString",
            Coordinates = g.Coordinates.Select(c => new[] { c.Latitude, c.Longitude }).ToList(),
            Primary = g.PrimaryCoordinate is GeoCoordinate pr ? [pr.Latitude, pr.Longitude] : null,
        },
        KmlGeometryKind.Polygon => new GeometryDto
        {
            Kind = "polygon",
            Coordinates = g.Coordinates.Select(c => new[] { c.Latitude, c.Longitude }).ToList(),
            InnerRings = g.InnerRings.Select(r => r.Select(c => new[] { c.Latitude, c.Longitude }).ToList()).ToList(),
            Primary = g.PrimaryCoordinate is GeoCoordinate pr ? [pr.Latitude, pr.Longitude] : null,
        },
        KmlGeometryKind.MultiGeometry => new GeometryDto
        {
            Kind = "multi",
            Primary = g.PrimaryCoordinate is GeoCoordinate pr ? [pr.Latitude, pr.Longitude] : null,
            Children = g.Children.Select(FromModel).ToList(),
        },
        _ => new GeometryDto { Kind = "point" },
    };
}
