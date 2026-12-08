# The image of the nodes of docker-compose.yml: a release of Agentica, the `cluster` package that raft depends on, and
# this package compiled with the example. Build it from the folder of the package:
#   docker build -f examples/kv/Dockerfile .
# The archive is checked against the sha256 of the release (the one in AGENTICA_VERSION for linux-x86_64; smoke.sh
# fails when this file and that one disagree); for another platform or version, pass the three ARGs together.
FROM debian:bookworm-slim
ARG AGENTICA_VERSION=0.42.0
ARG AGENTICA_PLATFORM=linux-x86_64
ARG AGENTICA_SHA256=a6c015bb004ebaec120502e14f055c53a6cfd13647a7394496f3edbe3bd932c4
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl git \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL -o /tmp/agentica.tar.gz \
        "https://github.com/agentica-lang/agentica/releases/download/${AGENTICA_VERSION}/agentica-${AGENTICA_VERSION}-${AGENTICA_PLATFORM}.tar.gz" \
    && echo "${AGENTICA_SHA256}  /tmp/agentica.tar.gz" | sha256sum -c - \
    && tar -xz -C /opt -f /tmp/agentica.tar.gz \
    && rm /tmp/agentica.tar.gz \
    && ln -s "/opt/agentica-${AGENTICA_VERSION}-${AGENTICA_PLATFORM}/bin/agentica" /usr/local/bin/agentica
WORKDIR /app
# The dependencies come first, so that a change of the code does not fetch them again.
COPY agentica.toml agentica.lock ./
RUN agentica install
COPY src src
COPY examples/kv examples/kv
RUN agentica compile examples/kv/kv.agc -o kv.agcb \
    && useradd --system --create-home node
USER node
CMD ["agentica", "run", "--", "kv.agcb"]
