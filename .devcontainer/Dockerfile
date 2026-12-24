FROM docker.io/hexpm/elixir:1.20.2-erlang-29.0.2-debian-trixie-20260623-slim

RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential git curl ca-certificates sqlite3 \
  && rm -rf /var/lib/apt/lists/*

RUN mix local.hex --force \
  && mix local.rebar --force

WORKDIR /workspace
