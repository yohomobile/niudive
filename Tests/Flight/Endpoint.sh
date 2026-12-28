#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-endpoint.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
# The endpoint without its page, and the session every keyed request uses.
{
  sed '/^\/\/\/ Base URL, key and model for an OpenAI-compatible/,$d; /^import SwiftUI$/d' iOS/App/CustomEndpoint.swift
  sed -n '/^final class StraightOnly:/,/^}$/p' iOS/App/RouterCall.swift
} > "$work/Endpoint.swift"
swiftc -swift-version 5 -parse-as-library "$work/Endpoint.swift" Tests/Flight/EndpointChecks.swift -o "$work/check"
"$work/check"
python3 Tests/Flight/EndpointGateway.py "$work/check"
