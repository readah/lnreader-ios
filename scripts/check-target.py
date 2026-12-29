#!/usr/bin/env python3
"""Catch tracked app sources silently omitted from Xcode's LNReader target."""
from collections import Counter
import json
import posixpath
from pathlib import PurePosixPath as Path
import subprocess


def main():
    project = json.loads(subprocess.check_output([
        "plutil", "-convert", "json", "-o", "-", "LNReader.xcodeproj/project.pbxproj",
    ]))
    objects = project["objects"]
    root = objects[project["rootObject"]]
    (target,) = [objects[key] for key in root["targets"] if objects[key]["name"] == "LNReader"]
    for owner in (root, target):
        configurations = objects[owner["buildConfigurationList"]]
        active = [objects[key]["name"] for key in configurations["buildConfigurations"]]
        if active != ["Blood"] or configurations["defaultConfigurationName"] != "Blood":
            raise SystemExit("The experimental target must expose only the isolated Blood configuration")
    phases = [objects[key] for key in target["buildPhases"]]
    if phases[0].get("name") != "Prepare Blood" or phases[0]["isa"] != "PBXShellScriptBuildPhase":
        raise SystemExit("Direct Xcode builds must prepare Blood before compiling the app")
    paths = {}

    def visit(key, parent):
        obj = objects[key]
        path = (Path() if obj.get("sourceTree") == "SOURCE_ROOT" else parent) / obj.get("path", "")
        paths[key] = posixpath.normpath(path.as_posix())
        for child in obj.get("children", []):
            visit(child, path)

    visit(root["mainGroup"], Path())
    tracked = subprocess.check_output(["git", "ls-files", "-z", "--", "*.swift", "*.metal"]).decode().split("\0")
    # Standalone fixtures, ABI test programs and Apple parity tools are not app
    # entry points. The only experimental Swift files in the actual app target
    # are its production host adapters.
    feature_dirs = {"Host", "Library", "Reader", "Catalog", "Storage"}
    def app_source(path):
        parts = Path(path).parts
        if not parts or parts[0] in {"tests", "scripts", "docs"}:
            return False
        if parts[0] != "experimental":
            return True
        return (path == "experimental/blood/core/apple/ChapterOrdering.swift"
                or (len(parts) == 5 and parts[:3] == ("experimental", "blood", "app")
                    and parts[3] in feature_dirs)
                or parts[:-1] == ("experimental", "blood", "ui", "product", "apple"))
    expected = {p for p in tracked if p and app_source(p)}
    sources = Counter()
    resources = set()
    for key in target["buildPhases"]:
        phase = objects[key]
        if phase["isa"] not in {"PBXSourcesBuildPhase", "PBXResourcesBuildPhase"}:
            continue
        for item in phase["files"]:
            file_path = paths[objects[item]["fileRef"]]
            if phase["isa"] == "PBXSourcesBuildPhase":
                if Path(file_path).suffix in {".swift", ".metal"}:
                    sources[file_path] += 1
            else:
                resources.add(file_path)

    errors = [f"Not in Compile Sources: {p}" for p in sorted(expected - sources.keys())]
    errors.extend(f"Unexpected Compile Source: {p}" for p in sorted(sources.keys() - expected))
    errors.extend(f"Duplicate Compile Source: {p}" for p, n in sources.items() if n != 1)
    errors.extend(f"Missing bundle resource: {p}" for p in
                  sorted({"Assets.xcassets", "AppIcon.icon", "AppIconDebug.icon"} - resources))
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"PASS: {len(expected)} tracked app sources are compiled exactly once; icon and asset inputs retained.")


if __name__ == "__main__":
    main()
