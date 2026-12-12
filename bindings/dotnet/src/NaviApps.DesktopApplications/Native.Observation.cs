using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.Win32.SafeHandles;

namespace NaviApps.DesktopApplications;

internal interface IApplicationObservation : IDisposable
{
    IReadOnlyList<ApplicationEvent> Poll();
}

internal static partial class Native
{
    [StructLayout(LayoutKind.Sequential)]
    private readonly struct ObservationStart
    {
        internal readonly IntPtr Owner;
        internal readonly IntPtr Failure;
    }

    [DllImport(Library, EntryPoint = "desktop_applications_observation_start", CallingConvention = CallingConvention.Cdecl)]
    private static extern ObservationStart Start(byte[] input, nuint length);
    [DllImport(Library, EntryPoint = "desktop_applications_observation_poll", CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr Poll(NativeObservation owner);
    [DllImport(Library, EntryPoint = "desktop_applications_observation_destroy", CallingConvention = CallingConvention.Cdecl)]
    private static extern void DestroyObservation(IntPtr owner);

    internal static IApplicationObservation StartObservation(EventSelection? selection)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("Windows application management requires Windows.");
        EnsureAbi();
        var input = JsonSerializer.SerializeToUtf8Bytes(new ObservationRequest(selection), ApplicationJson.Type<ObservationRequest>());
        var started = Start(input, (nuint)input.Length);
        if (started.Owner != IntPtr.Zero) return new NativeObservation(started.Owner);
        _ = Consume<WindowsReply<JsonElement>>(started.Failure).GetResult();
        throw new InvalidOperationException("Missing native observation.");
    }

    private sealed class NativeObservation : SafeHandleZeroOrMinusOneIsInvalid, IApplicationObservation
    {
        internal NativeObservation(IntPtr owner) : base(ownsHandle: true) => SetHandle(owner);

        public IReadOnlyList<ApplicationEvent> Poll() => Consume<WindowsReply<ApplicationEvent[]>>(Native.Poll(this)).GetResult();

        protected override bool ReleaseHandle()
        {
            DestroyObservation(handle);
            return true;
        }
    }
}
