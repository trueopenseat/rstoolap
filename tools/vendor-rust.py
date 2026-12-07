#!/usr/bin/env python3
"""Prune the vendored Rust sources of rstoolap for a CRAN submission.

The tree under ``src/rust`` is a ``cargo vendor`` snapshot of everything the
Stoolap engine can pull in.  CRAN asks for a source tarball without hidden
files, without prebuilt objects, without over-long paths and as small as it
can reasonably be, so this script removes what the static library does not
need:

* crates that are only reachable through dev-dependencies or through targets
  that R is never built for (wasm, wasi, uefi, emscripten, haiku, android,
  ios and other exotic platforms);
* tests, benches, examples, fuzz targets, CI files, documentation, images and
  other files that the compiler never reads;
* the parts of ``windows-sys`` that no dependency asks for;
* every hidden file, including the per-crate ``.cargo-checksum.json`` and
  ``src/rust/.cargo/config.toml``.  ``configure`` recreates both when the
  package is installed, from ``Cargo.lock`` and ``vendor-checksums.txt``,
  which this script writes.

Run it on a scratch copy, build there, and only then copy the result into
``src/rust``::

    python3 tools/vendor-rust.py /path/to/scratch/rust --keep-hidden
    cargo build --release --offline --locked

``--keep-hidden`` leaves the checksum files in place so that the scratch
tree can be built directly; the copy that goes into the package must be made
without them.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

# Platform values that no R package is built for.  A target section is only
# dropped when every platform it mentions is in this set, so that expressions
# such as ``cfg(any(target_os = "android", target_os = "linux"))`` survive.
DROPPED_PLATFORMS = {
    "wasm", "wasm32", "wasm64", "wasi", "emscripten", "uefi", "haiku",
    "fuchsia", "redox", "espidf", "horizon", "hermit", "teeos", "vexos",
    "nto", "android", "ios", "tvos", "watchos", "psp", "3ds", "unknown",
    "xbox", "psx", "solid_asp3", "vita", "cygwin", "l4re", "hurd",
}

# Directories that never take part in a release build of a library.
DROP_DIRS = {
    "test", "tests", "bench", "benches", "benchmarks", "example", "examples",
    "fuzz", "fuzzing", "ci", "doc", "docs", "rustdoc", "testdata",
    "test-data", "test_data", "scripts", "tools", "misc", "npm",
    "node_modules", "website", "book", "media", "images", "img", "wit",
}

# File types that a compiler or a build script does not read.  Only applied
# outside ``src/``.
DROP_SUFFIXES = {
    ".md", ".markdown", ".rst", ".txt", ".cff", ".svg", ".png", ".jpg",
    ".jpeg", ".gif", ".ico", ".webp", ".yml", ".yaml", ".toml", ".sh",
    ".bat", ".ps1", ".cmd", ".a", ".o", ".so", ".dylib", ".dll", ".lib",
    ".rlib", ".exe", ".wasm", ".pdf", ".lock", ".orig", ".json", ".xml",
    ".cmake", ".patch", ".diff", ".c", ".h", ".hpp", ".cc", ".cpp",
    ".py", ".rb", ".pl", ".ipynb", ".csv", ".tsv", ".sql", ".bin",
    ".dat", ".cs", ".java", ".go", ".ftl", ".vm", ".properties",
    ".js", ".mjs", ".cjs", ".ts", ".map", ".html", ".css", ".wit", ".natvis",
}

KEEP_FILE_NAMES = {"Cargo.toml", "build.rs", "Makefile", "configure"}
# Root files that no rule above catches and that nothing reads.
DROP_FILE_NAMES = {"rust-version", "Cargo.toml.std", "Cargo.toml.orig"}
DEP_TABLE_NAMES = {"dependencies", "build-dependencies", "dev-dependencies"}
LICENCE_RE = re.compile(r"^(licen[cs]e|copying|notice|unlicense)", re.IGNORECASE)

HEADER_RE = re.compile(r"^\[\[?([^\]]*)\]\]?\s*$")
DEP_SECTION_RE = re.compile(
    r"(?:^|\.)(dev-dependencies|dependencies|build-dependencies)"
    r"\.([A-Za-z0-9_\-]+)$"
)
TARGET_KEY_RE = re.compile(
    r'^target\.(.+?)\.(?:dependencies|build-dependencies|dev-dependencies)(?:\.|$)'
)
CFG_VALUE_RE = re.compile(
    r'(target_os|target_arch|target_family|target_env|target_vendor|target_abi)'
    r'\s*=\s*"([^"]+)"'
)
DROPPED_TRIPLE_PARTS = DROPPED_PLATFORMS - {"unknown"}
INCLUDE_RE = re.compile(r'include(?:_str|_bytes)?!\s*\(\s*"([^"]+)"\s*\)')
FEATURE_RE = re.compile(r"^([A-Za-z0-9_.\-]+)\s*=\s*\[(.*?)\]", re.S | re.M)
PACKAGE_RE = re.compile(r'^\s*package\s*=\s*"([^"]+)"', re.M)


# --------------------------------------------------------------------------
# manifests


def parse_sections(text: str):
    """Split a manifest into (raw header line, header name, body lines)."""
    blocks = []
    current = [None, None, []]
    for line in text.split("\n"):
        match = HEADER_RE.match(line)
        if match:
            blocks.append(current)
            current = [line, match.group(1).strip(), []]
        else:
            current[2].append(line)
    blocks.append(current)
    return blocks


def render_sections(blocks) -> str:
    out = []
    for raw, _name, body in blocks:
        if raw is not None:
            out.append(raw)
        out.extend(body)
    return "\n".join(out)


def target_is_dropped(spec: str) -> bool:
    """True when a ``[target.<spec>]`` section can never apply to R.

    Only the operating system, the architecture and the family decide; a
    ``target_env`` such as ``p2`` never turns a dropped platform into a kept
    one.  A section that mentions any platform R is built for is kept, so
    ``cfg(any(target_os = "android", target_os = "linux"))`` survives.
    """
    spec = spec.strip().strip('"').strip("'")
    values = [
        value
        for key, value in CFG_VALUE_RE.findall(spec)
        if key in {"target_os", "target_arch", "target_family"}
    ]
    if values:
        return all(value in DROPPED_PLATFORMS for value in values)
    if "cfg(" in spec or "(" in spec:
        return False
    return any(part in DROPPED_TRIPLE_PARTS for part in spec.split("-"))


def split_header(name: str) -> list[str]:
    """Split a section header on dots that are not inside quotes."""
    parts = []
    current = []
    quote = None
    for character in name:
        if quote:
            if character == quote:
                quote = None
            else:
                current.append(character)
        elif character in "\"'":
            quote = character
        elif character == ".":
            parts.append("".join(current))
            current = []
        else:
            current.append(character)
    parts.append("".join(current))
    return parts


def table_for(data, name: str):
    node = data
    for part in split_header(name):
        if not isinstance(node, dict) or part not in node:
            return None
        node = node[part]
    return node


def declared_dependencies(data) -> set[str]:
    """Every dependency name a manifest mentions, keys and renames alike."""
    names = set()

    def walk(table):
        if not isinstance(table, dict):
            return
        for key, value in table.items():
            names.add(key)
            if isinstance(value, dict):
                package = value.get("package")
                if isinstance(package, str):
                    names.add(package)

    for key in ("dependencies", "build-dependencies", "dev-dependencies"):
        walk(data.get(key))
    for target in (data.get("target") or {}).values():
        for key in ("dependencies", "build-dependencies", "dev-dependencies"):
            walk(target.get(key))
    return names


def feature_element_base(element: str) -> str:
    base = element[4:] if element.startswith("dep:") else element.split("/")[0]
    return base.rstrip("?")


def filter_features(body_lines, drop_names, declared):
    text = "\n".join(body_lines)

    def replace(match):
        key, items = match.group(1), match.group(2)
        elements = re.findall(r'"([^"]*)"', items)
        kept = [
            element
            for element in elements
            if not (
                feature_element_base(element) in drop_names
                and feature_element_base(element) in declared
            )
        ]
        if len(kept) == len(elements):
            return match.group(0)
        if not kept:
            return f"{key} = []"
        inner = "".join(f'\n    "{element}",' for element in kept)
        return f"{key} = [{inner}\n]"

    return FEATURE_RE.sub(replace, text).split("\n")


def edit_manifest(manifest: Path, delete_names: set[str]) -> set[str]:
    """Drop unused sections from one manifest; return the names dropped."""
    with manifest.open("rb") as handle:
        data = tomllib.load(handle)
    declared = declared_dependencies(data)
    blocks = parse_sections(manifest.read_text(encoding="utf-8"))
    dropped: set[str] = set()
    kept_blocks = []

    for raw, name, body in blocks:
        if name is not None:
            body_text = "\n".join(body)
            reason = None
            if name in {"bin", "example", "test", "bench"}:
                reason = "target"
            elif name == "dev-dependencies" or name.startswith("dev-dependencies."):
                reason = "dev"
            elif name.startswith("target."):
                if "dev-dependencies" in name:
                    reason = "dev"
                else:
                    key_match = TARGET_KEY_RE.match(name)
                    if key_match and target_is_dropped(key_match.group(1)):
                        reason = "target"
            if reason is None:
                match = DEP_SECTION_RE.search(name)
                if match:
                    key = match.group(2)
                    package = PACKAGE_RE.search(body_text)
                    names = {key} | ({package.group(1)} if package else set())
                    if names & delete_names:
                        reason = "deleted"
            if reason is not None:
                match = DEP_SECTION_RE.search(name)
                if match:
                    dropped.add(match.group(2))
                    package = PACKAGE_RE.search(body_text)
                    if package:
                        dropped.add(package.group(1))
                else:
                    table = table_for(data, name)
                    if isinstance(table, dict):
                        for key, value in table.items():
                            dropped.add(key)
                            if isinstance(value, dict) and isinstance(
                                value.get("package"), str
                            ):
                                dropped.add(value["package"])
                continue
        kept_blocks.append([raw, name, body])

    # A name may be dropped as a dev-dependency and still be a real optional
    # dependency (serde is both in several crates), so only features that
    # point at a dependency which no kept section declares any more go.
    still_declared: set[str] = set()
    for raw, name, body in kept_blocks:
        if name is None:
            continue
        match = DEP_SECTION_RE.search(name)
        if match:
            still_declared.add(match.group(2))
            package = PACKAGE_RE.search("\n".join(body))
            if package:
                still_declared.add(package.group(1))
        elif split_header(name)[-1] in DEP_TABLE_NAMES:
            table = table_for(data, name)
            if isinstance(table, dict):
                for key, value in table.items():
                    still_declared.add(key)
                    if isinstance(value, dict) and isinstance(
                        value.get("package"), str
                    ):
                        still_declared.add(value["package"])

    candidates = dropped | (delete_names & declared)
    names_to_drop = {name for name in candidates if name not in still_declared}
    if names_to_drop:
        for block in kept_blocks:
            if block[1] == "features":
                block[2] = filter_features(block[2], names_to_drop, declared)

    text = render_sections(kept_blocks)
    manifest.write_text(text, encoding="utf-8")
    try:
        tomllib.loads(text)
    except tomllib.TOMLDecodeError as error:
        sys.exit(f"{manifest} is no longer valid TOML: {error}")
    return dropped


# --------------------------------------------------------------------------
# cargo


def cargo_metadata(root: Path, locked: bool = False) -> dict:
    env = dict(os.environ)
    env["CARGO_NET_OFFLINE"] = "true"
    command = ["cargo", "metadata", "--format-version", "1", "--offline"]
    if locked:
        command.append("--locked")
    proc = subprocess.run(
        command, cwd=root, capture_output=True, text=True, env=env
    )
    if proc.returncode != 0:
        sys.exit("cargo metadata failed:\n" + proc.stderr)
    return json.loads(proc.stdout)


def package_identity(manifest: Path):
    with manifest.open("rb") as handle:
        data = tomllib.load(handle)
    package = data["package"]
    return package["name"], package["version"]


def vendor_crates(root: Path) -> dict[str, tuple[str, str]]:
    crates = {}
    vendor = root / "vendor"
    for entry in sorted(vendor.iterdir()):
        manifest = entry / "Cargo.toml"
        if entry.is_dir() and manifest.exists():
            crates[entry.name] = package_identity(manifest)
    return crates


def resolved_packages(root: Path, locked: bool = False) -> set[tuple[str, str]]:
    data = cargo_metadata(root, locked)
    return {(p["name"], p["version"]) for p in data["packages"]}


def all_manifests(root: Path):
    manifests = [root / "Cargo.toml"]
    for entry in sorted((root / "vendor").iterdir()):
        manifest = entry / "Cargo.toml"
        if entry.is_dir() and manifest.exists():
            manifests.append(manifest)
    stoolap = root / "stoolap" / "Cargo.toml"
    if stoolap.exists():
        manifests.append(stoolap)
    return manifests


# --------------------------------------------------------------------------
# file trimming


def droppable_file(name: str) -> bool:
    if name in DROP_FILE_NAMES:
        return True
    if name in KEEP_FILE_NAMES or LICENCE_RE.match(name):
        return False
    return Path(name).suffix.lower() in DROP_SUFFIXES


def remove(path: Path) -> int:
    if path.is_dir() and not path.is_symlink():
        size = sum(f.stat().st_size for f in path.rglob("*") if f.is_file())
        shutil.rmtree(path)
        return size
    size = path.stat().st_size
    path.unlink()
    return size


def protected_files(crate: Path) -> set[Path]:
    """Files that the sources of a crate pull in with ``include!`` and
    friends; ``#![doc = include_str!("../README.md")]`` is common."""
    protected: set[Path] = set()
    for source in crate.rglob("*.rs"):
        try:
            text = source.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        for relative in INCLUDE_RE.findall(text):
            protected.add((source.parent / relative).resolve())
    return protected


