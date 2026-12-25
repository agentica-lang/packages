#!/bin/sh
# `make install PACKAGES=audio` runs it: the specs run on a module built from native/, which needs miniaudio.h.
exec "$(dirname "$0")/../native/prepare.sh"
