using System.Text.Json;
using DiscImageStudio.BluRay;
using DiscImageStudio.Cd;
using DiscImageStudio.Core;
using DiscImageStudio.Core.Calibration;
using DiscImageStudio.Dvd;
using DiscImageStudio.ImageIO;
using DiscImageStudio.Services;
using DvdImageSolver.Solver;

namespace DiscImageStudio.MacBridge;

public sealed class BridgeHandlers
{
    private readonly Action<RpcProgressNotification> _emitProgress;

    public BridgeHandlers(Action<RpcProgressNotification> emitProgress)
    {
        _emitProgress = emitProgress;
    }

    public object? Dispatch(string requestId, string method, JsonElement? parameters, CancellationToken cancellationToken)
    {
        return method switch
        {
            "ping" => HandlePing(),
            "capabilities" => HandleCapabilities(),
            "presets.list" => HandlePresetsList(parameters),
            "presets.save" => HandlePresetsSave(parameters),
            "project.load" => HandleProjectLoad(parameters),
            "project.save" => HandleProjectSave(parameters),
            "project.validate" => HandleProjectValidate(parameters),
            "layout.dataRegions" => HandleLayoutDataRegions(parameters),
            "color.checkSupport" => HandleColorCheckSupport(parameters),
            "preview.tone" => HandlePreviewTone(parameters, cancellationToken),
            "preview.projection" => HandlePreviewProjection(parameters, cancellationToken),
            "preview.readback" => HandlePreviewReadback(parameters, cancellationToken),
            "export.image" => HandleExportImage(requestId, parameters, cancellationToken),
            "calibration.createTarget" => HandleCalibrationCreateTarget(parameters),
            "calibration.generateTarget" => HandleCalibrationGenerateTarget(requestId, parameters, cancellationToken),
            "calibration.suggestContours" => HandleCalibrationSuggestContours(parameters),
            "calibration.rectifyPhoto" => HandleCalibrationRectifyPhoto(parameters, cancellationToken),
            "calibration.fitWideBand" => HandleCalibrationFitWideBand(parameters, cancellationToken),
            "calibration.fitBoundary" => HandleCalibrationFitBoundary(parameters, cancellationToken),
            "calibration.fitCross" => HandleCalibrationFitCross(parameters, cancellationToken),
            "calibration.predictOutline" => HandleCalibrationPredictOutline(parameters, cancellationToken),
            "calibration.loadSession" => HandleCalibrationLoadSession(parameters),
            "calibration.saveSession" => HandleCalibrationSaveSession(parameters),
            _ => throw new KeyNotFoundException($"Unknown bridge method '{method}'."),
        };
    }

    private static object HandlePing() => new
    {
        pong = true,
        protocolVersion = BridgeJson.ProtocolVersion,
        runtime = Environment.Version.ToString(),
        os = Environment.OSVersion.ToString(),
        arch = System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture.ToString(),
    };

    private static object HandleCapabilities()
    {
        DiscPresetJsonDocument builtIn = DiscPresetJsonStore.LoadBuiltIn();
        return new
        {
            protocolVersion = BridgeJson.ProtocolVersion,
            projectSchemaVersion = ProjectJsonStore.CurrentSchemaVersion,
            presetSchemaVersion = DiscPresetJsonStore.CurrentSchemaVersion,
            families = new[] { "cd", "dvd", "bd" },
            colorArtwork = new { cdRgbk = true, dvdRgbk = true, bluRayDiffraction = true },
            streaming = true,
            calibrationStages = new[] { "coarse", "boundary", "fine" },
            builtInPresets = new
            {
                cd = builtIn.CdPresets.Count,
                dvd = builtIn.DvdPresets.Count,
                bd = builtIn.BluRayPresets?.Count ?? 0,
            },
        };
    }

    private static object HandlePresetsList(JsonElement? parameters)
    {
        string? userPath = GetOptionalString(parameters, "userPresetsPath");
        DiscPresetJsonDocument builtIn = DiscPresetJsonStore.LoadBuiltIn();
        if (string.IsNullOrWhiteSpace(userPath))
            return builtIn;

        DiscPresetJsonDocument user = File.Exists(userPath)
            ? DiscPresetJsonStore.Load(userPath)
            : DiscPresetJsonStore.CreateInitialUserDocument();
        return DiscPresetJsonStore.Merge(builtIn, user);
    }

    private static object HandlePresetsSave(JsonElement? parameters)
    {
        string path = GetRequiredString(parameters, "path");
        DiscPresetJsonDocument document = DeserializeField<DiscPresetJsonDocument>(parameters, "document");
        DiscPresetJsonStore.Save(path, document);
        return new { saved = true, path = Path.GetFullPath(path) };
    }

    private static object HandleProjectLoad(JsonElement? parameters)
    {
        string path = GetRequiredString(parameters, "path");
        return ProjectJsonStore.Load(path);
    }

    private static object HandleProjectSave(JsonElement? parameters)
    {
        string path = GetRequiredString(parameters, "path");
        ProjectDocument document = DeserializeField<ProjectDocument>(parameters, "document");
        ProjectJsonStore.Save(path, document);
        return new { saved = true, path = Path.GetFullPath(path) };
    }

