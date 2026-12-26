#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./build.sh
open -R .build/LehandGit.app
echo 'Перетащите LehandGit.app в папку «Программы» и откройте приложение.'
