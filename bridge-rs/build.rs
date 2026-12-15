// Embeds the Bun runtime (the official release zip for the target) so a release binary needs no JavaScript runtime
// installed: src/runtime.rs unpacks it on first use. The zip is $LEASH_BUN_ZIP, or runtime/bun-<target>.zip as
// tools/fetch-bun.sh leaves it. Without either the build still works and the bridge uses bun on PATH (development).
use std::path::PathBuf;

fn main() {
    println!("cargo:rerun-if-env-changed=LEASH_BUN_ZIP");
    println!("cargo:rerun-if-env-changed=LEASH_BUN_VERSION");
    let manifest = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").unwrap());
    let target = std::env::var("TARGET").unwrap();
    let local = manifest.join("runtime").join(format!("bun-{}.zip", target));
    println!("cargo:rerun-if-changed={}", local.display());
    let zip = std::env::var("LEASH_BUN_ZIP").ok().filter(|s| !s.is_empty()).map(PathBuf::from).or_else(|| local.exists().then_some(local));
    let version = std::env::var("LEASH_BUN_VERSION").ok().filter(|s| !s.is_empty())
        .or_else(|| std::fs::read_to_string(manifest.join("runtime").join("BUN_VERSION")).ok().map(|s| s.trim().to_string()))
        .unwrap_or_default();
    let out = PathBuf::from(std::env::var("OUT_DIR").unwrap()).join("bun_embed.rs");
    let code = match zip {
        Some(z) => {
            let z = z.canonicalize().unwrap_or_else(|e| panic!("LEASH_BUN_ZIP {}: {}", z.display(), e));
            println!("cargo:rerun-if-changed={}", z.display());
            format!("pub const BUN_ZIP: Option<&[u8]> = Some(include_bytes!({:?}));\npub const BUN_VERSION: &str = {:?};\n", z.to_string_lossy(), version)
        }
        None => {
            println!("cargo:warning=no Bun runtime embedded (run tools/fetch-bun.sh {} or set LEASH_BUN_ZIP): this build needs bun on PATH", target);
            "pub const BUN_ZIP: Option<&[u8]> = None;\npub const BUN_VERSION: &str = \"\";\n".to_string()
        }
    };
    std::fs::write(out, code).unwrap();
}
