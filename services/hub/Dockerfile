FROM node:24.19.0-alpine
WORKDIR /app
COPY package.json server.mjs ./
COPY data ./data
COPY src ./src
COPY web ./web
# The database lives in the volume; the rest of the container can be read-only.
RUN mkdir /data && chown node:node /data
ENV NODE_ENV=production NODE_OPTIONS=--disable-warning=ExperimentalWarning HUB_HOST=0.0.0.0 HUB_PORT=8080 HUB_DATA_DIR=/data
USER node
VOLUME /data
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s CMD ["node", "server.mjs", "--health"]
CMD ["node", "server.mjs"]
