use crate::{MAX_REQUEST_BYTES, ResourceIdentifier};
use desktop_applications::{ApplicationTarget, IdentifierKind, ProcessIdentity, ValidationError};

#[repr(C)]
#[derive(Clone, Copy)]
pub enum ValidationStatus {
    Success = 0,
    InvalidInput = 1,
    InvalidIdentifier = 2,
    InvalidProcessId = 3,
    IdentityUnavailable = 4,
    TargetChanged = 5,
    IdentifierUnavailable = 6,
    IdentifierMismatch = 7,
    Terminated = 8,
    DuplicateProcess = 9,
}

impl From<ValidationError> for ValidationStatus {
    fn from(error: ValidationError) -> Self {
        match error {
            ValidationError::InvalidIdentifier => Self::InvalidIdentifier,
            ValidationError::InvalidProcessId => Self::InvalidProcessId,
            ValidationError::IdentityUnavailable => Self::IdentityUnavailable,
            ValidationError::TargetChanged => Self::TargetChanged,
            ValidationError::IdentifierUnavailable => Self::IdentifierUnavailable,
            ValidationError::IdentifierMismatch => Self::IdentifierMismatch,
            ValidationError::Terminated => Self::Terminated,
            ValidationError::DuplicateProcess => Self::DuplicateProcess,
        }
    }
}

#[repr(C)]
pub struct IdentifierRange {
    pub status: ValidationStatus,
    /// Byte offset and count in the original UTF-8. Both are zero on failure.
    pub offset: usize,
    pub length: usize,
}

/// Validates the identifier and locates its normalized spelling in the input.
/// The result owns no memory and retains no pointers.
///
/// # Safety
/// The identifier's nonempty UTF-8 bytes must be readable until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_normalize_identifier(
    identifier: ResourceIdentifier,
) -> IdentifierRange {
    let normalize = || {
        if identifier.value.length > MAX_REQUEST_BYTES {
            return Err(ValidationStatus::InvalidInput);
        }
        let (kind, value) =
            unsafe { identifier.parts() }.map_err(|_| ValidationStatus::InvalidInput)?;
        let normalized = kind
            .normalized_value(value)
            .map_err(ValidationStatus::from)?;
        Ok(IdentifierRange {
            status: ValidationStatus::Success,
            offset: normalized.as_ptr().addr() - value.as_ptr().addr(),
            length: normalized.len(),
        })
    };
    normalize().unwrap_or_else(|status| IdentifierRange {
        status,
        offset: 0,
        length: 0,
    })
}

#[repr(C)]
pub struct TargetView {
    pub process_id: u32,
    pub start_time: u64,
    /// 0 for live, 1 for terminated.
    pub terminated: u8,
    /// Null means the identifier is unavailable.
    pub identifier: *const ResourceIdentifier,
}

impl TargetView {
    /// # Safety
    /// A nonnull identifier must be readable while borrowed.
    pub(super) unsafe fn identifier(
        &self,
    ) -> Result<Option<&ResourceIdentifier>, ValidationStatus> {
        if !self.identifier.is_aligned() {
            return Err(ValidationStatus::InvalidInput);
        }
        Ok(unsafe { self.identifier.as_ref() })
    }

    pub(super) fn target<'a>(
        &self,
        identifier: Option<(IdentifierKind, &'a str)>,
    ) -> ApplicationTarget<'a> {
        ApplicationTarget {
            identity: ProcessIdentity {
                process_id: self.process_id,
                start_time: self.start_time,
            },
            identifier,
            terminated: self.terminated == 1,
        }
    }
}

/// Compares the recorded target and fresh native metadata without retaining or
/// copying the identifier bytes. It does not look up an application or request
/// an OS effect.
///
/// # Safety
/// Each nonnull identifier and its nonempty UTF-8 bytes must remain readable
/// until return. The two identifiers allow up to 8 MiB of UTF-8 in total.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_applications_validate_target(
    expected: TargetView,
    actual: TargetView,
) -> ValidationStatus {
    let validate = || {
        let (expected_id, actual_id) = unsafe { (expected.identifier()?, actual.identifier()?) };
        let length = expected_id
            .map_or(0, |id| id.value.length)
            .saturating_add(actual_id.map_or(0, |id| id.value.length));
        if expected.terminated > 1 || actual.terminated > 1 || length > MAX_REQUEST_BYTES {
            return Err(ValidationStatus::InvalidInput);
        }
        let expected_id = expected_id
            .map(|id| unsafe { id.parts() })
            .transpose()
            .map_err(|_| ValidationStatus::InvalidInput)?;
        let actual_id = actual_id
            .map(|id| unsafe { id.parts() })
            .transpose()
            .map_err(|_| ValidationStatus::InvalidInput)?;
        expected
            .target(expected_id)
            .validate_against(actual.target(actual_id))
            .map_err(ValidationStatus::from)
    };
    validate().map_or_else(|error| error, |()| ValidationStatus::Success)
}
