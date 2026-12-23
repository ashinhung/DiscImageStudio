using System.Numerics;
using DiscImageStudio.BluRay;
using DiscImageStudio.BluRay.Encoding;
using DiscImageStudio.Core;
using DiscImageStudio.ImageIO;
using DiscImageStudio.Services;

namespace DiscImageStudio.MacBridge;

/// <summary>Cross-platform Blu-ray projection, diffraction preview, and ISO readback renderer
/// using RasterCodec instead of WPF BitmapSource so macOS gets full parity.</summary>
public static class PortableBluRayPreview
{
    private const byte UnknownLevel = 128;
    private const int MaxReadSamplesPerBatch = 262_144;
    private static readonly Lazy<PayloadCell[]> PayloadCells = new(CreatePayloadCells);
    private static readonly Lazy<byte[][]> ScramblerBasis = new(CreateScramblerBasis);

    public static void RenderProjection(
        string sourcePath,
        string outputPath,
        BluRayDiscParameters disc,
        int outputSize,
        bool invert,
        ToneProfile? tone,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(disc);
        disc.Validate();
        Validate(disc, outputSize);
        cancellationToken.ThrowIfCancellationRequested();

        BluRayGray8Raster source = BluRayImageLoader.Load(sourcePath, tone, cancellationToken);
        BluRayTrackGeometry geometry = new(disc);
        double imageOuterRadiusMm = disc.OutputOuterRadiusMm;
        PixelProjection projection = new(disc, outputSize);
        byte[] pixels = new byte[checked(outputSize * outputSize * 4)];

        for (int y = 0; y < outputSize; y++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            for (int x = 0; x < outputSize; x++)
            {
                if (!projection.TryGetSector(x, y, out double sector))
                    continue;
                BluRayTrackPoint point = geometry.AtSector(sector);
                bool dark = source.SampleDiscPoint(point.Xmm, point.Ymm, imageOuterRadiusMm) < 128;
                SetPixel(pixels, y * outputSize + x, dark != invert ? (byte)0 : (byte)255);
            }
        }

        WritePng(outputPath, outputSize, pixels, cancellationToken);
    }

    public static void RenderCalibrationProjection(
        string sourcePath,
        string outputPath,
        BluRayDiscParameters generated,
        BluRayDiscParameters actual,
        uint drawingStartSector,
        uint drawingEndSectorExclusive,
        int outputSize,
        bool invert,
        ToneProfile? tone = null,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(generated);
        generated.Validate();
        Validate(actual, outputSize);
        if (drawingStartSector >= drawingEndSectorExclusive || drawingEndSectorExclusive > generated.OutputSectors)
            throw new ArgumentOutOfRangeException(nameof(drawingEndSectorExclusive), "Drawing range must lie inside generated disc.");

        cancellationToken.ThrowIfCancellationRequested();
        BluRayGray8Raster source = BluRayImageLoader.Load(sourcePath, tone, cancellationToken);
        BluRayTrackGeometry sourceGeometry = new(generated);
        double imageOuterRadiusMm = generated.OutputOuterRadiusMm;
        PixelProjection projection = new(actual, outputSize);
        byte[] pixels = new byte[checked(outputSize * outputSize * 4)];

        for (int y = 0; y < outputSize; y++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            for (int x = 0; x < outputSize; x++)
            {
                if (!projection.TryGetSector(x, y, out double sector))
                    continue;
                byte level = UnknownLevel;
                if (sector >= drawingStartSector && sector < drawingEndSectorExclusive)
                {
                    BluRayTrackPoint point = sourceGeometry.AtSector(sector);
                    bool dark = source.SampleDiscPoint(point.Xmm, point.Ymm, imageOuterRadiusMm) < 128;
                    level = dark != invert ? (byte)0 : (byte)255;
                }
                SetPixel(pixels, y * outputSize + x, level);
            }
        }

        WritePng(outputPath, outputSize, pixels, cancellationToken);
    }

    public static void RenderDiffractionProjection(
        string sourcePath,
        string outputPath,
        BluRayIsoPlan plan,
        double imageOuterRadiusMm,
        int outputSize,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(plan);
        Validate(plan.Disc, outputSize);

        BluRayDiffractionArtwork artwork = BluRayImageLoader.LoadDiffraction(
            sourcePath, plan.Disc, imageOuterRadiusMm, cancellationToken);
        BluRayTrackGeometry geometry = new(plan.Disc);
        PixelProjection projection = new(plan.Disc, outputSize);
        byte[] pixels = new byte[checked(outputSize * outputSize * 4)];

        for (int y = 0; y < outputSize; y++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            for (int x = 0; x < outputSize; x++)
            {
                if (!projection.TryGetSector(x, y, out double sector)
                    || sector < plan.DrawingStartSector
                    || sector >= plan.DrawingEndSectorExclusive)
                {
                    continue;
                }
                BluRayTrackPoint point = geometry.AtSector(sector);
                var (red, green, blue) = artwork.PreviewColorAt(point.Xmm, point.Ymm);
                int offset = (y * outputSize + x) * 4;
                pixels[offset] = blue;
                pixels[offset + 1] = green;
                pixels[offset + 2] = red;
                pixels[offset + 3] = 255;
            }
        }

        WritePng(outputPath, outputSize, pixels, cancellationToken);
    }

