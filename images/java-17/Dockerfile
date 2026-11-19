FROM eclipse-temurin:17-jdk-jammy

LABEL org.opencontainers.image.source="https://github.com/Pterohost/pterodactyl-images"
LABEL org.opencontainers.image.licenses="MIT"
LABEL org.opencontainers.image.vendor="Pterohost"
LABEL org.opencontainers.image.title="Pterohost Java 17 (Temurin, Shenandoah)"
LABEL org.opencontainers.image.description="JDK 17 LTS Temurin for Pterodactyl. Multi-arch. Shenandoah GC recommended for Minecraft."

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl git iproute2 lsof openssl procps sqlite3 \
        fontconfig libfreetype6 locales tar tini tzdata \
    && sed -i '/en_US.UTF-8/s/^# //' /etc/locale.gen && locale-gen \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -m -d /home/container -s /bin/bash container

# CVE-2026-114938 ("Java4Shell"): the fix is the Temurin 17.0.21.1 hotfix
# (Adoptium, 2026-11-18). The official eclipse-temurin:17 image on Docker Hub
# still carries the vulnerable build, so on amd64 the JDK under /opt/java/openjdk
# is swapped for the hotfix tarball, pinned by checksum. Adoptium shipped the
# hotfix for linux/x64 only; arm64 keeps the base image's JDK until the base
# catches up. When `docker run --entrypoint java <base> -version` reports
# 17.0.21.1 or later, delete this block.
# The build fails rather than ship a JDK that is not the one named here.
ARG TARGETARCH
ARG TEMURIN_HOTFIX=17.0.21.1_2
ARG TEMURIN_HOTFIX_URL=https://github.com/adoptium/temurin17-binaries/releases/download/jdk-17.0.21.1%2B2/OpenJDK17U-jdk_x64_linux_hotspot_17.0.21.1_2.tar.gz
ARG TEMURIN_HOTFIX_SHA256=0b0ac5eab6db6abaec68c9913bcddb31321e5da411c45073d520d9c125e6f7b4
RUN set -eu; \
    if [ "${TARGETARCH:-amd64}" = "amd64" ]; then \
        curl -fsSL --retry 5 -o /tmp/jdk.tar.gz "${TEMURIN_HOTFIX_URL}"; \
        echo "${TEMURIN_HOTFIX_SHA256}  /tmp/jdk.tar.gz" | sha256sum -c -; \
        rm -rf /opt/java/openjdk; \
        mkdir -p /opt/java/openjdk; \
        tar -xzf /tmp/jdk.tar.gz -C /opt/java/openjdk --strip-components=1 --no-same-owner; \
        rm -f /tmp/jdk.tar.gz; \
        java -version 2>&1 | grep -F "Temurin-$(echo "${TEMURIN_HOTFIX}" | tr _ +)"; \
    fi

ENV LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8 LANGUAGE=en_US.UTF-8 \
    USER=container HOME=/home/container \
    PTEROHOST_JDK_TAG=java_17 PTEROHOST_GC=SHENANDOAH

WORKDIR /home/container
COPY --chmod=755 shared/entrypoint.sh /entrypoint.sh
COPY --chmod=755 shared/sysinfo.sh /sysinfo.sh
COPY shared/motd.txt /motd.txt
COPY shared/nodes.tsv /etc/pterohost/nodes.tsv
USER container

ENTRYPOINT ["/usr/bin/tini","-g","--"]
CMD ["/bin/bash","/entrypoint.sh"]
