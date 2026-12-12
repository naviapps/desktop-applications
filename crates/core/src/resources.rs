//! Owned bounded resource metadata and load admission; native values stay in adapters.
use crate::{ApplicationIdentifier, IdentifierKind};

pub const RESOURCE_CACHE_CAPACITY: usize = 128;

/// Borrowed installation/revision/variant tokens from the source platform.
#[derive(Debug, Clone, Copy)]
pub struct ApplicationResourceIdentity<'a> {
    pub identifier: (IdentifierKind, &'a str),
    pub location: &'a str,
    pub revision: &'a str,
    pub variant: &'a str,
}

struct Entry {
    identifier: ApplicationIdentifier,
    location: String,
    revision: String,
    variant: String,
    generation: u64,
    loaded: bool,
}

/// One independently owned metadata cache. No caller can replace its internal state.
#[derive(Default)]
pub struct ApplicationResourceCache {
    generation: u64,
    entries: Vec<Entry>,
}

/// Resolving a resource can retire at most one generation.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ApplicationResourceResolution {
    pub generation: u64,
    pub evicted_generation: Option<u64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ResourceCacheError {
    InvalidIdentifier,
    InvalidResource,
    GenerationExhausted,
}

impl ApplicationResourceCache {
    /// Checks whether a generation still belongs to this cache. After loading a
    /// value, set `admit` to make that generation reusable by later resolutions.
    pub fn check_load(&mut self, generation: u64, admit: bool) -> bool {
        let Some(entry) = self
            .entries
            .iter_mut()
            .find(|entry| entry.generation == generation)
        else {
            return false;
        };
        entry.loaded |= admit;
        true
    }

    /// Pending replacements supersede prior loads. Ready hits keep their
    /// generation and borrow the supplied key without retaining a new copy.
    pub fn resolve(
        &mut self,
        resource: ApplicationResourceIdentity<'_>,
    ) -> Result<ApplicationResourceResolution, ResourceCacheError> {
        let (kind, value) = resource.identifier;
        if resource.location.is_empty()
            || resource.revision.is_empty()
            || resource.variant.is_empty()
        {
            return Err(ResourceCacheError::InvalidResource);
        }
        let value = kind
            .normalized_value(value)
            .map_err(|_| ResourceCacheError::InvalidIdentifier)?;
        let index = self.entries.iter().position(|entry| {
            entry.identifier.kind == kind
                && entry.identifier.value == value
                && entry.location == resource.location
                && entry.variant == resource.variant
        });
        if let Some(index) = index
            && self.entries[index].loaded
            && self.entries[index].revision == resource.revision
        {
            let entry = self.entries.remove(index);
            let generation = entry.generation;
            self.entries.push(entry);
            return Ok(ApplicationResourceResolution {
                generation,
                evicted_generation: None,
            });
        }
        let generation = self
            .generation
            .checked_add(1)
            .ok_or(ResourceCacheError::GenerationExhausted)?;
        let evicted_generation = index
            .or_else(|| (self.entries.len() == RESOURCE_CACHE_CAPACITY).then_some(0))
            .map(|index| self.entries.remove(index).generation);
        self.generation = generation;
        self.entries.push(Entry {
            identifier: ApplicationIdentifier {
                kind,
                value: value.into(),
            },
            location: resource.location.into(),
            revision: resource.revision.into(),
            variant: resource.variant.into(),
            generation,
            loaded: false,
        });
        Ok(ApplicationResourceResolution {
            generation,
            evicted_generation,
        })
    }