def trim_directory(directory: Path, in_src: bool, stats: dict, protected) -> None:
    for child in sorted(directory.iterdir()):
        name = child.name
        if name.startswith("."):
            stats["hidden"] += remove(child)
            continue
        if child.is_dir():
            if not in_src and name in DROP_DIRS:
                stats["dirs"] += remove(child)
                continue
            trim_directory(child, in_src or name == "src", stats, protected)
        elif (
            not in_src
            and droppable_file(name)
            and child.resolve() not in protected
        ):
            stats["files"] += remove(child)


# --------------------------------------------------------------------------
# windows-sys


def windows_sys_features(root: Path) -> set[str]:
    """Every windows-sys feature the tree asks for, closure included."""
    requested: set[str] = set()
    for manifest in all_manifests(root):
        with manifest.open("rb") as handle:
            data = tomllib.load(handle)

        def collect(table):
            if not isinstance(table, dict):
                return
            for key, value in table.items():
                if key != "windows-sys" or not isinstance(value, dict):
                    continue
                requested.update(value.get("features", []) or [])
                if value.get("default-features", True):
                    requested.add("default")

        for key in ("dependencies", "build-dependencies"):
            collect(data.get(key))
        for target in (data.get("target") or {}).values():
            for key in ("dependencies", "build-dependencies"):
                collect(target.get(key))

    manifest = root / "vendor" / "windows-sys" / "Cargo.toml"
    if not manifest.exists():
        return requested
    with manifest.open("rb") as handle:
        table = tomllib.load(handle).get("features", {})
    closure = set(requested)
    pending = list(requested)
    while pending:
        feature = pending.pop()
        for element in table.get(feature, []) or []:
            base = feature_element_base(element)
            if base in table and base not in closure:
                closure.add(base)
                pending.append(base)
    return closure


