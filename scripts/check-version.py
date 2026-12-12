"""Check a manual release against the paginated GitHub Releases response."""
import json
import os
import re
import sys


def parse(version):
    if not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version):
        raise ValueError("Use a stable version such as 0.1.0")
    return tuple(map(int, version.split(".")))


def check(version, pages):
    requested = parse(version)
    for page in pages:
        for release in page:
            tag = release["tag_name"]
            if tag == "v" + version:
                raise ValueError("This version already exists")
            if release["draft"] or release["prerelease"]:
                continue
            if requested <= parse(tag.removeprefix("v")):
                raise ValueError("Use a version newer than " + tag)


if __name__ == "__main__":
    try:
        check(os.environ["HERMIT_VERSION"], json.load(sys.stdin))
    except ValueError as error:
        sys.exit(str(error))
