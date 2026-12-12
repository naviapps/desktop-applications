namespace NaviApps.DesktopApplications.Tests;

[TestClass]
public sealed class ApplicationEventTests
{
    private static readonly TimeSpan Interval = TimeSpan.FromMilliseconds(50);
    private static readonly TimeSpan Budget = TimeSpan.FromSeconds(5);
    private static readonly ApplicationIdentifier Target = new(ApplicationIdentifierKind.Executable, @"C:\Owned\Fixture.exe");
    private static readonly ApplicationSnapshot First = new(new(42, 100), Target, "Fixture", false);
    private static readonly ApplicationState Previous = new([First], First.Identity);

    [TestMethod]
    public async Task EmptyObservationFilterDoesNotSample()
    {
        var inert = CreateManager(() => throw new AssertFailedException("Unexpected sample."));
        await using var events = inert.ObserveAsync([], Interval).GetAsyncEnumerator();
        Assert.IsFalse(await events.MoveNextAsync());
    }

    [TestMethod]
    public async Task ExpiredCancelledAndInvalidLaunchWaitsDoNotSample()
    {
        var inert = CreateManager(() => throw new AssertFailedException("Unexpected sample."));
        Assert.IsNull(await inert.WaitForApplicationLaunchAsync(Target, Interval, TimeSpan.Zero));
        using var canceled = new CancellationTokenSource();
        canceled.Cancel();
        Assert.IsNull(await inert.WaitForApplicationLaunchAsync(Target, Interval, cancellationToken: canceled.Token));
        Assert.IsNull(await inert.WaitForApplicationLaunchAsync(Target with { Value = "" }, Interval));
    }

    [TestMethod]
    public async Task ObservationCopiesTheFilterAndReportsReplacementInOrder()
    {
        var reused = First with { Identity = First.Identity with { StartTime = 101 } };
        var manager = Manager(Previous, new([reused], reused.Identity));
        var kinds = new[] { ApplicationLifecycle.Terminated, ApplicationLifecycle.Activated };
        var observation = manager.ObserveAsync(kinds, Interval);
        Array.Fill(kinds, ApplicationLifecycle.Launched);
        using var cancellation = new CancellationTokenSource(Budget);
        await using var events = observation.GetAsyncEnumerator(cancellation.Token);
        Assert.IsTrue(await events.MoveNextAsync());
        Assert.AreEqual(ApplicationLifecycle.Terminated, events.Current.Lifecycle);
        Assert.AreEqual(First with { Terminated = true }, events.Current.Application);
        Assert.IsTrue(await events.MoveNextAsync());
        Assert.AreEqual(ApplicationLifecycle.Activated, events.Current.Lifecycle);
        Assert.AreEqual(reused, events.Current.Application);
    }

    [TestMethod]
    public async Task LaunchWaitSkipsUnrelatedApplication()
    {
        var other = First with
        {
            Identity = new(43, 100),
            Identifier = Target with { Value = @"C:\Owned\Other.exe" },
        };
        var manager = Manager(ApplicationState.Empty, new([other], null), new([other, First], null));
        Assert.AreEqual(First, await manager.WaitForApplicationLaunchAsync(Target, Interval, Budget));
    }

    [TestMethod]
    public async Task LaunchWaitDoesNotReplayAnExistingApplication()
    {
        var manager = Manager(Previous, Previous);
        Assert.IsNull(await manager.WaitForApplicationLaunchAsync(Target, TimeSpan.FromDays(1), Interval)
            .WaitAsync(Budget));
    }

    [TestMethod]
    [DataRow(-1, true)]
    [DataRow(0, false)]
    [DataRow(1, false)]
    public async Task LaunchWaitChecksDeadlineAfterMatchingSample(int ticksFromDeadline, bool expectedMatch)
    {
        var clock = new ObservationClock();
        var samples = 0;
        var manager = CreateManager(() =>
        {
            if (samples++ == 0) return ApplicationState.Empty;
            clock.SetTimestamp(Budget.Ticks + ticksFromDeadline);
            return Previous;
        }, clock);

        var wait = manager.WaitForApplicationLaunchAsync(Target, Interval, Budget);
        clock.AdvanceTo(Interval.TotalMilliseconds);
        var result = await wait.WaitAsync(Budget);

        Assert.AreEqual(expectedMatch ? First : null, result);
        Assert.AreEqual(2, samples);
    }