def prune_windows_sys(root: Path, stats: dict) -> None:
    crate = root / "vendor" / "windows-sys"
    windows = crate / "src" / "Windows"
    if not windows.is_dir():
        return
    features = windows_sys_features(root)
    keep = set()
    for feature in features:
        parts = feature.split("_")
        if parts[0] not in {"Win32", "Wdk"}:
            continue
        for index in range(1, len(parts) + 1):
            keep.add("/".join(parts[:index]))

    for directory in sorted(windows.rglob("*"), reverse=True):
        if not directory.is_dir():
            continue
        relative = directory.relative_to(windows).as_posix()
        if relative in keep:
            continue
        stats["windows-sys"] += remove(directory)

    for mod_rs in windows.rglob("mod.rs"):
        lines = mod_rs.read_text(encoding="utf-8").split("\n")
        out = []
        index = 0
        while index < len(lines):
            line = lines[index]
            match = re.match(r"^\s*pub mod ([A-Za-z0-9_]+);\s*$", line)
            if match and index > 0 and lines[index - 1].strip().startswith("#[cfg("):
                module = match.group(1)
                if not (mod_rs.parent / module).exists():
                    if out and out[-1].strip().startswith("#[cfg("):
                        out.pop()
                    index += 1
                    continue
            out.append(line)
            index += 1
        mod_rs.write_text("\n".join(out), encoding="utf-8")


