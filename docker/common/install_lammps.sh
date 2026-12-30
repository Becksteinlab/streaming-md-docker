#!/bin/bash
# Usage: install_lammps.sh "<cmake opts>" <name> <branch or commit>
#   e.g. install_lammps.sh "-DPKG_GPU=on -DGPU_API=cuda" imdv3 imdv3-benchmarking
# Builds LAMMPS from <branch or commit> and installs it to /opt/lammps-<name>.
set -eo pipefail

LMP_OPTS="${1}"
NAME="${2}"
REF="${3}"

export PATH="${PATH}:${CUDA_HOME}/bin"
cd /opt/
export HOME_DIR=${PWD}
export CPATH=${CONDA_PREFIX}/include
export NPROC=$(nproc)
export LIBRARY_PATH=${CONDA_PREFIX}/lib:/usr/local/cuda/lib64
export LD_LIBRARY_PATH=${CONDA_PREFIX}/lib:/usr/local/cuda/lib64

# Setup LAMMPS
SRC_DIR=/opt/src/lammps-${NAME}
# Fetch only the requested commit (works for branch names and full commit SHAs)
git init --quiet "${SRC_DIR}"
cd "${SRC_DIR}"
git remote add origin "https://github.com/Becksteinlab/lammps.git"
git fetch --depth 1 origin "${REF}"
git checkout --quiet FETCH_HEAD
mkdir build
cd build
cmake ../cmake/ \
     $(echo ${LMP_OPTS} | sed 's/"//g') \
    -D PKG_MISC=yes \
    -D PKG_H5MD=yes \
    -DCMAKE_INSTALL_PREFIX=/opt/lammps-${NAME} \
    -DCMAKE_LIBRARY_PATH="/usr/local/cuda/lib64;${CONDA_PREFIX}/lib" \
    -DCMAKE_INCLUDE_PATH="/usr/local/cuda/include;${CONDA_PREFIX}/include"
cmake --build . -j ${NPROC}
# Remove sources/build tree (keeps build layers small)
make install && cd /opt && rm -rf "${SRC_DIR}"