    public static void RenderReadback(
        string isoPath,
        string outputPath,
        BluRayDiscParameters actual,
        int outputSize,
        uint drawingStartSector = 0,
        uint? drawingEndSectorExclusive = null,
        CancellationToken cancellationToken = default)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(isoPath);
        Validate(actual, outputSize);
        uint drawingEnd = drawingEndSectorExclusive ?? actual.OutputSectors;
        if (drawingStartSector >= drawingEnd || drawingEnd > actual.OutputSectors)
            throw new ArgumentOutOfRangeException(nameof(drawingEndSectorExclusive), "Drawing range must lie inside disc.");

        cancellationToken.ThrowIfCancellationRequested();
        using FileStream source = new(
            Path.GetFullPath(isoPath),
            FileMode.Open,
            FileAccess.Read,
            FileShare.Read,
            bufferSize: 1,
            FileOptions.RandomAccess);
        if (source.Length != actual.ContentLength)
        {
            throw new ArgumentException(
                $"BD ISO length mismatch: expected {actual.ContentLength:N0} bytes, got {source.Length:N0} bytes.",
                nameof(isoPath));
        }

        PixelProjection projection = new(actual, outputSize);
        byte[] pixels = new byte[checked(outputSize * outputSize * 4)];
        List<ReadSample> samples = new(Math.Min(outputSize * outputSize, MaxReadSamplesPerBatch));
        PayloadCell[] cells = PayloadCells.Value;
        byte[] sectorBuffer = new byte[BluRayDiscParameters.BytesPerSector];
        long loadedSector = -1;
        byte[][] basis = ScramblerBasis.Value;

        for (int y = 0; y < outputSize; y++)
        {
            cancellationToken.ThrowIfCancellationRequested();
            for (int x = 0; x < outputSize; x++)
            {
                if (!projection.TryGetSector(x, y, out double sector))
                    continue;
                if (sector < drawingStartSector || sector >= drawingEnd)
                {
                    SetPixel(pixels, y * outputSize + x, UnknownLevel);
                    continue;
                }
                double clusterPosition = sector / BluRayDiscParameters.SectorsPerCluster;
                uint cluster = (uint)clusterPosition;
                double channel = (clusterPosition - cluster) * BluRayDiscParameters.ChannelBitsPerRecordingUnit;
                PayloadCell cell = FindNearestCell(cells, channel);
                long offset = (long)cluster * BluRayDiscParameters.PayloadBytesPerCluster + cell.PayloadOffset;
                samples.Add(new(offset, y * outputSize + x));
                if (samples.Count == MaxReadSamplesPerBatch)
                    ReadBatch();
            }
        }

        ReadBatch();
        WritePng(outputPath, outputSize, pixels, cancellationToken);

