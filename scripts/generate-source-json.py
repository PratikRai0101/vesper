#!/usr/bin/env python3
"""Generate the SideStore source.json for a CI build from sideStore/source.json.

The checked-in sideStore/source.json is the template: metadata, description,
tint and screenshots are kept, while the first app's first version entry gets
the release's real version, build number, date, size and versioned download URL.
"""
import argparse
import datetime
import json
import sys


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--template", required=True, help="sideStore/source.json template path")
    parser.add_argument("--output", required=True, help="Output source.json path")
    parser.add_argument("--version", required=True, help="CFBundleShortVersionString (e.g. 1.0)")
    parser.add_argument("--build", required=True, help="CFBundleVersion (e.g. 42)")
    parser.add_argument("--size", required=True, type=int, help="IPA size in bytes")
    parser.add_argument("--download-url", required=True, help="Versioned Vesper.ipa download URL")
    parser.add_argument(
        "--date",
        default=None,
        help="ISO-8601 UTC timestamp (default: current time, e.g. 2026-12-16T12:00:00Z)",
    )
    args = parser.parse_args()

    if args.size <= 0:
        print("error: --size must be a positive number of bytes", file=sys.stderr)
        return 2
    if not str(args.build).isdigit():
        print("error: --build must be numeric", file=sys.stderr)
        return 2
    date = args.date or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    with open(args.template, "r", encoding="utf-8") as handle:
        source = json.load(handle)

    apps = source.get("apps")
    if not isinstance(apps, list) or not apps:
        print("error: template has no apps array", file=sys.stderr)
        return 1
    versions = apps[0].get("versions")
    if not isinstance(versions, list) or not versions:
        print("error: template app has no versions array", file=sys.stderr)
        return 1

    version = versions[0]
    version["version"] = args.version
    version["buildVersion"] = str(args.build)
    version["date"] = date
    version["size"] = args.size
    version["downloadURL"] = args.download_url

    with open(args.output, "w", encoding="utf-8") as handle:
        json.dump(source, handle, indent=2, ensure_ascii=False)
        handle.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
