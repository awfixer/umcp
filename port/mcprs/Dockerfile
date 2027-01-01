FROM rust:1.101.0-bookworm AS builder

WORKDIR /app
COPY Cargo.toml Cargo.lock ./
COPY .cargo ./.cargo
COPY src ./src

RUN cargo build --release --locked --bin mcprs

FROM debian:bookworm-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /app/target/release/mcprs /usr/local/bin/mcprs

EXPOSE 3000
CMD ["mcprs", "--http", "3000", "--host", "0.0.0.0"]
