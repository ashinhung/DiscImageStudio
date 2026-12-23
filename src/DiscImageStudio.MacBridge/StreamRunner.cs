using System.Text;
using System.Text.Json;
using DiscImageStudio.BluRay;
using DiscImageStudio.Cd;
using DiscImageStudio.Core;
using DiscImageStudio.Core.Calibration;
using DiscImageStudio.Dvd;
using DiscImageStudio.Services;

namespace DiscImageStudio.MacBridge;

public sealed record StreamBurnRequest(
    string DiscFamily,
    string? SourceImage,
    ProjectGeometry Geometry,
    ToneProfile? Tone = null,
    bool Interleave = true,
    string? DataDirectory = null,
    string VolumeLabel = "DISC_IMAGE",
    bool FilesAtOuterRing = false,
    bool InvertMapping = false,
    bool DvdReadCompatibility = false,
    string? DvdReadCompatibilityMode = null,
    bool UseColor = false,
    bool CdLittleEndian = true,
    CalibrationTarget? CalibrationTarget = null);

/// <summary>Streams raw optical sectors directly to stdout (no temporary ISO/WAV on disk)
/// while emitting throttled JSON event frames to stderr for the macOS native burner.</summary>
public static class StreamRunner
{
    public static int Run(string[] args, CancellationToken cancellationToken)
    {
        string? requestJson = null;
        for (int i = 0; i < args.Length; i++)
        {
            if (args[i] == "--request-file" && i + 1 < args.Length)
            {
                requestJson = File.ReadAllText(Path.GetFullPath(args[++i]), Encoding.UTF8);
            }
            else if (args[i] == "--request-base64" && i + 1 < args.Length)
            {
                requestJson = Encoding.UTF8.GetString(Convert.FromBase64String(args[++i]));
            }
            else if (args[i] == "--stdin-json")
            {
                requestJson = Console.In.ReadToEnd();
            }
        }

        if (string.IsNullOrWhiteSpace(requestJson))
        {
            EmitEvent(new StreamEventFrame("error", Message: "Missing stream request (--request-file, --request-base64, or --stdin-json).", ErrorCode: "invalid_arguments"));
            return 2;
        }

        StreamBurnRequest request;
        try
        {
            request = JsonSerializer.Deserialize<StreamBurnRequest>(requestJson, BridgeJson.Options)
                ?? throw new ArgumentException("Stream request JSON was null.");
        }
        catch (Exception ex)
        {
            EmitEvent(new StreamEventFrame("error", Message: ex.Message, ErrorCode: "invalid_request"));
            return 2;
        }

        using Stream stdout = Console.OpenStandardOutput();
        try
        {
            RunStream(request, stdout, cancellationToken);
            stdout.Flush();
            return 0;
        }
        catch (OperationCanceledException)
        {
            EmitEvent(new StreamEventFrame("cancelled", Message: "Streaming generation cancelled."));
            return 130;
        }
        catch (Exception ex)
        {
            EmitEvent(new StreamEventFrame("error", Message: ex.Message, ErrorCode: ex.GetType().Name));
            return 1;
        }
    }