    private static object HandleProjectValidate(JsonElement? parameters)
    {
        ProjectDocument document = DeserializeField<ProjectDocument>(parameters, "document");
        ProjectJsonStore.Validate(document);
        return new { valid = true };
    }

    private static object HandleLayoutDataRegions(JsonElement? parameters)
    {
        OpticalDiscFamily family = ParseFamily(GetRequiredString(parameters, "discFamily"));
        string dataDirectory = GetOptionalString(parameters, "dataDirectory") ?? string.Empty;
        string volumeLabel = GetOptionalString(parameters, "volumeLabel") ?? "DISC_IMAGE";
        bool filesAtOuterRing = GetOptionalBool(parameters, "filesAtOuterRing", false);
        ProjectGeometry geometry = DeserializeField<ProjectGeometry>(parameters, "geometry");
        long usable = geometry.UsableSectors ?? DefaultUsableSectors(family, geometry.Sectors);

        return PortableDataRegionPlanner.Compute(
            family,
            dataDirectory,
            volumeLabel,
            filesAtOuterRing,
            geometry.Sectors,
            usable,
            geometry.InnerRadiusMm,
            geometry.OuterRadiusMm,
            geometry.PitchLinear,
            geometry.PitchQuadratic,
            geometry.PitchCubic);
    }

    private static object HandleColorCheckSupport(JsonElement? parameters)
    {
        OpticalDiscFamily family = ParseFamily(GetRequiredString(parameters, "discFamily"));
        ProjectGeometry geometry = DeserializeField<ProjectGeometry>(parameters, "geometry");
        return family switch
        {
            OpticalDiscFamily.CompactDisc => new
            {
                supported = CdRgbkStreamingGenerator.IsSupportedGeometry(geometry),
                profileId = CdRgbkStreamingGenerator.FindProfile(geometry)?.Preset.Id,
            },
            OpticalDiscFamily.Dvd => new
            {
                supported = DvdRgbkStreamingGenerator.IsSupportedGeometry(geometry),
                mediaKind = DvdRgbkStreamingGenerator.GetMediaKind(geometry)?.ToString(),
            },
            OpticalDiscFamily.BluRay => new
            {
                supported = true,
                mode = "diffraction",
            },
            _ => new { supported = false },
        };
    }

