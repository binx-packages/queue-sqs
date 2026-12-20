#!/bin/sh
# Runs the package's tests with coverage: ./test.sh [binx test arguments]
#
# Amazon SQS itself can't run on a laptop, so the tests use ElasticMQ, an
# implementation of SQS's API, in Docker: 1.7.1 by default; another with
# ELASTICMQ_VERSION=1.6.16 ./test.sh, and both with ./test.sh --all.
#
# The server listens on 127.0.0.1:29424.
set -eu
cd "$(dirname "$0")"

if [ "${1:-}" = "--all" ]; then
  shift
  for v in 1.6.16 1.7.1; do
    echo "== elasticmq $v"
    ELASTICMQ_VERSION=$v ./test.sh "$@" || exit 1
  done
  exit 0
fi

version="${ELASTICMQ_VERSION:-1.7.1}"
name=binx-queue-sqs-test
docker rm -fv "$name" >/dev/null 2>&1 || true
docker run -d --name "$name" -p 127.0.0.1:29424:9324 "softwaremill/elasticmq-native:$version" >/dev/null

# KEEP=1 leaves the server running afterwards, to run single test files.
if [ -z "${KEEP:-}" ]; then
  trap 'docker rm -fv "$name" >/dev/null 2>&1' EXIT
fi

# Ready when it answers.
tries=0
until curl -s -o /dev/null http://127.0.0.1:29424/; do
  tries=$((tries + 1))
  if [ "$tries" -gt 60 ]; then
    echo "test.sh: ElasticMQ didn't start" >&2
    docker logs "$name" >&2
    exit 1
  fi
  sleep 1
done

binx test --coverage --min 100 --timeout 60 "$@"

