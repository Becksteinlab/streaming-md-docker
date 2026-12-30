#!/usr/bin/env python3
"""Decide which builds must be compiled and which images can be assembled.

Every build (code x IMD version x CPU/GPU) is identified by a key: a hash of
everything that affects the compiled files. Its result is stored in GHCR as
<package>:build-<variant>-<code>-<imd>-<key>; if that tag exists, the build is
not compiled again.

Environment:
  CAN_PUSH           "true" if this run may push packages (and use secrets)
  NAMD_ACCESS_TOKEN  read access to the private NAMD repository
  GITHUB_OUTPUT      results are appended here as `compile` and `assemble`
                     (JSON lists used as job matrices); printed if unset
"""

import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REGISTRY = "ghcr.io/becksteinlab"

# Passed to every docker build
PLATFORM_ARGS = {
    "CUDA_VER": "12.4.1",
    "DISTRO_ARCH": "amd64",
    "DISTRO_VER": "22.04",
    "DISTRO_NAME": "ubuntu",
}

# NAMD's license does not allow publishing it: its builds must only be stored
# in the private streaming-namd-docker package, never in the public one.
IMAGES = {
    "common": {"package": f"{REGISTRY}/streaming-md-docker", "codes": ["gromacs", "lammps"]},
    "namd": {"package": f"{REGISTRY}/streaming-namd-docker", "codes": ["namd"]},
}

CODES = {
    "gromacs": {
        "prefix": "GMX",
        "url": "https://gitlab.com/heydenlabasu/streaming-md/gromacs.git",
        "opts": {"cpu": "", "gpu": "-DGMX_GPU=CUDA"},
        "command": "gmx",
    },
    "lammps": {
        "prefix": "LMP",
        "url": "https://github.com/Becksteinlab/lammps.git",
        "opts": {"cpu": "", "gpu": "-DPKG_GPU=on -DGPU_API=cuda"},
        "command": "lmp",
    },
    "namd": {
        "prefix": "NAMD",
        "url": "https://oauth2:{token}@gitlab.com/tcbgUIUC/namd.git",
        "opts": {"cpu": "", "gpu": "--with-cuda"},
        "command": "namd3",
    },
}

IMD_VERSIONS = ["imdv2", "imdv3"]
RUNTIME_MARKER = "# ---- runtime image ----"


def branch_name(dockerfile, arg):
    match = re.search(rf'^ARG {arg}="([^"]+)"', dockerfile, re.MULTILINE)
    if not match:
        sys.exit(f"error: no default for ARG {arg}")
    return match.group(1)


def commit_sha(code, url, branch):
    result = subprocess.run(
        ["git", "ls-remote", "--exit-code", url, f"refs/heads/{branch}"],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        # do not print the command: the URL may contain a token
        sys.exit(f"error: cannot find branch {branch} of {code}")
    return result.stdout.split()[0]


def builder_part(dockerfile):
    """Dockerfile up to the runtime image, without comments and branch names.

    Branches are represented in the key by the commit that they point to.
    """
    if RUNTIME_MARKER not in dockerfile:
        sys.exit(f"error: Dockerfile has no '{RUNTIME_MARKER}' line")
    lines = dockerfile.split(RUNTIME_MARKER)[0].splitlines()
    return "\n".join(
        line for line in lines if line.strip() and not re.match(r"\s*#|ARG \w+_BRANCH=", line)
    )


def build_key(context, dockerfile, code, sha, opts):
    digest = hashlib.sha256()
    for item in [
        sha,
        opts,
        json.dumps(PLATFORM_ARGS, sort_keys=True),
        builder_part(dockerfile),
        (context / "env.yaml").read_text(),
        (context / "run_commands").read_text(),
        (context / f"install_{code}.sh").read_text(),
    ]:
        digest.update(item.encode() + b"\0")
    return digest.hexdigest()[:16]


def image_exists(tag):
    result = subprocess.run(["docker", "manifest", "inspect", tag], capture_output=True)
    return result.returncode == 0


def main():
    can_push = os.environ.get("CAN_PUSH") == "true"
    token = os.environ.get("NAMD_ACCESS_TOKEN", "")
    platform_args = "\n".join(f"{k}={v}" for k, v in PLATFORM_ARGS.items())
    shas = {}
    to_compile = []
    to_assemble = []

    for image, spec in IMAGES.items():
        if image == "namd" and not token:
            if can_push:
                sys.exit("error: the NAMD_ACCESS_TOKEN secret is not set")
            print("namd: skipped (NAMD_ACCESS_TOKEN is not available to this run)")
            continue
        context = ROOT / "docker" / image
        for variant in ("cpu", "gpu"):
            file = f"docker/{image}/{variant.upper()}.Dockerfile"
            dockerfile = (ROOT / file).read_text()
            contexts, commands, complete = [], [], True

            for code in spec["codes"]:
                info = CODES[code]
                for imd in IMD_VERSIONS:
                    arg = f"{info['prefix']}_{imd.upper()}"
                    branch = branch_name(dockerfile, f"{arg}_BRANCH")
                    if (code, branch) not in shas:
                        url = info["url"].format(token=token)
                        shas[code, branch] = commit_sha(code, url, branch)
                    sha = shas[code, branch]
                    opts = info["opts"][variant]
                    key = build_key(context, dockerfile, code, sha, opts)
                    tag = f"{spec['package']}:build-{variant}-{code}-{imd}-{key}"
                    exists = image_exists(tag)
                    print(f"{'reuse  ' if exists else 'compile'} {tag} ({branch} at {sha[:10]})")

                    contexts.append(f"{code}-{imd}=docker-image://{tag}")
                    commands.append(f"{info['command']}-{imd}")
                    if exists:
                        continue
                    complete = False
                    to_compile.append(
                        {
                            "name": f"{code}-{imd}-{variant}",
                            "code": code,
                            "target": f"{code}-{imd}",
                            "context": f"docker/{image}",
                            "file": file,
                            "tag": tag,
                            "build_args": f"{platform_args}\n{info['prefix']}_OPTS={opts}\n{arg}_REF={sha}",
                        }
                    )

            # Without push access the compiled files cannot reach the assemble job.
            if can_push or complete:
                to_assemble.append(
                    {
                        "name": f"{image}-{variant}",
                        "image": image,
                        "package": spec["package"],
                        "variant": variant,
                        "context": f"docker/{image}",
                        "file": file,
                        "build_args": platform_args,
                        "build_contexts": "\n".join(contexts),
                        "commands": " ".join(commands),
                    }
                )

    outputs = f"compile={json.dumps(to_compile)}\nassemble={json.dumps(to_assemble)}\n"
    if "GITHUB_OUTPUT" in os.environ:
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            out.write(outputs)
    else:
        print(outputs)


if __name__ == "__main__":
    main()
