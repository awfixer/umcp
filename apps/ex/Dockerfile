# syntax=docker/dockerfile:1
# Build context must be the umbrella repository root:
#   docker build -f apps/ex/Dockerfile .

FROM elixir:1.20.5-otp-29 AS builder

ENV MIX_ENV=prod
WORKDIR /app

RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
COPY config ./config
COPY vendor ./vendor
COPY apps ./apps

RUN mix deps.get --only prod
RUN mix compile --warnings-as-errors
RUN mix release ex --overwrite

FROM debian:bookworm-slim AS runtime

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       ca-certificates \
       libncurses6 \
       libssl3 \
       libstdc++6 \
       openssl \
    && rm -rf /var/lib/apt/lists/*

RUN useradd --create-home --shell /usr/sbin/nologin app
WORKDIR /app

ENV HOME=/home/app \
    MIX_ENV=prod \
    EX_HTTP_PORT=3000 \
    EX_HOST=0.0.0.0 \
    EX_RESOURCE_URL=https://ex.umcp.app/mcp

COPY --from=builder --chown=app:app /app/_build/prod/rel/ex ./

USER app
EXPOSE 3000

CMD ["/app/bin/ex", "start"]
