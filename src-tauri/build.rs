use std::env;
use std::path::Path;

fn main() {
    let mut windows = tauri_build::WindowsAttributes::new();

    // Tests that start a mock Tauri app crash on Windows (STATUS_ENTRYPOINT_NOT_FOUND)
    // without this manifest, and Tauri only adds it to the app itself. Have the linker
    // add it to everything instead, as Tauri does for its own tests:
    // https://github.com/tauri-apps/tauri/pull/4383#issuecomment-1212221864
    if env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("msvc") {
        windows = tauri_build::WindowsAttributes::new_without_app_manifest();
        let root = env::var("CARGO_MANIFEST_DIR").unwrap();
        let manifest = Path::new(&root).join("windows-app-manifest.xml");
        println!("cargo:rerun-if-changed={}", manifest.display());
        println!("cargo:rustc-link-arg=/MANIFEST:EMBED");
        println!("cargo:rustc-link-arg=/MANIFESTINPUT:{}", manifest.display());
    }

    let attributes = tauri_build::Attributes::new().windows_attributes(windows);
    tauri_build::try_build(attributes).expect("failed to run tauri-build");
}
