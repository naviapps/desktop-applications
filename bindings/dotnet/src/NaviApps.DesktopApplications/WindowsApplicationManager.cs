using System.Runtime.CompilerServices;
using System.Text.Json;

namespace NaviApps.DesktopApplications;

public enum ApplicationOperationErrorCode { InvalidInput, Unavailable, TargetChanged, RequestRejected, NativeFailure }

public sealed class ApplicationOperationException : Exception
{
    public ApplicationOperationErrorCode Code { get; }
    public uint? NativeCode { get; }
    internal ApplicationOperationException(JsonElement failure) : base(failure.ToString())
    {
        if (failure.ValueKind == JsonValueKind.String)
        {
            Code = failure.GetString() switch
            {
                "invalidInput" => ApplicationOperationErrorCode.InvalidInput,
                "unavailable" => ApplicationOperationErrorCode.Unavailable,
                "targetChanged" => ApplicationOperationErrorCode.TargetChanged,
                "requestRejected" => ApplicationOperationErrorCode.RequestRejected,
                _ => throw new InvalidOperationException("Unknown native application failure.")
            };
        }
        else
        {
            Code = ApplicationOperationErrorCode.NativeFailure;
            NativeCode = failure.GetProperty("native").GetUInt32();
        }
    }
}

/// <summary>Native Windows app operations; callers own permission and selection policy.</summary>
public sealed class WindowsApplicationManager
{
    private static readonly EmptyRequest Empty = new();
    private readonly Func<EventSelection?, IApplicationObservation> startObservation;
    private readonly TimeProvider clock;

    public WindowsApplicationManager() : this(Native.StartObservation) { }

    internal WindowsApplicationManager(Func<EventSelection?, IApplicationObservation> startObservation, TimeProvider? clock = null)
    {
        this.startObservation = startObservation;
        this.clock = clock ?? TimeProvider.System;
    }

    private static TResult Call<TInput, TResult>(uint operation, TInput input)
    {
        if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException("Windows application management requires Windows.");
        return Native.Call<TInput, WindowsReply<TResult>>(operation, input).GetResult();
    }

    private static void Control(uint operation, ApplicationSnapshot target, bool force) =>
        _ = Call<ControlRequest, JsonElement>(operation, new(target, force));

#pragma warning disable CA1822 // Instance operations preserve the public native-adapter contract.
    public IReadOnlyList<ApplicationSnapshot> GetRunningApplications() => Call<EmptyRequest, ApplicationSnapshot[]>(10, Empty);
    public ApplicationSnapshot GetForegroundApplication() => Call<EmptyRequest, ApplicationSnapshot>(11, Empty);
    public ApplicationSnapshot GetApplication(uint processId) => Call<ProcessRequest, ApplicationSnapshot>(12, new(processId));
    public uint LaunchApplication(string executable, IReadOnlyList<string>? arguments = null) =>
        Call<LaunchRequest, uint>(13, new(executable, arguments ?? Array.Empty<string>()));
    public void ActivateApplication(ApplicationSnapshot target) => Control(14, target, false);
    public void TerminateApplication(ApplicationSnapshot target, bool force = false) => Control(15, target, force);

    /// <summary>Samples visible desktop applications; transitions between samples may be missed.
    /// Cancellation stops observation and never terminates another application.</summary>
    public IAsyncEnumerable<ApplicationEvent> ObserveAsync(
        TimeSpan interval, CancellationToken cancellationToken = default) =>
        ObserveCoreAsync(interval, null, null, null, cancellationToken);

    /// <summary>Observes only the selected lifecycle kinds. An empty selection does not sample applications.</summary>
    public IAsyncEnumerable<ApplicationEvent> ObserveAsync(
        IEnumerable<ApplicationLifecycle> lifecycles, TimeSpan interval, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(lifecycles);
        var selected = lifecycles.ToArray();
        if (selected.Any(kind => !Enum.IsDefined(kind))) throw new ArgumentOutOfRangeException(nameof(lifecycles));
        return ObserveCoreAsync(interval, selected, null, null, cancellationToken);
    }

    public IAsyncEnumerable<ApplicationSnapshot> LaunchEventsAsync(
        TimeSpan interval, CancellationToken cancellationToken = default) =>
        ObserveSnapshotsAsync(ApplicationLifecycle.Launched, interval, cancellationToken);

    public IAsyncEnumerable<ApplicationSnapshot> TerminationEventsAsync(
        TimeSpan interval, CancellationToken cancellationToken = default) =>
        ObserveSnapshotsAsync(ApplicationLifecycle.Terminated, interval, cancellationToken);

    public IAsyncEnumerable<ApplicationSnapshot> ActivationEventsAsync(
        TimeSpan interval, CancellationToken cancellationToken = default) =>
        ObserveSnapshotsAsync(ApplicationLifecycle.Activated, interval, cancellationToken);

    public IAsyncEnumerable<ApplicationSnapshot> DeactivationEventsAsync(
        TimeSpan interval, CancellationToken cancellationToken = default) =>
        ObserveSnapshotsAsync(ApplicationLifecycle.Deactivated, interval, cancellationToken);

