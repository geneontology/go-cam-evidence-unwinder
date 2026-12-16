# Image for running export_sae_gpads.sh (issue #30) where the host lacks Python 3.10 /
# Java. It holds tools only; docker/run_sae.sh mounts this repo and the models.
# Build it with docker/build_image.sh, which supplies MINERVA_COMMIT.
# Classic-builder compatible: no BuildKit-only syntax (RUN --mount, heredocs, COPY --link).

# ---- minerva-cli, built from minerva's git (Java 11, as in minerva's CI) ----------
FROM maven:3.9-eclipse-temurin-11 AS minerva-build
ARG MINERVA_REF=dev
ARG MINERVA_COMMIT
RUN test -n "$MINERVA_COMMIT" \
    || { echo "MINERVA_COMMIT build arg is required (use docker/build_image.sh)" >&2; exit 1; }
RUN apt-get update \
    && apt-get install -y --no-install-recommends git \
    && rm -rf /var/lib/apt/lists/*
# Keep the git checkout: export_sae_gpads.sh checks that minerva is on its branch and
# that the jar is newer than the branch's HEAD. Module target/ folders are dropped.
RUN git clone --branch "$MINERVA_REF" https://github.com/geneontology/minerva.git /opt/minerva \
    && cd /opt/minerva \
    && git reset --hard "$MINERVA_COMMIT" \
    && ./build-cli.sh \
    && test -f minerva-cli/bin/minerva-cli.jar \
    && find /opt/minerva -name target -type d -prune -exec rm -rf {} +

# ---- runtime ----------------------------------------------------------------------
FROM python:3.10-slim-bookworm
# The JRE's postinst needs the man1 dir, which slim images leave out.
RUN mkdir -p /usr/share/man/man1 \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        openjdk-17-jre-headless make git wget ca-certificates \
    && rm -rf /var/lib/apt/lists/*
# The container runs as the host user, who owns neither /opt/minerva nor (always)
# the mounted repos; without this, git refuses them ("dubious ownership").
RUN git config --system --add safe.directory '*'

COPY requirements.txt docker/constraints.txt /tmp/pip/
RUN pip install --no-cache-dir --disable-pip-version-check \
        -r /tmp/pip/requirements.txt -c /tmp/pip/constraints.txt \
    && rm -rf /tmp/pip

COPY --from=minerva-build /opt/minerva /opt/minerva

# Declared late so a new minerva commit doesn't invalidate the layers above.
ARG MINERVA_REF=dev
ARG MINERVA_COMMIT
LABEL org.geneontology.minerva.ref=$MINERVA_REF \
      org.geneontology.minerva.commit=$MINERVA_COMMIT
ENV MINERVA_CLI_DIR=/opt/minerva/minerva-cli \
    MINERVA_BRANCH=$MINERVA_REF
