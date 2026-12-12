#!/bin/sh
# 运行测试（CommandLineTools 环境，swift-testing）。用法：scripts/test.sh [--filter AcceptanceTests]
set -e
cd "$(dirname "$0")/.."
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
swift test -Xswiftc -F -Xswiftc $F -Xlinker -F -Xlinker $F -Xlinker -rpath -Xlinker $F -Xlinker -rpath -Xlinker $L -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays --xunit-output .devflow/junit-multi-agent.xml "$@"
