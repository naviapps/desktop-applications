using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;

namespace NaviApps.DesktopApplications;

internal sealed record TargetRequest(ApplicationSnapshot Expected, ApplicationSnapshot Actual);
internal sealed record ReconcileRequest(ApplicationState Previous, ApplicationState Current,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] EventSelection? Selection);
internal sealed record EventSelection(ApplicationLifecycle[] Lifecycles, ApplicationIdentifier? Identifier);
internal sealed record ObservationRequest(EventSelection? Selection);
internal sealed record EmptyRequest;
internal sealed record ProcessRequest(uint ProcessId);
internal sealed record LaunchRequest(string Executable, IReadOnlyList<string> Arguments);
internal sealed record ControlRequest(ApplicationSnapshot Target, bool Force);
internal sealed record ResolveResource(string Action, ApplicationResourceIdentity Resource);
internal sealed record InvalidateResources(string Action, ApplicationIdentifier? Identifier);
[JsonUnmappedMemberHandling(JsonUnmappedMemberHandling.Skip)]
internal sealed record ResourceTransition(ulong? Generation, IReadOnlyList<ulong> EvictedGenerations);

[JsonUnmappedMemberHandling(JsonUnmappedMemberHandling.Skip)]
internal sealed class NativeReply<T>
{
    public T? Value { get; init; }
    public JsonElement Error { get; init; }
}

[JsonUnmappedMemberHandling(JsonUnmappedMemberHandling.Skip)]
internal sealed class WindowsReply<T>
{
    public T? Result { get; init; }
    public JsonElement Failure { get; init; }

    internal T GetResult()
    {
        if (Failure.ValueKind != JsonValueKind.Undefined) throw new ApplicationOperationException(Failure);
        return Result ?? throw new InvalidOperationException("Missing native value.");
    }
}

[JsonSourceGenerationOptions(GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(ApplicationIdentifier))]
[JsonSerializable(typeof(TargetRequest))]
[JsonSerializable(typeof(ReconcileRequest))]
[JsonSerializable(typeof(ObservationRequest))]
[JsonSerializable(typeof(EmptyRequest))]
[JsonSerializable(typeof(ProcessRequest))]
[JsonSerializable(typeof(LaunchRequest))]
[JsonSerializable(typeof(ControlRequest))]
[JsonSerializable(typeof(ResolveResource))]
[JsonSerializable(typeof(InvalidateResources))]
[JsonSerializable(typeof(NativeReply<ApplicationIdentifier>))]
[JsonSerializable(typeof(NativeReply<ApplicationTargetValidationError?>))]
[JsonSerializable(typeof(NativeReply<ApplicationReconciliation>))]
[JsonSerializable(typeof(NativeReply<ResourceTransition>))]
[JsonSerializable(typeof(NativeReply<WindowsReply<ApplicationEvent[]>>))]
[JsonSerializable(typeof(NativeReply<WindowsReply<ApplicationSnapshot[]>>))]
[JsonSerializable(typeof(NativeReply<WindowsReply<ApplicationSnapshot>>))]
[JsonSerializable(typeof(NativeReply<WindowsReply<uint>>))]
[JsonSerializable(typeof(NativeReply<WindowsReply<JsonElement>>))]
internal sealed partial class ApplicationJson : JsonSerializerContext
{
    private static readonly ApplicationJson Wire = new(new JsonSerializerOptions
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        Converters =
        {
            new JsonStringEnumConverter<ApplicationIdentifierKind>(JsonNamingPolicy.CamelCase),
            new JsonStringEnumConverter<ApplicationLifecycle>(JsonNamingPolicy.CamelCase),
            new JsonStringEnumConverter<ApplicationTargetValidationError>(JsonNamingPolicy.CamelCase),
            new ExactStringConverter(),
        }
    });

    internal static JsonTypeInfo<T> Type<T>() => (JsonTypeInfo<T>)Wire.GetTypeInfo(typeof(T))!;

    private sealed class ExactStringConverter : JsonConverter<string>
    {
        private static readonly UTF8Encoding StrictUtf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

        public override string? Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options) =>
            reader.GetString();

        public override void Write(Utf8JsonWriter writer, string value, JsonSerializerOptions options)
        {
            // The JSON writer would replace an unpaired surrogate before Rust could reject it.
            _ = StrictUtf8.GetByteCount(value);
            writer.WriteStringValue(value);
        }
    }
}
