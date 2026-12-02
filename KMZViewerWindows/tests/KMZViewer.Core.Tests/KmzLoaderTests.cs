using System.IO.Compression;
using System.Text;
using KMZViewer.Core;
using Xunit;

namespace KMZViewer.Core.Tests;

public class KmzLoaderTests
{
    [Fact]
    public void ParseKmlHex_ParsesAabbggrrAndRrggbb()
    {
        // KML AABBGGRR: alpha=FF, blue=D1, green=88, red=02 -> RGB(2, 136, 209)
        KmlColor? c8 = KmlColorParser.ParseKmlHex("ffD18802");
        Assert.NotNull(c8);
        Assert.Equal("#0288D1", c8.Value.ToHexRgb());
        Assert.Equal(255, c8.Value.A);

        // Standard 6-char RRGGBB
        KmlColor? c6 = KmlColorParser.ParseKmlHex("#E63836");
        Assert.NotNull(c6);
        Assert.Equal("#E63836", c6.Value.ToHexRgb());

        // Style ID extraction (Google My Maps format)
        KmlColor? fromId = KmlColorParser.ExtractColorFromStyleId("#icon-1899-0288D1-normal");
        Assert.NotNull(fromId);
        Assert.Equal("#0288D1", fromId.Value.ToHexRgb());
    }

