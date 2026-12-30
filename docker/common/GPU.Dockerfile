# syntax=docker/dockerfile:1

# Defaults match the configuration tested in CI; DISTRO_ARCH defaults to the
# target architecture (the host's unless --platform is given).
ARG TARGETARCH
ARG CUDA_VER=12.4.1
ARG DISTRO_ARCH=${TARGETARCH}
ARG DISTRO_VER=22.04
ARG DISTRO_NAME=ubuntu

# Branches built for each IMD version (CI reads these defaults, too).
# GROMACS: https://gitlab.com/heydenlabasu/streaming-md/gromacs
# LAMMPS:  https://github.com/Becksteinlab/lammps
ARG GMX_IMDV2_BRANCH="vanilla-benchmarking"
ARG GMX_IMDV3_BRANCH="imdv3-benchmarking"
ARG LMP_IMDV2_BRANCH="vanilla-benchmarking"
ARG LMP_IMDV3_BRANCH="imdv3-benchmarking"

FROM --platform=linux/${DISTRO_ARCH} nvidia/cuda:${CUDA_VER}-devel-${DISTRO_NAME}${DISTRO_VER} AS build-env

# Set `ARG`s during runtime.
ARG CUDA_VER
ARG DISTRO_ARCH
ARG DISTRO_VER
ARG DISTRO_NAME
ENV CUDA_VER=${CUDA_VER} \
    DISTRO_ARCH=${DISTRO_ARCH} \
    DISTRO_NAME=${DISTRO_NAME} \
    DISTRO_VER=${DISTRO_VER}

# Set an encoding to make things work smoothly.
ENV LANG=en_US.UTF-8 \
    LANGUAGE=en_US.UTF-8

# Set path to CUDA install (this is a symlink to /usr/local/cuda-${CUDA_VER})
ENV CUDA_HOME=/usr/local/cuda

# we want to persist a path in ldconfig (to avoid having to always set LD_LIBRARY_PATH), but *after* the existing entries;
# since entries in ld.so.conf.d have precedence before the preconfigured directories, we first add the latter to the former
# the upstream images all have libcuda.so under $CUDA_HOME/compat;
# add this to the ldconfig so it will be found correctly.
# don't forget to update settings by running ldconfig
RUN ldconfig -v 2>/dev/null | grep -v ^$'\t' | cut -f1 -d":" >> /etc/ld.so.conf.d/cuda-$CUDA_VER.conf && \
    echo "$CUDA_HOME/compat" >> /etc/ld.so.conf.d/cuda-$CUDA_VER.conf && \
    ldconfig

# Remove preinclude system compilers
RUN apt-get remove -y --purge gcc g++

# Install basic requirements.
# NOTE: this fixes the cuda version.
RUN apt-get update && \
    converted=$(echo "$CUDA_VER" | awk -F. '{print $1 "-" $2}') && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        bzip2 \
        sudo \
        tar \
        curl \
        cuda-compiler-${converted} \
    && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

# Run common commands
COPY --chmod=755 run_commands /opt/docker/bin/run_commands
RUN /opt/docker/bin/run_commands

# Build environment with compilers and libraries, shared by all builds.
COPY env.yaml ./
RUN . /opt/conda/etc/profile.d/conda.sh && conda env create --file env.yaml

# Each build has its own stage and installs to /opt/<code>-<imd version>. The matching
# scratch stage holds only the installed files; CI builds and stores these separately and
# substitutes them (--build-context <code>-<imd version>=...) when assembling the image.
# *_REF is the commit or branch to build; it defaults to the branch.
FROM build-env AS build-gromacs-imdv2
ARG GMX_OPTS=""
ARG GMX_IMDV2_BRANCH
ARG GMX_IMDV2_REF=${GMX_IMDV2_BRANCH}
COPY --chmod=755 install_gromacs.sh ./
RUN . /opt/conda/etc/profile.d/conda.sh && conda activate env && ./install_gromacs.sh "$GMX_OPTS" imdv2 "$GMX_IMDV2_REF"

FROM scratch AS gromacs-imdv2
COPY --from=build-gromacs-imdv2 /opt/gromacs-imdv2 /opt/gromacs-imdv2

FROM build-env AS build-gromacs-imdv3
ARG GMX_OPTS=""
ARG GMX_IMDV3_BRANCH
ARG GMX_IMDV3_REF=${GMX_IMDV3_BRANCH}
COPY --chmod=755 install_gromacs.sh ./
RUN . /opt/conda/etc/profile.d/conda.sh && conda activate env && ./install_gromacs.sh "$GMX_OPTS" imdv3 "$GMX_IMDV3_REF"

FROM scratch AS gromacs-imdv3
COPY --from=build-gromacs-imdv3 /opt/gromacs-imdv3 /opt/gromacs-imdv3

FROM build-env AS build-lammps-imdv2
ARG LMP_OPTS=""
ARG LMP_IMDV2_BRANCH
ARG LMP_IMDV2_REF=${LMP_IMDV2_BRANCH}
COPY --chmod=755 install_lammps.sh ./
RUN . /opt/conda/etc/profile.d/conda.sh && conda activate env && ./install_lammps.sh "$LMP_OPTS" imdv2 "$LMP_IMDV2_REF"

