# Bitcoin Core v32.1 built from its signed release commit with trust-snapshot.patch (3 lines), in the same distroless
# base and the same paths as Flare's bitcoind image. No wallet, GUI, tests or IPC.
FROM debian:trixie@sha256:4ae67669760b807c19f23902a3fd7c121a6a70cf2ae709035674b23e712e4d62 AS build
RUN apt-get update && apt-get install -y --no-install-recommends build-essential ca-certificates cmake git libboost-dev python3
WORKDIR /src
# v32.1. Git checks that the content matches this hash; the tag's signature was checked on 2026-12-19.
RUN git init -q . \
 && git fetch -q --depth 1 https://github.com/bitcoin/bitcoin.git f0de87f040621468b956f01f526a43a010310501 \
 && git checkout -q FETCH_HEAD
COPY trust-snapshot.patch /
RUN git apply /trust-snapshot.patch
# Parallel compile jobs, ~1.5 GB of memory each. Default: all cores.
ARG JOBS=
RUN cmake -B build -DCMAKE_BUILD_TYPE=Release -DENABLE_WALLET=OFF -DENABLE_IPC=OFF -DENABLE_EXTERNAL_SIGNER=OFF \
      -DBUILD_TESTS=OFF -DBUILD_BITCOIN_BIN=OFF -DWITH_CCACHE=OFF -DINSTALL_MAN=OFF \
 && cmake --build build -j "${JOBS:-$(nproc)}" --target bitcoind bitcoin-cli \
 && mkdir -p /out/bin /out/.bitcoin/db \
 && cp build/bin/bitcoind build/bin/bitcoin-cli /out/bin/ \
 && strip /out/bin/*

FROM gcr.io/distroless/cc-debian13:nonroot@sha256:e1fd250ce83d94603e9887ec991156a6c26905a6b0001039b7a43699018c0733
COPY --from=build --chown=65532:65532 /out /opt/bitcoin
# Flare's image adds -txindex=1 here, which bitcoind refuses to combine with -prune.
ENTRYPOINT ["/opt/bitcoin/bin/bitcoind", "-conf=/opt/bitcoin/.bitcoin/bitcoin.conf", "-datadir=/opt/bitcoin/.bitcoin/db"]
