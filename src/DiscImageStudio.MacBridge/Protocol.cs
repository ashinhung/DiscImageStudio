using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DiscImageStudio.MacBridge;

public static class BridgeJson
{
    public const int ProtocolVersion = 1;

    public static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase) },
    };
}

public sealed record RpcRequest(
    string Id,
    string Method,
    JsonElement? Params = null);

public sealed record RpcError(
    string Code,
    string Message,
    string? Details = null);

public sealed record RpcResponse(
    string Id,
    bool Ok,
    object? Result = null,
    RpcError? Error = null)
{
    public string Type => "response";
}

public sealed record RpcProgressNotification(
    string RequestId,
    string Stage,
    string Message,
    double? Fraction = null,
    long? CompletedBytes = null,
    long? TotalBytes = null,
    double? ElapsedSeconds = null)
{
    public string Type => "progress";
}

public sealed record StreamEventFrame(
    string Event,
    string? Stage = null,
    string? Message = null,
    double? Fraction = null,
    long? CompletedBytes = null,
    long? TotalBytes = null,
    double? ElapsedSeconds = null,
    string? ErrorCode = null);
