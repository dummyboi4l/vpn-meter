fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        println!("cargo:rerun-if-changed=app.ico");
        let mut res = winresource::WindowsResource::new();
        res.set_icon("app.ico")
            .set("ProductName", "VPN Meter")
            .set("FileDescription", "VPN Meter");
        res.compile().expect("Windows resources");
    }
}
