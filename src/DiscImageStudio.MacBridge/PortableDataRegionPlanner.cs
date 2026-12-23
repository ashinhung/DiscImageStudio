using DiscImageStudio.BluRay;
using DiscImageStudio.Cd;
using DiscImageStudio.Core;
using DiscImageStudio.Dvd;
using DiscImageStudio.Iso;
using DvdImageSolver.Encoding;

namespace DiscImageStudio.MacBridge;

public sealed record DataRegionMm(double InnerRadiusMm, double OuterRadiusMm);

public sealed record DataRegionPlanResult(
    IReadOnlyList<DataRegionMm> Regions,
    int FileCount,
    long DrawingStartSector,
    long DrawingEndSectorExclusive,
    double OutputOuterRadiusMm,
    bool CapacityExceeded = false,
    string? ErrorMessage = null);

/// <summary>Computes exact occupied filesystem annuli (in mm) for CD, DVD, and Blu-ray
/// using the exact same layout planners as the Windows app and export engines.</summary>
public static class PortableDataRegionPlanner
{
    public static DataRegionPlanResult Compute(
        OpticalDiscFamily family,
        string directory,
        string volumeLabel,
        bool filesAtOuterRing,
        long totalSectors,
        long? usableSectors,
        double innerRadiusMm,
        double outerRadiusMm,
        double pitchLinear,
        double pitchQuadratic,
        double pitchCubic)
    {
        if (string.IsNullOrWhiteSpace(directory) || !Directory.Exists(directory))
        {
            return new([], 0, 0, usableSectors ?? totalSectors, outerRadiusMm);
        }

        try
        {
            return family switch
            {
                OpticalDiscFamily.Dvd => ComputeDvd(
                    directory, volumeLabel, filesAtOuterRing, totalSectors, usableSectors,
                    innerRadiusMm, outerRadiusMm, pitchLinear, pitchQuadratic, pitchCubic),
                OpticalDiscFamily.BluRay => ComputeBluRay(
                    directory, volumeLabel, filesAtOuterRing, totalSectors, usableSectors,
                    innerRadiusMm, outerRadiusMm, pitchLinear, pitchQuadratic, pitchCubic),
                _ => ComputeCd(
                    directory, volumeLabel, filesAtOuterRing, totalSectors, usableSectors,
                    innerRadiusMm, outerRadiusMm, pitchLinear, pitchQuadratic, pitchCubic),
            };
        }
        catch (ArgumentException ex) when (IsCapacityExceeded(ex))
        {
            return new([], 0, 0, usableSectors ?? totalSectors, outerRadiusMm, CapacityExceeded: true, ErrorMessage: ex.Message);
        }
    }

    private static DataRegionPlanResult ComputeCd(
        string directory, string volumeLabel, bool filesAtOuterRing,
        long totalSectors, long? usableSectors, double innerRadiusMm, double outerRadiusMm,
        double pitchLinear, double pitchQuadratic, double pitchCubic)
    {
        CdDiscParameters parameters = new(
            innerRadiusMm, outerRadiusMm, totalSectors,
            PitchLinear: pitchLinear, PitchQuadratic: pitchQuadratic, PitchCubic: pitchCubic,
            UsableSectors: usableSectors);
        CdDataLayoutPlan plan = CdDataImageGenerator.PrepareLayout(directory, parameters, volumeLabel, filesAtOuterRing);
        var regions = IsoDataRegions(
            parameters.InnerRadiusMm, parameters.OuterRadiusMm,
            plan.MetadataEndLbaExclusive, plan.FileDataStartLba, plan.DataEndLbaExclusive,
            FilesystemMetadataBudget.ReserveSectors(plan.FileCount),
            lba => parameters.RadiusFromByte((long)lba * CdDiscParameters.BytesPerSector));
        return new(regions, plan.FileCount, plan.DrawingStartLba, plan.DrawingEndLbaExclusive, parameters.OutputOuterRadiusMm);
    }

    private static DataRegionPlanResult ComputeDvd(
        string directory, string volumeLabel, bool filesAtOuterRing,
        long totalSectors, long? usableSectors, double innerRadiusMm, double outerRadiusMm,
        double pitchLinear, double pitchQuadratic, double pitchCubic)
    {
        uint total = checked((uint)totalSectors);
        uint? usable = usableSectors.HasValue ? checked((uint)usableSectors.Value) : null;
        DvdStreamingOptions options = new(
            total, innerRadiusMm, outerRadiusMm,
            PitchLinear: pitchLinear, PitchQuadratic: pitchQuadratic, PitchCubic: pitchCubic,
            UsableSectors: usable);
        DvdHybridStreamingPlan plan = DvdStreamingGenerator.PrepareHybrid(directory, options, volumeLabel, filesAtOuterRing);

        double length = total * (double)DvdEccBlockEncoder.ChannelBitsPerSector
            * DvdStreamingOptions.StandardChannelBitLengthNm * 1e-6;
        DvdTrackGeometry geometry = DvdTrackGeometry.Create(
            innerRadiusMm, outerRadiusMm, length, pitchLinear, pitchQuadratic, pitchCubic);
        var regions = IsoDataRegions(
            innerRadiusMm, outerRadiusMm,
            plan.MetadataEndLbaExclusive, plan.FileDataStartLba, plan.FilesystemEndLbaExclusive,
            FilesystemMetadataBudget.ReserveSectors(plan.FileCount),
            lba => geometry.RadiusAtArcLength(length * lba / total));
        return new(regions, plan.FileCount, plan.DrawingStartLba, plan.DrawingEndLbaExclusive, options.OutputOuterRadiusMm);
    }

