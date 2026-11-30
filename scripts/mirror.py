"""Publish checksum-verified Rust release assets without repackaging them."""
import argparse
import concurrent.futures
import hashlib
import json
from pathlib import Path
import re
import subprocess
import shutil
import tempfile
import tomllib
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
ORIGIN = "https://static.rust-lang.org"
KEY = ROOT / "keys/rust-release.gpg"
REPO = "setup-rust/builds"
HOSTS = json.loads((ROOT / "scripts/bootstrap.json").read_text())
PACKAGES = ("rustc", "cargo", "rust-std", "rustfmt-preview", "clippy-preview")
VERSION = re.compile(r"1\.\d+\.\d+")


def gh(*args):
    return subprocess.check_output(["gh", *args, "--repo", REPO], text=True)


def download(url, dest):
    if not url.startswith(ORIGIN + "/"):
        raise ValueError("Unexpected distribution URL " + url)
    subprocess.run(["curl", "--proto", "=https", "--proto-redir", "=https",
                    "--fail", "--silent", "--show-error", "--location", "--retry", "3",
                    "--max-time", "240", "--output", str(dest), url], check=True)


def checksum(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def manifest(channel, directory):
    name = f"channel-rust-{channel}.toml"
    path = directory / name
    for suffix in ("", ".asc"):
        download(f"{ORIGIN}/dist/{name}{suffix}", directory / (name + suffix))
    subprocess.run(["gpgv", "--keyring", str(KEY), str(path) + ".asc", str(path)], check=True)
    return tomllib.loads(path.read_text())


def publish(directory, tag, assets, latest):
    view = subprocess.run(["gh", "release", "view", tag, "--repo", REPO,
                           "--json", "isDraft,assets"], capture_output=True, text=True)
    if view.returncode and "release not found" not in view.stderr.lower():
        raise RuntimeError(view.stderr.strip())
    if view.returncode:
        gh("release", "create", tag, "--draft", "--title", tag,
           "--notes", "Original files from the Rust project. See the repository README for verification.")
        existing = {}
    else:
        release = json.loads(view.stdout)
        if not release["isDraft"]:
            if latest:
                gh("release", "edit", tag, "--latest")
            print(tag, "already published", flush=True)
            return
        existing = {a["name"]: a.get("digest") for a in release["assets"]}

    def upload(item):
        name, (url, expected) = item
        path = directory / name
        if existing.get(name) == "sha256:" + expected:
            return
        if url:
            download(url, path)
        if checksum(path) != expected:
            raise ValueError("SHA-256 mismatch for " + name)
        gh("release", "upload", tag, str(path), "--clobber")
        path.unlink()
        print(name, flush=True)

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(upload, assets.items()))
    uploaded = json.loads(gh("release", "view", tag, "--json", "assets"))["assets"]
    seen = {a["name"]: a["digest"] for a in uploaded}
    if seen != {name: "sha256:" + data[1] for name, data in assets.items()}:
        raise ValueError("Uploaded release differs from the verified asset list")
    gh("release", "edit", tag, "--draft=false", "--latest=" + str(latest).lower())


def rust(channel, directory):
    if channel != "stable" and not VERSION.fullmatch(channel):
        raise ValueError("Select stable or an exact stable version")
    doc = manifest(channel, directory)
    version = doc["pkg"]["rustc"]["version"].split()[0]
    if not VERSION.fullmatch(version) or channel not in ("stable", version):
        raise ValueError("Unexpected compiler version " + version)
    exact = manifest(version, directory) if channel == "stable" else doc
    if exact != doc:
        raise ValueError("Stable and pinned manifests describe different releases")
    if channel != "stable":
        for suffix in (".toml", ".toml.asc"):
            shutil.copyfile(directory / f"channel-rust-{version}{suffix}",
                            directory / f"channel-rust-stable{suffix}")
    assets = {p.name: (None, checksum(p)) for p in directory.iterdir()}
    for package in PACKAGES:
        for host in HOSTS:
            target = doc["pkg"].get(package, {}).get("target", {}).get(host, {})
            if target.get("available"):
                url, digest = ((target["xz_url"], target["xz_hash"]) if target.get("xz_url")
                               else (target["url"], target["hash"]))
                assets[Path(urlsplit(url).path).name] = (url, digest)
    publish(directory, "rust-" + version, assets, channel == "stable")


def rustup(directory):
    versions = {v["path"].split("/")[3] for v in HOSTS.values()}
    if len(versions) != 1:
        raise ValueError("Inconsistent rustup versions")
    assets = {host + "-" + Path(item["path"]).name: (ORIGIN + item["path"], item["sha256"])
              for host, item in HOSTS.items()}
    publish(directory, "rustup-" + versions.pop(), assets, False)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("release")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as temp:
        directory = Path(temp)
        if args.release == "rustup":
            rustup(directory)
        else:
            rust(args.release, directory)
