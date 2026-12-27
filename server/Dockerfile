# Nothing to install or build: Node 24 runs the TypeScript as it is, and there are no packages.
FROM node:24-alpine

ENV NODE_ENV=production HOST=0.0.0.0 PORT=8080 DATA_DIR=/data NODE_OPTIONS=--disable-warning=ExperimentalWarning
WORKDIR /app
COPY package.json ./
COPY src ./src
COPY web ./web

# A new volume takes over this owner, so that the user below may write to it.
RUN mkdir /data && chown node:node /data && chmod 700 /data
VOLUME /data
USER node
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD wget -qO /dev/null "http://127.0.0.1:$PORT/healthz"

CMD ["node", "src/main.ts"]