    private static void RunStream(StreamBurnRequest request, Stream output, CancellationToken cancellationToken)
    {
        OpticalDiscFamily family = BridgeHandlers.ParseFamily(request.DiscFamily);
        ToneProfile tone = (request.Tone ?? ToneProfile.Photo).Normalized();
        TimeSpan lastEmit = TimeSpan.MinValue;
        double lastPercent = -1;

        void ThrottledProgress(string stage, string message, double fraction, long completed, long total, TimeSpan elapsed)
        {
            double pct = Math.Floor(fraction * 100);
            if (completed < total && pct == lastPercent && (elapsed - lastEmit).TotalMilliseconds < 400)
                return;
            lastPercent = pct;
            lastEmit = elapsed;
            EmitEvent(new StreamEventFrame("progress", stage, message, fraction, completed, total, elapsed.TotalSeconds));
        }

        if (request.CalibrationTarget is { } calTarget)
        {
            StreamCalibration(calTarget, request.Interleave, request.CdLittleEndian, output, ThrottledProgress, cancellationToken);
            return;
        }

        if (string.IsNullOrWhiteSpace(request.SourceImage))
            throw new ArgumentException("SourceImage is required when not streaming a calibration target.");

        switch (family)
        {
            case OpticalDiscFamily.CompactDisc:
            {
                CdDiscParameters cd = BridgeHandlers.ToCdParameters(request.Geometry);
                if (!string.IsNullOrWhiteSpace(request.DataDirectory))
                {
                    CdDataLayoutPlan plan = CdDataImageGenerator.PrepareLayout(
                        request.DataDirectory, cd, request.VolumeLabel, request.FilesAtOuterRing);
                    EmitEvent(new StreamEventFrame("ready", "cd-data", $"Streaming CD Mode 1 ISO ({plan.TotalSectors} sectors)", 0, 0, (long)plan.TotalSectors * 2048, 0));
                    CdGenerationSummary summary = CdDataImageGenerator.GenerateToStream(
                        request.SourceImage, output, cd, plan,
                        p => ThrottledProgress("generate", $"CD data {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed),
                        cancellationToken, tone);
                    EmitEvent(new StreamEventFrame("complete", "cd-data", "CD data stream finished.", 1, summary.BytesWritten, summary.BytesWritten, summary.Elapsed.TotalSeconds));
                }
                else if (request.UseColor)
                {
                    EmitEvent(new StreamEventFrame("ready", "cd-rgbk", $"Streaming CD RGBK PCM ({cd.OutputSectors} sectors)", 0, 0, cd.TotalBytes, 0));
                    CdGenerationSummary summary = CdRgbkStreamingGenerator.Generate(
                        request.SourceImage, output, cd,
                        p => ThrottledProgress("generate", $"CD RGBK {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed),
                        cancellationToken);
                    EmitEvent(new StreamEventFrame("complete", "cd-rgbk", "CD RGBK stream finished.", 1, summary.BytesWritten, summary.BytesWritten, summary.Elapsed.TotalSeconds));
                }
                else
                {
                    EmitEvent(new StreamEventFrame("ready", "cd-audio", $"Streaming CD-DA PCM ({cd.OutputSectors} sectors)", 0, 0, cd.TotalBytes, 0));
                    CdAudioByteOrder order = request.CdLittleEndian ? CdAudioByteOrder.LittleEndian : CdAudioByteOrder.BigEndian;
                    CdGenerationSummary summary = CdTrackGenerator.GenerateToStream(
                        request.SourceImage, output, cd, request.Interleave,
                        p => ThrottledProgress("generate", $"CD audio {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed),
                        cancellationToken, "macos-stream", order, tone);
                    EmitEvent(new StreamEventFrame("complete", "cd-audio", "CD audio stream finished.", 1, summary.BytesWritten, summary.BytesWritten, summary.Elapsed.TotalSeconds));
                }
                break;
            }
            case OpticalDiscFamily.Dvd:
            {
                DvdStreamingOptions dvd = BridgeHandlers.ToDvdOptions(
                    request.Geometry, tone, request.DvdReadCompatibility,
                    request.DvdReadCompatibilityMode ?? DvdReadCompatibilityModes.Current);
                DvdHybridStreamingPlan? plan = !string.IsNullOrWhiteSpace(request.DataDirectory)
                    ? DvdStreamingGenerator.PrepareHybrid(request.DataDirectory, dvd, request.VolumeLabel, request.FilesAtOuterRing)
                    : null;
                EmitEvent(new StreamEventFrame("ready", "dvd-data", $"Streaming DVD ISO ({dvd.OutputSectors} sectors)", 0, 0, dvd.ContentLength, 0));

                DvdStreamingSummary summary;
                if (request.UseColor)
                {
                    summary = plan is not null
                        ? DvdRgbkStreamingGenerator.GenerateHybrid(
                            request.SourceImage, output, dvd, plan,
                            p => ThrottledProgress("generate", $"DVD RGBK {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed),
                            cancellationToken)
                        : DvdRgbkStreamingGenerator.Generate(
                            request.SourceImage, output, dvd,
                            p => ThrottledProgress("generate", $"DVD RGBK {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed),
                            cancellationToken);
                }
                else
                {
                    summary = plan is not null
                        ? DvdStreamingGenerator.GenerateHybrid(
                            request.SourceImage, output, dvd, plan,
                            p => ThrottledProgress("generate", $"DVD hybrid {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed),
                            cancellationToken)
                        : DvdStreamingGenerator.Generate(
                            request.SourceImage, output, dvd,
                            p => ThrottledProgress("generate", $"DVD {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed),
                            cancellationToken);
                }
                EmitEvent(new StreamEventFrame("complete", "dvd-data", "DVD stream finished.", 1, summary.BytesWritten, summary.BytesWritten, summary.Elapsed.TotalSeconds));
                break;
            }
            case OpticalDiscFamily.BluRay:
            {
                BluRayDiscParameters bd = BridgeHandlers.ToBluRayParameters(request.Geometry);
                BluRayIsoPlan plan = BluRayIsoGenerator.PrepareDrawing(
                    bd,
                    string.IsNullOrWhiteSpace(request.DataDirectory) ? null : request.DataDirectory,
                    request.VolumeLabel,
                    filesAtOuterRing: request.FilesAtOuterRing);
                EmitEvent(new StreamEventFrame("ready", "bd-data", $"Streaming BD ISO ({bd.OutputSectors} sectors)", 0, 0, plan.ContentLength, 0));
                Progress<BluRayStreamingProgress> report = new(p =>
                    ThrottledProgress("generate", $"BD {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed));

                BluRayStreamingSummary summary;
                if (request.UseColor)
                {
                    BluRayDiffractionArtwork artwork = BluRayImageLoader.LoadDiffraction(
                        request.SourceImage, bd, bd.OutputOuterRadiusMm, cancellationToken);
                    summary = BluRayIsoGenerator.GenerateDiffractionToStream(output, plan, artwork, report, cancellationToken);
                }
                else
                {
                    BluRayGray8Raster raster = BluRayImageLoader.Load(request.SourceImage, tone, cancellationToken);
                    BluRayImagePayloadMapping mapping = new(bd, raster, new BluRayRunLengthMapping(request.InvertMapping));
                    summary = BluRayIsoGenerator.GenerateToStream(output, plan, mapping, report, cancellationToken);
                }
                EmitEvent(new StreamEventFrame("complete", "bd-data", "BD stream finished.", 1, summary.BytesWritten, summary.BytesWritten, summary.Elapsed.TotalSeconds));
                break;
            }
        }
    }

    private static void StreamCalibration(
        CalibrationTarget target,
        bool interleave,
        bool cdLittleEndian,
        Stream output,
        Action<string, string, double, long, long, TimeSpan> progress,
        CancellationToken cancellationToken)
    {
        switch (target.Parameters.Kind)
        {
            case CalibrationDiscKind.Cd:
            {
                CdDiscParameters cd = CdDiscParameters.FromCalibration(target);
                EmitEvent(new StreamEventFrame("ready", "cd-calibration", $"Streaming CD calibration target ({cd.OutputSectors} sectors)", 0, 0, cd.TotalBytes, 0));
                CdAudioByteOrder order = cdLittleEndian ? CdAudioByteOrder.LittleEndian : CdAudioByteOrder.BigEndian;
                CdGenerationSummary summary = CdTrackGenerator.GeneratePatternToStream(
                    target, output, interleave,
                    p => progress("generate", $"CD calibration {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed),
                    cancellationToken, "macos-calibration-stream", order);
                EmitEvent(new StreamEventFrame("complete", "cd-calibration", "CD calibration stream finished.", 1, summary.BytesWritten, summary.BytesWritten, summary.Elapsed.TotalSeconds));
                break;
            }
            case CalibrationDiscKind.Dvd:
            {
                DvdStreamingOptions opts = new(
                    checked((uint)target.Parameters.Sectors),
                    target.Parameters.InnerRadiusMm,
                    target.Parameters.OuterRadiusMm,
                    target.Parameters.LinearDensity,
                    PitchLinear: target.Parameters.PitchLinear,
                    PitchQuadratic: target.Parameters.PitchQuadratic,
                    PitchCubic: target.Parameters.PitchCubic,
                    ReadCompatibility: target.Parameters.DvdReadCompatibility,
                    UsableSectors: target.Parameters.UsableSectors.HasValue ? checked((uint)target.Parameters.UsableSectors.Value) : null,
                    ReadCompatibilityMode: target.EffectiveDvdReadCompatibilityMode);
                EmitEvent(new StreamEventFrame("ready", "dvd-calibration", $"Streaming DVD calibration target ({opts.OutputSectors} sectors)", 0, 0, opts.ContentLength, 0));
                DvdStreamingSummary summary = DvdStreamingGenerator.GeneratePattern(
                    target, output, opts,
                    p => progress("generate", $"DVD calibration {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed),
                    cancellationToken);
                EmitEvent(new StreamEventFrame("complete", "dvd-calibration", "DVD calibration stream finished.", 1, summary.BytesWritten, summary.BytesWritten, summary.Elapsed.TotalSeconds));
                break;
            }
            case CalibrationDiscKind.BluRay:
            {
                BluRayDiscParameters bd = new(
                    checked((uint)target.Parameters.Sectors),
                    1,
                    target.Parameters.InnerRadiusMm,
                    target.Parameters.OuterRadiusMm,
                    PitchLinear: target.Parameters.PitchLinear,
                    PitchQuadratic: target.Parameters.PitchQuadratic,
                    PitchCubic: target.Parameters.PitchCubic,
                    UsableSectors: target.Parameters.UsableSectors.HasValue ? checked((uint)target.Parameters.UsableSectors.Value) : null);
                uint drawStart = checked((uint)target.Parameters.DrawingStartSector);
                uint drawEnd = checked((uint)target.Parameters.EffectiveDrawingEndSectorExclusive);
                BluRayIsoPlan plan = BluRayIsoGenerator.PrepareRaw(bd, drawStart, drawEnd);
                EmitEvent(new StreamEventFrame("ready", "bd-calibration", $"Streaming BD calibration target ({bd.OutputSectors} sectors)", 0, 0, plan.ContentLength, 0));
                BluRayPatternRangeMapping mapping = new(
                    bd,
                    target.Sample,
                    drawStart,
                    drawEnd,
                    target.Parameters.BluRayInvertMapping,
                    allowParallelSampling: true);
                BluRayStreamingSummary summary = BluRayIsoGenerator.GenerateToStream(
                    output, plan, mapping,
                    new Progress<BluRayStreamingProgress>(p =>
                        progress("generate", $"BD calibration {p.Fraction:P1}", p.Fraction, p.CompletedBytes, p.TotalBytes, p.Elapsed)),
                    cancellationToken);
                EmitEvent(new StreamEventFrame("complete", "bd-calibration", "BD calibration stream finished.", 1, summary.BytesWritten, summary.BytesWritten, summary.Elapsed.TotalSeconds));
                break;
            }
        }
    }

    private static void EmitEvent(StreamEventFrame frame)
    {
        Console.Error.WriteLine(JsonSerializer.Serialize(frame, BridgeJson.Options));
        Console.Error.Flush();
    }
}
