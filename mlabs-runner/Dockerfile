FROM debian:bookworm-slim

ARG RUNNER_VERSION=2.335.1
ARG TARGETARCH

ARG SHFMT_VERSION=3.10.0
ARG HADOLINT_VERSION=2.12.0
ARG ACTIONLINT_VERSION=1.7.7

ENV DEBIAN_FRONTEND=noninteractive \
    RUNNER_USER=runner \
    RUNNER_HOME=/home/runner

# Core deps + .NET runtime deps (libicu72 = Bookworm's ICU) + mDNS
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        git \
        jq \
        sudo \
        unzip \
        wget \
        lsb-release \
        apt-transport-https \
        gnupg \
        libssl3 \
        libkrb5-3 \
        zlib1g \
        libicu72 \
        openssh-client \
        zstd \
        python3 \
        python3-pip \
        python3-venv \
        python-is-python3 \
        shellcheck \
        yamllint \
        libnss-mdns \
        postgresql-client \
    && sed -i 's/^\(hosts:.*\)dns\s*$/\1mdns4_minimal [NOTFOUND=return] dns/' /etc/nsswitch.conf \
    && rm -rf /var/lib/apt/lists/*

# Docker CLI (Debian Bookworm repo)
RUN curl -fsSL https://download.docker.com/linux/debian/gpg \
        | gpg --dearmor -o /usr/share/keyrings/docker.gpg && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker.gpg] \
        https://download.docker.com/linux/debian bookworm stable" \
        > /etc/apt/sources.list.d/docker.list && \
    apt-get update && apt-get install -y --no-install-recommends docker-ce-cli \
    && rm -rf /var/lib/apt/lists/*

# kubectl
RUN curl -fsSL "https://dl.k8s.io/release/$(curl -fsSL https://dl.k8s.io/release/stable.txt)/bin/linux/$(dpkg --print-architecture)/kubectl" \
        -o /usr/local/bin/kubectl && \
    chmod +x /usr/local/bin/kubectl

# gcloud, terraform, gh
RUN curl -fsSL https://packages.cloud.google.com/apt/doc/apt-key.gpg \
        | gpg --dearmor -o /usr/share/keyrings/cloud.google.gpg && \
    echo "deb [signed-by=/usr/share/keyrings/cloud.google.gpg] https://packages.cloud.google.com/apt cloud-sdk main" \
        > /etc/apt/sources.list.d/google-cloud-sdk.list && \
    curl -fsSL https://apt.releases.hashicorp.com/gpg \
        | gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg && \
    CODENAME="$(. /etc/os-release && echo "${VERSION_CODENAME}")" && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com ${CODENAME} main" \
        > /etc/apt/sources.list.d/hashicorp.list && \
    curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        | gpg --dearmor -o /usr/share/keyrings/githubcli-archive-keyring.gpg && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list && \
    apt-get update && apt-get install -y --no-install-recommends \
        google-cloud-cli \
        terraform \
        gh \
    && rm -rf /var/lib/apt/lists/*

# helm: pinned release tarball, checksum-verified (never pipe an unpinned script into bash).
# Bump: set HELM_VERSION and both sha256s from https://get.helm.sh/helm-<ver>-linux-<arch>.tar.gz.sha256sum
ARG HELM_VERSION=v3.22.1
ARG HELM_SHA256_AMD64=896cf63684a42a723d61c980369d6e588330927deb13676ca0d85006dd6da0ea
ARG HELM_SHA256_ARM64=4c29e286b279d170fa048ddfc3e4e83dcd069ca9c52102766ba672d7149e694d
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) sha="${HELM_SHA256_AMD64}" ;; \
        arm64) sha="${HELM_SHA256_ARM64}" ;; \
        *) echo "unsupported arch ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSLo /tmp/helm.tgz "https://get.helm.sh/helm-${HELM_VERSION}-linux-${TARGETARCH}.tar.gz"; \
    echo "${sha}  /tmp/helm.tgz" | sha256sum -c -; \
    tar -xzf /tmp/helm.tgz -C /tmp; \
    install -m 0755 "/tmp/linux-${TARGETARCH}/helm" /usr/local/bin/helm; \
    rm -rf /tmp/helm.tgz "/tmp/linux-${TARGETARCH}"; \
    helm version --short

# Node 20 + prettier (repo-quality workflow). Official tarball, checksum-pinned:
# the NodeSource setup script runs its own apt update, which fails under QEMU
# arm64 emulation (getline ENOMEM) and silently falls back to Debian nodejs (no npm).
ARG NODE_VERSION=20.20.2
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) NODE_ARCH="x64";   NODE_SHA256="19e56f0825510207dd904f087fe52faa0a4eb6b2aab5f0ea7a33830d04888b8b" ;; \
        arm64) NODE_ARCH="arm64"; NODE_SHA256="47ef73d543ecf6eb19435f6c03a0ac4809b3bf0dd6b26c7c571efc2a6572a74d" ;; \
        *) echo "Unsupported arch for node: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    f="node-v${NODE_VERSION}-linux-${NODE_ARCH}.tar.gz"; \
    curl -fsSL -o "/tmp/${f}" "https://nodejs.org/dist/v${NODE_VERSION}/${f}"; \
    printf '%s  %s\n' "${NODE_SHA256}" "/tmp/${f}" > /tmp/node.sha256; \
    sha256sum -c /tmp/node.sha256; \
    tar -xzf "/tmp/${f}" -C /usr/local --strip-components=1 --no-same-owner \
        --exclude='*/CHANGELOG.md' --exclude='*/README.md' --exclude='*/LICENSE'; \
    rm -f "/tmp/${f}" /tmp/node.sha256; \
    npm install -g prettier; \
    npm cache clean --force; \
    node --version; npm --version; prettier --version

