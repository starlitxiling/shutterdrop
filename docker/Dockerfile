FROM --platform=linux/amd64 ghcr.io/cirruslabs/flutter:stable

ENV PUB_CACHE=/cache/pub-cache \
    GRADLE_USER_HOME=/cache/gradle \
    FLUTTER_SUPPRESS_ANALYTICS=true

RUN apt-get update && \
    apt-get install -y --no-install-recommends binutils-aarch64-linux-gnu && \
    rm -rf /var/lib/apt/lists/* && \
    mkdir -p /cache/pub-cache /cache/gradle /workspace && \
    flutter config --no-analytics --enable-web && \
    git config --global --add safe.directory '*'

WORKDIR /workspace