        void ReadBatch()
        {
            cancellationToken.ThrowIfCancellationRequested();
            samples.Sort(static (a, b) => a.Offset.CompareTo(b.Offset));
            foreach (ReadSample sample in samples)
            {
                cancellationToken.ThrowIfCancellationRequested();
                long sector = sample.Offset / BluRayDiscParameters.BytesPerSector;
                if (sector != loadedSector)
                {
                    source.Position = sector * BluRayDiscParameters.BytesPerSector;
                    source.ReadExactly(sectorBuffer);
                    loadedSector = sector;
                }
                int byteOffset = (int)(sample.Offset % BluRayDiscParameters.BytesPerSector);
                uint psn = BluRayDiscParameters.FirstLayer0PhysicalSector + (uint)sector;
                byte value = (byte)(sectorBuffer[byteOffset] ^ ScramblerByte(basis, psn, byteOffset));
                byte level = value switch
                {
                    BluRayRunLengthMapping.ThreeTByte => 0,
                    BluRayRunLengthMapping.SixTByte => 255,
                    _ => UnknownLevel,
                };
                SetPixel(pixels, sample.Pixel, level);
            }
            samples.Clear();
        }
    }

    private static void Validate(BluRayDiscParameters disc, int size)
    {
        ArgumentNullException.ThrowIfNull(disc);
        disc.Validate();
        if (size is < 64 or > 8192)
            throw new ArgumentOutOfRangeException(nameof(size), "BD preview size must be 64..8192 pixels.");
    }

    private static void SetPixel(byte[] pixels, int pixel, byte level)
    {
        int offset = pixel * 4;
        pixels[offset] = pixels[offset + 1] = pixels[offset + 2] = level;
        pixels[offset + 3] = 255;
    }

    private static void WritePng(string path, int size, byte[] pixels, CancellationToken token)
    {
        ArgumentException.ThrowIfNullOrWhiteSpace(path);
        token.ThrowIfCancellationRequested();
        string fullPath = Path.GetFullPath(path);
        string? dir = Path.GetDirectoryName(fullPath);
        if (!string.IsNullOrEmpty(dir))
            Directory.CreateDirectory(dir);
        RasterCodec.SavePng(fullPath, size, size, pixels, grayscale: false);
        token.ThrowIfCancellationRequested();
    }

    private static PayloadCell[] CreatePayloadCells()
    {
        BluRayDiscParameters disc = new();
        BluRayImagePayloadMapping mapping = new(disc, static (_, _) => 0, new BluRayRunLengthMapping());
        PayloadCell[] cells = new PayloadCell[BluRayDiscParameters.PayloadBytesPerCluster];
        for (uint sector = 0; sector < BluRayDiscParameters.SectorsPerCluster; sector++)
        {
            for (int offset = 0; offset < BluRayDiscParameters.BytesPerSector; offset++)
            {
                int index = (int)sector * BluRayDiscParameters.BytesPerSector + offset;
                cells[index] = new(mapping.GetPosition(sector, offset).NominalChannelBitPosition, index);
            }
        }
        Array.Sort(cells, static (a, b) => a.ChannelPosition.CompareTo(b.ChannelPosition));
        return cells;
    }

    private static PayloadCell FindNearestCell(PayloadCell[] cells, double channel)
    {
        int low = 0, high = cells.Length - 1;
        while (low < high)
        {
            int mid = low + (high - low) / 2;
            if (cells[mid].ChannelPosition < channel)
                low = mid + 1;
            else
                high = mid;
        }
        if (low > 0 && channel - cells[low - 1].ChannelPosition < cells[low].ChannelPosition - channel)
            low--;
        return cells[low];
    }

    private static byte[][] CreateScramblerBasis()
    {
        byte[][] basis = new byte[16][];
        basis[15] = BluRayScrambler.CreateMask(0, BluRayDiscParameters.BytesPerSector);
        for (int bit = 0; bit < 15; bit++)
        {
            basis[bit] = BluRayScrambler.CreateMask(1u << (bit + 5), BluRayDiscParameters.BytesPerSector);
            for (int index = 0; index < basis[bit].Length; index++)
                basis[bit][index] ^= basis[15][index];
        }
        return basis;
    }

    private static byte ScramblerByte(byte[][] basis, uint physicalSector, int offset)
    {
        byte value = basis[15][offset];
        uint seed = (physicalSector >> 5) & 0x7fff;
        while (seed != 0)
        {
            int bit = BitOperations.TrailingZeroCount(seed);
            value ^= basis[bit][offset];
            seed &= seed - 1;
        }
        return value;
    }

    private readonly record struct PayloadCell(double ChannelPosition, int PayloadOffset);
    private readonly record struct ReadSample(long Offset, int Pixel);

    private sealed class PixelProjection
    {
        private readonly BluRayDiscParameters _disc;
        private readonly int _size;
        private readonly double _mmPerPixel;
        private readonly double _outputOuterRadiusMm;
        private readonly double _growth;
        private readonly double _innerPrimitive;
        private readonly double _sectorsPerMm;
        private readonly double _angleOffset;
        private readonly BluRayTrackGeometry? _variableGeometry;

        internal PixelProjection(BluRayDiscParameters disc, int size)
        {
            _disc = disc;
            _size = size;
            _outputOuterRadiusMm = disc.OutputOuterRadiusMm;
            _mmPerPixel = _outputOuterRadiusMm * 2 / size;
            BluRayTrackGeometry geometry = new(disc);
            _variableGeometry = disc.HasVariablePitch ? geometry : null;
            _growth = geometry.EffectiveTrackPitchMicrometers / (2 * Math.PI * 1000);
            _innerPrimitive = Primitive(disc.InnerRadiusMm);
            _sectorsPerMm = disc.TotalSectors / geometry.TrackLengthPerLayerMm;
            _angleOffset = disc.StartAngleDegrees % 360 * Math.PI / 180;
        }

        internal bool TryGetSector(int pixelX, int pixelY, out double sector)
        {
            double x = (pixelX + 0.5 - _size / 2.0) * _mmPerPixel;
            double y = (_size / 2.0 - pixelY - 0.5) * _mmPerPixel;
            if (_variableGeometry is not null)
                return _variableGeometry.TryGetSectorAtPoint(x, y, out sector) && sector < _disc.OutputSectors;
            double radius = Math.Sqrt(x * x + y * y);
            sector = 0;
            if (radius < _disc.InnerRadiusMm || radius >= _outputOuterRadiusMm)
                return false;
            double spiralAngle = _angleOffset - (radius - _disc.InnerRadiusMm) / _growth;
            double difference = Math.IEEERemainder(Math.Atan2(y, x) - spiralAngle, 2 * Math.PI);
            double nearestRadius = radius - difference * _growth;
            if (nearestRadius < _disc.InnerRadiusMm || nearestRadius >= _outputOuterRadiusMm)
                return false;
            sector = Math.Clamp(
                (Primitive(nearestRadius) - _innerPrimitive) * _sectorsPerMm,
                0,
                Math.BitDecrement((double)_disc.OutputSectors));
            return true;
        }

        private double Primitive(double radius)
            => (radius * Math.Sqrt(radius * radius + _growth * _growth)
                + _growth * _growth * Math.Asinh(radius / _growth)) / (2 * _growth);
    }
}
