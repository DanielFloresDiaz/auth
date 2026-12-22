#!/bin/sh
set -e

liquibase \
  --liquibase-schema-name=public \
  update \
  --changelog-file=changelog-master.yaml \
  "$@"
