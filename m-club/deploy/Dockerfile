# syntax=docker/dockerfile:1
FROM node:24-bookworm-slim

WORKDIR /opt/mclub
COPY server/package*.json ./
RUN --mount=type=secret,id=build_ca \
    if [ -f /run/secrets/build_ca ]; then export NODE_EXTRA_CA_CERTS=/run/secrets/build_ca; fi; \
    npm ci --omit=dev && npm cache clean --force
COPY server/src ./src
COPY server/sql ./sql
COPY server/console ./console
COPY web ./web

ENV MCLUB_HOST=0.0.0.0 PORT=8180 MCLUB_WEB_ROOT=/opt/mclub/web
USER node
EXPOSE 8180
CMD ["node", "src/index.js"]
