using System.Runtime.InteropServices;

namespace NaviApps.DesktopApplications;

internal sealed class ResourceCacheHandle : SafeHandle
{
    internal ResourceCacheHandle(IntPtr value) : base(IntPtr.Zero, true) => SetHandle(value);
    public override bool IsInvalid => handle == IntPtr.Zero;
    protected override bool ReleaseHandle() { Native.DestroyResourceCache(handle); return true; }
}

internal static partial class Native
{
    [StructLayout(LayoutKind.Sequential)]
    private readonly unsafe struct ResourceText(byte* data, int length)
    {
        public readonly byte* Data = data;
        public readonly nuint Length = (nuint)length;
    }

    [StructLayout(LayoutKind.Sequential)]
    private readonly struct ResourceIdentifier(ApplicationIdentifierKind kind, ResourceText value)
    {
        public readonly uint Kind = (uint)kind;
        public readonly ResourceText Value = value;
    }

    [StructLayout(LayoutKind.Sequential)]
    private readonly struct ResourceIdentity(
        ResourceIdentifier identifier, ResourceText location, ResourceText revision, ResourceText variant)
    {
        public readonly ResourceIdentifier Identifier = identifier;
        public readonly ResourceText Location = location;
        public readonly ResourceText Revision = revision;
        public readonly ResourceText Variant = variant;
    }

    [StructLayout(LayoutKind.Sequential)]
    internal readonly struct ResourceResolution
    {
        public readonly ulong Generation;
        public readonly ulong EvictedGeneration;
        public readonly int Status;
    }

    [DllImport(Library, EntryPoint = "desktop_applications_resource_cache_create", CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr CreateResourceCacheNative();
    [DllImport(Library, EntryPoint = "desktop_applications_resource_cache_resolve", CallingConvention = CallingConvention.Cdecl)]
    private static extern ResourceResolution ResolveResourceNative(ResourceCacheHandle owner, in ResourceIdentity identity);
    [DllImport(Library, EntryPoint = "desktop_applications_resource_cache_capacity", CallingConvention = CallingConvention.Cdecl)]
    private static extern nuint ResourceCacheCapacityNative();
    [DllImport(Library, EntryPoint = "desktop_applications_resource_cache_invalidate", CallingConvention = CallingConvention.Cdecl)]
    private static extern unsafe int InvalidateResourcesNative(ResourceCacheHandle owner, ResourceIdentifier* identifier, ulong* evicted, nuint capacity);
    [DllImport(Library, EntryPoint = "desktop_applications_resource_cache_check_load", CallingConvention = CallingConvention.Cdecl)]
    private static extern int CheckResourceLoadNative(ResourceCacheHandle owner, ulong generation, byte admit);
    [DllImport(Library, EntryPoint = "desktop_applications_resource_cache_destroy", CallingConvention = CallingConvention.Cdecl)]
    internal static extern void DestroyResourceCache(IntPtr owner);

    internal static ResourceCacheHandle CreateResourceCache()
    {
        EnsureAbi();
        var owner = new ResourceCacheHandle(CreateResourceCacheNative());
        if (owner.IsInvalid) { owner.Dispose(); throw new InvalidOperationException("Native cache owner unavailable."); }
        return owner;
    }

    internal static unsafe ResourceResolution ResolveResource(ResourceCacheHandle owner, ApplicationResourceIdentity identity)
    {
        if (identity.Identifier is null) throw new ArgumentException("InvalidIdentifier");
        var identifier = ApplicationJson.StrictUtf8.GetBytes(identity.Identifier.Value ?? "");
        var location = ApplicationJson.StrictUtf8.GetBytes(identity.Location ?? "");
        var revision = ApplicationJson.StrictUtf8.GetBytes(identity.Revision ?? "");
        var variant = ApplicationJson.StrictUtf8.GetBytes(identity.Variant ?? "");
        fixed (byte* id = identifier, path = location, version = revision, resource = variant)
        {
            var native = new ResourceIdentity(
                new ResourceIdentifier(identity.Identifier.Kind, new ResourceText(id, identifier.Length)),
                new ResourceText(path, location.Length),
                new ResourceText(version, revision.Length),
                new ResourceText(resource, variant.Length));
            var resolution = ResolveResourceNative(owner, in native);
            CheckCacheStatus(resolution.Status);
            return resolution;
        }
    }

    internal static int ResourceCacheCapacity() => checked((int)ResourceCacheCapacityNative());

    internal static unsafe int InvalidateResources(ResourceCacheHandle owner, ApplicationIdentifier? identifier, Span<ulong> evicted)
    {
        int count;
        fixed (ulong* output = evicted)
        {
            if (identifier is null)
                count = InvalidateResourcesNative(owner, null, output, (nuint)evicted.Length);
            else
            {
                var value = ApplicationJson.StrictUtf8.GetBytes(identifier.Value ?? "");
                fixed (byte* text = value)
                {
                    var native = new ResourceIdentifier(identifier.Kind, new ResourceText(text, value.Length));
                    count = InvalidateResourcesNative(owner, &native, output, (nuint)evicted.Length);
                }
            }
        }
        CheckCacheStatus(Math.Min(0, count));
        return count;
    }

    private static void CheckCacheStatus(int status)
    {
        if (status != 0)
            throw status switch
            {
                -2 => new ArgumentException("InvalidIdentifier"),
                -3 => new ArgumentException("InvalidResource"),
                -4 => new ArgumentException("GenerationExhausted"),
                _ => new InvalidOperationException("Native application query failed.")
            };
    }

    internal static bool CheckResourceLoad(ResourceCacheHandle owner, ulong generation, bool admit) =>
        CheckResourceLoadNative(owner, generation, admit ? (byte)1 : (byte)0) switch
        {
            0 => false,
            1 => true,
            _ => throw new InvalidOperationException("Native application query failed.")
        };
}
