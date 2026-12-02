# syntax=docker/dockerfile:1
FROM node:24-bookworm-slim

RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg && rm -rf /var/lib/apt/lists/*

WORKDIR /opt/mclub
COPY --chown=node:node server/package*.json ./
RUN --mount=type=secret,id=build_ca \
    if [ -f /run/secrets/build_ca ]; then export NODE_EXTRA_CA_CERTS=/run/secrets/build_ca; fi; \
    npm ci --omit=dev && npm cache clean --force
COPY --chown=node:node server/src ./src
COPY --chown=node:node server/sql ./sql
COPY --chown=node:node server/console ./console
COPY --chown=node:node web ./web

ENV MCLUB_HOST=0.0.0.0 PORT=8180 MCLUB_WEB_ROOT=/opt/mclub/web
USER node
EXPOSE 8180
CMD ["node", "src/index.js"]
