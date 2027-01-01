FROM rust:1.99-bookworm AS builder

WORKDIR /app
COPY Cargo.toml Cargo.lock ./
COPY src ./src
COPY migrations ./migrations
RUN cargo build --release --locked --bin minus-sync

FROM debian:bookworm-slim AS runtime

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --no-create-home minus

COPY --from=builder /app/target/release/minus-sync /usr/local/bin/minus-sync
# The licences of what the binary is built from travel with it.
COPY THIRD-PARTY-NOTICES.md /usr/share/doc/minus-sync/THIRD-PARTY-NOTICES.md

USER minus
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/minus-sync"]
