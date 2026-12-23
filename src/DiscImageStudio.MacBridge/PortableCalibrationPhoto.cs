using DiscImageStudio.Core.Calibration;
using DiscImageStudio.ImageIO;

namespace DiscImageStudio.MacBridge;

public sealed record RectifiedPhotoResult(
    string OutputPath,
    int PixelSize,
    double CanvasOuterRadiusMm,
    double OuterRmsPixels,
    double HoleRmsPixels,
    double[] DiscToSourceMatrix9);

public sealed record SuggestedContoursResult(
    int ImageWidth,
    int ImageHeight,
    IReadOnlyList<CalibrationPoint> Outer,
    IReadOnlyList<CalibrationPoint> Hole);

/// <summary>Cross-platform photo loading, suggested 8+8 contours, and perspective rectification
/// using RasterCodec and CalibrationPhotoRectifier.</summary>
public static class PortableCalibrationPhoto
{
    public static SuggestedContoursResult SuggestContours(string photoPath, int count = 8)
    {
        BgraRaster raster = RasterCodec.LoadBgra32(
            photoPath,
            maxFileBytes: 256L * 1024 * 1024,
            maxPixels: CalibrationPhotoLimits.MaxPixelCount);
        double cx = (raster.Width - 1) / 2.0;
        double cy = (raster.Height - 1) / 2.0;
        double rx = raster.Width * 0.43;
        double ry = raster.Height * 0.43;

        CalibrationPoint[] Make(double ratio) => Enumerable.Range(0, count).Select(index =>
        {
            double angle = -Math.PI / 2 + 2 * Math.PI * index / count;
            return new CalibrationPoint(cx + rx * ratio * Math.Cos(angle), cy + ry * ratio * Math.Sin(angle));
        }).ToArray();

        return new(raster.Width, raster.Height, Make(1.0), Make(0.125));
    }