    /// Removes matching resources in recency order, or all resources when the
    /// identifier is absent. Consume the retired generations before releasing
    /// their associated values.
    pub fn invalidate(
        &mut self,
        identifier: Option<(IdentifierKind, &str)>,
    ) -> Result<Vec<u64>, ResourceCacheError> {
        let identifier = identifier
            .map(|(kind, value)| kind.normalized_value(value).map(|value| (kind, value)))
            .transpose()
            .map_err(|_| ResourceCacheError::InvalidIdentifier)?;
        let mut evicted = Vec::new();
        self.entries.retain(|entry| {
            if identifier.is_some_and(|id| entry.identifier.parts() != id) {
                true
            } else {
                evicted.push(entry.generation);
                false
            }
        });
        Ok(evicted)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn resource<'a>(location: &'a str, revision: &'a str) -> ApplicationResourceIdentity<'a> {
        ApplicationResourceIdentity {
            identifier: (IdentifierKind::Bundle, "com.example.app"),
            location,
            revision,
            variant: "icon:en",
        }
    }

    #[test]
    fn copies_revisions_and_variants_have_separate_identity() {
        let mut cache = ApplicationResourceCache::default();
        let first = cache.resolve(resource("/first", "1")).unwrap().generation;
        assert!(cache.check_load(first, true));
        assert_eq!(
            cache.resolve(resource("/first", "1")).unwrap().generation,
            first
        );
        let second = cache.resolve(resource("/second", "1")).unwrap().generation;
        let revised = cache.resolve(resource("/first", "2")).unwrap();
        assert_eq!(revised.evicted_generation, Some(first));
        let localized = cache
            .resolve(ApplicationResourceIdentity {
                variant: "icon:ja",
                ..resource("/first", "2")
            })
            .unwrap()
            .generation;
        let other = cache
            .resolve(ApplicationResourceIdentity {
                identifier: (IdentifierKind::Bundle, "com.example.other"),
                ..resource("/other", "1")
            })
            .unwrap()
            .generation;
        assert_eq!(
            cache
                .invalidate(Some(resource("/first", "1").identifier))
                .unwrap(),
            [second, revised.generation, localized]
        );
        assert!(cache.check_load(other, false));
    }

    #[test]
    fn resolves_padded_identifiers_without_retaining_padding() {
        let mut cache = ApplicationResourceCache::default();
        let canonical = resource("/app", "1");
        let padding = " ".repeat(1024 * 1024);
        let padded = format!("{padding}{}{padding}", canonical.identifier.1);
        let generation = cache
            .resolve(ApplicationResourceIdentity {
                identifier: (canonical.identifier.0, &padded),
                ..canonical
            })
            .unwrap()
            .generation;
        assert_eq!(cache.entries[0].identifier.parts(), canonical.identifier);
        assert!(cache.entries[0].identifier.value.capacity() < 4096);
        assert!(cache.check_load(generation, true));
        assert_eq!(cache.resolve(canonical).unwrap().generation, generation);
    }

    #[test]
    fn capacity_evicts_least_recently_used_and_global_invalidation_clears() {
        let mut cache = ApplicationResourceCache::default();
        let generations: Vec<_> = (0..RESOURCE_CACHE_CAPACITY)
            .map(|index| {
                cache
                    .resolve(resource(&index.to_string(), "1"))
                    .unwrap()
                    .generation
            })
            .collect();
        assert!(cache.check_load(generations[0], true));
        cache.resolve(resource("0", "1")).unwrap();
        let newest = cache.resolve(resource("new", "1")).unwrap();
        assert_eq!(newest.evicted_generation, Some(generations[1]));
        assert!(cache.check_load(generations[0], false));
        assert!(!cache.check_load(generations[1], false));
        let clear = cache.invalidate(None).unwrap();
        assert_eq!(clear.len(), RESOURCE_CACHE_CAPACITY);
        for generation in clear {
            assert!(!cache.check_load(generation, false));
        }
    }

    #[test]
    fn pending_replacements_and_invalidation_reject_old_loads_without_aba() {
        let mut cache = ApplicationResourceCache::default();
        let first = cache.resolve(resource("/first", "1")).unwrap().generation;
        cache.resolve(resource("/other", "1")).unwrap();
        assert!(cache.check_load(first, false));
        let replacement = cache.resolve(resource("/first", "1")).unwrap().generation;
        assert!(!cache.check_load(first, true));
        assert!(cache.check_load(replacement, true));
        cache.invalidate(None).unwrap();
        cache.resolve(resource("/first", "1")).unwrap();
        assert!(!cache.check_load(first, false));
        assert!(!cache.check_load(replacement, false));
    }

    #[test]
    fn ready_hits_preserve_a_generation_for_concurrent_readers() {
        let mut cache = ApplicationResourceCache::default();
        let resource = resource("/first", "1");
        let first = cache.resolve(resource).unwrap().generation;
        assert!(cache.check_load(first, true));
        for _ in 0..64 {
            let hit = cache.resolve(resource).unwrap();
            assert_eq!(hit.generation, first);
            assert_eq!(hit.evicted_generation, None);
        }
        assert!(cache.check_load(first, false));
    }

    #[test]
    fn exhaustion_preserves_the_ready_generation() {
        let mut cache = ApplicationResourceCache::default();
        let initial = resource("/first", "1");
        let first = cache.resolve(initial).unwrap().generation;
        assert!(cache.check_load(first, true));
        cache.generation = u64::MAX;
        assert_eq!(
            cache.resolve(resource("/new", "1")),
            Err(ResourceCacheError::GenerationExhausted)
        );
        assert!(cache.check_load(first, false));
        assert_eq!(cache.resolve(initial).unwrap().generation, first);
        assert_eq!(cache.invalidate(None).unwrap(), [first]);
    }
}