    private static DataRegionPlanResult ComputeBluRay(
        string directory, string volumeLabel, bool filesAtOuterRing,
        long totalSectors, long? usableSectors, double innerRadiusMm, double outerRadiusMm,
        double pitchLinear, double pitchQuadratic, double pitchCubic)
    {
        BluRayDiscParameters disc = new(
            checked((uint)totalSectors), 1, innerRadiusMm, outerRadiusMm,
            PitchLinear: pitchLinear, PitchQuadratic: pitchQuadratic, PitchCubic: pitchCubic,
            UsableSectors: usableSectors.HasValue ? checked((uint)usableSectors.Value) : null);
        BluRayIsoPlan plan = BluRayIsoGenerator.PrepareDrawing(disc, directory, volumeLabel, filesAtOuterRing: filesAtOuterRing);

        int reserve = FilesystemMetadataBudget.ReserveSectors(plan.FileCount);
        double startSector = filesAtOuterRing
            ? Math.Max(0, (double)plan.PartitionStartSector - reserve)
            : plan.PartitionStartSector;
        double endSector = filesAtOuterRing
            ? plan.DataEndSectorExclusive
            : Math.Min(plan.DataEndSectorExclusive + (double)reserve, disc.OutputSectors);
        BluRayTrackGeometry geometry = new(disc);
        double innerMm = geometry.AtSector(startSector).RadiusMm;
        double outerMm = geometry.AtSector(endSector).RadiusMm;
        IReadOnlyList<DataRegionMm> regions = outerMm > innerMm
            ? [new DataRegionMm(innerMm, Math.Min(outerMm, disc.OuterRadiusMm))]
            : [];
        return new(regions, plan.FileCount, plan.DrawingStartSector, plan.DrawingEndSectorExclusive, disc.OutputOuterRadiusMm);
    }

    private static IReadOnlyList<DataRegionMm> IsoDataRegions(
        double innerMm, double outerMm,
        uint metadataEndLba, uint fileDataStartLba, uint dataEndLbaExclusive,
        int reserveSectors, Func<uint, double> radiusAtLba)
    {
        uint metadataEnd = checked(metadataEndLba + (uint)reserveSectors);
        double metadataOuter = radiusAtLba(metadataEnd);
        List<DataRegionMm> regions = new(2);
        if (metadataOuter > innerMm)
            regions.Add(new(innerMm, metadataOuter));

        if (fileDataStartLba < dataEndLbaExclusive)
        {
            double fileInner = radiusAtLba(fileDataStartLba);
            double fileOuter = radiusAtLba(dataEndLbaExclusive);
            if (fileDataStartLba <= metadataEnd)
            {
                DataRegionMm merged = new(innerMm, Math.Max(metadataOuter, fileOuter));
                if (regions.Count > 0)
                    regions[0] = merged;
                else
                    regions.Add(merged);
            }
            else if (fileOuter > fileInner)
            {
                regions.Add(new(fileInner, fileOuter));
            }
        }

        return regions
            .Select(r => new DataRegionMm(
                Math.Clamp(r.InnerRadiusMm, innerMm, outerMm),
                Math.Clamp(r.OuterRadiusMm, innerMm, outerMm)))
            .Where(r => r.OuterRadiusMm > r.InnerRadiusMm)
            .ToList();
    }

    private static bool IsCapacityExceeded(ArgumentException exception) =>
        exception.Message.Contains("leaves no CD sectors for drawing", StringComparison.Ordinal)
        || exception.Message.Contains("no complete ECC Block for drawing", StringComparison.Ordinal)
        || exception.Message.Contains("must leave at least", StringComparison.Ordinal)
        || exception.Message.Contains("exceed the disc capacity", StringComparison.Ordinal)
        || exception.Message.Contains("disc has only", StringComparison.Ordinal)
        || exception.Message.Contains("no complete drawing cluster", StringComparison.Ordinal)
        || exception.Message.Contains("too small for filesystem metadata", StringComparison.Ordinal)
        || exception.Message.Contains("UDF drawing volumes need at least", StringComparison.Ordinal)
        || exception.Message.Contains("larger than 4 GiB", StringComparison.Ordinal);
}
