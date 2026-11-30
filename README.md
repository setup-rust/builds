# Rust builds

Download original Rust project binaries from [GitHub Releases](https://github.com/setup-rust/builds/releases). The mirror carries stable Rust for Linux, macOS and Windows on x86-64 and Arm64 when upstream publishes those hosts. Each Rust release contains rustc, Cargo, the native standard library, rustfmt and Clippy where available. Rustup bootstraps have separate releases.

[setup-rust](https://github.com/setup-rust/setup-rust) can use these files automatically during a Rust distribution outage. The mirror checks for new stable releases every six hours. Use an exact tag such as `rust-1.85.1` to select a historical release. The mirror accepts stable releases with signed component manifests. Additional cross-target standard libraries, nightly toolchains and older versions may be available only from the [Rust distribution server](https://static.rust-lang.org/).

## Verify a download

Download the matching `channel-rust-<version>.toml` and `.toml.asc` alongside the archive. Verify the manifest with the Rust project's release key, then compare the archive's SHA-256 digest to the selected package and host’s `xz_hash` for an xz archive or `hash` for a gzip archive.

```sh
gpg --verify channel-rust-1.85.1.toml.asc channel-rust-1.85.1.toml
sha256sum rustc-1.85.1-x86_64-unknown-linux-gnu.tar.xz
```

The Rust release key fingerprint is `108F 6620 5EAE B0AA A8DD 5E1C 85AB 96E6 FA1B E5FE`. Obtain the key from the [Rust installation guide](https://forge.rust-lang.org/infra/other-installation-methods.html).

## License

The mirror scripts use the [MIT license](LICENSE). Each mirrored distribution retains its upstream notices and licenses.