# --------------------------------------------------------------------------
# special cases and checksums


def prune_zerocopy_derive(root: Path, stats: dict) -> None:
    """The expected-output fixtures of zerocopy-derive are test-only and hold
    the longest paths in the tree."""
    crate = root / "vendor" / "zerocopy-derive"
    fixtures = crate / "src" / "output_tests"
    if not fixtures.is_dir():
        return
    stats["special"] += remove(fixtures)
    lib = crate / "src" / "lib.rs"
    text = lib.read_text(encoding="utf-8")
    lib.write_text(
        re.sub(r"#\[cfg\(test\)\]\nmod output_tests;\n", "", text), encoding="utf-8"
    )


def write_checksum_table(root: Path) -> int:
    """Record the crates.io checksum of every vendored crate so that
    ``configure`` can recreate the ``.cargo-checksum.json`` files."""
    lock = tomllib.loads((root / "Cargo.lock").read_text(encoding="utf-8"))
    checksums = {}
    for package in lock.get("package", []):
        if package.get("checksum"):
            checksums[(package["name"], package["version"])] = package["checksum"]
    lines = []
    for directory, identity in sorted(vendor_crates(root).items()):
        checksum = checksums.get(identity)
        if checksum is None:
            sys.exit(f"no checksum in Cargo.lock for {identity}")
        lines.append(f"{directory} {checksum}")
    (root / "vendor-checksums.txt").write_text(
        "# <vendor directory> <crates.io sha256 from Cargo.lock>\n"
        + "\n".join(lines)
        + "\n",
        encoding="utf-8",
    )
    return len(lines)


