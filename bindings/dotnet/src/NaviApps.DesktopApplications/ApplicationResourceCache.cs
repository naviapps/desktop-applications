using System.Runtime.CompilerServices;

namespace NaviApps.DesktopApplications;

/// <summary>Native installation/revision tokens, meaningful only on their source platform and machine.</summary>
public sealed record ApplicationResourceIdentity(ApplicationIdentifier Identifier, string Location, string Revision, string Variant);

/// <summary>Retains adapter values under Rust's bounded cache transitions. Returned values are borrowed;
/// callers serialize their use with invalidation/disposal. A loader transfers owned values to the cache.
/// Superseded loads return null and release unretained IDisposable values. A retired disposable
/// owner cannot be admitted again by this cache. Callbacks run outside the cache lock.</summary>
public sealed class ApplicationResourceCache<T> : IDisposable where T : class
{
    private static readonly object RetirementMarker = new();
    private readonly object gate = new();
    private readonly ResourceCacheHandle owner = Native.CreateResourceCache();
    private readonly Dictionary<ulong, T> values = new();
    private readonly ConditionalWeakTable<T, object> retiredOwners = new();
    private bool disposed;

    public T? Get(ApplicationResourceIdentity identity, Func<T?> load)
    {
        ArgumentNullException.ThrowIfNull(identity);
        ArgumentNullException.ThrowIfNull(load);
        ulong generation;
        IReadOnlyList<IDisposable> retired;
        lock (gate)
        {
            ObjectDisposedException.ThrowIf(disposed, this);
            var resolution = Native.ResolveResource(owner, identity);
            generation = resolution.Generation;
            retired = resolution.EvictedGeneration == 0 ? Array.Empty<IDisposable>() : Retire([resolution.EvictedGeneration]);
            // Resolve establishes a ready generation under this lock. Recheck only
            // after leaving it to release retired owners or admit a pending load.
            if (retired.Count == 0 && values.TryGetValue(generation, out var cached))
                return cached;
        }
        Release(retired);
        lock (gate)
        {
            if (disposed || !Native.CheckResourceLoad(owner, generation, admit: false)) return null;
        }
        var loaded = load();
        if (loaded is null) return null;
        bool retained;
        try
        {
            lock (gate)
            {
                retained = !disposed && !retiredOwners.TryGetValue(loaded, out _)
                    && Native.CheckResourceLoad(owner, generation, admit: true);
                if (retained) values[generation] = loaded;
                retired = retained ? Array.Empty<IDisposable>() : RetireUnowned([loaded]);
            }
        }
        catch (Exception error)
        {
            lock (gate)
                retired = RetireUnowned([loaded]);
            Release(retired, error);
            throw;
        }
        Release(retired);
        return retained ? loaded : null;
    }

    /// <summary>Invalidates every installation/variant of an identifier, or all resources.</summary>
    public void Invalidate(ApplicationIdentifier? identifier = null)
    {
        IReadOnlyList<IDisposable> retired;
        lock (gate)
        {
            ObjectDisposedException.ThrowIf(disposed, this);
            Span<ulong> evicted = stackalloc ulong[Native.ResourceCacheCapacity()];
            var count = Native.InvalidateResources(owner, identifier, evicted);
            retired = Retire(evicted[..count]);
        }
        Release(retired);
    }

    // Detach retired owners before callbacks so reentrant work sees coherent state.
    private IReadOnlyList<IDisposable> Retire(ReadOnlySpan<ulong> generations)
    {
        if (generations.IsEmpty) return Array.Empty<IDisposable>();
        var removed = new List<T>();
        foreach (var generation in generations)
            if (values.Remove(generation, out var value)) removed.Add(value);
        return RetireUnowned(removed);
    }

    private List<IDisposable> RetireUnowned(IEnumerable<T> removed)
    {
        // Record retirement before invoking any callbacks. The weak keys allow
        // aliases in live loads to be recognized without retaining released owners.
        var retired = new List<IDisposable>();
        foreach (var value in removed)
            if (value is IDisposable owned && !values.Values.Any(other => ReferenceEquals(value, other))
                && retiredOwners.TryAdd(value, RetirementMarker))
                retired.Add(owned);
        return retired;
    }

    private static void Release(IEnumerable<IDisposable> retired, Exception? failure = null)
    {
        List<Exception>? errors = failure is null ? null : new() { failure };
        foreach (var owned in retired)
            try { owned.Dispose(); }
            catch (Exception error) { (errors ??= new()).Add(error); }
        if (errors is { Count: 1 }) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(errors[0]).Throw();
        if (errors is { Count: > 1 }) throw new AggregateException(errors);
    }

    public void Dispose()
    {
        IReadOnlyList<IDisposable> retired;
        lock (gate)
        {
            if (disposed) return;
            disposed = true;
            var removed = values.Values.ToArray();
            values.Clear();
            retired = RetireUnowned(removed);
            owner.Dispose();
        }
        Release(retired);
    }
}