    private static object HandlePreviewTone(JsonElement? parameters, CancellationToken cancellationToken)
    {
        OpticalDiscFamily family = ParseFamily(GetRequiredString(parameters, "discFamily"));
        string sourceImage = GetRequiredString(parameters, "sourceImage");
        string outputPath = GetRequiredString(parameters, "outputPath");
        ProjectGeometry geometry = DeserializeField<ProjectGeometry>(parameters, "geometry");
        ToneProfile tone = DeserializeOptionalField<ToneProfile?>(parameters, "tone") ?? ToneProfile.Photo;
        int size = GetOptionalInt(parameters, "size", 512);
        bool invertMapping = GetOptionalBool(parameters, "invertMapping", false);
        bool useColor = GetOptionalBool(parameters, "useColor", false);
        string? dataDirectory = GetOptionalString(parameters, "dataDirectory");
        string volumeLabel = GetOptionalString(parameters, "volumeLabel") ?? "DISC_IMAGE";
        bool filesAtOuterRing = GetOptionalBool(parameters, "filesAtOuterRing", false);

        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outputPath))!);

        switch (family)
        {
            case OpticalDiscFamily.CompactDisc:
            {
                CdDiscParameters cd = ToCdParameters(geometry);
                if (useColor && CdRgbkStreamingGenerator.IsSupportedGeometry(cd))
                {
                    CdRgbkStreamingGenerator.RenderPreview(sourceImage, outputPath, cd, size, cancellationToken);
                }
                else
                {
                    CdTrackGenerator.PreviewWarp(sourceImage, outputPath, cd, cd, size, 16, tone.Normalized(), cancellationToken);
                }
                break;
            }
            case OpticalDiscFamily.Dvd:
            {
                DvdStreamingOptions dvd = ToDvdOptions(geometry, tone, false, DvdReadCompatibilityModes.Current);
                if (useColor && DvdRgbkStreamingGenerator.IsSupported(dvd))
                {
                    if (!string.IsNullOrWhiteSpace(dataDirectory) && Directory.Exists(dataDirectory))
                    {
                        DvdHybridStreamingPlan plan = DvdStreamingGenerator.PrepareHybrid(
                            dataDirectory, dvd, volumeLabel, filesAtOuterRing);
                        DvdRgbkStreamingGenerator.RenderHybridPreview(sourceImage, outputPath, dvd, plan, size, cancellationToken);
                    }
                    else
                    {
                        DvdRgbkStreamingGenerator.RenderPreview(sourceImage, outputPath, dvd, size, cancellationToken);
                    }
                }
                else
                {
                    uint drawStart = 0;
                    uint? drawEnd = null;
                    if (!string.IsNullOrWhiteSpace(dataDirectory) && Directory.Exists(dataDirectory))
                    {
                        DvdHybridStreamingPlan plan = DvdStreamingGenerator.PrepareHybrid(
                            dataDirectory, dvd, volumeLabel, filesAtOuterRing);
                        drawStart = plan.DrawingStartLba;
                        drawEnd = plan.DrawingEndLbaExclusive;
                    }
                    DvdTonePreview.Render(sourceImage, outputPath, dvd, size, 8, cancellationToken, drawStart, drawEnd);
                }
                break;
            }
            case OpticalDiscFamily.BluRay:
            {
                BluRayDiscParameters bd = ToBluRayParameters(geometry);
                if (useColor)
                {
                    BluRayIsoPlan plan = BluRayIsoGenerator.PrepareDrawing(
                        bd,
                        string.IsNullOrWhiteSpace(dataDirectory) ? null : dataDirectory,
                        volumeLabel,
                        filesAtOuterRing: filesAtOuterRing);
                    PortableBluRayPreview.RenderDiffractionProjection(
                        sourceImage, outputPath, plan, bd.OutputOuterRadiusMm, size, cancellationToken);
                }
                else
                {
                    PortableBluRayPreview.RenderProjection(
                        sourceImage, outputPath, bd, size, invertMapping, tone.Normalized(), cancellationToken);
                }
                break;
            }
        }

        return new { outputPath = Path.GetFullPath(outputPath), size };
    }

    private static object HandlePreviewProjection(JsonElement? parameters, CancellationToken cancellationToken)
    {
        OpticalDiscFamily family = ParseFamily(GetRequiredString(parameters, "discFamily"));
        string sourceImage = GetRequiredString(parameters, "sourceImage");
        string outputPath = GetRequiredString(parameters, "outputPath");
        ProjectGeometry generatedGeometry = DeserializeField<ProjectGeometry>(parameters, "generatedGeometry");
        ProjectGeometry actualGeometry = DeserializeOptionalField<ProjectGeometry?>(parameters, "actualGeometry") ?? generatedGeometry;
        ToneProfile tone = DeserializeOptionalField<ToneProfile?>(parameters, "tone") ?? ToneProfile.Photo;
        int previewSize = GetOptionalInt(parameters, "previewSize", family == OpticalDiscFamily.BluRay ? 2048 : family == OpticalDiscFamily.Dvd ? 1200 : 1600);
        int samplesPerSector = GetOptionalInt(parameters, "samplesPerSector", 24);
        bool invertMapping = GetOptionalBool(parameters, "invertMapping", false);
        bool useColor = GetOptionalBool(parameters, "useColor", false);
        string? dataDirectory = GetOptionalString(parameters, "dataDirectory");
        string volumeLabel = GetOptionalString(parameters, "volumeLabel") ?? "DISC_IMAGE";
        bool filesAtOuterRing = GetOptionalBool(parameters, "filesAtOuterRing", false);

        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outputPath))!);

        switch (family)
        {
            case OpticalDiscFamily.CompactDisc:
            {
                CdDiscParameters gen = ToCdParameters(generatedGeometry);
                CdDiscParameters act = ToCdParameters(actualGeometry);
                if (useColor && CdRgbkStreamingGenerator.IsSupportedGeometry(gen))
                {
                    CdRgbkStreamingGenerator.RenderPreview(sourceImage, outputPath, gen, previewSize, cancellationToken);
                }
                else if (!string.IsNullOrWhiteSpace(dataDirectory) && Directory.Exists(dataDirectory))
                {
                    CdDataLayoutPlan plan = CdDataImageGenerator.PrepareLayout(dataDirectory, gen, volumeLabel, filesAtOuterRing);
                    CdDataImageGenerator.PreviewWarp(
                        sourceImage, outputPath, gen, act, previewSize, samplesPerSector,
                        tone.Normalized(), plan, cancellationToken);
                }
                else
                {
                    CdTrackGenerator.PreviewWarp(
                        sourceImage, outputPath, gen, act, previewSize, samplesPerSector,
                        tone.Normalized(), cancellationToken);
                }
                break;
            }
            case OpticalDiscFamily.Dvd:
            {
                DvdStreamingOptions genOpts = ToDvdOptions(generatedGeometry, tone, false, DvdReadCompatibilityModes.Current);
                if (useColor && DvdRgbkStreamingGenerator.IsSupported(genOpts))
                {
                    if (!string.IsNullOrWhiteSpace(dataDirectory) && Directory.Exists(dataDirectory))
                    {
                        DvdHybridStreamingPlan plan = DvdStreamingGenerator.PrepareHybrid(
                            dataDirectory, genOpts, volumeLabel, filesAtOuterRing);
                        DvdRgbkStreamingGenerator.RenderHybridPreview(
                            sourceImage, outputPath, genOpts, plan, previewSize, cancellationToken);
                    }
                    else
                    {
                        DvdRgbkStreamingGenerator.RenderPreview(
                            sourceImage, outputPath, genOpts, previewSize, cancellationToken);
                    }
                }
                else
                {
                    uint drawStart = 0;
                    uint drawCount = genOpts.OutputSectors;
                    if (!string.IsNullOrWhiteSpace(dataDirectory) && Directory.Exists(dataDirectory))
                    {
                        DvdHybridStreamingPlan plan = DvdStreamingGenerator.PrepareHybrid(
                            dataDirectory, genOpts, volumeLabel, filesAtOuterRing);
                        drawStart = plan.DrawingStartLba;
                        drawCount = plan.DrawingSectors;
                    }
                    DvdStreamingOptions actOpts = ToDvdOptions(actualGeometry, tone, false, DvdReadCompatibilityModes.Current);
                    CalibrationPreviewOptions previewOpts = new(
                        genOpts.TotalSectors,
                        drawStart,
                        drawCount,
                        genOpts.InnerRadiusMm,
                        genOpts.OuterRadiusMm,
                        actOpts.InnerRadiusMm,
                        actOpts.OuterRadiusMm,
                        genOpts.ChannelBitLengthNm,
                        Clockwise: true,
                        genOpts.LuminanceThreshold,
                        genOpts.AlphaThreshold,
                        previewSize,
                        samplesPerSector,
                        genOpts.PitchLinear,
                        genOpts.PitchQuadratic,
                        genOpts.PitchCubic,
                        actOpts.PitchLinear,
                        actOpts.PitchQuadratic,
                        actOpts.PitchCubic,
                        tone.Normalized(),
                        SourceImageOuterRadiusMm: genOpts.SamplingImageOuterRadiusMm,
                        PreviewOuterRadiusMm: actOpts.OutputOuterRadiusMm);
                    CalibrationPreviewRenderer.Render(sourceImage, outputPath, previewOpts, cancellationToken);
                }
                break;
            }
            case OpticalDiscFamily.BluRay:
            {
                BluRayDiscParameters gen = ToBluRayParameters(generatedGeometry);
                BluRayDiscParameters act = ToBluRayParameters(actualGeometry);
                BluRayIsoPlan plan = BluRayIsoGenerator.PrepareDrawing(
                    gen,
                    string.IsNullOrWhiteSpace(dataDirectory) ? null : dataDirectory,
                    volumeLabel,
                    filesAtOuterRing: filesAtOuterRing);
                if (useColor)
                {
                    PortableBluRayPreview.RenderDiffractionProjection(
                        sourceImage, outputPath, plan, gen.OutputOuterRadiusMm, previewSize, cancellationToken);
                }
                else
                {
                    PortableBluRayPreview.RenderCalibrationProjection(
                        sourceImage, outputPath, gen, act,
                        plan.DrawingStartSector, plan.DrawingEndSectorExclusive,
                        previewSize, invertMapping, tone.Normalized(), cancellationToken);
                }
                break;
            }
        }

        return new { outputPath = Path.GetFullPath(outputPath), previewSize };
    }

    private static object HandlePreviewReadback(JsonElement? parameters, CancellationToken cancellationToken)
    {
        OpticalDiscFamily family = ParseFamily(GetRequiredString(parameters, "discFamily"));
        string artifactPath = GetRequiredString(parameters, "artifactPath");
        string outputPath = GetRequiredString(parameters, "outputPath");
        ProjectGeometry actualGeometry = DeserializeField<ProjectGeometry>(parameters, "actualGeometry");
        int previewSize = GetOptionalInt(parameters, "previewSize", family == OpticalDiscFamily.BluRay ? 2048 : family == OpticalDiscFamily.Dvd ? 1200 : 1600);
        int samplesPerSector = GetOptionalInt(parameters, "samplesPerSector", 24);
        bool deinterleave = GetOptionalBool(parameters, "deinterleave", true);

        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outputPath))!);

        switch (family)
        {
            case OpticalDiscFamily.CompactDisc:
            {
                CdDiscParameters act = ToCdParameters(actualGeometry);
                bool isIso = Path.GetExtension(artifactPath).Equals(".iso", StringComparison.OrdinalIgnoreCase);
                if (isIso)
                {
                    CdDataImageGenerator.PreviewTrack(
                        artifactPath, outputPath, act, previewSize, samplesPerSector, cancellationToken);
                }
                else
                {
                    int byteStep = Math.Max(1, CdDiscParameters.BytesPerSector / Math.Max(1, samplesPerSector));
                    CdTrackGenerator.PreviewTrack(
                        artifactPath, outputPath, act, previewSize, byteStep, deinterleave, cancellationToken);
                }
                break;
            }
            case OpticalDiscFamily.Dvd:
            {
                DvdStreamingOptions actOpts = ToDvdOptions(actualGeometry, null, false, DvdReadCompatibilityModes.Current);
                long isoSectors = new FileInfo(Path.GetFullPath(artifactPath)).Length / 2048;
                uint fillSectors = (uint)Math.Min(actOpts.OutputSectors, isoSectors);
                IsoReadbackOptions readback = new(
                    actOpts.TotalSectors,
                    0,
                    fillSectors,
                    0x30000,
                    actOpts.InnerRadiusMm,
                    actOpts.OuterRadiusMm,
                    actOpts.ChannelBitLengthNm,
                    Clockwise: true,
                    previewSize,
                    samplesPerSector,
                    actOpts.PitchLinear,
                    actOpts.PitchQuadratic,
                    actOpts.PitchCubic,
                    PreviewOuterRadiusMm: actOpts.OutputOuterRadiusMm);
                IsoReadbackRenderer.Render(artifactPath, outputPath, readback, cancellationToken);
                break;
            }
            case OpticalDiscFamily.BluRay:
            {
                BluRayIsoMetadata? sidecar = BluRayIsoMetadata.TryLoad(artifactPath);
                BluRayDiscParameters act = sidecar is not null
                    ? new BluRayDiscParameters(
                        sidecar.TotalSectors, 1, sidecar.InnerRadiusMm, sidecar.OuterRadiusMm,
                        PitchLinear: sidecar.PitchLinear, PitchQuadratic: sidecar.PitchQuadratic, PitchCubic: sidecar.PitchCubic,
                        UsableSectors: sidecar.UsableSectors)
                    : ToBluRayParameters(actualGeometry);
                uint startSector = sidecar?.DrawingStartSector ?? 0;
                uint? endSector = sidecar?.DrawingEndSectorExclusive;
                PortableBluRayPreview.RenderReadback(
                    artifactPath, outputPath, act, previewSize, startSector, endSector, cancellationToken);
                break;
            }
        }

        return new { outputPath = Path.GetFullPath(outputPath), previewSize };
    }

    private object HandleExportImage(string requestId, JsonElement? parameters, CancellationToken cancellationToken)
    {
        OpticalDiscFamily family = ParseFamily(GetRequiredString(parameters, "discFamily"));
        string sourceImage = GetRequiredString(parameters, "sourceImage");
        string outputPath = GetRequiredString(parameters, "outputPath");
        ProjectGeometry geometry = DeserializeField<ProjectGeometry>(parameters, "geometry");
        ToneProfile tone = DeserializeOptionalField<ToneProfile?>(parameters, "tone") ?? ToneProfile.Photo;
        bool interleave = GetOptionalBool(parameters, "interleave", true);
        bool writeCue = GetOptionalBool(parameters, "writeCue", true);
        string? dataDirectory = GetOptionalString(parameters, "dataDirectory");
        string volumeLabel = GetOptionalString(parameters, "volumeLabel") ?? "DISC_IMAGE";
        bool filesAtOuterRing = GetOptionalBool(parameters, "filesAtOuterRing", false);
        bool invertMapping = GetOptionalBool(parameters, "invertMapping", false);
        bool dvdReadCompatibility = GetOptionalBool(parameters, "dvdReadCompatibility", false);
        string dvdReadCompatibilityMode = GetOptionalString(parameters, "dvdReadCompatibilityMode") ?? DvdReadCompatibilityModes.Current;
        bool useColor = GetOptionalBool(parameters, "useColor", false);

        IProgress<DiscJobProgress> progress = new ProgressRelay(p =>
            _emitProgress(new RpcProgressNotification(
                requestId,
                p.Stage,
                p.Message,
                p.Fraction,
                p.CompletedUnits,
                p.TotalUnits,
                p.Elapsed?.TotalSeconds)));

        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outputPath))!);

        switch (family)
        {
            case OpticalDiscFamily.CompactDisc:
            {
                CdDiscParameters cd = ToCdParameters(geometry);
                if (useColor)
                {
                    CdGenerationSummary rgbk = CdRgbkTrackExporter.ExportWave(
                        sourceImage,
                        outputPath,
                        cd,
                        writeCue: writeCue,
                        progress: p => _emitProgress(new RpcProgressNotification(
                            requestId, "generate", $"CD RGBK {p.Fraction:P1}", p.Fraction,
                            p.CompletedBytes, p.TotalBytes, p.Elapsed.TotalSeconds)),
                        cancellationToken: cancellationToken);
                    return new
                    {
                        outputPath = rgbk.OutputTrack,
                        cueSheetPath = rgbk.CueSheetPath,
                        bytesWritten = rgbk.BytesWritten,
                        summary = $"CD RGBK complete: {rgbk.Sectors} sectors, {rgbk.BytesWritten:N0} bytes in {rgbk.Elapsed.TotalSeconds:F1}s.",
                    };
                }

                DiscImageResult result = CdImageGenerator.Generate(
                    new CdImageRequest(
                        sourceImage, outputPath, cd, tone.Normalized(),
                        Interleave: interleave, WriteCue: writeCue,
                        DataDirectory: string.IsNullOrWhiteSpace(dataDirectory) ? null : dataDirectory,
                        VolumeLabel: volumeLabel, FilesAtOuterRing: filesAtOuterRing),
                    progress,
                    cancellationToken);
                return new { outputPath = result.OutputPath, summary = result.Summary };
            }
            case OpticalDiscFamily.Dvd:
            {
                DvdStreamingOptions dvd = ToDvdOptions(geometry, tone, dvdReadCompatibility, dvdReadCompatibilityMode);
                if (useColor)
                {
                    DvdHybridStreamingPlan? plan = !string.IsNullOrWhiteSpace(dataDirectory)
                        ? DvdStreamingGenerator.PrepareHybrid(dataDirectory, dvd, volumeLabel, filesAtOuterRing)
                        : null;
                    string fullOut = Path.GetFullPath(outputPath);
                    using FileStream stream = new(fullOut, FileMode.Create, FileAccess.Write, FileShare.None, 1024 * 1024, FileOptions.SequentialScan);
                    DvdStreamingSummary summary = plan is not null
                        ? DvdRgbkStreamingGenerator.GenerateHybrid(sourceImage, stream, dvd, plan,
                            p => _emitProgress(new RpcProgressNotification(
                                requestId, "generate", $"DVD RGBK {p.Fraction:P1}", p.Fraction,
                                p.CompletedBytes, p.TotalBytes, p.Elapsed.TotalSeconds)),
                            cancellationToken)
                        : DvdRgbkStreamingGenerator.Generate(sourceImage, stream, dvd,
                            p => _emitProgress(new RpcProgressNotification(
                                requestId, "generate", $"DVD RGBK {p.Fraction:P1}", p.Fraction,
                                p.CompletedBytes, p.TotalBytes, p.Elapsed.TotalSeconds)),
                            cancellationToken);
                    return new
                    {
                        outputPath = fullOut,
                        bytesWritten = summary.BytesWritten,
                        summary = $"DVD RGBK complete: {summary.Sectors} sectors, {summary.BytesWritten:N0} bytes in {summary.Elapsed.TotalSeconds:F1}s.",
                    };
                }

                DiscImageResult result = DvdImageGenerator.Generate(
                    new DvdImageRequest(
                        sourceImage, outputPath, dvd,
                        DataDirectory: string.IsNullOrWhiteSpace(dataDirectory) ? null : dataDirectory,
                        VolumeLabel: volumeLabel, FilesAtOuterRing: filesAtOuterRing),
                    progress,
                    cancellationToken);
                return new { outputPath = result.OutputPath, summary = result.Summary };
            }
            case OpticalDiscFamily.BluRay:
            {
                BluRayDiscParameters bd = ToBluRayParameters(geometry);
                BluRayImageRequest req = new(
                    sourceImage,
                    outputPath,
                    bd,
                    tone.Normalized(),
                    InvertMapping: invertMapping,
                    DataDirectory: string.IsNullOrWhiteSpace(dataDirectory) ? null : dataDirectory,
                    VolumeLabel: volumeLabel,
                    FilesAtOuterRing: filesAtOuterRing);

                DiscImageResult result = useColor
                    ? BluRayImageGenerator.GenerateDiffraction(
                        req,
                        (path, disc, ct) => BluRayImageLoader.LoadDiffraction(path, disc, disc.OutputOuterRadiusMm, ct),
                        progress,
                        cancellationToken)
                    : new BluRayImageGenerator(BluRayImageLoader.Load).Generate(req, progress, cancellationToken);
                return new { outputPath = result.OutputPath, summary = result.Summary };
            }
            default:
                throw new ArgumentOutOfRangeException(nameof(family));
        }
    }

    private static object HandleCalibrationCreateTarget(JsonElement? parameters)
    {
        CalibrationParameters calParams = DeserializeField<CalibrationParameters>(parameters, "parameters");
        string stage = (GetOptionalString(parameters, "stage") ?? "fine").ToLowerInvariant();
        CalibrationArtwork artwork = stage switch
        {
            "coarse" => CalibrationArtwork.AngleSweepBands,
            "boundary" => CalibrationArtwork.WavyBoundary,
            "fine" => CalibrationArtwork.ReferenceCross,
            _ => CalibrationArtwork.ReferenceCross,
        };
        string? readCompatMode = GetOptionalString(parameters, "dvdReadCompatibilityMode");
        CalibrationTarget target = CalibrationTarget.Create(calParams, artwork: artwork, dvdReadCompatibilityMode: readCompatMode);
        return target;
    }

    private object HandleCalibrationGenerateTarget(string requestId, JsonElement? parameters, CancellationToken cancellationToken)
    {
        CalibrationTarget target = DeserializeField<CalibrationTarget>(parameters, "target");
        string outputPath = GetRequiredString(parameters, "outputPath");
        bool cdInterleave = GetOptionalBool(parameters, "cdInterleave", true);
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outputPath))!);

        switch (target.Parameters.Kind)
        {
            case CalibrationDiscKind.Cd:
            {
                CdGenerationSummary summary = CdTrackGenerator.GeneratePattern(
                    target, outputPath, cdInterleave,
                    p => _emitProgress(new RpcProgressNotification(
                        requestId, "calibration-generate", $"CD target {p.Fraction:P1}", p.Fraction,
                        p.CompletedBytes, p.TotalBytes, p.Elapsed.TotalSeconds)),
                    cancellationToken);
                return new { outputPath = summary.OutputTrack, cueSheetPath = summary.CueSheetPath, bytesWritten = summary.BytesWritten };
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
                DvdStreamingSummary summary = DvdImageGenerator.GenerateCalibration(target, outputPath, opts, cancellationToken);
                return new { outputPath = Path.GetFullPath(outputPath), bytesWritten = summary.BytesWritten };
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
                BluRayPatternRangeMapping mapping = new(
                    bd, target.Sample, drawStart, drawEnd, target.Parameters.BluRayInvertMapping, allowParallelSampling: true);
                BluRayStreamingSummary summary = BluRayIsoGenerator.GenerateFile(
                    outputPath, plan, mapping,
                    new Progress<BluRayStreamingProgress>(p => _emitProgress(new RpcProgressNotification(
                        requestId, "calibration-generate", $"BD target {p.Fraction:P1}", p.Fraction,
                        p.CompletedBytes, p.TotalBytes, p.Elapsed.TotalSeconds))),
                    cancellationToken);
                return new { outputPath = Path.GetFullPath(outputPath), bytesWritten = summary.BytesWritten };
            }
            default:
                throw new ArgumentOutOfRangeException();
        }
    }

    private static object HandleCalibrationSuggestContours(JsonElement? parameters)
    {
        string photoPath = GetRequiredString(parameters, "photoPath");
        int count = GetOptionalInt(parameters, "count", 8);
        return PortableCalibrationPhoto.SuggestContours(photoPath, count);
    }

    private static object HandleCalibrationRectifyPhoto(JsonElement? parameters, CancellationToken cancellationToken)
    {
        string photoPath = GetRequiredString(parameters, "photoPath");
        string outputPath = GetRequiredString(parameters, "outputPath");
        List<CalibrationPoint> outer = DeserializeField<List<CalibrationPoint>>(parameters, "outerBoundary");
        List<CalibrationPoint> hole = DeserializeField<List<CalibrationPoint>>(parameters, "holeBoundary");
        double physicalOuterRadiusMm = GetOptionalDouble(parameters, "physicalOuterRadiusMm", 60.0);
        double physicalHoleRadiusMm = GetOptionalDouble(parameters, "physicalHoleRadiusMm", 7.5);
        int pixelSize = GetOptionalInt(parameters, "pixelSize", 0);
        return PortableCalibrationPhoto.RectifyToFile(
            photoPath, outputPath, outer, hole, physicalOuterRadiusMm, physicalHoleRadiusMm, 3.0, pixelSize, cancellationToken);
    }

    private static object HandleCalibrationFitWideBand(JsonElement? parameters, CancellationToken cancellationToken)
    {
        CalibrationTarget target = DeserializeField<CalibrationTarget>(parameters, "target");
        List<CalibrationRingObservation> observations = DeserializeField<List<CalibrationRingObservation>>(parameters, "observations");
        return CalibrationRingFitter.Fit(target, observations, cancellationToken);
    }

    private static object HandleCalibrationFitBoundary(JsonElement? parameters, CancellationToken cancellationToken)
    {
        CalibrationTarget target = DeserializeField<CalibrationTarget>(parameters, "target");
        List<CalibrationBoundarySegment> segments = DeserializeField<List<CalibrationBoundarySegment>>(parameters, "segments");
        CalibrationFitOptions? options = DeserializeOptionalField<CalibrationFitOptions?>(parameters, "options");
        return CalibrationBoundaryFitter.Fit(target, segments, options, cancellationToken);
    }

    private static object HandleCalibrationFitCross(JsonElement? parameters, CancellationToken cancellationToken)
    {
        CalibrationTarget target = DeserializeField<CalibrationTarget>(parameters, "target");
        List<CalibrationCrossTrace> traces = DeserializeField<List<CalibrationCrossTrace>>(parameters, "traces");
        CalibrationFitOptions? options = DeserializeOptionalField<CalibrationFitOptions?>(parameters, "options");
        return CalibrationCrossFitter.Fit(target, traces, options, cancellationToken);
    }

    private static object HandleCalibrationPredictOutline(JsonElement? parameters, CancellationToken cancellationToken)
    {
        CalibrationTarget target = DeserializeField<CalibrationTarget>(parameters, "target");
        CalibrationParameters actual = DeserializeField<CalibrationParameters>(parameters, "actual");
        double minRadius = GetRequiredDouble(parameters, "minRadiusMm");
        double maxRadius = GetRequiredDouble(parameters, "maxRadiusMm");
        double rotationRadians = GetOptionalDouble(parameters, "rotationRadians", 0);
        int armIndex = GetOptionalInt(parameters, "armIndex", 0);
        var points = CalibrationCrossPrediction.GetOutline(
            target, actual, minRadius, maxRadius, rotationRadians, armIndex, cancellationToken: cancellationToken);
        return new { points };
    }

    private static object HandleCalibrationLoadSession(JsonElement? parameters)
    {
        string path = GetRequiredString(parameters, "path");
        string json = File.ReadAllText(Path.GetFullPath(path));
        return CalibrationSessionJson.Deserialize(json);
    }

    private static object HandleCalibrationSaveSession(JsonElement? parameters)
    {
        string path = GetRequiredString(parameters, "path");
        CalibrationSession session = DeserializeField<CalibrationSession>(parameters, "session");
        string json = CalibrationSessionJson.Serialize(session);
        string full = Path.GetFullPath(path);
        Directory.CreateDirectory(Path.GetDirectoryName(full)!);
        File.WriteAllText(full, json);
        return new { saved = true, path = full };
    }

    internal static OpticalDiscFamily ParseFamily(string family) => family.Trim().ToLowerInvariant() switch
    {
        "cd" or "compactdisc" => OpticalDiscFamily.CompactDisc,
        "dvd" => OpticalDiscFamily.Dvd,
        "bd" or "bluray" or "blu-ray" => OpticalDiscFamily.BluRay,
        _ => throw new ArgumentException($"Unsupported disc family '{family}'."),
    };

    internal static long DefaultUsableSectors(OpticalDiscFamily family, long totalSectors) => family switch
    {
        OpticalDiscFamily.CompactDisc => Math.Max(1, totalSectors - 2),
        OpticalDiscFamily.Dvd => Math.Max(16, (totalSectors - 608) / 16 * 16),
        OpticalDiscFamily.BluRay => Math.Max(32, totalSectors / 32 * 32),
        _ => totalSectors,
    };

    internal static CdDiscParameters ToCdParameters(ProjectGeometry g) => new(
        g.InnerRadiusMm,
        g.OuterRadiusMm,
        g.Sectors,
        PitchLinear: g.PitchLinear,
        PitchQuadratic: g.PitchQuadratic,
        PitchCubic: g.PitchCubic,
        UsableSectors: g.UsableSectors ?? DefaultUsableSectors(OpticalDiscFamily.CompactDisc, g.Sectors));

    internal static DvdStreamingOptions ToDvdOptions(
        ProjectGeometry g,
        ToneProfile? tone,
        bool readCompat,
        string readCompatMode) => new(
        checked((uint)g.Sectors),
        g.InnerRadiusMm,
        g.OuterRadiusMm,
        PitchLinear: g.PitchLinear,
        PitchQuadratic: g.PitchQuadratic,
        PitchCubic: g.PitchCubic,
        Tone: tone?.Normalized(),
        ReadCompatibility: readCompat,
        UsableSectors: checked((uint)(g.UsableSectors ?? DefaultUsableSectors(OpticalDiscFamily.Dvd, g.Sectors))),
        ReadCompatibilityMode: readCompatMode);

    internal static BluRayDiscParameters ToBluRayParameters(ProjectGeometry g) => new(
        checked((uint)g.Sectors),
        1,
        g.InnerRadiusMm,
        g.OuterRadiusMm,
        PitchLinear: g.PitchLinear,
        PitchQuadratic: g.PitchQuadratic,
        PitchCubic: g.PitchCubic,
        UsableSectors: checked((uint)(g.UsableSectors ?? DefaultUsableSectors(OpticalDiscFamily.BluRay, g.Sectors))));

    private static string GetRequiredString(JsonElement? parameters, string property)
    {
        string? value = GetOptionalString(parameters, property);
        if (string.IsNullOrWhiteSpace(value))
            throw new ArgumentException($"Missing required string parameter '{property}'.");
        return value;
    }

    private static string? GetOptionalString(JsonElement? parameters, string property)
    {
        if (parameters is not { ValueKind: JsonValueKind.Object } obj)
            return null;
        return obj.TryGetProperty(property, out JsonElement element) && element.ValueKind == JsonValueKind.String
            ? element.GetString()
            : null;
    }

    private static bool GetOptionalBool(JsonElement? parameters, string property, bool defaultValue)
    {
        if (parameters is not { ValueKind: JsonValueKind.Object } obj)
            return defaultValue;
        return obj.TryGetProperty(property, out JsonElement element) && element.ValueKind is JsonValueKind.True or JsonValueKind.False
            ? element.GetBoolean()
            : defaultValue;
    }

    private static int GetOptionalInt(JsonElement? parameters, string property, int defaultValue)
    {
        if (parameters is not { ValueKind: JsonValueKind.Object } obj)
            return defaultValue;
        return obj.TryGetProperty(property, out JsonElement element) && element.ValueKind == JsonValueKind.Number
            ? element.GetInt32()
            : defaultValue;
    }

    private static double GetRequiredDouble(JsonElement? parameters, string property)
    {
        if (parameters is { ValueKind: JsonValueKind.Object } obj
            && obj.TryGetProperty(property, out JsonElement element)
            && element.ValueKind == JsonValueKind.Number)
        {
            return element.GetDouble();
        }
        throw new ArgumentException($"Missing required number parameter '{property}'.");
    }

    private static double GetOptionalDouble(JsonElement? parameters, string property, double defaultValue)
    {
        if (parameters is not { ValueKind: JsonValueKind.Object } obj)
            return defaultValue;
        return obj.TryGetProperty(property, out JsonElement element) && element.ValueKind == JsonValueKind.Number
            ? element.GetDouble()
            : defaultValue;
    }

    private static T DeserializeField<T>(JsonElement? parameters, string property)
    {
        if (parameters is not { ValueKind: JsonValueKind.Object } obj
            || !obj.TryGetProperty(property, out JsonElement element))
        {
            throw new ArgumentException($"Missing required parameter '{property}'.");
        }
        return element.Deserialize<T>(BridgeJson.Options)
            ?? throw new ArgumentException($"Parameter '{property}' could not be parsed.");
    }

    private static T? DeserializeOptionalField<T>(JsonElement? parameters, string property)
    {
        if (parameters is not { ValueKind: JsonValueKind.Object } obj
            || !obj.TryGetProperty(property, out JsonElement element)
            || element.ValueKind == JsonValueKind.Null)
        {
            return default;
        }
        return element.Deserialize<T>(BridgeJson.Options);
    }

    private sealed class ProgressRelay(Action<DiscJobProgress> onProgress) : IProgress<DiscJobProgress>
    {
        public void Report(DiscJobProgress value) => onProgress(value);
    }
}