FROM scratch AS lammps-imdv2
COPY --from=build-lammps-imdv2 /opt/lammps-imdv2 /opt/lammps-imdv2

FROM build-env AS build-lammps-imdv3
ARG LMP_OPTS=""
ARG LMP_IMDV3_BRANCH
ARG LMP_IMDV3_REF=${LMP_IMDV3_BRANCH}
COPY --chmod=755 install_lammps.sh ./
RUN . /opt/conda/etc/profile.d/conda.sh && conda activate env && ./install_lammps.sh "$LMP_OPTS" imdv3 "$LMP_IMDV3_REF"

FROM scratch AS lammps-imdv3
COPY --from=build-lammps-imdv3 /opt/lammps-imdv3 /opt/lammps-imdv3

# ---- runtime image ---- (CI: changes below this line do not trigger recompilation)
# CUDA toolkit is massive, so use a smaller image for the runtime
FROM --platform=linux/${DISTRO_ARCH} nvidia/cuda:${CUDA_VER}-runtime-${DISTRO_NAME}${DISTRO_VER}

ENV LANG=en_US.UTF-8 \
    LANGUAGE=en_US.UTF-8

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        curl \
        ca-certificates \
    && \
    update-ca-certificates && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

COPY --chmod=755 run_commands /opt/docker/bin/run_commands
RUN /opt/docker/bin/run_commands

# Add a file for users to source to activate the `conda`
# environment `base`. Also add a file that wraps that for
# use with the `ENTRYPOINT`.
COPY --chmod=755 entrypoint_source entrypoint /opt/docker/bin/

# Create the new lightweight env
COPY runtime_env.yaml /tmp/runtime_env.yaml
RUN . /opt/conda/etc/profile.d/conda.sh && \
    conda env create --file /tmp/runtime_env.yaml && \
    conda clean -a -y && \
    rm /tmp/runtime_env.yaml

# Re-declare the build args so they can be recorded as image labels / used below.
ARG GMX_IMDV2_BRANCH
ARG GMX_IMDV3_BRANCH
ARG LMP_IMDV2_BRANCH
ARG LMP_IMDV3_BRANCH
# Which version the plain `gmx` / `lmp` commands point to.
ARG DEFAULT_IMD_VERSION="imdv3"
# OCI image labels; CI overrides version, created and revision via docker/metadata-action.
# Licenses: MIT (this repository), LGPL-2.1-or-later (GROMACS), GPL-2.0-only (LAMMPS).
ARG IMAGE_VERSION=dev
LABEL org.opencontainers.image.title="streaming-md-docker" \
      org.opencontainers.image.description="GROMACS and LAMMPS with IMDv2/IMDv3 streaming (CUDA GPU build)" \
      org.opencontainers.image.url="https://github.com/Becksteinlab/streaming-md-docker" \
      org.opencontainers.image.documentation="https://github.com/Becksteinlab/streaming-md-docker#readme" \
      org.opencontainers.image.source="https://github.com/Becksteinlab/streaming-md-docker" \
      org.opencontainers.image.vendor="Becksteinlab" \
      org.opencontainers.image.licenses="MIT AND LGPL-2.1-or-later AND GPL-2.0-only" \
      org.opencontainers.image.version="${IMAGE_VERSION}" \
      io.github.becksteinlab.streaming-md.gromacs-imdv2.branch="${GMX_IMDV2_BRANCH}" \
      io.github.becksteinlab.streaming-md.gromacs-imdv3.branch="${GMX_IMDV3_BRANCH}" \
      io.github.becksteinlab.streaming-md.lammps-imdv2.branch="${LMP_IMDV2_BRANCH}" \
      io.github.becksteinlab.streaming-md.lammps-imdv3.branch="${LMP_IMDV3_BRANCH}"

COPY --from=gromacs-imdv2 /opt/gromacs-imdv2 /opt/gromacs-imdv2
COPY --from=gromacs-imdv3 /opt/gromacs-imdv3 /opt/gromacs-imdv3
RUN ln -s /opt/gromacs-imdv2/bin/gmx /bin/gmx-imdv2 && \
    ln -s /opt/gromacs-imdv3/bin/gmx /bin/gmx-imdv3 && \
    ln -s /opt/gromacs-${DEFAULT_IMD_VERSION}/bin/gmx /bin/gmx

COPY --from=lammps-imdv2 /opt/lammps-imdv2 /opt/lammps-imdv2
COPY --from=lammps-imdv3 /opt/lammps-imdv3 /opt/lammps-imdv3
RUN ln -s /opt/lammps-imdv2/bin/lmp /bin/lmp-imdv2 && \
    ln -s /opt/lammps-imdv3/bin/lmp /bin/lmp-imdv3 && \
    ln -s /opt/lammps-${DEFAULT_IMD_VERSION}/bin/lmp /bin/lmp

# Ensure that all containers start with tini and the user selected process.
# Activate the `conda` environment `base`.
# Provide a default command (`bash`), which will start if the user doesn't specify one.
ENTRYPOINT [ "/opt/conda/bin/tini", "--", "/opt/docker/bin/entrypoint" ]
CMD [ "/bin/bash" ]