# shfmt
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) SHFMT_ARCH="amd64" ;; \
        arm64) SHFMT_ARCH="arm64" ;; \
        *) echo "Unsupported arch for shfmt: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /usr/local/bin/shfmt \
        "https://github.com/mvdan/sh/releases/download/v${SHFMT_VERSION}/shfmt_v${SHFMT_VERSION}_linux_${SHFMT_ARCH}"; \
    chmod +x /usr/local/bin/shfmt; \
    shfmt --version

# hadolint
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) HADOLINT_ARCH="x86_64" ;; \
        arm64) HADOLINT_ARCH="arm64" ;; \
        *) echo "Unsupported arch for hadolint: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /usr/local/bin/hadolint \
        "https://github.com/hadolint/hadolint/releases/download/v${HADOLINT_VERSION}/hadolint-Linux-${HADOLINT_ARCH}"; \
    chmod +x /usr/local/bin/hadolint; \
    hadolint --version

# actionlint
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) ACTIONLINT_ARCH="amd64" ;; \
        arm64) ACTIONLINT_ARCH="arm64" ;; \
        *) echo "Unsupported arch for actionlint: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL -o /tmp/actionlint.tar.gz \
        "https://github.com/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/actionlint_${ACTIONLINT_VERSION}_linux_${ACTIONLINT_ARCH}.tar.gz"; \
    tar -xzf /tmp/actionlint.tar.gz -C /tmp actionlint; \
    mv /tmp/actionlint /usr/local/bin/actionlint; \
    chmod +x /usr/local/bin/actionlint; \
    rm -f /tmp/actionlint.tar.gz; \
    actionlint --version

# NGC CLI
RUN case "${TARGETARCH}" in \
        amd64) ZIP_NAME="ngccli_linux.zip";  NGC_VER="3.41.3" ;; \
        arm64) ZIP_NAME="ngccli_arm64.zip";  NGC_VER="4.5.2"  ;; \
        *) echo "Unsupported arch: ${TARGETARCH}" >&2; exit 1 ;; \
    esac && \
    curl -fL --retry 5 --retry-delay 2 \
        -o /tmp/ngccli.zip \
        "https://api.ngc.nvidia.com/v2/resources/nvidia/ngc-apps/ngc_cli/versions/${NGC_VER}/files/${ZIP_NAME}" && \
    unzip -q /tmp/ngccli.zip -d /tmp/ngccli && \
    cp -a /tmp/ngccli/ngc-cli /opt/ngc-cli && \
    ln -sf /opt/ngc-cli/ngc /usr/local/bin/ngc && \
    chmod +x /usr/local/bin/ngc && \
    rm -rf /tmp/ngccli.zip /tmp/ngccli

# KFP SDK + minimal Python deps (pipeline compilation and submission only)
RUN pip3 install --no-cache-dir --break-system-packages \
    "kfp>=2.0.0" \
    kfp-kubernetes \
    pyyaml \
    boto3 \
    pytest

LABEL org.opencontainers.image.version="${RUNNER_VERSION}"

RUN useradd -m -s /bin/bash runner \
    && echo "runner ALL=(ALL) NOPASSWD:ALL" >> /etc/sudoers

WORKDIR /home/runner

RUN case "${TARGETARCH}" in \
        amd64) RUNNER_ARCH="x64" ;; \
        arm64) RUNNER_ARCH="arm64" ;; \
        *) echo "Unsupported arch: ${TARGETARCH}" >&2; exit 1 ;; \
    esac && \
    curl -fsSL \
        "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-${RUNNER_ARCH}-${RUNNER_VERSION}.tar.gz" \
        -o runner.tar.gz \
    && tar xzf runner.tar.gz \
    && rm runner.tar.gz

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

RUN chown -R runner:runner /home/runner

USER runner

ENTRYPOINT ["/entrypoint.sh"]
