namespace KMZViewer.Core;

public static class VerifyRunner
{
    public static async Task<int> RunAsync(string filePath, TextWriter output, TextWriter error)
    {
        try
        {
            KmlDocument doc = await KmzLoader.LoadAsync(
                filePath,
                msg => output.WriteLine($"[STATUS] {msg}")).ConfigureAwait(false);

            output.WriteLine($"[OK] Title: {doc.Title}");
            output.WriteLine($"[OK] Folders: {doc.Folders.Count}");
            foreach (KmlFolder f in doc.Folders)
            {
                int withCoord = f.Placemarks.Count(p => p.Coordinate is not null);
                output.WriteLine($"  - {f.Name}: {f.Placemarks.Count} placemarks ({withCoord} with coordinates)");
            }
            output.WriteLine($"[OK] Total: {doc.GeocodedPlacemarks}/{doc.TotalPlacemarks} geocoded");
            return 0;
        }
        catch (Exception ex)
        {
            error.WriteLine($"[ERROR] {ex.Message}");
            return 1;
        }
    }
}
