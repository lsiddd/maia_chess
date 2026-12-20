"""Make GitHub's publication time reflect the latest verified nightly build."""
from datetime import datetime, timezone
import json
import os
import subprocess
import sys
import time


def github(endpoint, *fields):
    command = ["gh", "api", endpoint]
    if fields:
        command.extend(["--method", "PATCH", *fields])
    return json.loads(subprocess.check_output(command, text=True))


def timestamp(value):
    return datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def publish(endpoint):
    # A transient API error must not strand the release in draft mode.
    for attempt in range(3):
        try:
            return github(endpoint, "-F", "draft=false", "-F", "prerelease=true",
                          "-f", "make_latest=false")
        except subprocess.CalledProcessError:
            if attempt == 2:
                raise
            time.sleep(2 ** attempt)


def refresh(repo, built_at):
    build_time = timestamp(built_at)
    releases = f"repos/{repo}/releases"
    release = github(f"{releases}/tags/nightly")
    if (release["tag_name"] != "nightly" or not release["prerelease"]
            or release.get("immutable") or f"- Built: {built_at}" not in release["body"].splitlines()):
        raise ValueError("Refusing to republish an unexpected release.")
    if timestamp(release["published_at"]) < build_time:
        # Editing assets or notes leaves published_at unchanged. Use the ID
        # because the public tag endpoint disappears while this is a draft.
        endpoint = f'{releases}/{release["id"]}'
        try:
            github(endpoint, "-F", "draft=true")
        finally:
            release = publish(endpoint)
        if (release["draft"] or not release["prerelease"]
                or timestamp(release["published_at"]) < build_time):
            raise RuntimeError("GitHub did not refresh the nightly publication date.")
    print(f'Nightly built at {built_at}, published at {release["published_at"]}.')


if __name__ == "__main__":
    refresh(os.environ["GH_REPO"], sys.argv[1])