    /// <summary>Waits for a future sampled event. An elapsed deadline, invalid identifier or cancellation returns null.</summary>
    public async Task<ApplicationEvent?> WaitForApplicationEventAsync(
        ApplicationLifecycle lifecycle, ApplicationIdentifier identifier, TimeSpan interval,
        TimeSpan? timeout = null, CancellationToken cancellationToken = default)
    {
        if (cancellationToken.IsCancellationRequested || timeout <= TimeSpan.Zero) return null;
        ObservationDeadline? deadline = timeout is { } limit ? new(clock, clock.GetTimestamp(), limit) : null;
        ArgumentNullException.ThrowIfNull(identifier);
        if (!Enum.IsDefined(lifecycle)) throw new ArgumentOutOfRangeException(nameof(lifecycle));
        try { identifier = ApplicationIdentifier.Create(identifier.Kind, identifier.Value); }
        catch (ArgumentException) { return null; }
        try
        {
            await foreach (var item in ObserveCoreAsync(interval, [lifecycle], identifier, deadline, cancellationToken).ConfigureAwait(false))
                return cancellationToken.IsCancellationRequested || deadline?.HasElapsed == true ? null : item;
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested) { }
        return null;
    }

    public Task<ApplicationSnapshot?> WaitForApplicationLaunchAsync(
        ApplicationIdentifier identifier, TimeSpan interval, TimeSpan? timeout = null, CancellationToken cancellationToken = default) =>
        WaitForSnapshotAsync(ApplicationLifecycle.Launched, identifier, interval, timeout, cancellationToken);

    public Task<ApplicationSnapshot?> WaitForApplicationTerminationAsync(
        ApplicationIdentifier identifier, TimeSpan interval, TimeSpan? timeout = null, CancellationToken cancellationToken = default) =>
        WaitForSnapshotAsync(ApplicationLifecycle.Terminated, identifier, interval, timeout, cancellationToken);

    public Task<ApplicationSnapshot?> WaitForApplicationActivationAsync(
        ApplicationIdentifier identifier, TimeSpan interval, TimeSpan? timeout = null, CancellationToken cancellationToken = default) =>
        WaitForSnapshotAsync(ApplicationLifecycle.Activated, identifier, interval, timeout, cancellationToken);

    public Task<ApplicationSnapshot?> WaitForApplicationDeactivationAsync(
        ApplicationIdentifier identifier, TimeSpan interval, TimeSpan? timeout = null, CancellationToken cancellationToken = default) =>
        WaitForSnapshotAsync(ApplicationLifecycle.Deactivated, identifier, interval, timeout, cancellationToken);

    private async Task<ApplicationSnapshot?> WaitForSnapshotAsync(
        ApplicationLifecycle lifecycle, ApplicationIdentifier identifier, TimeSpan interval,
        TimeSpan? timeout, CancellationToken cancellationToken) =>
        (await WaitForApplicationEventAsync(lifecycle, identifier, interval, timeout, cancellationToken).ConfigureAwait(false))?.Application;

    private async IAsyncEnumerable<ApplicationSnapshot> ObserveSnapshotsAsync(
        ApplicationLifecycle lifecycle, TimeSpan interval, [EnumeratorCancellation] CancellationToken cancellationToken)
    {
        await foreach (var item in ObserveAsync([lifecycle], interval, cancellationToken).ConfigureAwait(false))
            yield return item.Application;
    }

    private readonly record struct ObservationDeadline(TimeProvider Clock, long Started, TimeSpan Timeout)
    {
        internal TimeSpan Remaining => Timeout - Clock.GetElapsedTime(Started);
        internal bool HasElapsed => Remaining <= TimeSpan.Zero;
    }

    private static async ValueTask<bool> WaitForNextSampleAsync(
        PeriodicTimer timer, ObservationDeadline? deadline, CancellationToken cancellationToken)
    {
        if (deadline is not { } limit)
            return await timer.WaitForNextTickAsync(cancellationToken).ConfigureAwait(false);
        var remaining = limit.Remaining;
        if (remaining <= TimeSpan.Zero) return false;
        var nextTick = timer.WaitForNextTickAsync(cancellationToken);
        if (remaining >= timer.Period)
            return await nextTick.ConfigureAwait(false);
        // Leave the next poll scheduled. Changing the period can postpone a tick that is due before the deadline.
        var wait = TimeSpan.FromMilliseconds(Math.Ceiling(remaining.TotalMilliseconds));
        try { return await nextTick.AsTask().WaitAsync(wait, limit.Clock, CancellationToken.None).ConfigureAwait(false); }
        catch (TimeoutException) { return false; }
    }

    private async IAsyncEnumerable<ApplicationEvent> ObserveCoreAsync(
        TimeSpan interval, ApplicationLifecycle[]? lifecycles, ApplicationIdentifier? identifier,
        ObservationDeadline? deadline, [EnumeratorCancellation] CancellationToken cancellationToken)
    {
        if (interval < TimeSpan.FromMilliseconds(50) || interval > TimeSpan.FromDays(1)) throw new ArgumentOutOfRangeException(nameof(interval));
        if (lifecycles is { Length: 0 } || deadline?.HasElapsed == true) yield break;
        cancellationToken.ThrowIfCancellationRequested();
        var selection = lifecycles is null ? null : new EventSelection(lifecycles, identifier);
        using var observation = startObservation(selection);
        using var timer = new PeriodicTimer(interval, clock);
        while (await WaitForNextSampleAsync(timer, deadline, cancellationToken).ConfigureAwait(false))
        {
            if (deadline?.HasElapsed == true) yield break;
            IReadOnlyList<ApplicationEvent> events;
            try { events = observation.Poll(); }
            catch (ArgumentException) when (cancellationToken.IsCancellationRequested || deadline?.HasElapsed == true)
            {
                // Sampling and reconciliation finish together in Rust. Cancellation or
                // an elapsed deadline still takes precedence over a rejected sample.
                cancellationToken.ThrowIfCancellationRequested();
                yield break;
            }
            cancellationToken.ThrowIfCancellationRequested();
            if (deadline?.HasElapsed == true) yield break;
            foreach (var item in events)
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (deadline?.HasElapsed == true) yield break;
                yield return item;
            }
        }
    }
#pragma warning restore CA1822
}
