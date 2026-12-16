#!/usr/bin/env python3
"""Regression gate for the Swift 6.4.4 @Observable initializer miscompile.

In Release builds the Swift optimizer can inline an @Observable class's
designated initializer into a caller. Because ObservationRegistrar is a
resilient type, the optimizer may then load the class's
`_$observationRegistrar` field offset before the class metadata has been
initialized, read 0, and write the registrar over the object's isa pointer
(see the comment on BackgroundDownloadKeepAlive.init in
Vesper/Services/Torrent/BackgroundDownloadKeepAlive.swift).

Every @Observable class's designated init is marked @inline(never), which
should leave at most one direct call to ObservationRegistrar.init() inside
the class's own `init` / `__allocating_init` symbol and none anywhere else.

Usage: scripts/check-observable-inits.py <path-to-Mach-O>
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES_DIR = ROOT / "Vesper"

# Matches both the mangled symbol and the demangled form otool may print.
# "Observation.ObservationRegistrar.init()" contains "ObservationRegistrar.init()".
CALL_MARKERS = ("11Observation0A9RegistrarVACycfC", "ObservationRegistrar.init()")

# Matches the demangled symbol of an app class's own initializer, e.g.
#   Vesper.PlayerController.init(...) -> Vesper.PlayerController
#   Vesper.DownloadManager.__allocating_init(...) -> Vesper.DownloadManager
# Swift can also emit a specialized clone of an @Observable class's own init
# (e.g. "function signature specialization <...> of Vesper.DownloadManager.init(...)");
# that is still the class's own initializer, not an inlined copy in a caller.
# The class name is checked against the @Observable allowlist afterwards, so a
# specialization of a non-@Observable type's init (such as struct
# Vesper.VesperApp.init) or of any other function is still rejected. Anchoring
# on the defined function also prevents type names in the argument list from
# being mistaken for the type being defined.
OWN_INIT_RE = re.compile(
    r"^(?:function signature specialization <[^>]*> of )?"
    r"Vesper\.([A-Za-z_][A-Za-z0-9_]*)\.(?:__allocating_init|init)\("
)

BL_INSTRUCTION_RE = re.compile(r"^\s*[0-9a-fA-F]+\s+bl\s")


def discover_observable_classes() -> set[str]:
    """Find @Observable class names in the app sources."""
    classes: set[str] = set()
    for swift_file in sorted(SOURCES_DIR.rglob("*.swift")):
        lines = swift_file.read_text(encoding="utf-8", errors="replace").splitlines()
        for index, line in enumerate(lines):
            if "@Observable" not in line or line.strip().startswith("//"):
                continue
            for candidate in lines[index : index + 6]:
                match = re.search(r"\bclass\s+([A-Za-z_][A-Za-z0-9_]*)", candidate)
                if match:
                    classes.add(match.group(1))
                    break
                if re.search(r"\b(?:struct|enum|actor|protocol)\s+", candidate):
                    break
    return classes


def find_call_sites(binary: Path) -> list[tuple[str, str, int]]:
    """Return (function label, instruction, line number) per registrar call."""
    process = subprocess.Popen(
        ["xcrun", "otool", "-tV", str(binary)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
    )
    assert process.stdout is not None
    current_label = "<unknown>"
    sites: list[tuple[str, str, int]] = []
    for line_number, raw_line in enumerate(process.stdout, start=1):
        line = raw_line.rstrip("\n")
        if not line:
            continue
        if line.endswith(":") and "\t" not in line and not line.startswith(".L"):
            # Top-level symbol label. Ignore local assembler labels (.L...).
            current_label = line[:-1].strip()
            continue
        if any(marker in line for marker in CALL_MARKERS):
            code = line.split(";", 1)[0]
            if BL_INSTRUCTION_RE.match(code):
                sites.append((current_label, line.strip(), line_number))
    stderr = process.stderr.read() if process.stderr is not None else ""
    returncode = process.wait()
    if returncode != 0:
        sys.stderr.write(f"error: xcrun otool -tV failed ({returncode})\n{stderr}")
        sys.exit(2)
    return sites


def demangle(labels: list[str]) -> dict[str, str]:
    """Demangle Swift symbol labels with xcrun swift-demangle -compact."""
    normalized = {label: label.lstrip("_") for label in labels}
    unique_inputs = sorted(set(normalized.values()))
    if not unique_inputs:
        return {}
    result = subprocess.run(
        ["xcrun", "swift-demangle", "-compact"],
        input="\n".join(unique_inputs) + "\n",
        capture_output=True,
        text=True,
        check=True,
    )
    outputs = result.stdout.splitlines()
    if len(outputs) != len(unique_inputs):
        # Fall back to one process per label if line wrapping occurred.
        demangled_inputs: dict[str, str] = {}
        for value in unique_inputs:
            single = subprocess.run(
                ["xcrun", "swift-demangle", "-compact", value],
                capture_output=True,
                text=True,
                check=True,
            )
            demangled_inputs[value] = single.stdout.strip() or value
    else:
        demangled_inputs = dict(zip(unique_inputs, outputs))
    return {
        label: demangled_inputs.get(value, value)
        for label, value in normalized.items()
    }


def main() -> int:
    if len(sys.argv) != 2:
        sys.stderr.write("usage: check-observable-inits.py <path-to-Mach-O>\n")
        return 2
    binary = Path(sys.argv[1])
    if not binary.is_file():
        sys.stderr.write(f"error: Mach-O not found: {binary}\n")
        return 2

    observable_classes = discover_observable_classes()
    if not observable_classes:
        sys.stderr.write(
            f"error: no @Observable classes found under {SOURCES_DIR}; "
            "cannot validate initializer allowlist\n"
        )
        return 2

    sites = find_call_sites(binary)
    if not sites:
        sys.stderr.write(
            f"error: no calls to Observation.ObservationRegistrar.init() found in {binary}; "
            "refusing a vacuous check\n"
        )
        return 1

    labels = sorted({label for label, _, _ in sites})
    demangled = demangle(labels)

    counts: dict[str, int] = {}
    first_site: dict[str, tuple[str, int]] = {}
    for label, instruction, line_number in sites:
        counts[label] = counts.get(label, 0) + 1
        first_site.setdefault(label, (instruction, line_number))

    offenders: list[str] = []
    for label in labels:
        symbol = demangled[label]
        count = counts[label]
        match = OWN_INIT_RE.match(symbol)
        reasons: list[str] = []
        if not match or match.group(1) not in observable_classes:
            reasons.append(
                "call is not inside the init/__allocating_init of an @Observable class"
            )
        if count > 1:
            reasons.append(
                f"{count} calls in one function (expected at most 1; an inlined init is present)"
            )
        if reasons:
            instruction, line_number = first_site[label]
            offenders.append(
                f"  {symbol} [{count} call(s), otool line {line_number}]\n"
                f"    {', '.join(reasons)}\n"
                f"    {instruction}"
            )

    if offenders:
        print(
            f"error: {len(offenders)} function(s) violate the @Observable init "
            f"inlining gate in {binary}:",
            file=sys.stderr,
        )
        for offender in offenders:
            print(offender, file=sys.stderr)
        print(
            "hint: add @inline(never) to every @Observable class's designated init "
            "(see BackgroundDownloadKeepAlive.init).",
            file=sys.stderr,
        )
        return 1

    print(
        f"    @Observable init gate: OK ({len(sites)} ObservationRegistrar.init call "
        f"site(s) in {len(labels)} function(s); "
        f"classes: {', '.join(sorted(observable_classes))})"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