    public static RectifiedPhotoResult RectifyToFile(
        string photoPath,
        string outputPath,
        IReadOnlyList<CalibrationPoint> outerPixels,
        IReadOnlyList<CalibrationPoint> holePixels,
        double physicalOuterRadiusMm = 60,
        double physicalHoleRadiusMm = 7.5,
        double canvasMarginMm = 3.0,
        int pixelSize = 0,
        CancellationToken cancellationToken = default)
    {
        CalibrationPhotoFitResult fit = CalibrationPhotoRectifier.Fit(
            outerPixels, holePixels, physicalOuterRadiusMm, physicalHoleRadiusMm, cancellationToken);
        if (!fit.Succeeded || fit.Transform is null)
            throw new InvalidOperationException(fit.Error ?? "Photo rectification failed.");

        double canvasOuterRadiusMm = physicalOuterRadiusMm + canvasMarginMm;
        CalibrationPhotoTransform transform = fit.Transform;
        if (!transform.IsValidForDisc(canvasOuterRadiusMm))
            throw new InvalidOperationException("Projective transform degenerates within the disc canvas.");

        if (pixelSize == 0)
            pixelSize = GetRectifiedPixelSize(transform, canvasOuterRadiusMm);
        if (pixelSize < 32 || pixelSize > CalibrationPhotoLimits.MaxRectifiedDimension)
            throw new ArgumentOutOfRangeException(nameof(pixelSize), $"Rectified dimension must be 32..{CalibrationPhotoLimits.MaxRectifiedDimension}.");

        BgraRaster source = RasterCodec.LoadBgra32(
            photoPath,
            maxFileBytes: 256L * 1024 * 1024,
            maxPixels: CalibrationPhotoLimits.MaxPixelCount);

        int width = source.Width;
        int height = source.Height;
        int sourceStride = checked(width * 4);
        int stride = checked(pixelSize * 4);
        byte[] src = source.Pixels;
        byte[] dst = new byte[checked(stride * pixelSize)];
        double[] matrix = transform.DiscToSourceMatrix9;
        double step = 2 * canvasOuterRadiusMm / pixelSize;

        Parallel.For(0, pixelSize, new ParallelOptions { CancellationToken = cancellationToken }, y =>
        {
            double ym = (y + 0.5) * step - canvasOuterRadiusMm;
            for (int x = 0; x < pixelSize; x++)
            {
                double xm = (x + 0.5) * step - canvasOuterRadiusMm;
                double divisor = matrix[6] * xm + matrix[7] * ym + matrix[8];
                int dest = y * stride + x * 4;
                double sx = (matrix[0] * xm + matrix[1] * ym + matrix[2]) / divisor;
                double sy = (matrix[3] * xm + matrix[4] * ym + matrix[5]) / divisor;
                if (xm * xm + ym * ym > canvasOuterRadiusMm * canvasOuterRadiusMm
                    || !double.IsFinite(sx) || !double.IsFinite(sy)
                    || sx < 0 || sy < 0 || sx > width - 1 || sy > height - 1)
                {
                    dst[dest] = dst[dest + 1] = dst[dest + 2] = dst[dest + 3] = 255;
                    continue;
                }

                int x0 = (int)Math.Floor(sx);
                int y0 = (int)Math.Floor(sy);
                int x1 = Math.Min(x0 + 1, width - 1);
                int y1 = Math.Min(y0 + 1, height - 1);
                double fx = sx - x0;
                double fy = sy - y0;
                for (int c = 0; c < 4; c++)
                {
                    double value = src[y0 * sourceStride + x0 * 4 + c] * (1 - fx) * (1 - fy)
                        + src[y0 * sourceStride + x1 * 4 + c] * fx * (1 - fy)
                        + src[y1 * sourceStride + x0 * 4 + c] * (1 - fx) * fy
                        + src[y1 * sourceStride + x1 * 4 + c] * fx * fy;
                    dst[dest + c] = (byte)Math.Clamp((int)Math.Round(value), 0, 255);
                }
            }
        });

        string fullOutput = Path.GetFullPath(outputPath);
        string? dir = Path.GetDirectoryName(fullOutput);
        if (!string.IsNullOrEmpty(dir))
            Directory.CreateDirectory(dir);
        RasterCodec.SavePng(fullOutput, pixelSize, pixelSize, dst, grayscale: false);

        return new(fullOutput, pixelSize, canvasOuterRadiusMm, fit.OuterRmsPixels, fit.HoleRmsPixels, matrix);
    }

    public static int GetRectifiedPixelSize(CalibrationPhotoTransform transform, double canvasOuterRadiusMm)
    {
        double[] m = transform.DiscToSourceMatrix9;
        double maxScale = ScaleAt(0, 0);
        for (int ring = 1; ring <= 2; ring++)
        {
            for (int i = 0; i < 64; i++)
            {
                double angle = i * Math.Tau / 64;
                double radius = canvasOuterRadiusMm * ring / 2;
                maxScale = Math.Max(maxScale, ScaleAt(radius * Math.Cos(angle), radius * Math.Sin(angle)));
            }
        }

        double size = Math.Ceiling(2 * canvasOuterRadiusMm * maxScale - 1e-9);
        return (int)Math.Clamp(size, 32, CalibrationPhotoLimits.MaxRectifiedDimension);

        double ScaleAt(double x, double y)
        {
            double w = m[6] * x + m[7] * y + m[8];
            double u = (m[0] * x + m[1] * y + m[2]) / w;
            double v = (m[3] * x + m[4] * y + m[5]) / w;
            double ux = (m[0] - m[6] * u) / w;
            double uy = (m[1] - m[7] * u) / w;
            double vx = (m[3] - m[6] * v) / w;
            double vy = (m[4] - m[7] * v) / w;
            double a = ux * ux + vx * vx;
            double b = ux * uy + vx * vy;
            double c = uy * uy + vy * vy;
            double trace = a + c;
            double diff = a - c;
            double singularSq = 0.5 * (trace + Math.Sqrt(diff * diff + 4 * b * b));
            return Math.Sqrt(Math.Max(0, singularSq));
        }
    }
}
