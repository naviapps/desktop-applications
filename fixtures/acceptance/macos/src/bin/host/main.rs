#[cfg(target_os = "macos")]
mod macos;

#[cfg(target_os = "macos")]
fn main() -> macos::AcceptanceResult {
    objc2::rc::autoreleasepool(|_| macos::run())
}

#[cfg(not(target_os = "macos"))]
fn main() {
    eprintln!("The owned acceptance fixture requires macOS");
    std::process::exit(1);
}
