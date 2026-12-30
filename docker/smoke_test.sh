#!/bin/bash
# Usage (inside an image): smoke_test.sh <cpu|gpu> <command>...
#   e.g. smoke_test.sh cpu gmx-imdv2 gmx-imdv3 lmp-imdv2 lmp-imdv3
# Checks that all shared libraries of each command are found and that it starts.
set -uo pipefail

VARIANT="${1}"
shift
FAILED=0

fail() {
    echo "FAIL: $*"
    FAILED=1
}

for cmd in "$@"; do
    echo "=== ${cmd}"
    if ! binary=$(readlink -e "$(command -v "${cmd}")"); then
        fail "${cmd} not found"
        continue
    fi

    missing=$(ldd "${binary}" | awk '/not found/ {print $1}' | sort -u)
    # The NVIDIA driver libraries are only added when the container runs with a GPU.
    driver=""
    if [ "${VARIANT}" = "gpu" ]; then
        driver=$(echo "${missing}" | grep -E '^(libcuda|libnvidia-ml)\.so' || true)
        missing=$(echo "${missing}" | grep -vE '^(libcuda|libnvidia-ml)\.so' || true)
    fi
    if [ -n "${missing}" ]; then
        # shellcheck disable=SC2086 # print on one line
        fail "${cmd} is missing libraries:" ${missing}
        continue
    fi
    if [ -n "${driver}" ]; then
        # shellcheck disable=SC2086 # print on one line
        echo "SKIP start: ${cmd} needs the NVIDIA driver:" ${driver}
        continue
    fi

    case "${cmd}" in
        gmx*) args=(--version); expected="GROMACS version" ;;
        lmp*) args=(-h); expected="Large-scale Atomic/Molecular Massively Parallel Simulator" ;;
        # namd3 has no version option and exits with an error without an input file,
        # but it prints the Charm++ banner once it has started
        namd3*) args=(); expected="Charm\+\+" ;;
        *) fail "no test for ${cmd}"; continue ;;
    esac
    output=$(timeout 120 "${cmd}" ${args[@]+"${args[@]}"} 2>&1 </dev/null)
    if grep -qE "${expected}" <<< "${output}"; then
        echo "OK"
    else
        echo "${output}"
        fail "${cmd} did not start"
    fi
done
exit ${FAILED}
