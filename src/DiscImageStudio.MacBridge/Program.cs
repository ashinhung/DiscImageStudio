using System.Collections.Concurrent;
using System.Text;
using System.Text.Json;

namespace DiscImageStudio.MacBridge;

internal static class Program
{
    private static async Task<int> Main(string[] args)
    {
        Console.InputEncoding = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);
        Console.OutputEncoding = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false);

        using CancellationTokenSource processCts = new();
        Console.CancelKeyPress += (_, e) =>
        {
            e.Cancel = true;
            processCts.Cancel();
        };

        if (args.Length == 0 || args[0] is "--help" or "-h" or "help")
        {
            Console.WriteLine("Disc Image Studio macOS Bridge (JSON-RPC worker + binary streaming runner)");
            Console.WriteLine("Usage:");
            Console.WriteLine("  disc-image-studio-bridge rpc");
            Console.WriteLine("  disc-image-studio-bridge stream --request-file <path> | --request-base64 <b64> | --stdin-json");
            Console.WriteLine("  disc-image-studio-bridge --version");
            return 0;
        }

        if (args[0] is "--version" or "-v")
        {
            Console.WriteLine($"protocol={BridgeJson.ProtocolVersion}");
            return 0;
        }

        if (args[0] == "stream")
        {
            return StreamRunner.Run(args[1..], processCts.Token);
        }

        if (args[0] == "rpc")
        {
            return await RunRpcLoopAsync(processCts.Token);
        }

        Console.Error.WriteLine($"Unknown mode '{args[0]}'. Expected 'rpc' or 'stream'.");
        return 2;
    }

    private static async Task<int> RunRpcLoopAsync(CancellationToken processToken)
    {
        object writeLock = new();
        void WriteLine(object payload)
        {
            string line = JsonSerializer.Serialize(payload, BridgeJson.Options);
            lock (writeLock)
            {
                Console.Out.WriteLine(line);
                Console.Out.Flush();
            }
        }

        BridgeHandlers handlers = new(notification => WriteLine(notification));
        ConcurrentDictionary<string, CancellationTokenSource> active = new(StringComparer.Ordinal);
        List<Task> inflight = [];

        while (!processToken.IsCancellationRequested)
        {
            string? line = await Console.In.ReadLineAsync(processToken);
            if (line is null)
                break;
            if (string.IsNullOrWhiteSpace(line))
                continue;

            RpcRequest? request;
            try
            {
                request = JsonSerializer.Deserialize<RpcRequest>(line, BridgeJson.Options);
                if (request is null || string.IsNullOrWhiteSpace(request.Id) || string.IsNullOrWhiteSpace(request.Method))
                {
                    WriteLine(new RpcResponse(request?.Id ?? "", false, Error: new RpcError("invalid_request", "Request must include non-empty id and method.")));
                    continue;
                }
            }
            catch (Exception ex)
            {
                WriteLine(new RpcResponse("", false, Error: new RpcError("parse_error", ex.Message)));
                continue;
            }

            if (request.Method == "shutdown")
            {
                WriteLine(new RpcResponse(request.Id, true, Result: new { shuttingDown = true }));
                break;
            }

            if (request.Method == "cancel")
            {
                string? targetId = null;
                if (request.Params is { ValueKind: JsonValueKind.Object } p
                    && p.TryGetProperty("targetId", out JsonElement el)
                    && el.ValueKind == JsonValueKind.String)
                {
                    targetId = el.GetString();
                }

                bool cancelled = false;
                if (!string.IsNullOrEmpty(targetId) && active.TryGetValue(targetId, out CancellationTokenSource? targetCts))
                {
                    targetCts.Cancel();
                    cancelled = true;
                }
                WriteLine(new RpcResponse(request.Id, true, Result: new { cancelled, targetId }));
                continue;
            }

            CancellationTokenSource reqCts = CancellationTokenSource.CreateLinkedTokenSource(processToken);
            active[request.Id] = reqCts;

            Task worker = Task.Run(() =>
            {
                try
                {
                    object? result = handlers.Dispatch(request.Id, request.Method, request.Params, reqCts.Token);
                    WriteLine(new RpcResponse(request.Id, true, Result: result));
                }
                catch (OperationCanceledException)
                {
                    WriteLine(new RpcResponse(request.Id, false, Error: new RpcError("cancelled", "Request was cancelled.")));
                }
                catch (Exception ex)
                {
                    WriteLine(new RpcResponse(request.Id, false, Error: new RpcError(ex.GetType().Name, ex.Message, ex.StackTrace)));
                }
                finally
                {
                    active.TryRemove(request.Id, out _);
                    reqCts.Dispose();
                }
            }, CancellationToken.None);

            lock (inflight)
            {
                inflight.RemoveAll(t => t.IsCompleted);
                inflight.Add(worker);
            }
        }

        foreach (var kvp in active)
            kvp.Value.Cancel();

        Task[] remaining;
        lock (inflight)
            remaining = [.. inflight];
        if (remaining.Length > 0)
            await Task.WhenAll(remaining);

        return 0;
    }
}
