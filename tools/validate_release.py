#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read-only public-tree checks. No dependency install, database or vendor imports."""
from pathlib import Path
import hashlib
import json
import re
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
SKILL = ROOT / "skills" / "wincc-smart-offline-engineering"
# Siemens WinCC flexible SMART V5 product-defined system function identities (not project GUIDs):
#   b21d3eaf-4e31-425c-ad1a-ba4e4002cacc = SetValue
#   bec8f1e5-2ab1-45f6-ad91-1d37c469eb91 = ActivateScreen
SYSTEM_FUNCTION_IDS = {
    "b21d3eaf-4e31-425c-ad1a-ba4e4002cacc",
    "bec8f1e5-2ab1-45f6-ad91-1d37c469eb91",
}
errors = []
counts = {"files": 0, "json": 0, "xml": 0, "links": 0, "source_hashes": 0, "summary_hashes": 0, "manifest_hashes": 0}
payload = {}
for path in sorted(ROOT.rglob("*")):
    relative = path.relative_to(ROOT)
    if ".git" in relative.parts:
        continue
    if path.is_symlink():
        errors.append(f"Symlink is not a release payload: {relative.as_posix()}")
        continue
    if not path.is_file():
        continue
    counts["files"] += 1
    name = relative.as_posix()
    if name != "MANIFEST.sha256":
        payload[name] = hashlib.sha256(path.read_bytes()).hexdigest()
    if path.suffix.lower() in {".dll", ".exe", ".pdb", ".hmismart", ".ldfsmart", ".data", ".mdf", ".ldf", ".zip", ".pyc"}:
        errors.append(f"Generated/vendor/project binary in release: {name}")
    if any(part in {"bin", "obj", ".venv", "__pycache__", "experimental", "project-specific"} for part in relative.parts):
        errors.append(f"Unsupported payload directory: {name}")
    try:
        text = path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        errors.append(f"Non-UTF8 payload: {name}")
        continue
    if re.search(r"(?<![A-Za-z0-9])[A-Za-z]:[\\/]", text):
        errors.append(f"Machine absolute path in release: {name}")
    for identity in re.findall(r"\b[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\b", text):
        # These isolated fixtures use paired single-digit synthetic IDs.
        # Project identities remain forbidden everywhere, including other tests.
        synthetic_limit = {
            "tools/Test-AppearanceOwnerPatch.ps1": 9,
            "tools/Test-OwnedTextPatch.ps1": 5,
        }.get(name, 0)
        paired = re.fullmatch(r"0000000([1-9])-0000-0000-0000-00000000000\1", identity)
        synthetic_fixture_id = (
            paired is not None and 1 <= int(paired[1]) <= synthetic_limit
        )
        if identity.lower() not in SYSTEM_FUNCTION_IDS and not synthetic_fixture_id:
            errors.append(f"Fixed object GUID in release: {name}")
    if path.suffix == ".json":
        try:
            json.loads(text)
            counts["json"] += 1
        except json.JSONDecodeError as exc:
            errors.append(f"Invalid JSON {name}: {exc}")
    if path.suffix == ".csproj" or path.name == "NuGet.Config":
        try:
            ET.fromstring(text)
            counts["xml"] += 1
        except ET.ParseError as exc:
            errors.append(f"Invalid XML {name}: {exc}")
    if path.suffix == ".md":
        for link in re.findall(r"\]\(([^)]+)\)", text):
            target = link.strip("<>").split("#", 1)[0]
            if not target or "://" in target:
                continue
            counts["links"] += 1
            resolved = (path.parent / target).resolve()
            if (not resolved.is_relative_to(ROOT) or not resolved.is_file()
                    or (path.is_relative_to(SKILL) and not resolved.is_relative_to(SKILL))):
                errors.append(f"Missing or escaping relative link {name}: {link}")

entry = (SKILL / "SKILL.md").read_text(encoding="utf-8")
if not entry.startswith("---\nname: wincc-smart-offline-engineering\ndescription: "):
    errors.append("Skill frontmatter name/description missing")
if "[TODO:" in entry:
    errors.append("Unfinished skill scaffold")
for filename, field, counter in [
    ("toolkit-provenance.json", "files", "source_hashes"),
    ("evidence-index.json", "public_summaries", "summary_hashes"),
]:
    try:
        metadata = json.loads((SKILL / "references" / filename).read_text(encoding="utf-8"))
        seen_paths = set()
        for record in metadata[field]:
            path = (SKILL / record["skill_relative_path"]).resolve()
            if not path.is_relative_to(SKILL):
                raise ValueError("escaping skill path")
            relative_name = path.relative_to(SKILL).as_posix()
            if relative_name in seen_paths:
                raise ValueError(f"duplicate provenance entry {relative_name}")
            seen_paths.add(relative_name)
            data = path.read_bytes()
            if len(data) != record["bytes"] or hashlib.sha256(data).hexdigest() != record["sha256"]:
                errors.append(f"Size or hash differs: {relative_name}")
            counts[counter] += 1
        if field == "files":
            expected_paths = {
                path.relative_to(SKILL).as_posix()
                for directory in ("assets/toolkit", "scripts")
                for path in (SKILL / directory).rglob("*") if path.is_file()
            }
            if seen_paths != expected_paths:
                errors.append("Toolkit provenance membership differs from skill assets/scripts")
    except (KeyError, ValueError, OSError) as exc:
        errors.append(f"Invalid release provenance {filename}: {exc}")

manifest = {}
try:
    for line in (ROOT / "MANIFEST.sha256").read_text(encoding="utf-8").splitlines():
        match = re.fullmatch(r"([0-9a-f]{64})  (.+)", line)
        if not match or match[2] in manifest:
            raise ValueError("invalid or duplicate manifest record")
        manifest[match[2]] = match[1]
    if manifest.keys() != payload.keys():
        errors.append("Repository manifest membership differs from payload")
    for relative_path, sha256 in manifest.items():
        if payload.get(relative_path) != sha256:
            errors.append(f"Repository manifest hash differs: {relative_path}")
        else:
            counts["manifest_hashes"] += 1
except (ValueError, OSError) as exc:
    errors.append(f"Invalid repository manifest: {exc}")

print(json.dumps({"passed": not errors, "counts": counts, "errors": errors,
                  "scope": "Read-only repository content checks; no engineering validation"}, indent=2))
sys.exit(1 if errors else 0)
