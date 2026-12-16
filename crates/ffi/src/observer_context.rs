use std::ffi::c_void;

pub type MacosObserverContextDestructor = Option<extern "C" fn(context: *mut c_void)>;

pub(crate) struct MacosObserverContext {
    context: *mut c_void,
    destroy: MacosObserverContextDestructor,
}

// SAFETY: The FFI caller guarantees the context and destructor can be retained,
// used, and released according to the observer's delivery and cancellation rules.
unsafe impl Send for MacosObserverContext {}
unsafe impl Sync for MacosObserverContext {}

impl MacosObserverContext {
    pub(crate) fn new(context: *mut c_void, destroy: MacosObserverContextDestructor) -> Self {
        Self { context, destroy }
    }

    pub(crate) fn as_ptr(&self) -> *mut c_void {
        self.context
    }
}

impl Drop for MacosObserverContext {
    fn drop(&mut self) {
        if let Some(destroy) = self.destroy {
            destroy(self.context);
        }
    }
}