    [Fact]
    public async Task LoadFromBytes_ParsesKmlFoldersStylesGeometriesAndExtendedData()
    {
        const string kml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <kml xmlns="http://www.opengis.net/kml/2.2">
              <Document>
                <name>テストマップ</name>
                <Style id="s1">
                  <IconStyle><color>ff0000ff</color></IconStyle>
                  <LineStyle><color>ff00ff00</color><width>4</width></LineStyle>
                  <PolyStyle><color>80ff0000</color></PolyStyle>
                </Style>
                <StyleMap id="sm1">
                  <Pair><key>normal</key><styleUrl>#s1</styleUrl></Pair>
                </StyleMap>
                <Folder>
                  <name>事業所一覧</name>
                  <Placemark>
                    <name>東京拠点</name>
                    <address>東京都千代田区1-1-1</address>
                    <description><![CDATA[説明1<br/>説明2]]></description>
                    <styleUrl>#sm1</styleUrl>
                    <ExtendedData>
                      <Data name="種別"><value>ワークス</value></Data>
                      <Data name="空欄"><value>   </value></Data>
                    </ExtendedData>
                    <Point><coordinates>139.767125,35.681236,0</coordinates></Point>
                  </Placemark>
                  <Placemark>
                    <name>ルートとエリア</name>
                    <MultiGeometry>
                      <LineString><coordinates>139.70,35.68 139.75,35.69</coordinates></LineString>
                      <Polygon>
                        <outerBoundaryIs><LinearRing><coordinates>139.70,35.68 139.71,35.68 139.71,35.69 139.70,35.68</coordinates></LinearRing></outerBoundaryIs>
                      </Polygon>
                    </MultiGeometry>
                  </Placemark>
                </Folder>
              </Document>
            </kml>
            """;

        KmlDocument doc = await KmzLoader.LoadFromBytesAsync(Encoding.UTF8.GetBytes(kml), "sample.kml");

        Assert.Equal("テストマップ", doc.Title);
        Assert.Single(doc.Folders);
        Assert.Equal(2, doc.TotalPlacemarks);
        Assert.Equal(2, doc.GeocodedPlacemarks);

        KmlPlacemark first = doc.Folders[0].Placemarks[0];
        Assert.Equal("東京拠点", first.Name);
        Assert.Equal("#FF0000", first.ResolvedColor.ToHexRgb());
        Assert.Equal(4.0, first.LineWidth);
        Assert.Equal("説明1\n説明2", first.CleanedDescription);
        Assert.Single(first.NonEmptyExtendedData);
        Assert.Equal("ワークス", first.NonEmptyExtendedData[0].Value);
        Assert.NotNull(first.Coordinate);
        Assert.Equal(35.681236, first.Coordinate!.Value.Latitude, 5);
        Assert.Equal(139.767125, first.Coordinate!.Value.Longitude, 5);

        KmlPlacemark second = doc.Folders[0].Placemarks[1];
        Assert.Single(second.Geometries);
        Assert.Equal(KmlGeometryKind.MultiGeometry, second.Geometries[0].Kind);
        Assert.Equal(2, second.Geometries[0].Children.Count);

        DocumentDto dto = DocumentDto.FromModel(doc);
        Assert.Equal("テストマップ", dto.Title);
        Assert.Equal(2, dto.Folders[0].Placemarks.Count);
    }

    [Fact]
    public async Task LoadFromBytes_ExtractsKmzArchiveAndEmbeddedIcons()
    {
        const string kml = """
            <?xml version="1.0" encoding="UTF-8"?>
            <kml xmlns="http://www.opengis.net/kml/2.2">
              <Document>
                <name>アイコンテスト</name>
                <Style id="pinStyle">
                  <IconStyle><Icon><href>images/pin.png</href></Icon></IconStyle>
                </Style>
                <Placemark>
                  <name>ピン1</name>
                  <styleUrl>#pinStyle</styleUrl>
                  <Point><coordinates>139.7,35.6,0</coordinates></Point>
                </Placemark>
              </Document>
            </kml>
            """;

        byte[] fakePng = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
        using MemoryStream zipMs = new();
        using (ZipArchive zip = new(zipMs, ZipArchiveMode.Create, leaveOpen: true))
        {
            ZipArchiveEntry docEntry = zip.CreateEntry("doc.kml");
            using (StreamWriter writer = new(docEntry.Open(), Encoding.UTF8))
            {
                writer.Write(kml);
            }

            ZipArchiveEntry iconEntry = zip.CreateEntry("images/pin.png");
            using (Stream s = iconEntry.Open())
            {
                s.Write(fakePng, 0, fakePng.Length);
            }
        }

        KmlDocument doc = await KmzLoader.LoadFromBytesAsync(zipMs.ToArray(), "icon_test.kmz");

        Assert.Equal("アイコンテスト", doc.Title);
        Assert.Single(doc.Folders);
        Assert.Single(doc.Folders[0].Placemarks);
        string? dataUri = doc.Folders[0].Placemarks[0].IconDataUri;
        Assert.NotNull(dataUri);
        Assert.StartsWith("data:image/png;base64,", dataUri);
    }

    [Fact]
    public void ApplyGoogleMyMapsPageData_EnrichesMissingCoordinates()
    {
        KmlDocument doc = new()
        {
            Title = "マイマップ",
            Folders =
            [
                new KmlFolder
                {
                    Name = "ワークス",
                    Placemarks =
                    [
                        new KmlPlacemark { Name = "武蔵浦和", FolderName = "ワークス" },
                    ],
                },
            ],
        };

        // Construct minimal _pageData structure matching Google My Maps format
        string innerJson = """
            [
              null,
              [
                null, null, null, null, null, null,
                [
                  [
                    null, null, "ワークス", null, null, null, null, null, null, null, null, null,
                    [
                      [
                        null, null, null, null, null, null, null, null, null, null, null, null, null,
                        [
                          [
                            [
                              null,
                              [[[35.8456, 139.6467]]],
                              null, null, null,
                              [[null, ["武蔵浦和"]]]
                            ]
                          ]
                        ]
                      ]
                    ]
                  ]
                ]
              ]
            ]
            """;
        string escapedLiteral = System.Text.Json.JsonSerializer.Serialize(innerJson);
        string html = $"<html><script>var _pageData = {escapedLiteral};</script></html>";

        KmzLoader.ApplyGoogleMyMapsPageData(doc, html);

        Assert.Equal(1, doc.GeocodedPlacemarks);
        GeoCoordinate? coord = doc.Folders[0].Placemarks[0].Coordinate;
        Assert.NotNull(coord);
        Assert.Equal(35.8456, coord!.Value.Latitude, 4);
        Assert.Equal(139.6467, coord!.Value.Longitude, 4);
    }

    [Fact]
    public void ExtractGoogleMyMapsId_ParsesMidParameter()
    {
        Uri uri = new("https://www.google.com/maps/d/kml?mid=1nfhCKbug05vR3zuyYrw6c5UsgBkGDpc");
        Assert.Equal("1nfhCKbug05vR3zuyYrw6c5UsgBkGDpc", KmzLoader.ExtractGoogleMyMapsId(uri));
        Assert.Null(KmzLoader.ExtractGoogleMyMapsId(new Uri("https://example.com/test.kml")));
    }
}