    [TestMethod]
    [DataRow(125.0)]
    [DataRow(100.25)]
    public async Task LaunchWaitKeepsScheduledPollsBeforeTheDeadline(double deadline)
    {
        var clock = new ObservationClock();
        var samples = 0;
        var manager = CreateManager(() =>
        {
            samples++;
            if (samples == 2) clock.AdvanceTo(90.75);
            return samples == 3 ? Previous : ApplicationState.Empty;
        }, clock);

        var wait = manager.WaitForApplicationLaunchAsync(Target, Interval, TimeSpan.FromMilliseconds(deadline));
        clock.AdvanceTo(50);
        clock.AdvanceTo(99.75);
        clock.AdvanceTo(100);

        Assert.AreEqual(First, await wait.WaitAsync(Budget));
        Assert.AreEqual(3, samples);
        Assert.IsTrue(clock.IsIdle, "The wait left a timer active.");
    }

    [TestMethod]
    [DataRow(true)]
    [DataRow(false)]
    public async Task CancellationOrTimeoutReleasesThePollAndDeadlineTimers(bool cancel)
    {
        var clock = new ObservationClock();
        using var stopped = new CancellationTokenSource();
        var samples = 0;
        var manager = CreateManager(() =>
        {
            samples++;
            return ApplicationState.Empty;
        }, clock);
        var wait = manager.WaitForApplicationLaunchAsync(Target, Interval, Interval / 2, stopped.Token);

        Assert.IsFalse(wait.IsCompleted, "The wait returned before the deadline.");
        if (cancel) stopped.Cancel();
        else clock.AdvanceTo(25);

        Assert.IsNull(await wait.WaitAsync(Budget));
        Assert.AreEqual(1, samples);
        Assert.IsTrue(clock.IsIdle, "The wait left a timer active.");
    }

    [TestMethod]
    [DataRow(false)]
    [DataRow(true)]
    public async Task CancellationDuringSamplingWinsOverThePollOutcome(bool invalid)
    {
        using var stopped = new CancellationTokenSource(Budget);
        var samples = 0;
        var manager = CreateManager(() =>
        {
            if (samples++ == 0) return ApplicationState.Empty;
            stopped.Cancel();
            return invalid ? new([First with { Identity = new(0, 100) }], null) : Previous;
        });
        Assert.IsNull(await manager.WaitForApplicationLaunchAsync(Target, Interval, TimeSpan.MaxValue, stopped.Token));
        Assert.AreEqual(2, samples);
    }

    private static WindowsApplicationManager Manager(params ApplicationState[] states)
    {
        var index = 0;
        return CreateManager(() => states[Math.Min(index++, states.Length - 1)]);
    }

    [TestMethod]
    public async Task EnumeratorsReleaseIndependentObservationOwners()
    {
        var clock = new ObservationClock();
        var owners = new List<FixtureObservation>();
        var manager = new WindowsApplicationManager(selection =>
        {
            var owner = new FixtureObservation(() => Previous, selection);
            owners.Add(owner);
            return owner;
        }, clock);
        using var firstCancellation = new CancellationTokenSource();
        using var secondCancellation = new CancellationTokenSource();
        await using var first = manager.ObserveAsync(Interval).GetAsyncEnumerator(firstCancellation.Token);
        await using var second = manager.ObserveAsync(Interval).GetAsyncEnumerator(secondCancellation.Token);
        var firstPoll = first.MoveNextAsync().AsTask();
        var secondPoll = second.MoveNextAsync().AsTask();
        Assert.HasCount(2, owners);

        firstCancellation.Cancel();
        await Assert.ThrowsAsync<OperationCanceledException>(async () => await firstPoll);
        Assert.IsTrue(owners[0].IsDisposed);
        Assert.IsFalse(owners[1].IsDisposed);

        secondCancellation.Cancel();
        await Assert.ThrowsAsync<OperationCanceledException>(async () => await secondPoll);
        Assert.IsTrue(owners[1].IsDisposed);
        Assert.IsTrue(clock.IsIdle);
    }

    private static WindowsApplicationManager CreateManager(Func<ApplicationState> sample, TimeProvider? clock = null) =>
        new(selection => new FixtureObservation(sample, selection), clock);

    private sealed class FixtureObservation(Func<ApplicationState> sample, EventSelection? selection) : IApplicationObservation
    {
        private ApplicationState baseline = sample();
        internal bool IsDisposed { get; private set; }

        public IReadOnlyList<ApplicationEvent> Poll()
        {
            Assert.IsFalse(IsDisposed);
            var reconciled = baseline.Reconcile(sample(), selection);
            baseline = reconciled.State;
            return reconciled.Events;
        }

        public void Dispose() => IsDisposed = true;
    }
}
