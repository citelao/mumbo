uniffi::setup_scaffolding!();

#[uniffi::export]
fn hello(name: String) -> String {
    format!("Hello, {name}, from Rust")
}