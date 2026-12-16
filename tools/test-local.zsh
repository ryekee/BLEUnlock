#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
zsh tools/test-macos27.zsh
for pair in Wake:WakePolicy SignalWindow:SignalWindow Playback:PlaybackController DeviceList:DeviceList; do
    suite=${pair%:*}
    sourceName=${pair#*:}
    xcrun swiftc -swift-version 5 -module-cache-path .build/tests/module-cache "BLEUnlock/$sourceName.swift" "tests/$suite/main.swift" -o ".build/tests/$suite"
    ".build/tests/$suite"
done
xcrun swiftc -swift-version 5 -module-cache-path .build/tests/module-cache BLEUnlock/{WakePolicy,SignalWindow}.swift tests/Scenario/main.swift -o .build/tests/scenario
.build/tests/scenario
xcrun swiftc -swift-version 5 -module-cache-path .build/tests/module-cache BLEUnlock/{MenuPolicy,SignalWindow}.swift tests/Menu/main.swift -o .build/tests/menu
.build/tests/menu
xcrun swiftc -swift-version 5 -module-cache-path .build/tests/module-cache BLEUnlock/LoginItem.swift tests/LoginItem/main.swift -o .build/tests/login-item
.build/tests/login-item

xcrun swiftc -swift-version 5 -module-cache-path .build/tests/module-cache BLEUnlock/{SignalWindow,ProximityGroup,AutomationPolicy}.swift tests/Monitoring/main.swift -o .build/tests/monitoring
.build/tests/monitoring