def restore_checksums(root: Path) -> int:
    """Write the ``.cargo-checksum.json`` files back, from the table."""
    table = root / "vendor-checksums.txt"
    if not table.exists():
        return 0
    count = 0
    for line in table.read_text(encoding="utf-8").split("\n"):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        directory, checksum = line.split()
        target = root / "vendor" / directory / ".cargo-checksum.json"
        if target.parent.is_dir():
            target.write_text(
                json.dumps({"files": {}, "package": checksum}) + "\n",
                encoding="utf-8",
            )
            count += 1
    return count


def tree_size(root: Path) -> int:
    return sum(f.stat().st_size for f in root.rglob("*") if f.is_file())


# --------------------------------------------------------------------------


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", nargs="?", default="src/rust")
    parser.add_argument(
        "--keep-hidden",
        action="store_true",
        help="keep .cargo-checksum.json and .cargo/config.toml so the tree "
        "can be built in place",
    )
    args = parser.parse_args()
    root = Path(args.root).resolve()
    if not (root / "vendor").is_dir():
        sys.exit(f"{root} does not look like a vendored cargo tree")

    before = tree_size(root)
    stats = {"hidden": 0, "dirs": 0, "files": 0, "windows-sys": 0, "special": 0}

    # 1. dev-dependencies, unbuildable targets and binary targets.
    for manifest in all_manifests(root):
        edit_manifest(manifest, set())

    # 2. crates that nothing needs any more.
    deleted = []
    for _ in range(6):
        crates = vendor_crates(root)
        needed = resolved_packages(root)
        gone = [
            directory
            for directory, identity in crates.items()
            if identity not in needed
        ]
        if not gone:
            break
        names = {crates[directory][0] for directory in gone}
        for directory in gone:
            shutil.rmtree(root / "vendor" / directory)
            deleted.append(directory)
        for manifest in all_manifests(root):
            edit_manifest(manifest, names)
    else:
        sys.exit("the dependency graph did not settle")

    # 3. everything the compiler never reads.
    for entry in sorted((root / "vendor").iterdir()):
        if entry.is_dir():
            trim_directory(entry, False, stats, protected_files(entry))
    stoolap = root / "stoolap"
    if stoolap.is_dir():
        trim_directory(stoolap, False, stats, protected_files(stoolap))

    prune_windows_sys(root, stats)
    prune_zerocopy_derive(root, stats)

    # 4. the lock file must still describe the tree.
    written = write_checksum_table(root)
    restore_checksums(root)
    needed = resolved_packages(root)
    crates = vendor_crates(root)
    stray = [d for d, identity in crates.items() if identity not in needed]
    if stray:
        sys.exit(f"crates left in vendor/ that nothing needs: {stray}")
    resolved_packages(root, locked=True)

    if not args.keep_hidden:
        for path in sorted(root.rglob(".*")):
            if path.is_file() or path.is_symlink():
                path.unlink()
        cargo_dir = root / ".cargo"
        if cargo_dir.is_dir():
            shutil.rmtree(cargo_dir)

    for directory in sorted(root.rglob("*"), reverse=True):
        if directory.is_dir() and not any(directory.iterdir()):
            directory.rmdir()

    after = tree_size(root)
    print(f"crates deleted ({len(deleted)}): {' '.join(sorted(deleted))}")
    print(f"crates kept: {len(crates)} ({written} checksums written)")
    for key, value in stats.items():
        print(f"removed by {key}: {value / 1e6:.1f} MB")
    print(f"tree size: {before / 1e6:.1f} MB -> {after / 1e6:.1f} MB")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
