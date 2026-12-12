using System.Runtime.InteropServices;
using System.Text.Json;

namespace NaviApps.DesktopApplications;

internal static partial class Native
{
    private const string Library = "desktop_applications";
    [DllImport(Library, EntryPoint = "desktop_applications_abi_version", CallingConvention = CallingConvention.Cdecl)]
    private static extern uint AbiVersion();
    [DllImport(Library, EntryPoint = "desktop_applications_query", CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr Query(uint operation, byte[] data, nuint size);
    [DllImport(Library, EntryPoint = "desktop_applications_buffer_data", CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr Data(IntPtr owner, out nuint size);
    [DllImport(Library, EntryPoint = "desktop_applications_buffer_free", CallingConvention = CallingConvention.Cdecl)]
    private static extern void Free(IntPtr owner);

    internal static TResult Call<TInput, TResult>(uint operation, TInput input, bool allowNull = false)
    {
        EnsureAbi();
        var data = JsonSerializer.SerializeToUtf8Bytes(input, ApplicationJson.Type<TInput>());
        IntPtr owner = Query(operation, data, (nuint)data.Length);
        return Consume<TResult>(owner, allowNull);
    }
    private static void EnsureAbi()
    {
        if (AbiVersion() != 3) throw new InvalidOperationException("Native ABI mismatch.");
    }
    // The typed decoder consumes the borrowed span before the native owner is released.
    private static unsafe TResult Consume<TResult>(IntPtr owner, bool allowNull = false)
    {
        if (owner == IntPtr.Zero) throw new InvalidOperationException("Native application query failed.");
        try
        {
            IntPtr pointer = Data(owner, out nuint length);
            if (pointer == IntPtr.Zero || length > 64 * 1024 * 1024) throw new InvalidOperationException("Invalid native response.");
            var bytes = new ReadOnlySpan<byte>(pointer.ToPointer(), checked((int)length));
            var reply = JsonSerializer.Deserialize(bytes, ApplicationJson.Type<NativeReply<TResult>>()) ??
                throw new InvalidOperationException("Missing native value.");
            if (reply.Error.ValueKind != JsonValueKind.Undefined) throw new ArgumentException(reply.Error.GetString());
            if (reply.Value is null && !allowNull) throw new InvalidOperationException("Missing native value.");
            return reply.Value!;
        }
        finally { Free(owner); }
    }
}
