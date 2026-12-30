#!/bin/bash
# Usage: install_gromacs.sh "<cmake opts>" <name> <branch or commit>
#   e.g. install_gromacs.sh "-DGMX_GPU=CUDA" imdv3 imdv3-benchmarking
# Builds GROMACS from <branch or commit> and installs it to /opt/gromacs-<name>.
set -eo pipefail

GMX_OPTS="${1}"
NAME="${2}"
REF="${3}"

export PATH="${PATH}:${CUDA_HOME}/bin"
cd /opt/
export HOME_DIR=${PWD}
export NPROC=$(nproc)
export LIBRARY_PATH=${CONDA_PREFIX}/lib:/usr/local/cuda/lib64
export LD_LIBRARY_PATH=${CONDA_PREFIX}/lib:/usr/local/cuda/lib64

SRC_DIR=/opt/src/gromacs-${NAME}
# Fetch only the requested commit (works for branch names and full commit SHAs)
git init --quiet "${SRC_DIR}"
cd "${SRC_DIR}"
git remote add origin "https://gitlab.com/heydenlabasu/streaming-md/gromacs.git"
git fetch --depth 1 origin "${REF}"
git checkout --quiet FETCH_HEAD
mkdir build
cd build
# Do not let GROMACS pick the SIMD level of the build machine: the binaries must run on
# other x86-64 machines. Can be overridden in GMX_OPTS.
SIMD_OPTS=""
if [ "$(uname -m)" = "x86_64" ]; then
    SIMD_OPTS="-DGMX_SIMD=AVX2_256"
fi
cmake .. \
    ${SIMD_OPTS} \
    $(echo ${GMX_OPTS} | sed 's/"//g') \
    -DGMX_BUILD_OWN_FFTW=ON -DREGRESSIONTEST_DOWNLOAD=OFF \
    -DCMAKE_INSTALL_PREFIX=/opt/gromacs-${NAME} \
    -DCMAKE_LIBRARY_PATH="/usr/local/cuda/lib64;${CONDA_PREFIX}/lib" \
    -DCMAKE_INCLUDE_PATH="/usr/local/cuda/include;${CONDA_PREFIX}/include"
make -j ${NPROC}
# Remove sources/build tree (keeps build layers small)
make install -j ${NPROC} && cd /opt && rm -rf "${SRC_DIR}"
