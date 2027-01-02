# docker build -t aster-swift -f scripts/swift-linux.Dockerfile scripts
# docker run -d --name aster-swift --network host -v "$PWD:$PWD" -v aster-builds:/builds -w "$PWD" aster-swift sleep infinity
FROM swift:6.2-noble
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-dev && rm -rf /var/lib/apt/lists/* \
 && git config --system --add safe.directory '*'
