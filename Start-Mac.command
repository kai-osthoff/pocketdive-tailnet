#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -eu
cd "$(dirname "$0")"
echo "Tailnet Edition requires the Mac menu app. Follow README.md for setup."
echo "Building the local app without starting a sharing session."
exec bash setup-mac.sh
