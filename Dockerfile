# syntax=docker/dockerfile:1
#
# One-shot image: each container run reads today's shifts and updates the
# Slack groups, then exits. The schedule lives outside the image (a
# Kubernetes CronJob on the Base Test Stand — see docs/deployment.md).

# --- build: install the locked dependencies into /app/.venv -----------------
FROM python:3.13-slim AS build

COPY --from=ghcr.io/astral-sh/uv:0.11 /uv /usr/local/bin/uv

ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never

WORKDIR /app

# Dependencies first, so code changes reuse this layer.
COPY pyproject.toml uv.lock README.md ./
RUN uv sync --frozen --no-dev --no-install-project

COPY so_shifts_slackbot/ ./so_shifts_slackbot/
RUN uv sync --frozen --no-dev --no-editable

# --- runtime -----------------------------------------------------------------
FROM python:3.13-slim

# tini as PID 1 forwards SIGTERM, so a CronJob deadline or pod deletion stops
# the run at once instead of waiting out the kill grace period.
RUN apt-get update \
    && apt-get install -y --no-install-recommends tini \
    && rm -rf /var/lib/apt/lists/*

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PATH="/app/.venv/bin:$PATH"

COPY --from=build /app/.venv /app/.venv

# All settings come from the environment, including the Google token
# (GSPREAD_TOKEN_JSON); nothing is written to disk.
RUN useradd --system --create-home --uid 1000 shiftsbot
USER shiftsbot
WORKDIR /home/shiftsbot

# The source label lets GitHub Container Registry link the image to this repo.
LABEL org.opencontainers.image.source="https://github.com/lsst-so/so-shifts-slackbot" \
      org.opencontainers.image.description="Rubin Observatory shifts Slack bot: syncs Slack user groups from the Unified Summit Shifts Schedule"

ENTRYPOINT ["tini", "--", "shifts-slackbot"]
