//! Application identity and deterministic lifecycle reconciliation.
//! OS handles, application selection policy and window control are adapter concerns.
mod resources;
pub use resources::*;

use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, btree_map::Entry};

/// Identifiers are opaque OS lookup keys, not portable cross-machine identities.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum IdentifierKind {
    Bundle,
    Executable,
    AppUserModel,
}

impl IdentifierKind {
    fn normalized_spelling(self, value: &str) -> &str {
        match self {
            Self::Bundle => value.trim(),
            _ => value,
        }
    }

    fn normalized_value(self, value: &str) -> Result<&str, ValidationError> {
        let value = self.normalized_spelling(value);
        if value.is_empty() || value.chars().any(char::is_control) {
            return Err(ValidationError::InvalidIdentifier);
        }
        Ok(value)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ApplicationIdentifier {
    pub kind: IdentifierKind,
    pub value: String,
}

impl ApplicationIdentifier {
    /// Bundle lookup accepts surrounding Unicode whitespace. Paths and Windows
    /// lookup keys retain their exact spelling. No identifier is case folded.
    pub fn normalized(&self) -> Result<Self, ValidationError> {
        Ok(Self {
            kind: self.kind,
            value: self.normalized_value()?.into(),
        })
    }

    /// Validate an owned identifier, reusing the string if its spelling is unchanged.
    pub fn into_normalized(mut self) -> Result<Self, ValidationError> {
        let length = self.normalized_value()?.len();
        self.trim_to_length(length);
        Ok(self)
    }

    fn normalized_value(&self) -> Result<&str, ValidationError> {
        self.kind.normalized_value(&self.value)
    }

    fn normalized_spelling(&self) -> &str {
        self.kind.normalized_spelling(&self.value)
    }

    fn normalize_spelling(&mut self) {
        self.trim_to_length(self.normalized_spelling().len());
    }

    fn trim_to_length(&mut self, length: usize) {
        if length != self.value.len() {
            let start = self.value.len() - self.value.trim_start().len();
            self.value = self.value[start..start + length].to_owned();
        }
    }

    fn parts(&self) -> (IdentifierKind, &str) {
        (self.kind, &self.value)
    }
}

/// Start time is an opaque, nonzero platform-native process creation token.
/// It is compared only on the same machine and platform, never across OSes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ProcessIdentity {
    pub process_id: u32,
    pub start_time: u64,
}

impl ProcessIdentity {
    pub fn validate(self) -> Result<Self, ValidationError> {
        if self.process_id == 0 {
            Err(ValidationError::InvalidProcessId)
        } else if self.start_time == 0 {
            Err(ValidationError::IdentityUnavailable)
        } else {
            Ok(self)
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ApplicationSnapshot {
    pub identity: ProcessIdentity,
    pub identifier: Option<ApplicationIdentifier>,
    pub display_name: Option<String>,
    pub terminated: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum ValidationError {
    InvalidIdentifier,
    InvalidProcessId,
    IdentityUnavailable,
    TargetChanged,
    IdentifierUnavailable,
    IdentifierMismatch,
    Terminated,
    DuplicateProcess,
}

/// Rechecks recorded identity before an OS adapter requests an effect. Adapters
/// must also retain/revalidate their native resource; this check is not atomic
/// with an OS operation and does not turn a PID into a durable process handle.
pub fn validate_target(
    expected: &ApplicationSnapshot,
    actual: &ApplicationSnapshot,
) -> Result<(), ValidationError> {
    if expected.identity.process_id == 0 || actual.identity.process_id == 0 {
        return Err(ValidationError::InvalidProcessId);
    }
    if expected.terminated || actual.terminated {
        return Err(ValidationError::Terminated);
    }
    expected.identity.validate()?;
    actual.identity.validate()?;
    if expected.identity != actual.identity {
        return Err(ValidationError::TargetChanged);
    }
    if let Some(expected_identifier) = &expected.identifier {
        let expected_value = expected_identifier.normalized_value()?;
        let actual_identifier = actual
            .identifier
            .as_ref()
            .ok_or(ValidationError::IdentifierUnavailable)?;
        let actual_value = actual_identifier.normalized_value()?;
        if expected_identifier.kind != actual_identifier.kind || expected_value != actual_value {
            return Err(ValidationError::IdentifierMismatch);
        }
    }
    Ok(())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Lifecycle {
    Launched,
    Terminated,
    Activated,
    Deactivated,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ApplicationEvent {
    pub lifecycle: Lifecycle,
    pub application: ApplicationSnapshot,
}

/// Selects lifecycle events using an optional identifier in its OS namespace.
/// This also matches termination events, whose process may already be gone.
pub struct ApplicationEventSelector {
    lifecycles: u8,
    identifier: Option<ApplicationIdentifier>,
}

impl ApplicationEventSelector {
    pub fn new(
        lifecycles: &[Lifecycle],
        identifier: Option<&ApplicationIdentifier>,
    ) -> Result<Self, ValidationError> {
        Ok(Self {
            lifecycles: lifecycles
                .iter()
                .fold(0, |mask, &lifecycle| mask | (1 << lifecycle as u8)),
            identifier: identifier
                .map(ApplicationIdentifier::normalized)
                .transpose()?,
        })
    }

    pub fn matches(
        &self,
        lifecycle: Lifecycle,
        identifier: Option<&ApplicationIdentifier>,
    ) -> bool {
        self.matches_parts(lifecycle, identifier.map(ApplicationIdentifier::parts))
    }

    fn matches_parts(
        &self,
        lifecycle: Lifecycle,
        identifier: Option<(IdentifierKind, &str)>,
    ) -> bool {
        self.lifecycles & (1 << lifecycle as u8) != 0
            && self
                .identifier
                .as_ref()
                .is_none_or(|expected| Some(expected.parts()) == identifier)
    }
}

/// A polling adapter supplies complete snapshots; the core derives transitions.
/// This deliberately contains no regular-app, exclusion or product profile policy.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ApplicationState {
    pub applications: Vec<ApplicationSnapshot>,
    pub frontmost: Option<ProcessIdentity>,
}

struct IndexedApplication<'a> {
    application: &'a ApplicationSnapshot,
    normalized_identifier: Option<(IdentifierKind, &'a str)>,
}

impl IndexedApplication<'_> {
    fn snapshot(&self, terminated: bool) -> ApplicationSnapshot {
        ApplicationSnapshot {
            identity: self.application.identity,
            identifier: self
                .normalized_identifier
                .map(|(kind, value)| ApplicationIdentifier {
                    kind,
                    value: value.into(),
                }),
            display_name: self.application.display_name.clone(),
            terminated,
        }
    }
}

type IndexedApplications<'a> = BTreeMap<u32, IndexedApplication<'a>>;

fn contains_process(applications: &IndexedApplications<'_>, identity: ProcessIdentity) -> bool {
    applications
        .get(&identity.process_id)
        .is_some_and(|app| app.application.identity == identity)
}

impl ApplicationState {
    fn indexed(&self) -> Result<IndexedApplications<'_>, ValidationError> {
        let mut applications = BTreeMap::new();
        for application in &self.applications {
            application.identity.validate()?;
            if application.terminated {
                return Err(ValidationError::Terminated);
            }
            let Entry::Vacant(entry) = applications.entry(application.identity.process_id) else {
                return Err(ValidationError::DuplicateProcess);
            };
            let normalized_identifier = application
                .identifier
                .as_ref()
                .map(|identifier| {
                    identifier
                        .normalized_value()
                        .map(|value| (identifier.kind, value))
                })
                .transpose()?;
            entry.insert(IndexedApplication {
                application,
                normalized_identifier,
            });
        }
        if let Some(identity) = self.frontmost {
            identity.validate()?;
            if !contains_process(&applications, identity) {
                return Err(ValidationError::TargetChanged);
            }
        }
        Ok(applications)
    }

    /// Events use process identity rather than PID, so a PID reused between
    /// samples produces termination and launch rather than a silent replacement.
    pub fn reconcile(&self, next: &Self) -> Result<(Self, Vec<ApplicationEvent>), ValidationError> {
        self.reconcile_selected(next, None)
    }

    /// Reconcile both complete samples and return only the selected events.
    /// Sample validation precedes validation of the optional event selection.
    pub fn reconcile_selected(
        &self,
        next: &Self,
        selection: Option<(&[Lifecycle], Option<&ApplicationIdentifier>)>,
    ) -> Result<(Self, Vec<ApplicationEvent>), ValidationError> {
        let (current, events) = self.reconcile_events(next, selection)?;
        Ok((
            Self {
                applications: current
                    .into_values()
                    .map(|app| app.snapshot(false))
                    .collect(),
                frontmost: next.frontmost,
            },
            events,
        ))
    }

    /// Reconcile a new owned sample, retaining its allocations in the normalized state.
    pub fn reconcile_selected_owned(
        &self,
        mut next: Self,
        selection: Option<(&[Lifecycle], Option<&ApplicationIdentifier>)>,
    ) -> Result<(Self, Vec<ApplicationEvent>), ValidationError> {
        let (_, events) = self.reconcile_events(&next, selection)?;
        next.applications
            .sort_unstable_by_key(|app| app.identity.process_id);
        for identifier in next
            .applications
            .iter_mut()
            .filter_map(|app| app.identifier.as_mut())
        {
            identifier.normalize_spelling();
        }
        Ok((next, events))
    }

    fn reconcile_events<'a>(
        &self,
        next: &'a Self,
        selection: Option<(&[Lifecycle], Option<&ApplicationIdentifier>)>,
    ) -> Result<(IndexedApplications<'a>, Vec<ApplicationEvent>), ValidationError> {
        let previous = self.indexed()?;
        let current = next.indexed()?;
        let selector = selection
            .map(|(lifecycles, identifier)| ApplicationEventSelector::new(lifecycles, identifier))
            .transpose()?;
        let events = lifecycle_events(
            &previous,
            &current,
            self.frontmost,
            next.frontmost,
            selector.as_ref(),
        );
        Ok((current, events))
    }
}

/// Retains one baseline and selector for a polling observer. Constructing an
/// observation emits no events, and a rejected sample leaves its baseline intact.
pub struct ApplicationObservation {
    baseline: ApplicationState,
    selector: Option<ApplicationEventSelector>,
}

impl ApplicationObservation {
    pub fn new(baseline: ApplicationState, selector: Option<ApplicationEventSelector>) -> Self {
        Self { baseline, selector }
    }

    pub fn advance(
        &mut self,
        current: ApplicationState,
    ) -> Result<Vec<ApplicationEvent>, ValidationError> {
        let events = lifecycle_events(
            &self.baseline.indexed()?,
            &current.indexed()?,
            self.baseline.frontmost,
            current.frontmost,
            self.selector.as_ref(),
        );
        self.baseline = current;
        Ok(events)
    }
}

fn lifecycle_events(
    previous: &IndexedApplications<'_>,
    current: &IndexedApplications<'_>,
    previous_focus: Option<ProcessIdentity>,
    current_focus: Option<ProcessIdentity>,
    selector: Option<&ApplicationEventSelector>,
) -> Vec<ApplicationEvent> {
    let mut events = Vec::new();
    let mut record = |app: &IndexedApplication<'_>, lifecycle| {
        if selector.is_none_or(|filter| filter.matches_parts(lifecycle, app.normalized_identifier))
        {
            events.push(ApplicationEvent {
                lifecycle,
                application: app.snapshot(lifecycle == Lifecycle::Terminated),
            });
        }
    };
    let focus_changed = previous_focus != current_focus;
    if focus_changed && let Some(identity) = previous_focus {
        record(&previous[&identity.process_id], Lifecycle::Deactivated);
    }
    for (sample, other, lifecycle) in [
        (previous, current, Lifecycle::Terminated),
        (current, previous, Lifecycle::Launched),
    ] {
        for app in sample.values() {
            if !contains_process(other, app.application.identity) {
                record(app, lifecycle);
            }
        }
    }
    if focus_changed && let Some(identity) = current_focus {
        record(&current[&identity.process_id], Lifecycle::Activated);
    }
    events
}
