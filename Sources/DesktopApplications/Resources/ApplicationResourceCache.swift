import CDesktopApplications

/// An adapter-provided native installation, revision and resource variant.
/// Values are meaningful only on the originating platform and machine.
public struct ApplicationResourceIdentity: Sendable, Hashable, Codable {
  public let identifier: ApplicationIdentifier
  public let location: String
  public let revision: String
  public let variant: String

  public init(
    identifier: ApplicationIdentifier, location: String, revision: String, variant: String
  ) {
    self.identifier = identifier
    self.location = location
    self.revision = revision
    self.variant = variant
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.identifier == rhs.identifier
      && lhs.location.utf8.elementsEqual(rhs.location.utf8)
      && lhs.revision.utf8.elementsEqual(rhs.revision.utf8)
      && lhs.variant.utf8.elementsEqual(rhs.variant.utf8)
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(identifier)
    hasher.combineUTF8(location)
    hasher.combineUTF8(revision)
    hasher.combineUTF8(variant)
  }
}

/// Retains native values under Rust's bounded identities, generations and eviction
/// decisions. Confine each instance to its adapter's executor. Missing values are
/// retried; invalidation or replacement during a load discards its stale result.
public final class ApplicationResourceCache<Value> {
  private let owner: OpaquePointer
  private var values: [UInt64: Value] = [:]

  public init() {
    precondition(
      desktop_applications_abi_version() == DESKTOP_APPLICATIONS_ABI_VERSION,
      "Unsupported native DesktopApplications ABI")
    owner = desktop_applications_resource_cache_create()!
  }

  deinit { desktop_applications_resource_cache_destroy(owner) }

  public func value(for identity: ApplicationResourceIdentity, load: () -> Value?) throws -> Value?
  {
    let resolution = resolve(identity)
    try Self.checkStatus(resolution.status)
    let generation = resolution.generation
    if resolution.evicted_generation != 0 {
      // Releasing an evicted value can reenter the cache.
      retire(CollectionOfOne(resolution.evicted_generation))
      guard try checkLoad(generation, admit: false) else { return nil }
    }
    if let value = values[generation] { return value }
    guard let value = load() else { return nil }
    guard try checkLoad(generation, admit: true) else {
      return nil
    }
    values[generation] = value
    return value
  }

  /// Invalidates every installation/variant of an identifier, or all resources.
  public func invalidate(identifier: ApplicationIdentifier? = nil) throws {
    try withUnsafeTemporaryAllocation(
      of: UInt64.self, capacity: desktop_applications_resource_cache_capacity()
    ) { evicted in
      let count: Int32
      if let identifier {
        count = withResourceIdentifier(identifier) { identifier in
          var identifier = identifier
          return desktop_applications_resource_cache_invalidate(
            owner, &identifier, evicted.baseAddress, evicted.count)
        }
      } else {
        count = desktop_applications_resource_cache_invalidate(
          owner, nil, evicted.baseAddress, evicted.count)
      }
      try Self.checkStatus(min(0, count))
      retire(evicted.prefix(Int(count)))
    }
  }

  private func resolve(_ identity: ApplicationResourceIdentity)
    -> DesktopApplicationsResourceResolution
  {
    withResourceIdentifier(identity.identifier) { identifier in
      withResourceText(identity.location) { location in
        withResourceText(identity.revision) { revision in
          withResourceText(identity.variant) { variant in
            var resource = DesktopApplicationsResourceIdentity(
              identifier: identifier, location: location, revision: revision, variant: variant)
            return desktop_applications_resource_cache_resolve(owner, &resource)
          }
        }
      }
    }
  }

  private func retire(_ generations: some Collection<UInt64>) {
    guard !generations.isEmpty else { return }
    var retired: [Value] = []
    // Finish mutation before releasing objects whose deinitializers may reenter.
    for generation in generations {
      if let value = values.removeValue(forKey: generation) { retired.append(value) }
    }
    withExtendedLifetime(retired) {}
  }

  private static func checkStatus(_ status: Int32) throws {
    switch status {
    case 0: return
    case DESKTOP_APPLICATIONS_CACHE_INVALID_IDENTIFIER:
      throw DesktopApplicationsError.invalidInput("InvalidIdentifier")
    case DESKTOP_APPLICATIONS_CACHE_INVALID_RESOURCE:
      throw DesktopApplicationsError.invalidInput("InvalidResource")
    case DESKTOP_APPLICATIONS_CACHE_GENERATION_EXHAUSTED:
      throw DesktopApplicationsError.invalidInput("GenerationExhausted")
    default: throw DesktopApplicationsError.nativeFailure
    }
  }

  private func checkLoad(_ generation: UInt64, admit: Bool) throws -> Bool {
    switch desktop_applications_resource_cache_check_load(owner, generation, admit ? 1 : 0) {
    case 0: false
    case 1: true
    default: throw DesktopApplicationsError.nativeFailure
    }
  }
}

private func withResourceText<Result>(
  _ text: String, _ body: (DesktopApplicationsResourceText) -> Result
) -> Result {
  var text = text
  return text.withUTF8 {
    body(DesktopApplicationsResourceText(data: $0.baseAddress, length: $0.count))
  }
}

private func withResourceIdentifier<Result>(
  _ identifier: ApplicationIdentifier, _ body: (DesktopApplicationsResourceIdentifier) -> Result
) -> Result {
  let kind: UInt32 =
    switch identifier.kind {
    case .bundle: 0
    case .executable: 1
    case .appUserModel: 2
    }
  return withResourceText(identifier.value) {
    body(DesktopApplicationsResourceIdentifier(kind: kind, value: $0))
  }
}
